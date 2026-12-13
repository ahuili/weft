import Foundation

/// 单独一个修饰键（区分左右）。双击触发用。
public enum ModKey: String, Codable, CaseIterable {
    case rightOption, leftOption, rightCommand, leftCommand, leftControl, rightControl, leftShift, rightShift

    /// flagsChanged 事件里的 keyCode
    public var keyCode: UInt16 {
        switch self {
        case .leftOption: return 58
        case .rightOption: return 61
        case .leftCommand: return 55
        case .rightCommand: return 54
        case .leftControl: return 59
        case .rightControl: return 62
        case .leftShift: return 56
        case .rightShift: return 60
        }
    }

    public var symbol: String {
        switch self {
        case .leftOption: return "左 ⌥"
        case .rightOption: return "右 ⌥"
        case .leftCommand: return "左 ⌘"
        case .rightCommand: return "右 ⌘"
        case .leftControl: return "左 ⌃"
        case .rightControl: return "右 ⌃"
        case .leftShift: return "左 ⇧"
        case .rightShift: return "右 ⇧"
        }
    }

    /// 冲突风险说明（给引导页用）
    public var note: String {
        switch self {
        case .rightOption: return "几乎没有软件占用，推荐"
        case .rightCommand: return "很少被占用；如果你用右 ⌘ 切输入法就别选"
        case .leftOption: return "Alfred、部分 IDE 也用双击 ⌥"
        case .leftCommand: return "打字时容易误触"
        case .leftControl, .rightControl: return "Mac 键盘一般只有左 ⌃"
        case .leftShift, .rightShift: return "JetBrains 系 IDE 的「随处搜索」占用了双击 ⇧"
        }
    }
}

/// 一个组合键。modifiers 用 Carbon 的位（cmdKey=0x100, shiftKey=0x200, optionKey=0x800, controlKey=0x1000）
public struct KeyCombo: Codable, Equatable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var display: String
    public init(keyCode: UInt32, modifiers: UInt32, display: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.display = display
    }

    public static let cmd: UInt32 = 0x100, shift: UInt32 = 0x200, option: UInt32 = 0x800, control: UInt32 = 0x1000
    public static let optionTab = KeyCombo(keyCode: 48, modifiers: option, display: "⌥ Tab")
}

public enum Trigger: Codable, Equatable {
    case doubleTap(ModKey)
    case combo(KeyCombo)
    case off

    public var display: String {
        switch self {
        case .doubleTap(let k): return "双击 \(k.symbol)"
        case .combo(let c): return c.display
        case .off: return "未设置"
        }
    }
}

public enum ShelfEdge: String, Codable, CaseIterable { case left, right, off }

/// 舞台模式的背景幕布风格：支持按场景自动适配、赛博脉冲、星空流星雨、萤火微尘、静谧飘雪、赛博细雨、樱花微瓣、流光呼吸、聚焦聚光灯、科技点阵、极光剧场、纯净壁纸、毛玻璃。
public enum CurtainLook: String, Codable, CaseIterable {
    case auto       // 🪄 按当前场景自动适配
    case cyber      // ⚡️ 赛博脉冲（敲字越快发光越强、电火花与霓虹扫光）
    case meteor     // 🌠 星空流星雨（深空星海 + 明亮斜掠流星，打字或切场景触发流星爆发）
    case firefly    // ✨ 萤火微尘（温暖微光萤火漂浮呼吸，治愈不挡视线）
    case snow       // ❄️ 静谧飘雪（轻盈虚化微雪随风缓落，专注不挡文字）
    case rain       // 🌧 赛博细雨（极细半透明雨丝斜落，深夜 Lo-Fi 编程氛围）
    case petals     // 🌸 樱花微瓣（轻透樱瓣旋转缓飘，诗意轻松不打扰）
    case aura       // 🌈 流光呼吸（提取当前 App 主题色，动态流动光晕 + 敲字增亮）
    case spotlight  // 🔦 聚焦聚光灯（周围压暗、当前窗口柔和锁焦）
    case grid       // 🧭 科技点阵（极客蓝图点阵 + 四角发光准星 + 敲字脉冲）
    case stage      // 🎭 极光剧场（流动北极光色带 + 角落场景名与专注时长水印）
    case wallpaper  // 🖼 纯净壁纸（克制无前景特效）
    case glass      // 🌫 经典毛玻璃（全屏磨砂无前景特效）

