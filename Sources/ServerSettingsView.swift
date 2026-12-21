import AppKit

// The window owns this view only for the lifetime of the current connection.
// A snapshot refresh must not replace a field being edited or cancel a pending save.
final class ServerSettingsView: NSView {
    typealias Request = (ServerLink, Data?) async throws -> SharedSettings
    override var isFlipped: Bool { true }
    private let link: ServerLink, request: Request
    private let scroll = OverlayScroll(), list = Surface()
    private let status = NSTextField(labelWithString: "")
    private weak var tabs: NSSegmentedControl?
    private var page = 0, state: SharedSettings?
    private var observations = [String: String]()
    private var observationFields = [String: NSTextField]()
    private var task: Task<Void, Never>?
    private weak var secret: NSSecureTextField?
    private let width: CGFloat = 546
    private let muted = NSColor.secondaryLabelColor

    init(_ link: ServerLink, tabs: NSSegmentedControl, request: @escaping Request) {
        self.link = link
        self.request = request
        self.tabs = tabs
        super.init(frame: NSRect(x: 18, y: 61, width: 546, height: 541))
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 511)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        list.frame = scroll.bounds
        scroll.documentView = list
        addSubview(scroll)
        status.frame = NSRect(x: 0, y: 517, width: width, height: 22)
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.lineBreakMode = .byTruncatingTail
        addSubview(status)
    }
    required init?(coder: NSCoder) { fatalError() }
    func cancel() {
        task?.cancel()
        task = nil
        secret?.stringValue = ""
        tabs?.isEnabled = true
        state = nil
        list.subviews = []
    }
    func show(_ index: Int) {
        page = index
        if state == nil { load() } else { render() }
    }
    func updateMeasurements(_ snapshot: Snapshot) {
        for provider in providers {
            let group = snapshot.group("local|" + (provider == "gemini" ? "agy-cli" : provider))
            let stamp = group.measurementAge
            observations[provider] = stamp
            observationFields[provider]?.stringValue = stamp
        }
    }
    private func clear() {
        secret?.stringValue = ""
        observationFields.removeAll()
        list.subviews = []
        list.frame.size.height = scroll.bounds.height
        scroll.contentView.scroll(to: .zero)
        notify("")
    }
    private func notify(_ message: String, error: Bool = false) {
        status.stringValue = message
        status.toolTip = message
        status.textColor = error ? .systemRed : muted
    }
    private func showLoading() {
        clear()
        let label = list.text("正在读取服务器设置…", 2, 0, width - 4, 14, .medium, muted, .center)
        label.frame.origin.y = (bounds.height - label.frame.height) / 2
    }
    private func load() {
        guard task == nil else { return }
        showLoading()
        submit(nil, message: "")
    }
    private func failure(_ error: Error) {
        state = nil
        clear()
        list.text(error.localizedDescription, 0, 46, width, 14, .medium, muted, .center)
        list.button(200, 84, 146, "重新载入", "arrow.clockwise", blue: true) { [weak self] in self?.load() }
    }
    private func enabled(_ view: NSView) -> [NSControl] {
        if let c = view as? NSControl { return c.isEnabled ? [c] : [] }
        return view.subviews.flatMap(enabled)
    }
    private func submit(_ data: Data?, message: String = "已保存到服务器", test: Bool = false, reveal: String? = nil) {
        guard task == nil else { return }
        let controls = enabled(list)
        for c in controls { c.isEnabled = false }
        tabs?.isEnabled = false
        if data != nil { notify(test ? "正在检测…" : "正在保存…") }
        let request = self.request, link = self.link
        task = Task { @MainActor [weak self] in
            defer {
                if !Task.isCancelled {
                    for c in controls { c.isEnabled = true }
                    self?.tabs?.isEnabled = true
                    self?.task = nil
                }
            }
            do {
                let next = try await request(link, data)
                guard let self, !Task.isCancelled else { return }
                self.state = next
                if !test { self.render(reveal: reveal) }
                self.notify(message)
            } catch {
                guard let self, !Task.isCancelled else { return }
                switch error as? SettingsFailure {
                case .conflict:
                    self.state = nil
                    self.showLoading()
                    do {
                        let latest = try await request(link, nil)
                        guard !Task.isCancelled else { return }
                        self.state = latest
                        self.render()
                        self.notify("服务器设置已更新，已重新载入。请检查后再编辑。", error: true)
                    } catch { if !Task.isCancelled { self.failure(error) } }
                case .expired, .readOnly, .unsupported: self.failure(error)
                default:
                    if data == nil { self.failure(error) }
                    else { self.notify(error.localizedDescription, error: true) }
                }
            }
        }
    }
    private func render(editing: SharedSettings.GeminiAccount? = nil, reveal: String? = nil) {
        let offset = scroll.contentView.bounds.minY
        clear()
        guard let state else { return }
        switch page {
        case 0:
            let row = sources(state, editing: editing?.id, reveal: reveal)
            if state.geminiAccounts != nil {
                let limit = max(0, list.frame.height - scroll.contentSize.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: min(offset, limit)))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            if let editing, let row {
                // Don't let another source write replace an unfinished inline draft.
                for c in enabled(list) where c is NSButton || c is NSSwitch { c.isEnabled = false }
                editGemini(row, editing)
            }
            if let row { row.scrollToVisible(row.bounds) }
        case 1: refreshPolicy(state)
        default: break
        }
    }
    private func card(_ y: CGFloat, _ height: CGFloat) -> Surface {
        let box = Surface(frame: NSRect(x: 0, y: y, width: width, height: height))
        box.corner = 12
        box.border = .separatorColor
        list.addSubview(box)
        list.frame.size.height = max(list.frame.height, y + height + 4)
        return box
    }
    private func field(_ parent: NSView, _ y: CGFloat, _ label: String, _ value: String,
                       hint: String = "", secure: Bool = false) -> NSTextField {
        parent.text(label, 14, y + 16, 165, 13, .medium)
        let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
        field.frame = NSRect(x: 196, y: y + 9, width: 336, height: 30)
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.alignment = .right
        field.font = .systemFont(ofSize: 14)
        field.stringValue = value
        field.placeholderString = hint
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(label)
        parent.addSubview(field)
        return field
    }
    private func heading(_ title: String) { list.text(title, 0, 11, 310, 15, .semibold) }
    private func saveBar(_ y: CGFloat, in row: NSView? = nil, save: @escaping () -> Void) {
        let parent = row ?? list, inset: CGFloat = row == nil ? 0 : 14
        let hint = row == nil ? "保存后对所有已连接设备生效" : "上限留空按 100% 计算，保存后对所有设备生效"
        parent.text(hint, inset, y + 7, 355, 12, .regular, muted)
        parent.button(408 - inset, y, 62, "取消", h: 30) { [weak self] in self?.render() }.keyEquivalent = "\u{1b}"
        let button = CommitButton(frame: NSRect(x: 477 - inset, y: y, width: 69, height: 32), save: save)
        parent.addSubview(button)
        if row == nil { list.frame.size.height = max(list.frame.height, y + 40) }
    }
    private func sources(_ state: SharedSettings, editing: String?, reveal: String?) -> Surface? {
        heading("Magpie 来源")
        list.button(337, 6, 92, "重新载入", "arrow.clockwise", blue: true) { [weak self] in self?.load() }
        list.button(435, 6, 111, "添加来源", "plus", blue: true) { [weak self] in
            self?.edit(.init(id: "", name: "", url: "", prefix: "", enabled: true,
                             providers: ["claude", "codex"], hasKey: false))
        }.isEnabled = state.sources.count < 8
        var y: CGFloat = 46
        for source in state.sources {
            let box = card(y, 106)
            box.text(source.name, 14, 13, 365, 15, .semibold)
            let address = source.id == "local" ? "服务器本机" : source.url
            box.text(address + (source.prefix.isEmpty ? "" : " / " + source.prefix), 14, 36, 374, 12, .regular, muted)
            box.button(437, 14, 48, "编辑", nil, "编辑 " + source.name, blue: true) { [weak self] in self?.edit(source) }
            box.addSubview(SwitchView(493, 17, source.name, source.enabled) { [weak self] enabled in
                var draft = source
                draft.enabled = enabled
                self?.saveSource(draft)
            })
            for (index, provider) in source.providers.prefix(3).enumerated() {
                chip(box, provider, CGFloat(index) * 124 + 14, 62)
            }
            box.button(418, 63, 116, "检测连接", "arrow.clockwise", "检测 " + source.name, blue: true, size: 12) {
                [weak self] in self?.saveSource(source, test: true)
            }
            y += 117
        }
        list.text("独立采集", 0, y + 4, 230, 12, .medium, muted)
        y += 30
        let accounts = state.geminiAccounts
        let inset: CGFloat = accounts == nil ? 17 : 10
        let cli = card(y, 42 + 2 * inset)
        var focusedRow: Surface?
        cli.logo("gemini", 14, inset + 9, 22)
        cli.text("Gemini CLI", 48, inset, 230, 15, .semibold)
        let summary = accounts.map { $0.isEmpty ? " · 暂未发现账号" : " · 已开启 \($0.filter(\.enabled).count)/\($0.count) 个账号" }
        cli.text("服务器本机" + (summary ?? ""), 48, inset + 23, 340, 12, .regular, muted)
        cli.addSubview(SwitchView(493, inset + 8, "Gemini CLI", state.geminiEnabled) { [weak self] enabled in
            self?.save(["action": "gemini", "enabled": enabled])
        })
        if let accounts {
            for account in accounts {
                let open = account.id == editing
                let row = Surface(frame: NSRect(x: 0, y: cli.frame.height, width: width, height: open ? 208 : 54))
                cli.frame.size.height += row.frame.height
                cli.addSubview(row)
                row.line(0, 14)
                let title = row.text(account.name, 14, 7, 260, 14, .medium)
                title.lineBreakMode = .byTruncatingMiddle
                row.text(account.stateLabel, 282, 8, 146, 12, .medium,
                         account.state == "changed" ? .systemOrange : muted, .right)
                if open || account.id == reveal { focusedRow = row }
                if !open { geminiRow(row, account) }
            }
        } else if state.geminiCaps != nil {
            cli.button(408, 22, 62, "上限", nil, "Gemini 上限", blue: true, h: 28, size: 12) {
                [weak self] in
                guard let self, let current = self.state else { return }
                self.editGeminiCaps(current)
            }
        }
        y += cli.frame.height + 16
        list.text("共享设置", 0, y, 230, 12, .medium, muted)
        let info = card(y + 25, 86)
        info.text("保存到", 14, 13, 94)
        info.text(link.address, 110, 14, 422, 12, .regular, muted, .right)
        info.line(43, 14)
        info.text("生效范围", 14, 57, 98)
        info.text("所有已连接设备", 114, 57, 418, 12, .regular, muted, .right)
        return focusedRow
    }
    private let plans = [("unknown", "未知"), ("pro", "Pro"), ("ultra", "Ultra"),
                         ("ultra-5x", "Ultra 5×"), ("ultra-20x", "Ultra 20×")]
    private func geminiRow(_ row: Surface, _ account: SharedSettings.GeminiAccount) {
        let plan = plans.first { $0.0 == account.plan }?.1 ?? "未知"
        let short = capText(account.caps.short ?? 100), weekly = capText(account.caps.weekly ?? 100)
        row.text("\(plan) · 5 小时上限 \(short)% · 每周上限 \(weekly)%", 14, 29, 414, 12, .regular, muted)
        row.button(437, 14, 48, "编辑", nil, "编辑 " + account.name, blue: true) { [weak self] in
            self?.render(editing: account)
        }
        row.addSubview(SwitchView(493, 14, account.name, account.enabled) { [weak self] enabled in
            var draft = account
            draft.enabled = enabled
            self?.save(draft.change)
        })
    }
    private func editGemini(_ row: Surface, _ account: SharedSettings.GeminiAccount) {
        let toggle = NSSwitch(frame: NSRect(x: 493, y: 8, width: 40, height: 25))
        toggle.setAccessibilityLabel(account.name)
        toggle.state = account.enabled ? .on : .off
        row.addSubview(toggle)
        row.text("套餐", 14, 50, 165, 13, .medium)
        let plan = NSPopUpButton(frame: NSRect(x: 194, y: 42, width: 340, height: 30), pullsDown: false)
        plan.setAccessibilityLabel("套餐")
        for (key, label) in plans {
            plan.addItem(withTitle: label)
            plan.lastItem?.representedObject = key
            if key == account.plan { plan.selectItem(withTitle: label) }
        }
        row.addSubview(plan)
        let short = field(row, 74, "5 小时上限（%）", capText(account.caps.short), hint: "100")
        let weekly = field(row, 114, "每周上限（%）", capText(account.caps.weekly), hint: "100")
        saveBar(165, in: row) { [weak self] in
            guard let self, let selected = plan.selectedItem?.representedObject as? String else { return }
            do {
                var draft = account
                draft.enabled = toggle.state == .on
                draft.plan = selected
                draft.caps = try .init(shortText: short.stringValue, weeklyText: weekly.stringValue)
                self.save(draft.change)
            } catch { self.notify(error.localizedDescription, error: true) }
        }
    }
    private func capText(_ value: Double?) -> String {
        guard let value else { return "" }
        let hundredths = Int((value * 100).rounded())
        if hundredths % 100 == 0 { return String(hundredths / 100) }
        let fraction = hundredths % 100
        return "\(hundredths / 100).\(fraction % 10 == 0 ? String(fraction / 10) : String(format: "%02d", fraction))"
    }
    private func editGeminiCaps(_ state: SharedSettings) {
        guard let caps = state.geminiCaps else { return }
        clear()
        heading("Gemini 上限")
        let box = card(46, 104)
        let short = field(box, 0, "5 小时额度（%）", capText(caps.short), hint: "100")
        let weekly = field(box, 50, "每周额度（%）", capText(caps.weekly), hint: "100")
        box.line(50, 14)
        saveBar(162) { [weak self] in
            guard let self else { return }
            do {
                let data = try state.geminiCapsChange(
                    short: short.stringValue, weekly: weekly.stringValue)
                self.submit(data, message: "已保存到服务器")
            } catch { self.notify(error.localizedDescription, error: true) }
        }
        window?.makeFirstResponder(short)
    }
    private func chip(_ box: NSView, _ provider: String, _ x: CGFloat, _ y: CGFloat) {
        box.pillBack(x, y, 102, 31)
        box.logo(provider, x + 9, y + 7, 17)
        box.text(provider == "codex" ? "Codex" : brand(provider), x + 33, y + 8,
                 provider == "opencode-go" ? 77 : 65, 12, .medium)
    }
    private func saveSource(_ draft: SharedSettings.Gateway, key: String = "", erase: Bool = false, test: Bool = false) {
        guard let state else { return }
        do {
            let change = try state.edit(draft, key: key, clearKey: erase, test: test)
            submit(change, message: test ? "连接正常 · " + draft.name : "已保存到服务器", test: test)
        } catch { notify(error.localizedDescription, error: true) }
    }
    private func edit(_ source: SharedSettings.Gateway) {
        clear()
        heading(source.id.isEmpty ? "添加来源" : "编辑来源")
        if !source.id.isEmpty && source.id != "local" {
            let remove = list.button(432, 7, 114, "移除来源") {}
            remove.contentTintColor = .systemRed
            remove.tapped = { [weak self, weak remove] in
                guard let self, let remove, let state = self.state else { return }
                if remove.title != "确认移除" {
                    remove.title = "确认移除"
                    self.notify("将从所有设备移除此来源。", error: true)
                    return
                }
                do {
                    let change = try JSONEncoder().encode(["revision": state.revision, "action": "remove", "id": source.id])
                    self.submit(change, message: "已移除来源")
                } catch { self.notify("无法移除来源。", error: true) }
            }
        }
        let fields = card(46, 200)
        let name = field(fields, 0, "显示名称", source.name)
        let url = field(fields, 50, "网关地址", source.url, hint: "https://")
        url.isEnabled = source.id != "local"
        let key = field(fields, 100, "网关密钥", "", hint: source.hasKey ? "已配置，留空保留" : "可选", secure: true)
        secret = key as? NSSecureTextField
        let prefix = field(fields, 150, "转发前缀", source.prefix, hint: "可选")
        for y: CGFloat in [50, 100, 150] { fields.line(y, 14) }
        let clear = NSButton(checkboxWithTitle: "清除原密钥", target: nil, action: nil)
        clear.frame = NSRect(x: 422, y: 259, width: 124, height: 25)
        clear.isHidden = !source.hasKey
        list.addSubview(clear)
        list.text("供应商", 0, 266, 203, 12, .medium, muted)
        let choices = ["claude", "codex", "opencode-go"].enumerated().map { i, id -> NSButton in
            let x = CGFloat(i) * 145
            let label = id == "claude" ? "Claude" : (id == "codex" ? "Codex" : "OpenCode Go")
            let choice = NSButton(checkboxWithTitle: label, target: nil, action: nil)
            choice.state = source.providers.contains(id) ? .on : .off
            list.pillBack(x, 293, 132, 34)
            list.logo(id, x + 10, 301, 17)
            choice.frame = NSRect(x: x + 33, y: 299, width: 100, height: 22)
            list.addSubview(choice)
            return choice
        }
        let send: (Bool) -> Void = { [weak self] test in
            func text(_ value: NSTextField) -> String { value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
            var draft = source
            draft.name = text(name)
            draft.url = text(url)
            draft.prefix = text(prefix)
            draft.providers = zip(["claude", "codex", "opencode-go"], choices).compactMap {
                $1.state == .on ? $0 : nil
            }
            self?.saveSource(draft, key: text(key), erase: clear.state == .on, test: test)
        }
        list.button(0, 343, 113, "检测连接", "arrow.clockwise", blue: true) { send(true) }
        saveBar(389) { send(false) }
        window?.makeFirstResponder(name)
    }
    private let providers = ["claude", "codex", "gemini", "opencode-go"]
    private func refreshPolicy(_ state: SharedSettings) {
        heading("刷新条件")
        let stale = RefreshThreshold(card(46, 58), value: state.refresh.staleMinutes)
        list.text("最近读数", 0, 134, 190, 12, .medium, muted)
        let readings = card(158, 152)
        for (index, provider) in providers.enumerated() {
            let y = CGFloat(index) * 38
            if index > 0 { readings.line(y, 14) }
            readings.logo(provider, 14, y + 10, 18)
            readings.text(provider == "codex" ? "Codex" : brand(provider), 42, y + 11, 129, 13, .medium)
            observationFields[provider] = readings.text(observations[provider] ?? "—", 177, y + 11,
                                                       355, 12, .regular, muted, .right, true)
        }
        saveBar(330) { [weak self] in
            guard let value = stale.minutes else {
                self?.notify(RefreshThreshold.invalid, error: true)
                return
            }
            self?.save(["action": "refresh", "refresh": ["staleMinutes": value]])
        }
    }
    private func save(_ values: JSON) {
        guard let state else { return }
        var change = values
        change["revision"] = state.revision
        do { submit(try JSONSerialization.data(withJSONObject: change), reveal: values["id"] as? String) }
        catch { notify("请检查服务器设置。", error: true) }
    }
}

private extension SharedSettings.GeminiAccount {
    var stateLabel: String {
        switch state {
        case "ready": return "就绪"
        case "pending": return "等待采集"
        case "missing": return "未找到配置"
        case "empty": return "配置为空"
        case "unsafe": return "配置不安全"
        case "auth": return "需要登录"
        case "unavailable": return "暂不可用"
        case "duplicate": return "账号重复"
        case "changed": return "账号已变化，请重新开启"
        case "disabled": return "已关闭"
        default: return "状态未知"
        }
    }
}

private final class SwitchView: NSSwitch {
    private let change: (Bool) -> Void
    init(_ x: CGFloat, _ y: CGFloat, _ label: String, _ on: Bool, change: @escaping (Bool) -> Void) {
        self.change = change
        super.init(frame: NSRect(x: x, y: y, width: 40, height: 25))
        setAccessibilityLabel(label)
        state = on ? .on : .off
        target = self
        action = #selector(toggle)
    }
    @objc private func toggle() {
        let enabled = state == .on
        // Reflect the server's acknowledged state, including on a failed write.
        state = enabled ? .off : .on
        change(enabled)
    }
    required init?(coder: NSCoder) { fatalError() }
}
