import AppKit
import SwiftUI
import WeftCore

// MARK: - 场景工坊
//
// 场景按屏幕和固定顺序展示。AI 只在用户提交要求后生成草案，试摆与新建独立确认。

@MainActor
final class StudioState: ObservableObject {
    @Published var selected: String?
    @Published var search = ""
    @Published var organizeRequest = ""
    @Published var focusDraft = false
    @Published var previewDisplay: String?
    /// 正在给第几格挑窗口（工作台里盖一层挑选面板）
    @Published var pickSlot: Int?
    /// 这次挑的窗口是叠上去（不是换掉）
    @Published var pickStack = false
}

@MainActor
final class SceneStudio {
    let model: AppModel
    let state = StudioState()
    private var window: NSWindow?

    init(model: AppModel) { self.model = model }

    func close() { window?.close() }

    func show(select id: String? = nil, new: Bool = false, draft: Bool = false) {
        if draft { state.pickSlot = nil }
        model.refresh(captureThumbs: false)
        if new, let created = model.createScene() { state.selected = created }
        else if let id { state.selected = id }
        if state.selected == nil || !model.scenes.contains(where: { $0.id == state.selected }) {
            let u = model.stage.currentDisplay() ?? model.profile.main?.uuid
            state.selected = u.flatMap { model.displayScenes(for: $0).entries.first?.id } ?? model.orderedScenes.scenes.first?.id
        }
        if state.previewDisplay.flatMap({ model.profile.display(uuid: $0) }) == nil {
            state.previewDisplay = model.stage.currentDisplay() ?? model.profile.main?.uuid
        }
        model.refreshThumbnails(model.windows.map(\.id), maxWidth: 360, animated: true)
        if window == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.title = "Weft 场景工坊"
            w.isReleasedWhenClosed = false
            let h = NSHostingView(rootView: StudioView(model: model, state: state))
            w.contentView = h
            hosting = h
            w.setContentSize(NSSize(width: 1180, height: 760))
            w.minSize = NSSize(width: 980, height: 620)
            w.center()
            window = w
            let nc = NotificationCenter.default
            nc.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.model.cancelOrganizer(from: .studio)
                    self?.state.organizeRequest = ""
                }
            }
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.thaw() }
            }
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: w, queue: .main) { [weak self] _ in
                // 稍等一下：右键菜单、挑选面板这类一闪而过的失焦不冻
                MainActor.assumeIsolated { self?.freezeSoon() }
            }
        }
        thaw()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        state.focusDraft = draft
    }

    // MARK: 不在前台时冻住
    //
    // 工作台整窗是 SwiftUI，舞台、窗口列表、缩略图一变就整个重画。你在别的窗口干活时它开在旁边，
    // 空闲也会占 CPU。所以失焦后换成一张截图（看起来一样），鼠标移进来或点回来再换回活的界面。

    private var hosting: NSHostingView<StudioView>?
    private var frozen = false

    private func freezeSoon() {
        let t = Timer(timeInterval: 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.freeze() } }
        RunLoop.main.add(t, forMode: .common)
    }

    private func freeze() {
        guard !frozen, let w = window, let h = hosting, !w.isKeyWindow else { return }
        // 鼠标还在工作台上（比如正在从侧栏往这里看）就先不冻
        if w.isVisible && w.frame.contains(NSEvent.mouseLocation) { return }
        let snap = FrozenView(frame: h.frame)
        if w.isVisible, h.bounds.width > 0, let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds) {
            h.cacheDisplay(in: h.bounds, to: rep)
            let img = NSImage(size: h.bounds.size)
            img.addRepresentation(rep)
            snap.image = img
        }
        snap.onWake = { [weak self] in self?.thaw() }
        let frame = w.frame
        w.contentView = snap
        w.setFrame(frame, display: false)
        frozen = true
    }

    private func thaw() {
        guard frozen, let w = window, let h = hosting else { return }
        frozen = false
        let frame = w.frame
        w.contentView = h
        w.setFrame(frame, display: true)
    }
}

