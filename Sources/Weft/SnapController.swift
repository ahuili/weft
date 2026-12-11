import AppKit
import SwiftUI
import WeftCore

// MARK: - Tangrid / Loop 风格随手排版控制器
//
// 1. 同屏 / 跨屏拖窗：贴近屏幕左/右/顶边或四角，或按住 ⌃ 在屏幕任意位置拖动，弹出平滑形变的毛玻璃落点预览
// 2. 键盘随手分屏（⌃⌥ 家族）：
//    - ⌃⌥← / ⌃⌥→：左 / 右分屏（连按循环 50% → 60% → 40% → 33% → 67%），若台上已有另一窗口自动配成左右双栏
//    - ⌃⌥↩：铺满 / 居中专注切换
//    - ⌃⌥↓：居中专注 / 中三分之一切换
//    - ⌃⌥S：把当前窗口扔到下一块屏幕

@MainActor
final class SnapController {
    let model: AppModel
    private var previewPanel: NSPanel?
    private let previewState = SnapPreviewState()
    private var activeZone: (display: String, zone: SnapZone)?

    init(model: AppModel) { self.model = model }

    var hasActivePreview: Bool { activeZone != nil }

    // MARK: 拖拽落点预览

    /// 拖动窗口期间每帧更新（返回 true 表示已接管为落点预览，调用方无需再走旧版跨屏预览）
    func updateDrag(window w: WindowInfo, cursor p: CGPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let d = model.profile.display(containing: p) else {
            hidePreview()
            return false
        }
        // 按住 ⇧ 保留给「叠上去」手势，不抢
        if modifiers.contains(.shift) {
            hidePreview()
            return false
        }
        let zone: SnapZone?
        let hint: String
        if modifiers.contains(.control) {
            zone = SnapZones.detectGridZone(point: p, in: d.visible)
            hint = "松手贴合 · 网格模式"
        } else {
            zone = SnapZones.detectEdgeZone(point: p, in: d.visible)
            hint = "松手贴合 · 按住 ⌃ 可选任意网格"
        }
        guard let zone else {
            hidePreview()
            return false
        }
        let rect = SnapZones.frame(for: zone, in: d.visible, gap: CGFloat(model.settings.stageGap))
        if activeZone?.display != d.uuid || activeZone?.zone != zone {
            activeZone = (d.uuid, zone)
            showPreview(rect: rect, zone: zone, hint: hint)
        }
        return true
    }

    /// 松手时若有激活的落点预览，执行贴合并返回 true
    @discardableResult
    func finishDrag(window w: WindowInfo) -> Bool {
        guard let target = activeZone else { return false }
        hidePreview()
        snap(w, to: target.zone, on: target.display)
        return true
    }

