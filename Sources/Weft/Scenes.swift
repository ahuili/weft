import AppKit
import SwiftUI
import WeftCore

extension NSEvent {
    func sceneNumber(query: String, marked: Bool) -> Int? {
        let modifiers = modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.numericPad)
        return DisplaySceneList.quickNumber(characters, query: query, modified: !modifiers.isEmpty, marked: marked)
    }
}

extension DisplaySceneEntry.Availability {
    var label: String {
        switch self {
        case .ready: return "就绪"
        case .wakeable(true): return "已隐藏 · 可唤醒"
        case .wakeable(false): return "未开"
        case .elsewhere: return "已在他屏或窗口被占用"
        case .otherSpace: return "在其他系统桌面"
        case .emptyTemplate: return "空模板 · 请先在场景工坊添加窗口"
        case .unavailable: return "暂无可控窗口"
        case .changed: return "场景或屏幕已变化，请重新打开"
        }
    }
}

// MARK: - 场景：Weft 的「桌面」
//
// 一个场景 = 一块屏上的一个版式 + 几个窗口。场景不绑屏幕：摆到哪块屏都行，每块屏各自切换，自由组合。
// 组合 = 几个场景同时摆在几块屏上，记得上次各自在哪块屏；那块屏不在（拔了外接屏）就只摆剩下的，插回来再恢复。

extension AppModel {
    /// 所有场景（只管一块屏的；没摆法的「事情」不算）
    var scenes: [WorkContext] { contexts.filter { $0.plan?.count == 1 } }

    struct SceneSlot {
        var member: WorkContext.Member
        /// 找到的窗口（可能在别的系统桌面上）
        var window: WindowInfo?
        /// 认得准（窗口编号对得上 / 标题很像）；false = 按「同一个 App 里没人认领的窗口」认的
        var sure = true
        var elsewhere: Bool { window.map { !$0.axAvailable } ?? false }
    }

    /// 场景的成员摊平：先是每一格最上面的，再是每一格压在下面的（从第 1 格开始，每格从最底下开始）
    func sceneMembers(_ c: WorkContext) -> [WorkContext.Member] {
        guard let pl = c.plan?.first else { return [] }
        return pl.members + (pl.stacks ?? []).flatMap { $0 }
    }

    /// 所有场景一起认窗口（见 ContextResolver.resolveAll）：正摆着的、最近用过的场景先认
    func sceneAssignment(_ c: WorkContext) -> (ids: [UInt32?], sure: [Bool]) {
        let mine = sceneMembers(c)
        if sceneAssignCache == nil {
            let ordered = scenes.sorted { a, b in
                let sa = showingScene.values.contains(a.id), sb = showingScene.values.contains(b.id)
                if sa != sb { return sa }
                return (sceneUsedAt[a.id] ?? .distantPast) > (sceneUsedAt[b.id] ?? .distantPast)
            }
            let r = ContextResolver.resolveAll(ordered.map { sceneMembers($0) }, in: windows)
            var m: [String: (ids: [UInt32?], sure: [Bool])] = [:]
            for (i, x) in ordered.enumerated() { m[x.id] = (r.windows[i], r.strong[i]) }
            sceneAssignCache = m
        }
        if let a = sceneAssignCache?[c.id], a.ids.count == mine.count { return a }
        let r = ContextResolver.resolveAll([mine], in: windows)
        return (r.windows[0], r.strong[0])
    }

    /// 场景里认出来的所有窗口（含压在下面的）
    func sceneWindowSet(_ c: WorkContext, sureOnly: Bool = false) -> Set<UInt32> {
        let a = sceneAssignment(c)
        return Set(a.ids.indices.compactMap { (!sureOnly || a.sure[$0]) ? a.ids[$0] : nil })
    }

    /// 场景每个格子现在对应哪个窗口。
    /// 一格叠着几个窗口时，最上面那个没开（它的 App 退了）就由下面还开着的顶上：这一格不能因为退了一个 App 就算没了
    func sceneSlots(_ c: WorkContext) -> [SceneSlot] {
        guard let pl = c.plan?.first else { return [] }
        let a = sceneAssignment(c)
        return pl.members.enumerated().map { j, m in
            // bundleID 为空 = 这一格故意空着
            if m.bundleID.isEmpty { return SceneSlot(member: m, window: nil) }
            for k in pl.pileIndices(j).reversed() where k < a.ids.count {
                if let w = a.ids[k].flatMap({ window($0) }) { return SceneSlot(member: m, window: w, sure: k < a.sure.count ? a.sure[k] : true) }
            }
            return SceneSlot(member: m, window: nil)
        }
    }

    /// 缩略图和真实落位走同一份栈、空格与可控性判断。
    func liveSlots(_ c: WorkContext, on display: String? = nil) -> [SceneSlot] {
        guard let pl = c.plan?.first else { return [] }
        var used = display.map { stage.occupiedOutside([$0]) } ?? []
        guard let p = placement(c, on: display ?? "", used: &used) else { return [] }
        return p.slots.enumerated().map { j, id in
            SceneSlot(member: pl.members[j], window: id.flatMap(window))
        }
    }

    // MARK: 场景归屏

    /// 这块屏的位置（笔记本 / 扩展屏1…）
    func role(of u: String) -> String? { profile.role(of: u) }

    /// 场景所属的那块屏（现在接着的话）
    func homeDisplay(_ c: WorkContext) -> String? { c.home.flatMap { profile.display(forRole: $0)?.uuid } }

    /// 场景属于这块屏吗（没归屏的老场景哪块屏都算）
    func belongs(_ c: WorkContext, to u: String) -> Bool { c.home == nil || c.home == role(of: u) }

    /// 场景所属的屏现在没接（拔掉了）：这时它可以临时摆到别的屏上
    func homeAway(_ c: WorkContext) -> Bool { c.home != nil && homeDisplay(c) == nil }

    var orderedScenes: SceneOrder { SceneOrder(contexts, ids: sceneOrder) }

    /// 工作台按角色查看，面板按实际屏幕查看。编号先于任何可用性筛选。
    func sceneEntries(inRole role: String?, includingGuests: Bool = false) -> [DisplaySceneEntry] {
        let roles = profile.roleMap
        let display = role.flatMap { roles[$0] }
        let away = display.map { stage.awayDisplays().contains($0) } ?? false
        let waking = wakingScene
        return orderedScenes.entries(inRole: role, guests: { c in
            includingGuests && c.home.flatMap { roles[$0] } == nil
        }) { c in
            if let u = showingOn(c.id), u != display { return .elsewhere }
            if waking.contains(where: { $0.key != display && $0.value == c.id }) { return .elsewhere }
            guard let pl = c.plan?.first else { return .emptyTemplate }
            return stage.sceneAvailability(pl, ids: sceneAssignment(c).ids, on: display, live: windows, away: away)
        }
    }

    func displayScenes(for u: String) -> DisplaySceneList {
        guard let role = role(of: u) else { return DisplaySceneList(display: u) }
        let entries = sceneEntries(inRole: role, includingGuests: true).filter { !($0.scene.autoSolo == true && $0.scene.members.isEmpty) }
        return DisplaySceneList(display: u, role: role, entries: entries)
    }

    /// 所有面板按打开时的 ID 提交。试摆期间 showingScene 仍指向旧场景，必须真正落位才恢复写回。
    func selectScene(_ id: String, in list: DisplaySceneList, direct: Bool, confirmed: Bool) {
        refresh(captureThumbs: false)
        let u = list.display
        let current = pausedSceneWrites.contains(u) || wakingScene[u] != nil ? nil : showingScene[u]
        switch list.selection(id: id, live: displayScenes(for: u), current: current, direct: direct, confirmed: confirmed) {
        case .current: return
        case .blocked(let status):
            Toast.show(status.needsLaunch ? "场景已休眠 · 请在命令栏确认唤醒" : status.label)
        case .single(let c, let wake):
            let linked = linkGroup(of: id) != nil
            if applyScene(c, on: u, keepOthers: true, wakeDormant: wake, refreshed: true), linked {
                let message = wakingScene[u] == id ? "正在唤醒「\(c.name)」" : "\(c.emoji) \(c.name)"
                Toast.show(message + " · 仅切本屏", seconds: 1.6)
            }
        case .browse(let c, let wake):
            switchScene(c, on: u, wakeDormant: wake, refreshed: true)
        }
    }

    /// 最近使用和往返沿用各自的筛选规则。
    func switcherScenes(for u: String) -> [WorkContext] {
        displayScenes(for: u).entries.map(\.scene)
    }

    /// 场景里是否有处于原生隐藏（⌘H）状态的正在运行 App（如微信 4.x 在隐藏时 AX 会报 0 窗口，但它其实开着！）
    func sceneHasHiddenRunningApp(_ c: WorkContext) -> Bool {
        let bids = Set(sceneMembers(c).map(\.bundleID).filter { !$0.isEmpty })
        return bids.contains { b in
            NSRunningApplication.runningApplications(withBundleIdentifier: b).contains { !$0.isTerminated && $0.isHidden }
        }
    }

    /// 两种快捷切换器都能唤醒原生隐藏后 AX 列表暂时为空的 App。
    func sceneReadyForSwitch(_ c: WorkContext) -> Bool {
        sceneSlots(c).contains { $0.window?.axAvailable == true } || sceneHasHiddenRunningApp(c)
    }

    /// 场景里的窗口一个都没开着（App 退了 / 窗口全关了，且没有隐藏中的运行 App）：切换器里不列，场景工坊里还在
    func sceneDormant(_ c: WorkContext) -> Bool {
        if sceneHasHiddenRunningApp(c) { return false }
        let slots = sceneSlots(c).filter { !$0.member.bundleID.isEmpty }
        return !slots.isEmpty && slots.allSatisfy { $0.window == nil }
    }

    /// 老场景还没归屏的：按它上次摆的那块屏归（那块屏现在接着才认得出来）
    func assignHomes() {
        var moved = Set<String>()
        for i in contexts.indices where contexts[i].home == nil && contexts[i].plan?.count == 1 {
            let u = showingOn(contexts[i].id) ?? contexts[i].plan?.first?.displayUUID
            if let u, let r = profile.role(of: u) { contexts[i].home = r; moved.insert(contexts[i].id) }
        }
        if !moved.isEmpty, !saveContexts(order: sceneOrder.filter { !moved.contains($0) }) {
            for i in contexts.indices where moved.contains(contexts[i].id) { contexts[i].home = nil }
        }
    }

    /// 把场景换到另一块屏（之后它就只出现在那块屏的切换器里）
    @discardableResult
    func moveScene(_ id: String, to r: String) -> Bool {
        guard !r.isEmpty, let i = contexts.firstIndex(where: { $0.id == id }), contexts[i].home != r else { return false }
        let previous = contexts[i], last = roleShowing
        contexts[i].home = r
        contexts[i].autoSolo = nil
        for (k, v) in roleShowing where v == id && k != r { roleShowing[k] = nil }
        guard saveContexts(order: sceneOrder.filter { $0 != id }) else {
            contexts[i] = previous
            roleShowing = last
            return false
        }
        for (u, pending) in stage.pendingScenes where pending.sceneID == id && role(of: u) != r {
            stage.cancelSelection(on: u, keepingTemp: true)
        }
        Toast.show("\(contexts[i].emoji) 「\(contexts[i].name)」以后归\(DisplayProfile.roleName(r))", seconds: 1.6)
        return true
    }

