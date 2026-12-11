import AppKit
import SwiftUI
import WeftCore

/// 禁用 AppKit 自动屏幕边界裁切，防止多屏上下拼接时系统把副屏幕布/灯效面板推回主屏 (0,0)
private final class FreePanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// 舞台模式的「幕布 + 前景穿透灯效」：纯原生 CoreAnimation GPU 双层视图。
/// - 底层 `BackdropNSView` 贴在所有窗口下面：负责深空星海、赛博点阵扫光、极光流彩、大光晕与场景水印；双击空白处可临时露桌面
/// - 前景 `AmbientOverlayNSView` 100% 鼠标穿透：负责聚焦窗口霓虹外框、屏幕四边流光、敲字电火花与轻盈流星雨（解决满屏平铺时看不到背后特效的问题）
@MainActor
final class Curtain {
    private struct DisplayEntry {
        let panel: NSPanel
        let view: BackdropNSView
        let overlayPanel: NSPanel
        let overlayView: AmbientOverlayNSView
        var screen: NSScreen
    }

    private var entries: [String: DisplayEntry] = [:]
    private var lastEffectiveLook: [String: CurtainLook] = [:]
    private var lastSceneKey: [String: String] = [:]
    /// 每块屏各自的打字/切场景能量（0.0 = 静止，1.0 = 高燃过载），归零后自动停表（静止 0% CPU）
    private var energyByDisplay: [String: CGFloat] = [:]
    private var decayTimer: Timer?
    private var focusedDisplayUUID: String?

    var hint = ""
    var look: CurtainLook = .auto
    private var shownLook: CurtainLook?
    weak var model: AppModel?

    var isShown: Bool { !entries.isEmpty }
    /// 双击幕布临时露出的桌面：切到别的 App（打开了桌面上的文件、点了别的窗口）就盖回去
    private(set) var peeking = false
    private var peekObserver: NSObjectProtocol?

