import Foundation

/// 统一低频心跳协调器：把原本分散在 DockPresence、CoveredHint、ParkVeil、AppDelegate 屏幕兜底里的
/// 多个独立 Timer 合并为一个对齐的 2 秒主线程节拍，减少 CPU 唤醒与状态竞态。
@MainActor
final class TickCoordinator {
    static let shared = TickCoordinator()
    private var timer: Timer?
    private var tasks: [String: () -> Void] = [:]

    func register(_ id: String, action: @escaping () -> Void) {
        tasks[id] = action
        ensureRunning()
    }

    func unregister(_ id: String) {
        tasks[id] = nil
        if tasks.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func ensureRunning() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
    }

    private func fire() {
        for fn in tasks.values { fn() }
    }
}