    @discardableResult
    func moveScene(_ id: String, toIndex index: Int, inRole role: String?) -> Bool {
        guard let order = orderedScenes.moving(id, inRole: role, toIndex: { _ in index }) else { return false }
        return saveContexts(order: order)
    }

    @discardableResult
    func moveSceneByOffset(_ id: String, delta: Int, inRole role: String?) -> Bool {
        guard let order = orderedScenes.moving(id, inRole: role, toIndex: { $0 + delta }) else { return false }
        return saveContexts(order: order)
    }

    @discardableResult
    func pinSceneToTop(_ id: String, inRole role: String?) -> Bool {
        moveScene(id, toIndex: 0, inRole: role)
    }

    /// 这个场景现在摆在哪块屏上（台上正好是它的窗口）
    func sceneShowing(_ c: WorkContext) -> String? {
        guard stageActive else { return nil }
        if let u = showingOn(c.id) { return u }
        let ids = Set(sceneSlots(c).compactMap { $0.window?.axAvailable == true ? $0.window!.id : nil })
        guard !ids.isEmpty else { return nil }
        return profile.displays.first { d in stage.stage(for: d.uuid).map { Set($0.windows) == ids } ?? false }?.uuid
    }

    /// 所有场景里有多少个窗口在别的系统桌面上（摆不出来）
    var scenesElsewhere: Int {
        Set(scenes.flatMap { sceneSlots($0).compactMap { $0.elsewhere ? $0.window?.id : nil } }).count
    }

    private func placement(_ c: WorkContext, on u: String, used: inout Set<UInt32>) -> (display: String, spec: StageSpec, slots: [UInt32?], stacks: [UInt32: [UInt32]])? {
        guard let pl = c.plan?.first else { return nil }
        let resolved = pl.resolvedSlots(sceneAssignment(c).ids, used: &used) { id in
            window(id).map(stage.usableInScene) == true
        }
        guard !resolved.slots.isEmpty else { return nil }
        return (u, pl.spec, resolved.slots, resolved.stacks)
    }

    /// 只有实际写入成功的屏才改变 showingScene。等待窗口的屏保留原场景和原布局。
    @discardableResult
    func applyScene(_ c: WorkContext, on display: String?, quiet: Bool = false, keepOthers: Bool = false,
                    wakeDormant: Bool = false, restoringTemp: Bool = false, refreshed: Bool = false,
                    restoringWorkspace: Bool = false) -> Bool {
        guard Permissions.accessibility else { Toast.show("需要先授予辅助功能权限"); return false }
        if !refreshed { refresh(captureThumbs: false) }
        guard let u = display ?? homeDisplay(c) ?? stage.currentDisplay() ?? profile.main?.uuid else { return false }
        let away = sceneSlots(c).filter(\.elsewhere).count
        let n = applyMany([(c, u)], keepOthers: keepOthers, wakeDormant: wakeDormant,
                          restoringTemp: restoringTemp, restoringWorkspace: restoringWorkspace)
        if wakingScene[u] == c.id {
            if !quiet { Toast.show("\(c.emoji) 正在唤醒「\(c.name)」…", seconds: 1.4) }
            return true
        }
        guard n > 0 else {
            if quiet { return false }
            let blank = c.plan?.first?.members.allSatisfy(\.bundleID.isEmpty) ?? true
            Toast.show(blank ? "「\(c.name)」还没放窗口 · 在场景工坊里拖几个窗口进去" : away > 0 ? "「\(c.name)」的窗口在别的系统桌面上" : "「\(c.name)」暂时无法在这块屏上摆出", seconds: 2.5)
            return false
        }
        let name = profile.displays.count > 1 ? (profile.display(uuid: u).map { $0.isBuiltin ? " → 笔记本" : " → \($0.name.prefix(10))" } ?? "") : ""
        if !quiet { Toast.show("\(c.emoji) \(c.name)\(name)" + (away > 0 ? " · \(away) 个窗口在别的桌面上没摆" : ""), seconds: 1.4) }
        return true
    }

    /// 往返只切目标屏，不展开绑定组，也不从另一块屏借窗口。成功落位才会交换历史。
    @discardableResult
    func togglePreviousScene(on displayUUID: String? = nil) -> Bool {
        guard stageActive, let u = displayUUID ?? stage.currentDisplay(), profile.display(uuid: u) != nil,
              !stage.awayDisplays().contains(u),
              let id = sceneHistory.previousSceneByDisplay[u], id != showingScene[u],
              let c = switcherScenes(for: u).first(where: { $0.id == id && $0.autoSolo != true }),
              showingOn(id) == nil, !wakingScene.contains(where: { $0.key != u && $0.value == id }) else {
            Toast.show("这块屏暂时没有可返回的工作区", seconds: 1.4)
            return false
        }
        return applyScene(c, on: u, keepOthers: true)
    }

    // MARK: 固定工作区

    private func workspace(on u: String) -> WorkContext? {
        guard profile.display(uuid: u) != nil, !stage.awayDisplays().contains(u) else { return nil }
        return sceneHistory.workspace(on: u, showing: showingScene, previous: stage.tempSoloSessions[u]?.prevSceneID,
                                      roleScene: role(of: u).flatMap { roleShowing[$0] }, contexts: contexts)
    }

    /// 跨屏之后键盘焦点仍在刚移走的窗口。面板显式指定的屏幕优先，否则跟随该窗原来的工作区。
    private func restoreDisplay() -> String? {
        if let u = stage.pinnedDisplay { return u }
        if let w = system.focusedWindow() ?? currentWindow {
            let here = profile.display(containing: (system.frames(of: [w.id])[w.id] ?? w.frame).center)?.uuid
            if let here, stage.tempSoloSessions[here]?.windowID == w.id { return here }
            if let origin = stage.workspaceOrigin(of: w), workspace(on: origin.display)?.id == origin.sceneID {
                return origin.display
            }
            if let source = stage.locate(w.id)?.display ?? stage.stackLocate(w.id)?.display, source != here,
               workspace(on: source) != nil { return source }
            if let here { return here }
        }
        return stage.currentDisplay()
    }

    @discardableResult
    func restoreCurrentWorkspace(on displayUUID: String? = nil) -> Bool {
        guard Permissions.accessibility, system.canObserve else { Toast.show("当前无法控制窗口，请检查辅助功能权限"); return false }
        refresh(captureThumbs: false)
        guard let u = displayUUID ?? restoreDisplay(), let sc = workspace(on: u) else {
            Toast.show("本屏没有可复原的固定工作区"); return false
        }
        guard applyScene(sc, on: u, quiet: true, keepOthers: true, refreshed: true, restoringWorkspace: true) else {
            Toast.show("「\(sc.name)」暂时无法复原，请检查窗口和所在桌面"); return false
        }
        Toast.show(wakingScene[u] == sc.id ? "正在唤醒「\(sc.name)」…" : "🔄 已复原「\(sc.name)」", seconds: 1.6)
        return true
    }

    @discardableResult
    func restoreAllWorkspaces() -> Int {
        guard Permissions.accessibility, system.canObserve else { Toast.show("当前无法控制窗口，请检查辅助功能权限"); return 0 }
        refresh(captureThumbs: false)
        var seen = Set<String>()
        let pairs = profile.displays.compactMap { d -> (WorkContext, String)? in
            guard let c = workspace(on: d.uuid), showingOn(c.id).map({ $0 == d.uuid }) ?? true,
                  seen.insert(c.id).inserted else { return nil }
            return (c, d.uuid)
        }
        let n = applyMany(pairs, keepOthers: pairs.count == 1, restoringWorkspace: true)
        let waiting = pairs.filter { wakingScene[$0.1] == $0.0.id }.count
        let message = n + waiting == 0 ? "没有可复原的固定工作区" : "🔄 已复原 \(n) 块屏的工作区"
        Toast.show(message + (waiting == 0 ? "" : " · \(waiting) 块屏正在唤醒"), seconds: 1.8)
        return n
    }

    @discardableResult
    func saveCurrentLayoutToWorkspace(on displayUUID: String? = nil) -> Bool {
        guard stageActive else { Toast.show("请先进入舞台模式"); return false }
        guard Permissions.accessibility, system.canObserve else { Toast.show("当前无法控制窗口，请检查辅助功能权限"); return false }
        refresh(captureThumbs: false)
        guard let u = displayUUID ?? stage.currentDisplay(), let sc = workspace(on: u), showingScene[u] == sc.id,
              stage.tempSoloSessions[u] == nil, stage.pendingScenes[u] == nil, !pausedSceneWrites.contains(u),
              !sc.includesFloatingApp(stage.floatingApps), let spec = stage.liveSpec(on: u) else {
            Toast.show("本屏没有可完整保存的固定工作区，请先复原或切回工作区"); return false
        }
        return updateScene(sc, from: u, liveSpec: spec)
    }

    /// 聚焦窗口要重新核对 PID、应用和实际屏幕，防止面板打开期间窗口关闭或编号复用。
    private func focusedWorkspaceWindow() -> (WindowInfo, String)? {
        guard Permissions.accessibility, system.canObserve else { Toast.show("当前无法控制窗口，请检查辅助功能权限"); return nil }
        guard let focused = system.focusedWindow() else { Toast.show("请先聚焦要操作的窗口"); return nil }
        refresh(captureThumbs: false)
        guard let w = window(focused.id), w.pid == focused.pid, w.bundleID == focused.bundleID,
              let u = stage.workspaceDisplay(for: w) else {
            Toast.show(isFloating(focused.bundleID) ? "请先在场景工坊取消该 App 的随手窗口设置" : "请先聚焦一个可调整大小的普通窗口")
            return nil
        }
        return (w, u)
    }

    @discardableResult
    func createStandaloneWorkspaceFromFocused() -> WorkContext? {
        guard !store.isReadOnly("contexts.json") else { Toast.show("场景库只读，无法新建工作区"); return nil }
        guard let (w, u) = focusedWorkspaceWindow() else { return nil }
        let created = stage.createStandaloneWorkspace(w, on: u, contexts: contexts) { c in
            let last = roleShowing
            contexts.append(c)
            if let role = c.home { roleShowing[role] = c.id }
            guard saveContexts(order: sceneOrder + [c.id]) else {
                contexts.removeLast()
                roleShowing = last
                return false
            }
            return true
        }
        guard let created else { Toast.show("未能保存或摆出独立工作区"); return nil }
        markShowing(created.id, on: u)
        if !stageActive { beginStage() } else { stageChanged() }
        Toast.show("✨ 已为「\(w.appName)」新建独立工作区", seconds: 1.8)
        return created
    }

    @discardableResult
    func focusFocusedAsTempSolo() -> Bool {
        guard let (w, u) = focusedWorkspaceWindow() else { return false }
        guard stage.beginTempSolo(w, on: u, previousSceneID: workspace(on: u)?.id, focused: true) else {
            Toast.show("当前窗口暂时无法独享本屏"); return false
        }
        showingScene[u] = nil
        if !stageActive { beginStage() } else { stageChanged() }
        let hint = isTempFloating(w.bundleID) ? " · 保留临时悬浮" : ""
        let back = stage.tempSoloSessions[u]?.prevSceneID == nil ? "" : " · 关闭窗口或按 ⌃⌥R 返回"
        Toast.show("🎯 「\(short(w))」临时独享本屏\(hint)\(back)", seconds: 2.5)
        return true
    }

