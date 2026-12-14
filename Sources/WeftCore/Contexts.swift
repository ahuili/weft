import AppKit
import CoreGraphics
import Foundation

/// 「事情」：一组为了同一件事打开的窗口，可跨 App、跨屏幕。
public struct WorkContext: Codable, Identifiable, Equatable {
    public struct Member: Codable, Equatable {
        public var bundleID: String
        public var title: String
        public var lastWindowID: UInt32?
        /// 声明式匹配规则：窗口标题包含此关键词（不区分大小写）即稳定命中，重启/切标签后也不失效
        public var titleKeyword: String?
        /// 声明式匹配规则：仅按 App 匹配（不挑具体标题，适合单窗 App 如微信/终端/Codex）
        public var matchAppOnly: Bool?
        public init(bundleID: String, title: String, lastWindowID: UInt32? = nil, titleKeyword: String? = nil, matchAppOnly: Bool? = nil) {
            self.bundleID = bundleID; self.title = title; self.lastWindowID = lastWindowID
            self.titleKeyword = titleKeyword?.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.titleKeyword?.isEmpty == true { self.titleKeyword = nil }
            self.matchAppOnly = self.titleKeyword == nil && matchAppOnly == true ? true : nil
        }

        /// 旧数据可能同时设置两种规则，范围更窄的关键词优先。
        public var keyword: String? {
            guard let k = titleKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty else { return nil }
            return k
        }
        public var appOnly: Bool { keyword == nil && matchAppOnly == true }
        public var hasRule: Bool { keyword != nil || appOnly }

        public mutating func setRule(keyword: String?, appOnly: Bool) {
            titleKeyword = appOnly ? nil : keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
            if titleKeyword?.isEmpty == true { titleKeyword = nil }
            matchAppOnly = appOnly ? true : nil
        }
    }

    public var id: String
    public var name: String
    public var emoji: String
    public var color: Int
    public var members: [Member]
    /// 显示器指纹 → 该事情的布局
    public var layouts: [String: [SavedWindow]] = [:]
    /// 场景：每块屏用什么版式、每个格子放谁（AI 整理桌面给出的；有它时「进入」= 按它摆上舞台）
    public var plan: [ScenePlacement]?
    /// 旧版自动临时场景，或用户刚建、尚未放入首窗的空桌面。
    public var autoSolo: Bool?
    /// 这个场景属于哪块屏：laptop / ext1 / ext2…（见 DisplayProfile.role）。nil = 还没归屏（老数据），每块屏都列出来
    public var home: String?
    /// 可选：为该场景单独指定的背景幕布风格（nil = 跟随全局设置）
    public var backdrop: CurtainLook?
    /// 收进回收站的时间（只在 ContextDB.trash 里有值）
    public var removedAt: Date?

    public init(id: String = UUID().uuidString, name: String, emoji: String, color: Int, members: [Member]) {
        self.id = id; self.name = name; self.emoji = emoji; self.color = color; self.members = members
    }

    /// 自动回写必须保留临时缺席的随手成员，包括压在格子下面的窗口。
    package func includesFloatingApp(_ apps: Set<String>) -> Bool {
        guard !apps.isEmpty, let pl = plan?.first else { return false }
        return pl.members.contains { apps.contains($0.bundleID) }
            || pl.stacks?.contains { pile in pile.contains { apps.contains($0.bundleID) } } == true
    }

    package enum PlacementChange { case unchanged, updated, promoted }

    /// 自动回写只服务于空桌面和旧自动场景。正式场景只通过显式更新修改蓝图。
    package mutating func syncPlacement(_ pl: ScenePlacement, firstWindowName: String?, floatingApps: Set<String>) -> PlacementChange {
        guard autoSolo == true, !includesFloatingApp(floatingApps) else { return .unchanged }
        let old = plan?.first
        guard old?.members.map(\.bundleID) != pl.members.map(\.bundleID) || old?.members.map(\.lastWindowID) != pl.members.map(\.lastWindowID)
            || old?.layout != pl.layout || abs((old?.ratio ?? 0) - pl.ratio) > 0.005 || old?.mirrored != pl.mirrored
            || old?.stacks?.map({ $0.map(\.bundleID) }) != pl.stacks?.map({ $0.map(\.bundleID) })
            || old?.stacks?.map({ $0.map(\.lastWindowID) }) != pl.stacks?.map({ $0.map(\.lastWindowID) }) else { return .unchanged }
        let wasBlank = members.isEmpty
        plan = [pl]
        members = pl.members.filter { !$0.bundleID.isEmpty }
        guard !members.isEmpty else { return .updated }
        let stacked = pl.stacks?.contains { !$0.isEmpty } == true
        guard wasBlank || members.count > 1 || stacked else { return .updated }
        if wasBlank, let firstWindowName {
            name = firstWindowName
            emoji = "🪟"
        }
        autoSolo = nil
        return .promoted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        emoji = try c.decode(String.self, forKey: .emoji)
        color = try c.decode(Int.self, forKey: .color)
        members = try c.decode([Member].self, forKey: .members)
        layouts = try c.decode([String: [SavedWindow]].self, forKey: .layouts)
        plan = try c.decodeIfPresent([ScenePlacement].self, forKey: .plan)
        autoSolo = try c.decodeIfPresent(Bool.self, forKey: .autoSolo)
        home = try c.decodeIfPresent(String.self, forKey: .home)
        backdrop = c.decodeCurtainLook(forKey: .backdrop)
        removedAt = try c.decodeIfPresent(Date.self, forKey: .removedAt)
    }
}

public struct ScenePlacement: Codable, Equatable {
    public var displayUUID: String?
    /// 屏幕不认识时（换了显示器）按序号兜底
    public var displayIndex: Int
    public var layout: StageLayout { didSet { relativeFrames = nil } }
    public var ratio: Double { didSet { relativeFrames = nil } }
    public var mirrored: Bool { didSet { relativeFrames = nil } }
    /// 仅显式保存自由几何时出现。旧场景仍按版式和间距计算。
    package var relativeFrames: [CGRect?]?
    /// 按格子顺序
    public var members: [WorkContext.Member]
    /// AI 给这块屏单独起的名字（拆成独立场景时用）
    public var name: String?
    /// 叠放：第 i 格最上面那个窗口下面还压着谁（从最底下开始）。没有叠放的场景为 nil
    public var stacks: [[WorkContext.Member]]?