    public var title: String {
        switch self {
        case .auto: return "按场景自动适配"
        case .cyber: return "赛博脉冲 · 敲字发光"
        case .meteor: return "星空流星雨"
        case .firefly: return "萤火微尘"
        case .snow: return "静谧飘雪"
        case .rain: return "赛博细雨"
        case .petals: return "樱花微瓣"
        case .aura: return "流光呼吸"
        case .spotlight: return "聚焦聚光灯"
        case .grid: return "科技点阵"
        case .stage: return "极光剧场"
        case .wallpaper: return "纯净壁纸"
        case .glass: return "经典毛玻璃"
        }
    }

    public var emoji: String {
        switch self {
        case .auto: return "🪄"
        case .cyber: return "⚡️"
        case .meteor: return "🌠"
        case .firefly: return "✨"
        case .snow: return "❄️"
        case .rain: return "🌧"
        case .petals: return "🌸"
        case .aura: return "🌈"
        case .spotlight: return "🔦"
        case .grid: return "🧭"
        case .stage: return "🎭"
        case .wallpaper: return "🖼"
        case .glass: return "🌫"
        }
    }

    public var note: String {
        switch self {
        case .auto: return "代码/终端自动切赛博脉冲（敲字发光）、浏览器/文档切星空流星雨、聊天切流光呼吸、其余切极光剧场；也可在场景工坊为单个场景指定背景"
        case .cyber: return "专为编程打造：跟随敲字节奏实时增亮主窗口边框与柔和边灯，手速越快越炽热并迸发细碎电火花（绝不记录按键内容）"
        case .meteor: return "深邃星空 + 明亮半透明流星斜掠屏幕（100% 穿透不挡点击），切场景或连续打字时触发流星雨爆发"
        case .firefly: return "温暖金绿萤火光点在屏幕上悠闲漂浮呼吸，治愈安静、完全不挡文字与点击"
        case .snow: return "极轻盈虚化微雪随微风缓缓飘落，冬季深夜专注氛围，100% 鼠标穿透"
        case .rain: return "极细半透明霓虹雨丝斜落屏幕，Lo-Fi 雨夜写代码氛围，绝不遮挡内容"
        case .petals: return "轻透淡粉樱花微瓣随微风旋转缓飘，轻松诗意、100% 穿透不打扰工作"
        case .aura: return "自动提取当前窗口 App 主题色，流动呼吸光晕 + 柔和屏幕边灯，打字时同步脉动"
        case .spotlight: return "周围柔和压暗，只把当前聚焦主窗口打上细腻描边与聚光灯，分屏一眼锁焦"
        case .grid: return "深色极客点阵画布 + 当前主窗口四角发光 HUD 准星，打字时微微脉冲"
        case .stage: return "柔和流动北极光背景 + 留白角落场景名与本次专注时长"
        case .wallpaper: return "透出你的原版壁纸，关闭所有前景灯效，最清爽克制"
        case .glass: return "全屏磨砂毛玻璃盖住桌面图标，关闭所有前景灯效，极致安静"
        }
    }

    /// 在解析单屏实际风格后使用，静态背景和节能模式都无需接收敲字脉冲。
    package func effectsEnabled(reduceMotion: Bool) -> Bool {
        !reduceMotion && self != .glass && self != .wallpaper
    }

    /// 供「按场景自动适配」根据场景名称/成员 App 智能挑选最搭的实际渲染风格
    public static func resolveAuto(sceneName: String?, bundleIDs: [String], focusedBundleID: String?) -> CurtainLook {
        let lowerName = (sceneName ?? "").lowercased()
        let allBundles = (bundleIDs + [focusedBundleID].compactMap { $0 }).map { $0.lowercased() }

        let codeHints = ["vscode", "code", "ghostty", "iterm", "terminal", "tabby", "xcode", "cursor", "windsurf", "codex", "orca", "dsh", "herdr", "jetbrains", "warp"]
        if lowerName.contains("代码") || lowerName.contains("终端") || lowerName.contains("code") || lowerName.contains("dev")
            || allBundles.contains(where: { b in codeHints.contains { b.contains($0) } }) {
            return .cyber
        }
        let chatHints = ["wechat", "wework", "dingtalk", "telegram", "lark", "slack", "teams", "discord", "qq"]
        if lowerName.contains("消息") || lowerName.contains("聊天") || lowerName.contains("微信") || lowerName.contains("钉钉")
            || allBundles.contains(where: { b in chatHints.contains { b.contains($0) } }) {
            return .aura
        }
        let browserOrDocHints = ["chrome", "brave", "safari", "arc", "firefox", "macdown", "obsidian", "notion", "yinxiang", "notes", "word", "pages"]
        if lowerName.contains("ai") || lowerName.contains("调研") || lowerName.contains("文档") || lowerName.contains("工作")
            || allBundles.contains(where: { b in browserOrDocHints.contains { b.contains($0) } }) {
            return .meteor
        }
        return .stage
    }
}

