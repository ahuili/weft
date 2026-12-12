import AppKit
import ServiceManagement
import WeftCore

// MARK: - 开机自动启动

enum LoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }

    @discardableResult
    static func set(_ on: Bool) -> Bool {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return true
        } catch {
            Toast.show("没设成：\(error.localizedDescription) · 可以在 系统设置 › 通用 › 登录项 里手动加", seconds: 3)
            return false
        }
    }
}

// MARK: - 窗口的名字

extension AppModel {
    /// 窗口在 Weft 里叫什么：不跟着标题变（Claude、Codex 的标题是当前对话名，浏览器是当前标签页，一变你就认不出了）。
    /// - 这个 App 只开着一个窗口：就叫 App 名
    /// - 好几个窗口：它在你的场景里就带上场景名（「Codex · 写代码」）；没进场景的按打开先后编号（「Chrome 2」）
    /// 现在的标题放在副标题里
    func windowName(_ w: WindowInfo) -> String {
        let same = windows.filter { $0.bundleID == w.bundleID }.sorted { $0.id < $1.id }
        guard same.count > 1 else { return w.appName }
        if let sc = scenes.first(where: { !isBlank($0.id) && sceneWindowSet($0, sureOnly: true).contains(w.id) }) ?? bestScene(containing: w) {
            let siblings = same.filter { $0.id != w.id && sceneWindowSet(sc).contains($0.id) }
            if siblings.isEmpty { return "\(w.appName) · \(sc.name)" }
        }
        let i = same.firstIndex { $0.id == w.id } ?? 0
        return "\(w.appName) \(i + 1)"
    }

    /// 副标题：现在的标题（和名字一样就不重复）
    func windowDetail(_ w: WindowInfo) -> String {
        if DemoMode.on { return "" }
        let t = w.title.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t == w.appName ? "" : t
    }
}
