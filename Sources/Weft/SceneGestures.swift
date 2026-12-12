import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

// MARK: - 像切系统桌面一样切场景
//
// Weft 接管以后实际上只有一个系统桌面，所以把切桌面的两个老习惯拿来切场景：
// - ⌃← / ⌃→：第一下只浮出卡片（停在这块屏现在的场景上），按住 ⌃ 再按方向键才挪；松开 ⌃ 摆出来。
//   没挪就松开 ⌃：卡片留着，变成普通的场景切换器（方向键 / Tab / 回车）
// - 四指左右滑：卡片跟着手指走，抬手摆出来
// 只在舞台模式下接管；没开舞台时原样交给系统。

/// ⌃← / ⌃→。要抢在系统「切换桌面」快捷键之前拿到按键，只能用事件截取（需要辅助功能权限，Weft 本来就有）
final class SceneKeys {
    /// 现在要不要接管（舞台开着且用户启用切换手势）
    var enabled: () -> Bool = { false }
    /// 第一下：只浮出来
    var onOpen: () -> Void = {}
    /// 刚按下 ⌃
    var onPress: () -> Void = {}
    var onStep: (Int) -> Void = { _ in }
    /// 按着 ⌃ 时按 Tab：换目标屏
    var onTab: () -> Void = {}
    var onCommit: () -> Void = {}
    var onCancel: () -> Void = {}
    /// 敲字节奏脉冲（绝不读取任何按键内容或字符，仅在非安全输入时按节流通知灯效引擎）
    var onKeystroke: (() -> Void)?
    var log: (String) -> Void = { _ in }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// 正在「按住 ⌃ 选场景」
    fileprivate var holding = false
    fileprivate var lastPulseAt: CFAbsoluteTime = 0

    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    /// 截取最后一次收到按键的时间
    fileprivate var lastSeen = Date()
    private var watchdog: Timer?
    private var generation = 0

    /// 截取跑了几天后可能「系统说开着、其实一个键都收不到」（⌃←→ 突然没反应，重启 Weft 才好）。
    /// 每 10 秒对一下：系统刚收到过按键，我们却很久没收到 → 拆掉重新接上
    private func watch() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.isRunning {
                if self.holding { self.cancelHolding() }
                if AXIsProcessTrusted() { self.stop(); self.start() }
                return
            }
            let sys = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
            // 输密码时（安全输入）系统本来就不给截取按键，不算坏了
            guard sys < 10, !IsSecureEventInputEnabled(), Date().timeIntervalSince(self.lastSeen) > sys + 20 else { return }
            self.log("按键截取收不到按键了，重新接上")
            self.stop(); self.start()
        }
    }

    func start() {
        if watchdog == nil { watch() }
        guard tap == nil else { return }
        generation &+= 1
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: sceneKeysCallback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        lastSeen = Date()
    }

    func stop() {
        watchdog?.invalidate(); watchdog = nil
        cancelHolding()
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        tap = nil; source = nil
    }

    private func cancelHolding() {
        generation &+= 1
        guard holding else { return }
        holding = false
        let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token else { return }
            self.onCancel()
        }
    }

    fileprivate func reenable() {
        cancelHolding()
        if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
    }

    private func enqueue(_ action: @escaping (SceneKeys) -> Void) {
        let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token, self.enabled() else { return }
            action(self)
        }
    }

    /// 返回 true = 这个按键归 Weft，系统看不到
    fileprivate func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        lastSeen = Date()
        let flags = e.flags
        if type == .flagsChanged {
            if holding && !flags.contains(.maskControl) {
                holding = false
                enqueue { $0.onCommit() }
            } else if !holding && flags.contains(.maskControl) {
                // 刚按下 ⌃：可能马上要按方向键，先在下一轮把窗口列表准备好（不在截取回调里做，免得拖慢按键）
                enqueue { $0.onPress() }
            }
            return false
        }
        guard type == .keyDown else { return false }
        if let pulse = onKeystroke, !IsSecureEventInputEnabled() {
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastPulseAt >= 0.055 {
                lastPulseAt = now
                DispatchQueue.main.async { pulse() }
            }
        }
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        if holding && code == 53 {   // Esc：不换了
            cancelHolding()
            return true
        }
        if holding && code == 48 {   // ⌃Tab：换屏（卡片开着的时候才接管，平时 ⌃Tab 照常给浏览器之类）
            if flags.contains(.maskAlternate) { cancelHolding(); return false } // ⌃⌥Tab 交给全局往返快捷键
            enqueue { $0.onTab() }
            return true
        }
        guard code == 123 || code == 124 else { return false }
        // 只认「只按了 ⌃」：普通方向键和 ⌃⌥← 等直接放行，绝不在 HID 回调里打日志写盘
        guard flags.contains(.maskControl), flags.intersection([.maskCommand, .maskAlternate, .maskShift]).isEmpty else { return false }
        guard holding || MainActor.assumeIsolated({ enabled() }) else { return false }
        let step = code == 124 ? 1 : -1
        holding = true
        // 首步、连按、换屏和松键提交都排到同一主队列，按事件顺序执行。
        enqueue { keys in
            keys.log("⌃方向键 code=\(code)")
            keys.onStep(step)
        }
        return true
    }
}