/// 切换工作区（场景）时如何处理其他后台窗口：
/// - hybridFocus：置顶排版 + 对所有屏都未使用的非随手 App 调用系统原生隐藏（⌘H）。零角落阴影、零插拔屏错位、零弹窗误藏
/// - raiseOnly：只把目标工作区窗口排版并置顶，不隐藏任何其他窗口（最轻、零副作用）
/// - offscreenPark：旧版角落 1px 停靠（保留兼容）
public enum HideStrategy: String, Codable, CaseIterable {
    case hybridFocus
    case raiseOnly
    case offscreenPark

    /// 设置仍能原样读写旧值，日用路径用原生隐藏接替自动角落停靠。
    package static let available: [Self] = [.hybridFocus, .raiseOnly]
    package var effective: Self { self == .offscreenPark ? .hybridFocus : self }

    public var title: String {
        switch self {
        case .hybridFocus: return "原生隐藏（推荐）"
        case .raiseOnly: return "仅置顶覆盖"
        case .offscreenPark: return "旧版角落停靠"
        }
    }

    public var note: String {
        switch self {
        case .hybridFocus: return "切工作区时排版置顶，并原生隐藏未使用的 App（等同 ⌘H），告别角落阴影和拔屏乱飞"
        case .raiseOnly: return "只把工作区窗口摆好并置顶，完全不隐藏任何 App，最轻无打扰"
        case .offscreenPark: return "把其他窗口挪到屏幕角落 1px 处（旧方案，容易与系统/调度中心冲突）"
        }
    }
}

/// 数字槽位用哪个修饰键：修饰键+数字 = 跳到那个窗口，修饰键+⇧+数字 = 把当前窗口钉到那里
public enum SlotModifier: String, Codable, CaseIterable {
    case option, control, controlOption, off

    public var symbol: String {
        switch self {
        case .option: return "⌥"
        case .control: return "⌃"
        case .controlOption: return "⌃⌥"
        case .off: return ""
        }
    }

    public var carbon: UInt32 {
        switch self {
        case .option: return KeyCombo.option
        case .control: return KeyCombo.control
        case .controlOption: return KeyCombo.control | KeyCombo.option
        case .off: return 0
        }
    }

    public var note: String {
        switch self {
        case .option: return "最顺手。代价：⌥+数字原本输入的 ¡™£¢∞§¶•ª 这些符号打不出来了"
        case .control: return "不占用任何符号；少数终端 / 游戏里 ⌃数字有自己的用途"
        case .controlOption: return "几乎不会冲突，但要按两个键"
        case .off: return "不用数字槽位"
        }
    }
}

extension KeyedDecodingContainer {
    /// 新版本增加的幕布样式，在旧版本按未指定处理。
    func decodeCurtainLook(forKey key: Key) -> CurtainLook? {
        (try? decode(String.self, forKey: key)).flatMap(CurtainLook.init(rawValue:))
    }
}

/// 用户偏好存入 settings.json，新字段有默认值，可读取旧文件。
public struct WeftSettings: Codable, Equatable {
    public var setupDone = false
    /// 命令栏。默认不单独占键：舞台开着时，舞台的键就是它；想要单独的键可以在设置里给一个
    public var hubTrigger: Trigger = .off
    package var commandTrigger: Trigger { hubTrigger == .off ? stageTrigger : hubTrigger }
    package var shelfEnabled: Bool { shelfEdge != .off || shelfTrigger != .off }

    package var sceneHint: String {
        if sceneTrigger != .off { return "\(sceneTrigger.display) 打开场景切换器" }
        return sceneSwipe ? "在舞台中用 ⌃← / ⌃→ 或四指横滑切换" : "从菜单栏打开场景切换器"
    }

