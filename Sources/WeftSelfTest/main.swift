import CoreGraphics
import Foundation
import WeftAI
import WeftCore

// 简易断言框架（CommandLineTools 无 XCTest）
var failures = 0, passes = 0
func check(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if cond() { passes += 1 } else { failures += 1; print("✗ [L\(line)] \(msg)") }
}

// MARK: - 假窗口系统

final class FakeWindows: WindowActions {
    var wins: [WindowInfo]
    var prof: DisplayProfile
    var log: [String] = []
    /// 模拟 App 的最小宽度 / 最小高度
    var minWidth: [UInt32: CGFloat] = [:]
    var minHeight: [UInt32: CGFloat] = [:]
    /// 模拟系统原生隐藏的 App（⌘H）
    var hidden = Set<AppInstance>()
    var launchedAt: [Int32: Date] = [:]
    var failHide = Set<Int32>(), failUnhide = Set<Int32>(), failFrame = Set<UInt32>()
    var hiddenBundles: Set<String> { Set(hidden.map(\.bundleID)) }
    var delayedAX = Set<Int32>()
    var refreshedBundles = Set<String>()
    func windows(refreshing bundles: Set<String>) -> [WindowInfo] {
        refreshedBundles.formUnion(bundles)
        return windows()
    }
    init(_ w: [WindowInfo], _ p: DisplayProfile) { wins = w; prof = p }
    /// 模拟锁屏：AX 看不到任何窗口，但窗口都还在
    var locked = false
    var omitHidden = false
    func windows() -> [WindowInfo] {
        guard !locked else { return [] }
        return wins.filter { !delayedAX.contains($0.pid) && (!omitHidden || !isHidden($0)) }
    }
    func exists(_ id: UInt32) -> Bool { wins.contains { $0.id == id } }
    var canObserve: Bool { !locked }
    func profile() -> DisplayProfile { prof }
    func focus(_ id: UInt32) -> Bool { log.append("focus \(id)"); return wins.contains { $0.id == id } }
    func setFrame(_ id: UInt32, _ f: CGRect) -> Bool {
        guard !failFrame.contains(id), let i = wins.firstIndex(where: { $0.id == id }) else { return false }
        var f = f
        if let m = minWidth[id], f.width < m { f.size.width = m }
        if let mh = minHeight[id], f.height < mh { f.size.height = mh }
        wins[i].frame = f
        wins[i].displayUUID = prof.display(containing: f.center)?.uuid
        log.append("frame \(id) \(f)")
        return true
    }
    /// 模拟系统桌面：每块屏现在显示的桌面
    var spaces: [String: Int] = [:]
    var existingSpaces: [String: Set<Int>] = [:]
    var fullscreenSet: Set<String> = []
    func displaySpaces() -> [String: Int] { spaces }
    func existingDisplaySpaces() -> [String: Set<Int>] { existingSpaces }
    func fullscreenDisplays() -> Set<String> { fullscreenSet }
    func setMinimized(_ id: UInt32, _ m: Bool) -> Bool {
        guard let i = wins.firstIndex(where: { $0.id == id }) else { return false }
        if wins[i].isMinimized != m { log.append("min \(id) \(m)") }
        wins[i].isMinimized = m
        return true
    }
    func hideApp(pid: Int32, bundleID: String) -> AppInstance? {
        let app = AppInstance(pid: pid, bundleID: bundleID, launchedAt: launchedAt[pid])
        guard !bundleID.isEmpty, !failHide.contains(pid), hidden.insert(app).inserted else { return nil }
        log.append("hide \(pid)")
        return app
    }
    func hiddenInstances(bundleID: String) -> Set<AppInstance> { hidden.filter { $0.bundleID == bundleID } }
    func unhideApp(_ app: AppInstance) -> Bool {
        guard !failUnhide.contains(app.pid), hidden.remove(app) != nil else { return false }
        log.append("unhide \(app.pid)")
        return true
    }
    func isAppHidden(bundleID: String) -> Bool { hiddenBundles.contains(bundleID) }
}

/// 构造旧版角落停靠 + 强接管配置的 StageManager，用于回归测试旧模式兼容性
func legacyStage(actions: WindowActions, stash: StashManager) -> StageManager {
    let s = StageManager(actions: actions, stash: stash)
    s.hideStrategy = .offscreenPark
    s.freeFloatUnassigned = false
    s.autoPromote = true
    s.autoSnapBack = true
    return s
}

let laptop = DisplayInfo(id: 1, uuid: "LAPTOP", name: "内建显示器",
                         frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                         visible: CGRect(x: 0, y: 33, width: 1512, height: 949), isMain: true, isBuiltin: true)
let external = DisplayInfo(id: 2, uuid: "DELL", name: "DELL U2723QE",
                           frame: CGRect(x: 1512, y: -400, width: 2560, height: 1440),
                           visible: CGRect(x: 1512, y: -375, width: 2560, height: 1415), isMain: false, isBuiltin: false)
let both = DisplayProfile(displays: [laptop, external])
let solo = DisplayProfile(displays: [laptop])

func win(_ id: UInt32, _ app: String, _ bundle: String, _ title: String, _ f: CGRect, _ p: DisplayProfile, z: Int = 0) -> WindowInfo {
    WindowInfo(id: id, pid: Int32(id), bundleID: bundle, appName: app, title: title, frame: f,
               displayUUID: p.display(containing: f.center)?.uuid, zIndex: z)
}

func sampleWindows(_ p: DisplayProfile) -> [WindowInfo] {
    [
        win(11, "Google Chrome", "com.google.Chrome", "Pull requests · weft/weft - GitHub", CGRect(x: 1512, y: -375, width: 1280, height: 1415), p, z: 0),
        win(12, "Google Chrome", "com.google.Chrome", "澜起科技 2026Q3 财报 - 东方财富", CGRect(x: 2792, y: -375, width: 1280, height: 1415), p, z: 3),
        win(13, "Google Chrome", "com.google.Chrome", "Gmail - 收件箱", CGRect(x: 0, y: 33, width: 1512, height: 949), p, z: 5),
        win(21, "微信", "com.tencent.xinWeChat", "微信", CGRect(x: 100, y: 100, width: 900, height: 700), p, z: 1),
        win(31, "iTerm2", "com.googlecode.iterm2", "~/Mine/si/projects/weft — zsh", CGRect(x: 0, y: 33, width: 756, height: 949), p, z: 2),
        win(41, "飞书", "com.electron.lark", "飞书 - 产品周会", CGRect(x: 756, y: 33, width: 756, height: 949), p, z: 4),
    ]
}

// MARK: - 拼音 / 模糊搜索

let py = Pinyin.convert("微信")
check(py.full == "weixin", "微信 全拼 = weixin，实际 \(py.full)")
check(py.initials == "wx", "微信 首字母 = wx，实际 \(py.initials)")
check(Pinyin.convert("飞书 - 产品周会").initials == "fscpzh", "混合文本首字母：\(Pinyin.convert("飞书 - 产品周会").initials)")

let ws = sampleWindows(both)
func top(_ q: String) -> UInt32? { FuzzyMatcher.rank(ws, query: q).first?.id }
check(top("wx") == 21, "wx → 微信")
check(top("weixin") == 21, "weixin → 微信")
check(top("gh pr") == 11, "gh pr → GitHub PR 窗口，实际 \(String(describing: top("gh pr")))")
check(top("lq") == 12, "lq（澜起）→ 财报窗口，实际 \(String(describing: top("lq")))")
check(top("gmail") == 13, "gmail → Gmail")
check(top("term weft") == 31, "term weft → iTerm")
check(top("zhouhui") == 41, "zhouhui → 飞书周会")
check(FuzzyMatcher.rank(ws, query: "zzzzqqq").isEmpty, "无匹配返回空")
check(FuzzyMatcher.rank(ws, query: "").map(\.id) == [11, 21, 31, 12, 41, 13], "空查询按 z 序")

// MARK: - 窗口身份匹配

check(WindowMatcher.similarity("Pull requests · weft - GitHub", "Pull requests · weft - GitHub") == 1, "相同标题相似度 1")
check(WindowMatcher.similarity("Issue #12 · weft - GitHub", "Issue #13 · weft - GitHub") > 0.8, "相近标题相似度高")
let saved = [
    SavedWindow(bundleID: "com.google.Chrome", appName: "Chrome", title: "澜起科技 2026Q3 财报 - 东方财富", displayUUID: "DELL", rel: .zero, isMinimized: false),
    SavedWindow(bundleID: "com.google.Chrome", appName: "Chrome", title: "Pull requests · weft/weft - GitHub", displayUUID: "DELL", rel: .zero, isMinimized: false),
]
let pairs = WindowMatcher.match(saved: saved, live: ws)
check(pairs.count == 2, "两个 Chrome 窗口都能配对")
check(pairs.first(where: { $0.0.title.hasPrefix("澜起") })?.1.id == 12, "按标题配对到正确的 Chrome 窗口")

// MARK: - 布局：保存 → 拔屏 → 降级 → 插回 → 恢复

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("weft-selftest-\(UUID().uuidString)")
let store = Store(dir: tmp)
let fake = FakeWindows(sampleWindows(both), both)
let engine = LayoutEngine(actions: fake, store: store)
engine.log = { _ in }
let layout = engine.saveManual()
check(layout.windows.count == 6, "保存 6 个窗口")
let ghRel = layout.windows.first { $0.title.hasPrefix("Pull") }!.rel
check(abs(ghRel.minX) < 0.001 && abs(ghRel.width - 0.5) < 0.001, "相对坐标：GitHub 窗口在外接屏左半边 \(ghRel)")

// 拔掉外接屏：macOS 会把外接屏窗口堆到主屏左上角
fake.prof = solo
for i in fake.wins.indices where fake.wins[i].displayUUID == "DELL" {
    fake.wins[i].frame = CGRect(x: 0, y: 33, width: 1280, height: 949)
    fake.wins[i].displayUUID = "LAPTOP"
}
engine.displaysChanged()
let gh = fake.wins.first { $0.id == 11 }!, cj = fake.wins.first { $0.id == 12 }!
check(gh.frame == CGRect(x: 0, y: 33, width: 756, height: 949), "降级：GitHub 窗口按比例放到笔记本左半 \(gh.frame)")
check(cj.frame == CGRect(x: 756, y: 33, width: 756, height: 949), "降级：财报窗口按比例放到笔记本右半 \(cj.frame)")
check(engine.undo.canUndo, "降级操作可撤销")

// 插回外接屏：恢复手动保存的布局
fake.prof = both
engine.displaysChanged()
check(fake.wins.first { $0.id == 11 }!.frame == CGRect(x: 1512, y: -375, width: 1280, height: 1415), "插回后 GitHub 窗口回到外接屏")
check(fake.wins.first { $0.id == 12 }!.frame == CGRect(x: 2792, y: -375, width: 1280, height: 1415), "插回后财报窗口回到外接屏")

// 撤销
_ = engine.undoLast()
check(fake.wins.first { $0.id == 11 }!.frame == CGRect(x: 0, y: 33, width: 756, height: 949), "撤销回到上一步")

// 持久化
let reloaded = LayoutEngine(actions: fake, store: store)
check(reloaded.db.manual[both.fingerprint]?.windows.count == 6, "布局持久化到磁盘")

// 屏幕外窗口拉回
let lost = [win(99, "X", "x", "x", CGRect(x: 3000, y: 200, width: 800, height: 600), solo)]
let rescue = LayoutPlanner.rescueOffscreen(windows: lost, profile: solo)
check(rescue.count == 1 && laptop.visible.contains(rescue[0].frame), "屏幕外窗口被拉回主屏 \(rescue.first?.frame ?? .zero)")

// MARK: - 区域 / 平铺

check(Region.tile(count: 3, arrangement: "columns").map(\.minX) == [0, 1.0 / 3, 2.0 / 3], "三列平铺")
check(Region.tile(count: 4, arrangement: "grid").count == 4 && Region.tile(count: 4, arrangement: "grid")[3] == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), "2x2 网格")

// MARK: - AI 工具执行（不调用模型）