    /// 摆出一个组合：每个场景回到上次那块屏；屏不够就只摆能摆的
    func applyCombo(_ combo: SceneCombo) {
        refresh(captureThumbs: false)
        // 场景归了屏的，回到自己的屏；没接 / 没归屏的按组合上次的位置
        var taken = Set<String>()
        var pairs: [(WorkContext, String)] = []
        let fallback = SceneBook.assign(combo, to: profile)
        for part in combo.parts {
            guard let c = contexts.first(where: { $0.id == part.sceneID }) else { continue }
            guard let u = homeDisplay(c) ?? fallback.first(where: { $0.sceneID == c.id })?.display, !taken.contains(u) else { continue }
            taken.insert(u)
            pairs.append((c, u))
        }
        let n = applyMany(pairs)
        if pairs.contains(where: { wakingScene[$0.1] == $0.0.id }) {
            Toast.show("\(combo.emoji) 正在唤醒「\(combo.name)」…", seconds: 1.4)
            return
        }
        guard n > 0 else { Toast.show("「\(combo.name)」的窗口现在都摆不出来（关了或在别的桌面上）"); return }
        Toast.show("\(combo.emoji) \(combo.name) · \(n) 块屏", seconds: 1.4)
    }

    /// 把某块屏现在的样子写进场景（编辑场景 = 摆好以后「用现在的样子更新」）
    @discardableResult
    func updateScene(_ c: WorkContext, from u: String, liveSpec: StageSpec? = nil) -> Bool {
        guard let i = contexts.firstIndex(where: { $0.id == c.id }), var pl = currentPlacement(u, preserving: contexts[i]) else {
            Toast.show("这块屏上还没有摆窗口"); return false
        }
        if let liveSpec { pl.relativeFrames = liveSpec.relativeFrames }
        let old = contexts[i]
        contexts[i].plan = [pl]
        contexts[i].members = pl.members.filter { !$0.bundleID.isEmpty }
        contexts[i].autoSolo = nil
        guard saveContexts(order: sceneOrder) else { contexts[i] = old; return false }
        if showingScene[u] == c.id {
            if let liveSpec { stage.acceptSavedGeometry(liveSpec, on: u); stageChanged() }
            stage.rememberWorkspace(contexts[i], on: u, live: windows)
        }
        Toast.show("💾 已保存当前布局到「\(c.name)」", seconds: 1.4)
        return true
    }

    /// 把某块屏现在的样子存成新场景
    @discardableResult
    func saveScene(from u: String, name: String? = nil) -> WorkContext? {
        guard let pl = currentPlacement(u) else { Toast.show("这块屏上还没有摆窗口"); return nil }
        let c = sceneSnapshot(pl, name: name)
        contexts.append(c)
        guard saveContexts(order: sceneOrder) else { contexts.removeLast(); return nil }
        Toast.show("🎬 存成场景「\(c.name)」", seconds: 1.4)
        return c
    }

    private func sceneSnapshot(_ pl: ScenePlacement, name: String? = nil) -> WorkContext {
        let apps = pl.members.compactMap { m in windows.first { $0.bundleID == m.bundleID }?.appName }
        var seen = Set<String>()
        let auto = apps.filter { seen.insert($0).inserted }.prefix(2).joined(separator: " + ")
        var c = WorkContext(name: name ?? (auto.isEmpty ? "新场景" : auto), emoji: "🎬", color: contexts.count, members: pl.members.filter { !$0.bundleID.isEmpty })
        c.plan = [pl]
        c.home = pl.displayUUID.flatMap { role(of: $0) }
        return c
    }

    /// 旧组合保存兼容路径。只有完整校验通过才新增场景及组合，整批只写一次。
    func saveComboFromScreens() {
        guard let placements = SceneBook.comboPlacements(profile, current: { currentPlacement($0) }) else {
            Toast.show("至少两块屏上都摆了窗口，才能存成组合")
            return
        }
        let old = contexts
        var parts: [SceneCombo.Part] = []
        var names: [String] = []
        for pl in placements {
            let saved = scenes.first { sceneShowing($0) == pl.displayUUID }
            let sc = saved ?? sceneSnapshot(pl)
            if saved == nil { contexts.append(sc) }
            names.append(sc.name)
            parts.append(.init(sceneID: sc.id, displayUUID: pl.displayUUID, displayIndex: pl.displayIndex))
        }
        let name = names.joined(separator: " + ")
        combos.append(SceneCombo(name: name, emoji: "🖥", parts: parts))
        guard saveContexts(order: sceneOrder) else { contexts = old; combos.removeLast(); return }
        Toast.show("🖥 存成组合「\(name)」", seconds: 1.6)
    }

    private func currentPlacement(_ u: String, preserving scene: WorkContext? = nil) -> ScenePlacement? {
        guard let st = stage.stage(for: u), !st.windows.isEmpty else { return nil }
        // AX 刷新慢一拍时，不能把缺少整格或栈底成员的快照存回场景。
        guard st.allWindows.allSatisfy({ window($0) != nil }) else { return nil }
        var members = st.slots.map { id in id.flatMap { window($0) }.map(ContextResolver.member) ?? WorkContext.Member(bundleID: "", title: "") }
        while members.last?.bundleID.isEmpty == true { members.removeLast() }
        let idx = profile.displays.firstIndex { $0.uuid == u } ?? 0
        var pl = ScenePlacement(displayUUID: u, displayIndex: idx, spec: st.spec, members: members)
        let stacks = members.indices.map { j -> [WorkContext.Member] in
            guard j < st.slots.count, let top = st.slots[j] else { return [] }
            return (st.stacks[top] ?? []).compactMap { window($0) }.map(ContextResolver.member)
        }
        if stacks.contains(where: { !$0.isEmpty }) { pl.stacks = stacks }
        guard let scene, let old = scene.plan?.first else { return pl }
        let flat = sceneMembers(scene)
        let assignment = sceneAssignment(scene)
        let here = Set(st.allWindows)
        let empty = WorkContext.Member(bundleID: "", title: "")
        var piles: [[WorkContext.Member]] = st.slots.indices.map { j in
            guard j < members.count, !members[j].bundleID.isEmpty else { return [] }
            return (stacks[j] + [members[j]]).map { ContextResolver.preservingRule($0, from: flat, assignment: assignment) }
        }
        let live = system.cachedWindows()
        for j in old.members.indices where !old.members[j].bundleID.isEmpty && j < pl.layout.slots {
            for (p, k) in old.pileIndices(j).enumerated() where k < flat.count && !flat[k].bundleID.isEmpty {
                let m = flat[k]
                let w = assignment.ids[k].flatMap { window($0) }
                if let w, here.contains(w.id) { continue }
                if w == nil, m.hasRule, piles.contains(where: { $0.contains(m) }) { continue }
                guard m.hasRule || (showingScene[u] == scene.id && keepInScene(w, member: m, display: u, live: live)) else { continue }
                piles[j].insert(m, at: min(p, piles[j].count))
            }
        }
        piles = piles.map { Array($0.suffix(DisplayStage.maxStack)) }
        while piles.last?.isEmpty == true { piles.removeLast() }
        pl.members = piles.map { $0.last ?? empty }
        let under = piles.map { Array($0.dropLast()) }
        pl.stacks = under.contains { !$0.isEmpty } ? under : nil
        return pl
    }

    func deleteSceneOrCombo(_ id: String) {
        let oldContexts = contexts, oldTrash = trash, oldCombos = combos
        if contexts.contains(where: { $0.id == id }) { trashScenes([id]) } else { combos.removeAll { $0.id == id } }
        guard saveContexts(order: sceneOrder) else {
            contexts = oldContexts
            trash = oldTrash
            combos = oldCombos
            return
        }
    }

    /// 所有场景用到的窗口（切换器要截图）
    var sceneWindowIDs: [UInt32] { scenes.flatMap { sceneSlots($0).compactMap { $0.window?.id } } }

    // MARK: 场景 = 活的桌面

    /// 场景正摆在哪块（还接着的）屏上。拔掉的屏上「记着」的不算：不然点它的窗口会往一块不存在的屏上摆
    func showingOn(_ id: String) -> String? {
        showingScene.first { $0.value == id && profile.display(uuid: $0.key) != nil }?.key
    }

    /// 舞台模式下插拔了屏 / 换了显示器（AppDelegate 在屏幕真的变了时调用）。
    /// 场景归的是位置：某个位置又有屏了（插回同一台，或者换了一台：白天公司的屏、晚上家里的屏都是「扩展屏1」），
    /// 就把这个位置上次摆的场景摆回去；拔着的时候借住到别的屏上的场景回到自己的屏，借给它的屏回到它自己上次的场景
    func stageDisplaysChanged(ifUnchanged generations: [String: Int]? = nil) {
        let prev = lastRoleMap ?? [:]
        let now = profile.roleMap
        lastRoleMap = now
        let stale = Set(now.values.filter { generations != nil && generations?[$0] != stage.layoutGeneration[$0] })
        stage.displaysChanged(skipping: stale)
        assignHomes()
        let excluded = stale.union(stage.awayDisplays())
        let arrived = now.filter { prev[$0.key] != $0.value && !excluded.contains($0.value) }
        if stageActive, !prev.isEmpty, !arrived.isEmpty {
            var pairs: [(WorkContext, String)] = []
            var names: [String] = []
            for (r, u) in arrived.sorted(by: { DisplayProfile.roleOrder($0.key) < DisplayProfile.roleOrder($1.key) }) {
                guard let c = lastScene(of: r) else { continue }
                pairs.append((c, u))
                let d = profile.display(uuid: u)
                let swapped = prev[r] != nil || (knownDisplays[r].map { $0 != u } ?? false)
                names.append("\(DisplayProfile.roleName(r))\(swapped ? "（换成了 \(d?.name.prefix(12) ?? "")）" : "")摆回「\(c.name)」")
            }
            // 别的屏上正借住着刚回来那块屏的场景：回到它自己上次的场景
            for (r, u) in now where arrived[r] == nil && !excluded.contains(u) {
                guard let sid = showingScene[u], let c = contexts.first(where: { $0.id == sid }), let h = c.home, arrived[h] != nil,
                      let own = lastScene(of: r) else { continue }
                pairs.append((own, u))
            }
            if !pairs.isEmpty, applyMany(pairs) > 0, !names.isEmpty { Toast.show("🖥 " + names.joined(separator: " · "), seconds: 2.2) }
        }
        for (r, u) in now { knownDisplays[r] = u }
        stageChanged()
    }

    /// 某个位置上次摆的（属于它自己的）场景；没记录就用这个位置最近用过的
    func lastScene(of r: String) -> WorkContext? {
        if let id = roleShowing[r], let c = contexts.first(where: { $0.id == id }) { return c }
        return scenes.filter { $0.home == r }.max { (sceneUsedAt[$0.id] ?? .distantPast) < (sceneUsedAt[$1.id] ?? .distantPast) }
            .flatMap { sceneUsedAt[$0.id] == nil ? nil : $0 }
    }