    /// 双击幕布：露出桌面，桌面上的文件能点、能拖。你切去别的 App 时自动盖回去
    func peekDesktop() {
        guard isShown else { return }
        hide()
        peeking = true
        Toast.show("🗂 桌面露出来了 · 切到别的 App 时自动盖回去", seconds: 1.8)
        if let o = peekObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        peekObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let b = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard b != "com.apple.finder", b != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.endPeek(reshow: true) }
        }
    }

    /// 退出舞台：不再等着盖回去
    func endPeekQuietly() { endPeek(reshow: false) }

    private func endPeek(reshow: Bool) {
        if let o = peekObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        peekObserver = nil
        guard peeking else { return }
        peeking = false
        if reshow { show() }
    }

    /// 拖动窗口期间暂时隐去前景聚焦边框，杜绝拖窗残影
    func setDragging(_ dragging: Bool) {
        for entry in entries.values {
            entry.overlayView.setDragging(dragging)
        }
    }

    /// 收到一次全局敲字节奏（仅作能量累加，绝不读取任何按键内容）
    func pulseTyping() {
        guard isShown else { return }
        let targetUUID = focusedDisplayUUID ?? entries.keys.first
        guard let u = targetUUID, entries[u] != nil else { return }
        let eff = lastEffectiveLook[u] ?? look
        guard eff != .wallpaper && eff != .glass else { return }
        let cur = energyByDisplay[u] ?? 0
        // 连续敲字时能量快速攀升，停手后 1.4 秒平滑回落
        let next = min(1.0, cur + (cur < 0.4 ? 0.24 : 0.14))
        energyByDisplay[u] = next
        applyEnergy(next, to: u)
        ensureDecayTimer()
    }

    /// 切场景或换风格时的轻量开场脉冲（例如流星雨瞬间掠过几颗、赛博边框闪亮一下）
    private func triggerBurst(on displayUUID: String, amount: CGFloat = 0.68) {
        guard entries[displayUUID] != nil else { return }
        let next = max(energyByDisplay[displayUUID] ?? 0, amount)
        energyByDisplay[displayUUID] = next
        applyEnergy(next, to: displayUUID)
        ensureDecayTimer()
    }

    private func applyEnergy(_ energy: CGFloat, to uuid: String) {
        guard let entry = entries[uuid] else { return }
        entry.view.setTypingEnergy(energy)
        entry.overlayView.setTypingEnergy(energy)
    }

    private func ensureDecayTimer() {
        guard decayTimer == nil else { return }
        decayTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepDecay() }
        }
    }

    private func stepDecay() {
        var anyActive = false
        for u in Array(energyByDisplay.keys) {
            let cur = energyByDisplay[u] ?? 0
            let next = cur * 0.90 - 0.012
            if next <= 0.005 {
                energyByDisplay.removeValue(forKey: u)
                applyEnergy(0, to: u)
            } else {
                energyByDisplay[u] = next
                applyEnergy(next, to: u)
                anyActive = true
            }
        }
        if !anyActive {
            decayTimer?.invalidate()
            decayTimer = nil
        }
    }

    /// 设置里换了样子：开着的话原地 GPU 平滑过渡并给一次开场脉冲预览
    func restyle(_ l: CurtainLook) {
        look = l
        shownLook = l
        if isShown {
            for (u, entry) in entries {
                entry.panel.ignoresMouseEvents = l == .wallpaper && !SystemWindowSettings.clickWallpaperShowsDesktop
                lastSceneKey.removeValue(forKey: u)
            }
            refreshReactive(animated: true)
            for u in entries.keys {
                let eff = lastEffectiveLook[u] ?? l
                if eff != .wallpaper && eff != .glass {
                    triggerBurst(on: u, amount: 0.72)
                }
            }
        }
    }

    func show() {
        if peeking { endPeek(reshow: false) }
        hide(animated: false)
        shownLook = look
        let bgLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        let fxLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) - 1)
        for s in NSScreen.screens {
            guard let uuid = screenUUID(s) else { continue }
            let p = FreePanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = bgLevel
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            p.ignoresMouseEvents = look == .wallpaper && !SystemWindowSettings.clickWallpaperShowsDesktop
            let view = BackdropNSView(frame: NSRect(origin: .zero, size: s.frame.size))
            view.onDoubleClick = { [weak self] in self?.peekDesktop() }
            p.contentView = view
            p.setFrame(s.frame, display: true)
            p.alphaValue = 0
            p.orderFrontRegardless()

            let op = FreePanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            op.level = fxLevel
            op.isOpaque = false
            op.backgroundColor = .clear
            op.hasShadow = false
            op.ignoresMouseEvents = true
            op.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            let oview = AmbientOverlayNSView(frame: NSRect(origin: .zero, size: s.frame.size))
            op.contentView = oview
            op.setFrame(s.frame, display: true)
            op.alphaValue = 0
            op.orderFrontRegardless()

            entries[uuid] = DisplayEntry(panel: p, view: view, overlayPanel: op, overlayView: oview, screen: s)
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.3
                p.animator().alphaValue = 1
                op.animator().alphaValue = 1
            }
        }
        refreshReactive(animated: false)
    }

    /// 息屏/唤醒或外接屏瞬断重连后，macOS 会把副屏上的无边框面板推回主屏 (0,0) 导致灯效错位、边缘光带切过屏幕中间。
    /// 这里比对每块屏的最新坐标，只要偏移超过 1px 立刻对齐归位；屏幕增减时重建。
    @discardableResult
    func realignIfDrifted() -> Bool {
        guard isShown else { return false }
        var liveByUUID: [String: NSScreen] = [:]
        for s in NSScreen.screens {
            if let u = screenUUID(s) { liveByUUID[u] = s }
        }
        if Set(liveByUUID.keys) != Set(entries.keys) {
            show()
            return true
        }
        var moved = false
        for (u, s) in liveByUUID {
            guard var entry = entries[u] else { continue }
            let f = s.frame
            let pDrifted = !entry.panel.frame.equalTo(f)
            let oDrifted = !entry.overlayPanel.frame.equalTo(f)
            if pDrifted || oDrifted || !entry.screen.frame.equalTo(f) {
                entry.screen = s
                entries[u] = entry
                if pDrifted { entry.panel.setFrame(f, display: true) }
                if oDrifted { entry.overlayPanel.setFrame(f, display: true) }
                moved = true
            }
        }
        if moved { refreshReactive(animated: false) }
        return moved
    }

    /// 根据各块屏当前的场景、聚焦窗口位置与 App 主题色，平滑更新底层幕布与前景穿透灯效
    func refreshReactive(animated: Bool = true) {
        guard isShown, let model else { return }
        // 自愈：若系统悄悄挪动过任一幕布/灯效面板，立刻归位再渲染
        var liveByUUID: [String: NSScreen] = [:]
        for s in NSScreen.screens {
            if let u = screenUUID(s) { liveByUUID[u] = s }
        }
        if Set(liveByUUID.keys) != Set(entries.keys) {
            show()
            return
        }
        for (u, s) in liveByUUID {
            guard var entry = entries[u] else { continue }
            if !entry.panel.frame.equalTo(s.frame) || !entry.overlayPanel.frame.equalTo(s.frame) {
                entry.screen = s
                entries[u] = entry
                entry.panel.setFrame(s.frame, display: true)
                entry.overlayPanel.setFrame(s.frame, display: true)
            }
        }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let focusedWin = model.system.focusedWindow()
        let focusedID = focusedWin?.id
        focusedDisplayUUID = focusedWin.flatMap { model.profile.display(containing: $0.frame.center)?.uuid } ?? entries.keys.first

        for (u, entry) in entries {
            let scene = model.showingScene[u].flatMap { id in model.contexts.first { $0.id == id } }
            let st = model.stage.stage(for: u)
            // 这块屏的活跃窗口：优先系统当前聚焦的窗口（只要在这块屏上），否则取舞台当前格子的窗口
            let activeWin: WindowInfo?
            if let fw = focusedWin, model.profile.display(containing: fw.frame.center)?.uuid == u {
                activeWin = fw
            } else if let st, let id = st.slots[st.active] ?? st.windows.first {
                activeWin = model.window(id) ?? model.system.lastKnown(id)
            } else {
                activeWin = nil
            }
            // 读取最新窗口坐标（CG 全局坐标 → 屏幕内左下原点局部坐标）
            var localRect: CGRect?
            if let w = activeWin {
                let cgFrame = (w.id == focusedID ? w.frame : (model.system.frames(of: [w.id])[w.id] ?? w.frame))
                if cgFrame.width >= 100 && cgFrame.height >= 80 {
                    let nsGlobal = CGRect(x: cgFrame.minX, y: primaryH - cgFrame.maxY, width: cgFrame.width, height: cgFrame.height)
                    let local = CGRect(x: nsGlobal.minX - entry.screen.frame.minX,
                                       y: nsGlobal.minY - entry.screen.frame.minY,
                                       width: nsGlobal.width, height: nsGlobal.height)
                    if local.intersects(entry.view.bounds) { localRect = local }
                }
            }
            // 解析实际风格：单场景专属 > 按场景自动适配 > 全局设置
            let chosen = scene?.backdrop ?? look
            let effective: CurtainLook
            if chosen == .auto {
                let bundles = (scene?.members.map(\.bundleID) ?? []) + (st?.windows.compactMap { model.window($0)?.bundleID } ?? [])
                effective = CurtainLook.resolveAuto(sceneName: scene?.name, bundleIDs: bundles, focusedBundleID: activeWin?.bundleID)
            } else {
                effective = chosen
            }
            let colors = AppColorExtractor.colors(for: activeWin?.bundleID ?? scene?.members.first?.bundleID, pid: activeWin?.pid)
            var badge = ""
            if let scene {
                let mins = model.sceneFocusMinutes(on: u)
                badge = "\(scene.emoji) \(scene.name)" + (mins >= 1 ? " · 专注 \(mins)m" : "")
            } else if let w = activeWin {
                badge = "🪟 \(w.appName)"
            }
            let stObj = BackdropState(look: effective, primaryColor: colors.primary, secondaryColor: colors.secondary,
                                      activeWindowRect: localRect, sceneBadge: badge, hint: hint)
            entry.view.apply(stObj, animated: animated)
            entry.overlayView.apply(stObj, animated: animated)

            let sceneKey = "\(scene?.id ?? "none")|\(effective.rawValue)|\(activeWin?.bundleID ?? "")"
            let changed = lastSceneKey[u] != nil && lastSceneKey[u] != sceneKey
            lastEffectiveLook[u] = effective
            lastSceneKey[u] = sceneKey
            if changed && effective != .wallpaper && effective != .glass {
                triggerBurst(on: u, amount: 0.62)
            }
        }
    }

    func hide(animated: Bool = true) {
        decayTimer?.invalidate()
        decayTimer = nil
        energyByDisplay.removeAll()
        lastEffectiveLook.removeAll()
        lastSceneKey.removeAll()
        let oldPanels = entries.values.flatMap { [$0.panel, $0.overlayPanel] }
        entries.removeAll()
        guard animated else { oldPanels.forEach { $0.orderOut(nil) }; return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.24; oldPanels.forEach { $0.animator().alphaValue = 0 } }) {
            oldPanels.forEach { $0.orderOut(nil) }
        }
    }

    private func screenUUID(_ s: NSScreen) -> String? {
        guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let u = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String
    }
}