/// 工作台失焦时的截图：鼠标一进来就换回活的界面
final class FrozenView: NSImageView {
    var onWake: () -> Void = {}
    override init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleNone
        imageAlignment = .alignTopLeft
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { onWake() }
    override func mouseDown(with event: NSEvent) { onWake() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct StudioView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: StudioState
    @FocusState private var listFocused: Bool
    @State private var dropTarget: String?

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            editor.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            library.frame(width: 290)
        }
        .padding(.top, 28)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay { picker }
        .onChange(of: state.selected) { _, _ in state.pickSlot = nil }
    }

    /// 点一格 → 盖一层挑选面板（就在工作台窗口里，输入框点得动、能直接打字）
    @ViewBuilder var picker: some View {
        if let i = state.pickSlot, let c = current {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { state.pickSlot = nil }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(state.pickStack ? "叠到「\(c.emoji) \(c.name)」第 \(i + 1) 格的上面" : "放进「\(c.emoji) \(c.name)」的第 \(i + 1) 格").font(.system(size: 14, weight: .bold))
                        Spacer()
                        Button { state.pickSlot = nil } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 16)) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
                    }
                    WindowPickList(model: model, pick: { w in
                        state.pickSlot = nil
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            if state.pickStack { model.stackSceneSlot(c.id, i, w) } else { model.setSceneSlot(c.id, i, w) }
                        }
                    }, pickApp: state.pickStack ? nil : { a in
                        state.pickSlot = nil
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.setSceneSlotApp(c.id, i, bundleID: a.id) }
                    })
                }
                .padding(14)
                .frame(width: 420, height: 520)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.purple.opacity(0.5), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
            }
            .transition(.opacity)
        }
    }

    var current: WorkContext? { model.contexts.first { $0.id == state.selected } }

    /// 场景按所属的屏分组：笔记本、扩展屏1…，没归屏的放最后
    var groups: [(title: String, scenes: [DisplaySceneEntry])] {
        let present = Set(model.profile.roleMap.keys)
        let roles = Set(model.scenes.compactMap(\.home)).union(present).sorted { DisplayProfile.roleOrder($0) < DisplayProfile.roleOrder($1) }
        var out: [(String, [DisplaySceneEntry])] = roles.compactMap { r in
            let list = model.sceneEntries(inRole: r)
            guard !list.isEmpty || present.contains(r) else { return nil }
            let d = model.profile.display(forRole: r)
            return ("\(DisplayProfile.roleName(r))\(d.map { $0.isBuiltin ? "" : " · \($0.name.prefix(12))" } ?? " · 没接")", list)
        }
        let loose = model.sceneEntries(inRole: nil)
        if !loose.isEmpty { out.append(("还没归屏", loose)) }
        return out
    }

    // MARK: 左：场景列表

    private var sceneRows: some View {
        let sections = groups
        return VStack(spacing: 4) {
            ForEach(sections, id: \.title) { g in
                Text(g.title).font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6).padding(.horizontal, 4)
                ForEach(g.scenes) { entry in
                    if let number = entry.number {
                        sceneRow(entry)
                            .contextMenu {
                                Button("移到本屏首位") { model.pinSceneToTop(entry.id, inRole: entry.scene.home) }
                                    .disabled(number == 1)
                            }
                            .dropDestination(for: String.self) { items, _ in
                                guard items.count == 1, let payload = items.first, payload.hasPrefix("scene:") else { return false }
                                let id = String(payload.dropFirst("scene:".count))
                                return model.moveScene(id, toIndex: number - 1, inRole: entry.scene.home)
                            } isTargeted: { over in
                                if over { dropTarget = entry.id }
                                else if dropTarget == entry.id { dropTarget = nil }
                            }
                    } else { sceneRow(entry) }
                }
            }
        }
        .focusable().focused($listFocused).focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.intersection([.option, .control, .command, .shift]) == .option,
                  state.pickSlot == nil, let c = current, c.home != nil, c.autoSolo != true else { return .ignored }
            model.moveSceneByOffset(c.id, delta: press.key == .upArrow ? -1 : 1, inRole: c.home)
            return .handled
        }
    }

    private func sceneRow(_ entry: DisplaySceneEntry) -> some View {
        let c = entry.scene
        let selected = state.selected == c.id
        let on = model.showingOn(c.id)
        return HStack(spacing: 5) {
            if let n = entry.number {
                HStack(spacing: 3) {
                    Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(String(format: "%02d", n)).font(.system(size: 12, weight: .bold, design: .monospaced))
                }
                .padding(.vertical, 5).contentShape(Rectangle())
                .draggable("scene:\(c.id)") { Text("\(n)  \(c.emoji) \(c.name)").padding(6) }
                .help("拖到同屏的另一行调序，或选中后按 ⌥↑ / ⌥↓")
            }
            Text(c.emoji).font(.system(size: 15))
            VStack(alignment: .leading, spacing: 1) {
                Text(c.name).font(.system(size: 12, weight: selected ? .bold : .medium)).lineLimit(1)
                let badge = c.autoSolo == true ? "自动" : c.plan?.first?.layout.title ?? ""
                Text("\(badge) · \(entry.availability.label)").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.linkGroup(of: c.id) != nil { Text("🔗").font(.system(size: 10)).help("普通切换时带上绑定屏") }
            if let on {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                    .help("正在\(model.profile.display(uuid: on)?.name ?? "屏幕")上显示")
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.25) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(dropTarget == c.id ? Color.accentColor : .clear))
        .contentShape(Rectangle())
        .onTapGesture { state.selected = c.id; listFocused = true }
        .id(c.id)
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("场景").font(.system(size: 18, weight: .heavy, design: .rounded)).padding(.horizontal, 14)
            Text("拖动编号或按 ⌥↑ / ⌥↓ 调整本屏顺序，右键可移到首位。换屏请用「属于」。").font(.system(size: 10)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).fixedSize(horizontal: false, vertical: true)
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 4) {
                    sceneRows
                    if !model.trash.isEmpty {
                        HStack {
                            Text("🗑 最近收掉的（7 天内能找回）").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                            Spacer()
                            Button("清空") { model.purgeTrash() }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary)
                        }.padding(.top, 10).padding(.horizontal, 4)
                        ForEach(model.trash.reversed()) { c in
                            HStack(spacing: 6) {
                                Text(c.emoji).font(.system(size: 13))
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(c.name).font(.system(size: 11)).lineLimit(1)
                                    Text(c.plan?.first?.members.filter { !$0.bundleID.isEmpty }.map { model.appName(bundleID: $0.bundleID) }.joined(separator: " + ") ?? "")
                                        .font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Button("找回") { model.restoreScene(c.id) }.controlSize(.small)
                            }.padding(.horizontal, 10).padding(.vertical, 3)
                        }
                    }
                    Group {
                        Text("🪶 随手窗口（不进场景、切场景不藏）").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10).padding(.horizontal, 4)
                        if model.settings.floatingApps.isEmpty {
                            Text("右键点窗口，手动设为随手窗口。原场景计划会保留，取消随手后可重新切回。").font(.system(size: 10)).foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
                        }
                        ForEach(model.settings.floatingApps, id: \.self) { b in
                            HStack(spacing: 6) {
                                Text("🪶")
                                Text(model.appName(bundleID: b)).font(.system(size: 11)).lineLimit(1)
                                Spacer(minLength: 0)
                                Button { model.setFloating(b, false) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary).help("不再随手：又能放进场景")
                            }
                            .font(.system(size: 10)).padding(.horizontal, 10).padding(.vertical, 4)
                        }
                    }
                    if !model.combos.isEmpty {
                        Text("组合（打开联动 = 一起切）").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10).padding(.horizontal, 4)
                        ForEach(model.combos) { combo in
                            HStack(spacing: 6) {
                                Text(combo.emoji)
                                Text(combo.name).font(.system(size: 11)).lineLimit(1)
                                Spacer(minLength: 0)
                                Toggle("联动", isOn: Binding(get: { combo.isLinked }, set: { model.setLinked(combo.id, $0) }))
                                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                                    .help("打开后：切到组合里任何一个场景，别的屏跟着切")
                                Button { model.applyCombo(combo) } label: { Image(systemName: "play.fill") }.buttonStyle(.plain).help("摆出来")
                                Button { model.deleteSceneOrCombo(combo.id) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary).help("删除组合")
                            }
                            .font(.system(size: 10)).padding(.horizontal, 10).padding(.vertical, 4)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .onChange(of: state.selected, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
            .onChange(of: model.sceneOrder) { _, _ in if let id = state.selected { proxy.scrollTo(id) } }
            }
            VStack(spacing: 6) {
                Button { if let id = model.createScene(on: state.previewDisplay) { state.selected = id } } label: { Label("新场景", systemImage: "plus").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                let cleanup = model.autoSoloCleanup
                if !cleanup.ids.isEmpty || cleanup.skipped > 0 {
                    Button { model.clearAllAutoSolos() } label: {
                        Label("清理 \(cleanup.ids.count) 个旧临时场景", systemImage: "sparkles.rectangle.stack")
                            .font(.system(size: 11)).frame(maxWidth: .infinity)
                    }
                    .controlSize(.small).disabled(cleanup.ids.isEmpty)
                    if cleanup.skipped > 0 {
                        Text("已保护 \(cleanup.skipped) 个显示中、唤醒中或组合引用的场景")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(model.organizing ? "正在生成场景草案…" : "生成场景草案").font(.system(size: 11, weight: .semibold))
                        Spacer()
                        Button("AI 排布建议") {
                            NotificationCenter.default.post(name: .init("WeftOpenArrange"), object: nil)
                        }.buttonStyle(.link).font(.system(size: 11))
                        .help("按需向所选模型请求排布建议，可先试摆")
                    }.padding(.top, 4)
                    AIAskBox(model: model, request: $state.organizeRequest, focusRequested: $state.focusDraft)
                        .help("回车或点箭头发送窗口信息和分组要求。生成草案后可试摆，确认新建才会保存。")
                }
                if let p = model.proposal, !p.isEmpty {
                    if let sm = model.deskSummary { Text(sm).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(p, id: \.name) { prop in
                                HStack(spacing: 4) {
                                    Text("\(prop.emoji) \(prop.name)").font(.system(size: 11, weight: .medium)).lineLimit(1)
                                    if prop.scenes.count > 1 { Text("🔗").font(.system(size: 9)).help("保存为多屏联动场景") }
                                    Spacer(minLength: 0)
                                    Button { model.tryProposal(prop) } label: { Image(systemName: "eye") }.buttonStyle(.plain).help("试摆草案")
                                    Button { model.dropProposal(prop.name) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary).help("移除这份草案")
                                }
                                .help(prop.reason)
                            }
                            FloatingSuggestion(model: model)
                        }
                    }
                    .frame(maxHeight: 166)
                    .scrollBounceBehavior(.basedOnSize)
                    Button("放弃草案") { model.discardProposal() }.buttonStyle(.link).controlSize(.small)
                    Button { if let id = model.acceptProposal() { state.selected = id } } label: {
                        Text("新建 \(p.flatMap(\.scenes).count) 个场景").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                }
                if let m = model.aiMessage { Text(m).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(12)
        }
    }

    // MARK: 中：编辑

    @ViewBuilder var editor: some View {
        if let c = current, let pl = c.plan?.first {
            VStack(alignment: .leading, spacing: 16) {
                NameRow(model: model, scene: c)
                HStack(spacing: 6) {
                    ForEach(StageLayout.allCases, id: \.self) { l in
                        let sel = pl.layout == l
                        Button { model.setSceneLayout(c.id, l) } label: {
                            VStack(spacing: 4) {
                                LayoutIcon(spec: sel ? pl.spec : StageSpec(l), selected: sel, size: CGSize(width: 36, height: 24))
                                Text(l.title).font(.system(size: 10, weight: sel ? .bold : .regular))
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(sel ? Color.purple.opacity(0.25) : Color.white.opacity(0.04)))
                        }.buttonStyle(.plain)
                    }
                    if !pl.spec.ratioChoices.isEmpty {
                        Button { model.cycleSceneRatio(c.id) } label: { Label(pl.spec.ratioLabel, systemImage: "rectangle.split.2x1") }
                            .controlSize(.small).help("换比例")
                    }
                    Spacer()
                    Picker("背景", selection: Binding(
                        get: { c.backdrop?.rawValue ?? "global" },
                        set: { v in model.setSceneBackdrop(c.id, v == "global" ? nil : CurtainLook(rawValue: v)) })) {
                        Text("跟随全局").tag("global")
                        Divider()
                        ForEach(CurtainLook.allCases.filter { $0 != .auto }, id: \.rawValue) { l in
                            Text("\(l.emoji) \(l.title)").tag(l.rawValue)
                        }
                    }.frame(width: 165).controlSize(.small).help("为这个场景指定专属背景氛围（切到它时自动生效）")
                    if c.home == nil || model.profile.displays.count > 1 || c.home.map({ model.profile.display(forRole: $0) == nil }) == true {
                        let roles = Set(model.profile.roleMap.keys).union([c.home].compactMap { $0 }).sorted { DisplayProfile.roleOrder($0) < DisplayProfile.roleOrder($1) }
                        Picker("属于", selection: Binding(get: { c.home ?? "" }, set: { r in
                            if model.moveScene(c.id, to: r), let u = model.profile.display(forRole: r)?.uuid { state.previewDisplay = u }
                        })) {
                            if c.home == nil { Text("还没归屏").tag("") }
                            ForEach(roles, id: \.self) { r in
                                let d = model.profile.display(forRole: r)
                                Text(DisplayProfile.roleName(r) + (d.map { $0.isBuiltin ? "" : " · \($0.name.prefix(12))" } ?? "（没接）")).tag(r)
                            }
                        }.frame(width: 220).controlSize(.small).help("这个场景只出现在这块屏的切换器里")
                    }
                }
                BindRow(model: model, scene: c)
                GeometryReader { g in
                    let d = model.homeDisplay(c).flatMap { model.profile.display(uuid: $0) } ?? state.previewDisplay.flatMap { model.profile.display(uuid: $0) } ?? model.profile.main
                    let aspect = d.map { $0.visible.width / max($0.visible.height, 1) } ?? 1.6
                    let w = min(g.size.width, g.size.height * aspect), h = w / aspect
                    SceneCanvas(model: model, scene: c, size: CGSize(width: w, height: h), onPick: { state.pickStack = false; state.pickSlot = $0 },
                                onStack: { state.pickStack = true; state.pickSlot = $0 })
                        .frame(width: g.size.width, height: g.size.height)
                }
                HStack(spacing: 8) {
                    if let on = model.sceneShowing(c) {
                        Label("正摆在\(model.profile.display(uuid: on).map { $0.isBuiltin ? "笔记本" : $0.name } ?? "")上 · 这里改了屏幕立刻跟着变", systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 11)).foregroundStyle(.green)
                    } else {
                        Text("从右边把窗口拖进格子；点一格也能挑 · 拖到格子底下那一条上 = 叠上去").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    // 摆到它自己的屏；所属的屏没接时可以临时摆到别的屏（不改归属，插回来自动回去）
                    let wake = model.sceneDormant(c)
                    if let u = model.homeDisplay(c) {
                        Button { model.switchScene(c, on: u, wakeDormant: wake) } label: {
                            Label("\(wake ? "唤醒并" : "")摆到\(model.role(of: u).map(DisplayProfile.roleName) ?? "")", systemImage: model.role(of: u) == DisplayProfile.laptopRole ? "laptopcomputer" : "display")
                        }
                        .buttonStyle(.borderedProminent).tint(.purple)
                    } else {
                        ForEach(model.profile.displays, id: \.uuid) { d in
                            Button { model.switchScene(c, on: d.uuid, wakeDormant: wake) } label: {
                                Label("\(wake ? "唤醒并" : "")\(c.home == nil ? "" : "临时")摆到\(model.role(of: d.uuid).map(DisplayProfile.roleName) ?? d.name)", systemImage: d.isBuiltin ? "laptopcomputer" : "display")
                            }
                            .buttonStyle(.borderedProminent).tint(.purple)
                        }
                    }
                }
            }
            .padding(22)
        } else {
            VStack(spacing: 14) {
                Text("🎬").font(.system(size: 48))
                Text("先建几个场景").font(.system(size: 20, weight: .bold))
                Text("把同屏一起使用的窗口存成场景，例如「写代码」可放编辑器、终端和网页。\n建好后，\(model.settings.sceneHint)。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                HStack {
                    Button("新建一个") { state.selected = model.createScene(on: state.previewDisplay) }.controlSize(.large)
                    Button("生成场景草案") { model.organize(request: state.organizeRequest, from: .studio) }.controlSize(.large).buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 右：窗口库

    var library: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("窗口").font(.system(size: 14, weight: .bold))
            Text("拖进中间的格子 · 搜得到没开的 App").font(.system(size: 10)).foregroundStyle(.secondary)
            TextField("搜索（支持拼音）", text: $state.search).textFieldStyle(.roundedBorder)
            ScrollView {
                let inScene = Set(current.map { model.sceneSlots($0).compactMap { $0.window?.id } } ?? [])
                let list = state.search.isEmpty ? model.mruOrder() : FuzzyMatcher.rank(model.windows, query: state.search)
                let apps = state.search.isEmpty ? [] : AppCatalog.shared.search(state.search, windows: model.windows, limit: 6)
                if !apps.isEmpty, let c = current {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("App（现在没有窗口）· 点一下放进第一个空格").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                        ForEach(apps) { a in
                            Button {
                                let ms = c.plan?.first?.members ?? []
                                let slots = c.plan?.first?.layout.slots ?? 1
                                let j = ms.firstIndex { $0.bundleID.isEmpty } ?? (ms.count < slots ? ms.count : slots - 1)
                                withAnimation { model.setSceneSlotApp(c.id, j, bundleID: a.id) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(nsImage: a.icon).resizable().frame(width: 18, height: 18)
                                    Text(a.name).font(.system(size: 12)).lineLimit(1)
                                    Spacer()
                                    Text(a.running ? "开着" : "没开").font(.system(size: 9)).foregroundStyle(.secondary)
                                }.padding(.vertical, 3).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.padding(.bottom, 6)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                    ForEach(list) { w in
                        LibraryCard(model: model, window: w, used: inScene.contains(w.id))
                            .draggable(String(w.id))
                            .contextMenu {
                                if model.isFloating(w.bundleID) {
                                    Button("不再随手：\(w.appName) 又能放进场景") { model.setFloating(w.bundleID, false) }
                                } else {
                                    Button("🪶 把 \(w.appName) 设成随手窗口") { model.setFloating(w.bundleID, true) }
                                }
                            }
                    }
                }
            }
        }
        .padding(14)
    }
}

struct NameRow: View {
    @ObservedObject var model: AppModel
    let scene: WorkContext
    @State private var name = ""
    @State private var emoji = ""
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 10) {
            TextField("", text: $emoji).font(.system(size: 26)).frame(width: 46).multilineTextAlignment(.center)
                .textFieldStyle(.plain).onSubmit(save)
            TextField("场景名字", text: $name).font(.system(size: 22, weight: .bold)).textFieldStyle(.plain).onSubmit(save)
            Spacer()
            Button(role: .destructive) {
                if confirmDelete { model.deleteSceneOrCombo(scene.id) } else { confirmDelete = true }
            } label: { Label(confirmDelete ? "再点一次删除" : "删除", systemImage: "trash") }
                .controlSize(.small)
        }
        .onAppear { load() }
        .onChange(of: scene.id) { load() }
        .onChange(of: name) { save() }
        .onChange(of: emoji) { save() }
    }

    func load() { name = scene.name; emoji = scene.emoji; confirmDelete = false }
    func save() { model.setSceneName(scene.id, name: name, emoji: emoji) }
}

/// 场景的样子：每一格都能接住拖过来的窗口，点一下从列表挑
struct SceneCanvas: View {
    @ObservedObject var model: AppModel
    let scene: WorkContext
    let size: CGSize
    var onPick: (Int) -> Void = { _ in }
    var onStack: (Int) -> Void = { _ in }

    var body: some View {
        let spec = scene.plan?.first?.spec ?? StageSpec(.focus)
        let slots = model.sceneSlots(scene)
        let k: CGFloat = 10
        let frames = StageGeometry.frames(spec, in: CGRect(x: 0, y: 0, width: size.width * k, height: size.height * k), gap: 90)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16).fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.08)], startPoint: .top, endPoint: .bottom))
            ForEach(Array(frames.enumerated()), id: \.offset) { i, f in
                SlotCell(model: model, sceneID: scene.id, index: i, slot: i < slots.count ? slots[i] : nil,
                         size: CGSize(width: f.width / k, height: f.height / k), under: model.sceneStack(scene, i),
                         onPick: { onPick(i) }, onStack: { onStack(i) })
                    .offset(x: f.minX / k, y: f.minY / k)
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.12)))
    }
}