    /// 单屏、联动、恢复走同一条切换路径。先按屏登记要唤醒的成员，再对就绪的屏一起落位。
    @discardableResult
    func applyMany(_ pairs: [(WorkContext, String)], keepOthers: Bool = false, wakeDormant: Bool = false,
                   restoringTemp: Bool = false, restoringWorkspace: Bool = false) -> Int {
        guard Permissions.accessibility, system.canObserve else { return 0 }
        let away = stage.awayDisplays()
        let targets = Set(pairs.map(\.1)).subtracting(away)
        var ready: [(WorkContext, String)] = []
        for (c, u) in pairs where targets.contains(u) && profile.display(uuid: u) != nil {
            if !restoringWorkspace, let pending = stage.pendingScenes[u], pending.switching, pending.sceneID == c.id,
               (!keepOthers || pending.keepOthers), pending.members == sceneMembers(c), pending.until > Date() { continue }
            if let other = showingOn(c.id), !targets.contains(other) { continue }
            if restoringTemp {
                guard stage.canRestore(sceneWindowSet(c), on: u, live: windows) else { continue }
            } else if keepOthers {
                let recalling = restoringWorkspace ? stage.recallable(c.id, on: u, live: windows) : []
                guard stage.canPlaceLocally(sceneWindowSet(c), on: u, live: windows, recalling: recalling) else { continue }
            }
            stage.cancelSelection(on: u, keepingTemp: restoringTemp || keepOthers || restoringWorkspace)
            let members = sceneMembers(c)
            guard let pl = c.plan?.first else { continue }
            let included = Set(pl.members.indices.prefix(pl.layout.slots).flatMap(pl.pileIndices))
            let waiting = stage.wakeHiddenMembers(c.id, on: u, members: members, ids: sceneAssignment(c).ids,
                                                  live: windows, included: included, restoringTemp: restoringTemp,
                                                  keepOthers: keepOthers || restoringWorkspace, restoringWorkspace: restoringWorkspace)
            if !waiting && !sceneWindowSet(c).isEmpty { ready.append((c, u)); continue }
            if !waiting {
                guard !restoringTemp, launchMissing(c, wakeRequested: wakeDormant, dormant: sceneDormant(c)) else { continue }
                stage.waitForScene(c.id, on: u, members: members, switching: true,
                                   keepOthers: keepOthers || restoringWorkspace, restoringWorkspace: restoringWorkspace)
            }
            guard let token = stage.pendingScenes[u]?.token else { continue }
            // 回调只服务本次选择，后续慢启动由心跳/对账刷新，不依赖这一拍。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.stage.pendingScenes[u]?.token == token else { return }
                self.fillPending()
            }
        }
        let result = placeScenes(ready, keepOthers: keepOthers, restoringWorkspace: restoringWorkspace)
        for (c, u) in ready where result.contains(u) && settings.autoLaunchMissing { launchMissing(c, keepOthers: keepOthers) }
        return result.count
    }

    /// 这里不发起新唤醒，补位重试也不会延长原超时时间。
    private func placeScenes(_ pairs: [(WorkContext, String)], keepOthers: Bool = false,
                             restoringWorkspace: Bool = false) -> Set<String> {
        guard !pairs.isEmpty else { return [] }
        let occupied = stage.occupiedOutside(Set(pairs.map(\.1)))
        var used = occupied
        var restoring: [String: String] = [:]
        var list: [(display: String, spec: StageSpec, slots: [UInt32?], stacks: [UInt32: [UInt32]])] = []
        for (c, u) in pairs {
            if restoringWorkspace {
                restoring[u] = c.id
                used.subtract(occupied.intersection(stage.recallable(c.id, on: u, live: windows)))
            }
            guard let p = placement(c, on: u, used: &used) else { continue }
            if let pending = stage.pendingScenes[u], pending.switching {
                let ids = sceneAssignment(c).ids
                let planned = Set(p.slots.compactMap { $0 }).union(p.stacks.values.joined())
                guard pending.sceneID == c.id, pending.expected.keys.allSatisfy({ i in
                    ids.indices.contains(i) && ids[i].map(planned.contains) == true
                }) else { continue }
            }
            list.append(p)
        }
        guard !list.isEmpty else { return [] }
        let applied = stage.applySlots(list, switchingScene: true, keepOthers: keepOthers, restoring: restoring)
        guard !applied.isEmpty else { return [] }
        for (c, u) in pairs where applied.contains(u) { markShowing(c.id, on: u) }
        if restoringWorkspace { stage.heal(on: applied) }
        // stageChanged / beginStage 同步刷新幕布的屏幕位置与聚光灯。
        if !stageActive { beginStage() } else { stageChanged() }
        return applied
    }

    func markShowing(_ id: String, on u: String) {
        pausedSceneWrites.remove(u)
        for (k, task) in stage.pendingScenes where task.sceneID == id { stage.cancelSelection(on: k, keepingTemp: true) }
        if let old = showingScene[u], old != id { dropIfBlank(old) }
        for (k, v) in showingScene where v == id && k != u { showingScene[k] = nil }
        if showingScene[u] != id { sceneShownSince[u] = Date() }
        showingScene[u] = id
        sceneUsedAt[id] = Date()
        guard let c = contexts.first(where: { $0.id == id }) else { return }
        stage.rememberWorkspace(c, on: u, live: windows)
        // 只记「自己的」场景：借住进来的不算，屏插回来时这块屏要回到它自己的那个
        if let r = role(of: u), c.home == nil || c.home == r { roleShowing[r] = id }
    }

    /// 仅同步空桌面和旧自动场景。后续拖放、撤销、定时对账也不能把临时布局写进正式工作区。
    func syncScenes() {
        var changed = false
        let before = contexts, oldRoles = roleShowing
        var promoted = Set<String>()
        // 拖走的窗口又回到原来那块屏了：不算拖走
        for (id, u) in handMoved where stage.locate(id)?.display == u || stage.stackLocate(id)?.display == u { handMoved[id] = nil }
        let away = stage.awayDisplays()
        let waiting = wakingScene
        for (u, id) in showingScene where waiting[u] == nil && !away.contains(u) && !pausedSceneWrites.contains(u) {
            guard let i = contexts.firstIndex(where: { $0.id == id && $0.autoSolo == true }), let st = stage.stage(for: u),
                  let pl = currentPlacement(u, preserving: contexts[i]) else { continue }
            let name = contexts[i].members.isEmpty
                ? st.windows.first.flatMap(window).map(soloName) : nil
            switch contexts[i].syncPlacement(pl, firstWindowName: name, floatingApps: stage.floatingApps) {
            case .unchanged: continue
            case .updated: break
            case .promoted:
                promoted.insert(id)
                if let r = role(of: u), contexts[i].home == r { roleShowing[r] = id }
            }
            changed = true
        }
        if changed {
            if saveContexts(order: sceneOrder.filter { !promoted.contains($0) }) {
                for (u, id) in showingScene where promoted.contains(id) {
                    if let c = contexts.first(where: { $0.id == id }) { stage.rememberWorkspace(c, on: u, live: windows) }
                }
            } else {
                contexts = before
                roleShowing = oldRoles
            }
        }
        settleMovedAway()
    }

    /// 正式场景即使最后一个窗口暂时移走，也保留蓝图和屏幕关联，便于一键召回。
    /// 仅收尾旧自动场景和未绑定的空屏。
    func settleMovedAway() {
        guard !pendingLeft.isEmpty else { return }
        let list = pendingLeft
        pendingLeft = []
        var changed = false
        for (id, from) in list where !pausedSceneWrites.contains(from) {
            if stage.locate(id)?.display == from || stage.stackLocate(id)?.display == from { continue }
            guard let solos = SceneBook.autoSolosAfterMove(id, from: from, contexts: contexts, showing: showingScene) else { continue }
            let now = stage.locate(id)?.display ?? stage.stackLocate(id)?.display
            var back: String?
            for sid in solos {
                back = back ?? soloReturn.removeValue(forKey: sid)
                for (k, v) in showingScene where v == sid { showingScene[k] = nil }
                sceneUsedAt[sid] = nil
            }
            if !solos.isEmpty { trashScenes(solos); changed = true }
            guard stageActive, stage.stage(for: from)?.windows.isEmpty != false else { continue }
            showingScene[from] = nil
            let cands = scenes.filter { c in
                guard belongs(c, to: from), showingOn(c.id) == nil else { return false }
                let ws = sceneSlots(c).compactMap(\.window).filter(\.axAvailable)
                // 不抢别的屏正摆着的窗口，也不把刚拖走的那个拉回来
                return !ws.isEmpty && !ws.contains { $0.id == id || stage.isOnStage($0.id) }
            }.sorted { (sceneUsedAt[$0.id] ?? .distantPast) > (sceneUsedAt[$1.id] ?? .distantPast) }
            let pick = cands.first { $0.id == back } ?? cands.first { sceneUsedAt[$0.id] != nil }
            if let pick, applyScene(pick, on: from) {
                stageLog.append(AppModel.clock.string(from: Date()) + " 窗口拖去了另一块屏，这块屏摆回「\(pick.name)」")
                // 键盘还是跟着你刚拖过去的那个窗口
                if let now { stage.focus(display: now) }
                system.focus(id)
            }
        }
        if changed { saveContexts(); stageChanged() }
    }

    // MARK: 空桌面

    static let blankName = "空桌面"

    /// 还空着的空桌面（你新建了、还没放窗口）
    func isBlank(_ id: String) -> Bool {
        contexts.first { $0.id == id }.map { $0.autoSolo == true && $0.members.isEmpty } ?? false
    }

    /// 离开一张还空着的空桌面：它没有内容，直接收掉
    func dropIfBlank(_ id: String) {
        guard isBlank(id) else { return }
        contexts.removeAll { $0.id == id }
        sceneUsedAt[id] = nil
    }

    /// 在这块屏上开一张空桌面：台上的窗口退到后台（原来的场景原样留着），马上弹出挑窗口的面板。
    /// 放进第一个窗口它就成了一个场景；什么都没放就切走，它自己消失
    func newDesk(on display: String? = nil) {
        guard !store.isReadOnly("contexts.json") else { Toast.show("场景库只读，无法新建空桌面"); return }
        guard Permissions.accessibility else { Toast.show("需要先授予辅助功能权限"); return }
        if !stageActive { enterStage() }
        guard stageActive, let u = display ?? stage.currentDisplay() ?? profile.main?.uuid, profile.display(uuid: u) != nil else { return }
        guard !stage.awayDisplays().contains(u) else { return }
        if let cur = showingScene[u], isBlank(cur), stage.stage(for: u)?.windows.isEmpty != false {
            stage.cancelSelection(on: u)
            pausedSceneWrites.remove(u)
            onPickSlot(u, 0)
            return
        }
        syncScenes()
        var c = WorkContext(name: Self.blankName, emoji: "🫙", color: contexts.count, members: [])
        let idx = profile.displays.firstIndex { $0.uuid == u } ?? 0
        c.plan = [ScenePlacement(displayUUID: u, displayIndex: idx, spec: StageSpec(.focus), members: [])]
        c.home = role(of: u)
        c.autoSolo = true
        let previous = contexts
        let blank = showingScene[u].flatMap { isBlank($0) ? $0 : nil }
        if let blank { contexts.removeAll { $0.id == blank } }
        contexts.append(c)
        guard saveContexts(order: sceneOrder) else { contexts = previous; return }
        if let blank { sceneUsedAt[blank] = nil }
        stage.cancelSelection(on: u)
        pausedSceneWrites.remove(u)
        // 先换成新场景再清屏：不然原来的场景会被当成「你把窗口都请走了」
        showingScene[u] = c.id
        sceneUsedAt[c.id] = Date()
        deskQuietUntil = Date().addingTimeInterval(1.5)
        deskSkip = system.focusedWindowID()
        stage.clearAll(display: u)
        stageChanged()
        Toast.show("🫙 空桌面 · 挑一个窗口放进来，或者直接点 Dock 里的 App", seconds: 2)
        onPickSlot(u, 0)
    }

    /// 场景这一格原来的窗口现在不在台上：是你请走的（还开着、没最小化、也没上别的屏），还是只是暂时不在
    private func keepInScene(_ w: WindowInfo?, member m: WorkContext.Member, display u: String, live: [WindowInfo]) -> Bool {
        if isTempFloating(m.bundleID) { return true }
        // 有声明式规则（关键词 / 只按 App 匹配）的成员始终保留在工作区里，绝不因为关窗被偷偷删掉
        if m.hasRule { return true }
        // 没找到窗口：整个 App 退出了（重启电脑、退一下微信）→ 场景继续记着，下次开了还认得；
        // App 还开着、只是这个窗口关了 → 你不要它了，场景里也去掉（不然切场景的卡片里老挂着它）
        guard let w else {
            // 这次运行里根本没见过它原来那个窗口（电脑刚重启、App 刚重开、窗口还没认出来）：留着，不能当成你关掉了
            guard let id = m.lastWindowID, seenWindows.contains(id) else { return true }
            return NSRunningApplication.runningApplications(withBundleIdentifier: m.bundleID).isEmpty || !live.contains { $0.bundleID == m.bundleID }
        }
        if !w.axAvailable || w.isMinimized { return true }     // 在别的系统桌面 / 最小化了
        if w.pid > 0, NSRunningApplication(processIdentifier: w.pid)?.isHidden == true { return true }
        if handMoved[w.id] == u { return false }                     // 你亲手把它拖去了另一块屏
        if let loc = stage.locate(w.id) { return loc.display != u }   // 被另一块屏借走了；还在这块屏 = 你挪了格子
        if let loc = stage.stackLocate(w.id) { return loc.display != u }
        return false
    }

    /// 一个窗口最该属于哪个场景：正摆着的优先，其次最近用过的，再其次场景里窗口少的（单独那个窗口的场景）
    func bestScene(containing w: WindowInfo) -> WorkContext? { scenesContaining(w).first }

    /// 有这个窗口的场景（含压在下面的），最该去的排前面：正摆着的 → 认得准的 → 最近用过的 → 窗口少的
    func scenesContaining(_ w: WindowInfo) -> [WorkContext] {
        let hits = scenes.filter { !isBlank($0.id) && sceneWindowSet($0).contains(w.id) }
        let scored = hits.map { c in
            (c, (sceneShowing(c) != nil ? 1e13 : 0) + (sceneWindowSet(c, sureOnly: true).contains(w.id) ? 1e12 : 0)
                + (sceneUsedAt[c.id]?.timeIntervalSince1970 ?? 0) - Double(c.plan?.first?.members.count ?? 0))
        }
        return scored.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// 按 Dock 或切换 App 时，优先回到已存场景。只有未归类的窗口才按设置浮动或临时独享。
    @discardableResult
    func handleActivation(_ w: WindowInfo) -> Bool {
        guard stageActive, stage.stageable(w) else { return false }
        if stage.wakingBundles.contains(w.bundleID) { return true }
        // 刚开的 App 冒出来的新窗口：窗口列表还是上一次刷新的，里面没有它，认不出它属于哪个场景
        if window(w.id) == nil { refresh(captureThumbs: false) }
        let fromDock = clickedDock(consume: true)
        // 确定目标屏幕（告别跨屏乱跳）：
        // - 非 Dock 点击（直接点了某屏上的窗口、或在某屏新弹出的窗口）：留在它当前所在的屏幕 w.displayUUID，绝不跨屏拽走
        // - Dock 点击（双屏上下拼接时 Dock 固定在主屏）：送到你刚才正在用的活跃屏幕 stage.currentDisplay()
        let validWinDisplay = w.displayUUID.flatMap { profile.display(uuid: $0) != nil ? $0 : nil }
        let here = (fromDock ? (stage.currentDisplay() ?? validWinDisplay) : (validWinDisplay ?? stage.currentDisplay()))
            ?? profile.main?.uuid ?? ""
        // 这块屏是一张空桌面：你就是来拉窗口的，直接放进来（不跳去它原来的场景）
        if let sid = showingScene[here], isBlank(sid), !pausedSceneWrites.contains(here), stage.stage(for: here)?.windows.isEmpty != false {
            if !fromDock, Date() < deskQuietUntil || deskSkip == w.id {
                deskSkip = w.id
                return true
            }
            deskSkip = nil
            guard stage.present(w, on: here, slot: 0) else { return true }
            onPickSlot(here, -1)
            stageChanged()
            syncScenes()
            system.focus(w.id)
            return true
        }
        if let sc = bestScene(containing: w) {
            // 场景正摆在某块屏上就去那块屏；不然回到它所属的那块屏；那块屏没接才摆在你正在用的屏
            let u = showingOn(sc.id) ?? homeDisplay(sc) ?? here
            guard applyScene(sc, on: u), wakingScene[u] == nil, stage.isOnStage(w.id) else { return true }
            if stage.stackLocate(w.id) != nil { stage.raiseInStack(w.id) }
            system.focus(w.id)
            return true
        }
        guard !settings.freeFloatUnassigned else { return false }
        let previous = showingScene[here].flatMap { isBlank($0) ? nil : $0 }
        guard stage.beginTempSolo(w, on: here, previousSceneID: previous) else { return true }
        showingScene[here] = nil
        stageChanged()
        system.focus(w.id)
        return true
    }

    /// 场景其实在别的屏上：正摆在另一块屏，或者它开着的窗口全在别的屏的台上。
    /// 这块屏的切换器不列它（点了只会把那些窗口从别的屏抢过来）
    func sceneElsewhere(_ c: WorkContext, from u: String) -> Bool {
        if let s = sceneShowing(c) { return s != u }
        let live = sceneSlots(c).compactMap(\.window).filter(\.axAvailable)
        guard !live.isEmpty else { return false }
        return live.allSatisfy { w in
            guard let d = stage.locate(w.id)?.display ?? stage.stackLocate(w.id)?.display else { return false }
            return d != u
        }
    }

    /// 空桌面放入首窗时，用 App 名和同应用的窗口序号命名。
    func soloName(_ w: WindowInfo) -> String {
        let same = windows.filter { $0.bundleID == w.bundleID }.sorted { $0.id < $1.id }
        guard same.count > 1, let i = same.firstIndex(where: { $0.id == w.id }) else { return w.appName }
        return "\(w.appName) \(i + 1)"
    }

    /// 卡片还没收起时可能已经切走，或把自动场景编辑成了正式场景。
    private func currentOffer(_ o: PlacementOffer) -> Bool {
        if o.soloScene == "debug" { return showingScene[o.display] == o.previousScene }
        return showingScene[o.display] == o.soloScene && wakingScene[o.display] == nil
            && contexts.contains { $0.id == o.soloScene && $0.autoSolo == true && $0.members.first?.lastWindowID == o.window.id }
    }

    /// 选了「放进刚才那个场景的第 slot 块」（nil = 多加一格）：回到刚才的场景，这一块换成它；刚才自动开的单独场景收进回收站
    func acceptPlacement(_ o: PlacementOffer, slot: Int?, stack: Bool = false) {
        guard currentOffer(o) else { return }
        refresh(captureThumbs: false)
        guard let w = window(o.window.id) else { return }
        var slots = o.previous.slots
        var spec = o.previous.spec
        var stacks = o.previous.stacks
        if let slot, slots.indices.contains(slot) {
            // 叠上去：它在最上面，原来那个（连同它下面压着的）压到下面；换进去：只换最上面那个，下面压着的不动
            if let old = slots[slot] {
                var pile = stacks.removeValue(forKey: old) ?? []
                if stack { pile.append(old) }
                pile.removeAll { $0 == w.id }
                if !pile.isEmpty { stacks[w.id] = Array(pile.suffix(DisplayStage.maxStack - 1)) }
            }
            slots[slot] = w.id
        } else {
            let next: StageLayout = switch spec.layout {
            case .focus, .full: .split
            case .split: .mainStack
            case .mainStack, .triple, .quad: .quad
            }
            spec = StageSpec(next, mirrored: spec.mirrored)
            var s = slots.compactMap { $0 }.filter { $0 != w.id }
            s.append(w.id)
            slots = Array(s.prefix(next.slots)).map { Optional($0) }
        }
        guard stage.applySlots([(o.display, spec, slots, stacks)], switchingScene: true).contains(o.display) else { return }
        trashScenes([o.soloScene])
        showingScene[o.display] = nil
        if let id = o.previousScene { showingScene[o.display] = id; sceneUsedAt[id] = Date() }
        stageChanged()
        system.focus(w.id)
        syncScenes()
        saveContexts()
    }

    private func restoreBeforeOffer(_ o: PlacementOffer) {
        let applied = stage.applySlots([(o.display, o.previous.spec, o.previous.slots, o.previous.stacks)], switchingScene: true)
        if applied.contains(o.display), let id = o.previousScene { showingScene[o.display] = id; sceneUsedAt[id] = Date() }
    }

    /// 选了「以后随手」：收起自动开的单独场景、刚才的场景摆回来；这个 App 设成随手，窗口原地浮着
    func floatOffer(_ o: PlacementOffer) {
        guard currentOffer(o) else { return }
        trashScenes([o.soloScene])
        showingScene[o.display] = nil
        setFloating(o.window.bundleID, true, quiet: true)
        restoreBeforeOffer(o)
        stageChanged()
        system.focus(o.window.id)
        syncScenes()
        saveContexts()
        Toast.show("🪶 \(o.window.appName) 以后是随手窗口：开了就浮在上面，不进场景、不再问 · 场景工坊左下角可以改回来", seconds: 2.6)
    }

    /// 卡片上点了另一块屏：这块屏摆回刚才的，新窗口的单独场景搬到那块屏
    func moveOffer(_ o: PlacementOffer, to u2: String) {
        guard u2 != o.display, currentOffer(o), let role = role(of: u2),
              let i = contexts.firstIndex(where: { $0.id == o.soloScene }) else { return }
        let old = contexts[i]
        let idx = profile.displays.firstIndex { $0.uuid == u2 } ?? 0
        contexts[i].home = role
        contexts[i].plan = [ScenePlacement(displayUUID: u2, displayIndex: idx, spec: StageSpec(.focus), members: contexts[i].members)]
        guard saveContexts(order: sceneOrder.filter { $0 != o.soloScene }) else { contexts[i] = old; return }
        showingScene[o.display] = nil
        restoreBeforeOffer(o)
        soloReturn[o.soloScene] = showingScene[u2]
        guard let moved = contexts.first(where: { $0.id == o.soloScene }) else { return }
        applyScene(moved, on: u2)
        stageChanged()
        system.focus(o.window.id)
        syncScenes()
        saveContexts()
    }

    /// 刚才那一下鼠标是不是点在 Dock 上（Dock 所在的那条屏幕边）
    func clickedDock(within: TimeInterval = 2.5, consume: Bool = false) -> Bool {
        guard let c = lastClick, Date().timeIntervalSince(c.time) < within,
              let s = NSScreen.screens.first(where: { $0.frame.contains(c.at) }) else { return false }
        let dock = UserDefaults(suiteName: "com.apple.dock")
        let side = dock?.string(forKey: "orientation") ?? "bottom"
        let tile = CGFloat(dock?.double(forKey: "tilesize") ?? 0)
        // 自动隐藏的 Dock 不占 visibleFrame：按图标大小估一条
        let hidden = (tile > 0 ? tile : 64) + 26
        let f = s.frame, v = s.visibleFrame
        let hit: Bool
        switch side {
        case "left": hit = c.at.x <= f.minX + max(v.minX - f.minX, dock?.bool(forKey: "autohide") == true ? hidden : 0)
        case "right": hit = c.at.x >= f.maxX - max(f.maxX - v.maxX, dock?.bool(forKey: "autohide") == true ? hidden : 0)
        default: hit = c.at.y <= f.minY + max(v.minY - f.minY, dock?.bool(forKey: "autohide") == true ? hidden : 0)
        }
        if hit && consume { lastClick = nil }
        return hit
    }

    /// 格子里的窗口没了，要不要让上一个窗口补进来：
    /// 存好的场景里，这个 App 一个窗口都不剩了（退了）→ 不补，位置留给它，再开还回这里；自动开的单独场景也不补（整个场景马上会收掉）
    func sceneAllowsRefill(_ u: String, _ i: Int) -> Bool {
        if stage.tempSoloSessions[u] != nil { return false }
        guard let id = showingScene[u], let c = contexts.first(where: { $0.id == id }) else { return true }
        if c.autoSolo == true { return false }
        guard let ms = c.plan?.first?.members, ms.indices.contains(i), !ms[i].bundleID.isEmpty else { return true }
        let b = ms[i].bundleID
        return NSRunningApplication.runningApplications(withBundleIdentifier: b).contains { !$0.isTerminated } && system.windows().contains { $0.bundleID == b }
    }

    /// 刷新窗口列表时：上一次还在、这次没了，而且它的 App 还开着（同一个进程）→ 是你关掉的这个窗口。
    /// App 整个退出（进程没了）不算：那种场景要记着，App 再开还认得回来
    func noteClosedWindows(before: [WindowInfo], live: [WindowInfo]) {
        guard !live.isEmpty else { return }
        let now = Set(live.map(\.id))
        for w in before where !now.contains(w.id) && w.pid > 0 && pendingClosed[w.id] == nil {
            if system.exists(w.id) { continue }   // 只是这一下没拿到（别的系统桌面、AX 慢）
            pendingClosed[w.id] = (w, Date())
        }
        // 等 3 秒再下结论：退出 App 时窗口先没、进程还会多活一会儿，不能当成关窗口。
        // 3 秒后 App 还开着、而且还有别的窗口 = 你只关了这一个（App 一个窗口都不剩也当成退了，跟 keepInScene 一样）
        var fresh: [WindowInfo] = []
        for (id, (w, t)) in pendingClosed where Date().timeIntervalSince(t) >= 3 {
            pendingClosed[id] = nil
            // 原生隐藏（⌘H）的 App 绝不能当成用户关掉了窗口
            guard let app = NSRunningApplication(processIdentifier: w.pid), !app.isTerminated, !app.isHidden,
                  live.contains(where: { $0.pid == w.pid }), !now.contains(id) else { continue }
            closedWindows.insert(id)
            fresh.append(w)
        }
        if !fresh.isEmpty { pruneClosedFromScenes(fresh) }
    }

    /// 自动关窗清理只维护旧自动场景。临时独享期间，原正式场景也受保护。
    func pruneClosedFromScenes(_ gone: [WindowInfo]) { pruneClosedFromScenes(ids: Set(gone.map(\.id))) }

    /// 一次性清理以前攒下的：场景里记的窗口早就不在了、它的 App 还开着、也没有标题对得上的窗口 → 去掉。
    /// App 没开的不动（App 再开还要认回来）。`weft ctl prune-scenes`
    @discardableResult
    func pruneStaleScenes() -> Int {
        let live = system.windows()
        let alive = Set(live.map(\.id))
        var dead = Set<UInt32>()
        for c in contexts {
            for m in sceneMembers(c) where !m.bundleID.isEmpty {
                guard let id = m.lastWindowID, !alive.contains(id), live.contains(where: { $0.bundleID == m.bundleID }),
                      NSRunningApplication.runningApplications(withBundleIdentifier: m.bundleID).contains(where: { !$0.isTerminated }) else { continue }
                dead.insert(id)
            }
        }
        return pruneClosedFromScenes(ids: dead, includeShowing: true)
    }

    @discardableResult
    func pruneClosedFromScenes(ids: Set<UInt32>, includeShowing: Bool = false) -> Int {
        guard !ids.isEmpty else { return 0 }
        let liveNow = system.cachedWindows()
        let showing = includeShowing ? [] : Set(showingScene.values).union(wakingScene.values)
        let protected = protectedAutoSolos
        var trash: [String] = []
        var changed = false
        var touched = 0
        for i in contexts.indices where !showing.contains(contexts[i].id) {
            guard includeShowing || contexts[i].autoSolo == true else { continue }
            if contexts[i].autoSolo == true && protected.contains(contexts[i].id) { continue }
            guard var pl = contexts[i].plan?.first else { continue }
            let empty = WorkContext.Member(bundleID: "", title: "")
            var piles: [[WorkContext.Member]] = pl.members.indices.map { j in
                (pl.stacks.map { j < $0.count ? $0[j] : [] } ?? []) + [pl.members[j]]
            }
            var hit: [String] = []
            for j in piles.indices {
                let keep = piles[j].filter { m in
                    // 带声明式规则的成员永不因单次关窗被误删
                    if m.hasRule || isFloating(m.bundleID) { return true }
                    guard !m.bundleID.isEmpty, let id = m.lastWindowID, ids.contains(id) else { return true }
                    // 同一个 App 还有一个标题对得上的窗口（关了又开了一个一样的）：留着；不同浏览器 Profile 不算同一个
                    if liveNow.contains(where: { $0.bundleID == m.bundleID && ContextResolver.titleSimilarity($0.title, m.title) > 0.6 }) { return true }
                    hit.append(DemoMode.on || m.title.isEmpty ? m.bundleID : m.title)
                    return false
                }
                piles[j] = keep.filter { !$0.bundleID.isEmpty }
            }
            guard !hit.isEmpty else { continue }
            changed = true
            touched += 1
            // 一个窗口都不剩：
            // 仅当是自动临时场景（autoSolo）或用户显式触发清理（includeShowing == true）时才收进废纸篓；
            // 用户手动建的正经场景（如「回消息·微信」）绝不因为关窗被悄悄删掉，留在工作台里，App 重开自动回来！
            if piles.allSatisfy(\.isEmpty) {
                if contexts[i].autoSolo == true || includeShowing {
                    trash.append(contexts[i].id)
                    stageLog.append(AppModel.clock.string(from: Date()) + " 场景「\(contexts[i].name)」的窗口都关掉了，收进废纸篓")
                }
                continue
            }
            pl.members = piles.map { $0.last ?? empty }
            let under = piles.map { Array($0.dropLast()) }
            pl.stacks = under.contains { !$0.isEmpty } ? under : nil
            contexts[i].plan = [pl]
            contexts[i].members = pl.members.filter { !$0.bundleID.isEmpty }
            stageLog.append(AppModel.clock.string(from: Date()) + " 窗口关掉了，场景「\(contexts[i].name)」里也去掉：\(hit.joined(separator: "、").prefix(60))")
        }
        if !trash.isEmpty {
            trashScenes(trash)
            for id in trash { sceneUsedAt[id] = nil; for (u, s) in showingScene where s == id { showingScene[u] = nil } }
        }
        if changed { saveContexts() }
        return touched
    }

    /// 临时独享的未归类窗口被关掉 / 最小化 / 隐藏后，这块屏不再留空：自动弹回离开前的上一个工作区场景
    func restoreAfterTempEmpty() {
        guard stageActive, system.canObserve, Permissions.accessibility else { return }
        for u in stage.tempSoloSessions.keys {
            guard showingScene[u] == nil, stage.pendingScenes[u] == nil,
                  let session = stage.restorableTemp(on: u, live: windows) else { continue }
            let candidates = scenes.filter { c in
                guard !isBlank(c.id), showingOn(c.id) == nil, !wakingScene.values.contains(c.id),
                      c.id == session.prevSceneID || (belongs(c, to: u) && sceneUsedAt[c.id] != nil) else { return false }
                let ids = sceneWindowSet(c)
                return stage.canRestore(ids, on: u, live: windows)
                    && (ids.contains { window($0)?.axAvailable == true } || sceneHasHiddenRunningApp(c))
            }
            let pick = candidates.first { $0.id == session.prevSceneID } ?? candidates.max {
                (sceneUsedAt[$0.id] ?? .distantPast) < (sceneUsedAt[$1.id] ?? .distantPast)
            }
            guard let pick else { continue }
            // 失败或进入等待都保留会话，只有 applySlots 确认写入后才清除。
            if applyScene(pick, on: u, quiet: true, keepOthers: true, restoringTemp: true), showingScene[u] == pick.id {
                stageLog.append(AppModel.clock.string(from: Date()) + " 临时独享结束，自动回到「\(pick.name)」")
            }
        }
    }

    /// 已退出或没有活窗口的旧自动场景，切走后才送进回收站。
    func reapAutoSolos(live: [WindowInfo]) {
        guard contexts.contains(where: { $0.autoSolo == true }), system.canObserve, !store.isReadOnly("contexts.json") else { return }
        let protected = protectedAutoSolos
        let gone = SceneBook.expiredAutoSolos(contexts, live: live, showing: protected, seen: &autoSeen,
                                              usedAt: sceneUsedAt, isHidden: system.isAppHidden, exists: system.exists)
        if !gone.isEmpty { _ = recycleAutoSolos(gone) }
    }

    private var protectedAutoSolos: Set<String> {
        SceneBook.protectedScenes(showing: showingScene, waking: stage.pendingScenes.mapValues(\.sceneID), combos: combos)
    }

    var autoSoloCleanup: (ids: [String], skipped: Int) {
        SceneBook.autoSoloCleanup(contexts, protecting: protectedAutoSolos)
    }

    /// 执行时重新核对保护名单，保存失败时不从内存中移除原场景。
    @discardableResult
    func clearAllAutoSolos() -> Int {
        let (ids, skipped) = autoSoloCleanup
        guard !ids.isEmpty else {
            Toast.show("没有可清理的旧临时场景 · 已保护 \(skipped) 个")
            return 0
        }
        guard recycleAutoSolos(ids) else { return 0 }
        Toast.show("已清理 \(ids.count) 个旧临时场景 · 已保护 \(skipped) 个", seconds: 2)
        return ids.count
    }

    private func recycleAutoSolos(_ ids: [String]) -> Bool {
        let previous = contexts, previousTrash = trash
        trashScenes(ids)
        guard saveContexts(order: sceneOrder) else {
            contexts = previous
            trash = previousTrash
            return false
        }
        for id in ids {
            autoSeen.remove(id)
            sceneUsedAt[id] = nil
            soloReturn[id] = nil
        }
        stageChanged()
        return true
    }

    /// 设置某场景第 slot 格的声明式匹配规则（标题关键词 / 只按 App 匹配）
    func setSceneSlotRule(_ id: String, _ slot: Int, keyword: String?, appOnly: Bool) {
        editScene(id, live: false) { c in
            guard var pl = c.plan?.first, pl.members.indices.contains(slot), !pl.members[slot].bundleID.isEmpty else { return }
            pl.members[slot].setRule(keyword: keyword, appOnly: appOnly)
            c.plan = [pl]
            c.members = pl.members.filter { !$0.bundleID.isEmpty }
        }
    }

    /// 选了「保持单独」：什么都不用做（新场景已经在了）
    func keepSolo(_ o: PlacementOffer) {
        Toast.show("🪟 「\(contexts.first { $0.id == o.soloScene }?.name ?? o.window.appName)」单独成了一个场景 · 场景切换器里随时切回来", seconds: 2)
    }
}


