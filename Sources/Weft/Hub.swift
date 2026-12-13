import AppKit
import Carbon
import SwiftUI
import WeftCore

/// 命令栏按窗口、场景和动作搜索。# 查询和数字直达始终使用打开时的本屏编号。
struct BarAction: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    var key: String? = nil
    var keywords: String = ""
    var stripTitle: String? = nil
    /// 做完要不要收起命令栏
    var closes = true
    let run: () -> Void
}

enum BarItem: Identifiable {
    case window(WindowInfo)
    case app(AppEntry)
    case scene(DisplaySceneEntry, list: DisplaySceneList, direct: Bool)
    case action(BarAction)

    var id: String {
        switch self {
        case .window(let w): return "w\(w.id)"
        case .app(let a): return "a\(a.id)"
        case .scene(let entry, _, _): return "s\(entry.id)"
        case .action(let a): return "x\(a.id)"
        }
    }
}

struct BarGroup: Identifiable {
    let id: String
    let title: String
    var items: [BarItem]
}

@MainActor
final class HubState: ObservableObject {
    @Published var query = ""
    @Published var groups: [BarGroup] = []
    @Published var selected: String?
    var flat: [BarItem] = []
    var scenes = DisplaySceneList()
    var display: String { scenes.display }
    private(set) var builtQuery = ""
    var directMode: Bool { query.trimmingCharacters(in: .whitespaces).hasPrefix("#") }

    func rebuild(_ m: AppModel, refreshScenes: Bool = false) {
        if refreshScenes { scenes = scenes.refreshed(from: m.displayScenes(for: display)) }
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [BarGroup] = []
        let later = m.stashed.filter(\.isManual)
        let laterIDs = Set(later.map(\.windowID))
        let pinned = m.pinnedWindows()
        let saved = laterIDs.union(pinned.map(\.id))
        func savedGroups(showLater: Bool = true, showPinned: Bool = true) {
            if showLater, !later.isEmpty {
                let items = later.map { e -> BarItem in
                    if let w = m.window(e.windowID), w.bundleID == e.bundleID { return .window(w) }
                    // AX 暂时看不到窗口时也保留找回入口，等待权限或系统桌面恢复。
                    return .action(BarAction(id: "later-\(e.windowID)", title: m.appName(bundleID: e.bundleID),
                                             detail: "窗口暂不可用 · 回车重新检查", symbol: "hourglass") {
                        m.restoreLater(e)
                    })
                }
                out.append(BarGroup(id: "later", title: "稍后处理 · 回车取回", items: items))
            }
            if showPinned {
                let pins = showLater ? pinned.filter { !laterIDs.contains($0.id) } : pinned
                if !pins.isEmpty { out.append(BarGroup(id: "pinned", title: "固定窗口", items: pins.map(BarItem.window))) }
            }
        }
        if let matches = scenes.directMatches(q) {
            if !matches.isEmpty {
                out.append(BarGroup(id: "direct", title: "本屏场景 · 回车仅切本屏", items: matches.map { .scene($0, list: scenes, direct: true) }))
            }
        } else if q.isEmpty {
            savedGroups()
            let formal = scenes.entries.filter { $0.number != nil }
            let guests = scenes.entries.filter { $0.number == nil }
            if !formal.isEmpty {
                out.append(BarGroup(id: "scenes", title: "本屏场景 · 数字仅切本屏，回车按绑定切换", items: formal.map { .scene($0, list: scenes, direct: false) }))
            }
            if !guests.isEmpty {
                out.append(BarGroup(id: "guests", title: "借住、未归屏和自动场景", items: guests.map { .scene($0, list: scenes, direct: false) }))
            }
            let pred = m.predicted(5).filter { !saved.contains($0.id) }
            if !pred.isEmpty { out.append(BarGroup(id: "next", title: "最近 / 常用窗口", items: pred.map { .window($0) })) }
            out.append(BarGroup(id: "actions", title: "动作", items: actions(m).map { .action($0) }))
        } else {
            let showLater = ["稍后", "稍后处理", "stash", "shaohou"].contains(q.lowercased())
            let showPinned = ["固定", "固定窗口", "pin", "pinned", "guding"].contains(q.lowercased())
            savedGroups(showLater: showLater, showPinned: showPinned)
            let ws = Array(FuzzyMatcher.rank(m.windows, query: q).filter { w in
                !(showLater && laterIDs.contains(w.id)) && !(showPinned && pinned.contains { $0.id == w.id })
            }.prefix(8))
            if !ws.isEmpty { out.append(BarGroup(id: "windows", title: "窗口", items: ws.map { .window($0) })) }
            let sc = m.orderedScenes.scenes.compactMap { c in FuzzyMatcher.score(query: q, candidates: [c.name]).map { (c, $0) } }
                .sorted { $0.1 > $1.1 }.prefix(4)
            var lists = [display: scenes]
            let hits = sc.compactMap { c, _ -> BarItem? in
                let u = m.homeDisplay(c) ?? display
                if lists[u] == nil { lists[u] = m.displayScenes(for: u) }
                guard let list = lists[u], let entry = list.entries.first(where: { $0.id == c.id }) else { return nil }
                return .scene(entry, list: list, direct: false)
            }
            if !hits.isEmpty { out.append(BarGroup(id: "scenes", title: "各屏场景", items: hits)) }
            let apps = AppCatalog.shared.search(q, windows: m.windows, limit: 4)
            if !apps.isEmpty { out.append(BarGroup(id: "apps", title: "App（现在没有窗口）", items: apps.map { .app($0) })) }
            let ac = actions(m).compactMap { a in FuzzyMatcher.score(query: q, candidates: [a.title, a.keywords]).map { (a, $0) } }.sorted { $0.1 > $1.1 }.prefix(5)
            if !ac.isEmpty { out.append(BarGroup(id: "actions", title: "动作", items: ac.map { .action($0.0) })) }
        }
        groups = out
        flat = out.flatMap(\.items)
        if builtQuery != query || selected == nil { selected = flat.first?.id }
        builtQuery = query
    }

