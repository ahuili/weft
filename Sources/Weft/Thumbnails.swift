import AppKit
import ScreenCaptureKit
import WeftCore

/// 窗口缩略图（ScreenCaptureKit，需要录屏权限）。只截图做预览，不录制、不保存到磁盘。
@MainActor
final class ThumbnailService {
    private static let concurrency = 4
    private static let maxImages = 48
    private static let maxBytes = 96 * 1024 * 1024
    private static let maxTimestamps = 256

    private(set) var cache: [UInt32: NSImage] = [:]
    private var costs: [UInt32: Int] = [:]
    private var shotAt: [UInt32: Date] = [:]
    private(set) var busy = false
    private struct Batch {
        var ids = Set<UInt32>()
        var maxWidth: CGFloat = 0
        var callbacks: [() -> Void] = []
    }
    private var active = Batch()
    private var pending = Batch()
    private var generation = 0

    /// 最久没更新的几张（没有截图的算最旧）
    func stalest(_ ids: [UInt32], olderThan age: TimeInterval, limit: Int) -> [UInt32] {
        let now = Date()
        return Array(Set(ids).filter { now.timeIntervalSince(shotAt[$0] ?? .distantPast) > age }
            .sorted { (shotAt[$0] ?? .distantPast) < (shotAt[$1] ?? .distantPast) }.prefix(limit))
    }

    /// 演示模式切换时旧任务只收尾。等它们真正退出再启动下一批，避免突破并发上限。
    func invalidate() {
        generation &+= 1
        cache.removeAll()
        costs.removeAll()
        shotAt.removeAll()
        active = Batch()
        pending = Batch()
    }

    func prune(keep: Set<UInt32>) {
        cache = cache.filter { keep.contains($0.key) }
        costs = costs.filter { keep.contains($0.key) }
        shotAt = shotAt.filter { keep.contains($0.key) }  // 失败的截图没有 cache 条目
        active.ids.formIntersection(keep)
        pending.ids.formIntersection(keep)
        if pending.ids.isEmpty { pending = Batch() }
    }

    /// 在途的窗口直接共享结果。跨两批的请求只等新增的那一批，回调只执行一次。
    func refresh(_ ids: [UInt32], maxWidth: CGFloat = 520, done: @escaping () -> Void) {
        guard Permissions.screenCapture, !ids.isEmpty else { return }
        let additional = Set(ids).subtracting(active.ids)
        if additional.isEmpty {
            active.callbacks.append(done)
            return
        }
        pending.ids.formUnion(additional)
        pending.maxWidth = max(pending.maxWidth, maxWidth)
        pending.callbacks.append(done)
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            while !pending.ids.isEmpty {
                active = pending
                pending = Batch()
                let token = generation
                let demo = DemoMode.generation
                await captureBatch(token: token, demo: demo)
                let callbacks = active.callbacks
                active = Batch()
                for callback in callbacks where token == generation && demo == DemoMode.generation { callback() }
            }
        }
    }

    private func captureBatch(token: Int, demo: Int) async {
        let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard token == generation, demo == DemoMode.generation else { return }
        let width = active.maxWidth
        let blur = DemoMode.on
        let now = Date()
        // 最小化、其他 Space 或 AX 残留的无图窗口也要轮转，不能让后台刷新一直重试前几张。
        for id in active.ids { shotAt[id] = now }
        defer {
            if shotAt.count > Self.maxTimestamps {
                for (id, _) in shotAt.sorted(by: { $0.value < $1.value }).prefix(shotAt.count - Self.maxTimestamps) {
                    shotAt[id] = nil
                }
            }
        }
        var requested = active.ids
        var windows = (content?.windows ?? []).filter {
            $0.frame.width > 60 && $0.frame.height > 0 && requested.remove($0.windowID) != nil
        }.makeIterator()
        await withTaskGroup(of: (UInt32, CGImage?).self) { group in
            @MainActor func enqueueNext() {
                while let w = windows.next() {
                    guard active.ids.contains(w.windowID) else { continue }
                    group.addTask { (w.windowID, await Self.capture(w, maxWidth: width, blur: blur)) }
                    break
                }
            }
            for _ in 0..<Self.concurrency { enqueueNext() }
            while let (id, image) = await group.next() {
                guard token == generation, demo == DemoMode.generation else { group.cancelAll(); return }
                if active.ids.contains(id), let image { store(image, for: id) }
                enqueueNext()
            }
        }
    }

    private nonisolated static func capture(_ window: SCWindow, maxWidth: CGFloat, blur: Bool) async -> CGImage? {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let cfg = SCStreamConfiguration()
        let scale = min(1, maxWidth / window.frame.width, 800 / window.frame.height)
        cfg.width = max(1, Int(window.frame.width * scale * 2))
        cfg.height = max(1, Int(window.frame.height * scale * 2))
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else { return nil }
        return blur ? DemoMode.blur(img) : img
    }

    private func store(_ image: CGImage, for id: UInt32) {
        shotAt[id] = Date()
        cache[id] = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
        costs[id] = image.bytesPerRow * image.height
        while cache.count > Self.maxImages || costs.values.reduce(0, +) > Self.maxBytes {
            guard let oldest = cache.keys.min(by: { (shotAt[$0] ?? .distantPast) < (shotAt[$1] ?? .distantPast) }) else { break }
            cache[oldest] = nil
            costs[oldest] = nil
        }
    }
}