// MARK: - 场景工坊用的编辑

extension AppModel {
    /// 改一个场景；它正摆在某块屏上时，屏幕上立刻跟着变（所见即所得）
    func editScene(_ id: String, live: Bool = true, _ f: (inout WorkContext) -> Void) {
        guard let i = contexts.firstIndex(where: { $0.id == id }) else { return }
        let old = contexts[i]
        f(&contexts[i])
        contexts[i].autoSolo = nil
        guard saveContexts(order: old.autoSolo == true ? sceneOrder.filter { $0 != id } : sceneOrder) else {
            contexts[i] = old
            return
        }
        if live, stageActive, let u = showingOn(id) {
            applyScene(contexts[i], on: u)
        }
    }

    @discardableResult
    func createScene(on display: String? = nil) -> String? {
        let n = scenes.count + 1
        var c = WorkContext(name: "场景 \(n)", emoji: "🎬", color: contexts.count, members: [])
        c.plan = [ScenePlacement(displayUUID: nil, displayIndex: 0, spec: StageSpec(.split), members: [])]
        c.home = (display ?? stage.currentDisplay() ?? profile.main?.uuid).flatMap { role(of: $0) }
        contexts.append(c)
        guard saveContexts(order: sceneOrder) else { contexts.removeLast(); return nil }
        return c.id
    }

