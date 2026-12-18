import AppKit

@_silgen_name("CGSMainConnectionID") func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces") func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> Unmanaged<CFArray>?
@_silgen_name("CGSCopySpacesForWindows") func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ wids: CFArray) -> Unmanaged<CFArray>?
import ApplicationServices
import CoreGraphics

/// 私有但被 AltTab / yabai / Rectangle 等广泛使用的 API：AX 元素 → CGWindowID
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// PID 可复用，归还原生隐藏时还要核对 App 和进程启动时间。
public struct AppInstance: Hashable {
    public let pid: Int32
    public let bundleID: String
    public let launchedAt: Date?

    public init(pid: Int32, bundleID: String, launchedAt: Date? = nil) {
        self.pid = pid; self.bundleID = bundleID; self.launchedAt = launchedAt
    }
}

/// 窗口操作的抽象。真实实现走 AX；测试 / AI 演练用假实现。
public protocol WindowActions: AnyObject {
    func windows() -> [WindowInfo]
    func windows(refreshing bundles: Set<String>) -> [WindowInfo]
    func profile() -> DisplayProfile
    @discardableResult func focus(_ id: UInt32) -> Bool
    @discardableResult func setFrame(_ id: UInt32, _ frame: CGRect) -> Bool
    @discardableResult func setMinimized(_ id: UInt32, _ minimized: Bool) -> Bool
    /// 只返回本次调用确实隐藏的实例。原来就隐藏的进程不属于舞台。
    func hideApp(pid: Int32, bundleID: String) -> AppInstance?
    func hiddenInstances(bundleID: String) -> Set<AppInstance>
    @discardableResult func unhideApp(_ instance: AppInstance) -> Bool
    /// App 当前是否处于原生隐藏状态
    func isAppHidden(bundleID: String) -> Bool
    /// 窗口是否还存在（关掉才算不存在；锁屏、切桌面时看不到不算）
    func exists(_ id: UInt32) -> Bool
    /// 现在能不能可靠地看到窗口（锁屏、登录窗口在前面时不能）
    var canObserve: Bool { get }
    /// 只要位置（便宜）：排版后校验用
    func frames(of ids: [UInt32]) -> [UInt32: CGRect]
    /// 每块屏现在显示的是第几个系统桌面（Space id）
    func displaySpaces() -> [String: Int]
    /// 每块屏当前实际存在的普通桌面 Space ID 集合（空字典表示未知/测试桩）
    func existingDisplaySpaces() -> [String: Set<Int>]
    func fullscreenDisplays() -> Set<String>
}

public extension WindowActions {
    func windows(refreshing bundles: Set<String>) -> [WindowInfo] { windows() }
    func displaySpaces() -> [String: Int] { [:] }
    func existingDisplaySpaces() -> [String: Set<Int>] { [:] }
    func fullscreenDisplays() -> Set<String> { [] }
    func exists(_ id: UInt32) -> Bool { windows().contains { $0.id == id } }
    var canObserve: Bool { true }
    func isHidden(_ w: WindowInfo) -> Bool {
        hiddenInstances(bundleID: w.bundleID).contains { $0.pid == w.pid }
    }
    func isAppHidden(bundleID: String) -> Bool { false }
    func frames(of ids: [UInt32]) -> [UInt32: CGRect] {
        let set = Set(ids)
        return Dictionary(windows().filter { set.contains($0.id) }.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
    }
}

public enum Permissions {
    public static var accessibility: Bool { AXIsProcessTrusted() }

    /// 弹出系统的辅助功能授权提示
    public static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// 录屏权限：仅用于读取「其他桌面」窗口的标题，可选
    public static var screenCapture: Bool { CGPreflightScreenCaptureAccess() }
    public static func requestScreenCapture() { _ = CGRequestScreenCaptureAccess() }
}

/// 一次 AX 枚举的有效范围。失败/未重读的 PID 保留旧句柄，已退出或窗口号易主时立即淘汰。
package struct AXWindowInventory {
    let active: Set<Int32>
    let refreshed: Set<Int32>
    let windows: [UInt32: WindowInfo]

    package init(active: Set<Int32>, refreshed: Set<Int32>, windows: [UInt32: WindowInfo]) {
        self.active = active; self.refreshed = refreshed; self.windows = windows
    }

    package func keeps(_ id: UInt32, pid: Int32) -> Bool {
        guard active.contains(pid) else { return false }
        if let w = windows[id] { return w.pid == pid }
        return !refreshed.contains(pid)
    }
}

package enum WindowOcclusion {
    package static let coveredRatio: CGFloat = 0.35

    package static func isSmall(_ frame: CGRect, in visible: CGRect) -> Bool {
        frame.width < min(700, visible.width * 0.45) || frame.height < min(520, visible.height * 0.55)
    }

    /// 先裁到窗口可见部分。每两个相邻 x 边界之间，合并所有相交的 y 区间，重叠部分只算一次。
    package static func coveredArea(in visible: CGRect, by blockers: [CGRect]) -> CGFloat {
        let rects = blockers.map { $0.intersection(visible) }.filter { !$0.isEmpty }.sorted { $0.minY < $1.minY }
        guard rects.count > 1 else { return rects.first.map { $0.width * $0.height } ?? 0 }
        let xs = rects.flatMap { [$0.minX, $0.maxX] }.sorted()
        var area: CGFloat = 0
        for (left, right) in zip(xs, xs.dropFirst()) where left < right {
            var end = visible.minY
            for r in rects where r.minX < right && r.maxX > left && r.maxY > end {
                area += (right - left) * (r.maxY - max(r.minY, end))
                end = r.maxY
            }
        }
        return area
    }
}

public final class SystemWindows: WindowActions {
    private var terminationObserver: NSObjectProtocol?