private func sceneKeysCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let keys = Unmanaged<SceneKeys>.fromOpaque(refcon).takeUnretainedValue()
    // 系统嫌我们处理太慢会把截取关掉：马上再打开
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        keys.reenable()
        return Unmanaged.passUnretained(event)
    }
    return keys.handle(type, event) ? nil : Unmanaged.passUnretained(event)
}

// MARK: - 四指左右滑

/// 读触控板的原始触点（私有框架 MultitouchSupport，BetterTouchTool、MiddleClick 都是这么做的）。
/// 只读，不拦截：系统自己的四指手势照常发生（只有一个桌面时就是轻轻弹一下）。
final class SceneSwipe {
    var enabled: () -> Bool = { false }
    var onStep: (Int) -> Void = { _ in }
    var onCommit: () -> Void = {}
    /// 手指刚搭上（还没滑）：预先准备
    var onTouch: () -> Void = {}
    /// 几根手指算数
    var fingers = 4
    /// 手指横向走多远换一个场景（触控板宽度的比例）
    var stepDistance: Float = 0.08

    private(set) var running = false
    private var devices: [UnsafeMutableRawPointer] = []
    /// 复用单个 framework 句柄，避免每次 restart() 泄露 dlopen 引用计数
    private static let mtFramework: UnsafeMutableRawPointer? = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)

    func start() {
        guard !running, let fw = Self.mtFramework,
              let pList = dlsym(fw, "MTDeviceCreateList"), let pReg = dlsym(fw, "MTRegisterContactFrameCallback"),
              let pStart = dlsym(fw, "MTDeviceStart") else { return }
        typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
        typealias Register = @convention(c) (UnsafeMutableRawPointer, MTCallback) -> Void
        typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
        let createList = unsafeBitCast(pList, to: CreateList.self)
        let register = unsafeBitCast(pReg, to: Register.self)
        let startDev = unsafeBitCast(pStart, to: Start.self)
        guard let list = createList()?.takeRetainedValue() as? [AnyObject] else { return }
        guard !list.isEmpty else { return }
        SwipeState.shared.attach(self)
        for d in list {
            let dev = Unmanaged.passRetained(d).toOpaque()
            register(dev, swipeCallback)
            startDev(dev, 0)
            devices.append(dev)
        }
        running = !devices.isEmpty
    }

    /// 睡眠唤醒、插拔外接触控板以后，系统会重建触控板设备，之前登记的回调就收不到触点了（四指滑突然没反应）。
    /// 这时整个拆掉重新登记一遍
    func restart() {
        stop()
        start()
    }

    func cancelGesture() { SwipeState.shared.invalidate(owner: self, detach: false) }

    func stop() {
        // 先使回调失效，再注销设备；注销可能同步等待触控板线程，不能持锁。
        SwipeState.shared.invalidate(owner: self, detach: true)
        if running, let fw = Self.mtFramework {
            typealias Unregister = @convention(c) (UnsafeMutableRawPointer, MTCallback) -> Void
            typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Void
            let unreg = dlsym(fw, "MTUnregisterContactFrameCallback").map { unsafeBitCast($0, to: Unregister.self) }
            let stopDev = dlsym(fw, "MTDeviceStop").map { unsafeBitCast($0, to: Stop.self) }
            for dev in devices {
                unreg?(dev, swipeCallback)
                stopDev?(dev)
                Unmanaged<AnyObject>.fromOpaque(dev).release()
            }
        }
        devices.removeAll()
        running = false
    }

    fileprivate enum Event { case touch, step(Int), commit }

    fileprivate func enqueue(_ event: Event, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, SwipeState.shared.isCurrent(self, generation: generation) else { return }
            guard self.enabled() else { self.cancelGesture(); return }
            switch event {
            case .touch: self.onTouch()
            case .step(let n): self.onStep(n)
            case .commit: self.onCommit()
            }
        }
    }
}

