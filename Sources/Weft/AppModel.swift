import AppKit
import SwiftUI
import WeftAI
import WeftCore

/// 全局状态：窗口、缩略图、事情、固定、停靠、舞台、习惯预测、AI
@MainActor
final class AppModel: ObservableObject {
    let system = SystemWindows()
    let store = Store.shared
    lazy var engine = LayoutEngine(actions: system)
    let habits = HabitTracker()
    lazy var stash = StashManager(actions: system)
    lazy var stage = StageManager(actions: system, stash: stash)
    let slots = SlotStore()
    let memory = MemoryStore()
    /// 记忆变了（笔记、提示）时刷新界面
    @Published var memoryRevision = 0
    @Published var digesting = false
    /// 槽位变化时刷新界面
    @Published var slotRevision = 0
    /// 用槽位跳过去之前在用的窗口：再按一次同一个号码就跳回来
    private var slotFrom: UInt32?
    /// 按了一次空号码（看到推荐），3 秒内再按一次就钉上
    private var emptySlotPress: (Int, Date)?
    let thumbnails = ThumbnailService()

    @Published var windows: [WindowInfo] = [] { didSet { sceneAssignCache = nil } }
    /// 所有面板直接读同一份有上限的缓存，淘汰后不再由另一份 UI 字典持有图片。
    var thumbs: [UInt32: NSImage] { thumbnails.cache }
    @Published var predictions: [UInt32: Double] = [:]
    @Published var contexts: [WorkContext] = [] { didSet { sceneAssignCache = nil } }
    @Published private(set) var sceneOrder: [String] = []
    /// 所有场景一起认出来的窗口（场景 id → 成员摊平后每个对应的窗口 / 是不是认得准）。窗口列表或场景一变就重算
    var sceneAssignCache: [String: (ids: [UInt32?], sure: [Bool])]?
    /// 这次运行里见过的窗口（判断「窗口没了」是你这次关掉的，还是重启后 / App 刚重开、只是还没认出来）
    var seenWindows = Set<UInt32>()
    /// 这次运行里你亲手关掉的窗口（窗口没了、App 还开着）：场景里也跟着去掉
    var closedWindows = Set<UInt32>()
    var pendingClosed: [UInt32: (WindowInfo, Date)] = [:]
    /// 上一次看窗口关没关时的窗口列表
    var closeWatch: [WindowInfo] = []
    /// 自动场景的窗口这次运行里出现过（之后它的窗口都没了才收掉；重启后 App 还没开的不收）
    var autoSeen = Set<String>()
    /// 最近收掉的场景（7 天内能找回来）
    @Published var trash: [WorkContext] = []
    /// 舞台开着时退出 / 重启：下次启动恢复
    var stageWasOn = false
    /// 只有真正摆上屏幕后才写 showingScene。等待期间仅用此映射保护目标场景。
    var wakingScene: [String: String] { stage.pendingScenes.filter(\.value.switching).mapValues(\.sceneID) }
    var launchingApps = Set<String>()
    /// 场景组合（几块屏同时摆）
    @Published var combos: [SceneCombo] = []
    /// 每块屏现在摆着哪个场景（屏幕 → 场景 id）。这块屏上的调整会自动存进这个场景
    @Published var showingScene: [String: String] = [:] {
        didSet {
            if oldValue != showingScene {
                sceneAssignCache = nil
                pausedSceneWrites = pausedSceneWrites.filter { showingScene[$0] == oldValue[$0] }
                stage.clearHistory()
                for (u, id) in showingScene where oldValue[u] != id {
                    sceneHistory.record(contexts.first { $0.id == id }, on: u)
                }
            }
        }
    }
    var sceneHistory = SceneHistory()
    /// 每个位置（笔记本 / 扩展屏1…）上次摆的属于它自己的场景：屏插回来 / 换了显示器时照这个摆回去
    var roleShowing: [String: String] = [:]
    /// 上次看到的「位置 → 显示器」
    var lastRoleMap: [String: String]?
    /// 每个位置上次是哪台显示器（换了一台时提示一下）
    var knownDisplays: [String: String] = [:]
    var sceneUsedAt: [String: Date] = [:]
    /// 自动开的单独场景是从哪个场景切过来的：它的 App 退了、场景收掉时回到那个场景
    var soloReturn: [String: String] = [:]
    /// 动态「临时浮在上面」的 App（会话级，不写死进永久名单：这会儿需要浮着、等会儿一键取消）
    @Published var tempFloatingApps: [String] = []
    /// 空桌面刚开 / 挑窗口的面板刚关：这一小会儿里系统自己换的焦点不算你要把窗口放进空桌面
    var deskQuietUntil = Date.distantPast
    /// 空桌面上被系统塞过来、没收下的那个窗口：之后焦点还停在它身上也不收（点 Dock 才收）
    var deskSkip: UInt32?
    /// 你亲手拖去另一块屏的窗口 → 它原来那块屏（原来那块屏的场景不再记着它）
    var handMoved: [UInt32: String] = [:]
    /// 刚被拖走、还没收尾的（窗口, 原来那块屏）
    var pendingLeft: [(UInt32, String)] = []
    /// 最近一次按下鼠标的位置（判断新窗口是不是点 Dock 开的）
    var lastClick: (at: CGPoint, time: Date)?
    private var clickMonitor: Any?
    private var unhideObserver: NSObjectProtocol?
    private(set) var stageGeneration = 0
    /// 切到一个不在任何场景里的窗口：它单独开了新场景，界面问你要不要放进刚才那个场景的某一块
    var onOfferPlacement: (PlacementOffer) -> Void = { _ in }
    /// 点到的窗口还在别的几个场景里：给一排「也在」
    var onOfferScenes: (WindowInfo, [WorkContext], String) -> Void = { _, _, _ in }
    /// 上次给「也在」的时间（同一下点击不给两次）
    var lastAltOffer = Date.distantPast
    @Published var pinned: [WorkContext.Member] = []
    @Published var stashed: [StashEntry] = []
    @Published var proposal: [ContextProposal]?
    @Published var organizing = false
    enum OrganizerSource { case tidy, studio, control }
    private var organizerSource: OrganizerSource?
    private let organizerRequest = AIRequest()
    private let arrangerRequest = AIRequest()
    private let tidyRequest = AIRequest()
    private let digestRequest = AIRequest()
    private var proposalSnapshot: AIWindowSnapshot?
    private var arrangementSnapshot: AIWindowSnapshot?
    /// 试摆或释放随手窗口后，只暂停涉及屏幕的回写，直到正式场景重新落位或退出舞台。
    var pausedSceneWrites = Set<String>()
    /// AI 建议设成随手窗口的 App（bundleID）
    @Published var proposedFloating: [String] = []
    @Published var floatingReason = ""
    @Published var aiMessage: String?
    @Published var profile = DisplayProfile(displays: []) {
        didSet {
            guard !oldValue.displays.isEmpty, oldValue != profile else { return }
            // 不让插拔屏之前的请求在屏幕恢复原序后重新生效。
            if organizing || proposal != nil { discardProposal(); aiMessage = "屏幕已变化，请重新整理" }
            if arranging || arrangeOptions != nil { cancelArrangement(); arrangeMessage = "屏幕已变化，请重新生成" }
            cancelTidyAdvice()
            tidyItems.removeAll { $0.kind == .ai }
        }
    }
    /// 同一个 App 有多个窗口时的区分说明
    @Published var labels: [UInt32: String] = [:]

    // 舞台
    @Published var stageActive = false
    @Published var stageRevision = 0 { didSet { onStageRevision() } }

    // AI 排布
    @Published var arranging = false
    @Published var arrangeOptions: [ArrangementOption]?
    @Published var arrangeMessage: String?
    enum HubOverlay { case tidy, arrange }
    @Published var hubOverlay: HubOverlay? {
        didSet {
            guard oldValue != hubOverlay else { return }
            switch oldValue {
            case .tidy:
                cancelTidyCheck()
                cancelTidyAdvice()
                cancelOrganizer(from: .tidy)
            case .arrange: cancelArrangement()
            case nil: break
            }
        }
    }
    var tidyVisible: Bool { hubOverlay == .tidy }
    var arrangeVisible: Bool { hubOverlay == .arrange }

    @Published var settings = WeftSettings.load()
    @Published var aiConfig = AIConfig.load() {
        didSet { if aiConfig != oldValue { invalidateAI() } }
    }

    /// 设置变了（快捷键、侧边栏位置），由 AppDelegate 重新绑定
    var onSettingsChanged: () -> Void = {}
    var onStageChanged: (Bool) -> Void = { _ in }
    /// 焦点、窗口移动或分钟更新时通知 GPU 幕布更新光晕/聚光灯/专注计时
    var onBackdropUpdate: () -> Void = {}
    /// 每块屏当前场景开始展示的时间（用于在幕布留白显示「专注 Xm」）
    var sceneShownSince: [String: Date] = [:]

    func sceneFocusMinutes(on display: String) -> Int {
        guard let t = sceneShownSince[display] else { return 0 }
        return max(0, Int(Date().timeIntervalSince(t) / 60))
    }

    func setBackdropLook(_ look: CurtainLook) {
        settings.stageCurtain = true
        settings.curtainLook = look
        saveSettings()
        Toast.show("\(look.emoji) 背景氛围：\(look.title)", seconds: 1.5)
    }

    func setSceneBackdrop(_ id: String, _ look: CurtainLook?) {
        editScene(id, live: false) { c in c.backdrop = look }
        onBackdropUpdate()
    }

    private let me = ProcessInfo.processInfo.processIdentifier
    private var trackTimer: Timer?
    private var stageTimer: Timer?
    private var lastStageFocus: UInt32?
    private var tick = 0

