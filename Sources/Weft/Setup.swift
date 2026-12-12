import AppKit
import SwiftUI
import WeftAI
import WeftCore

// 首次安装的引导 + 之后的设置窗口：同一套页面。
// 引导按 SetupPage 顺序展示，设置窗口只展示 settingsTabs。

enum SetupPage: String, CaseIterable, Identifiable {
    case welcome, permissions, keys, ai, stage, memory, done
    var id: String { rawValue }
    var title: String {
        switch self {
        case .welcome: return "欢迎"
        case .permissions: return "权限"
        case .keys: return "快捷键"
        case .ai: return "AI 模型"
        case .stage: return "舞台与抽屉"
        case .memory: return "记忆"
        case .done: return "完成"
        }
    }
    static let settingsTabs: [SetupPage] = [.keys, .ai, .memory, .stage, .permissions]
}

@MainActor
final class PermissionState: ObservableObject {
    @Published var ax = false
    @Published var screen = false
    private var timer: Timer?

    func setPolling(_ enabled: Bool) {
        guard enabled else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func refresh() {
        let nextAX = Permissions.accessibility, nextScreen = Permissions.screenCapture
        if ax != nextAX { ax = nextAX }
        if screen != nextScreen { screen = nextScreen }
    }
}

@MainActor
final class SetupState: ObservableObject {
    var pageChanged: () -> Void = {}
    @Published var page: SetupPage = .welcome {
        didSet {
            pageChanged()
            if page == .ai { fetchModels() }
            else if oldValue == .ai { cancelAIRequests() }
        }
    }
    @Published var wizard = true
    /// 最近一次检测到的双击（实时测试用）
    @Published var detected: ModKey?
    @Published var detectedAt = Date.distantPast
    @Published var recording: String?   // 正在录制哪个功能
    @Published var bindFailures: [String] = []

    // AI 草稿。换地址、改 Key、手填模型或关闭页面都使旧回包失效。
    @Published var draft = AIConfig.unconfigured {
        didSet {
            guard draft != oldValue else { return }
            draftRevision &+= 1
            cancelAIRequests()
            testResult = nil
            if draft.keyAccount != oldValue.keyAccount || draft.apiKey != oldValue.apiKey { models = [] }
        }
    }
    @Published var models: [ModelEntry] = []
    @Published var loadingModels = false
    @Published var testResult: String?
    @Published var testing = false
    private var draftRevision = 0
    private let request = AIRequest()
    private var saved = AIConfig.unconfigured

    func cancelAIRequests() {
        request.cancel()
        loadingModels = false
        testing = false
    }

    func loadAI(_ config: AIConfig) {
        cancelAIRequests()
        saved = config
        draft = config
        models = []
        testResult = nil
    }

    func choose(_ provider: AIProvider) {
        guard draft.provider != provider.id else { return }
        var next = saved.provider == provider.id ? saved : saved.draft(for: provider)
        if next.apiKey == nil { next.apiKey = next.savedKey() }
        draft = next
    }

    func fetchModels() {
        guard page == .ai, draft.canDiscover, let url = draft.normalizedBaseURL else { return }
        cancelAIRequests()
        loadingModels = true
        testResult = nil
        let revision = draftRevision, key = draft.apiKey
        request.run({ try await ModelDiscovery.listModels(baseURL: url, apiKey: key, timeout: 6) }) { [weak self] result in
            guard let self, self.page == .ai, self.draftRevision == revision else { return }
            self.loadingModels = false
            do {
                self.models = try result.get().filter(\.supportsTools)
                if self.draft.model.isEmpty {
                    let suggested = AIProvider.find(self.draft.provider)?.suggested ?? []
                    let ids = self.models.map(\.id)
                    self.draft.model = suggested.first(where: ids.contains) ?? ids.first ?? ""
                }
            } catch {
                self.models = []
                self.testResult = "获取模型列表失败 · \(AIError.message(error))（可手填模型名）"
            }
        }
    }

    func test() {
        guard page == .ai, draft.isConfigured else { return }
        cancelAIRequests()
        testing = true
        testResult = nil
        let cfg = draft, revision = draftRevision
        request.run({ try await ModelDiscovery.ping(cfg) }) { [weak self] result in
            guard let self, self.page == .ai, self.draftRevision == revision else { return }
            self.testing = false
            do {
                self.testResult = String(format: "✓ 连接成功，响应 %.1f 秒", try result.get())
            } catch {
                self.testResult = "✗ \(AIError.message(error))"
            }
        }
    }

