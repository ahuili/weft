import AppKit
import SwiftUI
import WeftCore

/// 命令栏按 ?，或从菜单栏的「窗口工具」打开。
@MainActor
final class CheatSheet {
    let model: AppModel
    private var panel: KeyPanel?
    private var monitor: Any?
    private var clickMonitor: Any?

    init(model: AppModel) { self.model = model }

    func show() {
        guard panel == nil, let screen = mouseScreen() else { return }
        let p = KeyPanel.make(level: .popUpMenu)
        let host = NSHostingView(rootView: CheatSheetView(settings: model.settings, availableHeight: screen.visibleFrame.height, close: { [weak self] in self?.hide() }))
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
    let availableHeight: CGFloat
    var close: () -> Void

    struct Row: Identifiable { let id = UUID(); let key: String; let what: String }

    var core: [Row] {
        var r: [Row] = []
        let shared = settings.hubTrigger == .off && settings.stageTrigger != .off
        r.append(Row(key: settings.commandTrigger == .off ? "菜单栏" : settings.commandTrigger.display,
                     what: shared ? "进入舞台，收起版式盘后再按打开命令栏" : "打开命令栏，搜索窗口、场景和动作"))
        r.append(Row(key: "1–9  /  #序号 ↩", what: "空栏按编号直达本屏，输入 #12 可选多位编号"))
        r.append(Row(key: "#名称  /  #拼音 ↩", what: "只切本屏，未开场景需回车唤醒"))
        if settings.sceneSwipe { r.append(Row(key: "⌃← / ⌃→  ·  ⌃Tab", what: "舞台中连选场景，⌃Tab 换屏，松开切换")) }
        r.append(Row(key: "⌃⌥Tab", what: "回到上个工作区，再按一次切回来，只切当前屏"))
        r.append(Row(key: "⌃⌥R", what: "按保存的布局复原工作区，召回临时移走的窗口"))
        r.append(Row(key: "⌃⌥N", what: "把当前窗口存为独立新工作区，排在本屏末尾"))
        if case .combo(let combo) = settings.quickSwitch {
            let reverse = combo.modifiers & KeyCombo.shift == 0
            r.append(Row(key: combo.display, what: reverse ? "快速切换，按住 ⇧ 反向，松开修饰键确认" : "快速切换，松开修饰键确认"))
        }
        r.append(Row(key: "⌃⌥←  /  ⌃⌥→", what: "左半屏 / 右半屏，连按可切换比例"))
        r.append(Row(key: "⌃⌥↩  /  ⌃⌥↓", what: "铺满或专注 / 居中"))
        r.append(Row(key: "⌃⌥S", what: "临时移到下一块屏，按 ⌃⌥R 复原"))
        r.append(Row(key: "⌃⌥↑  /  ⌃⌥F", what: "弹出被挡住的小窗口 / 切换当前 App 临时悬浮"))
        return r
    }

    var mouse: [Row] {
        var r: [Row] = [
            Row(key: "拖到边缘或四角", what: "预览贴合位置，松手放置。按住 ⌃ 可用自由网格"),
            Row(key: "拖动时按住 ⇧", what: "叠到目标格，按住 ⌥ 滚轮可轮换窗口"),
        ]
        if settings.sceneSwipe { r.append(Row(key: "四指横滑", what: "舞台中选择场景，抬手切换")) }
        if settings.stageCurtain { r.append(Row(key: "双击空白幕布", what: "临时露出桌面，切换 App 后自动恢复")) }
        if settings.shelfEdge != .off {
            r.append(Row(key: settings.shelfHandle ? "屏幕边的小把手" : "鼠标碰\(settings.shelfEdge == .left ? "左" : "右")边缘", what: "打开窗口抽屉"))
        }
        return r
    }

    var extra: [Row] {
        var r = [
            Row(key: "命令栏 · 复原全部", what: "按保存的布局复原所有屏幕工作区"),
            Row(key: "命令栏 · 保存布局", what: "分屏和拖窗只临时生效，点此保存当前布局到工作区"),
            Row(key: "窗口工具 · 临时独享", what: "当前窗口独享本屏，关闭或按 ⌃⌥R 返回，不新建场景"),
        ]
        if settings.hubTrigger != .off && settings.stageTrigger != .off {
            r.append(Row(key: settings.stageTrigger.display, what: "进入舞台或打开版式盘，在版式盘中再按一次退出"))
        }
        r.append(Row(key: "⌘I  /  ⌘K", what: "命令栏中前往场景工坊写草案要求 / 本地窗口整理"))
        r.append(Row(key: "⌘E  /  ⌘Z  /  ?", what: "命令栏中切换舞台模式 / 撤销 / 查看速查"))
        r.append(Row(key: "⌥↑  /  ⌥↓", what: "场景工坊内选中场景后调序，也可拖编号或右键移首"))
        r.append(Row(key: "⌘←  /  ⌘→", what: "命令栏中将所选窗口放到主位或副位，舞台外放到左半屏或右半屏"))
        r.append(Row(key: "⌘N  /  D", what: "在命令栏按 ⌘N 或普通切换器按 D 新建空桌面"))
        if settings.shelfTrigger != .off {
            let digits = settings.slotModifier == .off ? "数字选择常用 App" : "数字跳转，⇧数字钉选"
            r.append(Row(key: settings.shelfTrigger.display, what: "打开窗口抽屉，" + digits))
        }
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
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    group("常用快捷键", core, strong: true)
                    group("命令栏和场景工坊", extra)
                    group("鼠标与触控板", mouse)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("在「设置 › 快捷键」中调整触发键和数字槽位。").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(width: 608, height: min(696, availableHeight - 40))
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
