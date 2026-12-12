import CoreGraphics
import Foundation

/// 本地持久化：~/Library/Application Support/Weft/
public final class Store {
    public static let shared = Store()

    public enum LoadResult<T> {
        case missing
        case loaded(T)
        case failed(Error, backup: URL?)
    }

    public let dir: URL
    private var readOnly = Set<String>()
    private let lock = NSLock()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(dir: URL? = nil) {
        self.dir = dir ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Weft", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.dir, withIntermediateDirectories: true)
    }

    public func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard case .loaded(let value) = loadResult(type, name) else { return nil }
        return value
    }

    /// 重要数据读坏时，先禁写再备份。即使备份失败，本次运行也不能用默认值覆盖原件。
    public func loadResult<T: Decodable>(_ type: T.Type, _ name: String, protectOnFailure: Bool = false) -> LoadResult<T> {
        let url = dir.appendingPathComponent(name)
        do {
            let data = try Data(contentsOf: url)
            return .loaded(try decoder.decode(type, from: data))
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            guard protectOnFailure, lock.withLock({ readOnly.insert(name).inserted }) else { return .failed(error, backup: nil) }
            let stamp = Int64(Date().timeIntervalSince1970 * 1000)
            let backup = url.deletingPathExtension().appendingPathExtension("corrupt-\(stamp)").appendingPathExtension(url.pathExtension)
            guard (try? FileManager.default.copyItem(at: url, to: backup)) != nil else { return .failed(error, backup: nil) }
            return .failed(error, backup: backup)
        }
    }

    public func isReadOnly(_ name: String) -> Bool {
        lock.withLock { readOnly.contains(name) }
    }

    @discardableResult
    public func save<T: Encodable>(_ value: T, _ name: String) -> Bool {
        guard let data = try? encoder.encode(value) else { return false }
        return lock.withLock {
            guard !readOnly.contains(name) else { return false }
            do {
                try data.write(to: dir.appendingPathComponent(name), options: .atomic)
                return true
            } catch { return false }
        }
    }
}

/// 每种显示器组合存两份布局：手动保存的（优先）+ 自动保存的
public struct LayoutDB: Codable {
    public var manual: [String: Layout] = [:]
    public var auto: [String: Layout] = [:]

    public init() {}

    public func best(for fingerprint: String) -> Layout? { manual[fingerprint] ?? auto[fingerprint] }

    /// 最近一次自动保存（不论哪种显示器组合），用于降级映射
    public var latestAuto: Layout? { auto.values.max(by: { $0.savedAt < $1.savedAt }) }
}

/// 撤销栈：每次自动 / AI 改动前拍快照
public final class UndoStack {
    public struct Snapshot {
        public var label: String
        public var frames: [UInt32: (CGRect, Bool)]
    }

    private(set) public var items: [Snapshot] = []
    public init() {}

    public func push(_ label: String, windows: [WindowInfo]) {
        var m: [UInt32: (CGRect, Bool)] = [:]
        for w in windows where w.axAvailable { m[w.id] = (w.frame, w.isMinimized) }
        items.append(Snapshot(label: label, frames: m))
        if items.count > 30 { items.removeFirst() }
    }

    public var canUndo: Bool { !items.isEmpty }
    public var lastLabel: String? { items.last?.label }

    @discardableResult
    public func undo(using actions: WindowActions) -> String? {
        guard let s = items.popLast() else { return nil }
        let current = Dictionary(actions.windows().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, (frame, minimized)) in s.frames {
            guard let w = current[id] else { continue }
            if w.isMinimized != minimized { actions.setMinimized(id, minimized) }
            if !minimized && !w.frame.isClose(to: frame) { actions.setFrame(id, frame) }
        }
        return s.label
    }
}

/// 执行一组 Move
public enum Executor {
    @discardableResult
    public static func apply(_ moves: [Move], using actions: WindowActions) -> Int {
        var n = 0
        for m in moves {
            if let min = m.minimize {
                actions.setMinimized(m.windowID, min)
                if min { n += 1; continue }
            }
            if actions.setFrame(m.windowID, m.frame) { n += 1 }
        }
        return n
    }
}
