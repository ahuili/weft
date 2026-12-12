import AppKit
import SwiftUI
import WeftCore

/// 数字槽位条：1~9 九个格子，一眼看到每个号码对应谁。点一下跳过去；右键钉住 / 清空。
struct SlotBar: View {
    @ObservedObject var model: AppModel
    /// 侧栏里点了之后要做的事（通常是关面板）
    var after: () -> Void = {}

    var body: some View {
        let _ = model.slotRevision
        HStack(spacing: 3) {
            ForEach(Array(SlotStore.range), id: \.self) { n in cell(n) }
        }
    }

    @ViewBuilder func cell(_ n: Int) -> some View {
        let target = model.slotTarget(n)
        let size: CGFloat = 28
        Button {
            if !isEmpty(target) { after() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { model.jumpSlot(n) }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    switch target {
                    case .window(let w): Image(nsImage: appIcon(w.pid)).resizable().padding(3)
                    case .app(let bid, _):
                        Image(nsImage: NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage())
                            .resizable().padding(3).opacity(0.45)
                    case .empty: Color.clear
                    }
                }
                .frame(width: size, height: size)
                Text("\(n)").font(.system(size: 9, weight: .heavy, design: .rounded))
                    .foregroundStyle(isEmpty(target) ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.white))
                    .padding(.horizontal, 3)
                    .background(isEmpty(target) ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Color.purple.opacity(0.9)), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isEmpty(target) ? .center : .bottomTrailing)
            }
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(isEmpty(target) ? 0.04 : 0.10)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.10), style: StrokeStyle(lineWidth: 1, dash: isEmpty(target) ? [3, 2] : [])))
        }
        .buttonStyle(.plain)
        .help(help(n, target))
        .contextMenu {
            if case .window(let w) = target { Text("\(n) 号：\(w.appName) · \(w.shownTitle)") }
            if let cur = model.currentWindow { Button("把「\(cur.appName)」钉到 \(n) 号") { model.pinSlot(n, window: cur) } }
            if !isEmpty(target) { Button("清空 \(n) 号") { model.clearSlot(n) } }
        }
    }

    func isEmpty(_ t: SlotTarget) -> Bool { if case .empty = t { return true }; return false }

    func help(_ n: Int, _ t: SlotTarget) -> String {
        let k = model.slotKey
        switch t {
        case .window(let w): return "\(k)\(n)：\(w.appName) · \(w.shownTitle)"
        case .app(_, let name): return "\(k)\(n)：\(name)（窗口没开，按下会打开它）"
        case .empty: return "\(k)\(n) 还是空的：切到某个窗口后按 \(k)⇧\(n) 钉上来，或在窗口上右键"
        }
    }
}

/// 窗口右键菜单里的「钉到数字」
struct SlotMenu: View {
    @ObservedObject var model: AppModel
    let window: WindowInfo
    var body: some View {
        if model.settings.slotModifier != .off {
            Menu("钉到数字（\(model.slotKey)1~9 直达）") {
                ForEach(Array(SlotStore.range), id: \.self) { n in
                    let t = model.slots.bindings[n]
                    Button("\(n)" + (t.map { $0.windowID == window.id ? "  ✓" : "  （现在是 \($0.appName)）" } ?? "")) { model.pinSlot(n, window: window) }
                }
                if let n = model.slots.slot(of: window.id) { Divider(); Button("取消（\(n) 号）") { model.clearSlot(n) } }
            }
        }
    }
}