    func move(_ d: Int) {
        guard !flat.isEmpty else { return }
        let i = flat.firstIndex { $0.id == selected } ?? 0
        selected = flat[(i + d + flat.count) % flat.count].id
    }

    var selectedItem: BarItem? { flat.first { $0.id == selected } }

    /// 状态条与搜索结果使用同一批动作，收起面板后仍以打开时的控制屏为准。
    func workspaceActions(_ m: AppModel) -> [BarAction] {
        let u = display
        var items = [
            BarAction(id: "restore-workspace", title: "🔄 复原当前工作区", detail: "按保存的版式召回本屏窗口，撤掉临时分屏和移动",
                      symbol: "arrow.counterclockwise", key: "⌃⌥R", keywords: "restore reset fuyuan 恢复 还原 召回", stripTitle: "复原本屏") {
                m.restoreCurrentWorkspace(on: u)
            },
            BarAction(id: "restore-all", title: "🔄 复原所有屏幕工作区", detail: "按各屏保存的布局复原并对齐幕布",
                      symbol: "display.2", keywords: "restore all fuyuan quanbu 恢复 双屏 全部", stripTitle: "复原全部") {
                m.restoreAllWorkspaces()
            },
        ]
        if m.stageActive {
            items.append(BarAction(id: "save-workspace", title: "💾 把当前布局更新到工作区", detail: "保存本屏的窗口、位置和尺寸，替换当前工作区原有布局",
                                   symbol: "square.and.arrow.down", keywords: "save update baocun 保存当前布局到工作区", stripTitle: "保存布局") {
                m.saveCurrentLayoutToWorkspace(on: u)
            })
        }
        items.append(BarAction(id: "standalone", title: "✨ 将当前窗口独立为新工作区", detail: "在窗口所在屏新建正式工作区，保留原工作区",
                               symbol: "macwindow.badge.plus", key: "⌃⌥N", keywords: "new standalone duli 独立 新建 单独", stripTitle: "独立新工作区") {
            m.createStandaloneWorkspaceFromFocused()
        })
        items.append(BarAction(id: "temp-solo", title: "🎯 让当前窗口临时独享本屏（不新建场景）", detail: "关闭窗口或按 ⌃⌥R 回到原工作区",
                               symbol: "scope", keywords: "temp solo linshi duxiang 临时 独占 专注", stripTitle: "临时独享") {
            m.focusFocusedAsTempSolo()
        })
        return items
    }