    static let palette: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo, .mint, .red, .yellow]
    func color(_ i: Int) -> Color { Self.palette[((i % Self.palette.count) + Self.palette.count) % Self.palette.count] }

    init() {
        let db: ContextDB
        switch store.loadResult(ContextDB.self, "contexts.json", protectOnFailure: true) {
        case .missing: db = ContextDB()
        case .loaded(let value): db = value
        case .failed(let error, let backup):
            let status = backup.map { "已备份到 \($0.lastPathComponent)" } ?? "备份失败，原文件已保留"
            let message = "场景库读取失败，已暂停保存场景。\(status)"
            NSLog("[Weft] %@ (%@)", message, error.localizedDescription)
            DispatchQueue.main.async { Toast.show(message, seconds: 8) }
            return   // 不能从空库执行迁移、导入旧回收站或安排异步保存
        }
        // 以前「一个场景跨两块屏」：拆成每块屏一个场景 + 一个组合（场景不绑屏幕，可以自由组合）
        let split = SceneBook.split(db.contexts)
        contexts = split.contexts
        sceneOrder = SceneOrder(split.contexts, ids: db.sceneOrder).ids
        combos = (db.combos ?? []) + split.combos
        pinned = db.pinned
        trash = (db.trash ?? []).filter { ($0.removedAt ?? .distantPast) > Date().addingTimeInterval(-7 * 86400) }
        stageWasOn = db.stageWasOn ?? false
        roleShowing = db.lastShowing ?? [:]
        // 上次清理时备份下来、后来不见了的场景：放进「最近收掉的」，想要的可以找回来（只做一次）
        if db.trash == nil, let old = store.load(ContextDB.self, "contexts.before-solo-cleanup.json") {
            let have = Set(contexts.map(\.id))
            let now = Date()
            trash = old.contexts.filter { !have.contains($0.id) && $0.plan?.count == 1 }.map { var c = $0; c.removedAt = now; c.autoSolo = nil; return c }
            DispatchQueue.main.async { [weak self] in self?.saveContexts() }
        }
        // 老版本里自动开的单独场景一被碰就变成「正经场景」，越攒越多：一次性把它们认回来（🪟 + 只有一个窗口 + 没进组合）
        if db.soloMigrated != true {
            let inCombo = Set(combos.flatMap { $0.parts.map(\.sceneID) })
            var n = 0
            for i in contexts.indices where contexts[i].emoji == "🪟" && contexts[i].members.count <= 1 && contexts[i].autoSolo != true && !inCombo.contains(contexts[i].id) {
                contexts[i].autoSolo = true; n += 1
            }
            if n > 0 { try? FileManager.default.copyItem(at: store.dir.appendingPathComponent("contexts.json"), to: store.dir.appendingPathComponent("contexts.before-solo-cleanup.json")) }
            DispatchQueue.main.async { [weak self] in self?.saveContexts() }
        }
        if !split.combos.isEmpty { DispatchQueue.main.async { [weak self] in self?.saveContexts() } }
    }

    func start() {
        engine.exclude = { [weak self] in Set(self?.stash.entries.map(\.windowID) ?? []) }
        engine.log = { msg in
            NSLog("[Weft] %@", msg)
            if msg.contains("自动恢复") || msg.contains("降级") {
                DispatchQueue.main.async { Toast.show("🖥 " + msg + " · 打开总控后 ⌘Z 可撤销") }
            }
        }
        stage.log = { [weak self] msg in
            NSLog("[Weft] %@", msg)
            // 最近 300 条舞台事件，`Weft ctl dump` 里能看到，排查问题用
            let t = Self.clock.string(from: Date())
            DispatchQueue.main.async { self?.stageLog.append("\(t) \(msg)") }
        }
        applyStageSettings()
        // 上次异常退出时还停靠在屏幕外的窗口，先放回来
        if Permissions.accessibility { stash.restoreAll() }
        stashed = stash.entries
        trackTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackTick() }
        }
    }

    private func trackTick() {
        guard Permissions.accessibility else { return }
        habits.maxGap = 30
        // 10 分钟没碰键盘鼠标 = 人不在，不算使用时间
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 600
        habits.observe(focused: system.focusedWindow(), away: idle)
        tick += 1
        if !wakingScene.isEmpty && !missionControlPause() { fillPending() }
        if tick % 10 == 5 { freshenThumbs() }
        // 每 4 秒看一眼有没有窗口被关掉（非舞台模式才额外枚举；舞台模式由 stageTimer 顺带对账，避免多定时器重复全量扫窗口）
        if tick % 4 == 0 && !stageActive && system.canObserve {
            let live = system.windows().filter { $0.pid != me }
            if !closeWatch.isEmpty { noteClosedWindows(before: closeWatch, live: live) }
            closeWatch = live
        }
        if tick % 20 == 0 && !stageActive { engine.autosaveTick() }
        if tick % 60 == 0 {
            habits.persistIfNeeded()
            if stageActive { onBackdropUpdate() }
        }
        if stageActive { comboTick() }
        // 舞台留下的后台记录（锁屏 / 别的桌面上当时放不回去的）：窗口能操作了就放回原位
        if tick % 5 == 0 && !stageActive && stash.entries.contains(where: { $0.byStage == true }) && system.canObserve {
            let live = system.windows()
            for e in stash.entries where e.byStage == true {
                if live.first(where: { $0.id == e.windowID })?.axAvailable == true { stash.unstash(e.windowID, focus: false) }
            }
            stashed = stash.entries
        }
    }

    func refreshThumbnails(_ ids: [UInt32], maxWidth: CGFloat = 520, animated: Bool = false, done: (() -> Void)? = nil) {
        thumbnails.refresh(ids, maxWidth: maxWidth) { [weak self] in
            withAnimation(animated ? .easeOut(duration: 0.2) : nil) { self?.objectWillChange.send() }
            done?()
        }
    }

    /// 场景卡片的缩略图：后台每 10 秒更新最旧的 4 张（超过 1 分钟没更新的），
    /// 以前手势调出卡片时只补没有的，截图会一直停在几小时前，看着像出错了
    func freshenThumbs() {
        guard stageActive, Permissions.screenCapture, system.canObserve, !thumbnails.busy else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 300
        guard !idle else { return }   // 人不在就不截
        let want = thumbnails.stalest(sceneWindowIDs, olderThan: 60, limit: 4)
        guard !want.isEmpty else { return }
        refreshThumbnails(want)
    }

    func shutdown() {
        trackTimer?.invalidate(); trackTimer = nil
        removeStageListeners()
        stage.restoreHiddenApps()
        habits.persistIfNeeded()
        saveContexts()   // 每块屏上次摆的场景：下次启动 / 开机后照这个摆回去
        stash.restoreAll()
    }

    // MARK: 设置

    /// App 的显示名（钉钉、访达），没在运行就用 App 文件名
    func appName(bundleID b: String) -> String {
        if let n = NSRunningApplication.runningApplications(withBundleIdentifier: b).first?.localizedName { return n }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) { return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
        return b.split(separator: ".").last.map(String.init) ?? b
    }

    func saveSettings() {
        settings.save()
        applyStageSettings()
        onSettingsChanged()
    }

    private func applyStageSettings() {
        stage.gap = CGFloat(settings.stageGap)
        stage.autoPromote = settings.stageAutoPromote
        stage.hideStrategy = settings.hideStrategy
        stage.freeFloatUnassigned = settings.freeFloatUnassigned
        stage.autoSnapBack = settings.autoSnapBack
        stage.floatingApps = Set(settings.floatingApps)
        stage.tempFloatingBundles = Set(tempFloatingApps)
    }

    /// 当前 App 是否处于「临时浮在上面」状态
    func isTempFloating(_ bundleID: String) -> Bool { tempFloatingApps.contains(bundleID) }

    /// 一键开/关当前窗口所属 App 的「临时浮在上面」（切场景不藏，用完再按一次取消，不写死进永久名单）
    func toggleTempFloatFocused() {
        guard Permissions.accessibility else { Toast.show("需要先授予辅助功能权限"); return }
        let w = system.focusedWindow() ?? currentWindow
        let bid = w?.bundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        guard !bid.isEmpty, bid != Bundle.main.bundleIdentifier else { Toast.show("没有可临时悬浮的窗口"); return }
        toggleTempFloat(bundleID: bid, window: w)
    }

    func toggleTempFloat(bundleID bid: String, window w: WindowInfo? = nil) {
        let name = w?.appName ?? appName(bundleID: bid)
        if let idx = tempFloatingApps.firstIndex(of: bid) {
            tempFloatingApps.remove(at: idx)
            stage.tempFloatingBundles = Set(tempFloatingApps)
            Toast.show("取消临时悬浮：\(name)（下次切场景会一起收起）", seconds: 1.8)
            stageChanged()
            return
        }
        tempFloatingApps.append(bid)
        stage.tempFloatingBundles = Set(tempFloatingApps)
        // 如果这个窗口现在占着一个临时独享屏，放手并把刚才离开的工作区摆回它下面，让它真正浮在工作区之上
        if let w {
            if let u = stage.locate(w.id)?.display, let session = stage.tempSoloSessions[u],
               session.windowID == w.id, session.pid == w.pid,
               stage.releaseTempSolo(w.id, showingScene: showingScene) == u,
               let prevID = session.prevSceneID, let prev = contexts.first(where: { $0.id == prevID }) {
                applyScene(prev, on: u, quiet: true, keepOthers: true, restoringTemp: true)
            }
            stage.unhideWindow(w)
            system.focus(w.id)
        }
        Toast.show("📌 \(name) 临时浮在上面（切场景不藏 · 再按 ⌃⌥F 取消）", seconds: 2.2)
        stageChanged()
    }

    func clearAllTempFloats() {
        guard !tempFloatingApps.isEmpty else { return }
        tempFloatingApps.removeAll()
        stage.tempFloatingBundles.removeAll()
        stageChanged()
        Toast.show("已取消全部临时悬浮", seconds: 1.4)
    }

    // MARK: 刷新

    /// 上次刷新窗口列表的时间（场景卡片浮出时，刚刷过就不再同步刷，先浮出来）
    private(set) var refreshedAt = Date.distantPast

    func refresh(captureThumbs: Bool = true, only ids: [UInt32]? = nil) {
        refreshedAt = Date()
        profile = system.profile()
        if lastRoleMap == nil, !profile.roleMap.isEmpty { lastRoleMap = profile.roleMap; for (r, u) in profile.roleMap { knownDisplays[r] = u } }
        if contexts.contains(where: { $0.home == nil }) { assignHomes() }
        windows = system.windows().filter { $0.pid != me }
        seenWindows.formUnion(windows.map(\.id))
        stash.prune(live: windows)
        stashed = stash.entries
        predictions = habits.predict(windows)
        labels = WindowLabeler.labels(windows.map(displayable), profile: profile)
        thumbnails.prune(keep: Set(windows.map(\.id)))
        if captureThumbs {
            // 后台窗口在屏幕外也能截到
            let target = ids ?? windows.filter { !$0.isMinimized }.map(\.id)
            refreshThumbnails(target, animated: true)
        }
    }

    /// 停靠 / 后台的窗口按原来的位置来描述
    func displayable(_ w: WindowInfo) -> WindowInfo {
        guard let e = stash.entry(w.id) else { return w }
        var c = w
        c.frame = e.originalFrame
        c.displayUUID = profile.display(containing: e.originalFrame.center)?.uuid
        return c
    }

    func window(_ id: UInt32) -> WindowInfo? { windows.first { $0.id == id } }

    /// 「接下来可能用」：习惯预测 top N
    func predicted(_ n: Int = 5) -> [WindowInfo] {
        windows.filter { (predictions[$0.id] ?? 0) > 0.05 }
            .sorted { (predictions[$0.id] ?? 0) > (predictions[$1.id] ?? 0) }
            .prefix(n).map { $0 }
    }

    /// ⌥Tab 的顺序：真实使用顺序优先，其次 z 序
    func mruOrder() -> [WindowInfo] {
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [WindowInfo] = habits.mru.compactMap { byID[$0] }
        let seen = Set(out.map(\.id))
        out += windows.filter { !seen.contains($0.id) }.sorted { $0.zIndex < $1.zIndex }
        // 当前窗口放第一位，这样默认选中的第二个就是「上一个」
        if let cur = system.focusedWindowID(), let i = out.firstIndex(where: { $0.id == cur }), i != 0 {
            out.insert(out.remove(at: i), at: 0)
        }
        return out
    }

    func resolved(_ c: WorkContext) -> [WindowInfo] { ContextResolver.resolve(c.members, in: windows) }
    func context(of w: WindowInfo) -> WorkContext? { contexts.first { resolved($0).contains { $0.id == w.id } } }
    func isPinned(_ w: WindowInfo) -> Bool { ContextResolver.pinnedIDs(pinned, in: windows).contains(w.id) }
    func pinnedWindows() -> [WindowInfo] {
        ContextResolver.pinnedIDs(pinned, in: windows).compactMap { $0.flatMap(window) }
    }

    func isManuallyStashed(_ id: UInt32) -> Bool { stash.entry(id)?.isManual ?? false }
    var currentWindow: WindowInfo? { (habits.currentWindowID ?? system.focusedWindowID()).flatMap { window($0) } }

    /// 习惯搭配：当前窗口 + 最常和它来回切的窗口
    func habitPair() -> (WindowInfo, WindowInfo)? {
        guard let cur = currentWindow,
              let other = Arranger.habitPair(focused: cur, windows: windows, coUsage: habits.coUsage(windows)) else { return nil }
        return (cur, other)
    }

    // MARK: 动作

    /// 去某个窗口。v1 自由浮动模式下直接唤醒并聚焦（不抢走当前工作区）；旧版强接管模式下请它上台。
    func focus(_ w: WindowInfo) {
        // 场景切换要先记录隐藏实例；不能在 handleActivation 判断场景之前抢先解隐藏。
        if stageActive, !stage.companions.contains(w.id), !settings.freeFloatUnassigned,
           !stage.isOnStage(w.id), handleActivation(w) { return }
        guard stage.unhideWindow(w) else { return }
        if stageActive {
            // 附属窗口（台上 App 弹出来的看图 / 预览）：就是浮着的，点它 = 切过去
            if stage.companions.contains(w.id) { system.focus(w.id); return }
            if settings.freeFloatUnassigned {
                // 如果它已经在台上（含叠放里），切到它；否则直接浮上来聚焦，不破坏当前工作区
                if stage.stackLocate(w.id) != nil { stage.raiseInStack(w.id); stageChanged(); return }
                if stage.isOnStage(w.id) { system.focus(w.id); return }
                if stash.isStashed(w.id) { stash.unstash(w.id); stashed = stash.entries; return }
                system.focus(w.id)
                return
            }
            stage.present(w)
            stageChanged()
            return
        }
        if stash.isStashed(w.id) { stash.unstash(w.id); stashed = stash.entries; return }
        system.focus(w.id)
    }

    /// 显式把当前（或指定）窗口加入当前屏幕的工作区：有空格放空格，满格则自动扩展一格（专注→左右→一主两辅→四宫格）
    @discardableResult
    func addWindowToCurrentWorkspace(_ targetWindow: WindowInfo? = nil) -> Bool {
        guard Permissions.accessibility else { Toast.show("需要先授予辅助功能权限"); return false }
        refresh(captureThumbs: false)
        let candidate = targetWindow ?? system.focusedWindow() ?? currentWindow
        guard let candidate, let w = window(candidate.id), w.pid == candidate.pid, w.bundleID == candidate.bundleID else {
            Toast.show("没有可加入的窗口"); return false
        }
        if !stageActive { enterStage() }
        guard stageActive else { return false }
        let u = w.displayUUID ?? stage.currentDisplay() ?? profile.main?.uuid ?? ""
        guard let d = profile.display(uuid: u) else { return false }
        if stage.isOnStage(w.id) {
            Toast.show("「\(short(w))」已经在当前工作区里了", seconds: 1.4)
            return true
        }
        if let plan = stage.planInsert(w.id, display: u, at: d.visible.center), stage.insert(w, plan: plan) {
            stageChanged()
            syncScenes()
            Toast.show("➕ 「\(short(w))」已加入当前工作区", seconds: 1.6)
            return true
        }
        if stage.present(w, on: u) {
            stageChanged()
            syncScenes()
            Toast.show("➕ 「\(short(w))」已放入当前工作区", seconds: 1.6)
            return true
        }
        Toast.show("当前工作区格子已满或已锁定", seconds: 1.6)
        return false
    }

    // MARK: 数字槽位

    var slotKey: String { settings.slotModifier.symbol }

    func slotLabel(_ id: UInt32) -> String? {
        guard settings.slotModifier != .off, let n = slots.slot(of: id) else { return nil }
        return "\(slotKey)\(n)"
    }

    /// ⌥n：跳到 n 号窗口；它已经在最前面时，跳回刚才那个
    func jumpSlot(_ n: Int) {
        guard Permissions.accessibility else { Toast.show("需要先授予辅助功能权限"); return }
        // 快速路径：钉住的窗口还在、句柄有缓存 → 不枚举全部窗口，直接过去（约 5ms，完整枚举要 100ms+）
        if let b = slots.bindings[n] {
            let current = system.focusedWindowID()
            let onStageOrOff = !stageActive || stage.isOnStage(b.windowID)
            if b.windowID == current {
                if let back = slotFrom, back != b.windowID, (!stageActive || stage.isOnStage(back)), system.quickFocus(back) {
                    slotFrom = b.windowID; slotRevision += 1; return
                }
            } else if onStageOrOff, !stash.isStashed(b.windowID), system.quickFocus(b.windowID) {
                // 记下「从哪来」：只认真实窗口（有的 App 报告的焦点窗口是隐藏小窗），取不到就用最近用过的
                slotFrom = current.flatMap { system.isCached($0) && window($0) != nil ? $0 : nil }
                    ?? habits.mru.first { $0 != b.windowID && system.isCached($0) }
                Toast.show("\(n) · \(DemoMode.windowLabel(b.appName, title: b.title))", seconds: 0.8)
                slotRevision += 1
                return
            }
        }
        let live = system.windows().filter { $0.pid != me }
        let current = system.focusedWindowID()
        switch slots.resolve(n, windows: live) {
        case .window(let w):
            if w.id == current, !(stageActive && stash.isStashed(w.id)) {
                // 回到刚才那个；记录丢了（或是隐藏窗口）就用最近用过的另一个窗口
                let liveIDs = Set(live.map(\.id))
                let back = [slotFrom].compactMap { $0 }.filter { liveIDs.contains($0) && $0 != w.id }.first
                    ?? habits.mru.first { liveIDs.contains($0) && $0 != w.id }
                if let back, let bw = live.first(where: { $0.id == back }) {
                    slotFrom = w.id
                    focus(bw)
                } else {
                    Toast.show("\(slotKey)\(n) 就是当前窗口", seconds: 0.9)
                }
                return
            }
            slotFrom = current.flatMap { c in live.contains { $0.id == c } ? c : nil } ?? habits.mru.first { id in live.contains { $0.id == id } }
            focus(w)
            Toast.show("\(n) · \(DemoMode.windowLabel(w.appName, title: w.title))", seconds: 0.8)
        case .app(let bid, let name):
            slotFrom = current
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                Toast.show("\(n) · 打开 \(name)", seconds: 1.2)
            } else {
                Toast.show("\(slotKey)\(n) 绑定的「\(name)」找不到了")
            }
        case .empty:
            if let w = slotSuggestions()[n] {
                if let (m, t) = emptySlotPress, m == n, Date().timeIntervalSince(t) < 3 {
                    emptySlotPress = nil
                    pinSlot(n, window: w)
                    focus(w)
                } else {
                    emptySlotPress = (n, Date())
                    Toast.show("\(slotKey)\(n) 还空着 · 推荐「\(short(w))」（你最常用的之一）· 再按一次 \(slotKey)\(n) 钉上并打开", seconds: 3)
                }
            } else {
                Toast.show("\(slotKey)\(n) 还是空的 · 按 \(slotKey)⇧\(n) 把当前窗口钉上来", seconds: 2.2)
            }
        }
        slotRevision += 1
    }

    /// ⌥⇧n：把窗口（默认是当前窗口）钉到 n 号
    func pinSlot(_ n: Int, window: WindowInfo? = nil) {
        guard let w = window ?? system.focusedWindow() ?? currentWindow else { Toast.show("没有可以钉住的窗口"); return }
        let old = slots.assign(n, displayable(w))
        let name = DemoMode.windowLabel(w.appName, title: w.title, limit: 20)
        Toast.show("📌 \(name) → \(slotKey)\(n)" + (old.map { "（替换了 \($0.appName)）" } ?? ""), seconds: 1.8)
        slotRevision += 1
    }

    func clearSlot(_ n: Int) { slots.clear(n); slotRevision += 1 }

    /// 槽位条用：n 号现在对应什么
    func slotTarget(_ n: Int) -> SlotTarget { slots.resolve(n, windows: windows) }

    /// 放到指定位置：舞台模式下是槽位（0 主位 / 1 副位），否则是左右半屏
    func place(_ w: WindowInfo, slot: Int, on display: String? = nil) {
        if stageActive {
            guard let u = display ?? stage.currentDisplay(), system.profile().display(uuid: u) != nil,
                  !stage.awayDisplays().contains(u) else { return }
            if slot >= 1, (stage.stage(for: u)?.spec.layout.slots ?? 1) < 2 { stage.setSpec(StageSpec(.split), display: u); stage.defaultSpec = StageSpec(.split) }
            stage.present(w, on: u, slot: slot)
            stageChanged()
            syncScenes()
        } else {
            snap(w, slot == 0 ? .leftHalf : .rightHalf, on: display)
        }
    }

    func toggleStash(_ w: WindowInfo) {
        if stageActive && stage.isOnStage(w.id) { stage.dismiss(w.id); stageChanged() }
        if isManuallyStashed(w.id) { stash.unstash(w.id) } else { stash.stash(displayable(w), original: stash.entry(w.id)?.originalFrame) }
        stashed = stash.entries
    }

    func stashFocused() {
        guard let id = habits.currentWindowID ?? system.focusedWindowID() else { return }
        if window(id) == nil { refresh(captureThumbs: false) }
        guard let w = window(id) else { return }
        refreshThumbnails([id])
        if stageActive && stage.isOnStage(id) { stage.dismiss(id); stageChanged() }
        stash.stash(w)
        stashed = stash.entries
        Toast.show("⏳ 稍后处理：\(w.shownTitle) · 在侧栏里等你", seconds: 1.8)
    }

    func togglePin(_ w: WindowInfo) {
        guard let live = window(w.id), live.pid == w.pid, live.bundleID == w.bundleID else { return }
        if let i = ContextResolver.pinnedIDs(pinned, in: windows).firstIndex(of: w.id) {
            pinned.remove(at: i)
        } else {
            pinned.append(ContextResolver.member(live))
        }
        saveContexts()
    }

    func snap(_ w: WindowInfo, _ region: Region, on display: String? = nil) {
        let current = system.profile()
        let uuid = display ?? displayable(w).displayUUID ?? current.main?.uuid
        guard let d = current.display(uuid: uuid) else { return }
        engine.undo.push("分屏", windows: windows)
        if stageActive {
            if stage.placeGeometry(w, frame: region.rel.absolute(in: d.visible), on: d.uuid) { stageChanged() }
            return
        }
        if stash.isStashed(w.id) { stash.release(w.id); stashed = stash.entries }
        system.setMinimized(w.id, false)
        system.setFrame(w.id, region.rel.absolute(in: d.visible))
        system.focus(w.id)
    }

    func undo() {
        if let l = engine.undoLast() { Toast.show("↩︎ 已撤销：\(l)") } else { Toast.show("没有可撤销的操作") }
    }

    /// 把一对窗口并排（习惯搭配）
    func pairUp(_ a: WindowInfo, _ b: WindowInfo) {
        if stageActive {
            let u = stage.currentDisplay() ?? profile.main?.uuid ?? ""
            stage.apply(scene: [(u, StageSpec(.split, ratio: 0.6), [a.id, b.id])])
            stageChanged()
        } else {
            arrangeNow([(profile.display(uuid: displayable(a).displayUUID) ?? profile.main, StageSpec(.split, ratio: 0.6), [a.id, b.id])])
        }
        Toast.show("🤝 并排：\(short(a)) ｜ \(short(b))")
    }

    func short(_ w: WindowInfo) -> String {
        let t = w.shownTitle
        return t.count > 14 ? String(t.prefix(14)) + "…" : t
    }

    /// 不进舞台，直接按版式摆好这些窗口（其余窗口不动）
    @discardableResult
    func arrangeNow(_ scenes: [(DisplayInfo?, StageSpec, [UInt32])], using live: AIWindowSnapshot? = nil) -> Bool {
        let snapshot = live ?? AIWindowSnapshot(profile: system.profile(), windows: system.windows())
        guard system.canObserve, system.profile() == snapshot.profile else { return false }
        var moves: [(WindowInfo, CGRect)] = []
        for (d, spec, ids) in scenes {
            guard let d, snapshot.profile.display(uuid: d.uuid) == d else { return false }
            let frames = StageGeometry.frames(StageGeometry.effective(spec, filled: ids.count), in: d.visible, gap: CGFloat(settings.stageGap))
            guard ids.count <= frames.count else { return false }
            for (id, frame) in zip(ids, frames) {
                guard let w = snapshot.windows[id], w.axAvailable else { return false }
                moves.append((w, frame))
            }
        }
        guard !moves.isEmpty else { return false }
        engine.undo.push("AI 排布", windows: moves.map(\.0))
        for (w, frame) in moves {
            guard !w.isMinimized || system.setMinimized(w.id, false), system.setFrame(w.id, frame) else {
                _ = engine.undoLast()
                return false
            }
        }
        for (w, _) in moves { stash.release(w.id) }
        stashed = stash.entries
        for (w, _) in moves.reversed() { system.focus(w.id) }
        return true
    }

    // MARK: 舞台

    func toggleStage() { stageActive ? exitStage() : enterStage() }

    /// 舞台日志：内存里留最近 300 条，同时写进 ~/Library/Logs/Weft/stage.log（重启 Weft 也不丢）
    var stageLog: [String] = [] {
        didSet {
            if stageLog.count > oldValue.count, let l = stageLog.last { StageLogFile.append(l) }
            if stageLog.count > 300 { stageLog.removeFirst(stageLog.count - 250) }
        }
    }
    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    /// 撤销上一步舞台操作（换了谁、换了版式、拖了位置……）
    func undoStage() {
        guard stageActive else { return }
        let scenes = showingScene
        guard stage.undo() else { Toast.show("没有可以撤销的了", seconds: 1.0); return }
        stageChanged()
        refocusStage()
        if showingScene == scenes { syncScenes() }
        Toast.show("↶ 回到上一步", seconds: 1.0)
    }

    /// 一键归位：乱了就按它
    func healStage() {
        guard stageActive else { return }
        stage.heal()
        stageChanged()
        Toast.show("✨ 归位：窗口回到各自的格子", seconds: 1.2)
    }

    func enterStage() {
        guard Permissions.accessibility else { Toast.show("需要先授予辅助功能权限"); return }
        guard !stageActive else { return }
        stage.enter(focused: system.focusedWindowID())
        beginStage()
        if SystemWindowSettings.stageManagerOn {
            Toast.show("⚠️ 系统的「台前调度」开着，会和 Weft 舞台抢窗口 · 建议在控制中心里关掉台前调度", seconds: 5)
        } else {
            Toast.show("🎭 舞台模式 · 切到哪个窗口它就上台 · 再按 \(settings.stageTrigger.display) 退出", seconds: 3.5)
        }
    }

    func beginStage() {
        guard stage.isActive, !stageActive else { return }
        stageGeneration &+= 1
        let generation = stageGeneration
        stageActive = true
        if !stageWasOn { stageWasOn = true; saveContexts() }
        lastStageFocus = nil
        if !profile.roleMap.isEmpty { lastRoleMap = profile.roleMap; for (r, u) in profile.roleMap { knownDisplays[r] = u } }
        assignHomes()
        stageTimer?.invalidate()
        var n = 0
        // 焦点变化靠通知即时响应（⌘Tab、点 Dock）；定时器只做兜底和每 2 秒一次的对账
        // 焦点一变（关了窗口、切了 App）就顺手对一次账：关窗后格子能马上补位，平时的对账就可以放慢
        system.onFocusChange = { [weak self] in MainActor.assumeIsolated { self?.stageFocusNotified() } }
        unhideObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, !app.isHidden else { return }
            MainActor.assumeIsolated { self?.stage.didUnhide(pid: app.processIdentifier) }
        }
        if launchObserver == nil {
            launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let b = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated { if let b { self?.appLaunched(b) } }
            }
        }
        if activationObserver == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                guard let model = self else { return }
                // App 激活后它的焦点窗口要过一小会儿才稳定
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak model] in
                    if model?.stageGeneration == generation { model?.stageFocusNotified() }
                }
            }
        }
        stageTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.stageGeneration == generation else { return }
                if self.missionControlPause() {
                    if self.wasDown { self.cancelDrag(); self.wasDown = false; self.stage.resetDrag() }
                    return
                }
                n += 1
                // 鼠标按着、刚松开 2 秒内：每 0.35 秒看一次（拖窗口归位要跟手）；平时放慢：
                // 焦点变化有系统通知即时处理，这里约 1 秒兜底一次；App 自己跑偏约 1.4 秒内归位
                let down = CGEventSource.buttonState(.combinedSessionState, button: .left)
                if down { self.lastMouseDown = Date() }
                let busy = down || Date().timeIntervalSince(self.lastMouseDown) < 2
                // 拖窗口过屏：画落点预览，松手插进去（要在磁吸之前处理，不然会被当成「拖进别的格子换位」）
                if down && !self.wasDown { self.dragBegan() }
                if down { self.dragMoved() }
                if !down && self.wasDown { self.dragEnded() }
                self.wasDown = down
                if busy || n % 3 == 0 { self.checkStageFocus() }
                if (busy || n % 4 == 0) && self.stage.settle() { self.stageChanged(); self.syncScenes() }
                // 全量对账要逐个问所有窗口，比较贵：有动静时约 2 秒一次，空闲时约 4 秒一次，焦点变化后立刻补一次
                if self.reconcileSoon || n % (busy ? 6 : 12) == 0 {
                    self.reconcileSoon = false
                    // 对账：真有窗口进出格子 / 藏起放回才通知界面（以前每 2 秒无条件刷新一遍，开着工作台时空闲也占 20% CPU）
                    let before = (self.stage.stages, self.stash.entries)
                    guard self.system.canObserve else { return }
                    let live = (self.stage.pendingSnapshot() ?? self.system.windows()).filter { $0.pid != self.me }
                    // 匹配和对账共享同一轮快照，赋值同时使 sceneAssignCache 失效。
                    if self.windows != live { self.windows = live }
                    self.seenWindows.formUnion(live.map(\.id))
                    self.stage.reconcile(mru: self.habits.mru, live: live)
                    if !self.closeWatch.isEmpty && !live.isEmpty { self.noteClosedWindows(before: self.closeWatch, live: live) }
                    if !live.isEmpty { self.closeWatch = live }
                    if self.stage.stages != before.0 || self.stash.entries != before.1 { self.stageChanged() }
                    self.reapAutoSolos(live: live)
                    self.fillPending(live: live)
                    self.restoreAfterTempEmpty()
                }
            }
        }
        stage.onRelayout = { [weak self] _ in self?.stageChanged() }
        stage.activationHandler = { [weak self] w in self?.handleActivation(w) ?? false }
        stage.refillAllowed = { [weak self] u, i in self?.sceneAllowsRefill(u, i) ?? true }
        stage.onMovedAway = { [weak self] id, from in
            self?.handMoved[id] = from
            self?.pendingLeft.append((id, from))
        }
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                let p = NSEvent.mouseLocation
                MainActor.assumeIsolated {
                    guard self?.stageGeneration == generation else { return }
                    self?.lastClick = (p, Date())
                    // 仅在旧版强接管模式下点 Dock 才弹「也在这些场景里」；v1 显式工作区模式零弹窗打扰
                    if self?.settings.freeFloatUnassigned == false, self?.clickedDock() == true {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            if self?.stageGeneration == generation { self?.offerAltsAfterDock() }
                        }
                    }
                }
            }
        }
        stage.isSceneMember = { [weak self] w in self?.bestScene(containing: w) != nil }
        stageChanged()
        onStageChanged(true)
    }

    /// 调度中心（四指上滑）开着时舞台暂停：那时窗口服务器报的是调度中心里缩略图的位置，
    /// 以前 Weft 以为后台窗口被拉回了屏幕，当场又把它们一个个藏回右下角（还把有的窗口改小了）。关掉后再等一会儿，等位置报回正常
    private var mcQuietUntil = Date.distantPast
    func missionControlPause() -> Bool {
        if MissionControl.isShowing {
            if mcQuietUntil < Date() { stageLog.append(Self.clock.string(from: Date()) + " 调度中心开着：舞台暂停") }
            mcQuietUntil = Date().addingTimeInterval(1.2)
            return true
        }
        return Date() < mcQuietUntil
    }

    private var activationObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var lastMouseDown = Date.distantPast
    private var wasDown = false

    // MARK: 拖进来插入
    //
    // 从另一块屏（或浮着的窗口）拖到某块屏上：那块屏的版式长一格把它插进去，拖动中显示落点。
    // 同一块屏里拖还是换位，随手 App 不管。

    var onDropPreview: (CGRect?, String) -> Void = { _, _ in }
    /// Tangrid / Loop 风格同屏边缘吸附 & 按住 ⌃ 网格落点预览回调（由 SnapController 接管）
    var onDragSnapUpdate: ((WindowInfo, CGPoint, NSEvent.ModifierFlags) -> Bool)?
    var onDragSnapFinish: ((WindowInfo) -> Bool)?
    var onDragSnapCancel: (() -> Void)?
    var onWindowDragChanged: (Bool) -> Void = { _ in }
    private var draggingWindow = false
    private var dragWin: WindowInfo?
    private var dragFrom: (frame: CGRect, display: String?, screens: Set<String>)?
    private enum DragTarget: Equatable {
        case stack(String, Int), snap(String), insert(StageManager.InsertPlan)
        var display: String {
            switch self {
            case .stack(let u, _), .snap(let u): return u
            case .insert(let plan): return plan.display
            }
        }
    }
    private var dragTarget: DragTarget?

    // MARK: 叠放

    /// 右键「叠到…」能选的格子：台上每个够大的、有窗口的格子
    func stackTargets(for w: WindowInfo) -> [(label: String, display: String, slot: Int)] {
        var out: [(label: String, display: String, slot: Int)] = []
        let multi = profile.displays.filter { stage.stage(for: $0.uuid) != nil }.count > 1
        for d in profile.displays {
            guard let st = stage.stage(for: d.uuid) else { continue }
            for (i, top) in st.slots.enumerated() {
                guard let top, top != w.id, stage.canStack(display: d.uuid, slot: i), let t = window(top) else { continue }
                let n = st.depth(i) + 1
                let screen = multi ? "\(role(of: d.uuid).map(DisplayProfile.roleName) ?? "屏幕") · " : ""
                out.append(("\(screen)\(DemoMode.windowLabel(t.appName, title: t.title, limit: 18))上面\(n > 1 ? "（已叠 \(n) 个）" : "")", d.uuid, i))
            }
        }
        return out
    }

    func stackWindow(_ w: WindowInfo, display u: String, slot i: Int) {
        guard stage.stackOnto(w, display: u, slot: i) else { Toast.show("这一格太小或锁着，叠不了", seconds: 1.4); return }
        stageChanged(); syncScenes()
    }

    // MARK: 从侧栏拖到格子

    private var shelfPlan: StageManager.InsertPlan?
    private var shelfStack: (display: String, slot: Int)?

    /// 侧栏里的一行被拖到了屏幕上：在鼠标下面的格子画落点
    func shelfDragMoved(_ w: WindowInfo, cancel: Bool) {
        guard stageActive, !cancel else { shelfPlan = nil; shelfStack = nil; onDropPreview(nil, ""); return }
        let p = CGEvent(source: nil)?.location ?? .zero
        if NSEvent.modifierFlags.contains(.shift), let (u, i) = stage.slotHit(p), let top = stage.stage(for: u)?.slots[i], top != w.id,
           stage.canStack(display: u, slot: i), let base = stage.baseSlotFrames(u).dropFirst(i).first {
            let k = min((stage.stage(for: u)?.depth(i) ?? 0) + 1, DisplayStage.maxStack - 1)
            if shelfStack?.display != u || shelfStack?.slot != i {
                shelfStack = (u, i); shelfPlan = nil
                onDropPreview(StageManager.layer(base, k, of: k), "叠上去 · 第 \(k + 1) 层")
            }
            return
        }
        let hadStack = shelfStack != nil
        shelfStack = nil
        guard let u = profile.displays.first(where: { $0.frame.contains(p) })?.uuid, let plan = stage.planInsert(w.id, display: u, at: p) else {
            shelfPlan = nil; onDropPreview(nil, ""); return
        }
        if plan != shelfPlan || hadStack {
            shelfPlan = plan
            let grows = plan.slots.compactMap { $0 }.count > (stage.stage(for: u)?.windows.count ?? 0)
            onDropPreview(plan.frame, plan.replaces != nil ? "换掉这一格 · 按住 ⇧ 叠上去" : grows ? "插到这里 · \(plan.spec.layout.title)" : "放这里")
        }
    }

    /// 松手：放进去了返回 true
    func shelfDragEnded(_ w: WindowInfo, cancel: Bool) -> Bool {
        defer { shelfPlan = nil; shelfStack = nil; onDropPreview(nil, "") }
        guard stageActive, !cancel, let previous = shelfStack?.display ?? shelfPlan?.display,
              system.profile().display(uuid: previous) != nil else { return false }
        shelfDragMoved(w, cancel: false)
        if let (u, i) = shelfStack { stackWindow(w, display: u, slot: i); return true }
        let p = CGEvent(source: nil)?.location ?? .zero
        guard shelfPlan != nil, let u = system.profile().displays.first(where: { $0.frame.contains(p) })?.uuid, let plan = stage.planInsert(w.id, display: u, at: p) else { return false }
        guard stage.insert(w, plan: plan) else { return false }
        stageChanged(); syncScenes()
        system.focus(w.id)
        return true
    }

    // MARK: 常用 App

    struct TopApp: Identifiable {
        let id: String
        let name: String
        let icon: NSImage
        let windows: [WindowInfo]
        let onStage: Bool
    }

    /// 最近最常用的几个 App（按使用时间、越近越算数）。没开着的也列出来，点一下打开
    func topApps(_ n: Int) -> [TopApp] {
        var skip = Set(settings.floatingApps)
        if let me = Bundle.main.bundleIdentifier { skip.insert(me) }
        let staged = stageActive ? stage.onStage : []
        return habits.topApps(n + 4, exclude: skip).compactMap { a -> TopApp? in
            let ws = windows.filter { $0.bundleID == a.bundleID }.sorted { (habits.mru.firstIndex(of: $0.id) ?? 999) < (habits.mru.firstIndex(of: $1.id) ?? 999) }
            let icon: NSImage
            if let w = ws.first { icon = appIcon(w.pid) }
            else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.bundleID) { icon = NSWorkspace.shared.icon(forFile: url.path) }
            else { return nil }   // 卸载了
            return TopApp(id: a.bundleID, name: ws.first?.appName ?? a.appName, icon: icon, windows: ws, onStage: ws.contains { staged.contains($0.id) })
        }.prefix(n).map { $0 }
    }

    func openTopApp(_ a: TopApp) {
        if let w = a.windows.first(where: { stageActive && stage.isOnStage($0.id) }) ?? a.windows.first { focus(w); return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        Toast.show("正在打开 \(a.name)…", seconds: 1.4)
    }

    private func dragBegan() {
        cancelDrag()
        guard let w = system.focusedWindow() else { dragWin = nil; return }
        dragWin = w
        dragFrom = (w.frame, profile.display(containing: w.frame.center)?.uuid, Set(profile.displays.map(\.uuid)))
        // 拖动期间预览要跟手：单独开一个快的计时器，松手就停（平时不花这份 CPU）
        dragTimer?.invalidate()
        let t = Timer(timeInterval: 0.06, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.dragWin != nil, CGEventSource.buttonState(.combinedSessionState, button: .left) else { t.invalidate(); return }
                self.dragMoved()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        dragTimer = t
    }
    private var dragTimer: Timer?

    private func clearDragTarget() {
        if dragTarget != nil { onDropPreview(nil, "") }
        dragTarget = nil
        onDragSnapCancel?()
    }

    private func cancelDrag() {
        clearDragTarget()
        dragWin = nil; dragFrom = nil
        dragTimer?.invalidate(); dragTimer = nil
        if draggingWindow { draggingWindow = false; onWindowDragChanged(false) }
    }

    private func dragMoved() {
        guard let w = dragWin, let from = dragFrom, let f = system.frames(of: [w.id])[w.id],
              abs(f.minX - from.frame.minX) + abs(f.minY - from.frame.minY) > 30,
              abs(f.width - from.frame.width) < 4, let p = CGEvent(source: nil)?.location,
              let d = profile.displays.first(where: { $0.frame.contains(p) }),
              !stage.awayDisplays().contains(d.uuid) else { clearDragTarget(); return }
        if !draggingWindow { draggingWindow = true; onWindowDragChanged(true) }
        let mods = NSEvent.modifierFlags
        if mods.contains(.shift), let (u, i) = stage.slotHit(p), let top = stage.stage(for: u)?.slots[i], top != w.id,
           stage.canStack(display: u, slot: i), let base = stage.baseSlotFrames(u).dropFirst(i).first {
            onDragSnapCancel?()
            if dragTarget != .stack(u, i) {
                dragTarget = .stack(u, i)
                let k = min((stage.stage(for: u)?.depth(i) ?? 0) + 1, DisplayStage.maxStack - 1)
                onDropPreview(StageManager.layer(base, k, of: k), "叠上去 · 第 \(k + 1) 层")
            }
            return
        }
        if onDragSnapUpdate?(w, p, mods) == true {
            if dragTarget != .snap(d.uuid) { onDropPreview(nil, "") }
            dragTarget = .snap(d.uuid)
            return
        }
        let u = d.uuid
        guard !settings.floatingApps.contains(w.bundleID), u != from.display, let plan = stage.planInsert(w.id, display: u, at: p) else {
            clearDragTarget()
            return
        }
        if dragTarget != .insert(plan) {
            dragTarget = .insert(plan)
            let n = plan.slots.compactMap { $0 }.count
            let label = plan.replaces != nil ? (plan.replaces.flatMap { stage.locate($0) }.map { stage.canStack(display: $0.0, slot: $0.1) } == true ? "换掉这一格 · 按住 ⇧ 叠上去" : "换掉这一格") : (n > (stage.stage(for: u)?.windows.count ?? 0) ? "插到这里 · \(plan.spec.layout.title)" : "放这里")
            onDropPreview(plan.frame, label)
        }
    }

    private func dragEnded() {
        defer { cancelDrag() }
        guard let w = dragWin, let from = dragFrom else { return }
        let current = system.profile()
        // 拔屏后系统会把鼠标挪到主屏，此时不能在新位置重新命中。
        guard from.screens.isSubset(of: Set(current.displays.map(\.uuid))) else {
            stage.resetDrag(committed: true)
            return
        }
        if let old = dragTarget?.display, current.display(uuid: old) == nil || stage.awayDisplays().contains(old) {
            stage.resetDrag(committed: true)
            return
        }
        if profile != current { profile = current }
        dragMoved()   // 统一以松手时的窗口位置、光标和修饰键决定最终落点
        guard let target = dragTarget else { return }
        stage.resetDrag(committed: true)
        switch target {
        case .stack(let u, let i):
            if stage.stackOnto(w, display: u, slot: i) { stageChanged(); syncScenes() }
        case .snap:
            _ = onDragSnapFinish?(w)
        case .insert(let plan):
            if stage.insert(w, plan: plan) { stageChanged(); syncScenes() }
        }
    }

    private var reconcileSoon = false
    private var lastStuckCheck = Date.distantPast

    private func stageFocusNotified() {
        guard stageActive, !missionControlPause() else { return }
        checkStageFocus()
        reconcileSoon = true
    }

    private func checkStageFocus() {
        guard stageActive, let id = system.focusedWindow()?.id else { return }
        // 键盘焦点停在后台（屏幕外）的窗口上 = 一定不对（你打的字进了看不见的窗口）：即使是同一个窗口，也每秒重新判断一次
        let stuck = id == lastStageFocus && stash.isStashed(id) && !stage.isOnStage(id) && Date().timeIntervalSince(lastStuckCheck) > 1
        guard id != lastStageFocus || stuck else { return }
        if stuck { lastStuckCheck = Date() }
        lastStageFocus = id
        onBackdropUpdate()
        switch stage.focusChanged(id) {
        case .promoted: lastClick = nil; stageChanged()
        case .later: lastStageFocus = nil   // Weft 刚摆完窗口，等一下再判断，别把这次切换丢了
        case .onStage, .ignored: lastClick = nil
        }
    }

    private func removeStageListeners() {
        stageGeneration &+= 1
        stageTimer?.invalidate(); stageTimer = nil
        system.onFocusChange = {}
        if let o = activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); activationObserver = nil }
        if let o = launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); launchObserver = nil }
        if let o = unhideObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); unhideObserver = nil }
        if let monitor = clickMonitor { NSEvent.removeMonitor(monitor); clickMonitor = nil }
        cancelDrag()
        shelfPlan = nil; shelfStack = nil; onDropPreview(nil, "")
        wasDown = false; reconcileSoon = false; lastStageFocus = nil; lastMouseDown = .distantPast
        stage.resetDrag()
        stage.onRelayout = { _ in }; stage.activationHandler = nil; stage.isSceneMember = nil
        stage.refillAllowed = { _, _ in true }; stage.onMovedAway = { _, _ in }
    }

    func exitStage() {
        guard stageActive else { stage.exit(); return }
        guard stage.exit() else { Toast.show("屏幕锁着，解锁后再退出舞台"); return }
        removeStageListeners()
        stageActive = false
        stageWasOn = false
        lastClick = nil
        for id in Set(showingScene.values) { dropIfBlank(id) }
        handMoved.removeAll(); pendingLeft.removeAll()
        showingScene.removeAll()
        pausedSceneWrites.removeAll()
        sceneHistory = SceneHistory()
        saveContexts()
        stashed = stash.entries
        stageChanged()
        onStageChanged(false)
        Toast.show("已退出舞台模式，其余窗口已回到原位")
    }

    func stageChanged() {
        if stashed != stash.entries { stashed = stash.entries }
        stageRevision += 1
    }
    var onStageRevision: () -> Void = {}

    /// 当前屏幕的舞台（面板打开在哪块屏，就是哪块）
    var currentStage: DisplayStage? { stage.stage(for: stage.currentDisplay()) }

    /// 面板打开 / 关闭时调用：舞台控制条操作面板所在的那块屏幕
    func pinStageDisplay(_ screen: NSScreen?) {
        guard let screen, let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            stage.pinnedDisplay = nil; return
        }
        stage.pinnedDisplay = profile.displays.first { $0.id == n.uint32Value }?.uuid
        stageRevision += 1
    }

    func selectStageDisplay(_ uuid: String) { stage.pinnedDisplay = uuid; stageRevision += 1 }

    /// 舞台控制条可以切换的屏幕（多屏时显示）
    var stageDisplays: [(uuid: String, name: String)] {
        profile.displays.map { ($0.uuid, $0.isBuiltin ? "笔记本" : String($0.name.prefix(10))) }
    }

    /// 换版式：已有的窗口留在前面的格子，空出来的格子由界面弹候选让你挑
    func setStageLayout(_ layout: StageLayout, display: String? = nil) {
        guard stageActive else { return }
        let u = display ?? stage.currentDisplay()
        var spec = stage.stage(for: u)?.spec ?? StageSpec(layout)
        if spec.layout != layout { spec = StageSpec(layout, mirrored: spec.mirrored) }
        stage.setSpec(spec, display: u)
        stage.defaultSpec = StageSpec(layout)
        stageChanged()
        refocusStage()
        syncScenes()
        if let u, stage.stage(for: u)?.emptySlots.isEmpty == false { onPickSlot(u, nil) }
    }

    /// 谁有资格上台、谁排前面：
    /// 1. 和主位窗口「经常一起用」的（本机习惯，来回切换次数）
    /// 2. 住在这块屏上的
    /// 3. 最近用过的
    func stageCandidates(for u: String?) -> [WindowInfo] {
        let main = u.flatMap { stage.stage(for: $0)?.windows.first }
        let all = mruOrder().filter { !stage.isOnStage($0.id) && stage.stageable($0) }
        var together: [UInt32: Int] = [:]
        if let main {
            for (a, b, n) in habits.coUsage(windows) where a == main || b == main { together[a == main ? b : a] = n }
        }
        return all.enumerated().sorted { x, y in
            let cx = together[x.element.id] ?? 0, cy = together[y.element.id] ?? 0
            if (cx >= 2) != (cy >= 2) { return cx >= 2 }
            if cx >= 2 && cy >= 2 && cx != cy { return cx > cy }
            let hx = stage.homeDisplay(x.element.id) == u || x.element.displayUUID == u
            let hy = stage.homeDisplay(y.element.id) == u || y.element.displayUUID == u
            return hx != hy ? hx : x.offset < y.offset
        }.map(\.element)
    }

    /// 把窗口放进某个格子（原来的退到后台；它本来在别的格子就互换）
    func assignStageSlot(display u: String, slot: Int, with w: WindowInfo) {
        stage.present(w, on: u, slot: slot, focus: false)
        stageChanged()
        refocusStage()
        syncScenes()
    }

    func clearStageSlot(display u: String, slot: Int) { stage.clear(display: u, slot: slot); stageChanged(); refocusStage(); syncScenes() }

    /// Weft 自己换下了「正拿着键盘焦点」的窗口时：焦点还停在已经退到后台的窗口上，
    /// 这时再 ⌘Tab 到同一个 App，系统认为焦点没变，什么都不会发生。所以把焦点交给台上当前格子的窗口
    func refocusStage() {
        guard stageActive else { return }
        if let f = system.focusedWindowID(), stage.isOnStage(f) || !stash.isStashed(f) { return }
        guard let u = stage.currentDisplay(), !stage.awayDisplays().contains(u), let st = stage.stage(for: u), let id = st.slots[st.active] ?? st.windows.first else { return }
        system.focus(id)
        lastStageFocus = id
    }

    func toggleSlotLock(display u: String, slot: Int) {
        stage.toggleLock(display: u, slot: slot)
        let on = stage.stage(for: u)?.locked.contains(slot) == true
        Toast.show(on ? "🔒 锁住了：切别的窗口不会换掉这个格子" : "🔓 解锁了", seconds: 1.2)
        stageRevision += 1
    }

    /// 由 AppDelegate 接上：在屏幕上的格子里弹出候选（slot 为 nil = 第一个空格子）
    var onPickSlot: (String, Int?) -> Void = { _, _ in }

    func cycleStageRatio(display: String? = nil) {
        let u = display ?? stage.currentDisplay()
        guard var spec = stage.stage(for: u)?.spec, !spec.ratioChoices.isEmpty else { return }
        let i = spec.ratioChoices.firstIndex { abs($0 - spec.ratio) < 0.01 } ?? -1
        spec.ratio = spec.ratioChoices[(i + 1) % spec.ratioChoices.count]
        stage.setSpec(spec, display: u)
        stageChanged()
        syncScenes()
    }

    func mirrorStage(display: String? = nil) {
        let u = display ?? stage.currentDisplay()
        guard var spec = stage.stage(for: u)?.spec else { return }
        spec.mirrored.toggle()
        stage.setSpec(spec, display: u)
        stageChanged()
        syncScenes()
    }

    func swapStage() { stage.swapMain(); stageChanged(); syncScenes() }

    func dismissFromStage(_ id: UInt32) { stage.dismiss(id); stageChanged(); refocusStage(); syncScenes() }

    // MARK: 事情

    func enter(_ c: WorkContext, focusMode: Bool = false) {
        if c.plan?.count == 1 { switchScene(c, on: nil); return }
        if c.plan != nil, applyPlan(c) { return }
        let members = resolved(c)
        guard !members.isEmpty else { Toast.show("「\(c.name)」的窗口都已关闭"); return }
        if stageActive || focusMode {
            // 舞台：把这件事最近用过的 1~3 个窗口请上台，其余退到后台
            let order = habits.mru
            let ranked = members.sorted { (order.firstIndex(of: $0.id) ?? 999) < (order.firstIndex(of: $1.id) ?? 999) }
            let u = stage.currentDisplay() ?? profile.main?.uuid ?? ""
            let wide = (profile.display(uuid: u)?.visible.width ?? 0) >= 1800
            let n = min(ranked.count, wide ? 3 : 2)
            let spec = n == 1 ? StageSpec(.focus) : n == 2 ? StageSpec(.split, ratio: 0.6) : StageSpec(.mainStack)
            stage.apply(scene: [(u, spec, ranked.prefix(n).map(\.id))])
            if !stageActive { beginStage() } else { stageChanged() }
            Toast.show("\(c.emoji) 舞台：「\(c.name)」· 其余 \(members.count - n) 个在后台")
            return
        }
        engine.undo.push("进入：\(c.name)", windows: windows)
        for w in members where stash.isStashed(w.id) { stash.unstash(w.id, focus: false) }
        stashed = stash.entries
        if let saved = c.layouts[profile.fingerprint] {
            let layout = Layout(fingerprint: profile.fingerprint, profile: profile, windows: saved, savedAt: Date(), manual: true)
            Executor.apply(LayoutPlanner.plan(layout: layout, windows: members, profile: profile), using: system)
        }
        for w in members.reversed() { system.setMinimized(w.id, false); system.focus(w.id) }
        Toast.show("\(c.emoji) 进入「\(c.name)」· \(members.count) 个窗口")
    }

    func rememberLayout(_ c: WorkContext) {
        guard let i = contexts.firstIndex(where: { $0.id == c.id }) else { return }
        let members = resolved(c)
        contexts[i].layouts[profile.fingerprint] = LayoutPlanner.capture(windows: members, profile: profile, manual: true).windows
        contexts[i].members = members.map(ContextResolver.member)
        saveContexts()
        Toast.show("📐 已记住「\(c.name)」在当前屏幕组合下的摆放")
    }

    func delete(_ c: WorkContext) {
        trashScenes([c.id])
        saveContexts()
    }

    /// 展示顺序、组合及往返记录在原子写成功后才发布。读坏的库不参与迁移和写入。
    @discardableResult
    func saveContexts(order: [String]? = nil) -> Bool {
        guard !store.isReadOnly("contexts.json") else {
            if order != nil { Toast.show("场景库只读，未保存更改") }
            return false
        }
        // 组合里引用的场景被删了：那一块去掉，剩不到两块的组合也去掉
        let ids = Set(contexts.map(\.id))
        var db = contextDB(order: order)
        db.combos = combos.compactMap { c in
            var c = c
            c.parts.removeAll { !ids.contains($0.sceneID) }
            return c.parts.count >= 2 ? c : nil
        }
        guard store.save(db, "contexts.json") else {
            Toast.show("场景保存失败，请检查文件权限和可用空间")
            return false
        }
        if let next = db.sceneOrder, sceneOrder != next { sceneOrder = next }
        if let next = db.combos, combos != next { combos = next }
        sceneHistory.prune(keeping: ids)
        // 原地编辑把自动场景转成了正式场景，屏上的 ID 没变，仍应从此刻起参与往返。
        for (u, id) in showingScene { sceneHistory.record(contexts.first { $0.id == id }, on: u) }
        objectWillChange.send()
        return true
    }

    private func contextDB(order: [String]? = nil) -> ContextDB {
        var db = ContextDB()
        db.contexts = contexts
        db.sceneOrder = SceneOrder(contexts, ids: order ?? sceneOrder).ids
        db.pinned = pinned
        db.combos = combos
        db.soloMigrated = true
        db.trash = Array(trash.suffix(60))
        db.stageWasOn = stageWasOn
        db.lastShowing = roleShowing
        return db
    }

    // MARK: AI

    /// 没配置模型就去设置页
    private func requireAI() -> Bool {
        if aiConfig.isConfigured { return true }
        Toast.show("先选一个 AI 模型（Magpie / DeepSeek / 通义…）", seconds: 3)
        NotificationCenter.default.post(name: .init("WeftOpenSettings"), object: "ai")
        return false
    }

    @Published var deskSummary: String?

    private func invalidateAI() {
        discardProposal()
        cancelArrangement()
        cancelTidyAdvice()
        tidyItems.removeAll { $0.kind == .ai }
        digestRequest.cancel()
        digesting = false
    }

    func cancelOrganizer(from source: OrganizerSource) {
        guard organizerSource == source else { return }
        organizerRequest.cancel()
        organizerSource = nil
        organizing = false
    }

    /// 检查屏幕 UUID 及顺序、进程、应用、标题。不得按新的屏幕下标或相似标题补位。
    private func liveSnapshot(for snapshot: AIWindowSnapshot, ids: [UInt32], forLibrary: Bool = false) -> AIWindowSnapshot? {
        guard system.canObserve, Permissions.accessibility, !ids.isEmpty, system.profile() == snapshot.profile else { return nil }
        let bundles = Set(ids.compactMap { snapshot.windows[$0]?.bundleID })
        let windows = system.windows(refreshing: bundles)
        let live = AIWindowSnapshot(profile: system.profile(), windows: windows)
        guard live.profile == snapshot.profile, ids.allSatisfy({ id in
            guard let w = live.windows[id], snapshot.matches(w) else { return false }
            // 其他桌面上的窗口可作计划成员，不能试摆。原本可操作的窗口失去 AX 时拒绝降级。
            if forLibrary, snapshot.windows[id]?.axAvailable == false, !w.axAvailable {
                return !isFloating(w.bundleID) && !isTempFloating(w.bundleID) && w.displayUUID == snapshot.windows[id]?.displayUUID
            }
            return stage.stageable(w)
        }) else { return nil }
        return live
    }

    private func usageStats(_ candidates: [WindowInfo]) -> (days: [UInt32: Double], minutes: [UInt32: Double]) {
        guard memory.enabled else { return ([:], [:]) }
        let now = Date()
        var days: [UInt32: Double] = [:], minutes: [UInt32: Double] = [:]
        for w in candidates {
            if let last = habits.lastFocused(w), last > .distantPast { days[w.id] = now.timeIntervalSince(last) / 86400 }
            minutes[w.id] = habits.focusMinutes(w)
        }
        return (days, minutes)
    }

    /// 仅发送本次入口里的要求。重新生成先撤销旧提案，失败时也不能保存上一轮。
    func organize(request: String = "", from source: OrganizerSource = .tidy) {
        discardProposal()
        guard requireAI() else { return }
        refresh(captureThumbs: false)
        var desktops: [UInt32: (display: Int, desktop: Int)] = [:]
        if windows.contains(where: { !$0.axAvailable }) {
            for desk in DeskMap.read(profile: profile) {
                guard let index = profile.displays.firstIndex(where: { $0.uuid == desk.uuid }) else { continue }
                for space in desk.spaces where !space.isCurrent && !space.isFullscreen {
                    for w in space.windows { desktops[w.id] = (index, space.index) }
                }
            }
        }
        let cands = windows.filter { w in
            if w.axAvailable { return stage.stageable(w) }
            return desktops[w.id] != nil && !w.title.isEmpty && w.frame.width >= 300 && w.frame.height >= 200
                && !isFloating(w.bundleID) && !isTempFloating(w.bundleID)
        }
        guard !cands.isEmpty else { aiMessage = "当前没有能加入场景的窗口"; return }
        let snapshot = AIWindowSnapshot(profile: profile, windows: cands)
        let stats = usageStats(cands)
        var input = Organizer.Input(windows: cands, profile: profile, coUsage: memory.enabled ? habits.coUsage(cands) : [],
                                    minutes: stats.minutes, lastUsedDays: stats.days, desktops: desktops,
                                    redact: Set(aiConfig.redactTitlesFor), memory: memory.promptLines)
        input.request = request
        input.floating = settings.floatingApps.map { appName(bundleID: $0) }
        input.existing = scenes.map { c in
            ["name": c.name, "display": c.home.map(DisplayProfile.roleName) ?? "没归屏",
             "apps": (c.plan?.first?.members ?? []).filter { !$0.bundleID.isEmpty }.map { appName(bundleID: $0.bundleID) }] as [String: Any]
        }
        for w in cands { if let m = stage.learnedMin[w.id] { input.minWidth[w.id] = Double(m) } }
        let organizer = Organizer(config: aiConfig)
        organizing = true
        organizerSource = source
        organizerRequest.run({ try await organizer.propose(input) }) { [weak self] result in
            guard let self else { return }
            self.organizing = false
            self.organizerSource = nil
            do {
                let advice = try result.get()
                guard !advice.proposals.isEmpty else { self.aiMessage = "AI 没整理出合适的场景"; return }
                guard self.liveSnapshot(for: snapshot, ids: advice.proposals.flatMap(\.windowIDs), forLibrary: true) != nil else {
                    self.aiMessage = "屏幕或窗口已变化，请重新整理"; return
                }
                self.proposalSnapshot = snapshot
                self.proposal = advice.proposals
                self.proposedFloating = Array(Set(cands.filter { advice.floatingApps.contains($0.appName) }.map(\.bundleID))).sorted()
                self.floatingReason = advice.floatingReason
                self.deskSummary = advice.summary.isEmpty ? nil : advice.summary
            } catch {
                self.aiMessage = "AI 整理失败 · \(AIError.message(error))"
            }
        }
    }

    /// 生成增量后先落盘，成功才发布到界面。旧场景及组合保持原序和内容。
    @discardableResult
    func acceptProposal() -> String? {
        guard !store.isReadOnly("contexts.json") else { aiMessage = "场景库只读，已暂停保存"; return nil }
        guard !organizing, let proposals = proposal, let snapshot = proposalSnapshot,
              let live = liveSnapshot(for: snapshot, ids: proposals.flatMap(\.windowIDs), forLibrary: true),
              let additions = snapshot.additions(proposals, live: live, contexts: contexts, combos: combos) else {
            aiMessage = "场景为空或屏幕、窗口已变化，请重新整理"; return nil
        }
        var db = contextDB()
        db.contexts += additions.contexts
        db.sceneOrder = SceneOrder(db.contexts, ids: db.sceneOrder).ids
        db.combos = combos + additions.combos
        guard store.save(db, "contexts.json") else { aiMessage = "场景写入失败，请检查文件权限和可用空间"; return nil }
        contexts = db.contexts
        sceneOrder = db.sceneOrder ?? []
        combos = db.combos ?? []
        discardProposal()
        let linked = additions.combos.isEmpty ? "" : "，\(additions.combos.count) 组新绑定"
        Toast.show("✨ 新建了 \(additions.contexts.count) 个场景" + linked, seconds: 3)
        return additions.contexts.first?.id
    }

    /// 按场景的版式摆上舞台
    func applyPlan(_ c: WorkContext) -> Bool {
        guard let plan = c.plan, !plan.isEmpty else { return false }
        refresh(captureThumbs: false)
        var scene: [(display: String, spec: StageSpec, windows: [UInt32])] = []
        var used = Set<UInt32>()
        for pl in plan {
            let d = pl.displayUUID.flatMap { profile.display(uuid: $0) }
                ?? (profile.displays.indices.contains(pl.displayIndex) ? profile.displays[pl.displayIndex] : profile.main)
            guard let d, !scene.contains(where: { $0.display == d.uuid }) else { continue }
            var ids: [UInt32] = []
            for m in pl.members {
                if let w = ContextResolver.resolve([m], in: windows.filter { !used.contains($0.id) && $0.axAvailable }).first {
                    ids.append(w.id); used.insert(w.id)
                }
            }
            guard !ids.isEmpty else { continue }
            scene.append((d.uuid, StageGeometry.effective(pl.spec, filled: ids.count), ids))
        }
        guard !scene.isEmpty else { return false }
        stage.apply(scene: scene)
        if !stageActive { beginStage() } else { stageChanged() }
        if let sig = currentCombo()?.signature, contexts.contains(where: { $0.id == c.id }) { sceneBySig[sig] = c.id }
        Toast.show("\(c.emoji) \(c.name)")
        return true
    }

    /// 去掉 AI 建议里的一个场景
    func dropProposal(_ name: String) {
        withAnimation { proposal?.removeAll { $0.name == name } }
        if proposal?.isEmpty == true { discardProposal() }
    }

    func discardProposal() {
        organizerRequest.cancel()
        organizing = false
        organizerSource = nil
        proposal = nil
        proposalSnapshot = nil
        proposedFloating = []
        floatingReason = ""
        deskSummary = nil
        aiMessage = nil
    }

    /// 在第一笔窗口操作前暂停这些屏的自动保存。若试摆失败，恢复之前的保护范围。
    private func preview(_ scenes: [ArrangedScene], snapshot: AIWindowSnapshot) -> Bool {
        guard let live = liveSnapshot(for: snapshot, ids: scenes.flatMap(\.windowIDs)),
              snapshot.validates(scenes, live: live) else { return false }
        let plan = scenes.map { scene in
            (snapshot.profile.displays[scene.displayIndex].uuid, scene.spec, scene.windowIDs.map(Optional.some), [UInt32: [UInt32]]())
        }
        let previous = pausedSceneWrites
        pausedSceneWrites.formUnion(plan.map(\.0))
        guard !stage.applySlots(plan, requireAll: true).isEmpty else {
            pausedSceneWrites = previous
            return false
        }
        if !stageActive { beginStage() } else { stageChanged() }
        return true
    }

    func tryProposal(_ p: ContextProposal) {
        guard proposal?.contains(p) == true, let snapshot = proposalSnapshot, preview(p.scenes, snapshot: snapshot) else {
            Toast.show("无法完整试摆，请检查屏幕和窗口后重新整理"); return
        }
        Toast.show("\(p.emoji) 试摆：\(p.name) · 重新切换工作区可恢复自动保存")
    }

    // MARK: 记忆

    private var comboSig = ""
    private var comboSince = Date()
    private var comboLogged = false
    /// 用场景摆出来的组合：签名 → 场景 id
    private var sceneBySig: [String: String] = [:]

    /// 现在舞台上的组合
    func currentCombo() -> ComboEntry? {
        guard stageActive else { return nil }
        var parts: [ComboEntry.Part] = []
        for (i, d) in profile.displays.enumerated() {
            guard let st = stage.stage(for: d.uuid) else { continue }
            let ms = st.windows.compactMap { window($0) }.map(ContextResolver.member)
            if !ms.isEmpty { parts.append(.init(displayIndex: i, layout: st.spec.layout, members: ms)) }
        }
        return parts.isEmpty ? nil : ComboEntry(parts: parts, at: Date(), minutes: 0)
    }

    /// 同一组窗口在舞台上稳定摆了 3 分钟：记一笔
    private func comboTick() {
        guard tick % 5 == 0, let c = currentCombo() else { return }
        let sig = c.signature
        if sig != comboSig { comboSig = sig; comboSince = Date(); comboLogged = false; return }
        let mins = Date().timeIntervalSince(comboSince) / 60
        guard !comboLogged, mins >= 3 else { return }
        comboLogged = true
        var e = c
        e.at = comboSince
        e.minutes = mins
        e.sceneID = sceneBySig[sig]
        memory.log(e)
        memoryRevision += 1
    }

    func setMemoryEnabled(_ enabled: Bool) {
        guard memory.enabled != enabled else { return }
        invalidateAI()
        memory.enabled = enabled
        memoryRevision += 1
    }

    func clearMemory() {
        invalidateAI()
        memory.clearAll()
        memoryRevision += 1
    }

    /// 仅由记忆页的手动复盘按钮触发。
    func digestMemory() {
        guard memory.enabled, !digesting, requireAI() else { return }
        digesting = true
        let stats = MemoryStats.build(habits: habits.db, combos: memory.patterns(minCount: 2),
                                      scenes: Dictionary(contexts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }),
                                      redact: Set(aiConfig.redactTitlesFor))
        let mine = memory.notes.filter { $0.source == .user }.map(\.text)
        let advisor = MemoryAdvisor(config: aiConfig)
        digestRequest.run({ try await advisor.digest(stats: stats, userNotes: mine) }) { [weak self] result in
            guard let self else { return }
            self.digesting = false
            guard self.memory.enabled else { return }
            do {
                let notes = try result.get()
                guard self.memory.replaceAINotes(notes) else { Toast.show("没有可用的新笔记，保留原笔记"); return }
                self.memoryRevision += 1
                Toast.show("🧠 记住了 \(notes.count) 条习惯")
            } catch {
                Toast.show("AI 复盘失败 · \(AIError.message(error))")
            }
        }
    }

    /// 侧栏「此刻」：这个时间你通常在用的摆法 / 常这样摆但还没存成场景
    enum Moment {
        case scene(WorkContext, MemoryStore.Pattern)
        case routine(MemoryStore.Pattern)
        case save(MemoryStore.Pattern)
    }

    func moment() -> Moment? {
        guard memory.enabled else { return nil }
        let current = currentCombo()?.signature
        if let r = memory.routine(), r.signature != current {
            if let id = r.sceneID, let c = contexts.first(where: { $0.id == id }) { return .scene(c, r) }
            return .routine(r)
        }
        let saved = Set(contexts.compactMap { c in c.plan.map { plan in
            plan.flatMap { $0.members.map { "\($0.bundleID)|\(MemoryStore.normalize($0.title))" } }.sorted().joined(separator: "&")
        } })
        if let p = memory.patterns(minCount: 3).first(where: { $0.sceneID == nil && !saved.contains($0.signature) && !memory.isDismissed("save:" + $0.signature) }) {
            return .save(p)
        }
        return nil
    }

    func dismissMoment(_ m: Moment) {
        switch m {
        case .scene(_, let p), .routine(let p): memory.dismiss("routine:" + p.signature)
        case .save(let p): memory.dismiss("save:" + p.signature)
        }
        memoryRevision += 1
    }

    private func plan(from p: MemoryStore.Pattern) -> [ScenePlacement] {
        p.sample.parts.map { part in
            ScenePlacement(displayUUID: profile.displays.indices.contains(part.displayIndex) ? profile.displays[part.displayIndex].uuid : nil,
                           displayIndex: part.displayIndex, spec: StageSpec(part.layout), members: part.members)
        }
    }

    /// 按记下来的摆法摆出来
    func applyPattern(_ p: MemoryStore.Pattern) {
        var c = WorkContext(name: "上次的摆法", emoji: "🕘", color: 0, members: p.sample.parts.flatMap(\.members))
        c.plan = plan(from: p)
        if !applyPlan(c) { Toast.show("这些窗口现在没开") }
    }

    /// 存成场景（名字先用 App 名，之后可以在总控里改）
    func savePattern(_ p: MemoryStore.Pattern) {
        let apps = p.sample.parts.flatMap(\.members).map { $0.bundleID.split(separator: ".").last.map(String.init) ?? "" }
        let names = p.sample.parts.flatMap(\.members).compactMap { m in windows.first { $0.bundleID == m.bundleID }?.appName }
        let name = (names.isEmpty ? apps : names).prefix(3).joined(separator: " + ")
        var c = WorkContext(name: name, emoji: "📌", color: contexts.count, members: p.sample.parts.flatMap(\.members))
        c.plan = plan(from: p)
        let split = SceneBook.split([c])
        contexts.append(contentsOf: split.contexts)
        combos.append(contentsOf: split.combos)
        guard saveContexts(order: sceneOrder) else {
            contexts.removeLast(split.contexts.count)
            combos.removeLast(split.combos.count)
            return
        }
        sceneBySig[p.signature] = c.id
        memory.dismiss("save:" + p.signature)
        memoryRevision += 1
        Toast.show("📌 存成场景「\(name)」· 在总控里点它一键摆出来")
    }

    // MARK: 推荐编号

    /// 空着的数字推荐给最常用、还没编号的窗口（每个窗口只推荐一次）
    func slotSuggestions() -> [Int: WindowInfo] {
        let taken = Set(windows.compactMap { slots.slot(of: $0.id) != nil ? $0.id : nil })
        let empty = SlotStore.range.filter { if case .empty = slots.resolve($0, windows: windows) { return true }; return false }
        let ranked = windows.filter { !taken.contains($0.id) && $0.axAvailable && habits.focusMinutes($0) >= 5 }
            .sorted { habits.focusMinutes($0) > habits.focusMinutes($1) }
        var out: [Int: WindowInfo] = [:]
        var seenApps = Set<String>()
        var it = ranked.makeIterator()
        for n in empty {
            // 同一个 App 只推荐一个窗口（微信一个号码就够）
            while let w = it.next() {
                if seenApps.insert(w.bundleID).inserted { out[n] = w; break }
            }
        }
        return out
    }

    /// 用推荐编号：钉上并切过去
    func acceptSlotSuggestion(_ n: Int) {
        guard let w = slotSuggestions()[n] else { return }
        pinSlot(n, window: w)
        focus(w)
    }

    // MARK: 桌面

    @Published var deskMap: [DeskDisplay] = []
    @Published var deskBusy = false

    func refreshDeskMap() { deskMap = DeskMap.read(profile: system.profile()) }

    /// 删掉空桌面（当前桌面不删）
    func removeEmptyDesktops() {
        refreshDeskMap()
        runDesktopRemoval(deskMap.map { d in d.spaces.filter { $0.isEmpty && !$0.isCurrent }.map(\.index) }, label: "空桌面")
    }

    /// 每块屏只留当前桌面：其他桌面删掉，上面的窗口由系统挪过来
    func mergeDesktops() {
        refreshDeskMap()
        runDesktopRemoval(deskMap.map { d in d.spaces.filter { !$0.isCurrent && !$0.isFullscreen }.map(\.index) }, label: "桌面")
    }

    private func runDesktopRemoval(_ plan: [[Int]], label: String) {
        let total = plan.reduce(0) { $0 + $1.count }
        guard total > 0, !deskBusy else { return }
        deskBusy = true
        hubOverlay = nil
        onHideHub()
        MissionControl.removeDesktops(plan) { [weak self] n in
            guard let self else { return }
            self.deskBusy = false
            self.refreshDeskMap()
            self.refresh(captureThumbs: false)
            Toast.show(n > 0 ? "🗂 删掉了 \(n) 个\(label)" : "没能删掉桌面（调度中心没响应），可以手动在调度中心里点「×」", seconds: 3)
        }
    }

    var onHideHub: () -> Void = {}

    // MARK: 整理

    @Published var tidyItems: [TidyItem] = []
    @Published var tidyThinking = false
    @Published private(set) var tidyChecking = false
    private var tidyCheck: Task<Void, Never>?
    @Published var tidySummary: String?

    private var tidyExcluded: Set<UInt32> { stage.onStage.union(stash.entries.map(\.windowID)) }

    private func runningApp(_ app: NSRunningApplication) -> RunningApp? {
        guard app.activationPolicy == .regular, app.processIdentifier != me, !app.isTerminated, !app.isHidden,
              let bundle = app.bundleIdentifier, !bundle.isEmpty else { return nil }
        return RunningApp(pid: app.processIdentifier, bundleID: bundle, name: app.localizedName ?? "",
                          isActive: app.isActive, launchedAt: app.launchDate)
    }

    func tidy() {
        cancelTidyCheck()
        cancelTidyAdvice()
        cancelOrganizer(from: .tidy)
        hubOverlay = .tidy
        refreshDeskMap()
        refresh(captureThumbs: false)
        let empty = system.confirmedWindowless
        let apps = NSWorkspace.shared.runningApplications.compactMap(runningApp)
            .filter { empty.contains($0.pid) && $0.launchedAt != nil }
        tidyItems = TidyRules.scan(windows: windows, excluding: tidyExcluded, apps: apps, focusedID: currentWindow?.id,
                                   lastFocused: { [habits] in habits.lastFocused($0) })
    }

    private func cancelTidyAdvice() {
        tidyRequest.cancel()
        tidyThinking = false
        tidySummary = nil
    }

    /// 仅由「请 AI 补充建议」触发。模型不能覆盖本地建议、用户已改的动作或勾选状态。
    func tidyWithAI() {
        guard tidyVisible, !tidyChecking, requireAI() else { return }
        cancelTidyAdvice()
        tidyItems.removeAll { $0.kind == .ai }
        refresh(captureThumbs: false)
        let excluded = tidyExcluded
        let wins = windows.filter { !excluded.contains($0.id) && $0.axAvailable }
        guard !wins.isEmpty else { tidySummary = "没有可补充建议的窗口"; return }
        let snapshot = AIWindowSnapshot(profile: profile, windows: wins)
        let stats = usageStats(wins)
        let advisor = TidyAdvisor(config: aiConfig)
        let focused = currentWindow?.id, recent = memory.enabled ? habits.mru : []
        let redact = Set(aiConfig.redactTitlesFor), notes = memory.promptLines
        tidyThinking = true
        tidyRequest.run({
            try await advisor.advise(windows: wins, focused: focused, recent: recent, lastUsedDays: stats.days,
                                     minutes: stats.minutes, redact: redact, memory: notes)
        }) { [weak self] result in
            guard let self, self.tidyVisible else { return }
            self.tidyThinking = false
            do {
                let advice = try result.get()
                guard self.system.canObserve, self.system.profile() == snapshot.profile else {
                    self.tidySummary = "屏幕已变化，请重新整理"; return
                }
                let live = self.system.windows(refreshing: Set(advice.items.map(\.bundleID)))
                let protected = self.tidyExcluded.union([self.currentWindow?.id, self.system.focusedWindowID()].compactMap { $0 })
                let available = Set(live.filter { $0.axAvailable && snapshot.matches($0) }.map(\.id)).subtracting(protected)
                let have = Set(self.tidyItems.map(\.id))
                self.tidyItems += advice.items.filter {
                    $0.action != .quit && !have.contains($0.id) && $0.windowID.map(available.contains) == true
                }
                self.tidySummary = advice.summary.isEmpty ? "AI 已检查，建议需要手动勾选" : advice.summary
            } catch {
                self.tidySummary = "AI 判断失败 · \(AIError.message(error))（规则建议仍然可用）"
            }
        }
    }

    private func executeTidy(_ item: TidyItem) -> Bool {
        guard system.canObserve, Permissions.accessibility else { return false }
        // 每次动作前强制重读目标 App。上一次关窗可能刚使另一扇窗获得焦点。
        let live = system.windows(refreshing: [item.bundleID])
        let focused = Set([system.focusedWindowID(), currentWindow?.id].compactMap { $0 })
        guard let process = NSRunningApplication(processIdentifier: item.pid), let app = runningApp(process),
              TidyRules.canExecute(item, windows: live, excluded: tidyExcluded, focused: focused, app: app) else { return false }
        if item.action == .quit {
            guard item.kind == .idleApp, item.launchedAt != nil, system.confirmedWindowless.contains(item.pid),
                  !process.isActive, !process.isHidden else { return false }
            return process.terminate()
        }
        guard let id = item.windowID, let w = live.first(where: { $0.id == id }) else { return false }
        switch item.action {
        case .close: return system.close(id)
        case .stash: return stash.stash(w, original: w.frame)
        case .minimize: return system.setMinimized(id, true)
        case .quit: return false
        }
    }

    private func cancelTidyCheck() {
        tidyCheck?.cancel()
        tidyCheck = nil
        tidyChecking = false
    }

    /// AX 按下关闭按钮、App 接收退出请求后，仍可能弹出确认框或拒绝操作。
    func runTidy() {
        guard tidyVisible, !tidyChecking else { return }
        let picked = tidyItems.filter(\.checked)
        guard !picked.isEmpty else { return }
        cancelTidyAdvice()
        tidyChecking = true
        let requested = picked.filter(executeTidy)
        stashed = stash.entries
        tidyCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, self.tidyVisible else { return }
            self.finishTidy(picked: picked, requested: requested)
        }
    }

    private func finishTidy(picked: [TidyItem], requested: [TidyItem]) {
        tidyCheck = nil
        tidyChecking = false
        let live = system.windows(refreshing: Set(requested.map(\.bundleID)))
        let done = requested.filter { item in
            guard system.canObserve else { return false }
            if item.action == .quit {
                guard let app = NSRunningApplication(processIdentifier: item.pid) else { return true }
                return app.isTerminated || (app.launchDate != nil && app.launchDate != item.launchedAt)
            }
            guard let id = item.windowID else { return false }
            if item.action == .close { return !system.exists(id) }
            guard let w = live.first(where: { $0.id == id && $0.pid == item.pid && $0.bundleID == item.bundleID }) else { return false }
            return item.action == .minimize ? w.isMinimized : stash.isStashed(id) && stash.isParked(w)
        }
        let ids = Set(done.map(\.id))
        tidyItems.removeAll { ids.contains($0.id) }
        stashed = stash.entries
        let failed = picked.count - done.count
        if failed > 0 {
            for i in tidyItems.indices { tidyItems[i].checked = false }
            tidySummary = "\(failed) 项已变化、未完成或等待确认，已保留并取消勾选。请检查后重试。"
        }
        var parts = TidyAction.allCases.compactMap { action -> String? in
            let n = done.filter { $0.action == action }.count
            return n == 0 ? nil : "\(action.title) \(n) 项"
        }
        if failed > 0 { parts.append("跳过或失败 \(failed) 项") }
        Toast.show(parts.isEmpty ? "没有需要整理的" : "🧹 " + parts.joined(separator: "，"), seconds: 3.5)
        refresh()
        if tidyItems.isEmpty { hubOverlay = nil }
    }

    // MARK: AI 排布

    private func cancelArrangement() {
        arrangerRequest.cancel()
        arranging = false
        arrangementSnapshot = nil
        arrangeOptions = nil
        arrangeMessage = nil
    }

    func arrange() {
        hubOverlay = .arrange
        cancelArrangement()
        guard aiConfig.isConfigured else { arrangeMessage = "还没有选择 AI 模型。上面的「习惯搭配」不需要 AI，可以先用。"; return }
        refresh(captureThumbs: false)
        let cands = windows.filter { stage.stageable($0) }.map(displayable)
        guard !cands.isEmpty else { arrangeMessage = "当前没有能摆上舞台的窗口"; return }
        let snapshot = AIWindowSnapshot(profile: profile, windows: cands)
        var input = ArrangeInput(windows: cands, profile: profile, focused: currentWindow?.id,
                                 recent: memory.enabled ? habits.mru : [], coUsage: memory.enabled ? habits.coUsage(cands) : [],
                                 contexts: contexts.map { ($0.name, resolved($0).map(\.id).filter { snapshot.windows[$0] != nil }) },
                                 redact: Set(aiConfig.redactTitlesFor))
        input.memory = memory.promptLines
        let arranger = Arranger(config: aiConfig)
        arranging = true
        arrangerRequest.run({ try await arranger.propose(input) }) { [weak self] result in
            guard let self, self.arrangeVisible else { return }
            self.arranging = false
            do {
                let opts = try result.get()
                guard !opts.isEmpty else { self.arrangeMessage = "AI 没给出可用的方案，换个模型或再试一次"; return }
                let ids = opts.flatMap(\.scenes).flatMap(\.windowIDs)
                guard self.liveSnapshot(for: snapshot, ids: ids) != nil else {
                    self.arrangeMessage = "屏幕或窗口已变化，请重新生成"; return
                }
                self.arrangementSnapshot = snapshot
                self.arrangeOptions = opts
            } catch {
                self.arrangeMessage = "AI 排布失败 · \(AIError.message(error))"
            }
        }
    }

    func applyArrangement(_ option: ArrangementOption, stageMode: Bool) -> Bool {
        guard arrangeVisible, arrangeOptions?.contains(option) == true, let snapshot = arrangementSnapshot else { return false }
        if stageMode {
            guard preview(option.scenes, snapshot: snapshot) else {
                arrangeMessage = "无法完整试摆，请检查窗口和屏幕后重新生成"; return false
            }
        } else {
            let ids = option.scenes.flatMap(\.windowIDs)
            guard let live = liveSnapshot(for: snapshot, ids: ids), snapshot.validates(option.scenes, live: live) else {
                arrangeMessage = "屏幕或窗口已变化，请重新生成"; return false
            }
            let plan = option.scenes.map { (snapshot.profile.displays[$0.displayIndex], $0.spec, $0.windowIDs) }
            let previous = pausedSceneWrites
            if stageActive {
                pausedSceneWrites.formUnion(plan.map { $0.0.uuid })
                pausedSceneWrites.formUnion(ids.compactMap { stage.locate($0)?.display ?? stage.stackLocate($0)?.display })
            }
            guard arrangeNow(plan, using: live) else {
                pausedSceneWrites = previous
                arrangeMessage = "摆放失败，请检查窗口和屏幕"; return false
            }
        }
        hubOverlay = nil
        Toast.show("✨ 已按「\(option.name)」摆好\(stageMode ? "，其余窗口在后台" : "")")
        return true
    }

    func modelLabel() -> String { aiConfig.isConfigured ? aiConfig.model : "未配置" }
}


/// 舞台日志落盘：按天加日期，超过 2MB 就把旧的挪成 stage.old.log
enum StageLogFile {
    static let url: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Weft", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("stage.log")
    }()
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    static func append(_ line: String) {
        let fm = FileManager.default
        if let n = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, n > 2_000_000 {
            let old = url.deletingLastPathComponent().appendingPathComponent("stage.old.log")
            try? fm.removeItem(at: old); try? fm.moveItem(at: url, to: old)
        }
        guard let data = (day.string(from: Date()) + " " + line + "\n").data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }
}