typealias MTCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

/// 手势进行中的状态（回调在触控板自己的线程上）
private final class SwipeState {
    static let shared = SwipeState()
    private weak var owner: SceneSwipe?
    private var generation = 0
    private var fingers = 4
    private var stepDistance: Float = 0.08
    private let lock = NSLock()

    func attach(_ swipe: SceneSwipe) {
        lock.withLock {
            resetLocked()
            owner = swipe
            fingers = swipe.fingers; stepDistance = swipe.stepDistance
        }
    }

    func invalidate(owner swipe: SceneSwipe, detach: Bool) {
        lock.withLock {
            guard owner === swipe else { return }
            resetLocked()
            if detach { owner = nil }
        }
    }

    func isCurrent(_ swipe: SceneSwipe, generation token: Int) -> Bool {
        lock.withLock { owner === swipe && generation == token }
    }
    var tracking = false
    /// 方向定了没有：0 还没定，1 横着（归 Weft），-1 竖着（调度中心之类，这次手势不管）
    var axis = 0
    var startX: Float = 0, startY: Float = 0
    var baseX: Float = 0
    var lastX: Float = 0, lastY: Float = 0
    var lastCount = 0
    /// 手指数掉下去的帧数（手指偶尔被认丢一两帧，不能当成抬手）
    var lowFrames = 0
    var stepped = false
    private func resetLocked() {
        generation &+= 1
        tracking = false; stepped = false; axis = 0; lowFrames = 0
    }

    /// 每帧触点。MTTouch 结构 96 字节，归一化坐标 (x, y) 在偏移 32。
    func handle(_ touches: UnsafeMutableRawPointer?, _ count: Int32) -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        guard let owner else { return 0 }
        let n = Int(count)
        if n >= fingers, let touches {
            lowFrames = 0
            var sx: Float = 0, sy: Float = 0
            for i in 0..<n {
                let p = touches.advanced(by: i * 96 + 32).assumingMemoryBound(to: Float.self)
                sx += p[0]; sy += p[1]
            }
            let x = sx / Float(n), y = sy / Float(n)
            if !tracking {
                tracking = true; axis = 0; stepped = false
                startX = x; startY = y; baseX = x; lastX = x; lastY = y; lastCount = n
                owner.enqueue(.touch, generation: generation)
                return 0
            }
            // 手指数变了（多搭了一根 / 少认了一根）：平均位置会跳，从这里重新算，不当成滑动
            if n != lastCount { lastCount = n; baseX = x - (lastX - baseX); startY = y - (lastY - startY); startX = x - (lastX - startX); lastX = x; lastY = y; return 0 }
            lastX = x; lastY = y
            // 先定方向：走出一小段后看横着多还是竖着多，定了这次手势就不再变（以前斜一点就一直不动）
            if axis == 0 {
                let ax = abs(x - startX), ay = abs(y - startY)
                guard max(ax, ay) >= 0.025 else { return 0 }
                axis = ax >= ay * 0.8 ? 1 : -1
            }
            guard axis == 1 else { return 0 }
            let dx = x - baseX
            guard abs(dx) >= stepDistance else { return 0 }
            // 手指往左 = 去右边那个（和切系统桌面一样）
            owner.enqueue(.step(dx < 0 ? 1 : -1), generation: generation)
            stepped = true
            baseX += dx < 0 ? -stepDistance : stepDistance   // 多出来的距离留给下一格，滑得快也不丢格
        } else if tracking {
            // 全抬起来了才算结束；只是少认了一两帧的手指，等等看
            lowFrames += 1
            guard n == 0 || lowFrames >= 6 else { return 0 }
            tracking = false
            axis = 0
            if stepped { stepped = false; owner.enqueue(.commit, generation: generation) }
        }
        return 0
    }
}

private let swipeCallback: MTCallback = { _, touches, count, _, _ in
    SwipeState.shared.handle(touches, count)
}
