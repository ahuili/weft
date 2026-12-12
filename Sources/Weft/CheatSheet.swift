import AppKit
import SwiftUI
import WeftCore

/// 快捷键速查：只要记住前三个，其余的忘了就来这里看（总控里按 ?，或菜单栏 › 快捷键速查）
@MainActor
final class CheatSheet {
    let model: AppModel
    private var panel: KeyPanel?
    private var monitor: Any?
    private var clickMonitor: Any?

    init(model: AppModel) { self.model = model }

    var isVisible: Bool { panel != nil }
    func toggle() { isVisible ? hide() : show() }

    func show() {
        guard panel == nil, let screen = mouseScreen() else { return }
        let p = KeyPanel.make(level: .popUpMenu)
        let host = NSHostingView(rootView: CheatSheetView(settings: model.settings, close: { [weak self] in self?.hide() }))
        p.contentView = host
        let size = host.fittingSize
        let v = screen.visibleFrame
        p.setFrame(NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height), display: true)
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        panel = p
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.hide() }
            return nil
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    func hide() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; p.animator().alphaValue = 0 }) { p.orderOut(nil) }
    }
}

struct CheatSheetView: View {
    let settings: WeftSettings
    var close: () -> Void

    struct Row: Identifiable { let id = UUID(); let key: String; let what: String }

    var core: [Row] {
        var r: [Row] = []
        r.append(Row(key: settings.hubTrigger == .off ? settings.stageTrigger.display : settings.hubTrigger.display,
                     what: "打开命令栏，拼音搜窗口、场景和动作"))
        r.append(Row(key: "1–9  /  #12 ↩", what: "空栏按本屏编号直达，多位数用 #。未开时回车唤醒"))
        r.append(Row(key: "#调试  /  #ts ↩", what: "命令栏按名称或拼音搜本屏场景，只切这一屏"))
        if settings.sceneSwipe { r.append(Row(key: "⌃ ←  /  ⌃ →", what: "按住连选可用场景，松开切换，也可四指横滑")) }
        r.append(Row(key: "⌃⌥ ←  /  →  /  ↩", what: "随手分屏：左/右半屏（连按循环 50%→60%→40%→33%→67%）、铺满/专注切换"))
        r.append(Row(key: "⌃⌥ S", what: "把当前窗口直接移到下一块屏幕"))
        r.append(Row(key: "⌃⌥ ↑", what: "一键弹出被工作区挡住的小窗口 / 弹窗"))
        r.append(Row(key: "⌃⌥ F", what: "当前 App 临时浮在上面 / 取消悬浮（随用随开，不写死）"))
        return r
    }

    var mouse: [Row] {
        var r: [Row] = [
            Row(key: "拖窗口到左 / 右 / 顶边或四角", what: "Tangrid 式毛玻璃落点预览，松手自动贴合（双窗自动并排成左右两栏）"),
            Row(key: "拖窗口时按住 ⌃", what: "全屏自由网格落点预览（左/中/右/四角/全屏，不用贴边也能吸附）"),
            Row(key: "拖窗口到另一块屏", what: "插进那块屏的工作区；原来那块屏自动收紧"),
            Row(key: "拖窗口时按住 ⇧", what: "叠到落点那一格上（一格最多 5 个）"),
            Row(key: "双击空白幕布", what: "临时露出桌面点文件，切到别的 App 自动盖回"),
        ]
        if settings.shelfEdge != .off {
            r.append(Row(key: settings.shelfHandle ? "屏幕边的小把手" : "鼠标碰\(settings.shelfEdge == .left ? "左" : "右")边缘", what: "打开后台侧栏"))
        }
        return r
    }

    var extra: [Row] {
        var r: [Row] = []
        r.append(Row(key: "⌥ ↑  /  ⌥ ↓", what: "工作台选中场景后调序，也可拖编号或右键移首"))
        r.append(Row(key: "⌘N  /  D", what: "在命令栏按 ⌘N 或普通切换器按 D 新建空桌面"))
        if settings.shelfTrigger != .off { r.append(Row(key: settings.shelfTrigger.display, what: "用键盘打开侧栏，按数字直达")) }
        if settings.sceneTrigger != .off { r.append(Row(key: settings.sceneTrigger.display, what: "场景切换器，1–9 仅切本屏，回车按绑定切换")) }
        if settings.slotModifier != .off {
            let m = settings.slotModifier.symbol
            r.append(Row(key: "\(m)1~9  /  \(m)⇧1~9", what: "跳到 n 号窗口 / 把当前窗口钉到 n 号"))
        }
        return r
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("快捷键速查").font(.system(size: 17, weight: .heavy, design: .rounded))
                Spacer()
                Text("按任意键关闭").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            group("只要记这几个", core, strong: true)
            group("鼠标就能做的（界面上会提示，不用记）", mouse)
            if !extra.isEmpty { group("想用再用", extra) }
            Text("键位都可以在 设置 › 快捷键 里改或关掉").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(width: 520)
        .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.15)))
        .padding(10)
        .onTapGesture { close() }
    }

    func group(_ title: String, _ rows: [Row], strong: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 11, weight: .bold)).foregroundStyle(strong ? Color.purple : .secondary)
            ForEach(rows) { r in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(r.key).font(.system(size: strong ? 14 : 12, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(strong ? 0.16 : 0.08)))
                        .frame(width: 178, alignment: .leading)
                    Text(r.what).font(.system(size: strong ? 13 : 12)).foregroundStyle(strong ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