    @discardableResult
    func saveAI(to model: AppModel) -> Bool {
        guard page == .ai, draft.isConfigured, let endpoint = draft.normalizedBaseURL else { return false }
        var config = draft
        config.baseURL = endpoint
        config.model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard config.save() else { testResult = "保存失败，请检查钥匙串和配置文件权限"; return false }
        loadAI(config)
        model.aiConfig = config
        Toast.show("AI 模型已保存")
        return true
    }
}

struct SetupView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: SetupState
    @ObservedObject var perms: PermissionState
    var finish: () -> Void
    var tryHub: () -> Void
    var tryShelf: () -> Void
    var relaunch: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if state.wizard { steps.padding(.top, 34).padding(.bottom, 6) } else { tabs.padding(.top, 34).padding(.bottom, 6) }
            Divider()
            ScrollView {
                Group {
                    switch state.page {
                    case .welcome: WelcomePane()
                    case .permissions: PermissionsPane(perms: perms, relaunch: relaunch)
                    case .keys: KeysPane(model: model, state: state)
                    case .ai: AIPane(model: model, state: state)
                    case .stage: StagePane(model: model, tryShelf: tryShelf)
                    case .memory: MemoryPane(model: model)
                    case .done: DonePane(model: model, tryHub: tryHub)
                    }
                }
                .padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }
            if state.wizard {
                Divider()
                HStack {
                    if state.page != .welcome { Button("上一步") { go(-1) } }
                    Spacer()
                    if state.page == .ai && !model.aiConfig.isConfigured {
                        Button("跳过，先不用 AI") { state.loadAI(model.aiConfig); go(1) }
                    }
                    Button(state.page == .done ? "开始使用" : state.page == .ai && state.draft.provider != nil ? "保存并下一步" : "下一步") {
                        if state.page == .ai, state.draft.provider != nil, !state.saveAI(to: model) { return }
                        if state.page == .done { finish() } else { go(1) }
                    }
                    .buttonStyle(.borderedProminent).tint(.purple).keyboardShortcut(.defaultAction)
                    .disabled((state.page == .permissions && !perms.ax) ||
                              (state.page == .ai && state.draft.provider != nil && !state.draft.isConfigured))
                }
                .padding(16)
            }
        }
        .frame(width: 720, height: 640)
    }

    var steps: some View {
        HStack(spacing: 6) {
            ForEach(Array(SetupPage.allCases.enumerated()), id: \.element) { i, p in
                let cur = SetupPage.allCases.firstIndex(of: state.page) ?? 0
                HStack(spacing: 5) {
                    Circle().fill(i <= cur ? Color.purple : Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
                    Text(p.title).font(.system(size: 12, weight: i == cur ? .bold : .regular)).foregroundStyle(i == cur ? .primary : .secondary)
                }
                if i < SetupPage.allCases.count - 1 { Rectangle().fill(.secondary.opacity(0.3)).frame(width: 18, height: 1) }
            }
        }
    }

    var tabs: some View {
        Picker("", selection: $state.page) {
            ForEach(SetupPage.settingsTabs) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 420)
    }

    func go(_ d: Int) {
        let all = SetupPage.allCases
        let i = (all.firstIndex(of: state.page) ?? 0) + d
        if all.indices.contains(i) { withAnimation(.easeOut(duration: 0.15)) { state.page = all[i] } }
    }

}

// MARK: - 欢迎