    /// 工作台拖动可能跨格、跨栈。以实际匹配结果定位原成员，规则随成员移动。
    func setSceneSlot(_ id: String, _ slot: Int, _ w: WindowInfo?, stack: Bool = false) {
        guard let scene = contexts.first(where: { $0.id == id }), let original = scene.plan?.first,
              (0..<original.layout.slots).contains(slot) else { return }
        let a = sceneAssignment(scene), flat = sceneMembers(scene)
        editScene(id) { c in
            var pl = original
            let empty = WorkContext.Member(bundleID: "", title: "")
            while pl.members.count <= slot { pl.members.append(empty) }
            var st = pl.stacks ?? []
            while st.count < pl.members.count { st.append([]) }
            if let w {
                let preserved = ContextResolver.preservingRule(ContextResolver.member(w), from: flat, assignment: a)
                let member = preserved.hasRule ? preserved : ContextResolver.member(w)
                let source = a.ids.firstIndex(of: w.id) ?? flat.indices.first {
                    flat[$0].lastWindowID == w.id && flat[$0].bundleID == w.bundleID && a.ids[$0] == nil
                }
                if let source {
                    for j in original.members.indices {
                        if source == j {
                            pl.members[j] = j == slot ? empty : (st[j].popLast() ?? empty)
                        } else if let k = original.pileIndices(j).dropLast().firstIndex(of: source), st[j].indices.contains(k) {
                            st[j].remove(at: k)
                        }
                    }
                }
                let old = pl.members[slot]
                if stack && !old.bundleID.isEmpty { st[slot].append(old) }
                st[slot] = Array(st[slot].suffix(DisplayStage.maxStack - 1))
                pl.members[slot] = member
            } else {
                pl.members[slot] = st[slot].popLast() ?? empty
            }
            while pl.members.last?.bundleID.isEmpty == true, st[pl.members.count - 1].isEmpty { pl.members.removeLast() }
            pl.stacks = st.contains { !$0.isEmpty } ? Array(st.prefix(pl.members.count)) : nil
            c.plan = [pl]
            c.members = pl.members.filter { !$0.bundleID.isEmpty }
        }
    }