struct SlotCell: View {
    @ObservedObject var model: AppModel
    let sceneID: String
    let index: Int
    let slot: AppModel.SceneSlot?
    let size: CGSize
    /// 这一格下面压着的（从最底下开始）
    var under: [(member: WorkContext.Member, window: WindowInfo?)] = []
    var onPick: () -> Void = {}
    var onStack: () -> Void = {}
    @State private var targeted = false
    @State private var hover = false
    @State private var stackTargeted = false
    @State private var editingRule = false
    @State private var ruleKeyword = ""
    @State private var ruleAppOnly = false

    /// 格子底下的一条：压在下面的窗口（点一下拿掉），和「叠一个」。把窗口拖到这一条上 = 叠上去；拖到格子别处 = 换掉
    var stackStrip: some View {
        HStack(spacing: 5) {
            Image(systemName: "square.stack.3d.up.fill").font(.system(size: 10))
            ForEach(Array(under.enumerated()), id: \.offset) { k, it in
                Button { model.unstackSceneSlot(sceneID, index, k) } label: {
                    Group {
                        if let w = it.window { Image(nsImage: appIcon(w.pid)).resizable() }
                        else { Image(systemName: "questionmark.app.dashed").resizable().foregroundStyle(.secondary) }
                    }.frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("压在下面：\(it.window.map { model.windowName($0) } ?? "「\(DemoMode.on ? model.appName(bundleID: it.member.bundleID) : it.member.title)」已关闭") · 点一下拿掉")
            }
            if under.count < DisplayStage.maxStack - 1 {
                Button { onStack() } label: {
                    Text(stackTargeted ? "松手叠上去" : under.isEmpty ? "＋ 叠一个" : "＋").font(.system(size: 10, weight: .semibold))
                }.buttonStyle(.plain).help("再叠一个窗口到这一格：它在最上面，现在这个压到下面。也可以把右边的窗口直接拖到这一条上")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(stackTargeted ? Color.purple : Color.black.opacity(0.6)))
        .overlay(Capsule().strokeBorder(stackTargeted ? Color.white : Color.white.opacity(0.25), lineWidth: 1))
        .contentShape(Capsule())
        .dropDestination(for: String.self) { items, _ in
            guard let s = items.first, let id = UInt32(s), let w = model.window(id) else { return false }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.stackSceneSlot(sceneID, index, w) }
            return true
        } isTargeted: { stackTargeted = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(8)
    }

    var body: some View {
        let w = slot?.window
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(targeted ? Color.purple.opacity(0.4) : Color.white.opacity(0.06))
            if let w, let t = model.thumbs[w.id] {
                Image(nsImage: t).resizable().aspectRatio(contentMode: .fill).frame(width: size.width, height: size.height, alignment: .top).clipped()
                    .opacity(targeted ? 0.3 : (slot?.elsewhere == true ? 0.4 : 0.9))
            }
            VStack(spacing: 6) {
                if let w {
                    Image(nsImage: appIcon(w.pid)).resizable().frame(width: 34, height: 34).shadow(radius: 4)
                    Text(model.windowName(w)).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Color.black.opacity(0.55)))
                    if slot?.elsewhere == true {
                        Text("在别的系统桌面上").font(.system(size: 9, weight: .bold)).foregroundStyle(.orange)
                    }
                    if let m = slot?.member, let ruleText = ruleBadge(m) {
                        Text(ruleText).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.purple.opacity(0.75)))
                    }
                } else if let m = slot?.member, !m.bundleID.isEmpty {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: m.bundleID) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 34, height: 34).opacity(0.7)
                    }
                    Text("\(model.appName(bundleID: m.bundleID)) · 现在没开").font(.system(size: 11, weight: .semibold))
                    if let ruleText = ruleBadge(m) {
                        Text(ruleText).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.purple.opacity(0.6)))
                    } else {
                        Text(model.settings.autoLaunchMissing ? "摆这个场景时自动打开" : "手动打开后自动补位")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "plus.rectangle.on.rectangle").font(.system(size: 22, weight: .light))
                    Text("拖一个窗口进来，或点这里挑").font(.system(size: 11))
                }
            }
            .foregroundStyle(.white).padding(8)
            Text(index == 0 ? "主" : "\(index + 1)").font(.system(size: 10, weight: .heavy, design: .rounded))
                .frame(width: 20, height: 20).background(Circle().fill(index == 0 ? Color.purple : Color.white.opacity(0.2)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(8)
            if hover && (w != nil || slot?.member.bundleID.isEmpty == false) {
                Button { model.setSceneSlot(sceneID, index, nil) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 18)) }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
                    .help(under.isEmpty ? "这一格空出来" : "拿掉最上面这个，下面压着的顶上来")
            }
            if w != nil, size.width >= 150, size.height >= 110 { stackStrip }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(targeted ? Color.purple : .white.opacity(hover ? 0.35 : 0.15),
                                                                  style: StrokeStyle(lineWidth: targeted ? 3 : 1, dash: w == nil ? [6, 4] : [])))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { onPick() }
        .contextMenu {
            if let m = slot?.member, !m.bundleID.isEmpty {
                Button(m.appOnly ? "取消「仅按 App 匹配」" : "📌 仅按 App 匹配（单窗软件最稳）") {
                    model.setSceneSlotRule(sceneID, index, keyword: nil, appOnly: !m.appOnly)
                }
                Button("🏷 设置标题关键词匹配规则…") {
                    ruleKeyword = m.keyword ?? ""
                    ruleAppOnly = m.appOnly
                    editingRule = true
                }
                if m.hasRule {
                    Button("清除匹配规则") {
                        model.setSceneSlotRule(sceneID, index, keyword: nil, appOnly: false)
                    }
                }
                Divider()
                Button("移除这一格") { model.setSceneSlot(sceneID, index, nil) }
            }
        }
        .popover(isPresented: $editingRule) {
            VStack(alignment: .leading, spacing: 10) {
                Text("声明式匹配规则").font(.system(size: 13, weight: .bold))
                Text("重启或切换标签页后，按规则稳定认回该窗口，不再错配。").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("标题包含关键词（如：AI、工作、weft）", text: $ruleKeyword).textFieldStyle(.roundedBorder)
                    .disabled(ruleAppOnly)
                Toggle("不看标题，仅按 App 匹配（适合单窗口 App）", isOn: $ruleAppOnly).font(.system(size: 12))
                HStack {
                    Spacer()
                    Button("取消") { editingRule = false }
                    Button("保存") {
                        model.setSceneSlotRule(sceneID, index, keyword: ruleKeyword, appOnly: ruleAppOnly)
                        editingRule = false
                    }.buttonStyle(.borderedProminent).tint(.purple)
                }
            }
            .padding(14).frame(width: 280)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let s = items.first, let id = UInt32(s), let w = model.window(id) else { return false }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.setSceneSlot(sceneID, index, w) }
            return true
        } isTargeted: { targeted = $0 }
    }

    private func ruleBadge(_ m: WorkContext.Member) -> String? {
        if let kw = m.keyword { return "规则：含「\(kw)」" }
        if m.appOnly { return "规则：按 App" }
        return nil
    }
}

