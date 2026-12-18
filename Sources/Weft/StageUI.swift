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
    private var pausedDisplays = Set<String>()
    private var reduceMotion = false
    private var dragging = false
    /// 记录每块屏上次画了发光外框的窗口 ID 与矩形：窗口一旦关闭或挪动，心跳立即自愈清除残影线
    private var lastHighlighted: [String: (id: UInt32, frame: CGRect)] = [:]

    var hint = "" { didSet { if hint != oldValue && isShown { refreshReactive(animated: false) } } }
    var look: CurtainLook = .auto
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
        peekObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let b = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard b != "com.apple.finder", b != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.endPeek(reshow: true) }
        }
    }

    private func endPeek(reshow: Bool) {
        if let o = peekObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        peekObserver = nil
        guard peeking else { return }
        peeking = false
        if reshow, model?.stageActive == true, model?.settings.stageCurtain == true { show() }
    }

    /// 拖动窗口期间暂时隐去前景聚焦边框，杜绝拖窗残影
    func setDragging(_ dragging: Bool) {
        guard self.dragging != dragging else { return }
        self.dragging = dragging
        for entry in entries.values {
            entry.overlayView.setDragging(dragging)
        }
        if !dragging { refreshReactive(animated: false) }
    }

    /// 在主线程事件截取回调里只查已有状态，不扫描窗口，也不给静态幕布排队。
    var acceptsTypingPulse: Bool {
        guard let u = focusedDisplayUUID, entries[u] != nil,
              !pausedDisplays.contains(u), let effective = lastEffectiveLook[u] else { return false }
        return effective.effectsEnabled(reduceMotion: reduceMotion)
    }

    /// 收到一次全局敲字节奏（仅作能量累加，绝不读取任何按键内容）
    func pulseTyping() {
        guard acceptsTypingPulse, let u = focusedDisplayUUID else { return }
        let cur = energyByDisplay[u] ?? 0
        // 连续敲字时能量快速攀升，停手后 1.4 秒平滑回落
        let next = min(1.0, cur + (cur < 0.4 ? 0.24 : 0.14))
        energyByDisplay[u] = next
        applyEnergy(next, to: u)
        ensureDecayTimer()
    }

    /// 切场景或换风格时的轻量开场脉冲（例如流星雨瞬间掠过几颗、赛博边框闪亮一下）
    private func triggerBurst(on displayUUID: String, amount: CGFloat = 0.68) {
        guard !reduceMotion, entries[displayUUID] != nil, !pausedDisplays.contains(displayUUID) else { return }
        let next = max(energyByDisplay[displayUUID] ?? 0, amount)
        energyByDisplay[displayUUID] = next
        applyEnergy(next, to: displayUUID)
        ensureDecayTimer()
    }

    private func applyEnergy(_ energy: CGFloat, to uuid: String) {
        guard !reduceMotion, !pausedDisplays.contains(uuid), let entry = entries[uuid] else { return }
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
        for u in Array(energyByDisplay.keys) {
            let cur = energyByDisplay[u] ?? 0
            let next = cur * 0.90 - 0.012
            if next <= 0.005 {
                energyByDisplay.removeValue(forKey: u)
                applyEnergy(0, to: u)
            } else {
                energyByDisplay[u] = next
                applyEnergy(next, to: u)
            }
        }
        stopDecayIfIdle()
    }

    private func stopDecayIfIdle() {
        if energyByDisplay.isEmpty {
            decayTimer?.invalidate()
            decayTimer = nil
        }
    }

    /// 设置里换了样子：开着的话原地 GPU 平滑过渡并给一次开场脉冲预览
    func restyle(_ l: CurtainLook) {
        guard look != l else { return }
        look = l
        refreshReactive(animated: true)
    }

    func show() {
        hide(animated: false)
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
            let view = BackdropNSView(frame: NSRect(origin: .zero, size: s.frame.size))
            view.onDoubleClick = { [weak self] in self?.peekDesktop() }
            p.contentView = view
            p.setFrame(s.frame, display: true)
            p.alphaValue = 0

            let op = FreePanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            op.level = fxLevel
            op.isOpaque = false
            op.backgroundColor = .clear
            op.hasShadow = false
            op.ignoresMouseEvents = true
            op.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            let oview = AmbientOverlayNSView(frame: NSRect(origin: .zero, size: s.frame.size))
            oview.setDragging(dragging)
            op.contentView = oview
            op.setFrame(s.frame, display: true)
            op.alphaValue = 0
            entries[uuid] = DisplayEntry(panel: p, view: view, overlayPanel: op, overlayView: oview, screen: s)
        }
        // 等每块屏确认所在 Space、解析完场景样式再显示，避免在全屏 App 上闪一下。
        refreshReactive(animated: false)
    }

    /// 息屏/唤醒或外接屏瞬断重连后，macOS 会把副屏上的无边框面板推回主屏 (0,0) 导致灯效错位、边缘光带切过屏幕中间。
    /// 这里比对每块屏的最新坐标，只要偏移超过 1px 立刻对齐归位；屏幕增减时重建。
    @discardableResult
    func realignIfDrifted() -> Bool {
        refresh(animated: false, onlyIfChanged: true)
    }

    func refreshReactive(animated: Bool = true) {
        _ = refresh(animated: animated, onlyIfChanged: false)
    }

    /// 通知即时刷新，2 秒心跳只在位置、Space 或动效开关变化时才重新读取窗口。
    private func refresh(animated: Bool, onlyIfChanged: Bool) -> Bool {
        guard isShown, let model, model.stageActive, model.settings.stageCurtain else { return false }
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
        let spaces = model.system.displaySpaceSnapshot()
        // 切换中可能短暂读不到某块屏的 Space。等确认回到舞台再恢复。
        let missing = pausedDisplays.subtracting(spaces.ids.keys)
        let away = model.stage.awayDisplays(current: spaces.ids, existing: spaces.existing, fullscreen: spaces.fullscreen)
            .union(spaces.fullscreen).union(missing).intersection(entries.keys)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
        var highlightDrifted = false
        if onlyIfChanged && !lastHighlighted.isEmpty {
            let liveFrames = model.system.frames(of: Array(Set(lastHighlighted.values.map(\.id))))
            for (u, prev) in lastHighlighted where !away.contains(u) {
                guard let cur = liveFrames[prev.id] else { highlightDrifted = true; break }
                if abs(cur.minX - prev.frame.minX) > 4 || abs(cur.minY - prev.frame.minY) > 4
                    || abs(cur.width - prev.frame.width) > 4 || abs(cur.height - prev.frame.height) > 4 {
                    highlightDrifted = true
                    break
                }
            }
        }
        guard !onlyIfChanged || moved || highlightDrifted || away != pausedDisplays || reduced != reduceMotion else { return false }
        reduceMotion = reduced
        for u in away.subtracting(pausedDisplays) {
            guard let entry = entries[u] else { continue }
            entry.view.pause()
            entry.overlayView.pause()
            entry.panel.orderOut(nil)
            entry.overlayPanel.orderOut(nil)
            energyByDisplay[u] = nil
            lastSceneKey[u] = nil
            lastHighlighted[u] = nil
        }
        pausedDisplays = away
        defer { stopDecayIfIdle() }
        guard away.count < entries.count else { focusedDisplayUUID = nil; return true }

        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let focusedWin = model.system.focusedWindow()
        var activeWindows: [String: WindowInfo] = [:]
        for u in entries.keys where !away.contains(u) {
            if let st = model.stage.stage(for: u), let id = st.slots[st.active] ?? st.windows.first {
                activeWindows[u] = model.window(id) ?? model.system.lastKnown(id)
            }
        }
        // 松手时 AX 几何可能落后一拍。两屏合并为一次 WindowServer 读数，聚焦窗口也以它为准。
        var ids = Set(activeWindows.values.map(\.id))
        if let focusedWin { ids.insert(focusedWin.id) }
        let frames = model.system.frames(of: Array(ids))
        if let fw = focusedWin {
            let fwFrame = frames[fw.id] ?? fw.frame
            let u = model.profile.display(containing: fwFrame.center)?.uuid ?? fw.displayUUID
            focusedDisplayUUID = u
            // 小弹窗、对话框、固定尺寸窗、访达/系统设置等随手浮窗不画霓虹发光边框，避免关闭后屏幕中间残留亮线
            if let u, !away.contains(u), let entry = entries[u],
               shouldHighlightWindow(fw, frame: fwFrame, on: entry.screen, model: model) {
                activeWindows[u] = fw
            }
        } else {
            focusedDisplayUUID = model.stage.currentDisplay()
        }
        let clickShowsDesktop = SystemWindowSettings.clickWallpaperShowsDesktop
        for (u, entry) in entries where !away.contains(u) {
            let scene = model.showingScene[u].flatMap { id in model.contexts.first { $0.id == id } }
            let st = model.stage.stage(for: u)
            let activeWin = activeWindows[u]
            // 读取最新窗口坐标（仅当窗口当前确实在 WindowServer 上可见且属于主工作窗时才画发光外框）
            var localRect: CGRect?
            if let w = activeWin, let cgFrame = frames[w.id],
               shouldHighlightWindow(w, frame: cgFrame, on: entry.screen, model: model) {
                let nsGlobal = CGRect(x: cgFrame.minX, y: primaryH - cgFrame.maxY, width: cgFrame.width, height: cgFrame.height)
                let local = CGRect(x: nsGlobal.minX - entry.screen.frame.minX,
                                   y: nsGlobal.minY - entry.screen.frame.minY,
                                   width: nsGlobal.width, height: nsGlobal.height)
                if local.intersects(entry.view.bounds) {
                    localRect = local
                    lastHighlighted[u] = (w.id, cgFrame)
                } else {
                    lastHighlighted[u] = nil
                }
            } else {
                lastHighlighted[u] = nil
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
            entry.panel.ignoresMouseEvents = effective == .wallpaper && !clickShowsDesktop
            let colors = AppColorExtractor.colors(for: activeWin?.bundleID ?? scene?.members.first?.bundleID, pid: activeWin?.pid)
            var badge = ""
            if let scene {
                let mins = model.sceneFocusMinutes(on: u)
                badge = "\(scene.emoji) \(scene.name)" + (mins >= 1 ? " · 专注 \(mins)m" : "")
            } else if let w = activeWin {
                badge = "🪟 \(w.appName)"
            }
            let stObj = BackdropState(look: effective, primaryColor: colors.primary, secondaryColor: colors.secondary,
                                      activeWindowRect: localRect, sceneBadge: badge, hint: hint, reduceMotion: reduced)
            entry.view.apply(stObj, animated: animated && !reduced)
            entry.overlayView.apply(stObj, animated: animated && !reduced)
            for panel in [entry.panel, entry.overlayPanel] where !panel.isVisible {
                panel.orderFrontRegardless()
                if reduced { panel.alphaValue = 1 }
                else { NSAnimationContext.runAnimationGroup { $0.duration = 0.3; panel.animator().alphaValue = 1 } }
            }

            let sceneKey = "\(scene?.id ?? "none")|\(effective.rawValue)|\(activeWin?.bundleID ?? "")"
            let changed = lastSceneKey[u] != nil && lastSceneKey[u] != sceneKey
            lastEffectiveLook[u] = effective
            lastSceneKey[u] = sceneKey
            if !stObj.effectsEnabled { energyByDisplay[u] = nil }
            else if changed { triggerBurst(on: u, amount: 0.62) }
        }
        return true
    }

    func hide(animated: Bool = true) {
        endPeek(reshow: false)
        decayTimer?.invalidate()
        decayTimer = nil
        energyByDisplay.removeAll()
        pausedDisplays.removeAll()
        lastEffectiveLook.removeAll()
        lastSceneKey.removeAll()
        lastHighlighted.removeAll()
        for entry in entries.values {
            entry.view.pause()
            entry.overlayView.pause()
        }
        let oldPanels = entries.values.flatMap { [$0.panel, $0.overlayPanel] }
        entries.removeAll()
        let releasePanels: ([NSPanel]) -> Void = { panels in
            for p in panels {
                p.orderOut(nil)
                p.close()
                p.contentView = nil
            }
        }
        guard animated && !reduceMotion else { releasePanels(oldPanels); return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.24; oldPanels.forEach { $0.animator().alphaValue = 0 } }) {
            MainActor.assumeIsolated { releasePanels(oldPanels) }
        }
    }

    private func shouldHighlightWindow(_ w: WindowInfo, frame: CGRect, on screen: NSScreen, model: AppModel) -> Bool {
        guard model.stage.stageable(w),
              w.fixedSize != true,
              !model.stage.companions.contains(w.id) else { return false }
        let minW = max(560, screen.visibleFrame.width * 0.36)
        let minH = max(420, screen.visibleFrame.height * 0.40)
        return frame.width >= minW && frame.height >= minH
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

/// 窗口抽屉内按屏列出舞台格子，每格一行。
struct ShelfStagePanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let _ = model.stageRevision
        let u = model.stage.currentDisplay() ?? ""
        let st = model.currentStage
        VStack(alignment: .leading, spacing: 8) {
            // 只选目标屏和窗口，版式由命令栏的版式盘管理。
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