    func stackSceneSlot(_ id: String, _ slot: Int, _ w: WindowInfo) {
        setSceneSlot(id, slot, w, stack: true)
    }

    /// 把第 slot 格下面压着的第 k 个（从最底下数）拿掉
    func unstackSceneSlot(_ id: String, _ slot: Int, _ k: Int) {
        editScene(id) { c in
            guard var pl = c.plan?.first, var st = pl.stacks, st.indices.contains(slot), st[slot].indices.contains(k) else { return }
            st[slot].remove(at: k)
            pl.stacks = st.contains { !$0.isEmpty } ? st : nil
            c.plan = [pl]
        }
    }

    /// 场景第 slot 格下面压着的窗口（从最底下开始；找不到的窗口 = 已关闭）
    func sceneStack(_ c: WorkContext, _ slot: Int) -> [(member: WorkContext.Member, window: WindowInfo?)] {
        guard let pl = c.plan?.first, let st = pl.stacks, st.indices.contains(slot) else { return [] }
        let a = sceneAssignment(c)
        let off = pl.members.count + st.prefix(slot).reduce(0) { $0 + $1.count }
        return st[slot].enumerated().map { k, m in (m, off + k < a.ids.count ? a.ids[off + k].flatMap { window($0) } : nil) }
    }

    /// 把一个 App（没开着也行）放进场景的第 slot 格，是否启动由自动打开设置决定。
    func setSceneSlotApp(_ id: String, _ slot: Int, bundleID: String) {
        editScene(id) { c in
            guard var pl = c.plan?.first else { return }
            let empty = WorkContext.Member(bundleID: "", title: "")
            while pl.members.count <= slot { pl.members.append(empty) }
            if pl.members[slot].bundleID != bundleID || !pl.members[slot].hasRule {
                pl.members[slot] = WorkContext.Member(bundleID: bundleID, title: "")
            }
            c.plan = [pl]
            c.members = pl.members.filter { !$0.bundleID.isEmpty }
        }
        if settings.autoLaunchMissing, let c = contexts.first(where: { $0.id == id }) { launchMissing(c) }
    }

    /// 场景里没开着的 App：打开它们（不抢焦点），窗口出来后补进格子
    @discardableResult
    private func launchMissing(_ c: WorkContext, wakeRequested: Bool = false, dormant: Bool = false, keepOthers: Bool = false) -> Bool {
        let members = sceneMembers(c).filter { !isFloating($0.bundleID) }
        let candidates = SceneBook.launchCandidates(members, autoLaunchMissing: settings.autoLaunchMissing,
                                                    wakeRequested: wakeRequested, dormant: dormant, inFlight: launchingApps)
        for bid in candidates {
            guard (wakeRequested && dormant) || NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) else { continue }
            launchingApps.insert(bid)
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { [weak self] _, _ in
                DispatchQueue.main.async { self?.launchingApps.remove(bid) }
            }
        }
        guard members.contains(where: { launchingApps.contains($0.bundleID) }) else { return false }
        if let u = showingOn(c.id) { stage.waitForScene(c.id, on: u, members: sceneMembers(c), switching: false, keepOthers: keepOthers) }
        return true
    }

    /// 某个 App 刚打开（退了再开、开机后才开）：正摆着、里面有它的场景等它的窗口出来，出来就补回原来那一格。
    /// 不靠焦点：App 在后台启动、没抢焦点时也能回去
    func appLaunched(_ bundleID: String) {
        guard stageActive else { return }
        for (u, id) in showingScene where profile.display(uuid: u) != nil && !pausedSceneWrites.contains(u) {
            guard let c = contexts.first(where: { $0.id == id }), sceneMembers(c).contains(where: { $0.bundleID == bundleID }) else { continue }
            stage.waitForScene(id, on: u, members: sceneMembers(c), switching: false, keepOthers: true)
        }
    }

    /// 刚摆出来的场景里还有窗口没到（App 正在启动 / 电脑刚开机）：窗口一出现就补进它的格子；别的屏台上的窗口不抢
    func fillPending(live: [WindowInfo]? = nil) {
        guard Permissions.accessibility, system.canObserve, !stage.pendingScenes.isEmpty else { return }
        profile = system.profile()
        guard let snapshot = live ?? stage.pendingSnapshot() else { return }
        windows = snapshot
        seenWindows.formUnion(snapshot.map(\.id))
        for (u, task) in stage.pendingScenes {
            guard stage.pendingScenes[u]?.token == task.token else { continue }
            guard task.until > Date(), profile.display(uuid: u) != nil,
                  let c = contexts.first(where: { $0.id == task.sceneID }), task.members == sceneMembers(c),
                  task.switching || showingScene[u] == task.sceneID else {
                stage.cancelSelection(on: u, keepingTemp: true)
                continue
            }
            let ids = sceneAssignment(c).ids
            guard stage.pendingReady(task, on: u, ids: ids, live: snapshot) else { continue }
            let recalling = task.restoringWorkspace ? stage.recallable(c.id, on: u, live: snapshot) : []
            let others = stage.occupiedOutside([u]).subtracting(recalling)
            let want = Set(ids.compactMap { $0 })
            let available = want.subtracting(others).filter {
                guard let w = window($0) else { return false }
                return w.axAvailable && !w.isMinimized && !system.isHidden(w) && stage.stageable(w, inSavedScene: true)
            }
            let here = Set(stage.stage(for: u)?.allWindows ?? [])
            if !task.switching && available.isSubset(of: here) {
                if task.members.filter({ !$0.bundleID.isEmpty }).count <= here.intersection(want).count {
                    stage.cancelSelection(on: u, keepingTemp: true)
                }
                continue
            }
            guard placeScenes([(c, u)], keepOthers: task.keepOthers, restoringWorkspace: task.restoringWorkspace).contains(u) else { continue }
            if task.restoringWorkspace { Toast.show("🔄 已复原「\(c.name)」", seconds: 1.5) }
            stageLog.append(AppModel.clock.string(from: Date()) + " 「\(c.name)」窗口已到位")
            let placed = Set(stage.stage(for: u)?.allWindows ?? [])
            if task.members.filter({ !$0.bundleID.isEmpty }).count > placed.count {
                stage.waitForScene(c.id, on: u, members: task.members, switching: false, keepOthers: task.keepOthers,
                                   timeout: task.until.timeIntervalSinceNow)
            }
            if task.switching && settings.autoLaunchMissing { launchMissing(c, keepOthers: task.keepOthers) }
        }
    }

    // MARK: 回收站

    /// 收掉场景：放进「最近收掉的」，7 天内能找回来（还空着的空桌面直接扔）
    func trashScenes(_ ids: [String]) {
        let now = Date()
        for id in ids {
            guard let c = contexts.first(where: { $0.id == id }) else { continue }
            for (u, task) in stage.pendingScenes where task.sceneID == id { stage.cancelSelection(on: u, keepingTemp: true) }
            contexts.removeAll { $0.id == id }
            if c.members.isEmpty && c.plan?.first?.members.allSatisfy(\.bundleID.isEmpty) != false { continue }
            var t = c
            t.removedAt = now
            trash.removeAll { $0.id == id }
            trash.append(t)
        }
    }

    func restoreScene(_ id: String) {
        guard let i = trash.firstIndex(where: { $0.id == id }), !contexts.contains(where: { $0.id == id }) else { return }
        let old = trash.remove(at: i)
        var c = old
        c.removedAt = nil
        c.autoSolo = nil
        contexts.append(c)
        guard saveContexts(order: sceneOrder.filter { $0 != id }) else {
            contexts.removeLast()
            trash.insert(old, at: i)
            return
        }
        Toast.show("\(c.emoji) 「\(c.name)」找回来了", seconds: 1.4)
    }

    func purgeTrash() { trash.removeAll(); saveContexts() }

    // MARK: 重启后恢复

    /// 上次是开着舞台退出 / 关机的：等窗口陆续出来，每块屏摆回上次的场景；App 还没开的窗口，开了以后自动补进格子
    func restoreSession() {
        guard stageWasOn, Permissions.accessibility, !stageActive else { return }
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                tries += 1
                if self.stageActive || !self.wakingScene.isEmpty { t.invalidate(); return }   // 你已经自己开了
                self.refresh(captureThumbs: false)
                var pairs: [(WorkContext, String)] = []
                var waiting = 0
                for (r, u) in self.profile.roleMap {
                    guard let c = self.lastScene(of: r) else { continue }
                    if self.sceneWindowSet(c).isEmpty && !self.sceneHasHiddenRunningApp(c) { waiting += 1; continue }
                    pairs.append((c, u))
                }
                // 每块屏的场景都至少出来一个窗口了，或者等了半分钟：先摆出来，剩下的窗口到了再补
                guard (waiting == 0 && !pairs.isEmpty && tries >= 2) || tries >= 15 else { return }
                t.invalidate()
                if pairs.isEmpty {
                    if tries >= 15 { self.enterStage() }
                    return
                }
                let n = self.applyMany(pairs)
                for (c, u) in pairs where self.showingScene[u] == c.id {
                    self.stage.waitForScene(c.id, on: u, members: self.sceneMembers(c), switching: false, timeout: 90)
                }
                if n > 0 { Toast.show("🎭 已恢复舞台 · " + pairs.map { "\($0.0.emoji) \($0.0.name)" }.joined(separator: " · "), seconds: 2.4) }
            }
        }
    }

    func setSceneLayout(_ id: String, _ layout: StageLayout) {
        editScene(id) { c in
            guard var pl = c.plan?.first, pl.layout != layout else { return }
            pl.layout = layout
            pl.ratio = StageSpec.defaultRatio(layout)
            c.plan = [pl]
        }
    }

    func cycleSceneRatio(_ id: String) {
        editScene(id) { c in
            guard var pl = c.plan?.first else { return }
            let ch = pl.spec.ratioChoices
            guard !ch.isEmpty else { return }
            let i = ch.firstIndex { abs($0 - pl.ratio) < 0.01 } ?? -1
            pl.ratio = ch[(i + 1) % ch.count]
            c.plan = [pl]
        }
    }

    func setSceneName(_ id: String, name: String, emoji: String) {
        editScene(id, live: false) { c in
            let n = name.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty { c.name = n }
            let e = emoji.trimmingCharacters(in: .whitespaces)
            if !e.isEmpty { c.emoji = String(e.prefix(2)) }
        }
    }
}