    func actions(_ m: AppModel) -> [BarAction] {
        let u = display
        let post = { (name: String) in NotificationCenter.default.post(name: .init(name), object: nil) }
        var a: [BarAction] = []
        a.append(BarAction(id: "blank", title: "空桌面", detail: "保留当前场景。放入首个窗口后，空桌面会存为新场景", symbol: "macwindow.badge.plus", key: "⌘N",
                           keywords: "new desk blank empty kong xinjian 新建 新场景 空 桌面") { m.newDesk(on: u.isEmpty ? nil : u) })
        a += workspaceActions(m)
        if m.stageActive {
            a.append(BarAction(id: "previous", title: "回到上个工作区", detail: "只切换这块屏，再按一次切回来", symbol: "arrow.uturn.backward", key: "⌃⌥Tab",
                               keywords: "back previous workspace shangge 上一个 场景 往返") { m.togglePreviousScene(on: u) })
            a.append(BarAction(id: "rescue", title: "弹出被挡住的小窗口", detail: "将被遮挡的对话框和弹窗提到最前面", symbol: "macwindow.on.rectangle", key: "⌃⌥↑",
                               keywords: "popup dialog covered tanchuang xiaochuang 弹窗 小窗 挡住 弹出") { post("WeftRescuePopups") })
            a.append(BarAction(id: "temp-float", title: "切换当前 App 临时悬浮", detail: "切场景时保留当前 App，再按 ⌃⌥F 取消", symbol: "pin", key: "⌃⌥F",
                               keywords: "float pin top linshi xuanfu 临时 悬浮 浮在上面 置顶") { m.toggleTempFloatFocused() })
            a.append(BarAction(id: "bg-cycle", title: "切换背景氛围（当前：\(m.settings.stageCurtain ? m.settings.curtainLook.title : "已关闭")）",
                               detail: CurtainLook.allCases.map(\.title).joined(separator: " → "), symbol: "sparkles.rectangle.stack",
                               keywords: "bg backdrop curtain look beijing guangyun dianzhen 背景 幕布 赛博 脉冲 流星 光晕 点阵 聚光灯 极光 壁纸 毛玻璃") {
                let all = CurtainLook.allCases
                let cur = all.firstIndex(of: m.settings.curtainLook) ?? -1
                m.setBackdropLook(all[(cur + 1) % all.count])
            })
            a.append(BarAction(id: "add-current", title: "把当前窗口加入工作区", detail: "把眼前这个窗口放进当前屏幕的工作区（空格直接填，满格自动扩一格）", symbol: "plus.rectangle.on.rectangle",
                               keywords: "add join current workspace jiaru 加入 当前 窗口 工作区 场景") { m.addWindowToCurrentWorkspace() })
            a.append(BarAction(id: "heal", title: "对齐实时格子", detail: "保留临时版式，将所有屏幕的窗口重新对齐", symbol: "arrow.triangle.2.circlepath",
                               keywords: "heal reset align guiwei 归位 对齐 重排 复位") { m.healStage() })
            a.append(BarAction(id: "layout", title: "换版式…", detail: "这块屏分成 1~4 格，空格子里直接挑窗口", symbol: "rectangle.split.2x1", keywords: "layout banshi 版式 分屏 格子") { post("WeftOpenLayoutPicker") })
            a.append(BarAction(id: "save", title: "把这块屏存成场景", detail: "现在的窗口和版式记下来，以后一键摆回来", symbol: "square.and.arrow.down", keywords: "save scene baocun 保存 场景") {
                m.saveScene(from: u)
            })
        }
        a.append(BarAction(id: "draft", title: "生成场景草案", detail: "前往场景工坊，确认发送后由 AI 生成，可先试摆再保存", symbol: "sparkles", key: "⌘I", keywords: "ai 草案 生成 归类 排布 整理场景") {
            NotificationCenter.default.post(name: .init("WeftOpenStudio"), object: "draft")
        })
        a.append(BarAction(id: "tidy", title: "本地窗口整理（不联网）", detail: "检查空窗口、重复窗口和闲置 App，手动选择后执行", symbol: "wand.and.rays", key: "⌘K", keywords: "tidy zhengli clean 清理", closes: false) { m.tidy() })
        a.append(BarAction(id: "studio", title: "场景工坊", detail: "新建、编辑、排序和设置多屏联动", symbol: "square.grid.2x2", keywords: "studio scene changjing 工作台 编辑") { post("WeftOpenStudio") })
        a.append(BarAction(id: "later", title: "当前窗口稍后处理", detail: "先退到后台，在命令栏的「稍后处理」中找回", symbol: "hourglass", keywords: "later shaohou stash 停靠 待办") { m.stashFocused() })
        a.append(BarAction(id: "stage", title: m.stageActive ? "退出舞台模式" : "进入舞台模式", detail: m.stageActive ? "所有窗口回到原来的位置" : "只留现在要用的窗口，其余退到后台",
                           symbol: "theatermasks", key: "⌘E", keywords: "stage wutai exit quit 退出 舞台") { m.toggleStage() })
        a.append(BarAction(id: "undo", title: "撤销上一步", detail: "", symbol: "arrow.uturn.backward", key: "⌘Z", keywords: "undo chexiao") { m.stageActive ? m.undoStage() : m.undo() })
        a.append(BarAction(id: "keys", title: "快捷键速查", detail: "", symbol: "keyboard", key: "?", keywords: "keys shortcut help kuaijiejian 帮助") { post("WeftOpenCheatSheet") })
        a.append(BarAction(id: "settings", title: "设置…", detail: "", symbol: "gearshape", keywords: "settings preferences shezhi") { post("WeftOpenSettings") })
        return a
    }
}