struct WelcomePane: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Weft").font(.system(size: 30, weight: .heavy, design: .rounded))
                    Text("窗口开得再多，眼前也只留你现在要用的那几个").foregroundStyle(.secondary)
                    Text("Weft 是织布的「纬线」：它在经线间穿梭，把散乱的线织成一块布。").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            idea("theatermasks.fill", "舞台模式", "每屏可放 1 到 4 格窗口。切场景时，其他 App 按你的设置退到后台。")
            idea("sparkle.magnifyingglass", "命令栏", "搜窗口和 App，找回「稍后处理」或固定的窗口。输入 #序号 直达本屏场景。")
            idea("square.grid.2x2", "场景工坊", "给场景选版式和窗口，排列本屏顺序，或让不同屏幕上的场景联动切换。")
            idea("brain", "会学习的 AI", "本机学习切换习惯。主动调用 AI 时，会向所选模型发送窗口信息，开启记忆还会发送相关统计和笔记。")
            Text("接下来 1 分钟：授权、选快捷键、选 AI 模型（可跳过）。").font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    func idea(_ icon: String, _ title: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(.purple).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(desc).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 权限

struct PermissionsPane: View {
    @ObservedObject var perms: PermissionState
    var relaunch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("两项系统权限").font(.system(size: 18, weight: .bold))
            permRow(ok: perms.ax, title: "辅助功能（必需）", desc: "读取窗口标题、切换和摆放窗口", pane: "Privacy_Accessibility") { Permissions.requestAccessibility() }
            permRow(ok: perms.screen, title: "录屏与系统录音（推荐）", desc: "只截窗口画面做缩略图预览，不录制、不上传", pane: "Privacy_ScreenCapture") { Permissions.requestScreenCapture() }
            if !perms.ax || !perms.screen {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已经打开开关，这里还显示未授权？").font(.system(size: 12, weight: .semibold))
                    Text("通常是系统里留着旧版本的授权记录：点「重置授权记录」，再到系统设置里重新打开 Weft 的开关。录屏权限打开后需要重启一次 Weft。")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("重置授权记录") { resetTCC() }
                        Button("重启 Weft", action: relaunch)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.10)))
            }
        }
    }

    func permRow(ok: Bool, title: String, desc: String, pane: String, request: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 22)).foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(desc).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if ok { Text("已授权").foregroundStyle(.green).font(.system(size: 12, weight: .medium)) } else {
                Button("去授权") {
                    request()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }

    func resetTCC() {
        let id = Bundle.main.bundleIdentifier ?? "local.weft.app"
        for service in ["Accessibility", "ScreenCapture"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", service, id]
            try? p.run()
            p.waitUntilExit()
        }
        Permissions.requestAccessibility()
        Toast.show("已重置，请在系统设置里重新打开 Weft 的开关")
    }
}

// MARK: - 快捷键