struct WindowPickList: View {
    @ObservedObject var model: AppModel
    var pick: (WindowInfo) -> Void
    /// 没开着的 App 也能挑，启动后补位。
    var pickApp: ((AppEntry) -> Void)? = nil
    @State private var q = ""
    var apps: [AppEntry] { pickApp == nil || q.isEmpty ? [] : AppCatalog.shared.search(q, windows: model.windows, limit: 6) }
    @FocusState private var searching: Bool
    var list: [WindowInfo] { Array((q.isEmpty ? model.mruOrder() : FuzzyMatcher.rank(model.windows, query: q)).prefix(40)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("搜索窗口（支持拼音）", text: $q).textFieldStyle(.roundedBorder)
                .focused($searching)
                .onAppear { DispatchQueue.main.async { searching = true } }
                .onSubmit { if let w = list.first { pick(w) } else if let a = apps.first { pickApp?(a) } }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(apps) { a in
                        Button { pickApp?(a) } label: {
                            HStack(spacing: 8) {
                                Image(nsImage: a.icon).resizable().frame(width: 18, height: 18)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(a.name).font(.system(size: 12)).lineLimit(1)
                                    let hint = model.settings.autoLaunchMissing ? "摆这个场景时自动打开" : "手动打开后自动补位"
                                    Text(a.running ? "开着，但现在没有窗口 · 放进来，有窗口了自动补上" : "没开 · \(hint)")
                                        .font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("App").font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(Color.purple.opacity(0.3)))
                            }
                            .padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    ForEach(list) { w in
                        Button { pick(w) } label: {
                            HStack(spacing: 8) {
                                Image(nsImage: appIcon(w.pid)).resizable().frame(width: 18, height: 18)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(model.windowName(w)).font(.system(size: 12)).lineLimit(1)
                                    Text(model.windowDetail(w) + (w.axAvailable ? "" : " · 在别的系统桌面")).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LibraryCard: View {
    @ObservedObject var model: AppModel
    let window: WindowInfo
    let used: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25))
                if let t = model.thumbs[window.id] {
                    Image(nsImage: t).resizable().aspectRatio(contentMode: .fill).frame(height: 72, alignment: .top).clipped()
                } else {
                    Image(nsImage: appIcon(window.pid)).resizable().frame(width: 28, height: 28)
                }
            }
            .frame(height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomLeading) {
                Image(nsImage: appIcon(window.pid)).resizable().frame(width: 16, height: 16).shadow(radius: 2).padding(4)
            }
            .overlay(alignment: .topTrailing) {
                if used { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).padding(4) }
                else if !window.axAvailable { Text("别处").font(.system(size: 8, weight: .bold)).foregroundStyle(.orange).padding(4) }
            }
            .opacity(window.axAvailable ? 1 : 0.6)
            Text(model.windowName(window)).font(.system(size: 10, weight: .medium)).lineLimit(1)
            if !model.windowDetail(window).isEmpty { Text(model.windowDetail(window)).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
}


/// 「切到它时，扩展屏1 跟着切到 [不跟 ▾]」
private struct BindRow: View {
    @ObservedObject var model: AppModel
    let scene: WorkContext
    var body: some View {
        let roles = model.otherRoles(than: scene)
        if !roles.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "link").foregroundStyle(.purple)
                Text("跨屏绑定 · 切到它时").font(.system(size: 11, weight: .semibold))
                ForEach(roles, id: \.self) { r in
                    let cands = model.bindCandidates(for: scene, role: r)
                    Picker(DisplayProfile.roleName(r) + " 跟着切到", selection: Binding(
                        get: { model.linkedPartner(of: scene.id, role: r)?.id ?? "" },
                        set: { model.bind(scene.id, role: r, to: $0.isEmpty ? nil : $0) })) {
                        Text("不跟").tag("")
                        ForEach(cands) { o in Text("\(o.emoji) \(o.name)").tag(o.id) }
                    }
                    .frame(maxWidth: 300).controlSize(.small).disabled(cands.isEmpty)
                    .help(cands.isEmpty ? "\(DisplayProfile.roleName(r)) 上还没有场景" : "绑定后在任何一块屏上切到其中一个，另一个也跟着摆出来；选「不跟」就解绑")
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.purple.opacity(0.1)))
        }
    }
}

// MARK: - AI 输入框

/// 命令栏可转到这里输入要求。点击发送或按回车才会请求草案。
private struct AIAskBox: View {
    @ObservedObject var model: AppModel
    @Binding var request: String
    @Binding var focusRequested: Bool
    private let placeholder = "输入分组要求（可选），回车发送给 AI"
    private let fontSize: CGFloat = 11
    @FocusState private var focused: Bool