struct HubView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: HubState
    var close: () -> Void
    var run: (BarItem) -> Void
    @FocusState private var searchFocused: Bool
    @State private var appeared = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.16).contentShape(Rectangle()).onTapGesture { close() }
            GeometryReader { g in
                VStack(spacing: 10) {
                    bar
                }
                .frame(width: min(700, g.size.width - 80))
                .frame(maxWidth: .infinity)
                .padding(.top, max(60, g.size.height * 0.16))
                .scaleEffect(appeared ? 1 : 0.97, anchor: .top)
                .opacity(appeared ? 1 : 0)
            }
            .disabled(model.hubOverlay != nil)
            if model.arrangeVisible {
                Color.black.opacity(0.3).contentShape(Rectangle()).onTapGesture { model.hubOverlay = nil }
                ArrangeSheet(model: model, close: close).frame(maxWidth: 1200).padding(60)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else if model.tidyVisible {
                Color.black.opacity(0.3).contentShape(Rectangle()).onTapGesture { model.hubOverlay = nil }
                TidySheet(model: model).padding(60)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.arrangeVisible)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.tidyVisible)
        .onAppear {
            searchFocused = true
            withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) { appeared = true }
        }
        .onChange(of: state.query) { _, _ in state.rebuild(model) }
        .onChange(of: model.contexts) { _, _ in state.rebuild(model, refreshScenes: true) }
        .onChange(of: model.windows) { _, _ in state.rebuild(model, refreshScenes: true) }
        .onChange(of: model.showingScene) { _, _ in state.rebuild(model, refreshScenes: true) }
        .onChange(of: model.profile) { _, _ in state.rebuild(model, refreshScenes: true) }
        .onChange(of: model.stashed) { _, _ in state.rebuild(model) }
        .onChange(of: model.pinned) { _, _ in state.rebuild(model) }
        .onChange(of: model.hubOverlay) { _, overlay in searchFocused = overlay == nil }
    }

    var bar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 19, weight: .medium)).foregroundStyle(.secondary)
                TextField("搜窗口、App 或动作 · #12 / #拼音 直达本屏场景", text: $state.query)
                    .textFieldStyle(.plain).font(.system(size: 20)).focused($searchFocused)
                if model.stageActive {
                    Text("🎭 舞台").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Color.purple.opacity(0.25)))
                } else if let d = model.profile.display(uuid: state.display) {
                    Label("控制屏 · \(d.name)", systemImage: "display")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            if model.stageActive { workspaceStatusStrip }
            workspaceButtons
            Divider().opacity(0.4)
            HStack(alignment: .top, spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(state.groups) { g in
                                Text(g.title).font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
                                ForEach(g.items) { it in
                                    BarRow(model: model, item: it, selected: state.selected == it.id)
                                        .id(it.id)
                                        .onHover { if $0 { state.selected = it.id } }
                                        .onTapGesture { run(it) }
                                        .contextMenu { if case .window(let w) = it { WindowMenu(model: model, window: w) } }
                                }
                            }
                            if state.flat.isEmpty {
                                Text(state.directMode ? "本屏没有匹配的正式场景" : model.windows.isEmpty ? "还没读到窗口：请先在引导页授予辅助功能权限" : "没有匹配的结果")
                                    .font(.system(size: 13)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 28)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: state.selected) { _, s in if let s { proxy.scrollTo(s) } }
                }
                // 选中的是窗口：右边给一张大一点的预览，几个 Chrome 窗口也分得清
                if case .window(let w)? = state.selectedItem, let t = model.thumbs[w.id] {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(nsImage: t).resizable().aspectRatio(contentMode: .fit)
                            .frame(width: 240, height: 150).background(Color.black.opacity(0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(model.windowName(w)).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        if !model.windowDetail(w).isEmpty { Text(model.windowDetail(w)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
                        if let l = model.labels[w.id] { Text(l).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
                    }
                    .frame(width: 240, alignment: .leading)
                    .padding(12)
                }
            }
            .frame(maxHeight: 430)
            Divider().opacity(0.5)
            HStack(spacing: 14) {
                hint("↩", state.directMode ? "仅切本屏" : "去 / 执行"); hint("↑↓", "选")
                if state.query.isEmpty {
                    hint("1–9", "本屏直达"); hint("#12 / #词", "按号或名称"); hint("⌘N", "空桌面")
                } else if !state.directMode { hint("⌘← ⌘→", "窗口放左 / 右格") }
                Spacer()
                hint("?", "快捷键"); hint("esc", "关闭")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .background(Glass(material: .hudWindow))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.16)))
        .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
    }

    var workspaceButtons: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(state.workspaceActions(model)) { action in
                    Button { run(.action(action)) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: action.symbol)
                            Text(action.stripTitle ?? action.title)
                            if let key = action.key { Text(key).foregroundStyle(.secondary) }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Capsule().fill(action.id == "restore-workspace" ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain).help(action.detail).accessibilityLabel(action.title)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16).padding(.bottom, 9)
    }

    var workspaceStatusStrip: some View {
        HStack(spacing: 8) {
            ForEach(model.profile.displays, id: \.uuid) { d in
                let target = d.uuid == state.display
                let roleName = model.role(of: d.uuid).map(DisplayProfile.roleName) ?? String(d.name.prefix(6))
                let scName = model.showingScene[d.uuid].flatMap { id in model.contexts.first { $0.id == id } }.map { "\($0.emoji) \($0.name)" } ?? "临时专注"
                HStack(spacing: 4) {
                    Text(target ? "控制屏 · \(d.name)" : roleName)
                        .font(.system(size: 10, weight: .bold)).lineLimit(1)
                        .foregroundStyle(target ? Color.primary : Color.secondary).layoutPriority(1)
                    Text(scName).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(target ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.08)))
                .layoutPriority(target ? 1 : 0)
                .help("\(roleName) · \(d.name) · \(scName)")
            }
            if !model.tempFloatingApps.isEmpty {
                ForEach(model.tempFloatingApps.prefix(3), id: \.self) { bid in
                    Button {
                        model.toggleTempFloat(bundleID: bid)
                    } label: {
                        HStack(spacing: 3) {
                            Text("📌 \(model.appName(bundleID: bid))").font(.system(size: 10, weight: .medium)).lineLimit(1)
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(Color.purple.opacity(0.32)))
                    }
                    .buttonStyle(.plain)
                    .help("点一下取消临时悬浮")
                }
            }
            Spacer(minLength: 4)
            Button {
                close()
                NotificationCenter.default.post(name: .init("WeftRescuePopups"), object: nil)
            } label: {
                Label("弹小窗", systemImage: "macwindow.on.rectangle").font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
            }.buttonStyle(.plain).help("一键弹出被挡住的小窗口（⌃⌥↑）")
            Button {
                close()
                model.healStage()
            } label: {
                Label("对齐", systemImage: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
            }.buttonStyle(.plain).help("按实时版式对齐所有屏幕的窗口")
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    func hint(_ k: String, _ v: String) -> some View {
        HStack(spacing: 5) {
            Text(k).font(.system(size: 10, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.12)))
            Text(v).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

}

struct BarRow: View {
    @ObservedObject var model: AppModel
    let item: BarItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if !detail.isEmpty { Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 6)
            if let t = trailing {
                Text(t).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.1)))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.3) : .clear))
        .contentShape(Rectangle())
    }

    @ViewBuilder var icon: some View {
        switch item {
        case .window(let w): Image(nsImage: appIcon(w.pid)).resizable()
        case .app(let a): Image(nsImage: a.icon).resizable().opacity(a.running ? 1 : 0.7)
        case .scene(let entry, _, _): Text(entry.scene.emoji).font(.system(size: 17))
        case .action(let a): Image(systemName: a.symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    var title: String {
        switch item {
        case .window(let w): return model.windowName(w)
        case .app(let a): return a.name
        case .scene(let entry, _, _): return entry.scene.name
        case .action(let a): return a.title
        }
    }

    var detail: String {
        switch item {
        case .window(let w):
            var p: [String] = []
            if !model.windowDetail(w).isEmpty { p.append(String(model.windowDetail(w).prefix(40))) }
            if model.stageActive { p.append(model.stage.isOnStage(w.id) ? "在台上" : "在后台") }
            if model.isManuallyStashed(w.id) { p.append("⏳ 稍后处理") }
            if model.isPinned(w) { p.append("📌 固定") }
            if let s = model.slotLabel(w.id) { p.append(s) }
            return p.joined(separator: " · ")
        case .app(let a): return a.running ? "开着，但没有窗口 · 新开一个" : "没在运行 · 打开"
        case .scene(let entry, let list, let direct):
            let c = entry.scene
            var parts: [String] = []
            if !direct, let role = list.role { parts.append(DisplayProfile.roleName(role)) }
            if entry.availability == .ready, model.showingScene[list.display] == c.id, !model.pausedSceneWrites.contains(list.display) {
                parts.append("正在使用")
            } else {
                parts.append(entry.availability.label)
                if entry.availability.needsLaunch { parts.append("回车唤醒") }
            }
            if model.linkGroup(of: c.id) != nil {
                parts.append(direct ? "🔗 仅切本屏" : "🔗 联动")
            }
            var seen = Set<String>()
            let names = model.sceneSlots(c).compactMap { $0.window?.appName }.filter { seen.insert($0).inserted }
            if !names.isEmpty { parts.append(names.prefix(4).joined(separator: " + ")) }
            return parts.joined(separator: " · ")
        case .action(let a): return a.detail
        }
    }

    var trailing: String? {
        switch item {
        case .action(let a): return a.key
        case .scene(let entry, _, _): return entry.number.map { String(format: "%02d", $0) } ?? "场景"
        default: return nil
        }
    }
}

@MainActor
final class HubController: NSObject, NSWindowDelegate {
    let model: AppModel
    let state = HubState()
    private var panel: KeyPanel?
    private var monitor: Any?

    init(model: AppModel) { self.model = model }

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() { isVisible ? hide() : show() }

    func show(arrange: Bool = false) {
        guard let screen = mouseScreen() else { return }
        if isVisible { if arrange { model.arrange() }; return }
        model.hubOverlay = nil
        model.refresh()
        model.pinStageDisplay(screen)
        guard let target = model.stage.pinnedDisplay else { Toast.show("目标屏幕已断开，请重新打开命令栏"); return }
        state.scenes = model.displayScenes(for: target)
        state.query = ""
        state.selected = nil
        state.rebuild(model)
        let p = KeyPanel.make()
        p.delegate = self
        p.contentView = NSHostingView(rootView: HubView(model: model, state: state, close: { [weak self] in self?.hide() },
                                                        run: { [weak self] it in self?.run(it) }))
        p.setFrame(screen.frame, display: true)
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.14; p.animator().alphaValue = 1 }
        panel = p
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            return self.handle(e)
        }
        if arrange { model.arrange() }
    }

    func hide() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard let p = panel else { return }
        panel = nil
        p.delegate = nil
        model.hubOverlay = nil
        model.pinStageDisplay(nil)
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; p.animator().alphaValue = 0 }) { p.orderOut(nil) }
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    /// 数字槽位「钉选中的窗口」用
    var selectedWindow: WindowInfo? {
        if case .window(let w)? = state.selectedItem { return model.window(w.id) }
        return nil
    }

    func run(_ it: BarItem) {
        switch it {
        case .window(let w):
            guard let live = model.window(w.id), live.pid == w.pid, live.bundleID == w.bundleID else { return }
            hide()
            model.focus(live)
        case .app(let a): hide(); AppCatalog.open(a)
        case .scene(let entry, let list, let direct):
            hide()
            model.selectScene(entry.id, in: list, direct: direct, confirmed: entry.availability.needsLaunch)
        case .action(let a):
            if a.closes { hide() }
            a.run()
            if !a.closes { state.rebuild(model) }
        }
    }

    private func handle(_ e: NSEvent) -> NSEvent? {
        guard let panel, e.window == panel else { return e }
        let input = panel.firstResponder as? NSTextInputClient
        if input?.hasMarkedText() == true { return e }
        let cmd = e.modifierFlags.contains(.command)
        let overlay = model.hubOverlay != nil
        switch Int(e.keyCode) {
        case kVK_Escape:
            if overlay { model.hubOverlay = nil }
            else if !state.query.isEmpty { state.query = "" }
            else { hide() }
            return nil
        case kVK_ANSI_Slash where e.modifierFlags.contains(.shift) && state.query.isEmpty && !overlay:
            hide()
            NotificationCenter.default.post(name: .init("WeftOpenCheatSheet"), object: nil)
            return nil
        case kVK_Return, kVK_ANSI_KeypadEnter:
            // 浮层打开时，回车不能执行清理或触发下方搜索结果。
            if overlay { return input == nil ? nil : e }
            if state.builtQuery != state.query { state.rebuild(model) }
            if let it = state.selectedItem { run(it) }
            return nil
        case kVK_LeftArrow, kVK_RightArrow:
            if cmd, !overlay, let w = selectedWindow {
                let u = state.display
                hide()
                model.place(w, slot: Int(e.keyCode) == kVK_LeftArrow ? 0 : 1, on: u)
                return nil
            }
            return e
        case kVK_UpArrow: if overlay { return e }; state.move(-1); return nil
        case kVK_DownArrow: if overlay { return e }; state.move(1); return nil
        case kVK_Tab: if overlay { return e }; state.move(e.modifierFlags.contains(.shift) ? -1 : 1); return nil
        default: break
        }
        if cmd, let ch = e.charactersIgnoringModifiers?.lowercased() {
            if overlay { return ["i", "k"].contains(ch) ? nil : e }
            switch ch {
            case "i":
                hide()
                NotificationCenter.default.post(name: .init("WeftOpenStudio"), object: "draft")
                return nil
            case "k": model.tidy(); return nil
            case "e": hide(); model.toggleStage(); return nil
            case "n": let u = state.display; hide(); model.newDesk(on: u.isEmpty ? nil : u); return nil
            case "z": model.stageActive ? model.undoStage() : model.undo(); state.rebuild(model); return nil
            default: break
            }
        }
        // 同时检查编辑器和 SwiftUI 绑定，连续输入 #12 时不能抢走第一个数字。
        if !overlay, (panel.firstResponder as? NSTextView)?.string.isEmpty != false,
           let n = e.sceneNumber(query: state.query, marked: input?.hasMarkedText() == true) {
            if let entry = state.scenes.numbered(n), !entry.availability.needsLaunch {
                run(.scene(entry, list: state.scenes, direct: true))
            } else {
                // 无此编号也停在精确查询，随后按回车不会执行原先选中的窗口或动作。
                state.query = "#\(n)"
                state.rebuild(model)
            }
            return nil
        }
        return e
    }
}