    package var commandHint: String {
        if hubTrigger != .off { return "\(hubTrigger.display) 打开命令栏" }
        if stageTrigger != .off { return "\(stageTrigger.display) 进入舞台，收起版式盘后再按打开命令栏" }
        return "从菜单栏打开命令栏"
    }

    package var stageCommandHint: String {
        commandTrigger == .off ? commandHint : "\(commandTrigger.display) 打开命令栏"
    }

    package var curtainHint: String {
        var parts = ["舞台模式"]
        if shelfEdge != .off { parts.append("鼠标碰\(shelfEdge == .right ? "右" : "左")边缘打开窗口抽屉") }
        else if shelfTrigger != .off { parts.append("\(shelfTrigger.display) 打开窗口抽屉") }
        parts.append("双击空白处看桌面")
        parts.append(stageCommandHint)
        return parts.joined(separator: " · ")
    }

    /// 快速切换（按住修饰键连按）
    public var quickSwitch: Trigger = .combo(.optionTab)
    /// 舞台模式开关
    public var stageTrigger: Trigger = .doubleTap(.rightCommand)
    public var shelfEdge: ShelfEdge = .off
    /// 用快捷键打开侧栏（v1 默认关闭，收口到 3 个核心入口；需要时可在设置里重新开启）
    public var shelfTrigger: Trigger = .off
    /// 场景切换器（截图卡片左右滑）
    /// 默认不占键：⌃← / ⌃→ 第一下浮出来的就是同一排卡片。想要单独的键可以在设置里给它一个
    public var sceneTrigger: Trigger = .off
    /// 鼠标停在边缘多久才弹出
    public var shelfDelay: Double = 0.2
    /// 屏幕边上露一个小把手（v1 默认关闭，消除屏幕边缘悬浮条与漂移干扰）
    public var shelfHandle = false
    /// 把手在屏幕边上的高度（0 = 最上，1 = 最下），可以上下拖
    public var shelfHandleY: Double = 0.5
    /// 舞台窗口之间的间隙
    public var stageGap: Double = 10
    /// 舞台模式时用幕布盖住桌面图标（默认开启；双击空白处可临时露桌面点文件）
    public var stageCurtain = true
    /// 幕布的样子
    public var curtainLook: CurtainLook = .glass
    /// 舞台模式下，你用 ⌘Tab / 点 Dock 切到的窗口自动聚焦（保持眼前干净）
    public var stageAutoPromote = true
    /// 后台窗口隔离策略（v1 默认原生隐藏 + 置顶覆盖）
    public var hideStrategy: HideStrategy = .hybridFocus
    /// 是否让未归类窗口直接叠在当前屏幕上（false = 保持眼前干净，临时独享当前屏但不建垃圾场景；true = 纯自由浮动不隐藏旧窗口）
    public var freeFloatUnassigned = true
    /// 手动挪动窗口后是否强制吸回格子（false = 尊重手拖，按需用「归位」或拖入预览）
    public var autoSnapBack = false
    /// 切到工作区时自动打开尚未运行的成员 App
    public var autoLaunchMissing = false
    /// 是否已完成 v1 默认策略迁移（新创建的设置默认已是 v1；旧版 JSON 缺少该字段时触发一次迁移）
    public var v1Migrated: Bool? = true
    /// 数字槽位的修饰键
    /// 默认关：⌥+数字会占掉 ¡™£¢∞ 这些符号，而且又是 18 个要记的键。想用的人在设置里打开
    public var slotModifier: SlotModifier = .off
    /// 舞台模式下，⌃← / ⌃→ 和四指左右滑切换场景（像切系统桌面一样）
    public var sceneSwipe = true
    /// 随手窗口：这些 App 的窗口不进场景、不占格子、切场景时不藏，原样浮在上面（访达、预览这类随开随关的）
    public var floatingApps: [String] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case setupDone, hubTrigger, quickSwitch, stageTrigger, shelfEdge, shelfTrigger, sceneTrigger, shelfDelay, shelfHandle, shelfHandleY, stageGap, stageCurtain, curtainLook, stageAutoPromote, hideStrategy, freeFloatUnassigned, autoSnapBack, autoLaunchMissing, v1Migrated, slotModifier, sceneSwipe, floatingApps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WeftSettings()
        setupDone = (try? c.decode(Bool.self, forKey: .setupDone)) ?? d.setupDone
        hubTrigger = (try? c.decode(Trigger.self, forKey: .hubTrigger)) ?? d.hubTrigger
        quickSwitch = (try? c.decode(Trigger.self, forKey: .quickSwitch)) ?? d.quickSwitch
        stageTrigger = (try? c.decode(Trigger.self, forKey: .stageTrigger)) ?? d.stageTrigger
        shelfEdge = (try? c.decode(ShelfEdge.self, forKey: .shelfEdge)) ?? d.shelfEdge
        shelfTrigger = (try? c.decode(Trigger.self, forKey: .shelfTrigger)) ?? d.shelfTrigger
        sceneTrigger = (try? c.decode(Trigger.self, forKey: .sceneTrigger)) ?? d.sceneTrigger
        shelfDelay = (try? c.decode(Double.self, forKey: .shelfDelay)) ?? d.shelfDelay
        shelfHandle = (try? c.decode(Bool.self, forKey: .shelfHandle)) ?? d.shelfHandle
        shelfHandleY = (try? c.decode(Double.self, forKey: .shelfHandleY)) ?? d.shelfHandleY
        stageGap = (try? c.decode(Double.self, forKey: .stageGap)) ?? d.stageGap
        stageCurtain = (try? c.decode(Bool.self, forKey: .stageCurtain)) ?? d.stageCurtain
        curtainLook = c.decodeCurtainLook(forKey: .curtainLook) ?? d.curtainLook
        stageAutoPromote = (try? c.decode(Bool.self, forKey: .stageAutoPromote)) ?? d.stageAutoPromote
        hideStrategy = (try? c.decode(HideStrategy.self, forKey: .hideStrategy)) ?? d.hideStrategy
        freeFloatUnassigned = (try? c.decode(Bool.self, forKey: .freeFloatUnassigned)) ?? d.freeFloatUnassigned
        autoSnapBack = (try? c.decode(Bool.self, forKey: .autoSnapBack)) ?? d.autoSnapBack
        autoLaunchMissing = (try? c.decode(Bool.self, forKey: .autoLaunchMissing)) ?? d.autoLaunchMissing
        v1Migrated = try? c.decode(Bool.self, forKey: .v1Migrated)
        slotModifier = (try? c.decode(SlotModifier.self, forKey: .slotModifier)) ?? d.slotModifier
        sceneSwipe = (try? c.decode(Bool.self, forKey: .sceneSwipe)) ?? d.sceneSwipe
        floatingApps = (try? c.decode([String].self, forKey: .floatingApps)) ?? d.floatingApps
        // 从 v0.7 升级到 v1：一次性切到新默认（原生隐藏 + 干净聚焦不造垃圾场景 + 保留用户原有的幕布设置）
        if v1Migrated != true {
            v1Migrated = true
            hideStrategy = .hybridFocus
            freeFloatUnassigned = false
            autoSnapBack = false
            stageAutoPromote = true
        }
    }

    public static func load(_ store: Store = .shared) -> WeftSettings { store.load(WeftSettings.self, "settings.json") ?? WeftSettings() }
    public func save(_ store: Store = .shared) { store.save(self, "settings.json") }

    /// 精简键位：只留舞台、快速切换、⌃←/→ 三样要记的，侧栏的键留给爱用键盘的人；命令栏并进舞台的键，场景切换器和数字槽位不占键
    public mutating func simplifyKeys() {
        let d = WeftSettings()
        sceneTrigger = d.sceneTrigger
        hubTrigger = d.hubTrigger
        slotModifier = d.slotModifier
        sceneSwipe = true
    }

    /// 同一个触发方式不能给两个功能用
    public func conflicts() -> [String] {
        let all: [(String, Trigger)] = [("命令栏", hubTrigger), ("快速切换", quickSwitch), ("舞台模式", stageTrigger), ("窗口抽屉", shelfTrigger), ("场景切换", sceneTrigger)]
        var out: [String] = []
        for i in all.indices { for j in all.indices where j > i && all[i].1 != .off && all[i].1 == all[j].1 {
            out.append("「\(all[i].0)」和「\(all[j].0)」都用了 \(all[i].1.display)")
        } }
        return out
    }
}