/// 版式小图标：直接用真实的几何计算画出来
struct LayoutIcon: View {
    let spec: StageSpec
    var selected = false
    var size = CGSize(width: 30, height: 20)

    var body: some View {
        let frames = StageGeometry.frames(spec, in: CGRect(origin: .zero, size: CGSize(width: size.width * 10, height: size.height * 10)), gap: 14)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
            ForEach(Array(frames.enumerated()), id: \.offset) { i, f in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i == 0 ? (selected ? Color.purple : Color.primary.opacity(0.7)) : Color.primary.opacity(selected ? 0.45 : 0.3))
                    .frame(width: f.width / 10, height: f.height / 10)
                    .offset(x: f.minX / 10, y: f.minY / 10)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// 舞台控制条：换版式、调比例、主副互换、退出
struct StageBar: View {
    @ObservedObject var model: AppModel
    var compact = false

    var body: some View {
        let cur = model.currentStage
        let _ = model.stageRevision
        VStack(alignment: .leading, spacing: 6) {
        if model.stageDisplays.count > 1 {
            let u = model.stage.currentDisplay()
            HStack(spacing: 4) {
                Image(systemName: "display.2").font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(model.stageDisplays, id: \.uuid) { d in
                    Button { model.selectStageDisplay(d.uuid) } label: {
                        Text(d.name).font(.system(size: 11, weight: d.uuid == u ? .bold : .regular))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(d.uuid == u ? Color.purple.opacity(0.3) : Color.white.opacity(0.06)))
                    }.buttonStyle(.plain).help("下面的版式只作用于这块屏幕，每块屏的舞台互不影响")
                }
                Text("各屏独立").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
        HStack(spacing: compact ? 4 : 8) {
            ForEach(StageLayout.allCases, id: \.self) { l in
                let sel = cur?.spec.layout == l
                Button { model.setStageLayout(l) } label: {
                    LayoutIcon(spec: sel ? cur!.spec : StageSpec(l), selected: sel,
                               size: compact ? CGSize(width: 24, height: 16) : CGSize(width: 30, height: 20))
                        .padding(5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(sel ? Color.purple.opacity(0.22) : Color.clear))
                }
                .buttonStyle(.plain).help(l.title)
            }
            if let spec = cur?.spec, !spec.ratioChoices.isEmpty {
                Divider().frame(height: 18)
                Button { model.cycleStageRatio() } label: {
                    Text(spec.ratioLabel).font(.system(size: 11, weight: .semibold, design: .rounded)).frame(minWidth: 30)
                }.buttonStyle(.bordered).controlSize(.small).help("切换比例")
                if spec.layout != .triple {
                    Button { model.mirrorStage() } label: { Image(systemName: "arrow.left.and.right") }
                        .buttonStyle(.bordered).controlSize(.small).help("主窗口换到另一边")
                }
                Button { model.swapStage() } label: { Image(systemName: "arrow.triangle.swap") }
                    .buttonStyle(.bordered).controlSize(.small).help("主位和副位互换")
            }
            if !compact {
                Spacer(minLength: 8)
                Button { model.exitStage() } label: { Label("退出舞台", systemImage: "xmark.circle") }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }
        }
    }
}

/// 侧栏里的舞台面板（侧栏只有 276 宽，一行放不下就分行；每个格子一行，看得清、点得到）
struct ShelfStagePanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let _ = model.stageRevision
        let u = model.stage.currentDisplay() ?? ""
        let st = model.currentStage
        VStack(alignment: .leading, spacing: 8) {
            // 第一行：哪块屏 · 撤销 · 归位
            HStack(spacing: 4) {
                if model.stageDisplays.count > 1 {
                    ForEach(model.stageDisplays, id: \.uuid) { d in
                        Button { model.selectStageDisplay(d.uuid) } label: {
                            Text(String(d.name.prefix(8))).font(.system(size: 11, weight: d.uuid == u ? .bold : .regular)).lineLimit(1)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Capsule().fill(d.uuid == u ? Color.purple.opacity(0.3) : Color.white.opacity(0.06)))
                        }.buttonStyle(.plain).help("下面的操作只作用于这块屏幕")
                    }
                } else {
                    Text("🎭 舞台").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button { model.undoStage() } label: { Image(systemName: "arrow.uturn.backward").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(model.stage.canUndo ? .primary : .tertiary).disabled(!model.stage.canUndo)
                    .help("撤销上一步（换了谁、换了版式、拖了位置）")
                Button { model.healStage() } label: {
                    Label("归位", systemImage: "sparkles").font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }.buttonStyle(.plain).help("乱了就点：每个窗口回自己的格子，跑出来的后台窗口藏回去")
            }
            // 第二行：版式
            HStack(spacing: 0) {
                ForEach(StageLayout.allCases, id: \.self) { l in
                    let sel = st?.spec.layout == l
                    Button { model.setStageLayout(l) } label: {
                        LayoutIcon(spec: sel ? st!.spec : StageSpec(l), selected: sel, size: CGSize(width: 26, height: 17))
                            .padding(5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(sel ? Color.purple.opacity(0.22) : Color.clear))
                    }
                    .buttonStyle(.plain).help(l.title).frame(maxWidth: .infinity)
                }
            }
            // 第三行：比例 · 翻转 · 互换（有的版式才有）
            if let spec = st?.spec, !spec.ratioChoices.isEmpty {
                HStack(spacing: 6) {
                    Button { model.cycleStageRatio() } label: {
                        Label(spec.ratioLabel, systemImage: "rectangle.split.2x1").font(.system(size: 11, weight: .semibold, design: .rounded))
                    }.help("换比例（也可以直接拉两个窗口中间的边）")
                    if spec.layout != .triple {
                        Button { model.mirrorStage() } label: { Image(systemName: "arrow.left.and.right") }.help("主窗口换到另一边")
                    }
                    Button { model.swapStage() } label: { Image(systemName: "arrow.triangle.swap") }.help("主位和副位互换")
                    Spacer(minLength: 0)
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            // 每个格子一行
            VStack(spacing: 3) {
                ForEach(Array((st?.slots ?? []).enumerated()), id: \.offset) { i, id in
                    slotRow(u, i, id.flatMap { model.window($0) }, locked: st?.locked.contains(i) == true, active: st?.active == i)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func slotRow(_ u: String, _ i: Int, _ w: WindowInfo?, locked: Bool, active: Bool) -> some View {
        HStack(spacing: 6) {
            Text(i == 0 ? "主" : "\(i + 1)").font(.system(size: 9, weight: .heavy, design: .rounded))
                .frame(width: 16, height: 16)
                .background(Circle().fill(i == 0 ? Color.purple.opacity(0.8) : Color.white.opacity(0.15)))
            if let w {
                Image(nsImage: appIcon(w.pid)).resizable().frame(width: 15, height: 15)
                Text(model.short(w)).font(.system(size: 11, weight: active ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
            } else {
                Text("空格子 · 点 ⟳ 选一个").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            Button { model.onPickSlot(u, i) } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                .help(w == nil ? "选一个窗口放进来" : "换一个（在屏幕上这个格子里弹出候选）")
            Button { model.toggleSlotLock(display: u, slot: i) } label: { Image(systemName: locked ? "lock.fill" : "lock.open") }
                .foregroundStyle(locked ? Color.purple : Color.secondary).help("锁住：⌘Tab 切来的窗口不会换掉它")
            if w != nil {
                Button { model.clearStageSlot(display: u, slot: i) } label: { Image(systemName: "xmark") }.help("请下台（格子空出来）")
            }
        }
        .buttonStyle(.plain).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(active && w != nil ? Color.purple.opacity(0.18) : Color.white.opacity(0.05)))
    }
}

/// 系统里和 Weft 舞台相关的几个开关（只读）
enum SystemWindowSettings {
    private static var wm: UserDefaults? { UserDefaults(suiteName: "com.apple.WindowManager") }
    /// 系统的「台前调度」
    static var stageManagerOn: Bool { wm?.bool(forKey: "GloballyEnabled") ?? false }
    /// 「点按墙纸以显示桌面」：没设过 = 默认「始终」
    static var clickWallpaperShowsDesktop: Bool { (wm?.object(forKey: "EnableStandardClickToShowDesktop") as? Bool) ?? true }
}