struct KeysPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: SetupState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("选你顺手、又不和别的软件打架的触发方式").font(.system(size: 18, weight: .bold))
                Text("「双击」一个单独的修饰键最省事：右边的 ⌥、⌘ 平时几乎不单独按，很少冲突。选好后直接在键盘上试，下面会亮。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            tester
            TriggerPicker(state: state, title: "命令栏", desc: "搜索窗口、App、场景和动作", trigger: binding(\.hubTrigger), allowDoubleTap: true,
                          offLabel: model.settings.stageTrigger == .off ? "从菜单栏打开" : "舞台中用\(model.settings.stageTrigger.display)")
            TriggerPicker(state: state, title: "舞台模式", desc: "进入舞台并打开版式盘，在版式盘中再按一次退出", trigger: binding(\.stageTrigger), allowDoubleTap: true)
            TriggerPicker(state: state, title: "快速切换", desc: "舞台模式下切的是看不见的东西：先翻叠着的窗口，再按最近用过的顺序切场景；没开舞台时按窗口切", trigger: binding(\.quickSwitch), allowDoubleTap: false)
            TriggerPicker(state: state, title: "窗口抽屉", desc: model.settings.slotModifier == .off ? "按数字打开常用 App 或搜索结果" : "按数字直达，指向窗口后按 ⇧数字 钉选", trigger: binding(\.shelfTrigger), allowDoubleTap: true)
            TriggerPicker(state: state, title: "场景切换", desc: "场景截图卡片，左右滑选、回车摆到鼠标所在的屏；再按一次 = 下一个", trigger: binding(\.sceneTrigger), allowDoubleTap: true)
            slotPicker
            ForEach(model.settings.conflicts(), id: \.self) { c in
                Label(c, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 12))
            }
            ForEach(state.bindFailures, id: \.self) { c in
                Label("\(c) 已被别的 App 占用，换一个吧", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 12))
            }
            Text("菜单栏可打开命令栏、切换场景和使用窗口工具。可在「舞台与抽屉」中开启屏幕边缘感应。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("换成精简键位") {
                    model.settings.simplifyKeys(); model.settings.save(); model.onSettingsChanged()
                }
                .disabled(model.settings.sceneTrigger == .off && model.settings.slotModifier == .off && model.settings.hubTrigger == .off && model.settings.sceneSwipe)
                Button("快捷键速查") { NotificationCenter.default.post(name: .init("WeftOpenCheatSheet"), object: nil) }
                Text("精简后启用 ⌃← / → 切场景，关闭独立命令栏键、场景切换键和数字槽位。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var tester: some View {
        let fresh = Date().timeIntervalSince(state.detectedAt) < 2.5
        return HStack(spacing: 10) {
            Image(systemName: fresh ? "checkmark.seal.fill" : "keyboard").font(.system(size: 18))
                .foregroundStyle(fresh ? .green : .secondary)
            if fresh, let k = state.detected {
                let used = [("命令栏", model.settings.hubTrigger), ("舞台模式", model.settings.stageTrigger), ("窗口抽屉", model.settings.shelfTrigger), ("场景切换", model.settings.sceneTrigger)].first { $0.1 == .doubleTap(k) }
                Text("检测到「双击 \(k.symbol)」" + (used.map { " → 会打开\($0.0)" } ?? "（还没分配功能）"))
                    .font(.system(size: 13, weight: .semibold))
            } else {
                Text("试试双击右边的 ⌥ 或 ⌘ —— 这里会显示检测结果").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(fresh ? Color.green.opacity(0.12) : Color.secondary.opacity(0.08)))
        .animation(.easeOut(duration: 0.2), value: state.detectedAt)
    }

    var slotPicker: some View {
        let cur = model.settings.slotModifier
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("数字槽位").font(.system(size: 13, weight: .semibold))
                    Text("修饰键+1~9 直达钉住的窗口，+⇧ 钉住当前窗口").font(.system(size: 11)).foregroundStyle(.secondary)
                }.frame(width: 230, alignment: .leading)
                Picker("", selection: Binding(get: { cur }, set: { v in
                    model.settings.slotModifier = v
                    model.saveSettings()
                    state.bindFailures = TriggerCenter.shared.failures
                })) {
                    ForEach(SlotModifier.allCases, id: \.self) { m in Text(m == .off ? "不用" : "\(m.symbol) 1~9").tag(m) }
                }.pickerStyle(.segmented).labelsHidden()
            }
            Text(cur.note).font(.system(size: 11)).foregroundStyle(.tertiary).padding(.leading, 240)
        }
    }

    func binding(_ kp: WritableKeyPath<WeftSettings, Trigger>) -> Binding<Trigger> {
        Binding(get: { model.settings[keyPath: kp] }, set: { v in
            model.settings[keyPath: kp] = v
            model.saveSettings()
            state.bindFailures = TriggerCenter.shared.failures
        })
    }
}

struct TriggerPicker: View {
    @ObservedObject var state: SetupState
    let title: String
    let desc: String
    @Binding var trigger: Trigger
    let allowDoubleTap: Bool
    var offLabel = "不用"
    @State private var monitor: Any?

    static let tapChoices: [ModKey] = [.rightOption, .rightCommand, .leftOption, .leftControl, .rightShift]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(desc).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text(trigger == .off ? offLabel : trigger.display).font(.system(size: 12, weight: .bold, design: .rounded))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(trigger == .off ? Color.secondary.opacity(0.15) : Color.purple.opacity(0.2)))
            }
            HStack(spacing: 6) {
                if allowDoubleTap {
                    ForEach(Self.tapChoices, id: \.self) { k in
                        chip("双击 \(k.symbol)", selected: trigger == .doubleTap(k), help: k.note) { trigger = .doubleTap(k) }
                    }
                } else {
                    chip("⌥ Tab", selected: trigger == .combo(.optionTab), help: "推荐") { trigger = .combo(.optionTab) }
                }
                chip(state.recording == title ? "请按下组合键…（esc 取消）" : "录制组合键", selected: isCombo && !(trigger == .combo(.optionTab) && !allowDoubleTap),
                     help: "例如 ⌃⌥Space、F5") { record() }
                chip("不用", selected: trigger == .off, help: "") { trigger = .off }
            }
            if case .doubleTap(let k) = trigger { Text(k.note).font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.4)))
    }

    var isCombo: Bool { if case .combo = trigger { return true }; return false }

    func chip(_ t: String, selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: 12, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.purple.opacity(0.85) : Color.secondary.opacity(0.12)))
                .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain).help(help)
    }

    func record() {
        if monitor != nil { stop(); return }
        state.recording = title
        TriggerCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); return nil }
            if let c = TriggerCenter.combo(from: e) {
                trigger = .combo(c)
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        state.recording = nil
        state.bindFailures = TriggerCenter.shared.resume()
    }
}

