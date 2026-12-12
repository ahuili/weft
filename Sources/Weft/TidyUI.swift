import AppKit
import SwiftUI
import WeftCore

/// 整理面板：按类别列出建议，勾选后一键执行
struct TidySheet: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let items = model.tidyItems
        let order: [TidyKind] = [.empty, .duplicate, .stale, .idleApp]
        let picked = items.filter(\.checked)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("🧹").font(.system(size: 20))
                Text("本地窗口整理（不联网）").font(.system(size: 18, weight: .bold))
                Text(headline(items)).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button { model.hubOverlay = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    DeskCard(model: model)
                    Text("本地清理建议").font(.system(size: 13, weight: .bold)).padding(.top, 4)
                    if let s = model.tidySummary {
                        Text(s).font(.system(size: 12)).foregroundStyle(.secondary)
                    }

                    if items.isEmpty {
                        HStack(spacing: 8) {
                            Text("✨")
                            Text("没有空窗口、重复窗口要清理").foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 12)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(order, id: \.self) { k in
                                let group = items.filter { $0.kind == k }
                                if !group.isEmpty { section(k, group) }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 620)
            .disabled(model.tidyChecking)

            HStack {
                Text("同名窗口可能有不同内容，关闭和退出前请先检查。")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                if model.tidyChecking { ProgressView().controlSize(.small) }
                Button("全不选") { for i in model.tidyItems.indices { model.tidyItems[i].checked = false } }
                    .disabled(picked.isEmpty || model.tidyChecking)
                Button { model.runTidy() } label: { Text(picked.isEmpty ? "清理" : "清理选中的 \(picked.count) 项").frame(minWidth: 120) }
                    .buttonStyle(.borderedProminent).tint(.purple).focusable(false).disabled(picked.isEmpty || model.tidyChecking)
            }
        }
        .padding(22)
        .frame(maxWidth: 820)
        .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.14)))
        .shadow(color: .black.opacity(0.35), radius: 30, y: 10)
    }

    func headline(_ items: [TidyItem]) -> String {
        let w = items.filter { $0.windowID != nil }.count, a = items.count - w
        if items.isEmpty { return "" }
        return [w > 0 ? "\(w) 个窗口" : nil, a > 0 ? "\(a) 个 App" : nil].compactMap { $0 }.joined(separator: "、") + "可以整理"
    }

    func section(_ k: TidyKind, _ group: [TidyItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(k.title).font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                Text("\(group.count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                Spacer()
                let all = group.allSatisfy(\.checked)
                Button(all ? "取消这组" : "选中这组") {
                    for it in group { if let i = model.tidyItems.firstIndex(where: { $0.id == it.id }) { model.tidyItems[i].checked = !all } }
                }.buttonStyle(.link).font(.system(size: 11))
            }
            ForEach(group) { it in row(it) }
        }
    }

    func row(_ it: TidyItem) -> some View {
        func index() -> Int? { model.tidyItems.firstIndex { $0.id == it.id } }
        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { index().map { model.tidyItems[$0].checked } ?? false },
                                     set: { v in if let i = index() { model.tidyItems[i].checked = v } }))
                .toggleStyle(.checkbox).labelsHidden()
            Image(nsImage: appIcon(it.pid)).resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(it.windowID == nil ? it.appName : (DemoMode.on ? it.appName : "\(it.appName) · \(it.title.isEmpty ? "（无标题）" : it.title)")).font(.system(size: 13)).lineLimit(1)
                Text(it.reason).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if it.windowID != nil {
                Menu {
                    ForEach([TidyAction.close, .stash, .minimize], id: \.self) { a in
                        Button(a.title) { if let i = index() { model.tidyItems[i].action = a; model.tidyItems[i].checked = a != .close } }
                    }
                } label: { Text(it.action.title).font(.system(size: 11, weight: .medium)) }
                    .menuStyle(.borderlessButton).fixedSize()
                    .foregroundStyle(it.action == .close ? .red : .primary)
                Button { if let id = it.windowID, let w = model.window(id) { model.hubOverlay = nil; model.focus(w) } } label: {
                    Image(systemName: "eye")
                }.buttonStyle(.borderless).help("先看一眼这个窗口")
            } else {
                Text(it.action.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(it.checked ? Color.purple.opacity(0.10) : Color.white.opacity(0.04)))
    }
}


// MARK: - 桌面

/// 系统桌面只读概览，标出当前桌面和无法直接摆放的窗口。
struct DeskCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let map = model.deskMap
        let empty = map.reduce(0) { $0 + $1.spaces.filter { $0.isEmpty && !$0.isCurrent }.count }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("系统桌面 · 只读").font(.system(size: 13, weight: .bold))
                Text(map.isEmpty ? "" : "\(map.reduce(0) { $0 + $1.spaces.count }) 个桌面，\(empty) 个是空的")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            }
            if model.scenesElsewhere > 0 {
                Text("部分场景窗口在其他系统桌面，请先在调度中心将它们移到当前桌面。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(map) { d in
                HStack(alignment: .top, spacing: 8) {
                    Text(d.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(d.spaces) { sp in tile(sp) }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
    }

    func tile(_ sp: DeskSpace) -> some View {
        VStack(spacing: 3) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(sp.isCurrent ? Color.purple.opacity(0.3) : Color.white.opacity(sp.isEmpty ? 0.02 : 0.08))
                if sp.isEmpty {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(.secondary.opacity(0.5))
                } else {
                    HStack(spacing: -4) {
                        ForEach(Array(sp.windows.prefix(3).enumerated()), id: \.offset) { _, w in
                            Image(nsImage: appIcon(w.pid)).resizable().frame(width: 16, height: 16)
                        }
                        if sp.windows.count > 3 { Text("+\(sp.windows.count - 3)").font(.system(size: 9)).padding(.leading, 6) }
                    }
                }
            }
            .frame(width: 64, height: 36)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(sp.isCurrent ? Color.purple : .clear, lineWidth: 1.5))
            Text(sp.isFullscreen ? "全屏" : "\(sp.index)").font(.system(size: 9)).foregroundStyle(sp.isCurrent ? .primary : .secondary)
        }
        .help(sp.windows.isEmpty ? "桌面 \(sp.index)：空的" : "桌面 \(sp.index)：" + sp.windows.map { $0.appName }.joined(separator: "、"))
    }
}