let fake2 = FakeWindows(sampleWindows(both), both)
let agent = WindowAgent(config: .unconfigured, actions: fake2)
check(agent.execute(name: "place_window", arguments: #"{"id":21,"display":"main","region":"right-half"}"#) == "ok", "place_window 执行")
check(fake2.wins.first { $0.id == 21 }!.frame == CGRect(x: 756, y: 33, width: 756, height: 949), "微信在主屏右半")
check(agent.execute(name: "tile_windows", arguments: #"{"ids":[11,12,13],"display":"2","arrangement":"columns"}"#) == "ok", "tile_windows 执行")
check(fake2.wins.first { $0.id == 13 }!.frame.minX > 3000, "Gmail 被平铺到外接屏第三列")
check(agent.execute(name: "bogus", arguments: "{}").hasPrefix("error"), "未知工具报错")
check(agent.snapshotJSON().contains("(已隐藏)"), "微信标题被脱敏")
check(!agent.snapshotJSON().contains("产品周会"), "飞书标题被脱敏")

// 模拟外部 JSON 的 NSNumber 类型，特别是桥接后看起来像 0/1 的布尔值和 1.0。
do {
    let invalid = try! JSONSerialization.jsonObject(with: Data(#"[-1,4294967296,true,false,1.0,1.25,1e0,"1",null,99]"#.utf8)) as! [Any]
    check(invalid.allSatisfy { AIJSON.windowID($0, valid: [0, 1, .max]) == nil }, "只允许快照内的 JSON UInt32 整数")
    check(AIJSON.windowID(4294967295, valid: [.max]) == .max, "UInt32 上界可精确解析")
    let f = FakeWindows(sampleWindows(both), both)
    let agent = WindowAgent(config: .unconfigured, actions: f)
    _ = agent.snapshotJSON()
    for raw in ["-1", "4294967296", "true", "11.0", "11.2", "\"11\"", "999"] {
        check(agent.execute(name: "focus_window", arguments: "{\"id\":\(raw)}").hasPrefix("error"),
              "无效单窗编号不能执行 \(raw)")
        check(agent.execute(name: "tile_windows", arguments: "{\"ids\":[12,\(raw)]}").hasPrefix("error"),
              "批量工具遇到无效编号不能部分执行 \(raw)")
    }
    f.wins[0].pid = 888
    f.wins.append(win(77, "X", "test", "新窗口", laptop.visible, both))
    check(agent.execute(name: "minimize_windows", arguments: #"{"ids":[11],"minimized":true}"#).hasPrefix("error")
          && agent.execute(name: "focus_window", arguments: #"{"id":77}"#).hasPrefix("error"), "重用 ID 和快照外新窗口不能执行")
    check(agent.execute(name: "minimize_windows", arguments: #"{"ids":[12]}"#).hasPrefix("error")
          && agent.execute(name: "place_window", arguments: #"{"id":12,"display":"9","region":"full"}"#).hasPrefix("error")
          && f.log.isEmpty, "缺少必要参数或屏幕不存在时没有操作")
    _ = agent.execute(name: "list_windows", arguments: "{}")
    check(agent.execute(name: "focus_window", arguments: #"{"id":77}"#) == "ok", "显式列出窗口后允许新快照内的窗口")
}

// MARK: - 习惯学习

let habitStore = Store(dir: tmp.appendingPathComponent("h"))
let habits = HabitTracker(store: habitStore)
let hw = sampleWindows(both)
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
// 模拟：GitHub ↔ iTerm 来回切了 6 次，偶尔看一下微信
var clock = t0
for i in 0..<6 {
    habits.observe(focused: hw[0], now: clock); clock += 120
    habits.observe(focused: hw[4], now: clock); clock += 90
    if i == 3 { habits.observe(focused: hw[3], now: clock); clock += 30 }
}
habits.observe(focused: hw[0], now: clock)
let pred = habits.predict(hw, now: clock + 5)
let best = pred.max { $0.value < $1.value }?.key
check(best == 31, "在 GitHub 上时，预测下一个最可能是 iTerm（实际 \(String(describing: best))）")
check((pred[11] ?? 0) < 0, "当前窗口不会被推荐")
check(habits.mru.prefix(2) == [11, 31], "MRU 顺序正确 \(habits.mru.prefix(3))")
let co = habits.coUsage(hw)
check(co.first.map { Set([$0.0, $0.1]) } == [11, 31], "共用最多的是 GitHub + iTerm")
check(HabitTracker.normalize("(3) 微信 - Google Chrome") == "微信", "标题归一化去掉未读数和浏览器后缀")
habits.persistIfNeeded()
check(HabitTracker(store: habitStore).db.windows.count == 3, "习惯持久化")

// MARK: - 事情 & 停靠

let members = [ContextResolver.member(hw[0]), ContextResolver.member(hw[4])]
var renamed = hw
renamed[0].id = 9011; renamed[0].title = "Pull requests · weft/weft - GitHub"   // 重启后 ID 变了
renamed[4].id = 9031
check(ContextResolver.resolve(members, in: renamed).map(\.id) == [9011, 9031], "重启后按标题找回事情里的窗口")

let fake3 = FakeWindows(sampleWindows(both), both)
let stashMgr = StashManager(actions: fake3, store: Store(dir: tmp.appendingPathComponent("s")))
let orig = fake3.wins[3].frame
stashMgr.stash(fake3.wins[3])
let parked = fake3.wins[3].frame.insetBy(dx: 1, dy: 1)
check(!both.displays.contains { $0.frame.intersects(parked) }, "停靠后窗口挪到屏幕外（只留 1px） \(fake3.wins[3].frame)")
check(abs(parked.maxX - 0) < 2 || abs(parked.minX - 1512) < 2, "停靠贴着自己那块屏幕（笔记本）")
// 外接屏在上方（你的真实布局）：贴笔记本右下角
let above = DisplayProfile(displays: [laptop, DisplayInfo(id: 5, uuid: "UP", name: "DELL", frame: CGRect(x: -473, y: -1440, width: 2560, height: 1440),
                                                          visible: CGRect(x: -473, y: -1410, width: 2560, height: 1410), isMain: false, isBuiltin: false)])
let spot = StashManager.parkingSpot(for: CGSize(width: 900, height: 700), home: laptop, in: above)
check(spot == CGPoint(x: 1511, y: 981), "外接屏在上方时停在笔记本右下角 \(spot)")
let spotUp = StashManager.parkingSpot(for: CGSize(width: 900, height: 700), home: above.displays[1], in: above)
check(!above.displays.contains { $0.frame.intersects(CGRect(origin: spotUp, size: CGSize(width: 900, height: 700)).insetBy(dx: 1, dy: 1)) }, "外接屏的窗口停在外接屏外侧 \(spotUp)")
// 最小宽度：微信缩不到 600 以下，左右分栏时让它宽一点
let mf = StageGeometry.frames(StageSpec(.split, ratio: 0.3), in: laptop.visible, gap: 10, minWidths: [0: 700])
check(mf[0].width == 700 && mf[1].minX == mf[0].maxX + 10 && mf[1].maxX == laptop.visible.maxX - 10, "最小宽度重分 \(mf)")
let tf = StageGeometry.frames(StageSpec(.triple), in: laptop.visible, gap: 10)
check(abs(tf[1].maxX + 10 - tf[0].minX) <= 1 && abs(tf[0].maxX + 10 - tf[2].minX) <= 1, "三栏左中右相接 \(tf)")
check(stashMgr.isStashed(21), "停靠记录")
stashMgr.unstash(21)
check(fake3.wins[3].frame == orig, "取消停靠回到原位")
stashMgr.stash(fake3.wins[3]); stashMgr.restoreAll()
check(fake3.wins[3].frame == orig && stashMgr.entries.isEmpty, "退出时全部放回")

// MARK: - 舞台模式

let gFocus = StageGeometry.frames(StageSpec(.focus), in: laptop.visible, gap: 10)
check(gFocus.count == 1 && gFocus[0].width == 1300 && abs(gFocus[0].midX - 756) < 1, "笔记本屏专注版式居中 \(gFocus)")
let gSplit = StageGeometry.frames(StageSpec(.split, ratio: 0.6), in: laptop.visible, gap: 10)
check(gSplit[0].minX == 10 && gSplit[1].maxX == 1502 && gSplit[0].width > gSplit[1].width, "左右 6:4 \(gSplit)")
let gMir = StageGeometry.frames(StageSpec(.split, ratio: 0.6, mirrored: true), in: laptop.visible, gap: 10)
check(gMir[0].minX > gMir[1].minX && gMir[0].width > gMir[1].width, "主窗口放右边")
let gStack = StageGeometry.frames(StageSpec(.mainStack), in: external.visible, gap: 10)
check(gStack.count == 3 && gStack[1].minX == gStack[2].minX && gStack[1].maxY < gStack[2].minY, "一主两辅：右侧上下叠")
let gTri = StageGeometry.frames(StageSpec(.triple), in: external.visible, gap: 10)
check(gTri[1].maxX < gTri[0].minX && gTri[0].maxX < gTri[2].minX, "三栏：0 号在中间")
check(StageGeometry.effective(StageSpec(.triple), filled: 2).layout == .split, "AI 排布：三栏只给两个窗口 → 左右")
let gQuad = StageGeometry.frames(StageSpec(.quad), in: external.visible, gap: 10)
check(gQuad.count == 4 && gQuad[0].minX == gQuad[2].minX && gQuad[0].minY == gQuad[1].minY && gQuad[3].minX == gQuad[1].minX && gQuad[3].minY == gQuad[2].minY,
      "四宫格：0 左上 1 右上 2 左下 3 右下 \(gQuad)")

let fake4 = FakeWindows(sampleWindows(both), both)
let stash4 = StashManager(actions: fake4, store: Store(dir: tmp.appendingPathComponent("stage")))
let stage = legacyStage(actions: fake4, stash: stash4); stage.verifyDelay = 0
stage.promoteDelay = 0
let preStage = Dictionary(fake4.wins.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
func fr(_ id: UInt32) -> CGRect { fake4.wins.first { $0.id == id }!.frame }
func ws(_ id: UInt32) -> WindowInfo { fake4.wins.first { $0.id == id }! }
stage.enter(focused: 31)
check(stage.stages["LAPTOP"]?.slots == [31] && stage.stages["DELL"]?.slots == [11], "进入舞台：每块屏一个窗口 \(stage.stages)")
check(Set(stash4.entries.map(\.windowID)) == [21, 41, 13, 12] && stash4.entries.allSatisfy { $0.byStage == true }, "其余窗口退到后台")
check(fr(31).width == 1300, "当前窗口按专注版式摆好 \(fr(31))")
stage.present(ws(21))
check(stage.stages["LAPTOP"]?.slots == [21] && stash4.isStashed(31) && !stash4.isStashed(21), "换上微信，iTerm 下台")
check(laptop.visible.contains(fr(21)), "微信在笔记本屏上 \(fr(21))")
// 换成左右但不给候选：第二个格子空着（不再自动退化成专注）
stage.setSpec(StageSpec(.split), display: "LAPTOP")
let half = StageGeometry.frames(StageSpec(.split), in: laptop.visible, gap: 10)
check(stage.stages["LAPTOP"]?.slots == [21, nil] && fr(21) == half[0], "改成左右：右边格子空着，微信只占左半 \(fr(21))")
stage.present(ws(31), on: "LAPTOP", slot: 1)
check(stage.stages["LAPTOP"]?.slots == [21, 31] && !stash4.isStashed(31) && fr(31) == half[1], "在空格子里选了 iTerm")
stage.swapMain(display: "LAPTOP")
check(stage.stages["LAPTOP"]?.slots == [31, 21] && fr(31).minX < fr(21).minX, "主副互换")
check(stage.onFocus(41) && stage.stages["LAPTOP"]?.slots == [41, 21] && stash4.isStashed(31), "⌘Tab 到飞书：换进当前在用的格子")
check(!stage.onFocus(21) && stage.stages["LAPTOP"]?.active == 1, "切到台上的窗口：只记录在用的格子")
// 锁住右边：⌘Tab 来的窗口换左边
stage.toggleLock(display: "LAPTOP", slot: 1)
check(stage.onFocus(31) && stage.stages["LAPTOP"]?.slots == [31, 21], "右边锁住了：iTerm 换掉左边的飞书，微信不动")
stage.toggleLock(display: "LAPTOP", slot: 1)
// 有空格子先填空格子
stage.clear(display: "LAPTOP", slot: 1)
check(stage.stages["LAPTOP"]?.slots == [31, nil] && stash4.isStashed(21), "清空右边格子")
check(stage.onFocus(41) && stage.stages["LAPTOP"]?.slots == [31, 41], "有空格子时，切来的窗口先填空格子")
// 已在台上的窗口被放进另一个格子：两格互换
stage.present(ws(31), on: "LAPTOP", slot: 1)
check(stage.stages["LAPTOP"]?.slots == [41, 31], "把左边的窗口放进右边：两格互换")
fake4.wins.removeAll { $0.id == 41 }
stage.reconcile(mru: [])
check(stage.stages["LAPTOP"]?.slots == [nil, 31] && fr(31) == half[1], "关掉一个窗口：格子空出来，版式不变 \(fr(31))")
stage.present(ws(12), on: "DELL")
check(stage.stages["DELL"]?.slots == [12] && stash4.isStashed(11), "外接屏换窗口")
// 换到四宫格再换回专注：窗口按顺序留下，多出来的退到后台
stage.setSpec(StageSpec(.quad), display: "DELL", fill: [ws(11), ws(13)])
check(stage.stages["DELL"]?.slots == [12, 11, 13, nil], "四宫格：补了两个，剩一格空着 \(stage.stages["DELL"]!.slots)")
stage.setSpec(StageSpec(.focus), display: "DELL")
check(stage.stages["DELL"]?.slots == [12] && stash4.isStashed(11) && stash4.isStashed(13), "换回专注：只留第一个")
stage.exit()
check(stash4.entries.isEmpty && !stage.isActive, "退出舞台：后台清空")
check(fr(13) == preStage[13] && fr(11) == preStage[11], "后台窗口回到进入舞台前的位置")

// AI 场景
let fake5 = FakeWindows(sampleWindows(both), both)
let stage5 = legacyStage(actions: fake5, stash: StashManager(actions: fake5, store: Store(dir: tmp.appendingPathComponent("stage5")))); stage5.verifyDelay = 0
stage5.apply(scene: [("DELL", StageSpec(.split, ratio: 0.6), [11, 31]), ("LAPTOP", StageSpec(.focus), [21])])
check(stage5.isActive && stage5.stages["DELL"]?.slots == [11, 31] && stage5.stages["LAPTOP"]?.slots == [21], "应用 AI 场景 \(stage5.stages)")
check(external.visible.contains(fake5.wins.first { $0.id == 31 }!.frame), "iTerm 被搬到外接屏")

// 多屏：每个窗口回自己的屏幕，各屏互不干扰
check(stage5.currentDisplay() == "DELL", "刚操作的是外接屏")
stage5.present(fake5.wins.first { $0.id == 41 }!)
check(stage5.stages["LAPTOP"]?.slots.contains(41) == true && stage5.stages["DELL"]?.slots == [11, 31],
      "飞书的家在笔记本：即使刚在外接屏操作，也回笔记本上台，不打扰外接屏 \(stage5.stages)")
stage5.pinnedDisplay = "DELL"
stage5.present(fake5.wins.first { $0.id == 13 }!, on: stage5.currentDisplay())
check(stage5.stages["DELL"]?.slots.contains(13) == true && stage5.homeDisplay(13) == "DELL", "在外接屏的面板里明确「放到这里」：搬过去并以后住在外接屏")
stage5.pinnedDisplay = nil
// 用户把笔记本上的飞书拖进外接屏的左格子：插进去（外接屏版式长一格），原来的窗口都还在
stage5.promoteDelay = 0
let dellLeft = stage5.slotFrames("DELL")[0]
let leftWas = stage5.stages["DELL"]!.slots[0]!
let w41 = fake5.wins.firstIndex { $0.id == 41 }!
fake5.wins[w41].frame = CGRect(x: dellLeft.midX - 450, y: dellLeft.midY - 350, width: 900, height: 700)
fake5.wins[w41].displayUUID = "DELL"
stage5.settleDelay = 0
stage5.settle(released: true)
let dellAfter = stage5.stages["DELL"]!
check(dellAfter.slots.contains(41) && dellAfter.slots.contains(leftWas) && dellAfter.windows.count == 3 && dellAfter.spec.layout == .triple
      && stage5.stages["LAPTOP"]?.slots.contains(41) == false && stage5.homeDisplay(41) == "DELL",
      "跨屏拖进舞台：插进去、宽屏两格长成三栏，原来的窗口都还在 \(stage5.stages)")
check(fake5.wins[w41].frame == stage5.slotFrames("DELL")[dellAfter.slots.firstIndex(of: 41)!], "拖过去的窗口贴合格子")

// 插入规划：笔记本这种窄屏两格 → 一主两辅；落在左窗口的左半边 = 插在最前面
do {
    let f7 = FakeWindows(sampleWindows(solo), solo)
    let sm7 = StashManager(actions: f7, store: Store(dir: tmp.appendingPathComponent("stage7insert")))
    let st7 = legacyStage(actions: f7, stash: sm7); st7.verifyDelay = 0; st7.promoteDelay = 0
    st7.enter(focused: 11)
    let u = st7.stages.keys.first!
    st7.setSpec(StageSpec(.split), display: u, fill: f7.wins.filter { $0.id == 12 })
    let fr = st7.slotFrames(u)
    let a = st7.stages[u]!.slots[0]!, b = st7.stages[u]!.slots[1]!
    let pl = st7.planInsert(13, display: u, at: CGPoint(x: fr[0].minX + 20, y: fr[0].midY))
    check(pl?.spec.layout == .mainStack && pl?.slots[0] == 13 && pl?.slots.contains(a) == true && pl?.slots.contains(b) == true && pl?.replaces == nil,
          "两格时拖进第三个：窄屏长成一主两辅，落在最左 = 新窗口做主位 \(String(describing: pl))")
    let pr = st7.planInsert(13, display: u, at: CGPoint(x: fr[1].maxX - 20, y: fr[1].midY))
    check(pr.map { DisplayStage(spec: $0.spec, slots: $0.slots).windows.count } == 3 && pr?.slots[0] == a, "落在最右：原来的主位不变")
    check(st7.planInsert(a, display: u, at: fr[1].center) == nil, "同一块屏里拖：不算插入（还是换位）")
    st7.setSpec(StageSpec(.quad), display: u, fill: f7.wins.filter { [12, 14, 15].contains($0.id) })
    if st7.stages[u]!.emptySlots.isEmpty {
        let q = st7.slotFrames(u)
        let old = st7.stages[u]!.slots[3]
        let full = st7.planInsert(13, display: u, at: q[3].center)
        check(full?.spec.layout == .quad && full?.slots[3] == 13 && full?.replaces == old, "四宫格满了：换掉落点那一格")
    }
}

// 放不下：两个都不肯变窄的窗口允许互相盖住一部分（左边那个靠左、右边那个靠右）
do {
    let rect = CGRect(x: 0, y: 0, width: 1500, height: 900)
    let fr = StageGeometry.frames(StageSpec(.split), in: rect, gap: 10, minWidths: [0: 1000, 1: 900])
    check(fr[0].minX == 10 && fr[0].width == 1000 && fr[1].maxX == 1490 && fr[1].width == 900 && fr[0].maxX > fr[1].minX,
          "两个窗口加起来太宽：允许重叠，各自贴边 \(fr)")
    let ok = StageGeometry.frames(StageSpec(.split), in: rect, gap: 10, minWidths: [0: 800])
    check(ok[0].width == 800 && ok[0].maxX < ok[1].minX, "放得下：照旧并排，不重叠 \(ok)")
}

// App 自己把后台窗口拉回屏幕（App Store 这类）：对账时再藏一次，屡藏屡回就最小化
do {
    let f6 = FakeWindows(sampleWindows(solo), solo)
    let sm6 = StashManager(actions: f6, store: Store(dir: tmp.appendingPathComponent("stage6")))
    let st6 = legacyStage(actions: f6, stash: sm6); st6.verifyDelay = 0; st6.promoteDelay = 0
    st6.enter(focused: 13)
    let hidden = sm6.entries.first!.windowID
    func pullBack() { let i = f6.wins.firstIndex { $0.id == hidden }!; f6.wins[i].frame = CGRect(x: 200, y: 100, width: 900, height: 700); f6.wins[i].zIndex = 50 }
    pullBack()
    st6.reconcile(mru: [])
    check(sm6.isParked(f6.wins.first { $0.id == hidden }!), "被拉回屏幕的后台窗口：重新藏好")
    pullBack(); st6.reconcile(mru: [])
    pullBack(); st6.reconcile(mru: [])
    check(f6.wins.first { $0.id == hidden }!.isMinimized && sm6.entry(hidden)?.viaMinimize == true, "屡藏屡回：改用最小化")
    st6.setSpec(StageSpec(.split), fill: f6.wins)
    st6.exit()
    check(!f6.wins.contains { $0.isMinimized }, "退出舞台：最小化藏起来的也还原")
    // 换版式时，记录里「藏着」但其实在屏幕上的窗口也会被藏好
    st6.enter(focused: 13)
    st6.setSpec(StageSpec(.split), fill: f6.wins)
    let side = st6.stages["LAPTOP"]!.slots[1]!
    let si = f6.wins.firstIndex { $0.id == side }!
    st6.setSpec(StageSpec(.focus))
    f6.wins[si].frame = CGRect(x: 300, y: 100, width: 900, height: 700)   // App 自己跳回来
    st6.setSpec(StageSpec(.split), fill: [])
    st6.setSpec(StageSpec(.focus))
    check(sm6.isParked(f6.wins[si]), "切回专注：之前跳回来的窗口被重新藏好")
    st6.exit()
}

// 副位上的宽窗口（最小宽度 1000）：记住最小宽度、按它重新分配，不自动换人（候选里标「可能太宽」）
do {
    let f7 = FakeWindows(sampleWindows(solo), solo)
    f7.minWidth[21] = 1000   // 微信假装最小 1000 宽
    let st7 = legacyStage(actions: f7, stash: StashManager(actions: f7, store: Store(dir: tmp.appendingPathComponent("stage7"))))
    st7.verifyDelay = 0
    st7.enter(focused: 13)
    var relaid = false
    st7.onRelayout = { _ in relaid = true }
    st7.setSpec(StageSpec(.split), fill: [21].compactMap { id in f7.wins.first { $0.id == id } })
    let slots7 = st7.stages["LAPTOP"]!.slots
    let f21 = f7.wins.first { $0.id == 21 }!.frame, f13 = f7.wins.first { $0.id == 13 }!.frame
    check(slots7 == [13, 21] && relaid, "微信留在副位，界面收到重排通知 \(slots7)")
    check(f21.width == 1000 && f13.maxX + 10 <= f21.minX + 1, "按最小宽度重新分配，不重叠 \(f13) \(f21)")
    check(!st7.fits(21, width: 700) && st7.fits(31, width: 700), "记住了微信的最小宽度")
    st7.exit()
}

// App 先接受窄尺寸、过一会儿自己弹回更宽（企业微信）：对账时补学最小宽度
do {
    let f9 = FakeWindows(sampleWindows(solo), solo)
    let st9 = legacyStage(actions: f9, stash: StashManager(actions: f9, store: Store(dir: tmp.appendingPathComponent("stage9"))))
    st9.verifyDelay = 0; st9.promoteDelay = 0
    st9.enter(focused: 13)
    st9.setSpec(StageSpec(.split), fill: [21].compactMap { id in f9.wins.first { $0.id == id } })
    let i21 = f9.wins.firstIndex { $0.id == 21 }!
    f9.wins[i21].frame.size.width = 1000      // 自己弹宽了
    st9.settleDelay = 0
    st9.settle(released: true)
    check(!st9.fits(21, width: 741) && f9.wins.first { $0.id == 13 }!.frame.maxX + 10 <= f9.wins[i21].frame.minX + 1, "事后补学最小宽度并让位")
    st9.exit()
}

// 磁吸、拉边改比例、临时铺满、最小化请下台、关掉后补回上一个、撤销、窄窗口不变成浮窗
do {
    let f = FakeWindows(sampleWindows(solo), solo)
    let sm = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("stage10")))
    let st = legacyStage(actions: f, stash: sm); st.verifyDelay = 0; st.promoteDelay = 0; st.settleDelay = 0
    func w(_ id: UInt32) -> WindowInfo { f.wins.first { $0.id == id }! }
    func idx(_ id: UInt32) -> Int { f.wins.firstIndex { $0.id == id }! }
    st.enter(focused: 13)
    st.setSpec(StageSpec(.split), fill: [w(21)])
    let half = st.slotFrames("LAPTOP")
    // 挪歪了一点（没进别的格子）→ 吸回去
    f.wins[idx(13)].frame = half[0].offsetBy(dx: 60, dy: 200)
    check(st.settle(released: true) && w(13).frame == half[0], "挪歪的窗口松手后吸回格子 \(w(13).frame)")
    // 拉中间那条边：左边窗口右边缘往右拉 150 → 比例变大，右边窗口让位
    f.wins[idx(13)].frame.size.width += 150
    check(st.settle(released: true) && (st.stages["LAPTOP"]!.spec.ratio > 0.55), "拉中间的边改比例 \(st.stages["LAPTOP"]!.spec.ratio)")
    let nf = st.slotFrames("LAPTOP")
    check(w(13).frame == nf[0] && w(21).frame == nf[1] && nf[0].maxX + 10 == nf[1].minX, "右边窗口跟着让位")
    // App 自己变宽（不是你拖的）：不能当成拉边改比例
    let r0 = st.stages["LAPTOP"]!.spec.ratio
    let ii = f.wins.firstIndex { $0.id == 21 }!
    let t21 = st.slotFrames("LAPTOP")[1]
    f.wins[ii].frame = CGRect(x: t21.minX - 200, y: t21.minY, width: t21.width + 200, height: t21.height)
    let t0 = Date()
    _ = st.settle(now: t0); _ = st.settle(now: t0.addingTimeInterval(1.5))
    check(abs(st.stages["LAPTOP"]!.spec.ratio - r0) < 0.001, "App 自己往左变宽：不改比例（只有你拖的才改）")
    st.heal()
    // 撤销：比例回去
    check(st.undo() && abs(st.stages["LAPTOP"]!.spec.ratio - 0.5) < 0.01 && w(21).frame == half[1], "撤销：回到拉边之前")
    // 双击标题栏铺满：不拉回来；缩回去以后再归位
    f.wins[idx(21)].frame = laptop.visible
    check(!st.settle(released: true) && st.zoomed.contains(21), "临时铺满：尊重它，不拉回")
    f.wins[idx(21)].frame = CGRect(x: 900, y: 200, width: 500, height: 400)
    check(st.settle(released: true) && w(21).frame == half[1], "缩回来以后吸回格子")
    // ⌘Tab 换掉右边的窗口，再关掉新来的：刚才那个回来
    st.toggleLock(display: "LAPTOP", slot: 0)
    _ = st.onFocus(31)
    check(st.stages["LAPTOP"]!.slots == [13, 31] && sm.isStashed(21), "⌘Tab 换掉右边")
    // 界面层说「这格留着」（存好的场景里 App 退了）：不拿上一个窗口补
    let w31 = w(31)
    st.refillAllowed = { _, _ in false }
    f.wins.removeAll { $0.id == 31 }
    st.reconcile(mru: [])
    check(st.stages["LAPTOP"]!.slots == [13, nil] && sm.isStashed(21), "场景里的 App 退了：格子留着等它，不补别的窗口 \(st.stages["LAPTOP"]!.slots)")
    st.refillAllowed = { _, _ in true }
    f.wins.append(w31)
    _ = st.onFocus(31)
    f.wins.removeAll { $0.id == 31 }
    st.reconcile(mru: [])
    check(st.stages["LAPTOP"]!.slots == [13, 21] && !sm.isStashed(21) && w(21).frame == half[1], "关掉新来的：刚才那个回到格子里 \(st.stages["LAPTOP"]!.slots)")
    // 最小化 = 请下台
    f.wins[idx(21)].isMinimized = true
    st.reconcile(mru: [])
    check(st.stages["LAPTOP"]!.slots[1] == nil, "最小化：格子让出来")
    f.wins[idx(21)].isMinimized = false
    // 被摆成窄条的窗口不会变成「小浮窗」
    st.present(w(21), on: "LAPTOP", slot: 1)
    st.setSpec(StageSpec(.triple), fill: [w(12)])
    let sideID = st.stages["LAPTOP"]!.slots[2]!
    f.wins[idx(sideID)].frame.size.width = 340    // 别的窗口有最小宽度，侧栏被挤到 340
    check(st.stageable(w(sideID)), "三栏的窄侧栏里待过的窗口仍然算正常窗口（不会变成甩不掉的浮窗）")
    // 归位
    f.wins[idx(13)].frame = CGRect(x: 5, y: 300, width: 500, height: 400)
    st.heal()
    check(w(13).frame == st.slotFrames("LAPTOP")[0], "一键归位")
    st.exit()
}
check(StageManager.ratio(afterResizing: 1, of: StageSpec(.split), from: CGRect(x: 761, y: 43, width: 741, height: 900),
                         to: CGRect(x: 661, y: 43, width: 841, height: 900), in: laptop.visible, gap: 10).map { $0 < 0.45 } == true,
      "右边窗口往左拉左边缘：主位变窄")
check(StageManager.ratio(afterResizing: 1, of: StageSpec(.split), from: CGRect(x: 761, y: 43, width: 741, height: 900),
                         to: CGRect(x: 761, y: 43, width: 600, height: 900), in: laptop.visible, gap: 10) == nil,
      "拉的是外侧边：不改比例")

// 按格子摆：空着的格子保持位置，别的窗口不往前挤
do {
    let f = FakeWindows(sampleWindows(solo), solo)
    let st = legacyStage(actions: f, stash: StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("stage12")))); st.verifyDelay = 0
    st.applySlots([("LAPTOP", StageSpec(.split), [nil, 21])])
    check(st.stages["LAPTOP"]?.slots == [nil, 21] && f.wins.first { $0.id == 21 }!.frame == st.slotFrames("LAPTOP")[1], "场景里第一格的窗口关了：第二格的窗口还在右边，不挪到左边")
    st.exit()
}

// 场景：跨屏场景拆成独立场景 + 组合；组合按上次的屏摆，屏不在就放到别的屏
do {
    var c = WorkContext(name: "回消息", emoji: "💬", color: 0, members: [])
    let m = { (b: String) in WorkContext.Member(bundleID: b, title: b) }
    c.plan = [ScenePlacement(displayUUID: "DELL", displayIndex: 1, spec: StageSpec(.triple), members: [m("dd"), m("tg"), m("ol")], name: "群聊"),
              ScenePlacement(displayUUID: "LAPTOP", displayIndex: 0, spec: StageSpec(.split), members: [m("wx"), m("wework")], name: "微信")]
    var single = WorkContext(name: "写代码", emoji: "💻", color: 1, members: [m("code")])
    single.plan = [ScenePlacement(displayUUID: "DELL", displayIndex: 1, spec: StageSpec(.focus), members: [m("code")])]
    let r = SceneBook.split([c, single])
    check(r.contexts.count == 3 && r.contexts.allSatisfy { $0.plan?.count == 1 } && r.combos.count == 1,
          "跨两块屏的场景拆成两个独立场景 + 一个组合 \(r.contexts.map(\.name))")
    check(r.contexts[0].id == c.id && r.contexts[0].name == "回消息 · 微信" && r.contexts[1].name == "回消息 · 群聊", "拆开的场景用 AI 给的分屏名字")
    let combo = r.combos[0]
    let both2 = SceneBook.assign(combo, to: both)
    check(both2.count == 2 && both2.first { $0.sceneID == r.contexts[0].id }?.display == "LAPTOP", "组合：每个场景回到上次那块屏")
    let only = SceneBook.assign(combo, to: solo)
    check(only.count == 1 && only[0].display == "LAPTOP", "拔了外接屏：组合只摆能摆的，不出错")
}

// 拔插外接屏：舞台不退出；拔掉的屏的场景记着，插回来自动恢复；滑到别的系统桌面时暂停
do {
    let f = FakeWindows(sampleWindows(both), both)
    let sm = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("stage11")))
    let st = legacyStage(actions: f, stash: sm); st.verifyDelay = 0; st.promoteDelay = 0; st.settleDelay = 0
    f.spaces = ["LAPTOP": 1, "DELL": 7]
    func w(_ id: UInt32) -> WindowInfo { f.wins.first { $0.id == id }! }
    st.enter(focused: 31)
    st.setSpec(StageSpec(.split), display: "DELL", fill: [w(12)])
    let dell = st.stages["DELL"]!.slots
    // 拔掉：系统把外接屏上的窗口挪到笔记本上
    f.prof = solo
    for i in f.wins.indices where !laptop.frame.intersects(f.wins[i].frame) {
        f.wins[i].frame = CGRect(x: 100, y: 100, width: 900, height: 700); f.wins[i].displayUUID = "LAPTOP"
    }
    st.displaysChanged()
    check(st.isActive && st.stages["DELL"] == nil && st.stages["LAPTOP"]?.slots == [31], "拔掉外接屏：舞台还在，笔记本不受影响 \(st.stages)")
    check(dell.compactMap { $0 }.allSatisfy { sm.isStashed($0) }, "外接屏上的窗口被挪过来后退到后台")
    // 插回来
    f.prof = both
    st.displaysChanged()
    check(st.stages["DELL"]?.slots == dell && dell.compactMap { $0 }.allSatisfy { external.visible.contains(w($0).frame) },
          "插回外接屏：它原来的场景自动摆回去 \(String(describing: st.stages["DELL"]?.slots))")
    // 滑到笔记本的另一个系统桌面：那里的窗口不被藏、切过去也不上台
    f.spaces["LAPTOP"] = 2
    let i21 = f.wins.firstIndex { $0.id == 21 }!
    sm.release(21)
    f.wins[i21].frame = CGRect(x: 200, y: 150, width: 800, height: 600); f.wins[i21].displayUUID = "LAPTOP"
    st.reconcile(mru: [])
    check(!sm.isStashed(21) && st.focusChanged(21) == .ignored, "在别的系统桌面上：Weft 暂停，不藏窗口、不抢着上台")
    f.spaces["LAPTOP"] = 1
    check(st.focusChanged(21) == .promoted, "回到舞台的桌面：恢复正常")
    st.exit()
}

// AI 场景解析：去掉不存在的窗口、超出版式的截断、空场景丢掉
do {
    let raw: [[String: Any]] = [
        ["name": "Weft 开发", "emoji": "🧵", "displays": [["display": 0, "layout": "split", "window_ids": [31, 11, 999, 12]]]],
        ["name": "回消息", "emoji": "💬", "displays": [["display": 1, "layout": "quad", "window_ids": [21, 41]]]],
        ["name": "空的", "emoji": "?", "displays": [["display": 0, "layout": "focus", "window_ids": [888]]]],
    ]
    let ps = Organizer.parse(raw, valid: [11, 12, 21, 31, 41], displayCount: 2)
    check(ps.count == 2 && ps[0].scenes[0].windowIDs == [31, 11] && ps[1].scenes[0].spec.layout == .split,
          "AI 场景：截断到版式格子数、四宫格只给两个 → 左右、空场景丢掉 \(ps.map(\.name))")
}

// 记忆：常见摆法、这个时间的习惯、笔记合并、标题归一化
do {
    let ms = MemoryStore(store: Store(dir: tmp.appendingPathComponent("memory")))
    let cal = Calendar.current
    func at(_ day: Int, _ hour: Int) -> Date { cal.date(bySettingHour: hour, minute: 10, second: 0, of: Date().addingTimeInterval(Double(-day) * 86400))! }
    let chat = [WorkContext.Member(bundleID: "com.tencent.xinWeChat", title: "微信 (3)", lastWindowID: nil),
                WorkContext.Member(bundleID: "com.tencent.WeWorkMac", title: "企业微信", lastWindowID: nil)]
    let code = [WorkContext.Member(bundleID: "com.microsoft.VSCode", title: "weft", lastWindowID: nil),
                WorkContext.Member(bundleID: "com.mitchellh.ghostty", title: "~", lastWindowID: nil)]
    for d in 1...3 {
        ms.log(ComboEntry(parts: [.init(displayIndex: 0, layout: .split, members: chat)], at: at(d, 9), minutes: 5))
        ms.log(ComboEntry(parts: [.init(displayIndex: 0, layout: .split, members: code)], at: at(d, 15), minutes: 40))
    }
    // 未读数变了也算同一种摆法
    var chat2 = chat; chat2[0].title = "微信 (12)"
    ms.log(ComboEntry(parts: [.init(displayIndex: 0, layout: .split, members: chat2)], at: at(4, 9), minutes: 5))
    let ps = ms.patterns()
    check(ps.count == 2 && ps.first?.count == 4, "常见摆法：两种，回消息 4 次（未读数不同也算同一种） \(ps.map(\.count))")
    check(ms.routine(at: at(0, 9))?.sample.parts[0].members[0].bundleID == "com.tencent.xinWeChat", "早上 9 点：通常在回消息")
    check(ms.routine(at: at(0, 15))?.sample.parts[0].members[0].bundleID == "com.microsoft.VSCode", "下午 3 点：通常在写代码")
    check(ms.routine(at: at(0, 21)) == nil, "晚上 9 点：没有固定习惯")
    ms.dismiss("routine:" + ps.first { $0.typicalHour == 9 }!.signature)
    check(ms.routine(at: at(0, 9)) == nil, "关掉的提示一周内不再出现")
    ms.add("微信永远放笔记本右边")
    ms.replaceAINotes(["早上先回消息", "微信永远放笔记本右边", "下午写 Weft"])
    check(ms.notes.count == 3 && ms.notes.filter { $0.source == .user }.count == 1, "AI 复盘不覆盖、不重复你写的笔记 \(ms.notes.map(\.text))")
    ms.replaceAINotes(["晚上看文档"])
    check(ms.notes.map(\.text) == ["微信永远放笔记本右边", "晚上看文档"], "再次复盘：替换旧的 AI 笔记")
    let reloaded = MemoryStore(store: Store(dir: tmp.appendingPathComponent("memory")))
    check(reloaded.notes.count == 2 && reloaded.combos.count == 7, "记忆存盘后能读回来")
    let st = MemoryStats.build(habits: HabitDB(), combos: ps, scenes: [:], redact: ["com.tencent.xinWeChat"])
    let arr = (st["frequent_arrangements"] as? [[String: Any]]) ?? []
    let wins = arr.flatMap { (($0["screens"] as? [[String: Any]]) ?? []).flatMap { ($0["windows"] as? [String]) ?? [] } }
    check(!wins.contains { $0.contains("微信 (") }, "发给 AI 复盘的统计里没有聊天窗口标题 \(wins)")
    let original = ms.notes, timestamp = ms.db.lastDigest
    check((try? MemoryAdvisor.clean([" ", "\n", 10, NSNull()])) == nil && (try? MemoryAdvisor.clean([])) == nil,
          "AI 空回复在解析阶段被拒绝")
    check(!ms.replaceAINotes([]) && !ms.replaceAINotes([" ", "微信永远放笔记本右边"]) &&
          ms.notes == original && ms.db.lastDigest == timestamp, "空笔记和只重复手写内容的回复不覆盖旧笔记和时间戳")
    ms.enabled = false
    check(ms.promptLines.isEmpty && !ms.replaceAINotes(["迟到的笔记"]), "关闭记忆后不再向模型提供笔记、拒绝迟到的复盘")
    ms.clearAll()
    let cleared = MemoryStore(store: Store(dir: tmp.appendingPathComponent("memory")))
    check(!ms.enabled && !cleared.enabled && cleared.notes.isEmpty && cleared.combos.isEmpty &&
          cleared.db.lastDigest == nil, "关闭后清空记忆，重读仍保持关闭")
    var db = habits.db
    for key in db.windows.keys { db.windows[key]?.hours = Array(repeating: 0, count: 24) }
    if let key = db.windows.keys.first { db.windows[key]?.hours[9] = 17 }
    let stats = MemoryStats.build(habits: db, combos: [], scenes: [:])
    let morning = (stats["by_time_of_day"] as? [String: [[String: Any]]])?["早上 6-11"]?.first
    check(morning?["focus_count"] as? Int == 17 && morning?["seconds"] == nil, "分时聚焦次数使用 focus_count")

}

// 舞台开着时锁屏：什么都不能丢
do {
    let f8 = FakeWindows(sampleWindows(solo), solo)
    let sm8 = StashManager(actions: f8, store: Store(dir: tmp.appendingPathComponent("stage8")))
    let st8 = legacyStage(actions: f8, stash: sm8); st8.verifyDelay = 0; st8.promoteDelay = 0
    st8.enter(focused: 13)
    let hiddenCount = sm8.entries.count
    f8.locked = true
    st8.reconcile(mru: [])
    sm8.prune(live: f8.windows())
    check(st8.stages["LAPTOP"]?.slots == [13] && sm8.entries.count == hiddenCount, "锁屏时对账：台上和后台记录都不动")
    check(!st8.exit() && st8.isActive, "锁屏时不退出舞台（放不回去）")
    sm8.restoreAll()
    check(sm8.entries.count == hiddenCount, "锁屏时 Weft 被关：后台记录留着，下次启动再放回")
    f8.locked = false
    check(st8.exit() && sm8.entries.isEmpty && !f8.wins.contains { !solo.displays[0].frame.intersects($0.frame) }, "解锁后退出：全部放回")
}

// MARK: - 同 App 多窗口

let wx2 = [win(21, "微信", "com.tencent.xinWeChat", "微信", CGRect(x: 100, y: 100, width: 900, height: 700), solo),
           win(22, "微信", "com.tencent.xinWeChat", "微信", CGRect(x: 1100, y: 60, width: 380, height: 520), solo),
           win(31, "iTerm2", "com.googlecode.iterm2", "zsh", CGRect(x: 0, y: 33, width: 756, height: 949), solo)]
let labels = WindowLabeler.labels(wx2, profile: solo)
check(labels[21]?.hasPrefix("主窗口") == true && labels[22]?.hasPrefix("小窗") == true && labels[22]?.contains("右上") == true,
      "两个微信窗口能区分：\(labels)")
check(labels[31] == nil, "只有一个窗口的 App 不加说明")

// MARK: - 整理

do {
    let p = solo
    let now = Date()
    let ws = [win(1, "Google Chrome", "com.google.Chrome", "新标签页", CGRect(x: 0, y: 33, width: 1200, height: 800), p),
              win(2, "Google Chrome", "com.google.Chrome", "GitHub", CGRect(x: 0, y: 33, width: 1200, height: 800), p, z: 1),
              win(3, "Google Chrome", "com.google.Chrome", "GitHub", CGRect(x: 0, y: 33, width: 1200, height: 800), p, z: 2),
              win(4, "访达", "com.apple.finder", "下载", CGRect(x: 0, y: 33, width: 900, height: 600), p, z: 3),
              win(5, "Visual Studio Code", "com.microsoft.VSCode", "欢迎 — weft", CGRect(x: 0, y: 33, width: 1200, height: 800), p, z: 4),
              win(6, "微信", "com.tencent.xinWeChat", "微信", CGRect(x: 0, y: 33, width: 900, height: 700), p, z: 5),
              win(7, "微信", "com.tencent.xinWeChat", "微信", CGRect(x: 0, y: 33, width: 400, height: 500), p, z: 6)]
    let last: [UInt32: Date] = [3: now.addingTimeInterval(-60), 2: now.addingTimeInterval(-3600), 4: now.addingTimeInterval(-5 * 86400)]
    let apps = [RunningApp(pid: 900, bundleID: "com.apple.Preview", name: "预览", isActive: false),
                RunningApp(pid: 901, bundleID: "com.tencent.qq", name: "QQ", isActive: false),
                RunningApp(pid: 902, bundleID: "com.apple.finder", name: "访达", isActive: false),
                RunningApp(pid: 1, bundleID: "com.google.Chrome", name: "Chrome", isActive: true)]
    var ws2 = ws
    for i in ws2.indices { ws2[i].pid = ws2[i].bundleID == "com.google.Chrome" ? 1 : ws2[i].bundleID == "com.apple.finder" ? 902 : 50 + Int32(i) }
    let items = TidyRules.scan(windows: ws2, apps: apps, focusedID: nil, lastFocused: { last[$0.id] }, now: now)
    let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    check(byID["w1"]?.kind == .empty && byID["w1"]?.checked == false, "新标签页 → 空窗口，不默认关闭")
    check(byID["w5"]?.kind == .empty, "VS Code 欢迎页 → 空窗口")
    check(byID["w2"]?.kind == .duplicate && byID["w2"]?.checked == false && byID["w3"] == nil, "两个 GitHub：同名窗口只建议，不默认关闭 \(items.map(\.id))")
    check(byID["w7"]?.kind == .duplicate && byID["w7"]?.checked == false, "两个同名微信窗口：只建议、不默认勾选")
    check(byID["w4"]?.kind == .stale && byID["w4"]?.action == .stash, "5 天没碰的访达窗口 → 收进后台")
    check(byID["a900"]?.action == .quit && byID["a900"]?.checked == false, "没窗口的预览 → 建议退出但不默认勾选")
    check(byID["a901"]?.checked == false, "没窗口的 QQ：建议但不勾选（会收不到消息）")
    check(byID["a902"] == nil && byID["a1"] == nil, "访达、正在用的 App 不建议退出")
    check(!TidyRules.isEmptyTitle("新标签页设计讨论", bundleID: "com.google.Chrome") && TidyRules.isEmptyTitle("", bundleID: "com.google.Chrome")
          && !TidyRules.isEmptyTitle("", bundleID: "com.apple.finder"), "空标题判断不误伤")
    check(!TidyRules.isEmptyTitle("Untitled (social_ios) — Edited", bundleID: "com.navicat.NavicatPremium")
          && !TidyRules.isEmptyTitle("未命名 2 — 已编辑", bundleID: "com.apple.TextEdit")
          && TidyRules.isEmptyTitle("Untitled 3", bundleID: "com.apple.TextEdit"), "有改动的未命名文档不算空窗口")
    let terms = [win(81, "Ghostty", "com.mitchellh.ghostty", "~", CGRect(x: 0, y: 33, width: 900, height: 600), p),
                 win(82, "Ghostty", "com.mitchellh.ghostty", "~", CGRect(x: 0, y: 33, width: 900, height: 600), p, z: 1),
                 win(83, "Navicat Premium", "com.navicat.NavicatPremium", "Untitled", CGRect(x: 0, y: 33, width: 900, height: 600), p, z: 2)]
    check(TidyRules.scan(windows: terms, apps: [], focusedID: nil, lastFocused: { _ in nil }).isEmpty, "两个同名终端是不同会话、编辑器里的未命名可能在写：都不动")
    let terminal = RunningApp(pid: 81, bundleID: terms[0].bundleID, name: "Ghostty", isActive: false)
    let otherTab = win(88, "Chrome", "com.google.Chrome", "新标签页", laptop.visible, p)
    let filtered = TidyRules.scan(windows: ws2 + [terms[0], otherTab], excluding: [81, 4], apps: apps + [terminal],
                                  focusedID: nil, lastFocused: { last[$0.id] }, now: now)
    check(!filtered.contains { $0.pid == 81 || $0.windowID == 4 }, "唯一窗口在台上的终端不建议退出，已停靠的访达也不参与清理")
    check(!TidyRules.scan(windows: ws2, excluding: [81], apps: apps, focusedID: nil, lastFocused: { _ in nil })
        .contains { $0.action == .quit }, "有受保护的窗口未被枚举到时，不能推断应用无窗")
    check(filtered.filter { $0.kind == .empty && $0.bundleID == "com.google.Chrome" }.count == 2 &&
          filtered.filter { $0.action == .close || $0.action == .quit }.allSatisfy { !$0.checked },
          "两个新标签页和同名 GitHub 窗口都不预选关闭，退出一律手动勾选")
    let invalidActions: [[String: Any]] = [["window_id": 1, "action": "quit"], ["window_id": -1, "action": "close"],
                                          ["window_id": 4294967296, "action": "stash"], ["window_id": true, "action": "close"],
                                          ["window_id": 2.0, "action": "minimize"], ["window_id": 2, "action": "unknown"]]
    check(TidyAdvisor.parse(invalidActions, windows: ws2, protected: []).isEmpty, "TidyAdvisor 拒绝 quit、未知动作和非法窗口编号")
    if var quit = byID["a900"], var close = byID["w2"] {
        quit.checked = true
        check(TidyRules.canExecute(quit, windows: ws2, excluded: [], focused: [], app: apps[0]), "仅本地手选的无窗应用可请求退出")
        quit.kind = .ai
        check(!TidyRules.canExecute(quit, windows: ws2, excluded: [], focused: [], app: apps[0]), "执行端再次拒绝 AI 退出")
        quit.kind = .idleApp
        var restarted = apps[0]; restarted.launchedAt = now
        check(!TidyRules.canExecute(quit, windows: ws2, excluded: [], focused: [], app: restarted),
              "同一 PID 已由重启后的进程使用，旧退出建议失效")
        let newWindow = win(900, "预览", apps[0].bundleID, "刚打开", laptop.visible, p)
        var active = apps[0]; active.isActive = true
        check(!TidyRules.canExecute(quit, windows: [newWindow], excluded: [900], focused: [], app: apps[0])
              && !TidyRules.canExecute(quit, windows: [], excluded: [], focused: [], app: active), "退出前复核新开的窗口与活跃进程")
        close.checked = true
        func allowed(_ w: WindowInfo, excluded: Set<UInt32> = [], focused: Set<UInt32> = []) -> Bool {
            TidyRules.canExecute(close, windows: [w], excluded: excluded, focused: focused, app: apps[3])
        }
        let w = ws2[1]
        var pid = w, bundle = w, title = w, inaccessible = w
        pid.pid += 1; bundle.bundleID = "new"; title.title = "新内容"; inaccessible.axAvailable = false
        check(allowed(w) && !allowed(ws2[2]) && !allowed(pid) && !allowed(bundle) && !allowed(title) && !allowed(inaccessible)
              && !allowed(w, excluded: [2]) && !allowed(w, focused: [2]), "清理前复核编号、进程、应用、标题、权限、舞台和焦点")
    }
    let chrome = Array(ws2[1...2])
    var pins = [ContextResolver.member(chrome[0])]
    check(ContextResolver.pinnedIDs(pins, in: chrome) == [2] && !ContextResolver.pinnedIDs(pins, in: chrome).contains(3),
          "固定 Chrome A 后，Chrome B 即使同名也没有被固定")
    pins.append(ContextResolver.member(chrome[1]))
    let resolved = ContextResolver.pinnedIDs(pins, in: Array(chrome.reversed()))
    check(resolved == [2, 3] && resolved.firstIndex(of: 3) == 1, "第二次固定不移除第一扇同名 Chrome，顺序变化仍精确定位")
    check(ContextResolver.pinnedIDs([pins[0]], in: [chrome[1]]) == [nil]
          && ContextResolver.pinnedIDs([pins[0]], in: [ws2[0]]) == [nil], "原窗消失后，同标题或仅同 App 的弱匹配均不能取消固定")
    var legacyPin = pins[0]; legacyPin.lastWindowID = nil
    check(ContextResolver.pinnedIDs([legacyPin], in: chrome) == [nil] &&
          ContextResolver.pinnedIDs([legacyPin], in: [chrome[0]]) == [2], "无编号的旧固定记录只认唯一同名窗口")
    let ai = TidyAdvisor.parse([["window_id": 5, "action": "close", "reason": "欢迎页"], ["window_id": 2, "action": "close", "reason": "查完了"],
                                ["window_id": 3, "action": "keep", "reason": ""], ["window_id": 99, "action": "close", "reason": "x"],
                                ["window_id": 6, "action": "stash", "reason": "x"]],
                               windows: ws2, protected: [6])
    check(ai.count == 2 && ai.first { $0.windowID == 5 }?.action == .stash && ai.first { $0.windowID == 2 }?.checked == false,
          "AI 整理校验：编辑器 close 降级为收进后台、keep/不存在/正在用的去掉、AI 的关闭默认不勾 \(ai.map { ($0.windowID ?? 0, $0.action) })")
}

// MARK: - 数字槽位

do {
    let dir = tmp.appendingPathComponent("slots")
    let st = SlotStore(store: Store(dir: dir))
    let ws = sampleWindows(solo)
    st.assign(3, ws.first { $0.id == 21 }!)                 // 微信
    st.assign(1, ws.first { $0.id == 11 }!)                 // GitHub PR
    check(st.slot(of: 21) == 3, "钉住：微信在 3 号")
    st.assign(5, ws.first { $0.id == 21 }!)
    check(st.slot(of: 21) == 5 && st.bindings[3] == nil, "同一个窗口换号码：旧号码清空")
    check(st.resolve(5, windows: ws) == .window(ws.first { $0.id == 21 }!), "按 ID 命中")
    // 重启后窗口 ID 变了：同 App 同标题认回来
    var re = ws
    re[0].id = 111   // GitHub PR 新 ID
    re[3].id = 121   // 微信新 ID
    let st2 = SlotStore(store: Store(dir: dir))
    check(st2.resolve(1, windows: re, updateBinding: false) == .window(re[0])
          && st2.bindings[1]?.windowID == 11 && SlotStore(store: Store(dir: dir)).bindings[1]?.windowID == 11,
          "预览重开的槽位只读，内存和磁盘绑定均保持原窗口 ID")
    if case .window(let w) = st2.resolve(1, windows: re) { check(w.id == 111, "重启后按标题认回 GitHub PR") } else { check(false, "重启后认回 GitHub PR") }
    if case .window(let w) = st2.resolve(5, windows: re) { check(w.id == 121, "重启后认回微信") } else { check(false, "重启后认回微信") }
    check(st2.bindings[1]?.windowID == 111, "认领后记住新 ID")
    // 标题变了（换了个页面）：同 App 里最像的
    var re2 = re
    re2[0].title = "Pull requests · weft/weft - issue 12"
    re2[0].id = 211
    if case .window(let w) = st2.resolve(1, windows: re2) { check(w.id == 211 || w.bundleID == "com.google.Chrome", "标题变了也找回同 App 最像的窗口") }
    // 已被其他槽位占的窗口不抢
    st2.assign(2, re2.first { $0.id == 12 }!)
    if case .window(let w) = st2.resolve(1, windows: re2.filter { $0.id != 211 }) { check(w.id != 12, "不抢别的槽位钉住的窗口 \(w.id)") }
    // App 没开窗口：返回 App
    check(st2.resolve(5, windows: re.filter { $0.bundleID != "com.tencent.xinWeChat" }) == .app(bundleID: "com.tencent.xinWeChat", name: "微信"),
          "微信窗口都关了：⌥5 打开微信")
    check(st2.resolve(9, windows: re) == .empty, "空槽位")
    check(WeftSettings().slotModifier == .off && WeftSettings().sceneTrigger == .off && SlotModifier.controlOption.carbon == (KeyCombo.control | KeyCombo.option), "精简键位：数字槽位、场景切换器默认不占键")
    var lean = WeftSettings(); lean.slotModifier = .option; lean.sceneTrigger = .doubleTap(.leftControl); lean.shelfTrigger = .doubleTap(.leftOption)
    lean.simplifyKeys()
    check(lean.slotModifier == .off && lean.sceneTrigger == .off && lean.hubTrigger == .off && lean.shelfTrigger == .doubleTap(.leftOption) && !lean.shelfHandle, "换成精简键位：侧栏的键留着，边缘小把手默认关闭")
    let old = try! JSONDecoder().decode(WeftSettings.self, from: Data(#"{"slotModifier":"option","sceneTrigger":{"doubleTap":{"_0":"rightOption"}}}"#.utf8))
    check(old.slotModifier == .option && old.sceneTrigger == .doubleTap(.rightOption), "老设置里的键位原样保留")
}

// MARK: - AI 排布解析 / 设置

let parsed = Arranger.parse([
    ["name": "专注写代码", "summary": "x", "scenes": [["display": 0, "layout": "triple", "window_ids": [31, 999, 11, 12, 13]],
                                                 ["display": 0, "layout": "focus", "window_ids": [21]],
                                                 ["display": 1, "layout": "main-stack", "ratio": 0.9, "window_ids": [41]]]],
    ["name": "坏方案", "scenes": [["display": 7, "layout": "split", "window_ids": [31]]]],
], valid: [11, 12, 13, 21, 31, 41], displayCount: 2)
check(parsed.count == 1 && parsed[0].scenes.count == 2, "AI 方案：丢掉重复屏幕 / 不存在的屏幕")
check(parsed[0].scenes[0].windowIDs == [31, 11, 12], "AI 方案：丢掉不存在的窗口、截断到版式容量")
check(parsed[0].scenes[1].spec.layout == .focus, "AI 方案：只有一个窗口的一主两辅退化成专注")

do {
    let displays: [[String: Any]] = [
        ["display": 1, "layout": "focus", "window_ids": [11, 12]],
        ["display": 0, "layout": "focus", "window_ids": [12]],
    ]
    let options = Arranger.parse([["name": "开发", "scenes": displays]], valid: [11, 12], displayCount: 2)
    check(options.first?.scenes.map(\.windowIDs) == [[11], [12]], "上屏 focus 只占用 11，溢出的 12 仍可放在下屏")
    let bad: [[String: Any]] = [
        ["display": true, "layout": "focus", "window_ids": [11]],
        ["layout": "focus", "window_ids": [12]],
        ["display": 0, "layout": "unknown", "window_ids": [12]],
        ["display": 2, "layout": "split", "window_ids": [12]],
        ["display": 0, "layout": "quad", "window_ids": [-1, 4294967296, 11.0, true, 99] as [Any]],
    ]
    check(Arranger.parse([["name": "无效", "scenes": bad]], valid: [1, 11, 12], displayCount: 2).isEmpty &&
          Organizer.parse([["name": "无效", "displays": bad]], valid: [1, 11, 12], displayCount: 2).isEmpty,
          "排布与场景共用严格校验，不会默认回落到首屏或专注版式")
    let proposals = Organizer.parse([["name": "开发", "displays": displays]], valid: [11, 12], displayCount: 2)
    let partial = displays + [["display": 2, "layout": "focus", "window_ids": [21]]]
    check(Organizer.parse([["name": "部分屏幕无效", "displays": partial]], valid: [11, 12, 21], displayCount: 2).isEmpty,
          "提案含无效屏幕时禁止只保存剩余部分")
    let windows = sampleWindows(both)
    let snapshot = AIWindowSnapshot(profile: both, windows: windows)
    var old = WorkContext(name: "开发", emoji: "🧵", color: 3, members: [ContextResolver.member(windows[0])])
    old.members[0].setRule(keyword: "GitHub", appOnly: false)
    old.plan = [ScenePlacement(displayUUID: laptop.uuid, displayIndex: 0, spec: StageSpec(.focus), members: old.members)]
    old.plan?[0].stacks = [[ContextResolver.member(windows[1])]]
    var blank = WorkContext(name: "模板", emoji: "📄", color: 4, members: [])
    blank.plan = [ScenePlacement(displayUUID: laptop.uuid, displayIndex: 0, spec: StageSpec(.split), members: [])]
    let combo = SceneCombo(name: "开发", emoji: "🗂", parts: [.init(sceneID: old.id, displayUUID: laptop.uuid, displayIndex: 0),
                                                          .init(sceneID: blank.id, displayUUID: external.uuid, displayIndex: 1)])
    let delta = snapshot.additions(proposals, live: snapshot, contexts: [old, blank], combos: [combo])
    check(delta?.contexts.count == 2 && delta?.combos.count == 1 &&
          delta?.contexts.allSatisfy { $0.id != old.id && $0.id != blank.id && $0.name != old.name && !$0.members.isEmpty } == true &&
          delta?.combos.first?.name != combo.name && delta?.combos.first?.id != combo.id, "跨屏同名提案只生成新的场景及组合")
    var db = ContextDB()
    db.contexts = [old, blank] + (delta?.contexts ?? [])
    db.sceneOrder = SceneOrder(db.contexts, ids: [blank.id, old.id]).ids
    check(db.sceneOrder == [blank.id, old.id] + (delta?.contexts.map(\.id) ?? []), "AI 新增场景只在展示序列尾部追加，保留旧模板和叠层的序位")
    db.combos = [combo] + (delta?.combos ?? [])
    let library = Store(dir: tmp.appendingPathComponent("ai-scenes"))
    check(library.save(db, "contexts.json") && library.load(ContextDB.self, "contexts.json")?.contexts.prefix(2) == [old, blank]
          && library.load(ContextDB.self, "contexts.json")?.combos?.first == combo, "保存重读后手工规则、叠层、空模板和旧组合均原样保留")
    func rejected(_ profile: DisplayProfile, _ live: [WindowInfo]) -> Bool {
        snapshot.additions(proposals, live: AIWindowSnapshot(profile: profile, windows: live), contexts: [], combos: []) == nil
    }
    var replacement = windows
    replacement[0].pid += 1
    check(rejected(solo, windows) && rejected(DisplayProfile(displays: [external, laptop]), windows)
          && rejected(both, replacement) && rejected(both, []) &&
          snapshot.additions([], live: snapshot, contexts: [], combos: []) == nil, "屏幕拔插、顺序变化、ID 复用、成员丢失或空提案均拒绝保存")

    let f = FakeWindows(windows, both)
    let stash = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("ai-stage")))
    let stage = StageManager(actions: f, stash: stash)
    let applied = stage.applySlots([(external.uuid, StageSpec(.focus), [11], [:]),
                                    (laptop.uuid, StageSpec(.focus), [999], [:])], requireAll: true)
    check(applied.isEmpty && f.log.isEmpty && !stage.isActive, "试摆前一扇窗口消失时不提交另一半")
    f.failFrame.insert(11)
    check(!stash.stash(windows[0]) && !stash.isStashed(11), "停靠写入失败时不产生虚假成功记录")
}

do {
    let chatIDs: Set<String> = ["com.alibaba.DingTalkMac", "com.tencent.WeWorkMac", "com.bytedance.lark.Feishu",
                                "com.electron.lark", "com.tencent.xinWeChat", "ru.keepcoder.Telegram",
                                "com.tinyspeck.slackmacgap", "com.hnc.Discord"]
    let oldConfig = Data(#"{"provider":"custom","baseURL":"https://example.org/v1","model":"m","redactTitlesFor":["local.added"]}"#.utf8)
    let original = try! JSONDecoder().decode(AIConfig.self, from: oldConfig)
    var draft = original.draft(for: .custom)
    draft.baseURL = "https://EXAMPLE.org:443/v1///"
    draft.model = "new-model"
    draft.apiKey = "offline-fake-key"
    let data = try! JSONEncoder().encode(draft)
    let reloaded = try! JSONDecoder().decode(AIConfig.self, from: data)
    check(chatIDs.isSubset(of: Set(AIConfig.defaultRedact)) && chatIDs.isSubset(of: Set(original.redactTitlesFor)),
          "默认名单及旧配置补齐钉钉、企业微信、飞书、微信、Telegram、Slack 和 Discord")
    check(reloaded.redactTitlesFor == original.redactTitlesFor && reloaded.redactTitlesFor.contains("local.added")
          && !String(decoding: data, as: UTF8.self).contains("offline-fake-key"), "端点草稿保存后保留用户增补的脱敏名单，JSON 不存密钥")
    let privateWindows = chatIDs.enumerated().map { i, bundle in
        win(UInt32(i + 1), "Chat", bundle, "private-message", laptop.visible, solo)
    }
    check(!WindowAgent(config: draft, actions: FakeWindows(privateWindows, solo)).snapshotJSON().contains("private-message"),
          "实际发送的窗口快照不包含沟通软件标题")
    let account = draft.keyAccount
    check(account != nil && original.keyAccount == account && draft.normalizedBaseURL == "https://example.org/v1",
          "协议、主机、默认端口和尾斜杠归一化")
    let fakeRead: (String) -> String? = { $0 == account || $0 == "custom" ? "old-key" : nil }
    check(draft.savedKey(read: fakeRead) == "old-key", "旧端点可以读取本端点密钥")
    draft.baseURL = "https://example.org/V1"
    check(draft.apiKey == nil && draft.keyAccount != account && draft.savedKey(read: fakeRead) == nil && !draft.isConfigured,
          "换路径清除草稿密钥，不能读取其他端点或未关联地址的旧 custom 密钥")
    draft.apiKey = "other-key"
    draft.baseURL = "https://elsewhere.invalid/v1"
    check(draft.apiKey == nil && draft.savedKey(read: fakeRead) == nil, "更换主机不串用密钥")
    draft.apiKey = "another-key"
    draft.provider = "magpie"
    check(draft.apiKey == nil, "更换服务商清空旧密钥")
    draft.baseURL = "http://example.org/v1"
    check(!draft.isConfigured && AIConfig(provider: "magpie", baseURL: AIConfig.magpieBaseURL, model: "m").isConfigured,
          "远程明文地址不可用，本机回环预设可用")
    let missing = Data(#"{"choices":[{"message":{"tool_calls":[{"id":"c","function":{"name":"list_windows"}}]}}]}"#.utf8)
    let valid = Data(#"{"choices":[{"message":{"tool_calls":[{"id":"c","function":{"name":"list_windows","arguments":"{}"}}]}}]}"#.utf8)
    check((try? ChatClient.parseReply(missing)) == nil && (try? ChatClient.parseReply(valid))?.toolCalls.count == 1,
          "缺失 arguments 报错，显式空对象仍可用于无参数工具")
    do {
        _ = try ChatClient.parseReply(Data(#"{"error":"private-response"}"#.utf8))
        check(false, "畸形消息不能成功解析")
    } catch {
        check(!AIError.message(error).contains("private-response") && AIError.http(401).description.contains("401"),
              "界面错误不显示原始响应，HTTP 保留状态码")
    }
}

// 手控请求完成顺序。模拟服务端不理会取消，仍将上一代回复送回来。
MainActor.assumeIsolated {
    let request = AIRequest()
    var pending: CheckedContinuation<Int, Never>?
    var replies: [Int] = []
    var finished = 0
    func pump(until ready: () -> Bool) {
        let limit = Date().addingTimeInterval(2)
        while !ready() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    }
    @MainActor func startDelayed() {
        request.run({
            let value = await withCheckedContinuation { pending = $0 }
            finished += 1
            return value
        }) { if let value = try? $0.get() { replies.append(value) } }
        pump { pending != nil }
    }
    startDelayed()
    request.run({ 2 }) { if let value = try? $0.get() { replies.append(value) } }
    pump { !replies.isEmpty }
    pending?.resume(returning: 1)
    pending = nil
    pump { finished == 1 }
    check(finished == 1 && replies == [2], "重发后即使旧请求更晚完成也只能展示最新一轮")
    startDelayed()
    request.cancel()
    pending?.resume(returning: 3)
    pending = nil
    pump { finished == 2 }
    check(finished == 2 && replies == [2], "关闭面板或更换配置后，已取消请求不再更新界面")
}

let legacyAI = try! JSONDecoder().decode(AIConfig.self, from: Data(#"{"source":"magpie","baseURL":"http://127.0.0.1:3425/v1","model":"x"}"#.utf8))
check(!legacyAI.isConfigured, "旧版自动导入的 Magpie 配置视为未配置，让用户自己选")
let st0 = try! JSONDecoder().decode(WeftSettings.self, from: Data("{}".utf8))
check(st0.hubTrigger == .off && st0.stageTrigger == .doubleTap(.rightCommand) && st0.quickSwitch == .combo(.optionTab) && !st0.setupDone, "设置默认值")
var st1 = WeftSettings(); st1.stageTrigger = .combo(KeyCombo(keyCode: 49, modifiers: KeyCombo.control | KeyCombo.option, display: "⌃⌥ Space"))
let st2 = try! JSONDecoder().decode(WeftSettings.self, from: JSONEncoder().encode(st1))
check(st2 == st1, "设置读写一致")
st1.stageTrigger = .doubleTap(.rightOption); st1.hubTrigger = .doubleTap(.rightOption)
check(st1.conflicts().count == 1, "检测到两个功能用了同一个触发方式")

// MARK: 使用记录：锁屏 / 人不在不计时；常用 App 跟着最近的习惯变
do {
    let hs = Store(dir: FileManager.default.temporaryDirectory.appendingPathComponent("weft-habit2-\(UUID().uuidString)"))
    let ht = HabitTracker(store: hs)
    func win(_ id: UInt32, _ b: String, _ n: String) -> WindowInfo {
        var w = hw[0]; w.id = id; w.bundleID = b; w.appName = n; w.title = n; return w
    }
    let a = win(901, "app.a", "甲"), b = win(902, "app.b", "乙"), lock = win(903, "com.apple.loginwindow", "loginwindow")
    var t = Date(timeIntervalSince1970: 1_800_000_000)
    ht.observe(focused: a, now: t); t += 600
    ht.observe(focused: lock, now: t); t += 8 * 3600          // 锁屏一晚上
    ht.observe(focused: a, now: t); t += 300
    ht.observe(focused: nil, now: t, away: true); t += 3600   // 人走开一小时
    ht.observe(focused: a, now: t); t += 100
    ht.observe(focused: b, now: t)
    let secA = ht.db.windows.values.first { $0.bundleID == "app.a" }?.focusSeconds ?? 0
    check(abs(secA - 1000) < 1 && !ht.db.windows.values.contains { $0.bundleID == "com.apple.loginwindow" }, "锁屏和人不在的时间不算使用时间 \(secA)")
    ht.maxGap = 30
    for _ in 0..<3 { t += 25; ht.observe(focused: b, now: t) }
    t += 7200; ht.observe(focused: b, now: t)                 // 睡眠了两小时才又被叫到
    t += 25; ht.observe(focused: a, now: t)
    ht.maxGap = nil
    let secB = ht.db.windows.values.first { $0.bundleID == "app.b" }?.focusSeconds ?? 0
    check(abs(secB - 100) < 1, "中间断了很久（睡眠）不算进去 \(secB)")
    check(ht.topApps(3, now: t).map(\.bundleID) == ["app.a", "app.b"], "常用 App：用得多的排前面")
    // 三周以后甲不怎么用了，乙天天用：排名换过来
    ht.observe(focused: nil, now: t, away: true)
    t += 21 * 86400
    ht.observe(focused: b, now: t); t += 400; ht.observe(focused: a, now: t); t += 10; ht.observe(focused: b, now: t)
    check(ht.topApps(3, now: t).first?.bundleID == "app.b", "常用 App 跟着最近的习惯变 \(ht.topApps(3, now: t).map { "\($0.bundleID) \(Int($0.score))" })")
    check(ht.topApps(3, now: t, exclude: ["app.b"]).first?.bundleID == "app.a", "常用 App 可以排除随手窗口")
}

// MARK: 场景归屏：位置按笔记本 / 扩展屏从左到右，不认具体哪台显示器
do {
    check(both.roleMap == ["laptop": "LAPTOP", "ext1": "DELL"], "笔记本 + 一块外接屏的位置")
    check(solo.roleMap == ["laptop": "LAPTOP"], "只有笔记本")
    let home = DisplayInfo(id: 9, uuid: "HOME-LG", name: "LG", frame: CGRect(x: 1512, y: 0, width: 3840, height: 2160),
                           visible: CGRect(x: 1512, y: 25, width: 3840, height: 2135), isMain: false, isBuiltin: false)
    check(DisplayProfile(displays: [laptop, home]).role(of: "HOME-LG") == "ext1", "换了一台外接屏也还是扩展屏1")
    let left = DisplayInfo(id: 10, uuid: "LEFT", name: "左", frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                           visible: CGRect(x: -1920, y: 25, width: 1920, height: 1055), isMain: false, isBuiltin: false)
    let three = DisplayProfile(displays: [laptop, external, left])
    check(three.role(of: "LEFT") == "ext1" && three.role(of: "DELL") == "ext2", "两块外接屏按从左到右排号")
    check(DisplayProfile(displays: [external]).roleMap == ["ext1": "DELL"], "合盖只接外接屏：没有笔记本")
    check(DisplayProfile.roleName("ext2") == "扩展屏2" && DisplayProfile.roleName("laptop") == "笔记本", "位置的名字")
    var c = WorkContext(name: "x", emoji: "🎬", color: 0, members: [])
    c.home = "ext1"
    let back = try? JSONDecoder().decode(WorkContext.self, from: JSONEncoder().encode(c))
    check(back?.home == "ext1", "场景所属的屏能存能读")
    let old = try? JSONDecoder().decode(WorkContext.self, from: Data(#"{"id":"a","name":"n","emoji":"e","color":0,"members":[],"layouts":{}}"#.utf8))
    check(old != nil && old?.home == nil, "老数据没有归屏字段也能读")
}


do {
    // 随手窗口 / 绑定
    let oldSettings = try? JSONDecoder().decode(WeftSettings.self, from: Data(#"{"setupDone":true}"#.utf8))
    check(oldSettings?.floatingApps == [], "老设置没有随手窗口字段也能读")
    var st = WeftSettings(); st.floatingApps = ["com.apple.finder"]
    check((try? JSONDecoder().decode(WeftSettings.self, from: JSONEncoder().encode(st)))?.floatingApps == ["com.apple.finder"], "随手窗口能存能读")
    let oldCombo = try? JSONDecoder().decode(SceneCombo.self, from: Data(#"{"id":"c","name":"n","emoji":"e","parts":[]}"#.utf8))
    check(oldCombo != nil && oldCombo?.isLinked == false, "老组合默认不联动")
    let lc = SceneCombo(name: "a+b", emoji: "🔗", parts: [], linked: true)
    check((try? JSONDecoder().decode(SceneCombo.self, from: JSONEncoder().encode(lc)))?.isLinked == true, "绑定能存能读")
    let f5 = FakeWindows(sampleWindows(both), both)
    let sm = legacyStage(actions: f5, stash: StashManager(actions: f5, store: Store(dir: tmp.appendingPathComponent("float"))))
    let w0 = f5.wins.first { $0.frame.width >= 400 && $0.frame.height >= 300 }!
    check(sm.stageable(w0), "普通窗口能上台")
    sm.floatingApps = [w0.bundleID]
    check(!sm.stageable(w0), "随手 App 的窗口不上台（原样浮着）")
}

// 附属窗口：台上 App 自己弹出来的看图 / 预览窗口浮着，不进格子、不被藏、不问
do {
    let f = FakeWindows(sampleWindows(solo), solo)
    let sm = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("companion")))
    let st = legacyStage(actions: f, stash: sm); st.verifyDelay = 0; st.promoteDelay = 0; st.settleDelay = 0
    st.enter(focused: 13)
    st.reconcile()
    check(!st.companions.contains(21), "原来就开着的窗口不算附属窗口")
    // Chrome 在台上，它弹出一个新窗口（看图）
    f.wins.append(win(14, "Google Chrome", "com.google.Chrome", "图片预览", CGRect(x: 200, y: 200, width: 800, height: 600), solo, z: 0))
    check(st.focusChanged(14) == .ignored, "台上 App 弹出来的新窗口不上台、不问")
    check(st.companions.contains(14), "记成附属窗口")
    st.reconcile()
    check(!sm.isStashed(14) && !st.isOnStage(14), "附属窗口浮着，不被藏")
    // 别的 App 新开的窗口照旧
    f.wins.append(win(51, "备忘录", "com.apple.Notes", "新备忘录", CGRect(x: 300, y: 300, width: 800, height: 600), solo, z: 0))
    check(st.companionParent(of: f.wins.last!, live: f.wins) == nil, "别的 App 的新窗口不算附属")
    // 场景成员不算附属
    st.isSceneMember = { $0.id == 15 }
    f.wins.append(win(15, "Google Chrome", "com.google.Chrome", "Gmail", CGRect(x: 300, y: 300, width: 800, height: 600), solo, z: 0))
    check(st.companionParent(of: f.wins.last!, live: f.wins) == nil, "场景里的窗口不算附属")
    st.isSceneMember = nil
    // 主动放进舞台：不再是附属
    _ = st.present(f.wins.first { $0.id == 14 }!)
    check(!st.companions.contains(14) && st.isOnStage(14), "放进舞台后不再是附属窗口")
    // App 下台：附属窗口跟着退到后台
    f.wins.append(win(16, "Google Chrome", "com.google.Chrome", "另一张图", CGRect(x: 200, y: 200, width: 700, height: 500), solo, z: 0))
    st.reconcile()
    check(st.companions.contains(16), "新弹出的看图窗口浮着")
    st.applySlots([("LAPTOP", StageSpec(.focus), [21])])
    st.reconcile()
    check(!st.isOnStage(13) && !st.isOnStage(14), "Chrome 下台了")
    check(sm.isStashed(16) && !st.companions.contains(16), "App 下台后附属窗口跟着退到后台")
}

// MARK: - 拖去另一块屏：原来那块屏收紧、通知场景层；空桌面
do {
    let f9 = FakeWindows(sampleWindows(both), both)
    let sm9 = StashManager(actions: f9, store: Store(dir: tmp.appendingPathComponent("stage9move")))
    let st9 = legacyStage(actions: f9, stash: sm9); st9.verifyDelay = 0; st9.promoteDelay = 0; st9.settleDelay = 0
    let w = { (id: UInt32) in f9.wins.first { $0.id == id }! }
    st9.applySlots([("LAPTOP", StageSpec(.split), [41, 21]), ("DELL", StageSpec(.focus), [11])])
    var moved: [(UInt32, String)] = []
    st9.onMovedAway = { id, from in moved.append((id, from)) }
    let p = st9.slotFrames("DELL")[0].center
    if let pl = st9.planInsert(41, display: "DELL", at: p) {
        check(st9.insert(w(41), plan: pl), "拖去另一块屏：插进去")
        let lap = st9.stages["LAPTOP"]!
        check(lap.spec.layout == .focus && lap.slots == [21] && lap.emptySlots.isEmpty, "原来那块屏少了一个：左右收紧成专注，不留空格子 \(lap)")
        check(moved.count == 1 && moved[0].0 == 41 && moved[0].1 == "LAPTOP", "通知场景层：41 从笔记本被拖走了 \(moved)")
        check(w(21).frame == st9.slotFrames("LAPTOP")[0], "剩下的窗口铺满")
    } else { check(false, "拖去另一块屏：应该能插入") }
    // 最后一个也拖走：整块屏空了，舞台留着一个空格子（界面层再决定摆回哪个场景）
    if let pl = st9.planInsert(21, display: "DELL", at: st9.slotFrames("DELL")[0].center) {
        st9.insert(w(21), plan: pl)
        check(st9.stages["LAPTOP"]?.windows.isEmpty == true && moved.count == 2, "最后一个也拖走：这块屏空了 \(String(describing: st9.stages["LAPTOP"]))")
    }
    // 同一块屏里换位、叠放：不算拖走
    moved = []
    let d = st9.stages["DELL"]!
    if let a = d.slots[0] { st9.stackOnto(w(a), display: "DELL", slot: 1) }
    check(moved.isEmpty, "同一块屏里叠：不算拖走")
    // 故意留着空格子的版式：拖走一个不收紧
    // 41、21 仍在外接屏上。重置这两块屏时明确让两屏一起参与。
    st9.applySlots([("LAPTOP", StageSpec(.triple), [41, nil, 21]), ("DELL", StageSpec(.focus), [11])])
    if let pl = st9.planInsert(41, display: "DELL", at: st9.slotFrames("DELL")[0].center) {
        st9.insert(w(41), plan: pl)
        check(st9.stages["LAPTOP"]?.spec.layout == .triple, "原来就有空格子的版式：拖走一个不动版式")
    }
    // 空桌面
    st9.clearAll(display: "DELL")
    let e = st9.stages["DELL"]!
    check(e.windows.isEmpty && e.spec.layout == .focus && e.slots.count == 1 && !st9.isOnStage(11) && sm9.isStashed(11), "空桌面：台上的都退到后台，留一个空格子 \(e)")
    check(st9.present(w(12), on: "DELL", slot: 0) && st9.stages["DELL"]?.slots == [12], "空桌面里放进第一个窗口")
}

// MARK: - 一起认窗口：重启后、标题变了也认得出
do {
    let M = { (b: String, t: String, id: UInt32?) in WorkContext.Member(bundleID: b, title: t, lastWindowID: id) }
    // 重启后：窗口编号全换了，Claude 的标题也换成了另一个对话
    let live = [win(501, "Claude", "com.anthropic.claudefordesktop", "Mac 窗口管理工具讨论", CGRect(x: 0, y: 0, width: 900, height: 700), solo, z: 0),
                win(502, "Codex", "com.openai.codex", "接口重构", CGRect(x: 0, y: 0, width: 900, height: 700), solo, z: 1),
                win(503, "Google Chrome", "com.google.Chrome", "GitHub", CGRect(x: 0, y: 0, width: 900, height: 700), solo, z: 2),
                win(504, "Google Chrome", "com.google.Chrome", "日历", CGRect(x: 0, y: 0, width: 900, height: 700), solo, z: 3)]
    let groups = [[M("com.openai.codex", "旧的对话名", 77), M("com.anthropic.claudefordesktop", "另一个旧对话", 78)],   // 叠着的 Codex + Claude
                  [M("com.tencent.xinWeChat", "微信", 79), M("com.anthropic.claudefordesktop", "又一个对话", 80)],     // 回消息：微信没开
                  [M("com.google.Chrome", "日历", 81)],
                  [M("com.google.Chrome", "某个早就关了的标签页", 82)]]
    let r = ContextResolver.resolveAll(groups, in: live)
    check(r.windows[0] == [502, 501] && r.strong[0] == [false, false], "重启后标题都变了：按 App 认回来 \(r.windows[0])")
    check(r.windows[1] == [nil, 501], "只开着一个窗口的 App（Claude）放在两个场景里：两个都认它；没开的微信留空 \(r.windows[1])")
    check(r.windows[2] == [504] && r.strong[2] == [true], "标题对得上的认得准")
    check(r.windows[3] == [503], "Chrome 有好几个窗口：没认出来的从「谁都没认走」的里面领，不抢「日历」\(r.windows[3])")
    let r2 = ContextResolver.resolveAll([[M("com.google.Chrome", "x", 999)], [M("com.google.Chrome", "y", nil)], [M("com.google.Chrome", "z", nil)]],
                                        in: Array(live.suffix(2)))
    check(Set(r2.windows.compactMap { $0[0] }.prefix(2)).count == 2, "几个场景领同一个 App 的窗口：尽量分到不同的窗口 \(r2.windows)")
    let r3 = ContextResolver.resolveAll([[M("com.openai.codex", "", nil)]], in: live)
    check(r3.windows[0] == [502], "按 App 加进场景的（没有标题）：开着就认它")
}

// MARK: - 叠放
do {
    let f8 = FakeWindows(sampleWindows(solo), solo)
    let sm8 = StashManager(actions: f8, store: Store(dir: tmp.appendingPathComponent("stage8stack")))
    let st8 = legacyStage(actions: f8, stash: sm8); st8.verifyDelay = 0; st8.promoteDelay = 0; st8.settleDelay = 0
    st8.enter(focused: 13)
    let u = "LAPTOP"
    st8.setSpec(StageSpec(.focus), display: u)
    let w = { (id: UInt32) in f8.wins.first { $0.id == id }! }
    check(st8.stackOnto(w(31), display: u, slot: 0), "叠上去")
    var s8 = st8.stages[u]!
    check(s8.slots[0] == 31 && s8.stacks[31] == [13] && st8.isOnStage(13) && !sm8.isStashed(13), "新的在最上面，原来的压下去、不藏 \(s8)")
    let base = st8.slotFrames(u)[0]
    let f13 = w(13).frame, f31 = w(31).frame
    check(f31.minX - f13.minX == StageManager.stackStep && f31.minY - f13.minY == StageManager.stackStep && f31.width == f13.width,
          "错开一层：下面的露出左边和上边 \(f13) \(f31)")
    check(base == f31, "最上面那个就是格子的位置")
    st8.reconcile()
    check(!sm8.isStashed(13), "对账不会把压在下面的藏起来")
    st8.stackOnto(w(41), display: u, slot: 0)
    check(st8.stages[u]!.stacks[41] == [13, 31], "再叠一个：三层 \(st8.stages[u]!.stacks)")
    check(st8.focusChanged(13) == .promoted && st8.stages[u]!.slots[0] == 13 && st8.stages[u]!.stacks[13] == [31, 41],
          "点了最底下露出来的边：它翻到最上面，原来最上面的压到它下面一层 \(st8.stages[u]!.stacks)")
    // 关掉最上面那个：下面那层顶上来
    f8.wins.removeAll { $0.id == 13 }
    st8.reconcile()
    s8 = st8.stages[u]!
    check(s8.slots[0] == 41 && s8.stacks[41] == [31], "关掉最上面的：下面那层顶上来 \(s8)")
    // 换成左右：整摞跟着最上面的窗口
    st8.setSpec(StageSpec(.split), display: u, fill: [w(21)])
    s8 = st8.stages[u]!
    check(s8.slots[0] == 41 && s8.stacks[41] == [31] && s8.slots[1] == 21, "换版式：一摞还在 \(s8)")
    st8.swap(display: u, 0, 1)
    check(st8.stages[u]!.slots[1] == 41 && st8.stages[u]!.stacks[41] == [31], "换位：整摞跟着走")
    // 压在下面的被请走
    st8.dismiss(31)
    check(st8.stages[u]!.stacks.isEmpty && sm8.isStashed(31), "请走压在下面的：退到后台")
    // 最多 5 个：再多就把最底下的退到后台
    st8.setSpec(StageSpec(.focus), display: u)
    let top0 = st8.stages[u]!.slots[0]!
    for id: UInt32 in [11, 12, 21, 31, 41] where id != top0 { _ = st8.stackOnto(w(id), display: u, slot: 0) }
    s8 = st8.stages[u]!
    check(s8.allWindows.count == DisplayStage.maxStack && (s8.stacks[s8.slots[0]!]?.count ?? 0) == DisplayStage.maxStack - 1, "一摞最多 5 个 \(s8)")
    // 换场景时带着叠放
    st8.applySlots([(display: u, spec: StageSpec(.split), slots: [11, 21], stacks: [11: [12]])])
    s8 = st8.stages[u]!
    check(s8.slots == [11, 21] && s8.stacks[11] == [12] && !sm8.isStashed(12), "场景记住的叠放摆出来 \(s8)")
    st8.letGo(11)
    check(st8.stages[u]?.slots == [12, 21] && st8.stages[u]?.stacks.isEmpty == true && !sm8.isStashed(11),
          "手动释放随手窗口后，栈底成员接替原格，另一格不变")
    // 太小的格子不让叠
    st8.setSpec(StageSpec(.quad), display: u, fill: [w(31), w(41)])
    check(!st8.canStack(display: u, slot: 0) || st8.slotFrames(u)[0].width >= 640, "格子太小不让叠")
    st8.exit()
}

// MARK: - v1 新架构：原生隐藏 + 显式工作区（Opt-in）+ 声明式规则 + 关键 Bug 回归

do {
    // 1. HybridFocus 默认行为：零角落藏窗、多屏安全原生隐藏、随手 App 不隐藏、退出时全恢复
    let f = FakeWindows(sampleWindows(both), both)
    let sm = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("v1-hybrid")))
    let st = StageManager(actions: f, stash: sm)
    st.verifyDelay = 0; st.promoteDelay = 0; st.settleDelay = 0
    st.floatingApps = ["com.electron.lark"]
    check(st.hideStrategy == .hybridFocus && !st.freeFloatUnassigned && !st.autoSnapBack, "v1 默认策略：hybridFocus + 干净聚焦 + 不强制吸回")
    // DELL 放 Chrome(11)，LAPTOP 放 iTerm(31)
    st.applySlots([(display: "DELL", spec: StageSpec(.full), slots: [11], stacks: [:]),
                   (display: "LAPTOP", spec: StageSpec(.focus), slots: [31], stacks: [:])])
    check(sm.entries.isEmpty, "hybridFocus 下绝不把窗口塞进屏幕角落 stash \(sm.entries)")
    check(f.hiddenBundles.contains("com.tencent.xinWeChat"), "未上台的微信被原生隐藏")
    check(!f.hiddenBundles.contains("com.google.Chrome"), "Chrome 在外接屏上使用中，多屏安全：绝不隐藏 Chrome")
    check(!f.hiddenBundles.contains("com.electron.lark"), "随手 App（飞书）不被隐藏")
    // 动态临时悬浮（tempFloatingBundles）：这会儿要浮着、切场景不藏；取消后下次切场景乖乖收起
    st.tempFloatingBundles.insert("com.googlecode.iterm2")
    st.applySlots([(display: "LAPTOP", spec: StageSpec(.focus), slots: [21], stacks: [:])])
    check(!f.hiddenBundles.contains("com.tencent.xinWeChat"), "切回微信时自动 unhide")
    check(!f.hiddenBundles.contains("com.googlecode.iterm2"), "临时悬浮中的 iTerm 切场景时不隐藏")
    st.tempFloatingBundles.remove("com.googlecode.iterm2")
    st.applySlots([(display: "LAPTOP", spec: StageSpec(.focus), slots: [21], stacks: [:])])
    check(f.hiddenBundles.contains("com.googlecode.iterm2"), "取消临时悬浮后，切场景立刻原生隐藏")
    check(sm.entries.isEmpty, "切换工作区全程零角落藏窗")
    // 2. Opt-in 自由叠放开关：打开时切到未归类窗口不抢工作区；reconcile 绝不扫走临时打开的 App
    st.freeFloatUnassigned = true
    check(st.focusChanged(41) == .ignored && st.stages["LAPTOP"]?.slots == [21], "freeFloatUnassigned=true 时切到未归类窗口不抢当前工作区")
    st.freeFloatUnassigned = false
    f.hidden = f.hidden.filter { $0.bundleID != "com.googlecode.iterm2" }
    st.reconcile()
    check(!f.hiddenBundles.contains("com.googlecode.iterm2"), "reconcile 不会把用户临时打开的 App 重新扫走")
    // 3. 尊重手拖（autoSnapBack = false）：轻轻挪偏不自动弹回；点归位才对齐
    let origTarget = st.slotFrames("LAPTOP")[0]
    let wi = f.wins.firstIndex { $0.id == 21 }!
    f.wins[wi].frame = origTarget.offsetBy(dx: 50, dy: 20)
    check(!st.settle(released: true) && f.wins[wi].frame != origTarget, "autoSnapBack=false 时挪歪不强制吸回")
    st.heal()
    check(f.wins[wi].frame == origTarget, "点击「归位」后窗口重新贴合格子")
    // 退出时恢复所有隐藏 App
    st.exit()
    check(f.hiddenBundles.isEmpty && st.hiddenApps.isEmpty, "退出工作区模式时恢复所有原生隐藏的 App")
}

do {
    // 4. RaiseOnly 策略：完全不隐藏任何 App，也不藏角落
    let f = FakeWindows(sampleWindows(both), both)
    let sm = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("v1-raise")))
    let st = StageManager(actions: f, stash: sm)
    st.hideStrategy = .raiseOnly; st.verifyDelay = 0
    st.applySlots([(display: "LAPTOP", spec: StageSpec(.focus), slots: [31], stacks: [:])])
    check(f.hiddenBundles.isEmpty && sm.entries.isEmpty, "raiseOnly 不隐藏 App 也不挪角落")
}

do {
    // 5. 声明式匹配规则（titleKeyword & matchAppOnly）：重启后窗口 ID 全变，依然强匹配
    let live = sampleWindows(both)
    let m1 = WorkContext.Member(bundleID: "com.google.Chrome", title: "旧标题", lastWindowID: 99999, titleKeyword: "财报")
    let m2 = WorkContext.Member(bundleID: "com.tencent.xinWeChat", title: "旧微信名", lastWindowID: 88888, matchAppOnly: true)
    let res = ContextResolver.resolveAll([[m1, m2]], in: live)
    check(res.windows[0] == [12, 21] && res.strong[0] == [true, true], "声明式规则跨重启稳定强匹配 \(res)")
}

do {
    // 6. 最小高度学习（企业微信等场景）：即使开启 autoSnapBack 也不无限吸回
    let f = FakeWindows(sampleWindows(solo), solo)
    let wi = f.wins.firstIndex { $0.id == 21 }!
    f.minHeight[21] = 1000
    let sm = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("v1-minh")))
    let st = legacyStage(actions: f, stash: sm)
    st.verifyDelay = 0; st.promoteDelay = 0; st.settleDelay = 0
    st.applySlots([(display: "LAPTOP", spec: StageSpec(.focus), slots: [21], stacks: [:])])
    let target = st.slotFrames("LAPTOP")[0]
    f.wins[wi].frame = CGRect(x: target.minX, y: target.minY, width: target.width, height: 1000)
    let t0 = Date().addingTimeInterval(5)
    _ = st.settle(released: false, now: t0)
    check(!st.settle(released: false, now: t0.addingTimeInterval(2)), "发现最小高度约束后不再强行吸回")
    check(st.learnedMinHeight[21] == 1000, "记住窗口最小高度")
}

do {
    // 7. 旧版 settings.json 自动迁移到 v1 默认（保留幕布设置），已迁移用户的自定义选择不被覆盖
    let oldJSON = #"{"setupDone":true,"stageCurtain":true,"stageAutoPromote":true}"#.data(using: .utf8)!
    let migrated = try! JSONDecoder().decode(WeftSettings.self, from: oldJSON)
    check(migrated.v1Migrated == true && migrated.hideStrategy == .hybridFocus && !migrated.freeFloatUnassigned && migrated.stageCurtain && !migrated.autoSnapBack,
          "旧版 settings.json 自动迁移至 v1 默认并保留幕布")
    let customJSON = #"{"setupDone":true,"v1Migrated":true,"hideStrategy":"raiseOnly","stageCurtain":false,"freeFloatUnassigned":true}"#.data(using: .utf8)!
    let custom = try! JSONDecoder().decode(WeftSettings.self, from: customJSON)
    check(custom.hideStrategy == .raiseOnly && !custom.stageCurtain && custom.freeFloatUnassigned, "已迁移用户的自定义配置保持不变")
}

do {
    // 8. Tangrid / Loop 风格随手排版（SnapZones）：边缘吸附、四角、按住 ⌃ 自由网格、快捷键比例循环
    let vis = laptop.visible   // (0, 33, 1512, 949)
    check(SnapZones.detectEdgeZone(point: CGPoint(x: 8, y: 450), in: vis) == .leftHalf, "贴左边缘 → 左半屏")
    check(SnapZones.detectEdgeZone(point: CGPoint(x: 1505, y: 450), in: vis) == .rightHalf, "贴右边缘 → 右半屏")
    check(SnapZones.detectEdgeZone(point: CGPoint(x: 750, y: 40), in: vis) == .full, "贴顶边缘 → 铺满")
    check(SnapZones.detectEdgeZone(point: CGPoint(x: 20, y: 50), in: vis) == .topLeft, "左上角 → 左上四分之一")
    check(SnapZones.detectEdgeZone(point: CGPoint(x: 1490, y: 960), in: vis) == .bottomRight, "右下角 → 右下四分之一")
    check(SnapZones.detectEdgeZone(point: CGPoint(x: 750, y: 450), in: vis) == nil, "屏幕正中不误触发边缘吸附")

    // 按住 ⌃ 自由网格：笔记本屏中部三区 + 宽屏三栏
    check(SnapZones.detectGridZone(point: CGPoint(x: 200, y: 500), in: vis) == .leftHalf, "⌃网格：笔记本左中 → 左半屏")
    check(SnapZones.detectGridZone(point: CGPoint(x: 756, y: 500), in: vis) == .focus, "⌃网格：笔记本正中 → 居中专注")
    check(SnapZones.detectGridZone(point: CGPoint(x: 756, y: 80), in: vis) == .full, "⌃网格：顶部条带 → 铺满")
    let wide = external.visible  // width 2560
    check(SnapZones.detectGridZone(point: CGPoint(x: wide.minX + 200, y: wide.midY), in: wide) == .leftThird, "⌃网格：宽屏最左 → 左三分之一")
    check(SnapZones.detectGridZone(point: CGPoint(x: wide.midX, y: wide.midY), in: wide) == .centerThird, "⌃网格：宽屏正中 → 中三分之一")

    // Loop 风格连按 ⌃⌥← 循环比例：50% → 60% → 40% → 33% → 67% → 50%
    let f50 = SnapZones.frame(for: .leftHalf, in: vis, gap: 10)
    let f60 = SnapZones.frame(for: .leftSixty, in: vis, gap: 10)
    let f40 = SnapZones.frame(for: .leftForty, in: vis, gap: 10)
    check(SnapZones.nextCycle(direction: .left, currentFrame: .zero, in: vis, gap: 10) == .leftHalf, "首次 ⌃⌥← → 左半屏 50%")
    check(SnapZones.nextCycle(direction: .left, currentFrame: f50, in: vis, gap: 10) == .leftSixty, "再按 ⌃⌥← → 左 60%")
    check(SnapZones.nextCycle(direction: .left, currentFrame: f60, in: vis, gap: 10) == .leftForty, "再按 ⌃⌥← → 左 40%")
    check(SnapZones.nextCycle(direction: .left, currentFrame: f40, in: vis, gap: 10) == .leftThird, "再按 ⌃⌥← → 左三分之一")
    let fFull = SnapZones.frame(for: .full, in: vis, gap: 10)
    check(SnapZones.nextCycle(direction: .toggleMaximize, currentFrame: fFull, in: vis, gap: 10) == .focus, "铺满时按 ⌃⌥↩ → 切回居中专注")

    // 9. 按场景自动适配背景氛围（CurtainLook.resolveAuto）+ 单场景专属背景序列化
    check(CurtainLook.resolveAuto(sceneName: "代码与终端", bundleIDs: ["com.mitchellh.ghostty"], focusedBundleID: nil) == .cyber, "代码场景自动适配赛博脉冲（敲字发光）")
    check(CurtainLook.resolveAuto(sceneName: "回消息· 微信", bundleIDs: ["com.tencent.xinWeChat"], focusedBundleID: nil) == .aura, "聊天场景自动适配流光呼吸")
    check(CurtainLook.resolveAuto(sceneName: "Chrome · AI相关", bundleIDs: ["com.google.Chrome"], focusedBundleID: nil) == .meteor, "浏览器/AI 场景自动适配星空流星雨")
    check(CurtainLook.resolveAuto(sceneName: "自定义", bundleIDs: ["com.unknown.app"], focusedBundleID: nil) == .stage, "其他场景默认适配极光剧场")
    var sc = WorkContext(name: "测试", emoji: "🎬", color: 0, members: [])
    sc.backdrop = .grid
    let scData = try! JSONEncoder().encode(sc)
    let scBack = try! JSONDecoder().decode(WorkContext.self, from: scData)
    check(scBack.backdrop == .grid, "单场景专属背景风格读写一致")

    // 10. hybridFocus 切换场景时，被替换下来的旧 App 必须在切换后被原生隐藏，不与新场景叠罗汉
    // 这里专测旧 App 应隐藏，移除未托管屏仍需可见的同包第二窗（该反例在 Batch 2 单测）。
    let hfW = sampleWindows(both).filter { $0.id != 12 }
    let hfFake = FakeWindows(hfW, both)
    let hfStage = StageManager(actions: hfFake, stash: StashManager(actions: hfFake, store: Store(dir: tmp.appendingPathComponent("v1-hf-switch"))))
    hfStage.hideStrategy = .hybridFocus; hfStage.verifyDelay = 0
    hfStage.applySlots([(display: laptop.uuid, spec: StageSpec(.full), slots: [hfW[0].id], stacks: [:])])
    let otherWin = hfW.first { $0.bundleID != hfW[0].bundleID && $0.displayUUID == laptop.uuid }!
    hfStage.applySlots([(display: laptop.uuid, spec: StageSpec(.focus), slots: [otherWin.id], stacks: [:])])
    check(hfFake.isAppHidden(bundleID: hfW[0].bundleID), "hybridFocus 切走后被替换下来的旧 App 必须原生隐藏")
    check(!hfFake.isAppHidden(bundleID: otherWin.bundleID), "新切上的场景 App 保持可见")
}

// MARK: - 场景数据保护

do {
    let dir = tmp.appendingPathComponent("context-protection")
    let store = Store(dir: dir)
    let name = "contexts.json", file = dir.appendingPathComponent(name)
    if case .missing = store.loadResult(ContextDB.self, name, protectOnFailure: true) {
        check(!store.isReadOnly(name), "首次运行没有场景库，允许创建")
    } else { check(false, "缺失的场景库必须和读取失败区分") }

    let json = #"{"contexts":[{"id":"a","name":"代码","emoji":"💻","color":1,"members":[],"layouts":{},"backdrop":"futureLook"},{"id":"b","name":"笔记","emoji":"📝","color":2,"members":[],"layouts":{},"backdrop":"grid"}],"pinned":[]}"#
    try Data(json.utf8).write(to: file)
    if case .loaded(let db) = store.loadResult(ContextDB.self, name, protectOnFailure: true) {
        check(db.contexts.map(\.id) == ["a", "b"] && db.contexts.map(\.backdrop) == [nil, .grid], "未知背景只降级当前场景，其余场景照常读取")
        check(!store.isReadOnly(name), "未知背景不会触发坏库保护")
    } else { check(false, "单个未知背景不能导致整库读取失败") }
    let settings = try JSONDecoder().decode(WeftSettings.self, from: Data(#"{"curtainLook":"futureLook","stageGap":17}"#.utf8))
    check(settings.curtainLook == WeftSettings().curtainLook && settings.stageGap == 17, "全局背景未知时只回退该项设置")

    let broken = Data(#"{"contexts":[{"id":"a","name":"不能丢"}"#.utf8)
    try broken.write(to: file)
    if case .failed(_, let backup) = store.loadResult(ContextDB.self, name, protectOnFailure: true) {
        check(store.isReadOnly(name), "损坏的场景库立即禁写")
        check(backup?.lastPathComponent.hasPrefix("contexts.corrupt-") == true && backup?.pathExtension == "json"
              && backup.flatMap { try? Data(contentsOf: $0) } == broken, "坏库备份逐字节保留原件")
    } else { check(false, "坏库不能当成首次运行") }
    var empty = ContextDB()
    empty.soloMigrated = true
    store.save(empty, name)
    check((try? Data(contentsOf: file)) == broken, "迁移保存不能覆盖损坏的原件")
    settings.save(store)
    check(WeftSettings.load(store).stageGap == 17, "场景库禁写不影响其他文件")
} catch { check(false, "场景库保护测试异常：\(error)") }

do {
    func scene(_ w: WindowInfo, auto: Bool) -> WorkContext {
        var c = WorkContext(id: String(w.id), name: w.appName, emoji: "🪟", color: 0, members: [ContextResolver.member(w)])
        c.autoSolo = auto
        c.plan = [ScenePlacement(displayUUID: external.uuid, displayIndex: 1, spec: StageSpec(.focus), members: c.members)]
        return c
    }
    let formal = scene(ws[0], auto: false), auto = scene(ws[1], auto: true)
    var seen = Set<String>()
    func expired(_ live: [WindowInfo], showing: Set<String> = [], hidden: Bool = false, recent: Bool = false) -> [String] {
        SceneBook.expiredAutoSolos([formal, auto], live: live, showing: showing, seen: &seen,
                                  usedAt: recent ? [auto.id: Date()] : [:], isHidden: { _ in hidden })
    }
    let others = ws.filter { $0.bundleID != ws[0].bundleID }
    check(expired(others).isEmpty, "重启后尚未见过的自动场景先保留")
    var sameTitle = ws[0]
    sameTitle.title = ws[1].title
    check(expired(others + [sameTitle]).isEmpty && seen.isEmpty && expired(others).isEmpty, "同 App 同标题的另一扇窗口不能让旧场景误入回收队列")
    check(expired(ws).isEmpty && seen == [auto.id], "正式和自动场景各有一个 Chrome 窗口，不按 App 去重")
    check(expired(others, showing: [auto.id]).isEmpty && expired(others, hidden: true).isEmpty, "正在显示或原生隐藏时不回收")
    check(expired([]).isEmpty && expired(others, recent: true).isEmpty, "窗口枚举失败或刚切过的自动场景不回收")
    let stillExists = SceneBook.expiredAutoSolos([auto], live: others, showing: [], seen: &seen, usedAt: [:],
                                                isHidden: { _ in false }, exists: { $0 == ws[1].id })
    check(stillExists.isEmpty, "AX 漏掉窗口但窗口服务器仍能找到时不回收")
    check(expired(others) == [auto.id], "退出后只将旧自动场景送往回收站")

    let members = formal.members + auto.members + [ContextResolver.member(others[0]), .init(bundleID: "", title: "")]
    func candidates(_ enabled: Bool, wake: Bool, dormant: Bool, inFlight: Set<String> = []) -> Set<String> {
        SceneBook.launchCandidates(members, autoLaunchMissing: enabled, wakeRequested: wake, dormant: dormant, inFlight: inFlight)
    }
    check(candidates(false, wake: false, dormant: false).isEmpty, "关闭自动打开后，混合场景不启动缺失 App")
    check(candidates(false, wake: true, dormant: false).isEmpty, "混合场景不允许借用休眠场景的唤醒权限")
    check(candidates(false, wake: false, dormant: true).isEmpty, "被动恢复休眠场景不启动 App")
    check(candidates(false, wake: true, dormant: true) == [ws[0].bundleID, others[0].bundleID], "明确唤醒休眠场景时，同一 App 只启动一次")
    check(candidates(true, wake: false, dormant: false, inFlight: [ws[0].bundleID]) == [others[0].bundleID], "开启自动打开也跳过在途启动请求")
}

// MARK: - 工作区切换、快捷分屏与交互边界

do {
    let f = FakeWindows(sampleWindows(both), both)
    let stash = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("scene-boundaries")))
    let st = StageManager(actions: f, stash: stash)
    let u = laptop.uuid
    st.verifyDelay = 0
    func w(_ id: UInt32) -> WindowInfo { f.wins.first { $0.id == id }! }
    st.applySlots([(u, StageSpec(.focus), [31], [:])], switchingScene: true)
    st.present(w(21), on: u)
    check(st.canUndo, "场景 A 内的编辑可以撤销")
    st.applySlots([(u, StageSpec(.split), [13, 41], [:]), (external.uuid, StageSpec(.full), [11], [:])], switchingScene: true)
    let b = st.stages
    check(!st.canUndo && !st.undo() && st.stages == b && st.stages[u]?.windows == [13, 41], "A → B → 撤销不会把 A 的窗口同步到 B")
    st.swap(display: u, 0, 1)
    check(st.undo() && st.stages == b && !st.undo(), "场景 B 仍能撤销自己的编辑，不能跨过切换边界")
    f.wins.removeAll { $0.id == 13 }
    st.reconcile()
    check(st.stages[u]?.windows == [41], "B 关窗不会从 A 的槽位历史补回窗口")
    let applied = st.applySlots([(u, StageSpec(.focus), [999], [:])], switchingScene: true)
    check(applied.isEmpty && st.stages[u]?.windows == [41], "落位前窗口消失时，不能将旧舞台认作新场景")
    st.setSpec(StageSpec(.full), display: u)
    check(st.canUndo && st.exit() && !st.canUndo, "退出舞台后清空历史")
    st.enter(focused: 21)
    check(!st.undo(), "重新进入舞台不会恢复上次会话的窗口")
}

do {
    let f = FakeWindows(sampleWindows(both), both)
    let st = StageManager(actions: f, stash: StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("safe-snap"))))
    st.verifyDelay = 0
    st.autoSnapBack = true
    let u = external.uuid
    func w(_ id: UInt32) -> WindowInfo { f.wins.first { $0.id == id }! }
    st.applySlots([(u, StageSpec(.triple), [11, 21, 31], [11: [12]])], switchingScene: true)
    st.toggleLock(display: u, slot: 2)
    let saved = st.stages[u], others = f.frames(of: [12, 21, 31])
    for zone: SnapZone in [.leftHalf, .rightHalf, .full, .focus, .centerThird] {
        check(!st.snap(w(11), to: zone, on: external) && st.stages[u] == saved && f.frames(of: [12, 21, 31]) == others,
              "三栏快捷贴合「\(zone.title)」只临时改变当前窗口，保留成员、堆叠和锁")
        check(w(11).frame == SnapZones.frame(for: zone, in: external.visible, gap: st.gap), "三栏临时贴合「\(zone.title)」几何正确")
        check(!st.settle(released: true, now: Date().addingTimeInterval(5)) && st.stages[u] == saved, "临时贴合「\(zone.title)」不会被点击误判为拖动换位")
    }
    check(!st.canUndo, "临时贴合不产生舞台编辑历史")
    let target = StageWheelTarget(display: u, slot: 2, revision: 7)
    check(target.stage(in: st.stages, revision: 7) == saved && target.stage(in: st.stages, revision: 8) == nil, "转轮只认开始时的舞台版本")
    check(StageWheelTarget(display: u, slot: -1, revision: 7).stage(in: st.stages, revision: 7) == nil, "转轮拒绝负下标")
    st.applySlots([(u, StageSpec(.quad), [11, 21, 31, 41], [11: [12]])], switchingScene: true)
    let quad = st.stages[u]
    check(!st.snap(w(41), to: .leftHalf, on: external) && st.stages[u] == quad, "四宫格没有锁也不能被半屏快捷键挤掉成员")
    st.applySlots([(u, StageSpec(.triple), [11, nil, 31], [:])], switchingScene: true)
    check(!st.snap(w(31), to: .rightHalf, on: external) && st.stages[u]?.slots == [11, nil, 31], "三栏只开了两窗也保留休眠成员的空位")
    st.applySlots([(u, StageSpec(.focus), [11], [11: [12]])], switchingScene: true)
    check(target.stage(in: st.stages, revision: 7) == nil && target.stage(in: [:], revision: 7) == nil, "转轮松键时格子已收缩或屏幕消失，安全取消")
    check(!st.present(w(21), on: u, slot: 2) && !st.present(w(21), on: u, slot: -1), "过期槽位不会误换当前格子")
    st.toggleLock(display: u, slot: 0)
    check(st.snap(w(11), to: .full, on: external) && st.stages[u]?.locked == [0] && st.stages[u]?.stacks == [11: [12]], "单格铺满保留原锁与整摞窗口")
    check(st.snap(w(21), to: .rightHalf, on: external) && st.stages[u]?.slots == [11, 21] && st.stages[u]?.locked == [0]
          && st.stages[u]?.stacks == [11: [12]], "兼容的左右分屏保留锁和堆叠")
    check(!st.snap(w(21), to: .leftHalf, on: external) && st.stages[u]?.slots == [11, 21], "快捷分屏不能挪走锁位里的窗口")
    st.promoteDelay = 60
    check(st.focusChanged(12) == .later && st.stages[u]?.slots.first == 11, "保护期点中栈底返回 later，留给下一轮判断")
}

do {
    let f = FakeWindows(sampleWindows(both), both)
    let stash = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("hybrid-refill")))
    let st = StageManager(actions: f, stash: stash)
    st.verifyDelay = 0
    let u = laptop.uuid, w = ws.first { $0.id == 21 }!
    st.applySlots([(u, StageSpec(.focus), [21], [:])], switchingScene: true)
    st.tempFloatingBundles.insert(w.bundleID)
    check(st.releaseTempSolo(w.id, showingScene: [u: "正式场景"]) == nil && st.stages[u]?.windows == [21], "临时悬浮不移除正式场景里的单窗成员")
    check(!st.stageable(w) && st.stageable(w, inSavedScene: true), "临时悬浮不阻止已保存场景认回原成员")
    check(st.releaseTempSolo(w.id, showingScene: [:]) == u && st.stages[u]?.windows.isEmpty == true, "临时独享屏悬浮时释放格子，允许回退原场景")
    st.tempFloatingBundles.removeAll()
    st.applySlots([(u, StageSpec(.split), [21, 13], [21: [31]]), (external.uuid, StageSpec(.focus), [11], [:])], switchingScene: true)
    st.clearAll(display: u)
    check(f.isAppHidden(bundleID: w.bundleID) && f.isAppHidden(bundleID: "com.googlecode.iterm2") && stash.entries.isEmpty, "原生隐藏模式清空桌面后隐藏台前与栈底旧窗")
    check(!f.isAppHidden(bundleID: ws[0].bundleID) && !st.undo(), "新桌面不隐藏另一屏仍在用的 App，也不能撤销到旧场景")
    st.present(w, on: u)
    st.present(ws.first { $0.id == 41 }!, on: u)
    check(f.isAppHidden(bundleID: w.bundleID) && !stash.isStashed(w.id), "被换下的窗口只有原生隐藏记录")
    f.wins.removeAll { $0.id == 41 }
    st.reconcile()
    check(st.stages[u]?.windows == [21] && !f.isAppHidden(bundleID: w.bundleID) && !st.hiddenApps.contains(w.bundleID), "关窗后按有效历史补回并取消原生隐藏")
    var logs: [String] = []
    st.log = { logs.append($0) }
    let popup = win(121, w.appName, w.bundleID, "私密标题", w.frame, both)
    check(st.adoptCompanion(popup, live: f.wins + [popup]) && !logs.isEmpty && !logs.joined().contains(popup.title), "附属弹窗日志不会记录原始标题")
    f.omitHidden = true
    st.present(ws.first { $0.id == 31 }!, on: u)
    check(!f.windows().contains { $0.id == 21 } && f.exists(21), "原生隐藏后 AX 可能漏掉仍然存在的窗口")
    f.wins.removeAll { $0.id == 31 }
    st.reconcile()
    check(st.stages[u]?.windows == [21] && !f.isAppHidden(bundleID: w.bundleID), "AX 没列出隐藏的窗口时也能按有效历史补回")
    st.present(ws.first { $0.id == 12 }!, on: u)
    f.wins.removeAll { $0.id == 12 || $0.id == 21 }
    st.reconcile()
    check(st.stages[u]?.windows.isEmpty == true, "隐藏后已关闭的旧窗口不补回")
}

// MARK: - Batch 2：单屏隔离、临时独享、异步唤醒、原生隐藏

func batchStage(_ f: FakeWindows, _ name: String, strategy: HideStrategy = .raiseOnly) -> StageManager {
    let stage = StageManager(actions: f, stash: StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent(name))))
    stage.verifyDelay = 0; stage.promoteDelay = 0; stage.settleDelay = 0
    stage.hideStrategy = strategy
    return stage
}

do {
    let topFrame = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
    let upper = DisplayInfo(id: 2, uuid: "UP", name: "上屏", frame: topFrame, visible: topFrame, isMain: false, isBuiltin: false)
    let p = DisplayProfile(displays: [laptop, upper]), u = laptop.uuid, v = upper.uuid
    let f = FakeWindows([
        win(1, "上屏", "upper", "", topFrame, p), win(2, "下屏", "old", "", laptop.visible, p),
        win(3, "微信", "wx", "主窗", laptop.visible, p),
        win(4, "微信", "wx", "上屏小窗", CGRect(x: 50, y: -500, width: 200, height: 100), p),
        win(5, "微信", "wx", "下屏小窗", CGRect(x: 50, y: 500, width: 200, height: 100), p),
        win(6, "上屏", "upper", "栈底", topFrame, p)
    ], p)
    f.spaces = [u: 1, v: 7]
    let st = batchStage(f, "isolated-displays")
    st.verifyDelay = 0.35
    st.applySlots([(v, StageSpec(.full), [1], [1: [6]]), (u, StageSpec(.focus), [2], [:])], switchingScene: true)
    let upperStage = st.stages[v], gen = st.layoutGeneration[v]
    f.spaces[v] = 8
    f.wins[0].frame.origin.x += 120
    let untouched = f.wins[0].frame
    f.log.removeAll()
    let applied = st.applySlots([(u, StageSpec(.full), [3], [:])], switchingScene: true)
    check(applied == [u] && st.awayDisplays() == [v] && st.stages[v] == upperStage && st.layoutGeneration[v] == gen,
          "P1-4 下屏切换不重新认领上屏 Space，也不重排上屏")
    check(!f.log.contains("focus 4") && f.log.contains("focus 5") && f.log.last == "focus 3",
          "P1-4 只提本次切换屏上的附属窗，最后聚焦目标主窗")
    check(st.applySlots([(v, StageSpec(.full), [2], [:])], switchingScene: true).isEmpty && st.stages[v] == upperStage,
          "P1-4 离场屏即使出现在请求里也不接管")
    st.displaysChanged()
    RunLoop.main.run(until: Date().addingTimeInterval(0.45))
    check(f.wins[0].frame == untouched && !f.log.contains { $0.hasPrefix("frame 1 ") || $0.hasPrefix("frame 6 ") || $0 == "focus 1" },
          "P1-4 上屏离场后旧校验与插拔处理均不动它")
    f.spaces[v] = 7
    f.log.removeAll()
    check(st.applySlots([(u, StageSpec(.full), [6], [:])], switchingScene: true).isEmpty && f.log.isEmpty,
          "P1-4 非参与屏即使在场也不借走栈底")
    st.applySlots([(u, StageSpec(.focus), [3], [:])], switchingScene: true)
    check(st.stages[v] == upperStage && st.layoutGeneration[v] == gen && !f.log.contains("focus 4"),
          "P1-4 上屏回来后，下屏独立切换仍不拉上屏小窗")
}

do {
    let f = FakeWindows(sampleWindows(both), both)
    let st = batchStage(f, "temp-sessions")
    let u = laptop.uuid, v = external.uuid
    let temp = f.wins.first { $0.id == 41 }!
    st.applySlots([(u, StageSpec(.full), [31], [:]), (v, StageSpec(.focus), [21], [:])], switchingScene: true)
    st.clearAll(display: u)
    check(st.restorableTemp(on: u, live: f.windows()) == nil, "P1-5 无会话的普通空槽绝不回退")
    check(st.beginTempSolo(temp, on: u, previousSceneID: "消息") && st.tempSoloSessions[u]?.windowID == 41, "P1-5 只在独享成功时登记窗口与原场景")
    st.letGo(41)
    check(st.restorableTemp(on: u, live: f.windows()) == nil, "P1-5 临时窗口还开着，空槽不触发回退")
    f.delayedAX.insert(temp.pid)
    check(st.restorableTemp(on: u, live: f.windows()) == nil, "P1-5 AX 漏报但 CG 仍在，不能当作已关")
    f.wins.removeAll { $0.id == 41 }
    f.locked = true
    check(st.restorableTemp(on: u, live: []) == nil, "P1-5 锁屏时不判定关闭")
    f.locked = false
    check(st.restorableTemp(on: u, live: f.windows())?.prevSceneID == "消息", "P1-5 确认关闭后才允许回退")
    check(!st.canRestore([11], on: u, live: f.windows()) && !st.canRestore([21, 31], on: u, live: f.windows())
          && st.canRestore([31], on: u, live: f.windows()), "P1-5 跳过整张含别屏窗口的回退候选，也保护不在舞台格子里的外屏窗口")
    f.log.removeAll()
    check(st.occupiedOutside([u]) == [21] && st.applySlots([(u, StageSpec(.focus), [21], [:])], switchingScene: true).isEmpty
          && st.stages[v]?.windows == [21] && st.tempSoloSessions[u] != nil && f.log.isEmpty,
          "P1-5 原场景要用外屏微信时拒绝回退，保留会话")
    f.failFrame.insert(31)
    check(st.applySlots([(u, StageSpec(.full), [31], [:])], switchingScene: true).isEmpty
          && st.tempSoloSessions[u] != nil && st.stages[u]?.windows.isEmpty == true, "P1-5/P2-2 AX 写入失败保留原会话与空槽")
    f.failFrame.removeAll()
    check(st.applySlots([(u, StageSpec(.full), [31], [:])], switchingScene: true) == [u] && st.tempSoloSessions[u] == nil,
          "P1-5 实际回退后清除会话")
    st.beginTempSolo(ws[4], on: u, previousSceneID: "A")
    _ = f.setMinimized(31, true)
    st.reconcile()
    check(st.restorableTemp(on: u, live: f.windows())?.windowID == 31, "P1-5 最小化允许回退")
    st.cancelSelection(on: u)
    check(st.restorableTemp(on: u, live: f.windows()) == nil, "P1-5 用户改选取消临时回退")
    st.beginTempSolo(ws[4], on: u, previousSceneID: "B")
    f.omitHidden = true
    f.hidden.insert(AppInstance(pid: 31, bundleID: ws[4].bundleID))
    st.reconcile()
    check(st.restorableTemp(on: u, live: f.windows())?.prevSceneID == "B", "P1-5 确认隐藏即使 AX=0 也允许回退")
    st.exit()
    check(st.tempSoloSessions.isEmpty, "P1-5 退出舞台清空临时会话")
}

do {
    let f = FakeWindows(sampleWindows(both), both)
    let st = batchStage(f, "pending-wake")
    let wx = ws[3], u = laptop.uuid, v = external.uuid
    let app = AppInstance(pid: wx.pid, bundleID: wx.bundleID)
    let member = WorkContext.Member(bundleID: wx.bundleID, title: "微信", lastWindowID: wx.id, matchAppOnly: true)
    f.spaces = [u: 1, v: 7]
    f.hidden.insert(app); f.omitHidden = true; f.delayedAX = [wx.pid]
    check(st.wakeHiddenMembers("消息", on: u, members: [member], ids: [nil], live: f.windows()) && !st.isActive
          && f.log == ["unhide 21"], "P1-6 未开舞台时按屏等待 AX=0 的微信，先解隐藏")
    let task = st.pendingScenes[u]!
    let early = st.pendingSnapshot()!
    check(task.expected[0] == [app] && !st.pendingReady(task, on: u, ids: [nil], live: early)
          && st.stages.isEmpty, "P1-6 首次补位时窗口仍未到，不提交目标")
    f.delayedAX.removeAll()
    let fresh = st.pendingSnapshot()!
    let ids = ContextResolver.resolveAll([[member]], in: fresh).windows[0]
    check(f.refreshedBundles.contains(wx.bundleID) && ids == [21] && st.pendingReady(task, on: u, ids: ids, live: fresh),
          "P1-6 迟到窗口绕过缓存刷新后可重新解析补位")
    f.spaces[u] = 2
    check(!st.pendingReady(task, on: u, ids: ids, live: fresh), "P1-6 尚未开舞台时也要核对唤醒请求发起时的 Space")
    f.spaces[u] = 1
    f.failFrame.insert(wx.id)
    check(st.applySlots([(u, StageSpec(.focus), ids, [:])], switchingScene: true).isEmpty
          && st.pendingScenes[u]?.token == task.token && !st.isActive, "P1-6 写入失败不提前进入舞台或清除等待")
    f.failFrame.removeAll()
    check(st.applySlots([(u, StageSpec(.focus), ids, [:])], switchingScene: true) == [u]
          && st.stages[u]?.windows == [21] && st.pendingScenes.isEmpty && st.isActive, "P1-6 写入成功后才进入舞台")
    st.applySlots([(u, StageSpec(.full), [41], [:])], switchingScene: true)
    let mixed = [ContextResolver.member(ws[4]), member]
    f.hidden.insert(app); f.delayedAX.insert(wx.pid)
    check(st.wakeHiddenMembers("混合", on: u, members: mixed, ids: [31, nil], live: f.windows()), "P1-6 混合场景仍会唤醒隐藏成员")
    let old = st.pendingScenes[u]!
    check(!st.pendingReady(old, on: u, ids: [31, nil], live: f.windows()) && st.stages[u]?.windows == [41],
          "P1-6 混合场景不能拿已有的另一格冒充迟到成员")
    f.delayedAX.removeAll()
    check(st.pendingReady(old, on: u, ids: [31, 21], live: f.windows()), "P1-6 混合场景被隐藏的成员实际到达后可提交")
    st.waitForScene("另一块屏", on: v, members: [ContextResolver.member(ws[0])], switching: true)
    st.applySlots([(u, StageSpec(.full), [13], [:])], switchingScene: true)
    f.delayedAX.removeAll()
    check(!st.pendingReady(old, on: u, ids: [31, 21], live: f.windows()) && st.stages[u]?.windows == [13]
          && st.pendingScenes[v]?.sceneID == "另一块屏", "P1-6 改选使旧回调失效，另一屏等待不受影响")
    check(st.pendingSnapshot(now: Date().addingTimeInterval(60)) == nil && st.pendingScenes.isEmpty, "P1-6 超时取消等待，不会迟到后跳回")
}

do {
    let u = laptop.uuid, v = external.uuid, wx = ws[3]
    var peer = wx
    peer.id = 22; peer.frame = external.visible; peer.displayUUID = v
    let f = FakeWindows([ws[4], wx, peer, ws[0]], both)
    let st = batchStage(f, "hide-boundaries", strategy: .hybridFocus)
    f.spaces = [u: 1, v: 7]
    st.applySlots([(u, StageSpec(.full), [31], [:])], switchingScene: true)
    check(!f.log.contains("hide 21") && f.hidden.isEmpty, "P1-8 同进程在未接管屏仍有可见窗口，禁止原生隐藏")
    st.applySlots([(u, StageSpec(.full), [21], [:]), (v, StageSpec(.full), [11], [:])], switchingScene: true)
    f.spaces[v] = 8
    st.applySlots([(u, StageSpec(.full), [31], [:])], switchingScene: true)
    check(!f.log.contains("hide 21") && !f.isHidden(wx), "P1-8 被换下的旧 App 在离场屏有窗口时也不能隐藏")
    st.present(wx, on: u)
    st.clear(display: u, slot: 0)
    check(!f.isHidden(wx), "P1-8 单格移除也遵守跨屏保护")
}

do {
    let u = laptop.uuid, wx = ws[3]
    var manual = wx
    manual.id = 22; manual.pid = 22
    let own = AppInstance(pid: wx.pid, bundleID: wx.bundleID)
    let other = AppInstance(pid: manual.pid, bundleID: manual.bundleID)
    let f = FakeWindows([wx, manual, ws[4], ws[5]], solo)
    f.hidden = [other]; f.failHide.insert(41)
    let st = batchStage(f, "hide-ownership", strategy: .hybridFocus)
    func hideBackground() { st.applySlots([(u, StageSpec(.full), [31], [:])], switchingScene: true) }
    hideBackground()
    check(st.hiddenInstances == [own] && f.hidden == [own, other], "P1-8 仅认领实际成功隐藏的 PID，不认领同包手动隐藏或失败实例")
    st.hideStrategy = .raiseOnly
    check(f.hidden == [other] && st.hiddenInstances.isEmpty && f.log.filter { $0 == "unhide 21" }.count == 1,
          "P1-8 切换 raiseOnly 只归还本会话隐藏的实例")
    st.hideStrategy = .hybridFocus
    hideBackground()
    st.hideStrategy = .offscreenPark
    check(f.hidden == [other] && f.log.filter { $0 == "unhide 21" }.count == 2, "P1-8 切换 offscreenPark 归还原生隐藏")
    st.hideStrategy = .hybridFocus
    hideBackground()
    f.failUnhide.insert(21)
    st.restoreHiddenApps()
    check(st.hiddenInstances == [own], "P1-8 解隐藏失败保留记录供退出重试")
    f.failUnhide.removeAll()
    st.exit(); st.restoreHiddenApps(); st.exit()
    check(st.hiddenInstances.isEmpty && f.hidden == [other] && !f.log.contains("unhide 22")
          && f.log.filter { $0 == "unhide 21" }.count == 3, "P1-8 退出和正常终止幂等归还，不唤醒同包其他 PID")
    hideBackground()
    let recycled = AppInstance(pid: 21, bundleID: wx.bundleID, launchedAt: Date())
    f.hidden = [other, recycled]
    st.restoreHiddenApps()
    check(st.hiddenInstances.isEmpty && f.hidden.contains(recycled), "P1-8 同 PID 被复用后不误唤醒新进程")
    f.hidden = [other]
    hideBackground()
    f.hidden.remove(own)
    st.didUnhide(pid: 21)
    f.hidden.insert(own)
    st.exit()
    check(f.hidden == [other, own], "P1-8 用户解隐藏后重新手动隐藏同一实例，退出时保持用户选择")
}

do {
    let chrome = ws[0].bundleID
    var rule = WorkContext.Member(bundleID: chrome, title: ws[2].title, lastWindowID: 13, titleKeyword: "  财报 ")
    let gmail = [ws[2]]
    check(ContextResolver.resolve([rule], in: ws).map(\.id) == [12] && ContextResolver.resolveAll([[rule]], in: ws).windows[0] == [12],
          "P1-10 关键词优先于仍然存活的旧 ID，单组和多组一致")
    let none = ContextResolver.resolveAll([[rule]], in: gmail)
    check(ContextResolver.resolve([rule], in: gmail).isEmpty && none.windows[0] == [nil] && none.strong[0] == [false],
          "P1-10 只有 Gmail 不命中财报，编号、相似标题、单窗弱配均不能覆盖显式规则")
    rule.matchAppOnly = true
    check(ContextResolver.resolve([rule], in: gmail).isEmpty && !rule.appOnly, "P1-10 旧数据两条规则同时存在时以关键词为准")
    var appOnly = rule
    appOnly.setRule(keyword: "财报", appOnly: true)
    check(appOnly.keyword == nil && appOnly.appOnly && ContextResolver.resolve([appOnly], in: ws).first?.id == 11
          && ContextResolver.resolveAll([[appOnly]], in: ws).windows[0] == [11], "P1-10 仅 App 清空关键词且优先于旧 ID")
    let original = [appOnly, rule]
    let a = ContextResolver.resolveAll([original], in: [ws[1], ws[0], ws[2]])
    check(a.windows[0] == [11, 12] && a.strong[0] == [true, true], "P1-10 关键词先认领再分配仅 App 成员，同组不重复")
    let moved = [ws[1], ws[0]].map { ContextResolver.preservingRule(ContextResolver.member($0), from: original,
                                                                   assignment: (a.windows[0], a.strong[0])) }
    check(moved[0].keyword == "财报" && !moved[0].appOnly && moved[1].appOnly && moved[1].keyword == nil,
          "P1-10 手动更新、格子换位和栈重排时原规则跟随成员")
}

do {
    let f = FakeWindows(sampleWindows(both), both)
    let st = batchStage(f, "snap-delayed")
    st.verifyDelay = 0.35
    st.autoSnapBack = true
    let u = laptop.uuid
    for zone: SnapZone in [.topRight, .rightThird, .bottomRight] {
        st.applySlots([(u, StageSpec(.split), [31, 21], [:])], switchingScene: true)
        let generation = st.layoutGeneration, slots = st.stages[u]
        let target = SnapZones.frame(for: zone, in: laptop.visible, gap: st.gap)
        check(!st.snap(ws[4], to: zone, on: laptop) && st.layoutGeneration[u] != generation[u],
              "P1-11 \(zone.title) 提交立即淘汰旧布局校验")
        f.log.removeAll()
        st.relayout(ifUnchanged: generation)
        // 模拟异步 AX 尚未稳定，中心已经跨到另一格。紧随其后的 settle 不能解释为交换。
        let i = f.wins.firstIndex { $0.id == 31 }!
        f.wins[i].frame.origin.x -= 12
        check(!st.settle(released: true, now: Date().addingTimeInterval(5)) && st.stages[u] == slots,
              "P1-11 \(zone.title) 松手后 settle 不二次换位")
        f.wins[i].frame = target
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        check(f.wins[i].frame == target && !f.log.contains(where: { $0.hasPrefix("frame 31 ") }) && st.stages[u] == slots,
              "P1-11 \(zone.title) 不被 0.35 秒旧校验或过期屏幕回调拉回")
    }
    st.applySlots([(u, StageSpec(.split), [31, 21], [:]), (external.uuid, StageSpec(.full), [11], [:])], switchingScene: true)
    let before = st.layoutGeneration
    let custom = CGRect(x: 2300, y: 80, width: 940, height: 635)
    check(st.placeGeometry(ws[4], frame: custom, on: external.uuid) && st.layoutGeneration[u] != before[u]
          && st.layoutGeneration[external.uuid] != before[external.uuid], "P1-11 自定义跨屏落点同时淘汰来源屏与目标屏的旧校验")
    RunLoop.main.run(until: Date().addingTimeInterval(0.45))
    check(!st.settle(released: true) && f.frames(of: [31])[31] == custom && st.stages[u]?.slots == [31, 21],
          "P1-11 跨屏临时几何不触发二次插入")
    f.prof = solo
    f.log.removeAll()
    check(!st.snap(ws[4], to: .topRight, on: external) && f.log.isEmpty, "P1-11 松手时目标屏断开直接取消，不回落主屏")
}

do {
    let inventory = AXWindowInventory(active: [21, 31], refreshed: [21], windows: [21: ws[3]])
    check(inventory.keeps(21, pid: 21) && !inventory.keeps(22, pid: 21), "P2-2 成功重读仅保留当前 PID 仍活跃的句柄")
    check(inventory.keeps(32, pid: 31) && !inventory.keeps(21, pid: 31), "P2-2 AX 超时保留旧句柄，但不保留已易主的窗口号")
    check(!inventory.keeps(41, pid: 41), "P2-2 进程已退出则删除该 PID 的所有缓存")
}

// MARK: - Batch 3：弹窗、物理屏幕边界、工作区往返与幕布暂停

do {
    let vis = CGRect(x: 100, y: -200, width: 200, height: 100)
    let left = CGRect(x: 100, y: -200, width: 100, height: 50)
    let right = left.offsetBy(dx: 100, dy: 0)
    func area(_ rects: [CGRect]) -> CGFloat { WindowOcclusion.coveredArea(in: vis, by: rects) }
    let threshold = vis.width * vis.height * WindowOcclusion.coveredRatio
    check(area([]) == 0 && area([.zero, vis.offsetBy(dx: 200, dy: 0)]) == 0, "P2-5 空矩形和仅边缘接触不计遮挡")
    check(area([left]) == 5_000 && area([left]) < threshold, "P2-5 单个前窗挡住 25% 不提示")
    check(area([left, right]) == 10_000 && area([right, left]) >= threshold, "P2-5 两个前窗各挡 25%，合计 50% 达到 35% 提示线")
    check(area([left, left, left.insetBy(dx: 5, dy: 5)]) == 5_000, "P2-5 重合与包含关系不重复计数")
    check(area([left, left.offsetBy(dx: 50, dy: 25)]) == 8_750, "P2-5 x 与 y 均部分重叠的精确并集")
    check(area([left.offsetBy(dx: -50, dy: -25), right]) == 6_250, "P2-5 负坐标跨屏窗口只计算本屏可见部分")
    check(area([left, right, vis.insetBy(dx: -10, dy: -10)]) == 20_000, "P2-5 遮挡上限是可见窗口的面积")
    let half = SnapZones.frame(for: .leftHalf, in: laptop.visible, gap: 10)
    check(half.width == 741 && !WindowOcclusion.isSmall(half, in: laptop.visible), "P2-5 1512 屏留 10pt 缝的 741pt 半屏不是小窗")
    check(WindowOcclusion.isSmall(CGRect(x: 0, y: 0, width: 450, height: 700), in: laptop.visible)
          && WindowOcclusion.isSmall(CGRect(x: 0, y: 0, width: 900, height: 300), in: laptop.visible), "P2-5 窄对话框和矮弹窗仍可提示")
    check(!WindowOcclusion.isSmall(CGRect(x: 0, y: 0, width: 700, height: 520), in: external.visible), "P2-5 大屏小窗阈值保留保守上限")
}

do {
    let lower = laptop.frame
    let visible = CGRect(x: 0, y: 33, width: 1512, height: 890) // 菜单栏 33，Dock 59
    let upper = CGRect(x: -524, y: -1440, width: 2560, height: 1440)
    func edge(_ x: CGFloat, _ y: CGFloat, on screen: CGRect) -> SnapZone? {
        SnapZones.detect(point: CGPoint(x: x, y: y), in: screen == lower ? visible : upper,
                         screenFrame: screen, allScreenFrames: [lower, upper])
    }
    check(edge(1, 981, on: lower) == .bottomLeft && edge(1511, 981, on: lower) == .bottomRight, "P2-11 Dock 留出 59pt 时物理左下和右下角都有落点")
    check(SnapZones.detect(point: CGPoint(x: 1, y: 981), in: visible, screenFrame: lower, allScreenFrames: [lower, upper], grid: true) == .bottomLeft,
          "P2-11 按住 ⌃ 拖出可见区后仍可落在 Dock 预留区的物理角")
    check(SnapZones.detect(point: visible.center, in: visible, grid: true) == .focus
          && SnapZones.detect(point: CGPoint(x: 756, y: visible.maxY - 1), in: visible) == nil, "P2-11 不传物理屏时保留原可见区落点")
    let landed = SnapZones.frame(for: .bottomLeft, in: visible, gap: 10)
    check(landed.maxY == visible.maxY - 10 && visible.contains(landed), "P2-11 命中物理角后落位保留 Dock 和工作区间距")
    check(edge(756, 1, on: lower) == nil && edge(756, -1, on: upper) == nil, "P2-11 上下共享接缝两侧均留给跨屏插入")
    check(edge(1, 1, on: lower) == nil && edge(1500, 40, on: lower) == .rightHalf, "P2-11 接缝端点不吸角，远离接缝后外边仍可分屏")
    check(edge(756, -1439, on: upper) == .full && edge(756, 981, on: lower) == .focus, "P2-11 最外侧上边铺满，下边居中专注")
    check(edge(-523, -1, on: upper) == .bottomLeft && edge(2035, -1, on: upper) == .bottomRight, "P2-11 上方宽屏伸出的非共享底角仍可贴合")
    let side = CGRect(x: 1512, y: 200, width: 1920, height: 1080)
    func sideEdge(_ x: CGFloat, _ y: CGFloat, on screen: CGRect) -> SnapZone? {
        SnapZones.detectEdgeZone(point: CGPoint(x: x, y: y), in: screen, screenFrame: screen, allScreenFrames: [lower, side])
    }
    check(sideEdge(1511, 500, on: lower) == nil && sideEdge(1513, 500, on: side) == nil, "P2-11 左右拼接的内侧也不误触发")
    check(sideEdge(1511, 100, on: lower) == .rightHalf, "P2-11 错位拼屏只避让重叠边段")
}

do {
    let lower = laptop.uuid, upper = external.uuid
    func scene(_ id: String, _ w: WindowInfo, _ u: String) -> WorkContext {
        let m = ContextResolver.member(w)
        var c = WorkContext(id: id, name: id, emoji: "", color: 0, members: [m])
        c.plan = [ScenePlacement(displayUUID: u, displayIndex: u == lower ? 0 : 1, spec: StageSpec(.full), members: [m])]
        return c
    }
    let code = scene("代码", ws[0], upper), docs = scene("文档", ws[1], upper)
    let chat = scene("微信", ws[3], lower), mail = scene("邮件", ws[2], lower)
    let f = FakeWindows(ws, both)
    let st = batchStage(f, "previous-per-display")
    var history = SceneHistory()
    func show(_ c: WorkContext, _ u: String) {
        let applied = st.applySlots([(u, StageSpec(.full), [c.members[0].lastWindowID], [:])], switchingScene: true)
        if applied.contains(u) { history.record(c, on: u) }
    }
    show(mail, lower)
    show(chat, lower)
    show(code, upper)
    check(history.previousSceneByDisplay == [lower: mail.id], "往返：各屏首次落位不产生虚假的上一场景")
    let laptopStage = st.stages[lower], laptopGeneration = st.layoutGeneration[lower]
    f.failFrame.insert(12)
    show(docs, upper)
    check(history.previousSceneByDisplay[upper] == nil && st.stages[upper]?.windows == [11], "往返：失败切换不消费历史")
    f.failFrame.remove(12)
    show(docs, upper)
    show(docs, upper)
    check(history.previousSceneByDisplay == [upper: code.id, lower: mail.id], "往返：同场景补位不会覆盖两屏各自的上一工作区")
    var auto = scene("临时", ws[5], upper)
    auto.autoSolo = true
    history.record(nil, on: upper)
    history.record(auto, on: upper)
    check(history.previousSceneByDisplay[upper] == code.id, "往返：临时独享和自动场景覆盖期间冻结记录")
    show(docs, upper)
    check(history.previousSceneByDisplay[upper] == code.id, "往返：临时独享结束恢复原工作区时不改写历史")
    func toggle() {
        if let previous = [code, docs].first(where: { $0.id == history.previousSceneByDisplay[upper] }) { show(previous, upper) }
    }
    toggle()
    check(st.stages[upper]?.windows == [11] && history.previousSceneByDisplay[upper] == docs.id, "往返：文档回到代码")
    toggle()
    check(st.stages[upper]?.windows == [12] && history.previousSceneByDisplay[upper] == code.id, "往返：再按一次回到文档")
    check(st.stages[lower] == laptopStage && st.layoutGeneration[lower] == laptopGeneration && history.previousSceneByDisplay[lower] == mail.id,
          "往返：外接屏来回切换，笔记本的微信布局和历史完全不动")
    check(!st.canPlaceLocally([11, 21], on: upper, live: f.windows())
          && !st.canPlaceLocally([11, 31], on: upper, live: f.windows()) && st.canPlaceLocally([11], on: upper, live: f.windows()),
          "往返：既不借另一屏的台上微信，也不借另一屏的普通窗口")
    st.waitForScene(code.id, on: upper, members: code.members, switching: true, keepOthers: true)
    let request = st.pendingScenes[upper]!
    var moved = f.windows()
    moved[moved.firstIndex { $0.id == 11 }!].displayUUID = lower
    check(!st.pendingReady(request, on: upper, ids: [11], live: moved)
          && st.pendingReady(request, on: upper, ids: [11], live: f.windows()), "往返：异步唤醒后重新核对窗口没有移去另一块屏")
    history.prune(keeping: [docs.id, chat.id, mail.id])
    check(history.previousSceneByDisplay == [lower: mail.id], "往返：删除场景后只清除相关历史")
}

do {
    let spaces = SystemWindows.spaceSnapshot([
        ["Display Identifier": "lower", "Current Space": ["ManagedSpaceID": 1, "type": 0]],
        ["Display Identifier": "upper", "Current Space": ["ManagedSpaceID": 7],
         "Spaces": [["ManagedSpaceID": 6, "type": 0], ["ManagedSpaceID": 7, "type": 4]]]
    ], allDisplays: ["upper", "lower"])
    check(spaces.ids == ["lower": 1, "upper": 7] && spaces.fullscreen == ["upper"], "P2-7 独立 Space 只暂停进入原生全屏的上屏")
    let shared = SystemWindows.spaceSnapshot([
        ["Display Identifier": "Main", "Current Space": ["ManagedSpaceID": 9, "type": 4]]
    ], allDisplays: ["upper", "lower"])
    check(shared.fullscreen == ["upper", "lower"] && shared.ids.values.allSatisfy { $0 == 9 }, "P2-7 共用 Space 时全屏状态覆盖所有显示器")
}

// MARK: - Wave 2：每屏固定编号、工作台调序、精确直达与卡片预取

func numberedScene(_ id: String, role: String? = "ext1", window: WindowInfo? = nil) -> WorkContext {
    let m = window.map(ContextResolver.member) ?? WorkContext.Member(bundleID: "test.\(id)", title: "")
    var c = WorkContext(id: id, name: id, emoji: "", color: 0, members: [m])
    c.home = role
    c.plan = [ScenePlacement(displayUUID: role.flatMap { both.display(forRole: $0)?.uuid },
                             displayIndex: role == "ext1" ? 1 : 0, spec: StageSpec(.full), members: [m])]
    return c
}

do {
    let store = Store(dir: tmp.appendingPathComponent("scene-order"))
    let name = "contexts.json"
    let a = numberedScene("a", window: ws[0]), b = numberedScene("b", window: ws[1]), c = numberedScene("c")
    let x = numberedScene("x", role: "laptop"), y = numberedScene("y", role: "laptop")
    var auto = numberedScene("auto")
    auto.autoSolo = true
    let loose = numberedScene("loose", role: nil)
    var note = numberedScene("note")
    note.plan = nil
    let original = [a, x, auto, b, loose, note, y, c]
    var db = ContextDB()
    db.contexts = original
    db.pinned = [a.members[0]]
    db.lastShowing = ["laptop": x.id]
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    let legacy = try encoder.encode(db)
    let old = try decoder.decode(ContextDB.self, from: legacy)
    let order = SceneOrder(old.contexts, ids: old.sceneOrder)
    check(!String(decoding: legacy, as: UTF8.self).contains("sceneOrder") &&
          order.ids == ["a", "x", "auto", "b", "loose", "y", "c"], "旧库无展示顺序时按原数组列出单屏场景，跳过没有 plan 的事情")
    db.sceneOrder = ["gone", "b", "b", "note", "a", "a"]
    let cleaned = try decoder.decode(ContextDB.self, from: encoder.encode(db))
    check(cleaned.sceneOrder == ["b", "a", "x", "auto", "loose", "y", "c"] && cleaned.contexts == original,
          "解码去重、去失效 ID、尾补缺项，不调整弱匹配输入")
    let dragged = order.moving("c", inRole: "ext1", toIndex: { _ in 1 })
    check(dragged == ["a", "x", "auto", "c", "loose", "y", "b"], "跨过其他角色和自动项拖排，只填回本组原位置")
    let pinned = SceneOrder(original, ids: dragged).moving("c", inRole: "ext1", toIndex: { _ in 0 })
    check(pinned == ["c", "x", "auto", "a", "loose", "y", "b"], "右键移首只调整本屏正式场景")
    let moved = SceneOrder(original, ids: pinned)
    check(moved.moving("c", inRole: "ext1", toIndex: { $0 + 1 }) == dragged &&
          moved.moving("c", inRole: "ext1", toIndex: { $0 - 1 }) == nil, "键盘上下移一行，首行上移无操作")
    check(moved.moving("x", inRole: "ext1", toIndex: { _ in 1 }) == nil &&
          moved.moving("auto", inRole: "ext1", toIndex: { _ in 1 }) == nil &&
          moved.moving("loose", inRole: nil, toIndex: { _ in 0 }) == nil, "拒绝跨屏拖入、自动项及未归屏项调序")
    func group(_ order: SceneOrder, _ role: String) -> [String] {
        order.entries(inRole: role, availability: { _ in .ready }).filter { $0.number != nil }.map(\.id)
    }
    check(group(moved, "laptop") == ["x", "y"] && group(moved, "ext1") == ["c", "a", "b"], "另一屏的 1、2 号完全保留")
    db.sceneOrder = pinned
    check(store.save(db, name), "展示顺序随原库一次写入临时目录")
    let reloaded = store.load(ContextDB.self, name)
    check(reloaded?.sceneOrder == pinned && reloaded?.contexts == original && reloaded?.pinned == db.pinned &&
          reloaded?.lastShowing == db.lastShowing, "重读后展示序位稳定，成员、原序、固定记录和上次归屏不变")
    let chrome = ws.filter { $0.bundleID == ws[0].bundleID }
    func weakAssignments(_ contexts: [WorkContext]) -> [String: UInt32] {
        let chromeScenes = contexts.filter { $0.members.first?.bundleID == ws[0].bundleID }
        let weak = WorkContext.Member(bundleID: ws[0].bundleID, title: "")
        let result = ContextResolver.resolveAll(chromeScenes.map { _ in [weak] }, in: chrome)
        return Dictionary(uniqueKeysWithValues: zip(chromeScenes.map(\.id), result.windows.compactMap { $0[0] }))
    }
    check(weakAssignments(reloaded?.contexts ?? []) == ["a": 11, "b": 12],
          "调序并重读后多扇 Chrome 的弱匹配仍由原先的 a、b 依次领取")
    var changed = original
    changed[0].home = "laptop"
    let regrouped = SceneOrder(changed, ids: moved.ids.filter { $0 != "a" })
    check(group(regrouped, "laptop") == ["x", "y", "a"] && group(regrouped, "ext1") == ["c", "b"], "改归属追加到目标组末尾")
    let deleted = SceneOrder(original.filter { $0.id != "c" }, ids: moved.ids)
    check(group(SceneOrder(original, ids: deleted.ids), "ext1") == ["a", "b", "c"], "删除后找回追加到末尾")
    changed = original
    changed[0].name = "替换内容"
    check(SceneOrder(changed + [numberedScene("d")], ids: moved.ids).ids == moved.ids + ["d"], "新建追加、替换保留原 ID 和位置")
    let file = store.dir.appendingPathComponent(name)
    let before = try Data(contentsOf: file)
    db.contexts[0].plan?[0].ratio = .nan
    db.sceneOrder = dragged
    check(!store.save(db, name) && (try? Data(contentsOf: file)) == before && store.load(ContextDB.self, name)?.sceneOrder == pinned,
          "写入失败原件和旧序仍可读取")
    let bad = Data(#"{"contexts":[],"pinned":[],"sceneOrder":42}"#.utf8)
    try bad.write(to: file)
    _ = store.loadResult(ContextDB.self, name, protectOnFailure: true)
    check(store.isReadOnly(name) && !store.save(cleaned, name) && (try? Data(contentsOf: file)) == bad,
          "展示字段损坏走坏库保护，调序也不能覆盖原件")
} catch { check(false, "测试场景顺序时出错 \(error)") }

do {
    let f = FakeWindows(ws, both)
    let st = batchStage(f, "numbered-availability")
    let u = external.uuid, v = laptop.uuid
    let first = numberedScene("工作", window: ws[0])
    let asleep = numberedScene("休眠")
    let third = numberedScene("浏览", window: ws[1])
    let hidden = numberedScene("隐藏", window: ws[3])
    let loose = numberedScene("未归屏", role: nil)
    let visiting = numberedScene("借住", role: "ext2")
    var automatic = numberedScene("自动")
    automatic.autoSolo = true
    var blank = numberedScene("空模板")
    blank.plan?[0].members = []
    blank.members = []
    let lower = numberedScene("下屏", role: "laptop", window: ws[4])
    let order = SceneOrder([loose, first, automatic, visiting, asleep, third, lower, hidden, blank], ids: nil)
    _ = f.hideApp(pid: ws[3].pid, bundleID: ws[3].bundleID)
    f.omitHidden = true
    func status(_ c: WorkContext) -> DisplaySceneEntry.Availability {
        let live = f.windows()
        let ids = ContextResolver.resolveAll([c.members], in: live).windows[0]
        return st.sceneAvailability(c.plan![0], ids: ids, on: u, live: live, away: false)
    }
    let entries = order.entries(inRole: "ext1", guests: { $0.home == nil || $0.home == "ext2" }, availability: status)
    let list = DisplaySceneList(display: u, role: "ext1", entries: entries)
    check(list.numbered(2)?.availability == .wakeable(hidden: false) && list.numbered(3)?.id == third.id,
          "第 2 号没开，第 3 号仍是第 3 号")
    check(list.numbered(4)?.availability == .wakeable(hidden: true) && list.numbered(5)?.availability == .emptyTemplate,
          "原生隐藏且 AX 漏报的 App 和空模板都保留编号")
    check(entries.suffix(3).map(\.id) == [loose.id, visiting.id, automatic.id] && entries.suffix(3).allSatisfy { $0.number == nil }
          && !entries.contains { $0.id == lower.id }, "未归属、借住和旧自动项在尾部，不挤占正式号，也不列已连接的另一屏")
    check(list.hudEntries.compactMap(\.number) == [1, 3, 4], "HUD 跳过休眠和空模板，不压缩编号，允许唤回原生隐藏 App")
    check(list.directMatches("#")?.compactMap(\.number) == [1, 2, 3, 4, 5] && list.directMatches("#借住") == [],
          "# 模式只列本屏正式项")
    check(list.selection(id: asleep.id, live: list, current: nil, direct: true, confirmed: false) == .blocked(.wakeable(hidden: false))
          && list.selection(id: asleep.id, live: list, current: nil, direct: true, confirmed: true) == .single(asleep, wakeDormant: true),
          "数字命中休眠项先确认，回车只唤醒原 ID")
    check(list.selection(id: hidden.id, live: list, current: hidden.id, direct: true, confirmed: false) == .single(hidden, wakeDormant: false),
          "当前绑定的窗口若已隐藏仍应走原生唤回，不按活跃场景忽略或冷启动")
    check(list.selection(id: blank.id, live: list, current: nil, direct: true, confirmed: true) == .blocked(.emptyTemplate)
          && list.selection(id: visiting.id, live: list, current: nil, direct: true, confirmed: true) == .blocked(.changed),
          "空模板与临时借住均不能被数字直接执行")
    let noReady = DisplaySceneList(display: u, role: "ext1", entries: entries.filter { $0.id == asleep.id || $0.id == blank.id })
    check(noReady.hudEntries.isEmpty && DisplaySceneList().hudEntries.isEmpty && !st.isActive,
          "HUD 零候选不追加空桌面、不进入舞台")
    f.wins[1].axAvailable = false
    check(status(third) == .otherSpace, "其他 Space 的不可控窗不作休眠启动")
    f.wins[1].axAvailable = true
    f.wins[1].fixedSize = true
    check(status(third) == .unavailable, "不可控窗口不列入可用卡")
    f.wins[1].isMinimized = true
    check(status(third) == .unavailable, "最小化不绕过已知固定尺寸限制")
    f.wins[1].isMinimized = false
    f.wins[1].fixedSize = false
    st.applySlots([(v, StageSpec(.full), [31], [31: [12]])], switchingScene: true)
    check(status(third) == .elsewhere && status(lower) == .elsewhere, "另一屏台上和栈底均不可借用")
    let blocked = DisplaySceneList(display: u, role: "ext1", entries: order.entries(inRole: "ext1", availability: status))
    check(list.selection(id: third.id, live: blocked, current: nil, direct: true, confirmed: true) == .blocked(.elsewhere),
          "提交前按 ID 重新检查占用，不按可用列表下标跳别项")
    let stack = ScenePlacement(displayUUID: u, displayIndex: 1, spec: StageSpec(.triple),
                               members: [first.members[0], asleep.members[0], third.members[0]])
    var plan = stack
    plan.stacks = [[], [], [ContextResolver.member(ws[5])]]
    var used = st.occupiedOutside([u])
    let preview = plan.resolvedSlots([11, nil, 12, 41], used: &used) { _ in true }
    check(preview.slots == [11, nil, 41] && preview.stacks.isEmpty, "卡片保留中间空格，他屏占用的顶层由栈底补上")
    used = []
    let actual = plan.resolvedSlots([11, 31, 12, 41], used: &used) { $0 != 31 }
    check(actual.slots == [11, nil, 12] && actual.stacks[12] == [41], "预览与落位共用窗口过滤和叠层顺序")
}

do {
    let u = external.uuid, v = laptop.uuid
    let twenty = (1...20).map { n -> WorkContext in
        var c = numberedScene("s\(n)", window: n == 12 ? ws[1] : ws[0])
        c.name = n == 12 ? "Chrome 个人" : "调试 \(n)"
        return c
    }
    func list(_ scenes: [WorkContext], order: [String]? = nil, display: String = u) -> DisplaySceneList {
        let entries = SceneOrder(scenes, ids: order).entries(inRole: "ext1", availability: { _ in .ready })
        return DisplaySceneList(display: display, role: "ext1", entries: entries)
    }
    let frozen = list(twenty)
    func digit(_ text: String, _ query: String = "", modified: Bool = false, marked: Bool = false) -> Int? {
        DisplaySceneList.quickNumber(text, query: query, modified: modified, marked: marked)
    }
    check((1...9).allSatisfy { digit(String($0)) == $0 } && digit("0") == nil && digit("12") == nil,
          "空栏单键仅匹配 1–9")
    check(digit("1", "#") == nil && digit("2", "#1") == nil && digit("1", " ") == nil && digit("1", "字") == nil,
          "连续输入 #12 不提前提交，非空搜索也不抢数字")
    check(digit("3", modified: true) == nil && digit("3", marked: true) == nil,
          "带修饰键和输入法组合态不触发直达")
    check(frozen.directMatches("12") == nil && frozen.directMatches("#1")?.map(\.id) == ["s1"] &&
          frozen.directMatches("#12")?.map(\.id) == ["s12"], "#1、#12 精确命中不同 ID，普通输入不进入 # 模式")
    check(frozen.directMatches("#调试")?.count == 19 && frozen.directMatches("#ts")?.count == 19,
          "本屏关键词和拼音搜索均超过四项，结果不截断")
    let ten = list(Array(twenty.prefix(10)))
    check(ten.directMatches("#12") == [] && ten.directMatches("#0") == [] && ten.directMatches("#99999999999999999999999") == [],
          "本屏无 12 号、零号、超范围数字都不回落到任意名称或推荐窗口")
    let split = twenty.enumerated().map { i, scene in
        var c = scene
        if i >= 12 { c.home = "laptop" }
        return c
    }
    let laptopList = DisplaySceneList(display: v, role: "laptop",
                                      entries: SceneOrder(split, ids: nil).entries(inRole: "laptop", availability: { _ in .ready }))
    check(list(split).numbered(12)?.id == "s12" && laptopList.numbered(1)?.id == "s13" && laptopList.directMatches("#12") == [],
          "同一库上屏 12 项、下屏 8 项，各自从 1 起算，下屏不借上屏第 12 号")
    let reversed = list(twenty, order: twenty.reversed().map(\.id))
    let target = twenty[11]
    check(frozen.refreshed(from: reversed).numbered(12)?.id == target.id && reversed.numbered(12)?.id != target.id,
          "面板期间重排不偷换编号映射，下次打开才使用新序")
    check(frozen.selection(id: target.id, live: reversed, current: nil, direct: true, confirmed: false) == .single(target, wakeDormant: false)
          && frozen.selection(id: target.id, live: reversed, current: nil, direct: false, confirmed: false) == .browse(target, wakeDormant: false),
          "精确直达单屏，普通浏览保留联动")
    check(frozen.selection(id: target.id, live: frozen, current: target.id, direct: true, confirmed: false) == .current,
          "重选当前工作区不触发往返或联动")
    var moved = twenty
    moved[11].home = "laptop"
    check([list(moved), list(twenty.filter { $0.id != target.id }), list(twenty, display: "changed")].allSatisfy {
        frozen.selection(id: target.id, live: $0, current: nil, direct: true, confirmed: true) == .blocked(.changed)
    }, "改归属、删除和换显示器均取消原选择，绝不切到新第 12 项")
    check(frozen.refreshed(from: list(moved)).selection(id: target.id, live: frozen, current: nil, direct: true, confirmed: true) == .blocked(.changed),
          "选中项消失后又恢复，已取消的选择不能自行生效")
    let f = FakeWindows(ws, both)
    let st = batchStage(f, "numbered-jump")
    st.applySlots([(v, StageSpec(.full), [21], [21: [31]]), (u, StageSpec(.focus), [11], [:])], switchingScene: true)
    let lower = st.stages[v], generation = st.layoutGeneration[v]
    f.log.removeAll()
    if let id = frozen.directMatches("#12")?.first?.id,
       case .single(let scene, _) = frozen.selection(id: id, live: reversed, current: "s1", direct: true, confirmed: false) {
        let applied = st.applySlots([(u, scene.plan![0].spec, scene.members.map(\.lastWindowID), [:])], switchingScene: true, keepOthers: true)
        check(applied == [u] && st.stages[u]?.windows == [12] && st.stages[v] == lower && st.layoutGeneration[v] == generation &&
              !f.log.contains { $0.contains(" 21") || $0.contains(" 31") }, "#12 实际落位上屏，另一屏微信和栈底不改框、不切焦、不重排")
    } else { check(false, "#12 必须选中单屏操作") }
    f.log.removeAll()
    check(st.applySlots([(u, StageSpec(.full), [41], [:])], switchingScene: true, keepOthers: true).isEmpty &&
          st.stages[u]?.windows == [12] && f.log.isEmpty, "落位前最后一次枚举发现窗口在下屏，拒绝借走未接管的窗口")
    let forward = DisplaySceneList.previewOrder(count: 20, index: 0, direction: 1)
    let backward = DisplaySceneList.previewOrder(count: 20, index: 0, direction: -1)
    check(forward.prefix(6) == [0, 1, 19, 2, 18, 3] && backward.prefix(6) == [0, 19, 1, 18, 2, 17],
          "20 卡首批仅当前及前后两张，下一批优先滑动方向")
    check(forward.count == 20 && Set(forward) == Set(0..<20) && DisplaySceneList.previewOrder(count: 2, index: 1, direction: -1) == [1, 0]
          && DisplaySceneList.previewOrder(count: 0, index: 0, direction: 1).isEmpty, "预取环绕去重，小列表无越界")
}

// MARK: - Wave 3 日用入口与旧数据兼容

do {
    var s = WeftSettings()
    s.shelfHandle = true
    check(s.commandTrigger == s.stageTrigger && s.commandHint.contains(s.stageTrigger.display)
          && !s.commandHint.contains("未设置"), "默认命令栏提示采用舞台键")
    check(!s.shelfEnabled && !s.curtainHint.contains("边缘"), "只有残留把手设置不启用抽屉，不提示碰边")
    s.shelfTrigger = .combo(.optionTab)
    check(s.shelfEnabled && s.curtainHint.contains(s.shelfTrigger.display) && !s.curtainHint.contains("边缘"),
          "只启用抽屉快捷键时按键提示可见")
    s.shelfEdge = .right
    check(s.curtainHint.contains("右边缘"), "抽屉热区位于右侧时提示右边缘")
    s.stageTrigger = .off
    check(s.commandHint.contains("菜单栏") && !s.curtainHint.contains("未设置"), "两个键都关闭时可从菜单栏打开命令栏")
    s.hubTrigger = .combo(.optionTab)
    check(s.commandTrigger == s.hubTrigger && s.commandHint.contains(s.hubTrigger.display), "自定义命令栏键优先")
    let old = Data(#"{"setupDone":true,"v1Migrated":true,"hideStrategy":"offscreenPark","stageGap":17}"#.utf8)
    let loaded = try! JSONDecoder().decode(WeftSettings.self, from: old)
    let reloaded = try! JSONDecoder().decode(WeftSettings.self, from: JSONEncoder().encode(loaded))
    check(loaded.hideStrategy == .offscreenPark && reloaded == loaded && loaded.stageGap == 17,
          "保留旧自动角落停靠配置和其他自定义值")
    check(loaded.hideStrategy.effective == .hybridFocus && HideStrategy.available == [.hybridFocus, .raiseOnly],
          "旧值运行时走原生隐藏，设置只提供两种日用策略")
    check(!CurtainLook.wallpaper.effectsEnabled(reduceMotion: false) && !CurtainLook.glass.effectsEnabled(reduceMotion: false),
          "壁纸和毛玻璃不接收打字动效")
    check(CurtainLook.grid.effectsEnabled(reduceMotion: false) && CurtainLook.allCases.allSatisfy { !$0.effectsEnabled(reduceMotion: true) },
          "减弱动态或低电量时所有风格都停止打字动效")
}

do {
    func first(_ n: Int, _ d: Int, current: Bool = true) -> Int {
        QuickSwitchSelection.first(count: n, hasCurrent: current, direction: d)
    }
    check(first(5, 1) == 1 && first(5, -1) == 4, "从当前窗口首次正反向切换分别落在下一个和上一个")
    check(first(5, 1, current: false) == 0 && first(5, -1, current: false) == 4, "无当前项时从两端进入")
    check(first(1, -1) == 0 && first(2, -1) == first(2, 1), "少量窗口时反向首步不越界")
}

do {
    let f = FakeWindows(sampleWindows(both), both)
    let st = batchStage(f, "wave3-activation")
    let u = laptop.uuid
    st.freeFloatUnassigned = true
    st.applySlots([(u, StageSpec(.focus), [21], [:])])
    st.isSceneMember = { $0.id == 31 }
    var checked: [UInt32] = []
    st.activationHandler = { [weak st] w in
        checked.append(w.id)
        guard let st, w.id == 31 else { return false }
        return st.applySlots([(u, StageSpec(.focus), [31], [:])], switchingScene: true).contains(u)
    }
    check(st.focusChanged(31) == .promoted && checked == [31] && st.isOnStage(31),
          "开启未归类自由浮动后，点击已保存成员仍按归属切换场景")
    check(st.focusChanged(41) == .ignored && checked == [31, 41] && !st.isOnStage(41) && st.isOnStage(31),
          "查过归属仍未分类的窗口才留在舞台外")
    st.freeFloatUnassigned = false
    check(st.focusChanged(41) == .promoted && st.isOnStage(41), "关闭自由浮动后未分类窗口仍可上台")
}

do {
    let local = ContextResolver.member(ws.first { $0.id == 21 }!)
    let remote = ContextResolver.member(ws.first { $0.id == 11 }!)
    let one = ScenePlacement(displayUUID: laptop.uuid, displayIndex: 0, spec: StageSpec(.focus), members: [local])
    let two = ScenePlacement(displayUUID: external.uuid, displayIndex: 1, spec: StageSpec(.focus), members: [remote])
    var blank = WorkContext(id: "blank", name: "空桌面", emoji: "🫙", color: 0, members: [])
    blank.autoSolo = true
    blank.plan = [ScenePlacement(displayUUID: laptop.uuid, displayIndex: 0, spec: StageSpec(.focus), members: [])]
    check(blank.syncPlacement(one, firstWindowName: "微信", floatingApps: []) == .promoted
          && blank.autoSolo == nil && blank.name == "微信" && blank.members == [local] && blank.plan == [one],
          "主动新建空桌面放入首窗即转正式，保留原场景 ID 和计划")
    check(blank.syncPlacement(one, firstWindowName: nil, floatingApps: []) == .unchanged,
          "同一格局不重复回写")
    var historical = blank
    historical.autoSolo = true
    var split = one
    split.layout = .split
    check(historical.syncPlacement(split, firstWindowName: nil, floatingApps: []) == .updated && historical.autoSolo == true,
          "历史单窗只改变版式不冒充主动新桌")
    split.stacks = [[remote]]
    check(historical.syncPlacement(split, firstWindowName: nil, floatingApps: []) == .promoted && historical.autoSolo == nil,
          "历史单窗增加叠放成员也能成为正式场景")
    let linked = SceneCombo(name: "联动", emoji: "", parts: [.init(sceneID: "link", displayUUID: laptop.uuid, displayIndex: 0)], linked: true)
    let legacy = SceneCombo(name: "旧组合", emoji: "", parts: [.init(sceneID: "legacy", displayUUID: nil, displayIndex: 1)])
    let protected = SceneBook.protectedScenes(showing: [laptop.uuid: "show"], waking: [external.uuid: "wake"], combos: [linked, legacy])
    let oldScenes = ["show", "wake", "link", "legacy", "unused"].map { id -> WorkContext in
        var c = WorkContext(id: id, name: id, emoji: "", color: 0, members: [local])
        c.autoSolo = true
        return c
    }
    let cleanup = SceneBook.autoSoloCleanup(oldScenes + [blank], protecting: protected)
    check(cleanup.ids == ["unused"] && cleanup.skipped == 4,
          "只清理闲置旧临时场景，显示中、唤醒中、联动和历史组合受保护，正式首窗不计入")
    check(SceneBook.comboPlacements(solo) { _ in one } == nil, "单屏保存组合在写入前被拒绝")
    check(SceneBook.comboPlacements(both) { $0 == laptop.uuid ? one : nil } == nil, "双屏只有一屏有内容时拒绝组合")
    var empty = two
    empty.members = [.init(bundleID: "", title: "")]
    check(SceneBook.comboPlacements(both) { $0 == laptop.uuid ? one : empty } == nil, "占位空格不算有内容的第二块屏")
    check(SceneBook.comboPlacements(both) { $0 == laptop.uuid ? one : two } == [one, two], "两屏都有窗口时可生成完整组合快照")
}

do {
    let f = FakeWindows(sampleWindows(both), both)
    let store = Store(dir: tmp.appendingPathComponent("wave3-stash"))
    let stash = StashManager(actions: f, store: store)
    let st = StageManager(actions: f, stash: stash)
    st.verifyDelay = 0; st.promoteDelay = 0; st.settleDelay = 0
    st.applySlots([(laptop.uuid, StageSpec(.split), [21, 31], [:])])
    let w = f.wins.first { $0.id == 21 }!
    f.failFrame.insert(21)
    check(!st.putAside(w) && st.isOnStage(21) && !stash.isStashed(21), "手动停靠失败时不提前释放格子")
    f.failFrame.remove(21)
    check(st.putAside(w) && !st.isOnStage(21) && st.isOnStage(31) && !f.isHidden(w),
          "稍后处理仅释放所选窗口，不隐藏整个应用")
    let entry = stash.entry(21)!
    check(entry.isManual && StashManager(actions: f, store: store).entry(21) == entry,
          "手动稍后处理按原格式持久化，抽屉关闭时仍可找回")
    check(!st.restoreLater(entry, expectedPID: w.pid + 1) && stash.entry(21) == entry, "窗口进程变化时拒绝误恢复")
    f.failFrame.insert(21)
    check(!st.restoreLater(entry) && stash.entry(21) == entry, "恢复原位失败仍保留取回入口")
    f.failFrame.remove(21)
    check(st.restoreLater(entry, expectedPID: w.pid) && !stash.isStashed(21)
          && f.wins.first(where: { $0.id == 21 })?.frame == w.frame && f.log.last == "focus 21",
          "同一稍后条目重试后恢复原位并聚焦")
    check(!st.restoreLater(entry), "过期稍后条目不能再次取回")
    check(st.putAside(w) && f.hideApp(pid: w.pid, bundleID: w.bundleID) != nil, "稍后窗口可能随同应用被原生隐藏")
    let hiddenEntry = stash.entry(w.id)!
    let index = f.wins.firstIndex { $0.id == w.id }!
    f.wins[index].axAvailable = false
    check(!st.restoreLater(hiddenEntry) && !f.isHidden(w) && stash.entry(w.id) == hiddenEntry,
          "隐藏应用唤醒后尚无 AX 句柄时保留原记录")
    f.wins[index].axAvailable = true
    check(st.restoreLater(hiddenEntry) && !stash.isStashed(w.id), "AX 恢复后仍可取回手动稍后窗口")
}

do {
    let f = FakeWindows(sampleWindows(both), both)
    let stash = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("wave3-floating")))
    let st = StageManager(actions: f, stash: stash)
    st.verifyDelay = 0; st.promoteDelay = 0; st.settleDelay = 0
    st.hideStrategy = .raiseOnly
    let chrome = ws.first { $0.id == 11 }!, later = ws.first { $0.id == 12 }!
    let chat = ContextResolver.member(ws.first { $0.id == 21 }!)
    let top = ContextResolver.member(chrome)
    var plan = ScenePlacement(displayUUID: external.uuid, displayIndex: 1, spec: StageSpec(.focus), members: [top])
    plan.stacks = [[chat]]
    var scene = WorkContext(name: "浏览", emoji: "", color: 0, members: [top])
    scene.plan = [plan]
    st.applySlots([(external.uuid, plan.spec, [11], [11: [21]])])
    check(stash.stash(later), "同应用另一个窗口可以手动稍后处理")
    st.setFloating(chrome.bundleID, true, live: f.wins)
    check(!st.isOnStage(11) && st.locate(21) != nil && st.floatingApps.contains(chrome.bundleID),
          "手动开启永久随手仅释放当前窗口，底层窗口接住格子")
    check(stash.entry(later.id)?.isManual == true, "开启永久随手不会丢掉同应用的手动稍后记录")
    let visible = ScenePlacement(displayUUID: external.uuid, displayIndex: 1, spec: plan.spec, members: [chat])
    check(scene.syncPlacement(visible, firstWindowName: nil, floatingApps: st.floatingApps) == .unchanged
          && scene.plan == [plan] && scene.members == [top], "永久随手造成的缺席不改写原场景计划和叠放")
    check(scene.includesFloatingApp([chat.bundleID]), "压在栈底的永久随手成员同样受保护")
    st.setFloating(chrome.bundleID, false, live: f.wins)
    st.applySlots([(external.uuid, plan.spec, [11], [11: [21]])], switchingScene: true)
    check(!st.floatingApps.contains(chrome.bundleID) && st.locate(11) != nil && st.stackLocate(21) != nil,
          "取消永久随手后原场景仍能按计划恢复")
}

// MARK: - 固定工作区、显式保存和临时独享

do {
    let u = laptop.uuid, v = external.uuid
    let chrome = win(168, "Google Chrome", "com.google.Chrome", "工作", external.visible, both)
    let orca = win(51, "Orca", "com.orca", "Weft", laptop.visible, both)
    let f = FakeWindows([chrome, orca], both)
    let st = batchStage(f, "workspace-protection")
    func window(_ id: UInt32) -> WindowInfo { f.wins.first { $0.id == id }! }
    func workspace(_ w: WindowInfo, _ display: String) -> WorkContext {
        var c = WorkContext(id: "scene-\(w.id)", name: w.appName, emoji: "", color: 0, members: [ContextResolver.member(w)])
        c.home = both.role(of: display)
        c.plan = [ScenePlacement(displayUUID: display, displayIndex: display == u ? 0 : 1, spec: StageSpec(.focus), members: c.members)]
        return c
    }
    let original = [workspace(orca, u), workspace(chrome, v)]
    let local = original[0], remote = original[1]
    let library = Store(dir: tmp.appendingPathComponent("workspace-library"))
    let file = library.dir.appendingPathComponent("contexts.json")
    var db = ContextDB()
    db.contexts = original
    db.sceneOrder = [remote.id, local.id]
    db.lastShowing = ["laptop": local.id, "ext1": remote.id]
    check(library.save(db, "contexts.json"), "双屏固定工作区已写入隔离场景库")
    let bytes = try Data(contentsOf: file)
    let showing = [u: local.id, v: remote.id]
    var history = SceneHistory()
    st.applySlots([(u, StageSpec(.focus), [51], [:]), (v, StageSpec(.focus), [168], [:])], switchingScene: true)
    for (d, c) in [(u, local), (v, remote)] {
        st.rememberWorkspace(c, on: d, live: f.windows())
        history.record(c, on: d)
    }
    let before = st.stages, positions = f.frames(of: [51, 168])
    f.log.removeAll()
    check(st.throwTemporarily(chrome, to: laptop) && window(168).frame == SnapZones.frame(for: .full, in: laptop.visible, gap: st.gap)
          && f.log.last == "focus 168", "⌃⌥S 将 Chrome 168 临时铺满目标屏并聚焦")
    check(st.stages == before && st.workspaceOrigin(of: window(168))?.sceneID == remote.id
          && st.workspaceOrigin(of: window(168))?.display == v && window(51).frame == positions[51],
          "跨屏保留来源工作区、原屏格子和 Orca 专注尺寸")
    check(!st.snap(window(168), to: .rightHalf, on: laptop) && window(168).frame.width == 741
          && st.stages == before && !st.settle(released: true), "临时跨屏后继续贴合只改 Chrome 几何，不把 Orca 拆成左右栏")
    check(st.liveSpec(on: v) == nil, "窗口暂时在他屏时禁止把源屏的残缺布局存回")
    var empty = remote.plan![0], split = local.plan![0]
    empty.members = []
    split.layout = .split
    split.members += remote.members
    for (i, pl) in [(1, empty), (0, split)] {
        let change = db.contexts[i].syncPlacement(pl, firstWindowName: nil, floatingApps: [])
        if change != .unchanged { library.save(db, "contexts.json") }
    }
    check(db.contexts == original && (try? Data(contentsOf: file)) == bytes,
          "后续同步拒绝源屏空计划和目标屏 split，contexts.json 保持逐字节相同")
    let recalled = st.recallable(remote.id, on: v, live: f.windows())
    check(!st.canPlaceLocally([168], on: v, live: f.windows()) && recalled == [168]
          && st.canPlaceLocally([168], on: v, live: f.windows(), recalling: recalled)
          && !st.canPlaceLocally([51, 168], on: v, live: f.windows(), recalling: recalled),
          "只有显式复原能跨屏召回原成员，其他工作区的窗口仍受保护")
    var reused = window(168)
    reused.pid += 1
    check(st.workspaceOrigin(of: reused) == nil && st.recallable(remote.id, on: v, live: [reused]).isEmpty,
          "窗口号被别的进程复用时不能按旧身份跨屏召回")
    func restore(_ c: WorkContext, on d: String) -> Bool {
        let pl = c.plan![0]
        let ids = ContextResolver.resolveAll([pl.members], in: f.windows()).windows[0]
        let applied = st.applySlots([(d, pl.spec, ids, [:])], switchingScene: true, keepOthers: true, restoring: [d: c.id])
        guard applied.contains(d) else { return false }
        st.rememberWorkspace(c, on: d, live: f.windows())
        st.heal(on: applied)
        return true
    }
    f.log.removeAll()
    check(restore(remote, on: v) && st.stages == before && f.frames(of: [51, 168]) == positions && window(168).displayUUID == v,
          "⌃⌥R 按保存的专注版式把缩小的 Chrome 168 抓回扩展屏并还原精确尺寸")
    check(!f.log.contains(where: { $0.hasPrefix("frame 51 ") || $0 == "focus 51" }), "单屏复原不对另一屏发出布局和聚焦操作")
    let other = ws.first { $0.id == 31 }!
    f.wins.append(other)
    check(st.snap(other, to: .leftSixty, on: laptop) && st.stages[u]?.spec == StageSpec(.split, ratio: 0.6),
          "兼容分屏只更新实时格子和比例")
    let liveSplit = ScenePlacement(displayUUID: u, displayIndex: 0, spec: st.liveSpec(on: u)!,
                                   members: [ContextResolver.member(other)] + local.members)
    check(db.contexts[0].syncPlacement(liveSplit, firstWindowName: nil, floatingApps: []) == .unchanged
          && db.contexts[0] == local && restore(local, on: u) && st.stages[u] == before[u],
          "分屏后的其他舞台操作不自动写回，复原可撤掉临时格子")
    let plan = st.planInsert(168, display: u, at: laptop.visible.center)!
    check(st.insert(window(168), plan: plan) && st.stages[v]?.windows.isEmpty == true, "模拟手拖把源屏最后一窗插入他屏")
    check(SceneBook.autoSolosAfterMove(168, from: v, contexts: db.contexts, showing: showing) == nil
          && db.contexts[1].members == remote.members && db.contexts[1].plan == remote.plan,
          "settleMovedAway 保留正式场景的唯一成员、原计划和屏幕归属")
    var legacy = remote
    legacy.autoSolo = true
    check(SceneBook.autoSolosAfterMove(168, from: v, contexts: [legacy], showing: showing) == [legacy.id],
          "旧自动场景仍按原策略收尾")
    let dragged = st.stages
    f.failFrame.insert(168)
    check(!restore(remote, on: v) && st.stages == dragged, "跨屏召回写入失败不提前释放另一屏的实时格子")
    f.failFrame.removeAll()
    check(restore(remote, on: v) && st.stages[v] == before[v] && st.stages[u]?.windows == [51]
          && window(168).frame == positions[168] && window(51).frame == positions[51],
          "手拖后可从另一屏实时格子召回，Orca 不再留半屏或重复成员")

    _ = st.snap(window(51), to: .rightHalf, on: laptop)
    let savedFrame = window(51).frame
    let observed = st.liveSpec(on: u)!
    check(observed.relativeFrames != nil && (try? Data(contentsOf: file)) == bytes, "读取单窗半屏实际几何不会触发保存")
    db.contexts[0].plan = [ScenePlacement(displayUUID: u, displayIndex: 0, spec: observed, members: local.members)]
    check(library.save(db, "contexts.json") && library.load(ContextDB.self, "contexts.json")?.contexts[1] == remote,
          "显式保存仅改变所选屏工作区，另一屏计划原样保留")
    let saved = library.load(ContextDB.self, "contexts.json")!.contexts[0]
    st.acceptSavedGeometry(observed, on: u)
    st.heal(on: [u])
    check(window(51).frame == savedFrame, "保存后的实时格子对齐也使用新几何")
    _ = st.snap(window(51), to: .full, on: laptop)
    check(restore(saved, on: u) && window(51).frame == savedFrame, "显式保存的单窗贴合在重读后按像素复原")
    var reset = saved.plan![0]
    reset.layout = .full
    check(reset.spec.relativeFrames == nil, "显式切换版式后清除旧自由几何")
    let custom = CGRect(x: 81, y: 120, width: 945, height: 620)
    _ = f.setFrame(51, custom)
    check(StageGeometry.frames(st.liveSpec(on: u)!, in: laptop.visible, gap: st.gap).first == custom,
          "自由拖窗后的显式快照保留实际位置和尺寸")
    _ = st.throwTemporarily(window(168), to: laptop)
    let restored = st.applySlots([(u, saved.plan![0].spec, [51], [:]), (v, remote.plan![0].spec, [168], [:])],
                                 switchingScene: true, restoring: showing)
    st.heal(on: restored)
    check(restored == [u, v] && window(51).frame == savedFrame && window(168).frame == positions[168],
          "全部复原将两屏分别恢复成显式更新后的半屏和原专注版式")
    _ = st.throwTemporarily(window(168), to: laptop)
    f.hidden.insert(AppInstance(pid: chrome.pid, bundleID: chrome.bundleID))
    check(st.wakeHiddenMembers(remote.id, on: v, members: remote.members, ids: [168], live: f.windows(),
                              keepOthers: true, restoringWorkspace: true)
          && st.pendingScenes[v].map { st.pendingReady($0, on: v, ids: [168], live: f.windows()) } == true
          && restore(remote, on: v) && st.pendingScenes[v] == nil && window(168).frame == positions[168],
          "显式复原跨屏成员在延迟解隐藏之后仍能通过身份核对并归位")
    check(history.workspace(on: u, showing: showing, previous: remote.id, roleScene: nil, contexts: original) == local
          && history.workspace(on: u, showing: [:], previous: local.id, roleScene: nil, contexts: original) == local
          && history.workspace(on: u, showing: [:], previous: nil, roleScene: nil, contexts: original) == local,
          "复原依次识别当前关联、临时独享前和最近正式工作区")
    check(SceneHistory().workspace(on: u, showing: [:], previous: nil, roleScene: local.id, contexts: original) == local
          && SceneHistory().workspace(on: v, showing: showing, previous: nil, roleScene: nil, contexts: [legacy]) == nil,
          "会话历史为空可按角色找回，旧自动场景不能充当正式工作区")

    let initial = db.contexts
    let prevBytes = try Data(contentsOf: file)
    st.tempFloatingBundles.insert(other.bundleID)
    check(st.workspaceDisplay(for: other) == u && st.beginTempSolo(other, on: u, previousSceneID: local.id, focused: true)
          && st.tempSoloSessions[u]?.prevSceneID == local.id && st.tempSoloSessions[u]?.windowID == other.id
          && st.stages[u]?.spec.layout == .full, "临时悬浮窗口可主动独享本屏，记录原正式工作区与临时窗口身份")
    check(st.tempFloatingBundles.contains(other.bundleID) && st.stages[v] == before[v] && (try? Data(contentsOf: file)) == prevBytes,
          "临时独享保留浮动偏好、他屏和磁盘蓝图")
    check(restore(saved, on: u) && st.tempSoloSessions[u] == nil && window(51).frame == savedFrame,
          "临时独享窗口仍开启时 ⌃⌥R 也能恢复原工作区")
    st.beginTempSolo(other, on: u, previousSceneID: saved.id, focused: true)
    st.refillAllowed = { _, _ in false }
    f.wins.removeAll { $0.id == other.id }
    st.reconcile()
    let session = st.restorableTemp(on: u, live: f.windows())
    check(session?.prevSceneID == saved.id && st.canRestore([51], on: u, live: f.windows())
          && restore(saved, on: u) && st.tempSoloSessions[u] == nil && window(51).frame == savedFrame
          && (try? Data(contentsOf: file)) == prevBytes, "确认独享窗口关闭后安全回到原布局，不产生持久化写入")

    let fresh = win(55, "Orca", "com.orca", "新窗口", CGRect(x: 90, y: 105, width: 820, height: 611), both)
    f.wins.append(fresh)
    let oldStages = st.stages
    var writes = 0
    f.failFrame.insert(fresh.id)
    check(st.createStandaloneWorkspace(fresh, on: u, contexts: initial) { _ in writes += 1; return true } == nil
          && writes == 0 && st.stages == oldStages, "⌃⌥N 目标窗口 AX 写入失败不新建空壳场景")
    f.failFrame.removeAll()
    check(st.createStandaloneWorkspace(fresh, on: u, contexts: initial) { _ in false } == nil
          && window(55).frame == fresh.frame && st.stages == oldStages, "独立工作区保存失败回滚原窗口尺寸和舞台")
    var stale = fresh
    stale.frame = external.visible
    stale.displayUUID = v
    check(st.createStandaloneWorkspace(stale, on: v, contexts: initial) { _ in true } == nil
          && st.workspaceDisplay(for: stale) == u, "创建时重查窗口实际中心，禁止在非所在屏创建")
    var recycled = fresh
    recycled.pid += 1
    check(st.createStandaloneWorkspace(recycled, on: u, contexts: initial) { _ in true } == nil
          && !st.beginTempSolo(recycled, on: u, previousSceneID: local.id, focused: true)
          && st.stages == oldStages, "编号复用时独立、独享都不能接管另一进程的窗口")
    let created = st.createStandaloneWorkspace(fresh, on: u, contexts: initial) { c in
        db.contexts.append(c)
        db.sceneOrder = SceneOrder(db.contexts, ids: db.sceneOrder).ids
        return library.save(db, "contexts.json")
    }
    let reopened = library.load(ContextDB.self, "contexts.json")!
    check(created?.autoSolo == nil && created?.home == "laptop" && created?.name == "Orca 2"
          && created?.plan?.count == 1 && created?.plan?.first?.spec == StageSpec(.full)
          && created?.members == [ContextResolver.member(fresh)], "⌃⌥N 创建去重命名的正式单屏工作区")
    let entries = SceneOrder(reopened.contexts, ids: reopened.sceneOrder).entries(inRole: "laptop") { _ in .ready }
    check(reopened.sceneOrder == [remote.id, local.id, created?.id ?? ""] && entries.last?.number == 2
          && entries.last?.id == created?.id && Array(reopened.contexts.dropLast()) == initial,
          "新工作区追加到本屏编号末尾，原场景顺序、成员和蓝图完整")
    check(st.stages[u]?.windows == [55] && st.stages[u]?.spec.layout == .full && st.stages[v] == before[v]
          && f.log.last == "focus 55", "新建成功立即切到独立工作区并聚焦，另一屏不动")
    check(WeftSettings().freeFloatUnassigned, "新设置默认让未归类软件浮在固定工作区上")
} catch { check(false, "固定工作区场景库测试失败：\(error)") }

// MARK: 息屏唤醒/外接屏重连导致 Space ID 变更时的自愈（绝不让外接屏永久卡在 away 导致场景全部消失）
do {
    let f = FakeWindows(sampleWindows(both), both)
    f.spaces = ["LAPTOP": 3, "DELL": 715]
    f.existingSpaces = ["LAPTOP": [3], "DELL": [715]]
    let sm = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("space-rebind")))
    let st = StageManager(actions: f, stash: sm)
    st.hideStrategy = .hybridFocus; st.verifyDelay = 0
    _ = st.applySlots([
        (display: "LAPTOP", spec: StageSpec(.focus), slots: [21], stacks: [:]),
        (display: "DELL", spec: StageSpec(.full), slots: [11], stacks: [:]),
    ], switchingScene: true)
    check(st.awayDisplays().isEmpty, "初始双屏均在各自舞台桌面")
    // 1. 用户真的切去了外接屏的第 2 个系统桌面（旧 715 仍存在）→ 必须识别为 away
    f.spaces["DELL"] = 716
    f.existingSpaces["DELL"] = [715, 716]
    check(st.awayDisplays() == ["DELL"], "旧 Space 仍存在时切到新桌面正确判为 away")
    // 2. 息屏唤醒后系统销毁旧 715 并重建单桌面 718（715 不复存在）→ 自动重新绑定 718，绝不卡死在 away
    f.spaces["DELL"] = 718
    f.existingSpaces["DELL"] = [718]
    check(st.awayDisplays().isEmpty, "旧 Space 已销毁时自动重绑新桌面，不再误判为 away")
    let pl = ScenePlacement(displayUUID: "DELL", displayIndex: 1, spec: StageSpec(.full),
                            members: [ContextResolver.member(f.wins.first { $0.id == 11 }!)])
    let avail = st.sceneAvailability(pl, ids: [11], on: "DELL", live: f.windows(), away: st.awayDisplays().contains("DELL"))
    check(avail == .ready, "自动重绑后外接屏场景立刻恢复 .ready（不再全部变成 .otherSpace 消失）")
    // 3. 原生全屏 App 时即使只有新 Space ID 也正确判为 away
    f.fullscreenSet = ["DELL"]
    check(st.awayDisplays() == ["DELL"], "原生全屏 App 时仍正确暂停该屏舞台")
}

// MARK: - 重启后多 Profile 浏览器窗口认领回归测试
do {
    let p1 = ContextResolver.parseBrowserTitle("总览 · Harbor NAS - Google Chrome - Arthur")
    check(p1.isBrowser && p1.body == "总览 · Harbor NAS" && p1.profile == "Arthur", "解析 Chrome 多 Profile 标题 \(p1)")
    let p2 = ContextResolver.parseBrowserTitle("工作 - Google Chrome")
    check(p2.isBrowser && p2.body == "工作" && p2.profile == nil && p2.leadingSegment == "工作", "解析单 Profile Chrome 标题 \(p2)")
    let p3 = ContextResolver.parseBrowserTitle("(3) 工作 - 属于“✅Claude”群组 - Google Chrome - ahui")
    check(p3.isBrowser && p3.body == "工作 - 属于“✅Claude”群组" && p3.profile == "ahui" && p3.leadingSegment == "工作", "解析带未读数与命名窗口前缀的 Chrome 标题 \(p3)")
    let p4 = ContextResolver.parseBrowserTitle("api.ipify.org - Brave - 个人")
    check(p4.isBrowser && p4.body == "api.ipify.org" && p4.profile == "个人", "解析 Brave 多 Profile 标题 \(p4)")
    let p5 = ContextResolver.parseBrowserTitle("总览 - Google Chrome - Arthur - Work")
    check(p5.isBrowser && p5.body == "总览" && p5.profile == "Arthur - Work", "支持 Profile 名内含连字符 \(p5)")
    check(ContextResolver.titleSimilarity("个人 - Google Chrome - ahui", "设置 - Google Chrome - Arthur") == 0,
          "不同 Profile 相似度必须为 0，不能被 - Google Chrome - 抬高到 >0.6")
    check(ContextResolver.titleSimilarity("新标签页 - Google Chrome - a", "工作 - Google Chrome") < 0.6,
          "去掉浏览器后缀后无关标签页相似度低于阈值")

    let chrome = "com.google.Chrome"
    let M = { (t: String, id: UInt32) in WorkContext.Member(bundleID: chrome, title: t, lastWindowID: id) }
    // 精确复现电脑重启后的 4 个 Chrome 场景 + 4 个新窗口 ID（Arthur (ipsos.com) 尚未打开）
    let groups: [[WorkContext.Member]] = [
        [M("设置 - Google Chrome - Arthur", 30842), M("Antigravity - Google Chrome - a", 30750)], // Chrome · AI相关（含叠放）
        [M("工作 - Google Chrome", 168)],                                                          // Google Chrome · 工作
        [M("Google Antigravity Auth Success - Google Chrome - Arthur (ipsos.com)", 25003)],       // Chrome Ipsos（未开）
        [M("个人 - Google Chrome - ahui", 161)],                                                   // Google Chrome 个人
    ]
    let liveAfterReboot = [
        win(459, "Google Chrome", chrome, "工作 - 属于“✅Claude”群组 - Google Chrome - ahui", CGRect(x: 0, y: 0, width: 1200, height: 900), solo, z: 0),
        win(443, "Google Chrome", chrome, "新标签页 - Google Chrome - a", CGRect(x: 0, y: 0, width: 1200, height: 900), solo, z: 1),
        win(472, "Google Chrome", chrome, "总览 · Harbor NAS - Google Chrome - Arthur", CGRect(x: 0, y: 0, width: 1200, height: 900), solo, z: 2),
        win(456, "Google Chrome", chrome, "个人 - Google Chrome - ahui", CGRect(x: 0, y: 0, width: 1200, height: 900), solo, z: 3),
    ]
    let r = ContextResolver.resolveAll(groups, in: liveAfterReboot)
    check(r.windows[0] == [472, 443] && r.strong[0] == [true, true], "重启换标签页后 AI相关 精准找回 Arthur(472) + a(443) \(r.windows[0])")
    check(r.windows[1] == [459] && r.strong[1] == [true], "工作场景精准认回带群组后缀的 工作(459)，不再误抢 a/个人 \(r.windows[1])")
    check(r.windows[2] == [nil] && r.strong[2] == [false], "未打开的 Ipsos Profile 保持休眠，绝不抢走其他账号窗口 \(r.windows[2])")
    check(r.windows[3] == [456] && r.strong[3] == [true], "个人场景精准认回 个人(456) \(r.windows[3])")

    // 同一 Profile (ahui) 下两扇命名窗口重启后同时换了标签页：仍各自精准归位
    let sameProfileGroups = [
        [M("工作 - 旧文档 - Google Chrome - ahui", 101)],
        [M("个人 - 旧视频 - Google Chrome - ahui", 102)],
    ]
    let sameProfileLive = [
        win(601, "Google Chrome", chrome, "个人 - 哔哩哔哩 - Google Chrome - ahui", CGRect(x: 0, y: 0, width: 1200, height: 900), solo, z: 0),
        win(602, "Google Chrome", chrome, "工作 - 属于“✅Claude”群组 - Google Chrome - ahui", CGRect(x: 0, y: 0, width: 1200, height: 900), solo, z: 1),
    ]
    let rs = ContextResolver.resolveAll(sameProfileGroups, in: sameProfileLive)
    check(rs.windows == [[602], [601]] && rs.strong == [[true], [true]], "同 Profile 两扇命名窗口换标签后各自归位 \(rs.windows)")

    // 经 HabitTracker.normalize 去掉 - Google Chrome 后的旧记录（仅剩 "工作"），也能认回 live 命名窗口
    let normWork = ContextResolver.resolveAll([[M("工作", 168)]], in: liveAfterReboot)
    check(normWork.windows[0] == [459] && normWork.strong[0] == [true], "规范化去掉后缀的命名窗口标题仍能强认回 \(normWork.windows[0])")

    // Ipsos Profile 稍后打开时自动精准认入 Chrome Ipsos，不干扰另外 3 个场景
    let withIpsos = liveAfterReboot + [
        win(510, "Google Chrome", chrome, "Outlook 邮箱 - Google Chrome - Arthur (ipsos.com)", CGRect(x: 0, y: 0, width: 1200, height: 900), solo, z: 4)
    ]
    let r2 = ContextResolver.resolveAll(groups, in: withIpsos)
    check(r2.windows == [[472, 443], [459], [510], [456]] && r2.strong == [[true, true], [true], [true], [true]],
          "Ipsos 打开后 4 个 Chrome 场景 5 扇窗全部精准强匹配 \(r2.windows)")

    // 两个场景共同引用同一个单窗 Profile（Arthur）：第二个场景可弱共享，且绝不跨 Profile 抢走别的窗口
    let sharedProfile = ContextResolver.resolveAll(
        [[M("设置 - Google Chrome - Arthur", 1)], [M("文档 - Google Chrome - Arthur", 2)]],
        in: liveAfterReboot
    )
    check(sharedProfile.windows == [[472], [472]] && sharedProfile.strong == [[true], [false]],
          "同单窗 Profile 被两个场景共用时稳定共享 472，不乱抢其他 Profile \(sharedProfile.windows)")
}

// MARK: - 场景写入回滚日志精确诊断回归测试
do {
    let f = FakeWindows(sampleWindows(both), both)
    let sm = StashManager(actions: f, store: Store(dir: tmp.appendingPathComponent("rollback-diag")))
    let st = StageManager(actions: f, stash: sm)
    st.verifyDelay = 0
    var logs: [String] = []
    st.log = { logs.append($0) }
    _ = st.applySlots([(display: "LAPTOP", spec: StageSpec(.focus), slots: [31], stacks: [:])], switchingScene: true)
    // 1. setFrame 失败时日志必须带出具体窗口号和 bundleID
    f.failFrame = [21]
    logs.removeAll()
    let applied1 = st.applySlots([(display: "LAPTOP", spec: StageSpec(.focus), slots: [21], stacks: [:])], switchingScene: true)
    check(applied1.isEmpty && logs.contains { $0.contains("场景写入失败") && $0.contains("#21") && $0.contains("com.tencent.xinWeChat") },
          "setFrame 失败回滚日志包含窗口 ID 与 bundleID：\(logs)")
    // 2. unhideApp 失败且进程依然隐藏时日志明确报恢复隐藏失败并回滚
    f.failFrame = []
    let wx = f.wins.first { $0.id == 21 }!
    let wxApp = AppInstance(pid: wx.pid, bundleID: wx.bundleID)
    f.hidden.insert(wxApp)
    f.failUnhide = [wx.pid]
    logs.removeAll()
    let applied2 = st.applySlots([(display: "LAPTOP", spec: StageSpec(.focus), slots: [21], stacks: [:])], switchingScene: true)
    check(applied2.isEmpty && logs.contains { $0.contains("恢复隐藏失败") && $0.contains("#21") },
          "恢复隐藏失败回滚日志明确记录原因：\(logs)")
    // 3. beforeCommit 拒绝时日志明确报提交前校验未通过
    f.failUnhide = []
    f.hidden.removeAll()
    logs.removeAll()
    let applied3 = st.applySlots([(display: "LAPTOP", spec: StageSpec(.focus), slots: [21], stacks: [:])],
                                 switchingScene: true, beforeCommit: { false })
    check(applied3.isEmpty && logs.contains { $0.contains("提交前校验未通过") },
          "beforeCommit 拒绝时明确记录回滚原因：\(logs)")
}

print("\n离线测试：\(passes) 通过，\(failures) 失败")

// MARK: - 在线测试：真实模型 + 假窗口（weft-selftest --live [model]）

if CommandLine.arguments.contains("--live") {
    let model = CommandLine.arguments.drop(while: { $0 != "--live" }).dropFirst().first ?? "auto/glm-5.3-flash"
    let cfg = AIConfig(provider: "magpie", baseURL: AIConfig.magpieBaseURL, model: model)
    let sem = DispatchSemaphore(value: 0)
    Task {
        do {
            let models = try await ModelDiscovery.listModels(baseURL: cfg.baseURL)
            print("Magpie 模型数：\(models.count)，支持工具调用：\(models.filter(\.supportsTools).count)")
            let cases: [(String, (FakeWindows) -> Bool)] = [
                ("把 GitHub 那个 Chrome 窗口放到主屏左半边，iTerm 放右半边", { f in
                    let gh = f.wins.first { $0.id == 11 }!.frame, it = f.wins.first { $0.id == 31 }!.frame
                    return gh == CGRect(x: 0, y: 33, width: 756, height: 949) && it == CGRect(x: 756, y: 33, width: 756, height: 949)
                }),
                ("把所有 Chrome 窗口在外接显示器上平铺成三列", { f in
                    let xs = f.wins.filter { $0.bundleID == "com.google.Chrome" }.map(\.frame.minX).sorted()
                    return xs.count == 3 && xs.allSatisfy { $0 >= 1512 } && Set(xs).count == 3
                }),
                ("我要专注写代码，把聊天软件都最小化", { f in
                    f.wins.first { $0.id == 21 }!.isMinimized && f.wins.first { $0.id == 41 }!.isMinimized
                    && !f.wins.first { $0.id == 31 }!.isMinimized
                }),
            ]
            var ok = 0
            for (instruction, verify) in cases {
                let f = FakeWindows(sampleWindows(both), both)
                let a = WindowAgent(config: cfg, actions: f)
                a.onEvent = { print("   \($0)") }
                let t0 = Date()
                let answer = try await a.run(instruction)
                let pass = verify(f)
                if pass { ok += 1 }
                print("\(pass ? "✓" : "✗") 「\(instruction)」 \(String(format: "%.1fs", Date().timeIntervalSince(t0)))\n   模型：\(answer)")
            }
            // AI 整理（分组）
            let org = Organizer(config: cfg)
            let t1 = Date()
            let advice = try await org.propose(Organizer.Input(windows: sampleWindows(both), profile: both, coUsage: [(11, 31, 6)],
                                                               minutes: [:], lastUsedDays: [:], desktops: [:], redact: []))
            let props = advice.proposals
            for p in props { print("   \(p.emoji) \(p.name)：\(p.windowIDs) — \(p.reason) \(p.scenes.map { "屏\($0.displayIndex) \($0.spec.layout.title)" })") }
            let devGroup = props.first { Set($0.windowIDs).isSuperset(of: [11, 31]) }
            let chat = props.first { $0.windowIDs.contains(21) }
            let orgOK = devGroup != nil && chat.map { !$0.windowIDs.contains(11) } ?? true
            if orgOK { ok += 1 }
            print("\(orgOK ? "✓" : "✗") AI 整理分组 \(String(format: "%.1fs", Date().timeIntervalSince(t1)))")
            // AI 排布
            let t2 = Date()
            let opts = try await Arranger(config: cfg).propose(ArrangeInput(
                windows: sampleWindows(both), profile: both, focused: 31, recent: [31, 11, 12, 21], coUsage: [(11, 31, 6)],
                contexts: [("Weft 开发", [11, 31])], redact: []))
            for o in opts {
                print("   ▸ \(o.name)：\(o.summary)")
                for sc in o.scenes { print("     屏 \(sc.displayIndex) \(sc.spec.layout.title) \(sc.spec.ratioLabel) → \(sc.windowIDs)") }
            }
            let arrOK = !opts.isEmpty && opts.contains { o in o.scenes.contains { Set($0.windowIDs).isSuperset(of: [31]) } }
            if arrOK { ok += 1 }
            print("\(arrOK ? "✓" : "✗") AI 排布 \(opts.count) 套方案 \(String(format: "%.1fs", Date().timeIntervalSince(t2)))")
            print("在线测试（\(model)）：\(ok)/\(cases.count + 2) 通过")
            if ok < cases.count + 2 { failures += 1 }
        } catch {
            print("在线测试失败：\(error)")
            failures += 1
        }
        sem.signal()
    }
    sem.wait()
}

try? FileManager.default.removeItem(at: tmp)
exit(failures == 0 ? 0 : 1)
