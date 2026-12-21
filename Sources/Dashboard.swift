import AppKit

@MainActor final class Dashboard: NSObject, NSPopoverDelegate, NSViewToolTipOwner, NSWindowDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private(set) var prefs: Preferences, data: Snapshot, expanded = [Disclosure]()
    private(set) var emailsHidden = false
    private(set) var paintCount = 0, nextSync: Date?, popup: NSPopover?, working: Scope?
    private var editor: SettingsWindow?, keyMonitor: Any?, signature = ""
    private var pendingOpen: DispatchWorkItem?
    private var timer: Timer?, nextPixel: Date?, notice: String?, clearAt: Date?, tipTag: NSView.ToolTipTag?
    private var pending = RefreshQueue(), worker: Task<Void, Never>?, revision = 0, pass = 0, sleeping = false,
        stopped = false
    private let service = Gateway(), persistent: Bool
    private let serverClient: ServerClient, serverKeys: ServerKeys
    private var localSnapshot: Snapshot?
    private let writes = DispatchQueue(label: "fun.ssoo.MagpieQuota.storage", qos: .utility)
    private var saveFailed = false
    // A short-lived cache only for an unchanged overview. Discard expanded content on close.
    private var reusable: NSPopover?
    private var renderedAt = Date.distantPast
    private func timeKey(_ now: Date) -> [String] {
        prefs.selected.map { key in
            let g = data.group(key)
            let pools = g.hasFable ? [g.pool(now), g.pool(now, "fable/7d")] : [g.pool(now)]
            var value = age(g.oldest, now: now)
            for pool in pools {
                value += "|" + pool.pace + "|" + percent(pool.remaining) + "|" + (pool.estimated ? "≈" : "")
                if let t = pool.events.first?.at ?? pool.rows.compactMap(\.reset).min() {
                    value += relativeTime(t, now: now) + shortDate(t, now: now)
                }
            }
            if g.provider == "codex" {
                let wallet = g.wallet(now)
                value += wallet.countText
                if let t = wallet.cards.first?.1 {
                    value += relativeTime(t, now: now) + (t.timeIntervalSince(now) < 86400 ? "!" : "")
                }
            }
            return value
        }
    }
    init(
        prefs: Preferences, snapshot: Snapshot, persistent: Bool = true,
        serverClient: ServerClient = ServerClient(), serverKeys: ServerKeys = .saved
    ) {
        self.prefs = prefs
        self.serverClient = serverClient
        self.serverKeys = serverKeys
        localSnapshot = prefs.server == nil ? nil : snapshot
        data = prefs.server == nil ? snapshot : Snapshot()
        self.persistent = persistent
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(tapped)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.imagePosition = .imageOnly
            button.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateTip), name: NSView.frameDidChangeNotification, object: button)
        }
    }
    func start() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(clockChanged), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(clockChanged), name: NSNotification.Name.NSSystemClockDidChange, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(clockChanged), name: NSNotification.Name.NSSystemTimeZoneDidChange,
            object: nil)
        persist(includePreferences: true)
        paint()
        scheduleSync()
        request(.discover)
    }
    func shutdown() {
        stopped = true
        pendingOpen?.cancel()
        worker?.cancel()
        timer?.invalidate()
        timer = nil
        popup?.close()
        editor?.close()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NSStatusBar.system.removeStatusItem(item)
        writes.sync {}
    }
    private var currentScope: Scope {
        expanded.last?.scope ?? .all
    }
    @objc private func sleep() {
        sleeping = true
        popup?.close()
        reusable = nil
        timer?.invalidate()
        timer = nil
    }
    @objc private func wake() {
        sleeping = false
        clockChanged()
        drain()
    }
    @objc private func clockChanged() {
        paint()
        refreshPanel()
        checkClock()
    }
    private func scheduleSync() {
        // Snapshot polling is internal. Gateway requests a measurement only when its age exceeds the threshold.
        nextSync = prefs.selected.isEmpty ? nil : Date() + 60
    }
    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard !stopped, !sleeping else { return }
        let now = Date()
        let visible = popup?.isShown == true || editor?.window?.isVisible == true
        let minute = visible ? now + 60 - now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60) + 0.1 : nil
        let eviction: Date? = reusable == nil ? nil : renderedAt + 30
        let due = [nextSync, nextPixel, minute, clearAt, eviction].compactMap { $0 }.min()
        guard let due else { return }
        let delay = max(0.1, due.timeIntervalSince(now))
        let t = Timer(
            timeInterval: delay, target: self, selector: #selector(checkClock), userInfo: nil, repeats: false)
        t.tolerance = min(4, delay * 0.03)
        t.fireDate = now + delay
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    @objc private func checkClock() {
        guard !stopped, !sleeping else { return }
        let now = Date()
        if let clearAt, clearAt <= now {
            notice = nil
            self.clearAt = nil
        }
        if let nextPixel, nextPixel <= now { paint(at: now) }
        if let nextSync, nextSync <= now {
            scheduleSync()
            request(.sync)
            return
        }
        refreshPanel()
        if editor?.window?.isVisible == true { editor?.update(prefs, data, busy: working != nil) }
        schedule()
    }
    func paint(at now: Date = Date()) {
        let tray = Tray(prefs: prefs, data: data, now: now)
        nextPixel = tray.nextChange(after: now)
        guard let button = item.button else { return }
        if tray.signature != signature {
            signature = tray.signature
            let width: CGFloat = tray.lines.isEmpty ? NSStatusItem.squareLength : tray.width
            if item.length != width { item.length = width }
            button.imageScaling = .scaleNone
            button.image = tray.image()
            paintCount += 1
            updateTip()
        }
        button.setAccessibilityLabel("QuotaPace")
        button.setAccessibilityValue(tray.tooltip)
    }
    @objc private func updateTip() {
        guard let button = item.button else { return }
        if let tipTag { button.removeToolTip(tipTag) }
        tipTag = button.addToolTip(button.bounds, owner: self, userData: nil)
    }
    func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
        userData dataPtr: UnsafeMutableRawPointer?
    ) -> String {
        Tray(prefs: prefs, data: data, now: Date()).tooltip
    }
    @objc private func tapped() {
        if NSApp.currentEvent?.type == .rightMouseDown
            || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        {
            contextMenu()
            return
        }
        if let popup, popup.isShown { popup.performClose(nil) } else { showPanel() }
    }
    nonisolated static func canAnchor(_ frame: NSRect) -> Bool { frame.width > 0 && frame.height > 0 }
    func showPanel() { showPanel(remainingAttempts: 20) }
    private func showPanel(remainingAttempts: Int) {
        pendingOpen?.cancel()
        pendingOpen = nil
        guard !stopped, let button = item.button, popup?.isShown != true else { return }
        // LaunchServices may deliver a reopen event before the status item has a window.
        guard Self.canAnchor(button.window?.frame ?? .zero) else {
            if remainingAttempts > 0 {
                let retry = DispatchWorkItem { [weak self] in
                    self?.showPanel(remainingAttempts: remainingAttempts - 1)
                }
                pendingOpen = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: retry)
            }
            return
        }
        // Activation brings all visible windows forward. Keep the editor and its draft
        // available for the gear without ordering it in front with the overview.
        if let window = editor?.window, window.isVisible {
            guard window.attachedSheet == nil else { return }
            window.orderOut(nil)
        }
        expanded.removeAll()
        let now = Date()
        let pop: NSPopover
        if let cached = reusable, now >= renderedAt, now.timeIntervalSince(renderedAt) < 30,
            timeKey(now) == timeKey(renderedAt)
        {
            reusable = nil
            pop = cached
            popup = pop
        } else {
            pop = NSPopover()
            pop.behavior = .transient
            pop.animates = false
            pop.delegate = self
            pop.contentViewController = QuotaPanel { [weak self] action in self?.handle(action) }
            popup = pop
            refreshPanel()
        }
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard pop.isShown, let window = pop.contentViewController?.view.window else { return }
        window.makeKey()
        button.highlight(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popup?.isShown == true else { return event }
            if event.keyCode == 53 {
                self.popup?.performClose(nil)
                return nil
            }
            if event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case ",":
                    self.handle(.settings)
                    return nil
                case "r":
                    self.handle(.refresh(event.modifierFlags.contains(.shift) ? .all : self.currentScope))
                    return nil
                case "q":
                    self.handle(.quit)
                    return nil
                default: break
                }
            }
            return event
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(dismissPanel),
            name: NSApplication.didResignActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(
            self, selector: #selector(dismissPanel),
            name: NSWindow.didResignKeyNotification, object: window)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(dismissPanel), name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil)
        workspace.addObserver(
            self, selector: #selector(frontAppChanged(_:)), name: NSWorkspace.didActivateApplicationNotification,
            object: nil)
        keepPanelVisible()
        schedule()
    }
    // A menu extra can show without ever owning the key window, so a resign event alone is insufficient.
    @objc private func frontAppChanged(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        dismissPanel()
    }
    @objc private func dismissPanel() { popup?.performClose(nil) }
    func popoverWillClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popup else { return }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        item.button?.highlight(false)
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didResignActiveNotification, object: NSApp)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.removeObserver(self, name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        workspace.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }
    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === popup {
            if !stopped && !sleeping && expanded.isEmpty && working == nil && notice == nil
                && Date().timeIntervalSince(renderedAt) < 30
            {
                reusable = popup
            }
            popup = nil
            expanded.removeAll()
            schedule()
        }
    }
    private func refreshPanel() {
        reusable = nil
        guard let popup, let panel = popup.contentViewController as? QuotaPanel else { return }
        renderedAt = Date()
        panel.display(
            prefs, data, expanded: expanded, working: working, message: saveFailed ? "本机存储失败，请检查权限" : notice,
            emailsHidden: emailsHidden, now: renderedAt)
        if popup.contentSize != panel.preferredContentSize { popup.contentSize = panel.preferredContentSize }
        if popup.isShown { keepPanelVisible() }
    }
    // With offset displays AppKit can place a reopened popover in the gap between screens.
    // Leave normal menu anchoring intact and repair only an out-of-bounds window.
    private func keepPanelVisible() {
        guard let pop = popup, pop.isShown, let window = pop.contentViewController?.view.window else { return }
        let rect = window.frame
        let screens = NSScreen.screens
        if !screens.contains(where: { $0.frame.contains(rect) }) {
            let anchor = item.button?.window?.frame ?? .zero
            let screen =
                screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }
                ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? screens.first
            guard let screen else { return }
            let visible = screen.visibleFrame.insetBy(dx: 6, dy: 3)
            let x = screen.frame.intersects(anchor) ? anchor.midX - rect.width / 2 : visible.maxX - rect.width
            let top = min(visible.maxY, screen.frame.maxY - NSStatusBar.system.thickness - 4)
            window.setFrameOrigin(
                NSPoint(
                    x: max(visible.minX, min(visible.maxX - rect.width, x)),
                    y: max(visible.minY, top - rect.height)))
        }
    }
    private func contextMenu() {
        guard let button = item.button else { return }
        popup?.performClose(nil)
        let menu = NSMenu()
        let rows: [(String, Selector, String)] = [
            ("额度概览", #selector(openOverview), ""),
            (prefs.server == nil ? "全部刷新" : "同步读数", #selector(refreshAll), "r"),
            ("设置", #selector(settings), ","), ("退出 QuotaPace", #selector(quit), "q"),
        ]
        for (index, r) in rows.enumerated() {
            if index == 3 { menu.addItem(.separator()) }
            let option = menu.addItem(withTitle: r.0, action: r.1, keyEquivalent: r.2)
            option.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }
    @objc private func openOverview() { showPanel() }
    @objc private func refreshAll() { request(.all) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc func settings() {
        pendingOpen?.cancel()
        pendingOpen = nil
        popup?.performClose(nil)
        if editor == nil {
            let w = SettingsWindow(
                prefs: prefs, snapshot: data, apply: { [weak self] in self?.configure($0) },
                discover: { [weak self] in self?.request(.discover) },
                connect: { [weak self] address, token in try await self?.connect(address: address, token: token) },
                disconnect: { [weak self] in try self?.disconnect() },
                manage: { [serverClient, serverKeys] link, change in
                    try await serverClient.settings(link, keys: serverKeys, change: change)
                })
            w.window?.delegate = self
            editor = w
        }
        editor?.update(prefs, data, busy: working != nil)
        NSApp.activate(ignoringOtherApps: true)
        editor?.showWindow(nil)
        editor?.window?.makeKeyAndOrderFront(nil)
        schedule()
    }
    func windowWillClose(_ note: Notification) {
        if note.object as? NSWindow === editor?.window {
            editor?.cancelPairing()
            editor = nil
            schedule()
        }
    }
    func handle(_ action: Action) {
        switch action {
        case .toggle(let row):
            if expanded.contains(row) {
                expanded.removeAll { $0 == row || $0.parent == row }
            } else {
                expanded.append(row)
            }
            refreshPanel()
            schedule()
        case .toggleEmails:
            emailsHidden.toggle()
            refreshPanel()
        case .refresh(let scope): request(scope)
        case .settings: settings()
        case .quit: quit()
        }
    }
    func connect(address: String, token: String) async throws {
        let pairing = try await serverClient.pair(address: address, token: token)
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        guard serverKeys.save(pairing.link.keyID, pairing.token) else {
            throw ReadError("无法保存设备凭据，请检查 ~/.config/quotapace 后重试。")
        }
        do {
            try switchServer(to: pairing.link)
        } catch {
            if prefs.server != pairing.link { _ = serverKeys.save(pairing.link.keyID, "") }
            throw error
        }
    }
    func disconnect() throws {
        guard prefs.server != nil else { return }
        try switchServer(to: nil)
    }
    private func switchServer(to link: ServerLink?) throws {
        let old = prefs.server
        var change = prefs
        change.server = link
        // Serialize with any outstanding local cache writes before publishing a new mode.
        if persistent {
            do { try writes.sync { try Storage.save(change, "preferences") } }
            catch { throw ReadError("无法保存来源设置，请检查本机存储权限。") }
        }
        revision += 1
        worker?.cancel()
        pending = RefreshQueue()
        expanded.removeAll()
        notice = nil
        clearAt = nil
        if old == nil { localSnapshot = data }
        prefs = change
        data = link == nil ? localSnapshot ?? Snapshot() : Snapshot()
        if link == nil { localSnapshot = nil }
        paint()
        refreshPanel()
        scheduleSync()
        editor?.update(prefs, data, busy: false)
        if persistent || link != nil { request(.discover) } else { schedule() }
        if let old, !serverKeys.save(old.keyID, "") {
            throw ReadError("已切换来源，但无法移除旧设备凭据。请在服务器撤销旧设备授权。")
        }
    }
    func configure(_ new: Preferences) {
        guard new.server == prefs.server else { return }
        let prev = prefs
        let changedSources = prev.sources != new.sources
        let changedSelection = Set(prev.selected) != Set(new.selected)
        for s in prev.sources {
            guard let current = new.sources.first(where: { $0.id == s.id }) else {
                data.purge(s.id)
                continue
            }
            if current.url != s.url || current.prefix != s.prefix || current.owner != s.owner
                || current.fullCaps != s.fullCaps || current.hasKey != s.hasKey
            {
                data.purge(s.id)
            }
        }
        if changedSources || changedSelection { expanded.removeAll() }
        prefs = new
        if changedSelection { scheduleSync() }
        // Stop pending upstream work when the new policy is more restrictive. Keep queued manual actions.
        let restricted = new.staleMinutes > prev.staleMinutes
        if changedSources || changedSelection || (working == .sync && restricted) {
            revision += 1
            worker?.cancel()
            if changedSources || changedSelection { pending = RefreshQueue() }
        }
        persist(includePreferences: true)
        paint()
        refreshPanel()
        editor?.update(new, data, busy: working != nil)
        if persistent && (changedSources || changedSelection) { request(.discover) } else { schedule() }
    }
    private func persist(includePreferences: Bool = false) {
        guard persistent, includePreferences || prefs.server == nil else { return }
        let snapshot = prefs.server == nil ? data : nil
        let config = prefs
        writes.async { [weak self] in
            do {
                if let snapshot { try Storage.save(snapshot, "snapshot") }
                if includePreferences { try Storage.save(config, "preferences") }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.saveFailed = true
                    self?.refreshPanel()
                }
            }
        }
    }
    func request(_ requested: Scope) {
        guard !stopped else { return }
        let scope: Scope = prefs.server != nil && requested.manual ? .all : requested
        if let working, working.covers(scope), worker?.isCancelled != true {
            schedule()
            return
        }
        pending.enqueue(scope)
        drain()
    }
    private func drain() {
        guard working == nil, !stopped, !sleeping, let scope = pending.take() else {
            schedule()
            return
        }
        working = scope
        pass += 1
        notice = nil
        clearAt = nil
        let token = revision
        let id = pass
        let config = prefs
        let prior = data
        let service = self.service
        let client = serverClient, keys = serverKeys
        refreshPanel()
        editor?.update(config, prior, busy: true)
        schedule()
        worker = Task.detached(priority: scope.manual ? .userInitiated : .utility) { [weak self] in
            if let link = config.server {
                let result = await client.collect(link, keys: keys, previous: prior)
                await self?.finished(result, token: token, scope: scope)
                return
            }
            let result = await service.collect(config, previous: prior, scope: scope) { [weak self] snap in
                if scope.manual || prior.groups.isEmpty {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.revision == token, self.pass == id, self.working != nil, !self.stopped
                        else { return }
                        self.data = snap
                        self.paint()
                        self.refreshPanel()
                    }
                }
            }
            await self?.finished(result, token: token, scope: scope)
        }
    }
    private func finished(_ result: Outcome, token: Int, scope: Scope) {
        guard !stopped else { return }
        worker = nil
        working = nil
        if token == revision {
            data = result.snapshot
            persist()
            paint()
            if scope.manual {
                notice = result.message
                clearAt = Date() + 6
            }
        }
        refreshPanel()
        editor?.update(prefs, data, busy: false)
        drain()
    }
}
