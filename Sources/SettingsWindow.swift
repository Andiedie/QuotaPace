import AppKit
import ServiceManagement

// The Login Items pane is the source of truth, including changes made outside this app.
struct LoginItem {
    let status: () -> SMAppService.Status
    let set: (Bool) throws -> Void
    let openSettings: () -> Void
    static let system = LoginItem(
        status: {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return .notFound }
            return SMAppService.mainApp.status
        },
        set: { enabled in
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        }, openSettings: { SMAppService.openSystemSettingsLoginItems() })
}

final class OverlayScroll: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }
}
final class Toggle: NSButton {
    var change: ((Bool) -> Void)?
    init(
        _ parent: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ caption: String, _ on: Bool,
        change: @escaping (Bool) -> Void
    ) {
        super.init(frame: NSRect(x: x, y: y, width: w, height: 22))
        setButtonType(.switch)
        self.change = change
        title = caption
        state = on ? .on : .off
        target = self
        action = #selector(tapped)
        parent.addSubview(self)
    }
    @objc func tapped() { change?(state == .on) }
    required init?(coder: NSCoder) { fatalError() }
}
private final class Grip: NSView {
    var finish: ((Int) -> Void)?
    private var start: CGFloat = 0
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func draw(_ dirtyRect: NSRect) {
        for x in [6, 11] {
            for y in [8, 13, 18] { pill(NSRect(x: x, y: y, width: 2, height: 2), .secondaryLabelColor) }
        }
    }
    override func mouseDown(with e: NSEvent) {
        start = e.locationInWindow.y
        NSCursor.closedHand.push()
    }
    override func mouseDragged(with e: NSEvent) {
        let dy = start - e.locationInWindow.y
        if let row = superview { row.setFrameOrigin(NSPoint(x: 0, y: CGFloat(row.tag) * 50 + dy)) }
    }
    override func mouseUp(with e: NSEvent) {
        NSCursor.pop()
        finish?(Int(((start - e.locationInWindow.y) / 50).rounded()))
    }
}
private final class RankRow: NSView {
    override var isFlipped: Bool { true }
    var index = 0
    override var tag: Int { index }
}
// The menu bar app has no File menu to handle the standard window shortcut.
private final class PreferencesWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w", attachedSheet == nil {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class SettingsWindow: NSWindowController {
    private var prefs: Preferences, snapshot: Snapshot
    private let apply: (Preferences) -> Void, discover: () -> Void
    private let manage: ServerSettingsView.Request
    private var shared: ServerSettingsView?
    private let serverTabs = NSSegmentedControl(
        labels: ["来源", "自动刷新", "本机"], trackingMode: .selectOne, target: nil, action: nil)
    private let tabs = NSSegmentedControl(
        labels: ["菜单栏", "来源", "自动刷新"], trackingMode: .selectOne, target: nil, action: nil)
    private var scroll = OverlayScroll(), offsets = [Int: CGFloat](), page = 0
    private var observations = [String: NSTextField]()
    private var searching = false
    private let login: LoginItem
    private let connect: @MainActor (String, String) async throws -> Void
    private let disconnect: @MainActor () throws -> Void
    private var pairingTask: Task<Void, Never>?
    private weak var sharedTokenField: NSSecureTextField?
    private weak var submitPairing: TapButton?
    private weak var loginToggle: Toggle?
    private weak var loginApproval: TapButton?
    private let width: CGFloat = 506, height: CGFloat = 468
    init(
        prefs: Preferences, snapshot: Snapshot, apply: @escaping (Preferences) -> Void,
        discover: @escaping () -> Void, login: LoginItem = .system,
        connect: @escaping @MainActor (String, String) async throws -> Void = { _, _ in throw CancellationError() },
        disconnect: @escaping @MainActor () throws -> Void = { throw CancellationError() },
        manage: @escaping ServerSettingsView.Request = { _, _ in throw SettingsFailure.readOnly }
    ) {
        self.prefs = prefs
        self.snapshot = snapshot
        self.apply = apply
        self.discover = discover
        self.login = login
        self.manage = manage
        self.connect = connect
        self.disconnect = disconnect
        let w = PreferencesWindow(
            contentRect: NSRect(x: 0, y: 0, width: 506, height: 468),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.title = "QuotaPace 设置"
        w.center()
        for control in [tabs, serverTabs] {
            control.segmentStyle = .rounded
            control.segmentDistribution = .fillEqually
            control.target = self
            control.action = #selector(switchTab)
        }
        render(0)
        NotificationCenter.default.addObserver(
            self, selector: #selector(readLoginStatus),
            name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    @objc private func readLoginStatus() {
        guard let loginToggle else { return }
        let status = login.status()
        loginToggle.state = status == .enabled ? .on : .off
        loginApproval?.isHidden = status != .requiresApproval
    }
    private func changeLogin(_ enabled: Bool) {
        defer { readLoginStatus() }
        do {
            if enabled && login.status() == .requiresApproval {
                login.openSettings()
                return
            }
            try login.set(enabled)
            if login.status() == .requiresApproval { login.openSettings() }
        } catch {
            if login.status() == .requiresApproval {
                login.openSettings()
                return
            }
            guard let window, window.isVisible else { return }
            let alert = NSAlert()
            alert.messageText = "无法更改开机启动"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "好的")
            alert.addButton(withTitle: "打开登录项")
            alert.beginSheetModal(for: window) { [weak self] result in
                if result == .alertSecondButtonReturn { self?.login.openSettings() }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func switchTab() {
        render(prefs.server == nil ? tabs.selectedSegment : serverTabs.selectedSegment)
    }
    func update(_ prefs: Preferences, _ snap: Snapshot, busy: Bool) {
        let changed = prefs.server != self.prefs.server
        if changed {
            shared?.cancel()
            shared = nil
            offsets = [:]
            page = 0
        }
        let keepDraft = !changed && prefs.server == nil && page == 2 && prefs.selected == self.prefs.selected
            && prefs.staleMinutes == self.prefs.staleMinutes && prefs.sources == self.prefs.sources
        self.prefs = prefs
        snapshot = snap
        shared?.updateMeasurements(snap)
        searching = busy
        if keepDraft {
            for (key, label) in observations { label.stringValue = snap.group(key).measurementAge }
            return
        }
        if sharedTokenField == nil && window?.attachedSheet == nil && (changed || prefs.server == nil || page == 2) {
            render(page)
        }
    }
    private func change(_ adjust: (inout Preferences) -> Void) {
        adjust(&prefs)
        apply(prefs)
        render(page)
    }
    func cancelPairing() {
        shared?.cancel()
        shared = nil
        pairingTask?.cancel()
        pairingTask = nil
        sharedTokenField?.stringValue = ""
        sharedTokenField = nil
    }
    private func pairingForm() {
        window?.setContentSize(NSSize(width: width, height: height))
        let root = Surface(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.bg = Palette.paper
        window?.contentView = root
        root.brandMark()
        root.text("连接服务器", 310, 17, 170, 14, .semibold, .labelColor, .right)
        root.text("连接后，这台 Mac 将从服务器读取额度。", 26, 64, 454, 13)
        root.text("服务器 HTTPS 地址", 26, 112, 450, 13, .medium)
        let address = NSTextField(string: "")
        address.placeholderString = "https://"
        address.setAccessibilityLabel("服务器 HTTPS 地址")
        address.frame = NSRect(x: 26, y: 138, width: 454, height: 26)
        address.cell?.isScrollable = true
        root.addSubview(address)
        root.text("Token", 26, 190, 450, 13, .medium)
        let tokenField = NSSecureTextField(frame: NSRect(x: 26, y: 216, width: 454, height: 26))
        tokenField.setAccessibilityLabel("Token")
        tokenField.placeholderString = "输入服务器 Token，区分大小写"
        tokenField.cell?.isScrollable = true
        root.addSubview(tokenField)
        sharedTokenField = tokenField
        root.text("Token 仅用于本次连接，设备凭据保存在 ~/.config/quotapace。", 26, 260, 454, 12, .regular, .secondaryLabelColor)
        let status = root.text("", 26, 309, 454, 13, .regular, .systemRed)
        status.maximumNumberOfLines = 3
        status.lineBreakMode = .byWordWrapping
        status.frame.size.height = 66
        root.button(230, 413, 99, "取消") { [weak self] in
            self?.cancelPairing()
            self?.render(1)
        }.keyEquivalent = "\u{1b}"
        let submit = root.button(345, 411, 142, "连接", blue: true, h: 32) { [weak self] in
            guard let self, self.pairingTask == nil, let submit = self.submitPairing else { return }
            let host = address.stringValue, value = tokenField.stringValue
            tokenField.stringValue = ""
            submit.isEnabled = false
            address.isEnabled = false
            tokenField.isEnabled = false
            status.textColor = .secondaryLabelColor
            status.stringValue = "正在连接…"
            let connect = self.connect
            self.pairingTask = Task { @MainActor [weak self] in
                do {
                    try await connect(host, value)
                    guard !Task.isCancelled, let self else { return }
                    self.pairingTask = nil
                    self.sharedTokenField = nil
                    self.render(self.prefs.server == nil ? 1 : 0)
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.pairingTask = nil
                    submit.isEnabled = true
                    address.isEnabled = true
                    tokenField.isEnabled = true
                    status.textColor = .systemRed
                    status.stringValue = error.localizedDescription
                    self.window?.makeFirstResponder(tokenField)
                }
            }
        }
        submit.keyEquivalent = "\r"
        submitPairing = submit
        window?.makeFirstResponder(address)
    }
    private func deviceDisplay(_ parent: NSView, compact: Bool) {
        let left: CGFloat = compact ? 22 : 14
        let right = parent.bounds.width - left
        let first: CGFloat = compact ? 78 : 22
        let step: CGFloat = compact ? 30 : 44
        let themeY = compact ? first : first + step
        let togglesY = themeY + step
        let modes: [Perspective] = [.used, .remaining]
        let themes = DisplayTheme.allCases
        parent.text("额度视角", left, first - 9, 75, 13, .medium)
        parent.addSubview(Choice(NSRect(x: compact ? left + 75 : right - 144, y: first - 13, width: 144, height: 26),
                                 items: modes.map(\.label), current: modes.firstIndex(of: prefs.perspective) ?? 0,
                                 help: "额度视角") { [weak self] index in
            self?.change { $0.perspective = modes[index] }
        })
        parent.text("外观", compact ? right - 192 : left, themeY - 9, 44, 13, .medium)
        parent.addSubview(Choice(NSRect(x: right - 144, y: themeY - 13, width: 144, height: 26),
                                 items: themes.map(\.title), current: themes.firstIndex(of: prefs.theme) ?? 0,
                                 help: "外观") { [weak self] index in
            self?.change { $0.theme = themes[index] }
        })
        if !compact {
            for row in 1...4 { parent.line(CGFloat(row) * step, left) }
        }
        let y = togglesY - 11
        _ = Toggle(parent, left, y, 195, "显示额度百分比", prefs.numbers) { [weak self] on in
            self?.change { $0.numbers = on }
        }
        let preview = NSImageView(frame: NSRect(x: right - 178, y: togglesY - 14, width: 178, height: 28))
        preview.image = Tray(prefs: prefs, data: snapshot, now: Date()).image()
        parent.addSubview(preview)
        _ = Toggle(parent, left, y + step, 195, "显示账号数", prefs.showCount) { [weak self] on in
            self?.change { $0.showCount = on }
        }
        let launch = Toggle(parent, left, y + 2 * step, 195, "开机启动", false) { [weak self] on in
            self?.changeLogin(on)
        }
        launch.toolTip = "登录 Mac 时自动打开 QuotaPace"
        loginToggle = launch
        loginApproval = parent.button(right - 144, y + 2 * step - 3, 144, "在登录项中允许", blue: true) { [weak self] in
            self?.login.openSettings()
        }
        readLoginStatus()
    }
    private func about(_ root: Surface) {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "开发版"
        let build = info?["CFBundleVersion"] as? String
        let title = "版本 " + version + (build.map { "（\($0)）" } ?? "")
        let x = root.bounds.width - 82, y = root.bounds.height - 44
        root.text(title, x - 196, y + 4, 186, 12, .regular, .secondaryLabelColor, .right)
        root.button(x, y, 68, "关于", "info.circle", "关于 QuotaPace", blue: true) {
            NSApp.orderFrontStandardAboutPanel(nil)
        }
    }
    private func header(_ root: Surface, _ control: NSSegmentedControl, selected: Int) {
        root.brandMark()
        let size = NSSize(width: 298, height: 30)
        control.frame = NSRect(x: root.bounds.width - 18 - size.width, y: 11, width: size.width, height: size.height)
        control.selectedSegment = selected
        root.addSubview(control)
        root.line(52)
    }
    private func serverPage(_ index: Int, link: ServerLink) {
        page = index
        let root = Surface(frame: NSRect(x: 0, y: 0, width: 582, height: 610))
        root.bg = Palette.paper
        window?.setContentSize(root.frame.size)
        window?.contentView = root
        header(root, serverTabs, selected: index)
        if index != 2 {
            let pane = shared ?? ServerSettingsView(link, tabs: serverTabs, request: manage)
            shared = pane
            root.addSubview(pane)
            pane.updateMeasurements(snapshot)
            pane.show(index)
            return
        }
        shared?.cancel()
        shared = nil
        root.text("菜单栏与外观", 18, 72, 350, 15, .semibold)
        let display = Surface(frame: NSRect(x: 18, y: 107, width: 546, height: 322))
        display.border = .separatorColor
        display.corner = 12
        root.addSubview(display)
        deviceDisplay(display, compact: false)
        display.line(220, 14)
        display.text("菜单栏显示", 14, 230, 200, 13, .medium)
        display.text("最多 3 项", display.bounds.width - 160 - 14, 232, 160, 11.5, .regular, .secondaryLabelColor, .right)
        for (i, key) in prefs.selected.enumerated() {
            let g = snapshot.group(key)
            let x: CGFloat = i % 2 == 0 ? 14 : 276
            let y: CGFloat = 258 + CGFloat(i / 2) * 30
            let chosen = prefs.visible.contains(key)
            display.logo(g.provider, x, y + 3, 16)
            let toggle = Toggle(display, x + 22, y, 220, prefs.providerName(g.provider), chosen) { [weak self] on in
                self?.change { $0.setMenuBar(key, on) }
            }
            toggle.toolTip = chosen || prefs.visible.count < Preferences.menuBarLimit
                ? "在菜单栏图标显示 " + prefs.providerName(g.provider) : "菜单栏最多显示 3 项"
            toggle.isEnabled = chosen || prefs.visible.count < Preferences.menuBarLimit
        }
        root.text("服务器连接", 18, 445, 200, 15, .semibold)
        let server = Surface(frame: NSRect(x: 18, y: 480, width: 546, height: 80))
        server.border = .separatorColor
        server.corner = 12
        root.addSubview(server)
        server.text(link.address, 14, 18, 395, 14, .medium).lineBreakMode = .byTruncatingMiddle
        let error = snapshot.errors["local"]
        let status = snapshot.checked["local"].map { "上次同步 " + age($0) } ?? "等待读数"
        server.text(error ?? status, 14, 47, 395, 12, .regular, error == nil ? .secondaryLabelColor : .systemOrange)
        let remove = server.button(424, 25, 108, "删除服务器", h: 30) { [weak self] in
            self?.confirmRemoval(link)
        }
        remove.contentTintColor = .systemRed
        remove.hasDestructiveAction = true
        about(root)
    }
    private func confirmRemoval(_ link: ServerLink) {
        guard let window, window.attachedSheet == nil, prefs.server == link else { return }
        let alert = NSAlert()
        alert.messageText = "从这台 Mac 删除服务器？"
        alert.informativeText = "将移除 \(link.address) 的连接，恢复本机来源。服务器和其他设备不受影响。"
        let cancel = alert.addButton(withTitle: "取消")
        cancel.keyEquivalent = "\r"
        let remove = alert.addButton(withTitle: "删除")
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn, self.prefs.server == link else { return }
            do { try self.disconnect() }
            catch {
                let failure = NSAlert()
                failure.messageText = error.localizedDescription
                failure.beginSheetModal(for: window)
            }
        }
    }
    func render(_ index: Int) {
        observations.removeAll()
        window?.appearance = prefs.theme.appearance
        if let link = prefs.server { serverPage(index, link: link); return }
        window?.setContentSize(NSSize(width: width, height: height))
        if scroll.documentView != nil { offsets[page] = scroll.contentView.bounds.minY }
        page = index
        let root = Surface(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.bg = Palette.paper
        window?.contentView = root
        header(root, tabs, selected: index)
        let list = Surface(frame: NSRect(x: 0, y: 0, width: width - 36, height: 348))
        list.bg = .controlBackgroundColor
        list.corner = 12
        var y: CGFloat = 0
        switch index {
        case 1:
            root.button(12, 422, 120, "连接服务器", "link", blue: true) { [weak self] in
                self?.pairingForm()
            }
            root.text("Magpie 来源", 22, 67, 230, 15, .semibold)
            let reload = root.button(266, 57, 104, searching ? "检测中…" : "重新检测", "arrow.clockwise", blue: true) {
                [weak self] in self?.discover()
            }
            reload.isEnabled = !searching
            root.button(376, 57, 110, "添加来源…", "plus", blue: true) { [weak self] in self?.edit(nil) }
            for s in prefs.sources {
                if y > 0 { list.line(y, 12) }
                y += 12
                _ = Toggle(list, 14, y, 236, s.name, s.enabled) { [weak self] value in
                    self?.change { p in
                        if let i = p.sources.firstIndex(where: { $0.id == s.id }) { p.sources[i].enabled = value }
                    }
                }
                list.button(337, y - 2, 54, "编辑…", nil, "编辑 " + s.name, blue: true) { [weak self] in self?.edit(s)
                }
                list.button(396, y - 2, 60, "移除…", nil, "移除 " + s.name) { [weak self] in self?.remove(s) }
                y += 26
                let status =
                    s.enabled
                    ? snapshot.errors[s.id] ?? snapshot.checked[s.id].map { "上次同步 " + age($0) } ?? "等待检测" : "已暂停"
                let origin = s.prefix.isEmpty ? (s.isLocal ? "本机 Magpie" : s.url) : "转发前缀 " + s.prefix
                list.text(
                    origin + "  ·  " + status, 18, y, 434, 11.5, .regular,
                    s.enabled && snapshot.errors[s.id] != nil ? .systemOrange : .secondaryLabelColor)
                y += 24
                let picked = prefs.order.filter { $0.hasPrefix(s.id + "|") }.map { snapshot.group($0).provider }
                let ids = Set((snapshot.catalog[s.id] ?? []) + picked).sorted()
                if ids.isEmpty {
                    list.text("未发现供应商，可重新检测连接和转发前缀。", 18, y, 428, 12, .regular, .secondaryLabelColor)
                    y += 24
                }
                for (i, id) in ids.enumerated() {
                    let x: CGFloat = i % 2 == 0 ? 18 : 242
                    let k = s.id + "|" + id
                    list.logo(id, x, y + 3, 16)
                    let caption =
                        ids.filter { prefs.providerName($0) == prefs.providerName(id) }.count > 1
                        ? prefs.providerName(id) + " · " + id : prefs.providerName(id)
                    let toggle = Toggle(list, x + 21, y, 193, caption, prefs.order.contains(k)) {
                        [weak self] value in self?.change { $0.select(k, value) }
                    }
                    toggle.toolTip = s.name + " · " + id
                    toggle.isEnabled = s.enabled
                    if i % 2 == 1 || i == ids.count - 1 { y += 30 }
                }
                y += 6
            }
            if prefs.sources.isEmpty {
                list.text("添加本机或远端 Magpie 来源", 16, 34, 438, 13, .regular, .secondaryLabelColor, .center)
                y = 92
            }
        case 2:
            root.text("刷新条件", 22, 67, 250, 15, .semibold)
            let threshold = RefreshThreshold(list, value: prefs.staleMinutes)
            let status = root.text("", 18, 429, 342, 12, .medium, .systemRed)
            let save = CommitButton(frame: NSRect(x: 384, y: 13, width: 70, height: 32)) { [weak self] in
                guard let value = threshold.minutes else {
                    status.stringValue = RefreshThreshold.invalid
                    return
                }
                self?.change { $0.staleMinutes = value }
            }
            list.addSubview(save)
            y = 76
            list.text("已选供应商", 18, y, 216, 13, .semibold)
            list.text("最近读数", 295, y, 154, 12, .regular, .secondaryLabelColor, .right)
            y += 28
            for k in prefs.selected {
                let g = snapshot.group(k)
                list.line(y, 16)
                y += 10
                list.logo(g.provider, 18, y, 16)
                list.text(prefs.providerName(g.provider) + " · " + prefs.sourceName(k), 43, y, 248)
                observations[k] = list.text(g.measurementAge, 295, y, 154, 12, .regular, .secondaryLabelColor, .right)
                y += 27
            }
            y += 6
        default:
            deviceDisplay(root, compact: true)
            root.text("显示顺序", 22, 193, 250, 13, .medium)
            root.text(
                "菜单栏最多 3 项", root.bounds.width - 22 - 159, 194, 159, 11.5, .regular,
                .secondaryLabelColor, .right)
            for (i, k) in prefs.order.enumerated() {
                let g = snapshot.group(k)
                let name = prefs.providerName(g.provider)
                let alias = prefs.source(k)?.name ?? ""
                let label = name + " · " + alias
                let row = RankRow(frame: NSRect(x: 0, y: y, width: 470, height: 50))
                row.index = i
                list.addSubview(row)
                if i > 0 { row.line(0, 12) }
                let handle = Grip(frame: NSRect(x: 5, y: 12, width: 21, height: 27))
                handle.toolTip = "拖动调整顺序"
                row.addSubview(handle)
                handle.finish = { [weak self] delta in
                    self?.change { p in
                        guard let old = p.order.firstIndex(of: k) else { return }
                        p.order.remove(at: old)
                        p.order.insert(k, at: min(p.order.count, max(0, old + delta)))
                    }
                }
                row.logo(g.provider, 33, 15, 20)
                row.text(name, 64, 6, 157, 13, .medium)
                row.text(alias, 64, 25, 158, 11.5, .regular, .secondaryLabelColor)
                if g.provider == "claude" {
                    row.addSubview(
                        Choice(
                            NSRect(x: 214, y: 13, width: 82, height: 25), items: ["通用", "Fable"],
                            current: prefs.fable.contains(k) ? 1 : 0, help: "Claude 菜单栏主池"
                        ) { [weak self] i in
                            self?.change { if i == 1 { $0.fable.insert(k) } else { $0.fable.remove(k) } }
                        })
                }
                let chosen = prefs.visible.contains(k)
                let active = prefs.source(k)?.enabled == true
                let menu = Toggle(row, 300, 13, 88, "菜单栏", chosen) { [weak self] on in
                    self?.change { $0.setMenuBar(k, on) }
                }
                menu.toolTip = !active ? "来源已暂停"
                    : chosen || prefs.visible.count < Preferences.menuBarLimit
                        ? "在菜单栏图标显示 " + label : "菜单栏最多显示 3 项"
                menu.isEnabled = active && (chosen || prefs.visible.count < Preferences.menuBarLimit)
                for d in [-1, 1] {
                    let b = row.button(
                        d < 0 ? 397 : 428, 12, 28, "", d < 0 ? "chevron.up" : "chevron.down",
                        (d < 0 ? "上移 " : "下移 ") + label
                    ) { [weak self] in self?.change { $0.move(k, d) } }
                    b.isEnabled = prefs.order.indices.contains(i + d)
                }
                y += 50
            }
            if prefs.order.isEmpty {
                list.text("在「来源」中选择供应商", 18, 28, 430, 13, .regular, .secondaryLabelColor, .center)
                y = 80
            }
        }
        list.frame.size.height = y
        scroll = OverlayScroll(
            frame: NSRect(x: 18, y: index == 0 ? 219 : 98, width: 470, height: min(y, index == 0 ? 188 : 309)))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        root.addSubview(scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y - scroll.bounds.height), offsets[index] ?? 0)))
        scroll.reflectScrolledClipView(scroll.contentView)
        if index == 0 {
            about(root)
            root.button(12, 424, 167, "选择来源和供应商…", "plus", blue: true) { [weak self] in self?.render(1) }
        }
    }
    private func remove(_ s: Source) {
        let alert = NSAlert()
        alert.messageText = "移除「\(s.name)」？"
        alert.informativeText = "将清除本应用保存的来源、密钥和额度缓存。Magpie 上的账号与设置会保留。"
        alert.addButton(withTitle: "移除").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if s.hasKey && !Keys.set(s.id, "") {
            let error = NSAlert()
            error.messageText = "未能移除密钥文件，来源已保留。"
            error.runModal()
            return
        }
        snapshot.purge(s.id)
        change { $0.remove(s.id) }
    }
    private func edit(_ original: Source?) {
        var s = original ?? Source(name: "", url: "")
        let form = Surface(frame: NSRect(x: 0, y: 0, width: 398, height: 299))
        let dialog = NSAlert()
        dialog.messageText = original == nil ? "添加 Magpie 来源" : "编辑 Magpie 来源"
        dialog.informativeText = "远端使用 HTTPS。密钥保存在 ~/.config/quotapace。"
        func field(_ label: String, _ value: String, _ placeholder: String, _ y: CGFloat, secure: Bool = false)
            -> NSTextField
        {
            form.text(label, 0, y + 4, 90, 12, .medium)
            let input: NSTextField = secure ? NSSecureTextField() : NSTextField()
            input.frame = NSRect(x: 92, y: y, width: 303, height: 24)
            input.stringValue = value
            input.placeholderString = placeholder
            input.setAccessibilityLabel(label)
            input.cell?.isScrollable = true
            form.addSubview(input)
            return input
        }
        let name = field("显示名称", s.name, "例如 工作室", 0)
        let url = field("网关地址", s.url, Source.local, 35)
        let key = field("网关密钥", "", s.hasKey ? "留空保留原密钥" : "需要鉴权时填写", 70, secure: true)
        let prefix = field("转发前缀", s.prefix, "直连时留空", 105)
        let owner = field("SSH 别名", s.owner, "远端读取账号开关和上限时填写", 140)
        let raw = NSButton(checkboxWithTitle: "没有 SSH 时，按返回账号的原始额度计算", target: nil, action: nil)
        raw.state = s.fullCaps ? .on : .off
        raw.frame = NSRect(x: 0, y: 178, width: 395, height: 24)
        form.addSubview(raw)
        let clear = NSButton(checkboxWithTitle: "清除已保存的网关密钥", target: nil, action: nil)
        clear.frame = NSRect(x: 0, y: 207, width: 395, height: 24)
        clear.isHidden = !s.hasKey
        form.addSubview(clear)
        let notice = form.text("", 1, 244, 392, 12, .regular, .systemRed)
        notice.maximumNumberOfLines = 2
        notice.frame.size.height = 48
        notice.lineBreakMode = .byWordWrapping
        dialog.accessoryView = form
        dialog.addButton(withTitle: "保存并检测")
        dialog.addButton(withTitle: "取消")
        dialog.window.initialFirstResponder = name
        func value(_ t: NSTextField) -> String { t.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        while dialog.runModal() == .alertFirstButtonReturn {
            s.name = value(name)
            s.owner = value(owner)
            s.prefix = value(prefix)
            s.fullCaps = raw.state == .on
            guard !s.name.isEmpty, !prefs.sources.contains(where: { $0.id != s.id && $0.name == s.name }) else {
                notice.stringValue = "请填写未使用的来源名称。"
                continue
            }
            guard let address = Source.validate(value(url)) else {
                notice.stringValue = "请填写 HTTPS 或本机地址，移除账号、查询参数和片段。"
                continue
            }
            guard Source.validHost(s.owner), !s.prefix.contains("|"), !s.prefix.hasPrefix("/"),
                !s.prefix.hasSuffix("/")
            else {
                notice.stringValue = "请检查 SSH 别名或转发前缀。"
                continue
            }
            guard !prefs.sources.contains(where: { $0.id != s.id && $0.url == address && $0.prefix == s.prefix })
            else {
                notice.stringValue = "此地址和前缀已添加。"
                continue
            }
            let secret = value(key)
            let erase = clear.state == .on
            if original?.allowsReuse(at: address) == false && secret.isEmpty && !erase {
                notice.stringValue = "更换地址时请重新输入密钥，或勾选清除原密钥。"
                continue
            }
            s.url = address
            guard s.isLocal || !s.owner.isEmpty || s.fullCaps else {
                notice.stringValue = "请指定 SSH 别名，或确认按原始额度计算。"
                continue
            }
            if erase && !secret.isEmpty {
                notice.stringValue = "填写新密钥前请取消清除选项。"
                continue
            }
            if erase || !secret.isEmpty {
                guard Keys.set(s.id, secret) else {
                    notice.stringValue = "未能写入密钥文件，请重试。"
                    continue
                }
                s.hasKey = !secret.isEmpty
            }
            if let i = prefs.sources.firstIndex(where: { $0.id == s.id }) {
                prefs.sources[i] = s
            } else {
                prefs.sources.append(s)
            }
            apply(prefs)
            if original == s { discover() }
            render(1)
            return
        }
    }
}