/// 「要不要放进刚才那个场景」的提议
struct PlacementOffer {
    var display: String
    var window: WindowInfo
    var previous: DisplayStage
    var previousScene: String?
    var soloScene: String
    /// 点 Dock 开的：卡片上多一排屏幕让你挑
    var askScreen = false
}

// MARK: - 绑定：切一块屏的场景，别的屏跟着切
//
// 场景只管一块屏；绑定把不同屏的几个场景连成一组（SceneCombo.linked）。
// 你在任何一块屏上切到其中一个（⌃←→、四指滑、切换器、工作台），组里别的场景同时摆到它们自己的屏上。
// 一个场景只在一个绑定组里；点 Dock 自动切过去的不联动（那是你在找一个窗口，不是在换整套工作台）。

extension AppModel {
    /// 场景所在的绑定组
    func linkGroup(of id: String) -> SceneCombo? { combos.first { $0.isLinked && $0.parts.contains { $0.sceneID == id } } }

    /// 这个场景绑着的另一块屏上的场景（按屏的位置）
    func linkedPartner(of id: String, role r: String) -> WorkContext? {
        guard let g = linkGroup(of: id) else { return nil }
        return g.parts.lazy.compactMap { p in self.contexts.first { $0.id == p.sceneID } }.first { $0.id != id && $0.home == r }
    }

    /// 切场景（会带上绑定的场景）。返回摆出来的块数
    @discardableResult
    func switchScene(_ c: WorkContext, on display: String?, wakeDormant: Bool = false, refreshed: Bool = false) -> Bool {
        guard let g = linkGroup(of: c.id) else { return applyScene(c, on: display, wakeDormant: wakeDormant, refreshed: refreshed) }
        if !refreshed { refresh(captureThumbs: false) }
        guard let u = display ?? homeDisplay(c) ?? stage.currentDisplay() ?? profile.main?.uuid else { return false }
        var pairs: [(WorkContext, String)] = [(c, u)]
        var taken: Set<String> = [u]
        for p in g.parts where p.sceneID != c.id {
            // 跟着切的场景回它自己的屏；那块屏没接就不摆（不挤到别的屏上）
            guard let o = contexts.first(where: { $0.id == p.sceneID }), let v = homeDisplay(o), !taken.contains(v) else { continue }
            taken.insert(v)
            pairs.append((o, v))
        }
        let n = applyMany(pairs)
        if wakingScene[u] == c.id { return true }
        guard n > 0, showingScene[u] == c.id, !sceneDormant(c) else {
            return applyScene(c, on: u, wakeDormant: wakeDormant)
        }
        let others = pairs.dropFirst().map(\.0.name)
        Toast.show("\(c.emoji) \(c.name)" + (others.isEmpty ? "" : " · 🔗 " + others.joined(separator: "、")), seconds: 1.6)
        return true
    }

    /// 绑定 / 换绑 / 解绑：让 a 和另一块屏（role）上的 b 一起切；b = nil 就是解掉 a 在那块屏上的绑定
    func bind(_ aID: String, role r: String, to bID: String?) {
        guard let a = contexts.first(where: { $0.id == aID }) else { return }
        // 先把 a 在那块屏上的旧搭档拿出来
        if let old = linkedPartner(of: aID, role: r) { unlink(old.id, keepToast: true) }
        guard let bID, let b = contexts.first(where: { $0.id == bID }), bID != aID else {
            saveContexts()
            Toast.show("🔗 「\(a.name)」不再带着\(DisplayProfile.roleName(r))一起切", seconds: 1.6)
            return
        }
        // b 原来在别的组里：拿出来（一个场景只在一个组里）
        if let gb = linkGroup(of: bID), gb.id != linkGroup(of: aID)?.id { unlink(bID, keepToast: true) }
        let part = { (c: WorkContext) -> SceneCombo.Part in
            let u = self.homeDisplay(c)
            return .init(sceneID: c.id, displayUUID: u, displayIndex: self.profile.displays.firstIndex { $0.uuid == u } ?? 0)
        }
        if let i = combos.firstIndex(where: { $0.isLinked && $0.parts.contains { $0.sceneID == aID } }) {
            combos[i].parts.append(part(b))
            combos[i].name = combos[i].parts.compactMap { p in contexts.first { $0.id == p.sceneID }?.name }.joined(separator: " + ")
        } else {
            combos.append(SceneCombo(name: "\(a.name) + \(b.name)", emoji: "🔗", parts: [part(a), part(b)], linked: true))
        }
        saveContexts()
        Toast.show("🔗 绑好了：切到「\(a.name)」时\(DisplayProfile.roleName(r))跟着切到「\(b.name)」，反过来也一样", seconds: 2.4)
    }

    /// 把一个场景从它的绑定组里拿出来（组里剩不到两个就整组解散）
    func unlink(_ id: String, keepToast: Bool = false) {
        guard let i = combos.firstIndex(where: { $0.isLinked && $0.parts.contains { $0.sceneID == id } }) else { return }
        combos[i].parts.removeAll { $0.sceneID == id }
        if combos[i].parts.count < 2 { combos.remove(at: i) }
        else { combos[i].name = combos[i].parts.compactMap { p in contexts.first { $0.id == p.sceneID }?.name }.joined(separator: " + ") }
        if !keepToast { saveContexts(); Toast.show("🔗 已解绑", seconds: 1.2) }
    }

    /// 老组合打开 / 关掉联动（打开时组里的场景先从别的绑定组里拿出来）
    func setLinked(_ comboID: String, _ on: Bool) {
        guard let i = combos.firstIndex(where: { $0.id == comboID }) else { return }
        if on {
            let ids = Set(combos[i].parts.map(\.sceneID))
            for j in combos.indices where j != i && combos[j].isLinked { combos[j].parts.removeAll { ids.contains($0.sceneID) } }
            combos.removeAll { $0.id != comboID && $0.parts.count < 2 }
        }
        if let k = combos.firstIndex(where: { $0.id == comboID }) { combos[k].linked = on ? true : nil }
        saveContexts()
        Toast.show(on ? "🔗 联动打开：切到组合里任何一个场景，别的屏跟着切" : "组合不再联动", seconds: 1.8)
    }

    /// 能和这个场景绑在一起的：别的屏上的场景
    func bindCandidates(for c: WorkContext, role r: String) -> [WorkContext] { scenes.filter { $0.id != c.id && $0.home == r } }

    /// 除了这个场景自己的屏，还有哪几块屏（接着的 + 有场景归它的）
    func otherRoles(than c: WorkContext) -> [String] {
        // 只列现在接着的屏（没接的屏上的场景切了也摆不出来）
        let roles = Set(profile.roleMap.keys)
        return roles.filter { $0 != c.home }.sorted { DisplayProfile.roleOrder($0) < DisplayProfile.roleOrder($1) }
    }
}

// MARK: - 随手窗口
//
// 有的窗口适合固定在场景里（编辑器、Claude），有的随开随关（访达、预览、系统设置）。
// 随手 App 由用户手动指定。窗口不占格子，切场景时也不藏，已保存的计划仍保留。

extension AppModel {
    func isFloating(_ bundleID: String) -> Bool { settings.floatingApps.contains(bundleID) }

    func setFloating(_ bundleID: String, _ on: Bool, quiet: Bool = false) {
        guard !bundleID.isEmpty, isFloating(bundleID) != on else { return }
        let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
            ?? bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        if on {
            settings.floatingApps.append(bundleID)
            stage.setFloating(bundleID, true, live: windows)
            saveSettings()
            // 只改显示策略。保留全部计划、匹配规则和叠层，取消随手后原场景可再次使用。
            if stageActive { stageChanged() }
            if !quiet { Toast.show("🪶 \(name) 变成随手窗口，原有场景计划保留", seconds: 2.6) }
        } else {
            // 取消随手仅改变策略，屏上仍少着刚释放的成员。再次切入原场景前，不把缺窗的布局写回。
            for (u, id) in showingScene {
                if let scene = contexts.first(where: { $0.id == id }), scene.includesFloatingApp([bundleID]) {
                    pausedSceneWrites.insert(u)
                }
            }
            settings.floatingApps.removeAll { $0 == bundleID }
            stage.setFloating(bundleID, false, live: windows)
            saveSettings()
            if !quiet { Toast.show("\(name) 不再是随手窗口，重新切入原场景可恢复布局", seconds: 2.2) }
        }
    }
}