    public init() {
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.forgetProcess(app.processIdentifier)
            }
    }

    deinit {
        if let terminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver) }
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
    }

    /// 缓存 id → AX 元素，供后续操作使用
    private var axCache: [UInt32: (pid: pid_t, element: AXUIElement)] = [:]
    private let ignoredBundles: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter",
        "com.apple.notificationcenterui", "com.apple.Spotlight",
        "com.apple.UserNotificationCenter", "com.apple.CoreServicesUIAgent",
        "com.apple.universalcontrol", "com.apple.TextInputMenuAgent",
        "com.apple.TextInputSwitcher", "com.apple.Siri",
        "com.apple.ScreenContinuityShell",
    ]

    /// 排除输入法与系统内置悬浮辅助进程（避免微信输入法等被误抓进工作区）
    private func isIgnoredApp(_ app: NSRunningApplication) -> Bool {
        let bid = app.bundleIdentifier ?? ""
        if ignoredBundles.contains(bid) { return true }
        if bid.localizedCaseInsensitiveContains("inputmethod") { return true }
        if let path = app.bundleURL?.path, path.contains("/Input Methods/") { return true }
        return false
    }

    // MARK: - 显示器

    public func profile() -> DisplayProfile {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let mainID = CGMainDisplayID()
        let displays: [DisplayInfo] = NSScreen.screens.compactMap { s in
            guard let num = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(num.uint32Value)
            let uuid: String
            if let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                uuid = CFUUIDCreateString(nil, u) as String
            } else {
                uuid = "display-\(id)"
            }
            return DisplayInfo(id: id, uuid: uuid, name: s.localizedName,
                               frame: Self.toCG(s.frame, primaryHeight: primaryHeight),
                               visible: Self.toCG(s.visibleFrame, primaryHeight: primaryHeight),
                               isMain: id == mainID, isBuiltin: CGDisplayIsBuiltin(id) != 0)
        }
        return DisplayProfile(displays: displays)
    }

    /// NSScreen（左下原点）→ CG（左上原点）
    static func toCG(_ r: NSRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    // MARK: - 窗口

    // MARK: 缓存
    //
    // 逐个 App 问 AX 拿窗口很慢（20 多个 App 要 ~190ms，卡主线程）。
    // 改成：每个 App 读一次就缓存，靠 AX 通知（新建 / 关闭 / 改标题 / 最小化）把它标「脏」，下次只重读脏的那几个；
    // 位置和尺寸每次从窗口服务器（CG）取，几毫秒，不用问 App。

    private struct AXEntry {
        var id: UInt32
        var element: AXUIElement
        var title: String
        var minimized: Bool
        var fixed: Bool
        var axFrame: CGRect
    }
    private let lock = NSRecursiveLock()
    // 窗口列表还会过滤无标题、隐藏及特殊窗口，不能用过滤后的空集推断进程可退出。
    private var axEmpty = Set<Int32>()
    private var windowless = Set<Int32>()
    package var confirmedWindowless: Set<Int32> { lock.withLock { windowless } }
    private var appEntries: [pid_t: [AXEntry]] = [:]
    private var appReadAt: [pid_t: Date] = [:]
    private var policyCache: [pid_t: NSApplication.ActivationPolicy] = [:]
    private var policyAt = Date.distantPast
    private var dirty = Set<pid_t>()
    private var observers: [pid_t: AXObserver] = [:]
    private var watched: [UInt32: pid_t] = [:]
    private var last: [UInt32: WindowInfo] = [:]
    /// 没收到通知也会定期重读一次（有的 App 不发通知），每轮最多重读几个，摊开开销
    public var staleAfter: TimeInterval = 20
    /// 窗口列表变了（AX 通知）：界面可以据此刷新
    public var onChange: () -> Void = {}

    func markDirty(_ pid: pid_t) {
        lock.lock(); dirty.insert(pid); lock.unlock()
    }

    private func forgetProcess(_ pid: pid_t) {
        lock.lock(); defer { lock.unlock() }
        axEmpty.remove(pid)
        windowless.remove(pid)
        appEntries[pid] = nil; appReadAt[pid] = nil; policyCache[pid] = nil
        dirty.remove(pid)
        axCache = axCache.filter { $0.value.pid != pid }
        watched = watched.filter { $0.value != pid }
        last = last.filter { $0.value.pid != pid }
        if let o = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode)
        }
    }

    private static let appNotes = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification]
    private static let windowNotes = [kAXUIElementDestroyedNotification, kAXTitleChangedNotification,
                                      kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification]

    private func observe(_ pid: pid_t, _ axApp: AXUIElement) -> AXObserver? {
        if let o = observers[pid] { return o }
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, element, note, refcon in
            guard let refcon else { return }
            let me = Unmanaged<SystemWindows>.fromOpaque(refcon).takeUnretainedValue()
            // 焦点变化不影响窗口列表，不标脏
            if (note as String) == (kAXFocusedWindowChangedNotification as String) { me.onFocusNote(); return }
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success, pid > 0 { me.markDirty(pid) }
            me.dirtyFromCallback()
        }
        guard AXObserverCreate(pid, cb, &obs) == .success, let obs else { return nil }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        for n in Self.appNotes { AXObserverAddNotification(obs, axApp, n as CFString, ref) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observers[pid] = obs
        return obs
    }

    /// 有变化：合并成一次 onChange（同一轮里来十个通知也只刷新一次）
    private var pendingNote = false
    private func dirtyFromCallback() {
        lock.lock(); anyChange = true; lock.unlock()
        if !pendingNote {
            pendingNote = true
            DispatchQueue.main.async { [weak self] in self?.pendingNote = false; self?.onChange() }
        }
    }
    private var anyChange = false
    /// 焦点切换（⌘Tab、点窗口）：舞台模式靠它即时响应，不用等轮询
    public var onFocusChange: () -> Void = {}
    private func onFocusNote() { DispatchQueue.main.async { [weak self] in self?.onFocusChange() } }

    public func windows() -> [WindowInfo] { windows(refreshing: []) }

    /// Qt 等程序解隐藏时可能连续几轮报告零个窗口，按需绕过 20 秒缓存。
    public func windows(refreshing bundles: Set<String>) -> [WindowInfo] {
        lock.lock(); defer { lock.unlock() }
        let prof = profile()
        // 1) CG：所有桌面的普通窗口（layer 0），按 z 序从前到后
        let opts: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        let inventoryCG = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]]
        let cgList = inventoryCG ?? []
        var cgByID: [UInt32: (pid: Int32, bounds: CGRect, name: String, onScreen: Bool, z: Int)] = [:]
        for (z, item) in cgList.enumerated() {
            guard (item[kCGWindowLayer as String] as? Int) == 0,
                  let id = item[kCGWindowNumber as String] as? UInt32,
                  let pid = item[kCGWindowOwnerPID as String] as? Int32,
                  let bd = item[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: bd),
                  bounds.width >= 60, bounds.height >= 40
            else { continue }
            let alpha = item[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0 else { continue }
            cgByID[id] = (pid, bounds, item[kCGWindowName as String] as? String ?? "",
                          item[kCGWindowIsOnscreen as String] as? Bool ?? false, z)
        }

        // 2) AX：能拿到句柄的窗口（当前桌面 + 最小化），拿真实标题 / 状态。只重读有变化的 App
        var result: [UInt32: WindowInfo] = [:]
        // 普通 App + 有正常大窗口的「菜单栏 App」（magpie 这类没有 Dock 图标、但开着主窗口的）。
        // 以前只认普通 App，菜单栏 App 的窗口舞台藏不掉、一直躲在后面
        let cgPIDs = Set(cgByID.values.filter { $0.bounds.width >= 400 && $0.bounds.height >= 300 }.map(\.pid))
        let me = ProcessInfo.processInfo.processIdentifier
        // activationPolicy 每问一次都要跨进程问 LaunchServices（一百多个进程就是一百多次）：按进程缓存，10 秒刷新一次
        let now0 = Date()
        if now0.timeIntervalSince(policyAt) > 10 { policyCache.removeAll(); policyAt = now0 }
        let running = NSWorkspace.shared.runningApplications
        let runningPIDs = Set(running.map(\.processIdentifier))
        policyCache = policyCache.filter { runningPIDs.contains($0.key) }
        let apps = running.filter { a in
            let pid = a.processIdentifier
            guard pid != me, !isIgnoredApp(a) else { return false }
            let pol = policyCache[pid] ?? { let p = a.activationPolicy; policyCache[pid] = p; return p }()
            return pol == .regular || (pol == .accessory && cgPIDs.contains(pid))
        }
        let appByPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        // 退出了的 App：丢掉缓存
        let active = Set(appByPID.keys)
        dirty.formIntersection(active)
        for pid in Set(appReadAt.keys).union(observers.keys).union(appEntries.keys).subtracting(active) {
            forgetProcess(pid)
        }

        var refreshed = Set<pid_t>()
        if Permissions.accessibility {
            // 有 AX 通知但不知道是哪个 App：看 CG 里窗口集合变了的 App（新建 / 关闭）+ 标题变了的
            if anyChange {
                anyChange = false
                for app in apps {
                    let pid = app.processIdentifier
                    guard let cached = appEntries[pid] else { continue }
                    let cgIDs = Set(cgByID.filter { $0.value.pid == pid && $0.value.onScreen }.map(\.key))
                    let known = Set(cached.filter { !$0.minimized }.map(\.id))
                    // 当前桌面上看得见的窗口集合变了 → 重读
                    if !cgIDs.subtracting(known).isEmpty || !known.subtracting(cgByID.keys).isEmpty { dirty.insert(pid) }
                    // 标题变了（CG 有录屏权限时能看到标题）
                    for e in cached { if let c = cgByID[e.id], !c.name.isEmpty, c.name != e.title { dirty.insert(pid); break } }
                }
                // 最小化 / 还原：CG 的 onScreen 和缓存对不上
                for app in apps {
                    let pid = app.processIdentifier
                    for e in appEntries[pid] ?? [] {
                        if let c = cgByID[e.id], c.onScreen == e.minimized { dirty.insert(pid); break }
                    }
                }
            }
            let now = Date()
            var staleBudget = 2
            for app in apps {
                let pid = app.processIdentifier
                let force = bundles.contains(app.bundleIdentifier ?? "")
                var need = force || appEntries[pid] == nil || dirty.contains(pid)
                if !need, let t = appReadAt[pid], now.timeIntervalSince(t) > staleAfter, staleBudget > 0 { need = true; staleBudget -= 1 }
                if need {
                    // 读失败（App 卡住、锁屏）：保留上一次的结果，不当成「窗口都关了」
                    if let fresh = readApp(pid) { appEntries[pid] = fresh; refreshed.insert(pid) }
                    appReadAt[pid] = now
                    dirty.remove(pid)
                }
                for e in appEntries[pid] ?? [] {
                    // 位置、尺寸用 CG 的（实时、便宜）；CG 没有的（极少）用读 AX 时记下的
                    guard cgByID[e.id].map({ $0.pid == pid }) ?? true else { continue }
                    let frame = cgByID[e.id]?.bounds ?? e.axFrame
                    guard frame.width >= 60, frame.height >= 40 else { continue }
                    axCache[e.id] = (pid, e.element)
                    var w = WindowInfo(
                        id: e.id, pid: pid, bundleID: app.bundleIdentifier ?? "",
                        appName: app.localizedName ?? "", title: e.title, frame: frame,
                        displayUUID: prof.display(containing: frame.center)?.uuid,
                        isMinimized: e.minimized, axAvailable: !force || refreshed.contains(pid),
                        zIndex: cgByID[e.id]?.z ?? 10_000)
                    if e.fixed { w.fixedSize = true }
                    result[e.id] = w
                }
            }
        }
        // 也覆盖 focusedWindow 临时写入、从没进入过 appEntries 的句柄。仅 CG 可见不算 AX 重读成功。
        let inventory = AXWindowInventory(active: active, refreshed: refreshed, windows: result)
        axCache = axCache.filter { inventory.keeps($0.key, pid: $0.value.pid) }
        watched = watched.filter { inventory.keeps($0.key, pid: $0.value) }

        // 3) 只有 CG 能看到的窗口（通常在其他桌面）
        let current = SystemWindows.currentSpaces()
        for (id, c) in cgByID where result[id] == nil {
            guard let app = appByPID[c.pid] else { continue }
            // 当前屏可见却拿不到 AX 句柄的多半是浮层；
            // 没有标题的（未授予录屏权限，或是 App 的隐藏辅助窗口）无法辨认，也跳过
            if c.onScreen && Permissions.accessibility { continue }
            if c.name.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            // 不属于任何桌面的 = App 预先建好、但没显示出来的隐藏窗口（钉钉的 ConvTabListView 之类），点了也没反应
            if !SystemWindows.isOnAnySpace(id) { continue }
            // 在「正在显示的桌面」上却不在屏幕上 = 隐藏窗口（微信那个 280×380 的小窗之类），不是在别的桌面
            if !c.onScreen, SystemWindows.spaces(of: id).isSubset(of: current), !current.isEmpty { continue }
            result[id] = WindowInfo(
                id: id, pid: c.pid, bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "",
                title: c.name, frame: c.bounds, displayUUID: prof.display(containing: c.bounds.center)?.uuid,
                isMinimized: false, axAvailable: false, zIndex: c.z + 20_000)
        }
        windowless = []
        if inventoryCG != nil, Permissions.accessibility, canObserve {
            windowless = axEmpty.intersection(active).subtracting(cgByID.values.map(\.pid))
        }
        last = result
        return result.values.sorted { $0.zIndex < $1.zIndex }
    }

    /// 调试：直接问一个 App 的窗口，带错误码
    public func debugRead(_ pid: pid_t) -> String {
        lock.lock(); defer { lock.unlock() }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 1.0)
        var raw: CFTypeRef?
        let t = Date()
        let err = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &raw)
        var out = "pid \(pid) err=\(err.rawValue) \(Int(Date().timeIntervalSince(t) * 1000))ms count=\((raw as? [AXUIElement])?.count ?? -1) cached=\(appEntries[pid]?.count ?? -1) dirty=\(dirty.contains(pid))\n"
        for w in (raw as? [AXUIElement]) ?? [] {
            var wid: CGWindowID = 0
            _ = _AXUIElementGetWindow(w, &wid)
            let sub: String = w.attr(kAXSubroleAttribute) ?? "nil"
            out += "  \(wid) sub=\(sub) title=\((w.attr(kAXTitleAttribute) as String?) ?? "")\n"
        }
        return out
    }

    /// 读一个 App 的全部窗口（慢路径）
    private func readApp(_ pid: pid_t) -> [AXEntry]? {
        axEmpty.remove(pid)
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        let obs = observe(pid, axApp)
        var raw: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &raw)
        // 没有窗口的 App 会返回空数组或 noValue；超时 / 无法通信才算「读失败」
        guard canObserve, err == .success || err == .noValue else { return nil }
        guard err == .success, let axWins = raw as? [AXUIElement] else {
            if NSRunningApplication(processIdentifier: pid)?.isHidden == true, let old = appEntries[pid], !old.isEmpty { return nil }
            return []
        }
        // 微信 4.x（Qt）等 App 在原生隐藏（⌘H）期间会临时撤掉 AX 窗口列表（返回空数组）：
        // 保留隐藏前的窗口缓存，避免场景在切换器里一会有一会没有
        if axWins.isEmpty, NSRunningApplication(processIdentifier: pid)?.isHidden == true,
           let old = appEntries[pid], !old.isEmpty {
            return nil
        }
        // 锁屏 / 屏保时 AX 会回一堆「没有窗口号」的假窗口：当成读失败，保留上一次的结果
        if axWins.isEmpty { axEmpty.insert(pid) }
        var out: [AXEntry] = []
        var zero = 0
        for w in axWins {
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(w, &wid) == .success, wid != 0 else { zero += 1; continue }
            let subrole: String? = w.attr(kAXSubroleAttribute)
            guard subrole == nil || subrole == (kAXStandardWindowSubrole as String) || subrole == (kAXDialogSubrole as String)
            else { continue }
            var settable: DarwinBoolean = true
            AXUIElementIsAttributeSettable(w, kAXSizeAttribute as CFString, &settable)
            out.append(AXEntry(id: wid, element: w, title: w.attr(kAXTitleAttribute) ?? "",
                               minimized: w.attr(kAXMinimizedAttribute) ?? false, fixed: !settable.boolValue,
                               axFrame: w.frame ?? .zero))
            if let obs, watched[wid] != pid {
                let ref = Unmanaged.passUnretained(self).toOpaque()
                for n in Self.windowNotes { AXObserverAddNotification(obs, w, n as CFString, ref) }
                watched[wid] = pid
            }
        }
        // 有窗口但一个窗口号都拿不到 = 读坏了（锁屏、App 卡住），别当成「没有窗口」缓存起来
        if out.isEmpty && zero > 0 { return nil }
        return out
    }

    /// 窗口的最新位置（只问窗口服务器，~1ms）。给舞台排完版后校验用
    public func frames(of ids: [UInt32]) -> [UInt32: CGRect] {
        guard !ids.isEmpty else { return [:] }
        // 这个 API 要的是「窗口号本身」组成的数组（指针值），传 NSNumber 会什么都拿不到
        var values: [UnsafeRawPointer?] = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let arr = CFArrayCreate(nil, &values, values.count, nil),
              let list = CGWindowListCreateDescriptionFromArray(arr) as? [[String: Any]] else { return [:] }
        var out: [UInt32: CGRect] = [:]
        for item in list {
            guard let id = item[kCGWindowNumber as String] as? UInt32,
                  let bd = item[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: bd) else { continue }
            out[id] = b
        }
        return out
    }

    /// 上一次枚举的结果（不重新枚举）
    public func lastKnown(_ id: UInt32) -> WindowInfo? { lock.lock(); defer { lock.unlock() }; return last[id] }

    /// 上一次枚举的全部窗口快照（不阻塞 AX IPC，供热路径/手势回调使用）
    public func cachedWindows() -> [WindowInfo] {
        lock.lock(); defer { lock.unlock() }
        return last.values.sorted { $0.zIndex < $1.zIndex }
    }

    static func spaces(of id: UInt32) -> Set<Int> {
        Set((CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [id] as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []).map(\.intValue))
    }

    /// 每块屏幕当前显示的桌面
    static func currentSpaces() -> Set<Int> {
        guard let arr = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(arr.compactMap { ($0["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int })
    }

    /// 问窗口服务器：这个窗口还在不在（不受锁屏 / 桌面 / AX 影响）
    public func exists(_ id: UInt32) -> Bool {
        guard let arr = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]] else { return true }
        return !arr.isEmpty
    }

    public func displaySpaces() -> [String: Int] { displaySpaceSnapshot().ids }
    public func existingDisplaySpaces() -> [String: Set<Int>] { displaySpaceSnapshot().existing }
    public func fullscreenDisplays() -> Set<String> { displaySpaceSnapshot().fullscreen }

    /// 幕布也覆盖尚未摆场景的屏。一次查询同时识别这些屏上的当前 Space、所有现存普通桌面 Space 与原生全屏 Space。
    package func displaySpaceSnapshot() -> (ids: [String: Int], existing: [String: Set<Int>], fullscreen: Set<String>) {
        let arr = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]] ?? []
        return Self.spaceSnapshot(arr, allDisplays: profile().displays.map(\.uuid))
    }

    package static func spaceSnapshot(_ spaces: [[String: Any]], allDisplays: @autoclosure () -> [String])
        -> (ids: [String: Int], existing: [String: Set<Int>], fullscreen: Set<String>) {
        var out: [String: Int] = [:]
        var existing: [String: Set<Int>] = [:]
        var fullscreen: Set<String> = []
        for d in spaces {
            guard let current = d["Current Space"] as? [String: Any], let sid = current["ManagedSpaceID"] as? Int,
                  let id = d["Display Identifier"] as? String else { continue }
            let list = (d["Spaces"] as? [[String: Any]]) ?? []
            let type = current["type"] as? Int ?? list.first(where: { $0["ManagedSpaceID"] as? Int == sid })?["type"] as? Int ?? 0
            let desktopIDs = Set(list.compactMap { sp -> Int? in
                guard (sp["type"] as? Int ?? 0) == 0 else { return nil }
                return sp["ManagedSpaceID"] as? Int
            })
            // 「显示器使用独立空间」关掉时只有一个 "Main"：所有屏共用
            for u in id == "Main" ? allDisplays() : [id] {
                out[u] = sid
                if !desktopIDs.isEmpty { existing[u] = desktopIDs }
                if type != 0 { fullscreen.insert(u) }
            }
        }
        return (out, existing, fullscreen)
    }

    /// 锁屏 / 登录窗口在前面时，AX 拿不到窗口：这时不做任何「窗口没了」的判断
    public var canObserve: Bool {
        if let d = CGSessionCopyCurrentDictionary() as? [String: Any] {
            if (d["CGSSessionScreenIsLocked"] as? Bool) == true { return false }
            if (d[kCGSessionOnConsoleKey as String] as? Bool) == false { return false }
        }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow"
    }

    /// 窗口是否属于某个桌面（Space）。隐藏 / 未显示的窗口返回空
    public static func isOnAnySpace(_ id: UInt32) -> Bool {
        guard let arr = CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [id] as CFArray)?.takeRetainedValue() as? [Any]
        else { return true }
        return !arr.isEmpty
    }

    /// 当前聚焦的窗口
    public func focusedWindowID() -> UInt32? {
        let sys = AXUIElementCreateSystemWide()
        guard let app: AXUIElement = sys.attr(kAXFocusedApplicationAttribute),
              let w: AXUIElement = app.attr(kAXFocusedWindowAttribute) else { return nil }
        var wid: CGWindowID = 0
        guard _AXUIElementGetWindow(w, &wid) == .success, wid != 0 else { return nil }
        var pid: pid_t = 0
        if AXUIElementGetPid(w, &pid) == .success {
            lock.lock(); axCache[wid] = (pid, w); lock.unlock()
        }
        return wid
    }

    /// 当前聚焦窗口的轻量信息（不枚举全部窗口，供每秒一次的习惯记录使用）
    public func focusedWindow() -> WindowInfo? {
        guard Permissions.accessibility,
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        guard let w: AXUIElement = axApp.attr(kAXFocusedWindowAttribute) else { return nil }
        var wid: CGWindowID = 0
        guard _AXUIElementGetWindow(w, &wid) == .success, wid != 0 else { return nil }
        lock.lock(); axCache[wid] = (app.processIdentifier, w); lock.unlock()
        let frame = w.frame ?? frames(of: [wid])[wid] ?? .zero
        return WindowInfo(id: wid, pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? "",
                          appName: app.localizedName ?? "", title: w.attr(kAXTitleAttribute) ?? "",
                          frame: frame, displayUUID: frame.isEmpty ? nil : profile().display(containing: frame.center)?.uuid)
    }

    // MARK: - 操作

    private func element(_ id: UInt32) -> AXUIElement? {
        lock.lock()
        let cached = axCache[id]
        lock.unlock()
        if let cached { return cached.element }
        _ = windows()
        lock.lock(); defer { lock.unlock() }
        return axCache[id]?.element
    }

    private func raise(_ e: AXUIElement, app: NSRunningApplication, minimized: Bool) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success, pid == app.processIdentifier else { return false }
        if minimized, AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanFalse) != .success { return false }
        // macOS 14+ 协作式激活可能拒绝后台调用，保留 AX 置前兜底。仅激活应用不能证明目标窗口获焦。
        let axApp = AXUIElementCreateApplication(pid)
        let activated = app.activate(options: [])
        let front = AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
        let raised = AXUIElementPerformAction(e, kAXRaiseAction as CFString) == .success
        let main = AXUIElementSetAttributeValue(e, kAXMainAttribute as CFString, kCFBooleanTrue) == .success
        let focused = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
        if app.isActive, let current: AXUIElement = axApp.attr(kAXFocusedWindowAttribute), CFEqual(current, e) { return true }
        return (activated || front || app.isActive) && (focused || (raised && main))
    }

    @discardableResult
    public func focus(_ id: UInt32) -> Bool {
        let info = lastKnown(id) ?? windows().first(where: { $0.id == id })
        guard let info, let app = NSRunningApplication(processIdentifier: info.pid) else { return false }
        if let e = element(id) { return raise(e, app: app, minimized: info.isMinimized) }
        // 仅显式跨 Space 跳转允许尝试激活。没有 AX 句柄时不报成功，也不排队补抢之后的焦点。
        guard !info.axAvailable else { return false }
        app.activate(options: [])
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(info.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        markDirty(info.pid)
        return false
    }

    public func isCached(_ id: UInt32) -> Bool { lock.lock(); defer { lock.unlock() }; return axCache[id] != nil }

    /// 快速聚焦：只用缓存里的 AX 句柄，不枚举全部窗口（数字槽位要「按下即到」）。句柄失效返回 false
    @discardableResult
    public func quickFocus(_ id: UInt32) -> Bool {
        lock.lock()
        let e = axCache[id]?.element
        lock.unlock()
        guard let e else { return false }
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role) == .success else {
            lock.lock(); axCache[id] = nil; lock.unlock()
            return false
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success, let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return raise(e, app: app, minimized: (e.attr(kAXMinimizedAttribute) as Bool?) == true)
    }

    /// 点窗口的关闭按钮（和用户手点一样：有未保存内容时 App 会自己弹窗确认）
    @discardableResult
    public func close(_ id: UInt32) -> Bool {
        guard let e = element(id), let b: AXUIElement = e.attr(kAXCloseButtonAttribute) else { return false }
        return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
    }

    /// 挪窗口之前先告诉一声（演示模式要先把遮罩挪到目的地，不然窗口先到、遮罩晚一两帧，内容会露出来）
    public var willSetFrame: ((UInt32, CGRect) -> Void)?

    @discardableResult
    public func setFrame(_ id: UInt32, _ frame: CGRect) -> Bool {
        let hadCached: Bool = lock.withLock { axCache[id] != nil }
        guard let e = element(id) else { return false }
        willSetFrame?(id, frame)
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success, pid > 0 else {
            lock.withLock { axCache[id] = nil }
            return false
        }
        if applyFrame(e, pid: pid, frame: frame) { return true }
        // 缓存里的 AX 句柄在解隐藏 / 重建窗口后可能失效：仅重读该进程一次并重试，避免误触发整屏回滚
        lock.withLock { axCache[id] = nil }
        markDirty(pid)
        guard hadCached else { return false }
        _ = windows()
        guard let fresh = lock.withLock({ axCache[id] }), fresh.pid > 0 else { return false }
        if applyFrame(fresh.element, pid: fresh.pid, frame: frame) { return true }
        markDirty(fresh.pid)
        return false
    }

    private func applyFrame(_ e: AXUIElement, pid: pid_t, frame: CGRect) -> Bool {
        // Chrome / Electron 在 AXEnhancedUserInterface 打开时会拒绝变大、还带动画（Rectangle、yabai 也是这么处理的）：
        // 改之前先关掉，改完恢复
        let app = AXUIElementCreateApplication(pid)
        let key = "AXEnhancedUserInterface" as CFString
        var cur: CFTypeRef?
        let enhanced = AXUIElementCopyAttributeValue(app, key, &cur) == .success && (cur as? Bool) == true
        if enhanced { AXUIElementSetAttributeValue(app, key, kCFBooleanFalse) }
        defer { if enhanced { AXUIElementSetAttributeValue(app, key, kCFBooleanTrue) } }
        let resizable = e.isSizeSettable
        // 尺寸 → 位置 → 尺寸：跨屏时避免被旧屏幕尺寸限制，变大时避免被屏幕边缘挡住
        let initialSize = resizable ? e.setSize(frame.size) : true
        var positioned = e.setPosition(frame.origin)
        let sized = resizable ? (e.setSize(frame.size) || initialSize) : true
        if let f = e.frame {
            if abs(f.minX - frame.minX) > 2 || abs(f.minY - frame.minY) > 2 {
                positioned = e.setPosition(frame.origin)
            } else { positioned = true }
            // 固定尺寸的窗口只需移动位置成功；可调尺寸窗口若已到位也直接判成功，异步布局由舞台稍后读回校验。
            if positioned && (!resizable || (abs(f.width - frame.width) <= 2 && abs(f.height - frame.height) <= 2)) { return true }
        }
        return positioned && sized
    }

    @discardableResult
    public func setMinimized(_ id: UInt32, _ minimized: Bool) -> Bool {
        guard let e = element(id) else { return false }
        return AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString,
                                            minimized ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }

    public func hideApp(pid: Int32, bundleID: String) -> AppInstance? {
        guard !bundleID.isEmpty, bundleID != Bundle.main.bundleIdentifier,
              let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == bundleID,
              !app.isTerminated, !app.isHidden, app.hide() else { return nil }
        markDirty(pid)
        return AppInstance(pid: pid, bundleID: bundleID, launchedAt: app.launchDate)
    }

    public func hiddenInstances(bundleID: String) -> Set<AppInstance> {
        guard !bundleID.isEmpty else { return [] }
        return Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { !$0.isTerminated && $0.isHidden }
            .map { AppInstance(pid: $0.processIdentifier, bundleID: bundleID, launchedAt: $0.launchDate) })
    }

    @discardableResult
    public func unhideApp(_ instance: AppInstance) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: instance.pid),
              app.bundleIdentifier == instance.bundleID, app.launchDate == instance.launchedAt,
              !app.isTerminated, app.isHidden, app.unhide() else { return false }
        markDirty(instance.pid)
        return true
    }

    public func isAppHidden(bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
        return !apps.isEmpty && apps.allSatisfy(\.isHidden)
    }
}

// MARK: - AX 便捷封装

extension AXUIElement {
    func attr<T>(_ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    var frame: CGRect? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(self, kAXSizeAttribute as CFString, &sv) == .success,
              let pv, let sv else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    func setPosition(_ p: CGPoint) -> Bool {
        var p = p
        guard let v = AXValueCreate(.cgPoint, &p) else { return false }
        return AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, v) == .success
    }

    var isSizeSettable: Bool {
        var settable = DarwinBoolean(true)
        guard AXUIElementIsAttributeSettable(self, kAXSizeAttribute as CFString, &settable) == .success else { return true }
        return settable.boolValue
    }

    func setSize(_ s: CGSize) -> Bool {
        var s = s
        guard let v = AXValueCreate(.cgSize, &s) else { return false }
        return AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, v) == .success
    }
}