    public init(displayUUID: String?, displayIndex: Int, spec: StageSpec, members: [WorkContext.Member], name: String? = nil) {
        self.displayUUID = displayUUID; self.displayIndex = displayIndex
        self.layout = spec.layout; self.ratio = spec.ratio; self.mirrored = spec.mirrored; self.members = members
        self.relativeFrames = spec.relativeFrames
        self.name = name
    }

    public var spec: StageSpec {
        var spec = StageSpec(layout, ratio: ratio, mirrored: mirrored)
        spec.relativeFrames = relativeFrames
        return spec
    }

    /// 分配结果先放各格的顶层，再依次放每格的栈底。这里按从底到顶的顺序还原。
    package func pileIndices(_ j: Int) -> [Int] {
        guard members.indices.contains(j) else { return [] }
        let st = stacks ?? []
        let off = members.count + st.prefix(j).reduce(0) { $0 + $1.count }
        return (j < st.count ? Array(off..<(off + st[j].count)) : []) + [j]
    }

    /// 预览和落位共用。空格不前移，顶层不可控时由栈内最后一个可用窗口补上。
    package func resolvedSlots(_ ids: [UInt32?], used: inout Set<UInt32>, usable: (UInt32) -> Bool)
        -> (slots: [UInt32?], stacks: [UInt32: [UInt32]]) {
        var slots: [UInt32?] = []
        var piles: [UInt32: [UInt32]] = [:]
        for j in members.indices.prefix(layout.slots) {
            var live: [UInt32] = []
            if !members[j].bundleID.isEmpty {
                for k in pileIndices(j) where ids.indices.contains(k) {
                    guard let id = ids[k], !used.contains(id), usable(id) else { continue }
                    used.insert(id)
                    live.append(id)
                }
            }
            slots.append(live.last)
            if live.count > 1, let top = live.last { piles[top] = Array(live.dropLast()) }
        }
        while slots.last == .some(nil) { slots.removeLast() }
        return (slots, piles)
    }
}

/// 场景组合：几个场景同时摆在几块屏上（「笔记本放回消息 + 大屏放写代码」）。
/// 记的是「上次放在哪块屏」，那块屏不在时按顺序放到别的屏——场景本身不绑屏幕
public struct SceneCombo: Codable, Identifiable, Equatable {
    public struct Part: Codable, Equatable {
        public var sceneID: String
        public var displayUUID: String?
        public var displayIndex: Int
        public init(sceneID: String, displayUUID: String?, displayIndex: Int) {
            self.sceneID = sceneID; self.displayUUID = displayUUID; self.displayIndex = displayIndex
        }
    }
    public var id: String
    public var name: String
    public var emoji: String
    public var parts: [Part]
    /// 绑定（联动）：切到其中任何一个场景时，别的屏跟着切到组合里对应的那个。nil / false = 只是个能一键摆出来的组合
    public var linked: Bool?
    public init(id: String = UUID().uuidString, name: String, emoji: String, parts: [Part], linked: Bool? = nil) {
        self.id = id; self.name = name; self.emoji = emoji; self.parts = parts; self.linked = linked
    }
    public var isLinked: Bool { linked == true }
}

/// 本次舞台会话内的往返记录。临时独享会清掉 showingScene，所以单独保留最后一次正式落位。
package struct SceneHistory {
    private var lastFormal: [String: String] = [:]
    package private(set) var previousSceneByDisplay: [String: String] = [:]

    package init() {}

    package mutating func record(_ scene: WorkContext?, on display: String) {
        guard let scene, scene.plan?.count == 1, scene.autoSolo != true, scene.id != lastFormal[display] else { return }
        previousSceneByDisplay[display] = lastFormal[display]
        lastFormal[display] = scene.id
    }

    /// 临时独享和空桌面不覆盖最近一次实际落位的正式工作区。
    package func workspace(on display: String, showing: [String: String], previous: String?,
                           roleScene: String?, contexts: [WorkContext]) -> WorkContext? {
        for id in [showing[display], previous, lastFormal[display], roleScene].compactMap({ $0 }) {
            if let c = contexts.first(where: { $0.id == id && $0.plan?.count == 1 && $0.autoSolo != true }) { return c }
        }
        return nil
    }

    package mutating func prune(keeping ids: Set<String>) {
        lastFormal = lastFormal.filter { ids.contains($0.value) }
        previousSceneByDisplay = previousSceneByDisplay.filter { ids.contains($0.value) }
    }
}

/// 场景 = 一块屏上的一个版式 + 几个窗口，可以摆到任意一块屏上。
public enum SceneBook {
    /// 正在显示、等待落位或被联动和历史组合引用的场景不能被批量回收。
    package static func protectedScenes(showing: [String: String], waking: [String: String], combos: [SceneCombo]) -> Set<String> {
        Set(showing.values).union(waking.values).union(combos.flatMap { $0.parts.map(\.sceneID) })
    }

    package static func autoSoloCleanup(_ scenes: [WorkContext], protecting protected: Set<String>) -> (ids: [String], skipped: Int) {
        let all = scenes.filter { $0.autoSolo == true }
        let ids = all.filter { !protected.contains($0.id) }.map(\.id)
        return (ids, all.count - ids.count)
    }

    /// nil 表示原屏继续关联正式工作区，不回收、不改成员、不自动切到其他场景。
    package static func autoSolosAfterMove(_ id: UInt32, from u: String, contexts: [WorkContext],
                                           showing: [String: String]) -> [String]? {
        if let sid = showing[u], contexts.contains(where: { $0.id == sid && $0.autoSolo != true }) { return nil }
        return contexts.compactMap { c in
            guard c.autoSolo == true, c.members.count == 1, c.members[0].lastWindowID == id,
                  !showing.contains(where: { $0.key != u && $0.value == c.id }) else { return nil }
            return c.id
        }
    }