    func hidePreview() {
        activeZone = nil
        guard let p = previewPanel, p.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            p.animator().alphaValue = 0
        }) { [weak p] in
            Task { @MainActor in p?.orderOut(nil) }
        }
    }

    private func showPreview(rect: CGRect, zone: SnapZone, hint: String) {
        let primaryH = NSScreen.screens.first?.frame.height ?? rect.maxY
        let ns = NSRect(x: rect.minX, y: primaryH - rect.maxY, width: rect.width, height: rect.height)
        previewState.title = zone.title
        previewState.symbol = zone.symbol
        previewState.hint = hint
        let p = previewPanel ?? {
            let p = NSPanel(contentRect: ns, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
            p.isReleasedWhenClosed = false
            p.contentView = NSHostingView(rootView: SnapPreviewView(state: previewState))
            previewPanel = p
            return p
        }()
        if !p.isVisible {
            p.setFrame(ns.insetBy(dx: 14, dy: 14), display: true)
            p.alphaValue = 0
            p.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrame(ns, display: true)
            p.animator().alphaValue = 1
        }
    }

    // MARK: 键盘随手分屏（⌃⌥← / → / ↩ / ↓ / S）

    func snapFocused(_ direction: SnapDirection) {
        guard Permissions.accessibility else { Toast.show("需要先授予辅助功能权限"); return }
        guard let w = model.system.focusedWindow() ?? model.currentWindow else {
            Toast.show("没有可排版的窗口", seconds: 1.2)
            return
        }
        let prof = model.system.profile()
        let curFrame = model.system.frames(of: [w.id])[w.id] ?? w.frame
        guard let d = prof.display(containing: curFrame.center) ?? prof.main else { return }
        let zone = SnapZones.nextCycle(direction: direction, currentFrame: curFrame, in: d.visible, gap: CGFloat(model.settings.stageGap))
        snap(w, to: zone, on: d.uuid)
    }

    /// 把当前窗口扔到下一块屏幕（⌃⌥S）
    func throwFocusedToNextDisplay() {
        guard Permissions.accessibility else { Toast.show("需要先授予辅助功能权限"); return }
        let prof = model.system.profile()
        guard prof.displays.count > 1 else { Toast.show("当前只连接了一块屏幕", seconds: 1.4); return }
        guard let w = model.system.focusedWindow() ?? model.currentWindow else {
            Toast.show("没有可移动的窗口", seconds: 1.2)
            return
        }
        let curFrame = model.system.frames(of: [w.id])[w.id] ?? w.frame
        let curIdx = prof.displays.firstIndex { $0.uuid == (prof.display(containing: curFrame.center)?.uuid ?? "") } ?? 0
        let target = prof.displays[(curIdx + 1) % prof.displays.count]
        let gap = CGFloat(model.settings.stageGap)

        if model.stageActive && model.stage.stageable(w) {
            if let plan = model.stage.planInsert(w.id, display: target.uuid, at: target.visible.center),
               model.stage.insert(w, plan: plan) {
                model.stageChanged()
                model.syncScenes()
                let name = model.role(of: target.uuid).map(DisplayProfile.roleName) ?? target.name
                Toast.show("🖥 「\(model.short(w))」移到\(name)", seconds: 1.4)
                return
            }
            if model.stage.present(w, on: target.uuid) {
                model.stageChanged()
                model.syncScenes()
                let name = model.role(of: target.uuid).map(DisplayProfile.roleName) ?? target.name
                Toast.show("🖥 「\(model.short(w))」移到\(name)", seconds: 1.4)
                return
            }
        }
        let dest = SnapZones.frame(for: .focus, in: target.visible, gap: gap)
        model.system.setFrame(w.id, dest)
        model.system.focus(w.id)
        let name = model.role(of: target.uuid).map(DisplayProfile.roleName) ?? target.name
        Toast.show("🖥 「\(model.short(w))」移到\(name)", seconds: 1.4)
    }

    // MARK: 执行贴合（与工作区舞台智能协同）

    func snap(_ w: WindowInfo, to zone: SnapZone, on displayUUID: String) {
        let prof = model.system.profile()
        guard let d = prof.display(uuid: displayUUID) ?? prof.main else { return }
        let gap = CGFloat(model.settings.stageGap)
        let targetFrame = SnapZones.frame(for: zone, in: d.visible, gap: gap)

        // 若处于工作区模式且窗口可上台（非临时悬浮），尝试与当前屏的工作区格子顺滑融合：
        // 例如：当前屏是单窗，把另一个窗口贴到右半屏 → 自动升为左右双栏，两边窗口齐整并排！
        if model.stageActive, model.stage.stageable(w), let hint = zone.stageHint {
            let st = model.stage.stage(for: d.uuid)
            switch hint.layout {
            case .full, .focus:
                if st?.slots == [w.id] || st == nil || st!.windows.count <= 1 {
                    let spec = StageSpec(hint.layout)
                    model.stage.applySlots([(d.uuid, spec, [w.id], [:])])
                    model.stageChanged()
                    model.syncScenes()
                    Toast.show("\(zone.title) · \(model.short(w))", seconds: 1.1)
                    return
                }
            case .split:
                // 目标左右双栏：把当前窗口放到指定那一半，另一半保留原台上的另一个窗口（如果有）
                let other = st?.windows.first { $0 != w.id }
                let spec = StageSpec(.split, ratio: hint.ratio, mirrored: false)
                var slots: [UInt32?] = [nil, nil]
                slots[hint.slot] = w.id
                slots[1 - hint.slot] = other
                if other != nil {
                    model.stage.applySlots([(d.uuid, spec, slots, st?.stacks ?? [:])])
                    model.stageChanged()
                    model.syncScenes()
                    model.system.focus(w.id)
                    Toast.show("\(zone.title) · \(model.short(w))", seconds: 1.1)
                    return
                }
            case .quad, .triple, .mainStack:
                break
            }
        }

        // 通用路径（单窗贴半屏/四分之一/三分屏，或非舞台模式、或临时悬浮窗口）：直接精准定位，不抢其他窗口
        if !model.stageActive {
            model.engine.undo.push(zone.title, windows: model.windows)
        }
        if model.stash.isStashed(w.id) { model.stash.release(w.id); model.stashed = model.stash.entries }
        model.system.setMinimized(w.id, false)
        model.system.setFrame(w.id, targetFrame)
        model.system.focus(w.id)
        Toast.show("\(zone.title) · \(model.short(w))", seconds: 1.1)
    }
}

@MainActor
private final class SnapPreviewState: ObservableObject {
    @Published var title = ""
    @Published var symbol = "rectangle.fill"
    @Published var hint = ""
}

private struct SnapPreviewView: View {
    @ObservedObject var state: SnapPreviewState

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 16)
                .fill(LinearGradient(colors: [Color.purple.opacity(0.20), Color.blue.opacity(0.14)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(LinearGradient(colors: [Color.purple.opacity(0.9), Color.blue.opacity(0.7)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2.5)
            VStack(spacing: 8) {
                Image(systemName: state.symbol)
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .purple.opacity(0.6), radius: 8)
                Text(state.title)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                if !state.hint.isEmpty {
                    Text(state.hint)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.45)))
        }
        .padding(4)
    }
}