    static let tint = LinearGradient(colors: [Color(red: 0.62, green: 0.36, blue: 0.98), Color(red: 0.93, green: 0.38, blue: 0.72)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: fontSize + 2, weight: .semibold))
                .foregroundStyle(Self.tint)
                .padding(.bottom, 1)
            TextField("", text: $request, prompt: Text(placeholder).foregroundColor(.secondary.opacity(0.8)), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: fontSize))
                .lineLimit(1...5)
                .focused($focused)
                .disabled(model.organizing)
                .onSubmit { if !model.organizing { model.organize(request: request, from: .studio) } }
            Button { model.organize(request: request, from: .studio) } label: {
                ZStack {
                    Circle().fill(Self.tint).opacity(model.organizing ? 0.5 : 1)
                    if model.organizing {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                    }
                }
                .frame(width: 22, height: 22)
                .shadow(color: .purple.opacity(0.35), radius: 3, y: 1)
            }
            .buttonStyle(.plain).disabled(model.organizing)
            .help(model.organizing ? "AI 正在看你的窗口…" : "生成场景草案，预览后再保存（回车也行）")
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(focused ? 0.07 : 0.045)))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(focused ? AnyShapeStyle(Self.tint) : AnyShapeStyle(Color.primary.opacity(0.1)), lineWidth: focused ? 1.5 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onChange(of: focusRequested, initial: true) { _, requested in
            guard requested else { return }
            focused = true
            focusRequested = false
        }
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// 仅供参考，场景保存不改永久随手名单。
private struct FloatingSuggestion: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if !model.proposedFloating.isEmpty {
            let names = model.proposedFloating.map { model.appName(bundleID: $0) }.joined(separator: "、")
            Text("随手窗口建议 · \(names)（仅供参考，新建场景不会改动随手设置）")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