// MARK: - AI

struct AIPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: SetupState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("选一个 AI 模型").font(.system(size: 18, weight: .bold))
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text("AI 模型可选。舞台、场景切换、搜索和本地窗口整理都可离线使用。")
                        .font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.10)))
                Text("主动使用 AI 会向所选端点发送窗口编号、App 名、标题、屏幕和场景信息及你的要求。微信、钉钉、企业微信、飞书等沟通软件的窗口标题会隐藏。开启记忆后还会发送相关使用统计和笔记。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                ForEach(AIProvider.all) { p in providerCard(p) }
            }
            if let p = AIProvider.find(state.draft.provider) { detail(p) }
        }
    }

    func providerCard(_ p: AIProvider) -> some View {
        let sel = state.draft.provider == p.id
        return Button { state.choose(p) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(p.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer()
                }
                Text(p.note.isEmpty ? (p.needsKey ? "需要 API Key" : "无需 Key") : p.note)
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10).frame(height: 58)
            .background(RoundedRectangle(cornerRadius: 10).fill(sel ? Color.purple.opacity(0.22) : Color.secondary.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(sel ? Color.purple : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    func detail(_ p: AIProvider) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if p.id == "custom" || p.id == "ollama" || p.id == "magpie" {
                field("地址") { TextField("https://…/v1", text: $state.draft.baseURL).textFieldStyle(.roundedBorder) }
                Text("远程地址请用 HTTPS。更换地址后，原 Key 不会用于新端点。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if p.needsKey {
                field("API Key") {
                    HStack {
                        SecureField("sk-…", text: Binding(get: { state.draft.apiKey ?? "" },
                                                        set: { state.draft.apiKey = $0.isEmpty ? nil : $0 }))
                            .textFieldStyle(.roundedBorder)
                        if p.id == "custom", state.draft.apiKey == nil {
                            Button("读取此地址的 Key") {
                                if let key = state.draft.savedKey() { state.draft.apiKey = key }
                                else { state.testResult = "此地址没有已保存的 Key，请手动填写" }
                            }.disabled(state.draft.normalizedBaseURL == nil)
                        }
                        if let u = p.keyURL, let url = URL(string: u) { Link("获取 Key", destination: url).font(.system(size: 12)) }
                    }
                }
            }
            field("模型") {
                HStack {
                    TextField(p.suggested.first ?? "模型名", text: $state.draft.model).textFieldStyle(.roundedBorder)
                    if !state.models.isEmpty {
                        Menu("选择模型") {
                            ForEach(state.models) { m in
                                Button(m.label == m.id ? m.id : "\(m.label)（\(m.id)）") { state.draft.model = m.id }
                            }
                        }.fixedSize()
                    }
                    Button { state.fetchModels() } label: {
                        if state.loadingModels { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                    }.help("刷新所选端点的模型列表").disabled(!state.draft.canDiscover)
                }
            }
            HStack {
                Button { state.test() } label: { Label("测试连接", systemImage: "bolt.horizontal") }
                    .disabled(!state.draft.isConfigured || state.testing)
                if state.testing { ProgressView().controlSize(.small) }
                if let r = state.testResult {
                    Text(r).font(.system(size: 12)).foregroundStyle(r.hasPrefix("✓") ? .green : .orange).lineLimit(2)
                }
                Spacer()
                if !state.wizard {
                    Button("保存") { state.saveAI(to: model) }
                        .buttonStyle(.borderedProminent).tint(.purple).disabled(!state.draft.isConfigured)
                }
            }
            Text("可手填模型名或点击刷新。Key 按服务商和地址存入钥匙串，旧版自定义 Key 需重新填写。").font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.4)))
    }

    func field<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(alignment: .center) {
            Text(label).font(.system(size: 12, weight: .medium)).frame(width: 60, alignment: .leading)
            c()
        }
    }
}