    /// 先取得每屏可保存的完整快照。通过检查后才能准备新增场景，避免留下单屏副本。
    package static func comboPlacements(_ profile: DisplayProfile, current: (String) -> ScenePlacement?) -> [ScenePlacement]? {
        var seen = Set<String>()
        let placements = profile.displays.compactMap { d -> ScenePlacement? in
            guard seen.insert(d.uuid).inserted, let pl = current(d.uuid), pl.displayUUID == d.uuid,
                  pl.members.contains(where: { !$0.bundleID.isEmpty }) else { return nil }
            return pl
        }
        return placements.count >= 2 ? placements : nil
    }

    /// 只有明确唤醒整张休眠场景才能绕过自动启动开关。多个格子、多个场景共用一份在途请求。
    public static func launchCandidates(_ members: [WorkContext.Member], autoLaunchMissing: Bool, wakeRequested: Bool,
                                        dormant: Bool, inFlight: Set<String>) -> Set<String> {
        guard autoLaunchMissing || (wakeRequested && dormant) else { return [] }
        return Set(members.map(\.bundleID).filter { !$0.isEmpty }).subtracting(inFlight)
    }

    /// 只回收本轮见过、现在确实没有活窗口的旧自动场景。同一个 App 的不同窗口各有自己的场景。
    public static func expiredAutoSolos(_ contexts: [WorkContext], live: [WindowInfo], showing: Set<String>,
                                        seen: inout Set<String>, usedAt: [String: Date], now: Date = Date(),
                                        isHidden: (String) -> Bool, exists: (UInt32) -> Bool = { _ in false }) -> [String] {
        guard !live.isEmpty else { return [] }   // 锁屏、AX 暂时不可用
        let running = Set(live.map(\.bundleID))
        var expired: [String] = []
        for c in contexts where c.autoSolo == true && !c.members.isEmpty {
            guard let pl = c.plan?.first else { continue }
            let members = (pl.members + (pl.stacks ?? []).flatMap { $0 }).filter { !$0.bundleID.isEmpty }
            guard !members.isEmpty else { continue }
            // 同一 App、甚至标题也相同的另一个窗口，不能替从没打开过的场景登记为「本次见过」。
            let observed = members.contains { m in
                if let id = m.lastWindowID { return live.contains { $0.id == id && $0.bundleID == m.bundleID } }
                return !ContextResolver.resolve([m], in: live).isEmpty
            }
            if observed { seen.insert(c.id) }
            guard seen.contains(c.id), !showing.contains(c.id), now.timeIntervalSince(usedAt[c.id] ?? .distantPast) >= 4,
                  members.allSatisfy({ !running.contains($0.bundleID) && !isHidden($0.bundleID) && $0.lastWindowID.map(exists) != true }) else { continue }
            expired.append(c.id)
        }
        return expired
    }

    /// 一个场景只管一块屏。旧的 / AI 给的「一个场景跨两块屏」拆成两个独立场景 + 一个组合
    public static func split(_ contexts: [WorkContext]) -> (contexts: [WorkContext], combos: [SceneCombo]) {
        var out: [WorkContext] = []
        var combos: [SceneCombo] = []
        for c in contexts {
            guard let plan = c.plan, plan.count > 1 else { out.append(c); continue }
            let parts = plan.sorted { $0.displayIndex < $1.displayIndex }
            var comboParts: [SceneCombo.Part] = []
            var names = Set(out.map(\.name))
            for (k, pl) in parts.enumerated() {
                var s: WorkContext
                if k == 0 {
                    s = c
                    if let n = pl.name, !n.isEmpty, !names.contains("\(c.name) · \(n)") { s.name = "\(c.name) · \(n)" }
                } else {
                    var name = pl.name.map { "\(c.name) · \($0)" } ?? "\(c.name) · \(appNames(pl.members))"
                    if names.contains(name) { name = "\(c.name) · \(k + 1)" }
                    s = WorkContext(name: name, emoji: c.emoji, color: c.color, members: pl.members)
                }
                s.members = pl.members
                s.plan = [pl]
                names.insert(s.name)
                out.append(s)
                comboParts.append(.init(sceneID: s.id, displayUUID: pl.displayUUID, displayIndex: pl.displayIndex))
            }
            combos.append(SceneCombo(name: c.name, emoji: c.emoji, parts: comboParts))
        }
        return (out, combos)
    }

    /// 「钉钉 + Telegram」：拆出来的场景没有名字时，用里面的 App 起名
    static func appNames(_ ms: [WorkContext.Member]) -> String {
        var seen = Set<String>()
        let names = ms.compactMap { m -> String? in
            // 正在运行的 App 用系统显示的名字（钉钉、企业微信），不然退回到 App 文件名
            if let n = NSRunningApplication.runningApplications(withBundleIdentifier: m.bundleID).first?.localizedName { return n }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: m.bundleID) else { return m.bundleID.split(separator: ".").last.map(String.init) }
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }.filter { seen.insert($0).inserted }
        return names.isEmpty ? "副屏" : names.prefix(2).joined(separator: " + ")
    }

    /// 组合里每个场景放哪块屏：上次那块屏在就放回去，不在就按顺序放到还空着的屏；屏幕不够的部分不摆
    public static func assign(_ combo: SceneCombo, to profile: DisplayProfile) -> [(sceneID: String, display: String)] {
        var used = Set<String>()
        var out: [(String, String)] = []
        var rest: [SceneCombo.Part] = []
        for p in combo.parts {
            if let u = p.displayUUID, profile.display(uuid: u) != nil, !used.contains(u) { used.insert(u); out.append((p.sceneID, u)) } else { rest.append(p) }
        }
        let free = profile.displays.filter { !used.contains($0.uuid) }
        for (p, d) in zip(rest.sorted { $0.displayIndex < $1.displayIndex }, free) { out.append((p.sceneID, d.uuid)) }
        return out
    }
}

