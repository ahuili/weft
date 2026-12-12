import AppKit
import SwiftUI
import WeftCore

/// 被台上窗口挡住的小窗口提示。
/// 对话框、报错弹窗、固定大小的窗口不进格子，浮在台上窗口之间；Weft 一摆台上的窗口（切场景、换焦点），
/// 它们就被压到下面，看不见也点不到，连是谁弹的都不知道。
/// 每 2 秒看一眼：某块屏上有这种窗口被台上窗口挡住大半，就在那块屏底部浮一条小提示，点一下把它们拿到最前面；
/// 点 × 这几个窗口就不再提示（它们关掉、或者又露出来过以后才会重新提示）
@MainActor
final class CoveredHint {
    private let model: AppModel
    private var panels: [String: NSPanel] = [:]
    private var shownIDs: [String: [UInt32]] = [:]
    /// 你点了 × 的
    private var ignored = Set<UInt32>()
    /// 挡住多少算「挡住了」（35% 即提示，小弹窗露一角也常点不到）
    static let coveredRatio: CGFloat = 0.35

    init(model: AppModel) { self.model = model }

    func start() {
        TickCoordinator.shared.register("coveredHint") { [weak self] in self?.check() }
    }

    func dismissHints() { show([:]) }

    /// 扫描各块屏上被台上窗口挡住的小窗口 / 弹窗（所有舞台模式均生效，包含原生隐藏模式）
    private func scanCovered(useFresh: Bool = false) -> (found: [String: [WindowInfo]], stillCovered: Set<UInt32>) {
        guard model.stageActive, model.system.canObserve else { return ([:], []) }
        let raw = useFresh ? model.system.windows() : model.system.cachedWindows()
        let live = raw.filter { $0.pid != ProcessInfo.processInfo.processIdentifier }
        let prof = model.profile
        let onStage = model.stage.onStage
        // 真的画在屏幕上、而且不透明的窗口（过滤 Electron 透明层如 Tuo）
        let drawn = Set(((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? [])
            .filter { ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 && ($0[kCGWindowLayer as String] as? Int) == 0 }
            .compactMap { $0[kCGWindowNumber as String] as? UInt32 })
        var found: [String: [WindowInfo]] = [:]
        var stillCovered = Set<UInt32>()
        for w in live where drawn.contains(w.id) && w.axAvailable && !w.isMinimized && !onStage.contains(w.id) && !model.stash.isStashed(w.id) {
            guard let u = w.displayUUID, model.stage.stage(for: u) != nil, let d = prof.display(uuid: u) else { continue }
            let vis = d.frame.intersection(w.frame)
            guard !vis.isNull, vis.width > 60, vis.height > 40 else { continue }   // 藏在屏幕外的不算
            if w.pid > 0, NSRunningApplication(processIdentifier: w.pid)?.isHidden == true { continue }
            // 在 hybridFocus / raiseOnly 模式下，只挑出真正容易被压死的小弹窗 / 对话框 / 固定尺寸窗 / 附属窗；
            // 绝不把大尺寸主窗口（哪怕被标为随手浮窗，如全屏的 magpie / Chrome 多窗口）误报成「被挡住的小弹窗」反复刷屏
            let isFloating = model.stage.effectiveFloatingApps.contains(w.bundleID)
            let isCompanion = model.stage.companions.contains(w.id)
            let isSmall = w.frame.width < 760 || w.frame.height < 560
            let isSmallOrPopup = isCompanion || w.fixedSize == true || isSmall || (!isFloating && !model.stage.stageable(w))
            if model.settings.hideStrategy != .offscreenPark && !isSmallOrPopup { continue }
            let blockers = live.filter { $0.zIndex < w.zIndex && onStage.contains($0.id) }
            let areas = blockers.map { $0.frame.intersection(vis) }.filter { !$0.isNull }
            let covered = areas.map { $0.width * $0.height }.max() ?? 0
            guard covered >= vis.width * vis.height * Self.coveredRatio else { continue }
            stillCovered.insert(w.id)
            if !useFresh && ignored.contains(w.id) { continue }
            found[u, default: []].append(w)
        }
        return (found, stillCovered)
    }

    private func check() {
        let (found, stillCovered) = scanCovered(useFresh: false)
        // 露出来过、或者关掉了的：下次再被挡住还提示
        ignored.formIntersection(stillCovered)
        show(found)
    }

    /// 一键弹出被挡住的小窗口 / 弹窗（快捷键 ⌃⌥↑、命令栏、菜单栏调用）
    @discardableResult
    func bringAllCovered(preferDisplay u: String? = nil) -> Int {
        let (found, _) = scanCovered(useFresh: true)
        let target: [WindowInfo]
        if let u, let ws = found[u], !ws.isEmpty { target = ws }
        else { target = found.values.flatMap { $0 } }
        guard !target.isEmpty else {
            Toast.show("当前没有被挡住的小窗口或弹窗", seconds: 1.4)
            return 0
        }
        ignored.subtract(target.map(\.id))
        bring(target)
        let names = target.prefix(3).map { DemoMode.windowLabel($0.appName, title: $0.title, limit: 16) }.joined(separator: "、")
        Toast.show("🪟 已弹出 \(target.count) 个小窗口：\(names)", seconds: 1.8)
        check()
        return target.count
    }

    private func show(_ found: [String: [WindowInfo]]) {
        for (u, p) in panels where found[u] == nil { p.orderOut(nil); panels[u] = nil; shownIDs[u] = nil }
        for (u, ws) in found {
            let ids = ws.map(\.id)
            if shownIDs[u] == ids, panels[u]?.isVisible == true { continue }
            shownIDs[u] = ids
            guard let screen = NSScreen.screens.first(where: { screenUUID($0) == u }) else { continue }
            let view = CoveredHintView(windows: ws, bring: { [weak self] in self?.bring(ws) }, dismiss: { [weak self] in
                self?.ignored.formUnion(ws.map(\.id)); self?.panels[u]?.orderOut(nil); self?.panels[u] = nil; self?.shownIDs[u] = nil
            })
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            let vf = screen.visibleFrame
            let frame = NSRect(x: vf.midX - size.width / 2, y: vf.minY + 14, width: size.width, height: size.height)
            let p = panels[u] ?? {
                let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p.level = .floating
                p.isOpaque = false
                p.backgroundColor = .clear
                p.hasShadow = true
                p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
                p.isReleasedWhenClosed = false
                return p
            }()
            p.contentView = host
            p.setFrame(frame, display: true)
            if !p.isVisible { p.orderFrontRegardless() }
            panels[u] = p
        }
    }

    /// 拿到最前面：一个个点过去，最后点的在最上面
    private func bring(_ ws: [WindowInfo]) {
        for w in ws.sorted(by: { $0.zIndex > $1.zIndex }) { model.system.focus(w.id) }
        let names = ws.map { DemoMode.windowLabel($0.appName, title: $0.title, limit: 20) }.joined(separator: "、")
        model.stageLog.append(AppModel.clock.string(from: Date()) + " 被挡住的小窗口拿到前面：" + names)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.check() }
    }

    private func screenUUID(_ s: NSScreen) -> String? {
        guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let u = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String
    }
}

private struct CoveredHintView: View {
    let windows: [WindowInfo]
    let bring: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: bring) {
                HStack(spacing: 8) {
                    if let icon = windows.first.flatMap({ NSRunningApplication(processIdentifier: $0.pid)?.icon }) {
                        Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                    }
                    Text(label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text("点击或按 ⌃⌥↑ 弹出").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }.buttonStyle(.plain)
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("这几个不用提示了")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        .fixedSize()
    }

    private var label: String {
        let names = windows.map { DemoMode.windowLabel($0.appName, title: $0.title, limit: 16) }
        let head = names.prefix(2).joined(separator: "、")
        return "被挡住了：" + head + (names.count > 2 ? " 等 \(names.count) 个" : "")
    }
}