// MARK: - 舞台与抽屉

struct StagePane: View {
    @ObservedObject var model: AppModel
    var tryShelf: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("舞台模式").font(.system(size: 18, weight: .bold))
            HStack(spacing: 14) {
                ForEach(StageLayout.allCases, id: \.self) { l in
                    VStack(spacing: 6) {
                        LayoutIcon(spec: StageSpec(l), selected: true, size: CGSize(width: 66, height: 42))
                        Text(l.title).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            Text("点 Dock 或按 ⌘Tab 时优先回到窗口所属的场景。⌃⌥F 切换当前 App 临时悬浮，⌃⌥↑ 弹出被挡住的小窗口。")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("后台隔离")
                    Picker("", selection: Binding(get: { model.settings.hideStrategy.effective },
                                                  set: { model.settings.hideStrategy = $0; model.saveSettings() })) {
                        ForEach(HideStrategy.available, id: \.self) { s in Text(s.title).tag(s) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 340)
                }
                Text(model.settings.hideStrategy.effective.note)
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("点 Dock / ⌘Tab 打开未归类窗口时直接叠在当前屏上（关 = 临时独享当前屏，保持眼前干净）", isOn: bind(\.freeFloatUnassigned))
            Toggle("尊重手动拖窗（挪开窗口后不自动弹回，需要对齐时点「归位」）", isOn: Binding(
                get: { !model.settings.autoSnapBack },
                set: { model.settings.autoSnapBack = !$0; model.saveSettings() }))
            Toggle("切工作区时自动打开尚未运行的成员 App", isOn: bind(\.autoLaunchMissing))
            Toggle("开机自动启动（开着舞台关机的，开机后每块屏摆回上次的场景）", isOn: Binding(get: { LoginItem.enabled }, set: { LoginItem.set($0); model.objectWillChange.send() }))
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("背景氛围")
                    Picker("", selection: Binding(
                        get: { model.settings.stageCurtain ? model.settings.curtainLook.rawValue : "off" },
                        set: { v in
                            if v == "off" {
                                model.settings.stageCurtain = false
                            } else if let l = CurtainLook(rawValue: v) {
                                model.settings.stageCurtain = true
                                model.settings.curtainLook = l
                            }
                            model.saveSettings()
                        })) {
                        ForEach(CurtainLook.allCases, id: \.rawValue) { l in
                            Text("\(l.emoji) \(l.title)").tag(l.rawValue)
                        }
                        Divider()
                        Text("关闭幕布").tag("off")
                    }
                    .labelsHidden().frame(width: 240)
                }
                Text(model.settings.stageCurtain
                     ? (model.settings.curtainLook.note + "（双击空白处可随时临时露桌面点文件）")
                     : "已关闭背景幕布，桌面保持系统原样。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("⌃← / ⌃→ 和四指左右滑切换场景（像切系统桌面，带截图卡片）", isOn: bind(\.sceneSwipe))
            Text("舞台模式下 Weft 接管这两个手势；没开舞台时还是系统的切桌面。系统的四指滑会同时轻弹一下，不想看到可以在 系统设置 › 触控板 › 更多手势 里把「在全屏幕应用程序之间轻扫」改成三指或关掉。")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("窗口间隙")
                Slider(value: bind(\.stageGap), in: 0...24, step: 2).frame(width: 200)
                Text("\(Int(model.settings.stageGap)) pt").monospacedDigit().foregroundStyle(.secondary)
            }
            Divider()
            Text("窗口抽屉").font(.system(size: 18, weight: .bold))
            HStack {
                Picker("鼠标碰到", selection: bind(\.shelfEdge)) {
                    Text("左边缘").tag(ShelfEdge.left)
                    Text("右边缘").tag(ShelfEdge.right)
                    Text("关闭").tag(ShelfEdge.off)
                }.pickerStyle(.segmented).frame(width: 300)
                Button("试一下", action: tryShelf).disabled(!model.settings.shelfEnabled)
            }
            HStack {
                Text("停留多久弹出")
                Slider(value: bind(\.shelfDelay), in: 0.05...0.8, step: 0.05).frame(width: 200)
                Text(String(format: "%.2f 秒", model.settings.shelfDelay)).monospacedDigit().foregroundStyle(.secondary)
            }
            .disabled(model.settings.shelfEdge == .off)
            if model.settings.shelfEdge != .off {
                Toggle("显示可上下拖动的窗口抽屉把手", isOn: bind(\.shelfHandle))
            }
        }
    }