public struct ContextDB: Codable {
    public var contexts: [WorkContext] = []
    /// 仅用于展示。窗口弱匹配仍按 contexts 原序分配。
    public var sceneOrder: [String]?
    public var combos: [SceneCombo]?
    public var pinned: [WorkContext.Member] = []
    /// 老数据里「自动开的单独场景」已经补过标记了
    public var soloMigrated: Bool?
    /// 最近收掉的场景（自动收掉的、你删的）：7 天内能在场景工作台里找回来
    public var trash: [WorkContext]?
    /// 舞台模式开着时退出 / 重启的：下次启动自动恢复舞台，每块屏摆回上次的场景
    public var stageWasOn: Bool?
    /// 每块屏（位置：laptop / ext1…）上次摆的场景
    public var lastShowing: [String: String]?
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contexts = try c.decode([WorkContext].self, forKey: .contexts)
        combos = try c.decodeIfPresent([SceneCombo].self, forKey: .combos)
        pinned = try c.decode([WorkContext.Member].self, forKey: .pinned)
        soloMigrated = try c.decodeIfPresent(Bool.self, forKey: .soloMigrated)
        trash = try c.decodeIfPresent([WorkContext].self, forKey: .trash)
        stageWasOn = try c.decodeIfPresent(Bool.self, forKey: .stageWasOn)
        lastShowing = try c.decodeIfPresent([String: String].self, forKey: .lastShowing)
        if let ids = try c.decodeIfPresent([String].self, forKey: .sceneOrder) {
            sceneOrder = SceneOrder(contexts, ids: ids).ids
        }
    }
}

