import AppKit
import ScreenCaptureKit
import WeftCore

/// 窗口缩略图（ScreenCaptureKit，需要录屏权限）。只截图做预览，不录制、不保存到磁盘。
@MainActor
final class ThumbnailService {
    private(set) var cache: [UInt32: NSImage] = [:]
    /// 每张缩略图是什么时候截的
    private(set) var shotAt: [UInt32: Date] = [:]
    var busy: Bool { inflight }

    /// 最久没更新的几张（没有截图的算最旧）
    func stalest(_ ids: [UInt32], olderThan age: TimeInterval, limit: Int) -> [UInt32] {
        let now = Date()
        return Array(Set(ids).filter { now.timeIntervalSince(shotAt[$0] ?? .distantPast) > age }
            .sorted { (shotAt[$0] ?? .distantPast) < (shotAt[$1] ?? .distantPast) }.prefix(limit))
    }
    private var inflight = false
    /// 后台刷新正在进行时若用户打开切换器发来新请求，合并不丢弃，当前批次结束后立刻补跑
    private var pending: (ids: Set<UInt32>, maxWidth: CGFloat, callbacks: [([UInt32: NSImage]) -> Void])?

    var available: Bool { Permissions.screenCapture }

    /// 演示模式切换时丢弃旧预览和排队的回调，正在截图的批次由代次检查作废。
    func invalidate() {
        cache.removeAll()
        shotAt.removeAll()
        pending = nil
    }

    /// 关掉的窗口的缩略图扔掉（以前一直留着，开开关关一天能攒几百 MB）
    func prune(keep: Set<UInt32>) {
        for k in Array(cache.keys) where !keep.contains(k) { cache[k] = nil; shotAt[k] = nil }
    }

    /// 刷新指定窗口的缩略图，完成后回调（主线程）
    func refresh(_ ids: [UInt32], maxWidth: CGFloat = 520, done: @escaping ([UInt32: NSImage]) -> Void) {
        guard available, !ids.isEmpty else { return }
        if inflight {
            if var p = pending {
                p.ids.formUnion(ids)
                p.maxWidth = max(p.maxWidth, maxWidth)
                p.callbacks.append(done)
                pending = p
            } else {
                pending = (Set(ids), maxWidth, [done])
            }
            return
        }
        runBatch(want: Set(ids), maxWidth: maxWidth, callbacks: [done])
    }

    private func runBatch(want: Set<UInt32>, maxWidth: CGFloat, callbacks: [([UInt32: NSImage]) -> Void]) {
        inflight = true
        let generation = DemoMode.generation
        let blur = DemoMode.on
        Task { @MainActor in
            defer {
                self.inflight = false
                if let next = self.pending {
                    self.pending = nil
                    self.runBatch(want: next.ids, maxWidth: next.maxWidth, callbacks: next.callbacks)
                }
            }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
                  generation == DemoMode.generation else { return }
            let targets = content.windows.filter { want.contains($0.windowID) && $0.frame.width > 60 }
            var results: [UInt32: NSImage] = [:]
            await withTaskGroup(of: (UInt32, CGImage?).self) { group in
                for w in targets {
                    group.addTask {
                        let filter = SCContentFilter(desktopIndependentWindow: w)
                        let cfg = SCStreamConfiguration()
                        let scale = min(1, maxWidth / max(w.frame.width, 1))
                        cfg.width = Int(w.frame.width * scale * 2)
                        cfg.height = Int(w.frame.height * scale * 2)
                        cfg.showsCursor = false
                        cfg.ignoreShadowsSingleWindow = true
                        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else {
                            return (w.windowID, nil)
                        }
                        return (w.windowID, blur ? DemoMode.blur(img) : img)
                    }
                }
                for await (id, img) in group {
                    guard generation == DemoMode.generation else { group.cancelAll(); break }
                    if let img { results[id] = NSImage(cgImage: img, size: NSSize(width: img.width / 2, height: img.height / 2)) }
                }
            }
            guard generation == DemoMode.generation else { return }
            // 截不到的（最小化、在别的系统桌面）也记一下时间：不然它永远排最旧，别的窗口轮不到
            for k in want { self.shotAt[k] = Date() }
            for (k, v) in results { self.cache[k] = v }
            for cb in callbacks where generation == DemoMode.generation { cb(results) }
        }
    }
}