    func bind<T>(_ kp: WritableKeyPath<WeftSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: kp] }, set: { model.settings[keyPath: kp] = $0; model.saveSettings() })
    }
}

// MARK: - 记忆

struct MemoryPane: View {
    @ObservedObject var model: AppModel
    @State private var draft = ""
    @State private var editing: String?
    @State private var editText = ""

    var body: some View {
        let _ = model.memoryRevision
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Weft 记得你怎么工作").font(.system(size: 18, weight: .bold))
                Text("手动复盘会把使用时段、次数、时长、窗口标题、常用摆法、场景名和你写的笔记发送给所选模型。沟通软件的窗口标题会隐藏。关闭记忆后不再记录组合，也不会把笔记和使用统计发送给 AI。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("记住我的习惯", isOn: Binding(get: { model.memory.enabled }, set: { model.setMemoryEnabled($0) }))
            HStack {
                Text("记忆笔记").font(.system(size: 13, weight: .bold))
                Spacer()
                if model.digesting { ProgressView().controlSize(.small) }
                Button(model.memory.db.lastDigest == nil ? "让 AI 复盘一次" : "重新复盘") { model.digestMemory() }
                    .disabled(model.digesting || !model.memory.enabled || !model.aiConfig.isConfigured)
                    .help(model.aiConfig.isConfigured ? "把本机统计写成几句习惯笔记（你写的不会被覆盖）" : "先在「AI 模型」里选一个模型")
            }
            if model.memory.notes.isEmpty {
                Text(model.aiConfig.isConfigured ? "还没有笔记。开启记忆后，可点击「让 AI 复盘一次」手动总结。" : "还没有笔记。可以自己写，或者配一个 AI 模型让它帮你总结。")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            ForEach(model.memory.notes) { n in
                HStack(spacing: 8) {
                    Text(n.source == .user ? "✍️" : "🧠").font(.system(size: 13))
                    if editing == n.id {
                        TextField("", text: $editText).textFieldStyle(.roundedBorder)
                            .onSubmit { model.memory.update(n.id, text: editText); editing = nil; model.memoryRevision += 1 }
                        Button("好") { model.memory.update(n.id, text: editText); editing = nil; model.memoryRevision += 1 }
                    } else {
                        Text(n.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button { editing = n.id; editText = n.text } label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                        Button { model.memory.remove(n.id); model.memoryRevision += 1 } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            }
            HStack {
                TextField("自己写一条，如「微信永远放笔记本右边」「写代码时不要放聊天」", text: $draft).textFieldStyle(.roundedBorder)
                    .onSubmit { model.memory.add(draft); draft = ""; model.memoryRevision += 1 }
                Button("记下") { model.memory.add(draft); draft = ""; model.memoryRevision += 1 }.disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            let ps = model.memory.patterns(minCount: 2)
            VStack(alignment: .leading, spacing: 6) {
                Text("常见摆法（本机统计）").font(.system(size: 13, weight: .bold))
                if ps.isEmpty {
                    Text("舞台上同一组窗口摆满 3 分钟会记一笔；同一种摆法在两天里出现过，就会列在这里，可手动存成场景。")
                        .font(.system(size: 12)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(ps.prefix(6).enumerated()), id: \.offset) { _, p in
                    HStack(spacing: 8) {
                        Text("\(p.count) 次 · \(p.typicalHour) 点左右").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                        Text(p.sample.parts.flatMap(\.members).map { m in DemoMode.on || m.title.isEmpty ? m.bundleID : String(m.title.prefix(18)) }.joined(separator: " + "))
                            .font(.system(size: 12)).lineLimit(1)
                        Spacer()
                        if p.sceneID == nil { Button("存成场景") { model.savePattern(p) }.controlSize(.small) }
                    }
                }
            }
            HStack {
                Spacer()
                Button("清空笔记与组合记录", role: .destructive) { model.clearMemory() }
            }
            Text("清空会删除本机的记忆笔记和组合记录，保留开关状态。用于本地窗口推荐的使用记录单独保存。")
                .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 完成

struct DonePane: View {
    @ObservedObject var model: AppModel
    var tryHub: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("好了，就这些").font(.system(size: 22, weight: .heavy, design: .rounded))
            let s = model.settings
            row(s.commandTrigger == .off ? "菜单栏" : s.commandTrigger.display, "命令栏",
                s.hubTrigger == .off && s.stageTrigger != .off ? "进入舞台，版式盘收起后再按打开命令栏" : "搜窗口、场景和动作")
            if s.hubTrigger != .off && s.stageTrigger != .off { row(s.stageTrigger.display, "舞台模式", "进入舞台并打开版式盘") }
            if s.quickSwitch != .off { row(s.quickSwitch.display, "快速切换", "先翻叠着的窗口，再切场景，松开即切") }
            if s.shelfTrigger != .off { row(s.shelfTrigger.display, "窗口抽屉", "搜索窗口、找回稍后处理") }
            if s.sceneTrigger != .off { row(s.sceneTrigger.display, "场景切换", "选中场景，回车切换") }
            if s.sceneSwipe { row("⌃← →  四指滑", "切场景", "舞台中按住 ⌃ 连选或横滑，松开切换") }
            if s.shelfEdge != .off { row("鼠标碰\(s.shelfEdge == .left ? "左" : "右")边缘", "窗口抽屉", "按 App 浏览窗口") }
            row("⌃⌥Tab", "回到上个工作区", "只切换当前屏")
            row(model.aiConfig.isConfigured ? model.aiConfig.providerName : "未配置", "AI", model.aiConfig.isConfigured ? model.aiConfig.model : "随时可以在设置里加")
            Button("试一下命令栏", action: tryHub)
            Text("以后可从菜单栏的 Weft 图标打开设置。").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    func row(_ key: String, _ title: String, _ desc: String) -> some View {
        HStack(spacing: 12) {
            Text(key).font(.system(size: 13, weight: .bold, design: .rounded)).frame(width: 140, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 6).fill(Color.purple.opacity(0.15)))
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(desc).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 窗口

@MainActor
final class SetupController {
    let model: AppModel
    let state = SetupState()
    let perms = PermissionState()
    private var window: NSWindow?
    var tryHub: () -> Void = {}
    var tryShelf: () -> Void = {}

    init(model: AppModel) {
        self.model = model
        state.pageChanged = { [weak self] in self?.updatePermissionPolling() }
    }

    private func updatePermissionPolling() {
        let visible = window?.isVisible == true && window?.occlusionState.contains(.visible) == true
        perms.setPolling(visible && state.page == .permissions)
    }

    private func hide() {
        perms.setPolling(false)
        window?.orderOut(nil)
    }

    func show(wizard: Bool, page: SetupPage? = nil) {
        state.wizard = wizard
        state.loadAI(model.aiConfig)
        state.page = page ?? (wizard ? .welcome : .keys)
        state.bindFailures = TriggerCenter.shared.failures
        TriggerCenter.shared.taps.onAnyDoubleTap = { [weak self] k in
            self?.state.detected = k
            self?.state.detectedAt = Date()
        }
        if window == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SetupView(
                model: model, state: state, perms: perms,
                finish: { [weak self] in self?.finish() },
                tryHub: { [weak self] in self?.hide(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self?.tryHub() } },
                tryShelf: { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.tryShelf() } },
                relaunch: { Self.relaunch() }))
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.perms.setPolling(false)
                    self?.state.cancelAIRequests()
                }
            }
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePermissionPolling() }
            }
            w.setContentSize(NSSize(width: 720, height: 640))
            w.center()
            window = w
        }
        window?.title = wizard ? "欢迎使用 Weft" : "Weft 设置"
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        updatePermissionPolling()
    }

    private func finish() {
        model.settings.setupDone = true
        model.saveSettings()
        hide()
        Toast.show("Weft 已就绪 · \(model.settings.commandHint)", seconds: 3)
    }

    static func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.6; open \"\(path)\""]
        try? p.run()
        NSApp.terminate(nil)
    }
}