/// 场景的展示顺序与窗口分配独立。新建、恢复和跨组移动都用「缺项尾补」。
package struct SceneOrder {
    package let scenes: [WorkContext]
    package var ids: [String] { scenes.map(\.id) }

    package init(_ contexts: [WorkContext], ids: [String]?) {
        let singles = contexts.filter { $0.plan?.count == 1 }
        var remaining = Dictionary(singles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        scenes = ((ids ?? []) + singles.map(\.id)).compactMap { remaining.removeValue(forKey: $0) }
    }

    /// 只填回正式场景原来占据的位置。越界、跨组、拖到原位都不写盘。
    package func moving(_ id: String, inRole role: String?, toIndex: (Int) -> Int) -> [String]? {
        guard let role else { return nil }
        let indices = scenes.indices.filter { scenes[$0].home == role && scenes[$0].autoSolo != true }
        var group = indices.map { scenes[$0].id }
        guard let old = group.firstIndex(of: id) else { return nil }
        let new = toIndex(old)
        guard new != old, group.indices.contains(new) else { return nil }
        group.insert(group.remove(at: old), at: new)
        var result = ids
        for (index, value) in zip(indices, group) { result[index] = value }
        return result
    }

    /// 工作台按归属列组，切换面板还可接纳未归属与断开屏的借住项。
    package func entries(inRole role: String?, guests: (WorkContext) -> Bool = { _ in false },
                         availability: (WorkContext) -> DisplaySceneEntry.Availability) -> [DisplaySceneEntry] {
        var formal: [DisplaySceneEntry] = [], loose: [DisplaySceneEntry] = [], automatic: [DisplaySceneEntry] = []
        for c in scenes where c.home == role || guests(c) {
            let numbered = role != nil && c.home == role && c.autoSolo != true
            let entry = DisplaySceneEntry(scene: c, number: numbered ? formal.count + 1 : nil, availability: availability(c))
            if numbered { formal.append(entry) }
            else if c.autoSolo == true { automatic.append(entry) }
            else { loose.append(entry) }
        }
        return formal + loose + automatic
    }
}

package struct DisplaySceneEntry: Identifiable, Equatable {
    package enum Availability: Equatable {
        case ready, wakeable(hidden: Bool), elsewhere, otherSpace, emptyTemplate, unavailable, changed

        /// 原生隐藏的 App 仍在运行，可沿用舞台的 unhide 路径；退出的 App 要明确确认。
        package var canCycle: Bool { self == .ready || self == .wakeable(hidden: true) }
        package var needsLaunch: Bool { self == .wakeable(hidden: false) }
    }

    package let scene: WorkContext
    package let number: Int?
    package let availability: Availability
    package var id: String { scene.id }
}

/// 面板打开时固定目标屏和编号。按 ID 刷新内容，消失或改归属的行不让位给邻项。
package struct DisplaySceneList {
    package let display: String
    package let role: String?
    package let entries: [DisplaySceneEntry]

    package init(display: String = "", role: String? = nil, entries: [DisplaySceneEntry] = []) {
        self.display = display
        self.role = role
        self.entries = entries
    }

    package var hudEntries: [DisplaySceneEntry] { entries.filter { $0.availability.canCycle } }
    package func numbered(_ n: Int) -> DisplaySceneEntry? { entries.first { $0.number == n } }

    /// 首批是当前卡和前后各两张，余下按移动方向环绕。小列表去重。
    package static func previewOrder(count: Int, index: Int, direction: Int) -> [Int] {
        guard (0..<count).contains(index) else { return [] }
        let sign = direction < 0 ? -1 : 1
        var seen = Set<Int>()
        return ([0, 1, -1, 2, -2] + Array(0..<count)).compactMap { offset in
            let i = ((index + sign * offset) % count + count) % count
            return seen.insert(i).inserted ? i : nil
        }
    }

    package enum Selection: Equatable {
        case current
        case blocked(DisplaySceneEntry.Availability)
        case single(WorkContext, wakeDormant: Bool)
        case browse(WorkContext, wakeDormant: Bool)
    }

    /// 调用者先刷新窗口快照。只有用户看见「未开」并确认后，才能启动已退出的 App。
    package func selection(id: String, live: DisplaySceneList, current: String?, direct: Bool, confirmed: Bool) -> Selection {
        guard let entry = refreshed(from: live).entries.first(where: { $0.id == id }),
              entry.availability != .changed, !direct || entry.number != nil else { return .blocked(.changed) }
        if id == current && entry.availability == .ready { return .current }
        let wake = entry.availability.needsLaunch
        guard entry.availability.canCycle || (wake && confirmed) else { return .blocked(entry.availability) }
        return direct ? .single(entry.scene, wakeDormant: wake) : .browse(entry.scene, wakeDormant: wake)
    }

    package func refreshed(from live: DisplaySceneList) -> DisplaySceneList {
        let byID = Dictionary(uniqueKeysWithValues: live.entries.map { ($0.id, $0) })
        let updated = entries.map { old -> DisplaySceneEntry in
            guard old.availability != .changed, display == live.display, role == live.role, let now = byID[old.id],
                  old.scene.home == now.scene.home, (old.number == nil) == (now.number == nil) else {
                return DisplaySceneEntry(scene: old.scene, number: old.number, availability: .changed)
            }
            return DisplaySceneEntry(scene: now.scene, number: old.number, availability: now.availability)
        }
        return DisplaySceneList(display: display, role: role, entries: updated)
    }

    package static func quickNumber(_ text: String?, query: String, modified: Bool, marked: Bool) -> Int? {
        guard query.isEmpty, !modified, !marked, let text, text.count == 1,
              let n = Int(text), (1...9).contains(n) else { return nil }
        return n
    }

    /// nil 是普通搜索，空数组是本屏无匹配。纯数字永不降级成名称搜索。
    package func directMatches(_ query: String) -> [DisplaySceneEntry]? {
        guard query.hasPrefix("#") else { return nil }
        let key = query.dropFirst().trimmingCharacters(in: .whitespaces)
        let local = entries.filter { $0.number != nil }
        if key.isEmpty { return local }
        if key.allSatisfy(\.isNumber) {
            guard let n = Int(key), let hit = numbered(n) else { return [] }
            return [hit]
        }
        return local.compactMap { entry in
            let name = entry.scene.name
            let score = FuzzyMatcher.score(query: key, candidates: [name])
                ?? Pinyin.wordReading(name).flatMap { FuzzyMatcher.score(query: key, candidates: [$0]) }
            return score.map { (entry, $0) }
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

public enum ContextResolver {
    /// 找出事情在当前 live 窗口里对应的窗口
    public static func resolve(_ members: [WorkContext.Member], in live: [WindowInfo]) -> [WindowInfo] {
        let ids = resolveAll([members], in: live).windows[0]
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { $0.flatMap { byID[$0] } }
    }

    /// 固定是逐窗操作。即使同名标题的相似度很高，也不能把已有编号让给另一扇窗。
    package static func pinnedIDs(_ pins: [WorkContext.Member], in live: [WindowInfo]) -> [UInt32?] {
        let resolved = resolveAll([pins], in: live)
        return pins.indices.map { i in
            guard resolved.strong[0][i], let id = resolved.windows[0][i] else { return nil }
            let pin = pins[i]
            if let previous = pin.lastWindowID { return previous == id ? id : nil }
            // 旧记录没有 ID 时只认唯一、完整匹配的标题。相似度或同名都不能决定取消哪一项。
            guard !pin.title.isEmpty else { return nil }
            let exact = live.filter { $0.bundleID == pin.bundleID && HabitTracker.normalize($0.title) == pin.title }
            guard exact.count == 1, exact.first?.id == id else { return nil }
            return id
        }
    }

    /// 浏览器窗口标题结构：拆出页面/自定义窗口正文与 Profile 名称（如 `- Google Chrome - Arthur`、`- Brave - 个人`）。
    public struct BrowserTitle: Equatable {
        public let body: String
        public let profile: String?
        public let isBrowser: Bool

        /// Chrome「为窗口命名」会把自定义名放在最前面（如 `"工作 - 属于…群组"` 或 `"工作"`）。
        public var leadingSegment: String {
            (body.components(separatedBy: " - ").first ?? body).trimmingCharacters(in: .whitespaces)
        }
    }

    private static let browserMarkers = [
        " - Google Chrome Canary",
        " - Google Chrome Beta",
        " - Google Chrome Dev",
        " - Google Chrome",
        " - Chromium",
        " - Brave",
        " - Microsoft Edge",
        " - Vivaldi",
        " — Mozilla Firefox",
        " - Mozilla Firefox",
    ]

    private static let genericBrowserHeads: Set<String> = [
        "new tab", "新标签页", "untitled", "无标题", "about:blank",
        "start page", "起始页", "settings", "设置", "downloads", "下载内容",
        "history", "历史记录", "extensions", "扩展程序", "bookmarks", "书签",
    ]

    private static func stripUnreadPrefix(_ s: String) -> String {
        s.replacingOccurrences(of: #"^\(\d+\)\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    public static func parseBrowserTitle(_ title: String) -> BrowserTitle {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        for marker in browserMarkers {
            let profileSep = marker + " - "
            if let r = trimmed.range(of: profileSep, options: .backwards) {
                let body = stripUnreadPrefix(String(trimmed[..<r.lowerBound]))
                let profile = String(trimmed[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                return BrowserTitle(body: body, profile: profile.isEmpty ? nil : profile, isBrowser: true)
            }
            if trimmed.hasSuffix(marker) {
                let body = stripUnreadPrefix(String(trimmed.dropLast(marker.count)))
                return BrowserTitle(body: body, profile: nil, isBrowser: true)
            }
        }
        return BrowserTitle(body: stripUnreadPrefix(trimmed), profile: nil, isBrowser: false)
    }

    /// 两个窗口明确属于不同浏览器 Profile（如 `Arthur` vs `ahui` vs `Arthur (ipsos.com)`）时，绝不能跨 Profile 抢窗口。
    public static func profilesConflict(_ a: BrowserTitle, _ b: BrowserTitle) -> Bool {
        guard let pa = a.profile, let pb = b.profile else { return false }
        return pa.caseInsensitiveCompare(pb) != .orderedSame
    }

    /// 两个浏览器标题是否共享非通用的命名窗口前缀（如 `"工作"` ↔ `"工作 - 属于“✅Claude”群组"`）。
    public static func browserNamedWindowMatches(_ live: BrowserTitle, _ saved: BrowserTitle) -> Bool {
        guard live.isBrowser || saved.isBrowser, !profilesConflict(live, saved) else { return false }
        let lh = live.leadingSegment, sh = saved.leadingSegment
        guard !lh.isEmpty, !sh.isEmpty, lh.caseInsensitiveCompare(sh) == .orderedSame else { return false }
        return !genericBrowserHeads.contains(lh.lowercased())
    }

    /// 去掉浏览器后缀与 Profile 后比较正文相似度；不同 Profile 直接返回 0，避免 `" - Google Chrome - "` 把无关窗口抬高到 >0.6。
    public static func titleSimilarity(_ liveTitle: String, _ savedTitle: String) -> Double {
        let lp = parseBrowserTitle(liveTitle), sp = parseBrowserTitle(savedTitle)
        if profilesConflict(lp, sp) { return 0 }
        return WindowMatcher.similarity(lp.body, sp.body)
    }

    /// 所有场景一起认窗口。groups = 每个场景一组成员（排好优先级：正摆着的、最近用过的在前），返回每组每个成员对应的窗口。
    ///
    /// 只靠「上次的窗口编号 + 标题像不像」认不出两种情况：电脑重启（窗口编号全换了）和标题一直在变的 App
    /// （Claude、Codex、ChatGPT 的窗口标题就是当前对话名，浏览器是当前标签页）。
    /// 多 Profile 浏览器还要防止 `" - Google Chrome - "` 后缀拉高编辑距离导致跨账号错配、以及未打开的 Profile 抢走别的账号窗口。
    /// 因此按强弱顺序分轮跨所有场景全局分配：
    /// 1. 显式规则（先关键词，再仅 App）
    /// 2. 窗口编号（lastWindowID）精确命中
    /// 3a. 去掉浏览器后缀后的正文精确命中 / 高相似度（>0.6），且不跨 Profile
    /// 3b. 浏览器自定义窗口名前缀命中（如「工作」↔「工作 - 某群组」），且不跨 Profile
    /// 3c. 浏览器同 Profile 认领（如 `- Arthur`、`- a` 在重启换标签页后仍稳稳认回自己的窗口）
    /// 4. 弱兜底：仍未认出的成员，从同 App 且不跨 Profile 的未认领窗口里领一个（单窗 App/单窗 Profile 可共用）
    /// 返回值的 strong[组][成员] = 是不是第 1~3 轮强认出来的
    public static func resolveAll(_ groups: [[WorkContext.Member]], in live: [WindowInfo]) -> (windows: [[UInt32?]], strong: [[Bool]]) {
        var out = groups.map { [UInt32?](repeating: nil, count: $0.count) }
        var strong = groups.map { [Bool](repeating: false, count: $0.count) }
        var claimed = Set<UInt32>()
        var usedIn = groups.map { _ in Set<UInt32>() }
        let liveEntries = live.map { (window: $0, parsed: parseBrowserTitle($0.title)) }
        let memberParsed = groups.map { $0.map { parseBrowserTitle($0.title) } }

        // 第 1 轮：显式规则（先关键词，再仅 App），不参加后面的编号、相似度和猜测。
        for keywordPass in [true, false] {
            for (g, ms) in groups.enumerated() {
                for (k, m) in ms.enumerated() where !m.bundleID.isEmpty && m.hasRule && (m.keyword != nil) == keywordPass {
                    let keyword = m.keyword
                    let cands = live.filter { w in
                        w.bundleID == m.bundleID && !usedIn[g].contains(w.id)
                            && (keyword.map { w.title.localizedCaseInsensitiveContains($0) } ?? true)
                    }
                    if let hit = cands.first(where: { !claimed.contains($0.id) }) ?? cands.first {
                        out[g][k] = hit.id; strong[g][k] = true; usedIn[g].insert(hit.id); claimed.insert(hit.id)
                    }
                }
            }
        }

        // 第 2 轮：当前仍存活的 lastWindowID 精确命中。
        for (g, ms) in groups.enumerated() {
            for (k, m) in ms.enumerated() where !m.bundleID.isEmpty && !m.hasRule && out[g][k] == nil {
                if let id = m.lastWindowID, live.contains(where: { $0.id == id && $0.bundleID == m.bundleID }), !usedIn[g].contains(id) {
                    out[g][k] = id; strong[g][k] = true; usedIn[g].insert(id); claimed.insert(id)
                }
            }
        }

        // 第 3a 轮：去浏览器后缀后的正文匹配（先精确正文，再 >0.6 相似度），严禁跨 Profile。
        for exactPass in [true, false] {
            for (g, ms) in groups.enumerated() {
                for (k, m) in ms.enumerated() where !m.bundleID.isEmpty && !m.hasRule && out[g][k] == nil && !m.title.isEmpty {
                    let sp = memberParsed[g][k]
                    guard !sp.body.isEmpty else { continue }
                    let scored = liveEntries.compactMap { entry -> (id: UInt32, sim: Double, sameProfile: Bool)? in
                        guard entry.window.bundleID == m.bundleID,
                              !usedIn[g].contains(entry.window.id),
                              !profilesConflict(entry.parsed, sp) else { return nil }
                        let sim = WindowMatcher.similarity(entry.parsed.body, sp.body)
                        if exactPass {
                            guard entry.parsed.body.caseInsensitiveCompare(sp.body) == .orderedSame else { return nil }
                        } else {
                            guard sim > 0.6 else { return nil }
                        }
                        let sameProfile = sp.profile != nil && entry.parsed.profile?.caseInsensitiveCompare(sp.profile!) == .orderedSame
                        return (entry.window.id, sim, sameProfile)
                    }
                    let pickPool = scored.filter { !claimed.contains($0.id) }
                    let pool = pickPool.isEmpty ? scored : pickPool
                    if let best = pool.max(by: { a, b in
                        if a.sameProfile != b.sameProfile { return !a.sameProfile && b.sameProfile }
                        return a.sim < b.sim
                    }) {
                        out[g][k] = best.id; strong[g][k] = true; usedIn[g].insert(best.id); claimed.insert(best.id)
                    }
                }
            }
        }

        // 第 3b 轮：浏览器命名窗口前缀命中（如「工作」↔「工作 - 属于…群组」），严禁跨 Profile。
        for (g, ms) in groups.enumerated() {
            for (k, m) in ms.enumerated() where !m.bundleID.isEmpty && !m.hasRule && out[g][k] == nil && !m.title.isEmpty {
                let sp = memberParsed[g][k]
                let cands = liveEntries.filter { entry in
                    entry.window.bundleID == m.bundleID
                        && !usedIn[g].contains(entry.window.id)
                        && browserNamedWindowMatches(entry.parsed, sp)
                }
                let unclaimed = cands.filter { !claimed.contains($0.window.id) }
                let pool = unclaimed.isEmpty ? cands : unclaimed
                if let best = pool.max(by: { WindowMatcher.similarity($0.parsed.body, sp.body) < WindowMatcher.similarity($1.parsed.body, sp.body) }) {
                    out[g][k] = best.window.id; strong[g][k] = true; usedIn[g].insert(best.window.id); claimed.insert(best.window.id)
                }
            }
        }

        // 第 3c 轮：浏览器同 Profile 认领（重启后标签页全变了，仍按 Profile 找回自己那扇未被认领的窗口）。
        for (g, ms) in groups.enumerated() {
            for (k, m) in ms.enumerated() where !m.bundleID.isEmpty && !m.hasRule && out[g][k] == nil {
                let sp = memberParsed[g][k]
                guard let spProfile = sp.profile else { continue }
                let unclaimedSameProfile = liveEntries.filter { entry in
                    entry.window.bundleID == m.bundleID
                        && !usedIn[g].contains(entry.window.id)
                        && !claimed.contains(entry.window.id)
                        && entry.parsed.profile?.caseInsensitiveCompare(spProfile) == .orderedSame
                }
                if let best = unclaimedSameProfile.max(by: { WindowMatcher.similarity($0.parsed.body, sp.body) < WindowMatcher.similarity($1.parsed.body, sp.body) }) {
                    out[g][k] = best.window.id; strong[g][k] = true; usedIn[g].insert(best.window.id); claimed.insert(best.window.id)
                }
            }
        }

        // 第 4 轮：弱兜底（单窗 App/Profile 可共用；多窗 App 只从未认领池分配；始终严禁跨 Profile）。
        var handed: [UInt32: Int] = [:]
        for (g, ms) in groups.enumerated() {
            for (k, m) in ms.enumerated() where !m.bundleID.isEmpty && !m.hasRule && out[g][k] == nil {
                let sp = memberParsed[g][k]
                let mine = liveEntries.filter { $0.window.bundleID == m.bundleID && !usedIn[g].contains($0.window.id) && !profilesConflict($0.parsed, sp) }
                let all = liveEntries.filter { $0.window.bundleID == m.bundleID && !profilesConflict($0.parsed, sp) }
                let pool = all.count == 1 ? mine : mine.filter { !claimed.contains($0.window.id) }
                guard let hit = pool.min(by: { a, b in
                    let ha = handed[a.window.id, default: 0], hb = handed[b.window.id, default: 0]
                    if ha != hb { return ha < hb }
                    return WindowMatcher.similarity(a.parsed.body, sp.body) > WindowMatcher.similarity(b.parsed.body, sp.body)
                }) else { continue }
                out[g][k] = hit.window.id; usedIn[g].insert(hit.window.id); handed[hit.window.id, default: 0] += 1
            }
        }
        return (out, strong)
    }

    /// 手动更新和拖动重排共用。一条规则只跟随认出的成员；暂时失配时保留旧声明，不把旧 ID 的新标题写进去。
    public static func preservingRule(_ candidate: WorkContext.Member, from old: [WorkContext.Member],
                                      assignment: (ids: [UInt32?], sure: [Bool])) -> WorkContext.Member {
        guard let id = candidate.lastWindowID else { return candidate }
        if let k = assignment.ids.firstIndex(of: id), old.indices.contains(k), old[k].bundleID == candidate.bundleID {
            if !assignment.sure[k] && !old[k].title.isEmpty { return old[k] }
            var result = candidate
            result.setRule(keyword: old[k].keyword, appOnly: old[k].appOnly)
            return result
        }
        for (k, m) in old.enumerated() where m.hasRule && m.bundleID == candidate.bundleID && m.lastWindowID == id {
            if assignment.ids.indices.contains(k), assignment.ids[k] == nil { return m }
        }
        return candidate
    }

    public static func member(_ w: WindowInfo) -> WorkContext.Member {
        WorkContext.Member(bundleID: w.bundleID, title: HabitTracker.normalize(w.title), lastWindowID: w.id)
    }
}

/// 手动「稍后处理」及历史舞台停靠。保留原始位置供恢复。
public struct StashEntry: Codable, Equatable {
    public var windowID: UInt32
    public var bundleID: String
    public var title: String
    public var originalFrame: CGRect
    /// 舞台模式藏到后台的（不是手动停靠）
    public var byStage: Bool?
    /// 挪不出屏幕的窗口（有的 App 会自己把窗口拉回屏幕内）改用最小化藏起来
    public var viaMinimize: Bool?
    public var isManual: Bool { byStage != true }
}

public final class StashManager {
    public private(set) var entries: [StashEntry]
    private let store: Store
    private let actions: WindowActions

    public init(actions: WindowActions, store: Store = .shared) {
        self.actions = actions
        self.store = store
        self.entries = store.load([StashEntry].self, "stash.json") ?? []
    }

    private func persist() { store.save(entries, "stash.json") }

    /// 藏窗口的位置：贴着「自己那块屏幕」的某个角、而且外面没有别的屏幕，只露 1px。
    /// 贴着自己的屏幕，macOS 不会把它拽到别的屏幕上；叫回来时也回到原来那块屏
    public static func parkingSpot(for size: CGSize, home: DisplayInfo?, in p: DisplayProfile) -> CGPoint {
        let ds = p.displays
        func free(_ r: CGRect) -> Bool { !ds.contains { $0.frame.intersects(r) } }
        if let d = home?.frame {
            let candidates = [
                CGPoint(x: d.maxX - 1, y: d.maxY - 1),                          // 右下
                CGPoint(x: d.minX - size.width + 1, y: d.maxY - 1),             // 左下
                CGPoint(x: d.maxX - 1, y: d.minY - size.height + 1),            // 右上
                CGPoint(x: d.minX - size.width + 1, y: d.minY - size.height + 1), // 左上
            ]
            for c in candidates {
                let r = CGRect(origin: c, size: size).insetBy(dx: 1, dy: 1)
                let outside = r.offsetBy(dx: c.x >= d.maxX - 1 ? 1 : -1, dy: c.y >= d.maxY - 1 ? 1 : -1)
                if free(outside) { return c }
            }
        }
        let maxX = ds.map(\.frame.maxX).max() ?? 3000
        let maxY = ds.map(\.frame.maxY).max() ?? 2000
        return CGPoint(x: maxX - 1, y: maxY - 1)
    }

    /// 窗口是不是真的在屏幕外（最多露出一条边）
    public func isParked(_ w: WindowInfo) -> Bool {
        if w.isMinimized { return true }
        let p = actions.profile()
        return !p.displays.contains { d in
            let i = d.frame.intersection(w.frame)
            return !i.isNull && i.width > 40 && i.height > 40
        }
    }

    private var reparkTries: [UInt32: Int] = [:]

    /// 重新藏好；连续藏不住（App 不让窗口离开屏幕）就最小化；已经最小化失败则停止无限重试
    @discardableResult
    public func repark(_ w: WindowInfo) -> Bool {
        guard let i = entries.firstIndex(where: { $0.windowID == w.id }) else { return false }
        if entries[i].viaMinimize == true {
            // 已经尝试过最小化但窗口仍报未最小化（App 拒绝最小化或缓存未更新）：最多补试 1 次后放弃，避免每 2 秒无限刷屏
            let n = reparkTries[w.id, default: 0] + 1
            reparkTries[w.id] = n
            guard n <= 4 else { return false }
            actions.setMinimized(w.id, true)
            return true
        }
        let n = reparkTries[w.id, default: 0] + 1
        reparkTries[w.id] = n
        if n >= 3 {
            actions.setMinimized(w.id, true)
            entries[i].viaMinimize = true
            persist()
            return true
        }
        let p = actions.profile()
        let home = p.display(containing: entries[i].originalFrame.center) ?? p.main
        actions.setFrame(w.id, CGRect(origin: StashManager.parkingSpot(for: w.frame.size, home: home, in: p), size: w.frame.size))
        return true
    }

    /// 检查所有后台窗口是否真的藏好了（被 App 拉回屏幕的重新藏），返回处理了几个
    @discardableResult
    public func enforce(live: [WindowInfo], except: Set<UInt32> = []) -> Int {
        var n = 0
        for w in live where isStashed(w.id) && !except.contains(w.id) && !isParked(w) {
            if repark(w) { n += 1 }
        }
        for id in reparkTries.keys where !isStashed(id) { reparkTries[id] = nil }
        return n
    }

    public func isStashed(_ id: UInt32) -> Bool { entries.contains { $0.windowID == id } }

    @discardableResult
    public func stash(_ w: WindowInfo, original: CGRect? = nil, byStage: Bool = false, near display: String? = nil) -> Bool {
        guard w.axAvailable else { return false }
        if let i = entries.firstIndex(where: { $0.windowID == w.id }) {
            // 已经在后台：手动停靠会把「舞台藏起」升级为「手动停靠」
            if !byStage { entries[i].byStage = nil; persist() }
            // 记录说藏着，窗口却回到了屏幕上（App 自己拉回来的）：再藏一次
            return isParked(w) || repark(w)
        }
        let p = actions.profile()
        let o = original ?? w.frame
        let home = display.flatMap { p.display(uuid: $0) } ?? p.display(containing: o.center) ?? p.main
        let frame = CGRect(origin: StashManager.parkingSpot(for: w.frame.size, home: home, in: p), size: w.frame.size)
        guard actions.setFrame(w.id, frame) else { return false }
        entries.append(StashEntry(windowID: w.id, bundleID: w.bundleID, title: w.title,
                                  originalFrame: o, byStage: byStage ? true : nil))
        persist()
        return true
    }

    /// 从后台取出但不移动（调用方马上会把它放到新位置）
    @discardableResult
    public func release(_ id: UInt32) -> StashEntry? {
        guard let i = entries.firstIndex(where: { $0.windowID == id }) else { return nil }
        let e = entries.remove(at: i)
        reparkTries[id] = nil
        if e.viaMinimize == true { actions.setMinimized(id, false) }
        persist()
        return e
    }

    public func entry(_ id: UInt32) -> StashEntry? { entries.first { $0.windowID == id } }

    @discardableResult
    public func unstash(_ id: UInt32, focus: Bool = true) -> Bool {
        guard let i = entries.firstIndex(where: { $0.windowID == id }) else { return false }
        let e = entries.remove(at: i)
        if e.viaMinimize == true { actions.setMinimized(id, false) }
        let p = actions.profile()
        var f = e.originalFrame
        defer { persist() }
        if let d = p.display(containing: f.center) { f = f.clamped(to: d.visible) } else if let m = p.main { f = f.clamped(to: m.visible) }
        guard actions.setFrame(id, f) else { entries.append(e); return false }   // 放不回去：记录留着
        if focus { actions.focus(id) }
        return true
    }

    /// 退出 / 崩溃恢复时全部放回
    public func restoreAll() {
        // 只清掉放回成功的和真的关掉的；看不到（锁屏）的留着，下次启动再放回
        guard actions.canObserve else { return }
        let live = Set(actions.windows().map(\.id))
        for e in entries where live.contains(e.windowID) { _ = unstash(e.windowID, focus: false) }
        entries.removeAll { !actions.exists($0.windowID) }
        persist()
    }

    /// 窗口已经关掉的条目清理掉
    public func prune(live: [WindowInfo]) {
        guard actions.canObserve else { return }
        let ids = Set(live.map(\.id))
        let before = entries.count
        // 列表里没有不一定是关了（AX 暂时拿不到）：再问一次窗口服务器
        entries.removeAll { !ids.contains($0.windowID) && !actions.exists($0.windowID) }
        if entries.count != before { persist() }
    }
}
