import AppKit

// Public screenshot fixture. Never read the user's snapshot for this export.
@main struct Example {
    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.appearance = NSAppearance(named: .aqua)
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let now = instant("2026-12-14T12:48:00+08:00")!
        func date(_ stamp: String) -> String { "2026-12-" + stamp + ":00+08:00" }
        var prefs = Preferences.initial(rules: ["remotes": ["demo": "Demo"]])
        prefs.perspective = .remaining
        var snap = Snapshot()
        let rows: [(String, [Int], [Int], [String])] = [
            ("pro", [24, 32], [], ["14T18:30", "15T10:00"]),
            ("max", [94, 50], [78, 12], ["15T09:20", "19T15:00"]),
            ("Google AI Pro", [66, 18], [], ["16T13:00", "20T16:40"]),
        ]
        for (i, k) in prefs.order.enumerated() {
            let source = prefs.source(k)!
            let row = rows[i]
            var g = Group(id: k, accounts: [])
            for j in 0...1 {
                let expiry = date(row.3[j])
                var window: JSON = ["name": "7 days", "used": row.1[j], "resetsAt": expiry]
                if i == 2 { window["pool"] = "Gemini" }
                var windows = [window]
                if i == 1 && j == 0 {
                    windows.append(["name": "5 hours", "used": 26, "resetsAt": date("14T16:05")])
                }
                if i == 1 { windows.append(["name": "7 days · Fable", "used": row.2[j], "resetsAt": expiry]) }
                var card: JSON = [
                    "provider": source.path(g.provider), "plan": row.0, "user": "quota+\(i)-\(j)@example.org",
                    "windows": windows, "readAt": date(j == 0 && i == 1 ? "14T12:45" : "14T12:46"),
                ]
                if i == 0 {
                    card["balance"] = j == 0 ? "82.50 credits" : "46 credits"
                    let tickets = j == 0 ? ["15T09:00", "28T18:00"] : ["21T12:00"]
                    card["resets"] = ["count": tickets.count, "each": tickets.map { ["until": date($0)] }] as JSON
                }
                var meta: JSON = ["enabled": true]
                if i == 1 { meta["remark"] = j == 0 ? "Aster" : "Beryl" }
                if i == 1 && j == 0 { meta["windows"] = ["5 hours": 80, "7 days · fable": 90] }
                g.accounts.append(Account.parse(card, source: source.id, meta: meta, rules: [:])!)
            }
            snap.groups[k] = g
            snap.checked[source.id] = now - 60
        }
        let tray = Tray(prefs: prefs, data: snap, now: now)
        precondition(tray.lines.map(\.pace) == ["+64%", "-14%", "+0%"])
        func save(_ view: NSView, _ name: String, pressed: Bool = false) throws {
            let window = NSWindow(
                contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .windowBackgroundColor
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            func children(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(children) }
            if name.hasPrefix("wallet"), let scroll = children(view).compactMap({ $0 as? NSScrollView }).first,
                let doc = scroll.documentView,
                let heading = doc.subviews.compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == "重置卡" })
            {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, heading.frame.minY - 245)))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            if pressed {
                let b = children(view).compactMap { $0 as? RowButton }.first!
                b.highlight(true)
                precondition(b.isHighlighted)
            }
            if name.contains("-hover") {
                let rows = children(view)
                let row: NSView = name.hasPrefix("calendar") ? rows.compactMap { $0 as? HoverRow }[1]
                    : rows.compactMap { $0 as? RowButton }.first { $0.toolTip?.contains("@example.org") == true }!
                let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
                let event = NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    trackingNumber: 0, userData: nil)!
                row.mouseEntered(with: event)
                if let button = row as? RowButton { precondition(button.hovering) }
            }
            view.displayIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: folder.appendingPathComponent(name + ".png"))
            window.contentView = nil
        }
        let key = prefs.order[0]
        let id = snap.group(prefs.order[0]).accounts[0].id
        let states: [(String, [Disclosure])] = [
            ("example-unflattened", []), ("pressed", []), ("inline", [.provider(key)]),
            ("nested", [.provider(key), .account(key, id)]), ("wallet", [.provider(key)]),
            ("used", [.provider(key)]),
            ("windows", [.provider(prefs.order[1])]),
            ("windows-dark", [.provider(prefs.order[1])]),
        ]
        for (name, open) in states {
            app.appearance = NSAppearance(named: name.hasSuffix("-dark") ? .darkAqua : .aqua)
            let panel = QuotaPanel { _ in }
            var p = prefs
            if name == "used" { p.perspective = .used }
            panel.display(p, snap, expanded: open, working: nil, message: nil, now: now)
            try save(panel.view, name, pressed: name == "pressed")
            if ["nested", "wallet", "windows-dark"].contains(name) {
                panel.display(p, snap, expanded: open, working: nil, message: nil, emailsHidden: true, now: now)
                try save(panel.view, name + "-hidden")
            }
        }
        app.appearance = NSAppearance(named: .aqua)
        let editor = SettingsWindow(
            prefs: prefs, snapshot: snap, apply: { _ in }, discover: {},
            login: LoginItem(status: { .notRegistered }, set: { _ in }, openSettings: {}))
        for tab in 0...2 {
            editor.render(tab)
            let surface = editor.window!.contentView!
            editor.window!.contentView = nil
            try save(surface, "settings-\(tab)")
        }
        var server = prefs
        server.server = ServerLink(address: "https://quota.example.org", serviceId: "demo", scopes: ["summary", "detail", "wallet", "manage"], pairingID: UUID())
        server.perspective = .used
        var remote = Snapshot(checked: ["local": now])
        for k in prefs.order {
            let group = snap.group(k)
            let id = "local|" + group.provider
            remote.groups[id] = Group(id: id, accounts: group.accounts)
        }
        let claude = "local|claude"
        for i in 0...1 {
            remote.groups[claude]?.accounts[i].windows["7d"]?.used = i == 0 ? 34 : 100
            remote.groups[claude]?.accounts[i].windows["7d"]?.reset = instant(date(i == 0 ? "15T01:00" : "18T16:40"))
            remote.groups[claude]?.accounts[i].windows["fable/7d"]?.used = 28
            remote.groups[claude]?.accounts[i].windows["fable/7d"]?.cap = 100
            remote.groups[claude]?.accounts[i].windows["fable/7d"]?.reset = now + week * 0.46
        }
        for (name, open) in [("server-overview", [Disclosure]()), ("server-detail", [.provider(claude)]),
                             ("server-remaining", []), ("calendar", [.calendar]), ("calendar-remaining", [.calendar]),
                             ("calendar-hover", [.calendar]), ("calendar-hover-dark", [.calendar]),
                             ("account-hover", [.provider(claude)])] {
            app.appearance = NSAppearance(named: name.hasSuffix("-dark") ? .darkAqua : .aqua)
            let panel = QuotaPanel { _ in }
            var p = server
            if name.hasSuffix("-remaining") { p.perspective = .remaining }
            panel.display(p, remote, expanded: open, working: nil, message: nil, now: now)
            try save(panel.view, name)
            if ["server-overview", "server-detail"].contains(name) {
                panel.display(p, remote, expanded: open, working: nil, message: nil, emailsHidden: true, now: now)
                try save(panel.view, name + "-hidden")
            }
        }
        for id in ["local|codex", claude] {
            var long = remote
            let group = remote.group(id)
            var accounts: [Account] = []
            for index in 0..<9 {
                var copy = group.accounts[index % group.accounts.count]
                copy.email = "quota-\(index + 1)@example.org"
                accounts.append(copy)
            }
            long.groups[id]?.accounts = accounts
            let panel = QuotaPanel { _ in }
            let dark = id == claude
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            panel.display(server, long, expanded: [.provider(id)], working: nil, message: nil,
                          emailsHidden: dark, now: now)
            let scroll = panel.view.subviews.compactMap { $0 as? NSScrollView }.first!
            let account = scroll.documentView!.subviews.compactMap { $0 as? RowButton }.filter {
                $0.toolTip?.contains("@") == true || $0.toolTip?.hasPrefix("账号 ") == true
            }[3]
            let header = scroll.documentView!.subviews.compactMap { $0 as? Surface }.first {
                $0.subviews.contains { $0 is RowButton }
            }!
            scroll.contentView.scroll(to: NSPoint(x: 0, y: account.frame.minY - header.frame.height - 6))
            scroll.reflectScrolledClipView(scroll.contentView)
            try save(panel.view, dark ? "pinned-claude" : "pinned-codex")
        }
        var mixed = remote
        let codex = "local|codex"
        mixed.groups[codex]?.accounts[0].credits = nil
        mixed.groups[codex]?.accounts[0].expiries = [nil, now - 1]
        mixed.groups[codex]?.accounts[1].quantity = nil
        mixed.groups[codex]?.accounts[1].expiries = []
        app.appearance = NSAppearance(named: .aqua)
        for name in ["codex-mixed", "codex-empty"] {
            let panel = QuotaPanel { _ in }
            panel.display(server, mixed, expanded: [.provider(codex)], working: nil, message: nil, now: now)
            try save(panel.view, name)
            mixed.groups[codex]?.accounts[0].quantity = 0
            mixed.groups[codex]?.accounts[1].credits = 0
        }
        var one = remote.group(claude).accounts[0]
        one.email = "international.subscriptions+customer.research.group.2026@example.org"
        remote.groups[claude]?.accounts = [one]
        let single = QuotaPanel { _ in }
        single.display(server, remote, expanded: [.provider(claude)], working: nil, message: nil, now: now)
        try save(single.view, "long-email")
        let shared = #"""
            {"revision":"demo","geminiEnabled":true,"refresh":{"staleMinutes":30},
             "geminiCaps":{"5h":null,"7d":60},
             "geminiAccounts":[
                {"id":"native","name":"原生 agy","enabled":true,"plan":"pro","caps":{"5h":null,"7d":60},"state":"ready"},
                {"id":"agys:studio","name":"agys / studio","enabled":true,"plan":"ultra-5x","caps":{"5h":80,"7d":null},"state":"pending"},
                {"id":"agys:research","name":"agys / research","enabled":false,"plan":"unknown","caps":{"5h":null,"7d":null},"state":"changed"}],
             "sources":[{"id":"local","name":"本机 Magpie","url":"http://127.0.0.1:3425","enabled":true,
                         "prefix":"","providers":["claude","codex"],"hasKey":false}]}
            """#
        var payload = Data(shared.utf8)
        let settings = SettingsWindow(prefs: server, snapshot: remote, apply: { _ in }, discover: {},
            login: LoginItem(status: { .notRegistered }, set: { _ in }, openSettings: {}),
            manage: { _, _ in try JSONDecoder().decode(SharedSettings.self, from: payload) })
        func hasSource(_ view: NSView) -> Bool {
            (view as? NSTextField)?.stringValue == "本机 Magpie" || view.subviews.contains(where: hasSource)
        }
        let deadline = Date() + 3
        while !hasSource(settings.window!.contentView!), Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(hasSource(settings.window!.contentView!))
        for tab in 0...2 {
            settings.render(tab)
            let surface = settings.window!.contentView!
            settings.window!.contentView = nil
            try save(surface, "server-settings-\(tab)")
            if tab == 0 {
                func children(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(children) }
                func focusGemini() {
                    let toggles = children(surface).compactMap { $0 as? NSSwitch }
                    let card = toggles.first { $0.accessibilityLabel() == "Gemini CLI" }!.superview!
                    if children(card).contains(where: { $0 is CommitButton }) {
                        let scroll = card.enclosingScrollView!
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: card.frame.minY - 34))
                        scroll.reflectScrolledClipView(scroll.contentView)
                    }
                    precondition(card.visibleRect.contains(card.bounds))
                    precondition(toggles.first { $0.accessibilityLabel() == "agys / research" }?.state == .off)
                }
                focusGemini()
                let actions = buttons(in: surface)
                precondition(!actions.contains { $0.title == "上限" })
                app.appearance = NSAppearance(named: .darkAqua)
                try save(surface, "server-gemini-accounts")
                app.appearance = NSAppearance(named: .aqua)
                actions.first { $0.toolTip == "编辑 agys / studio" }!.performClick(nil)
                focusGemini()
                let form = children(surface)
                precondition(form.compactMap { $0 as? NSPopUpButton }.first?.title == "Ultra 5×")
                precondition(form.compactMap { $0 as? NSTextField }.filter(\.isEditable).map(\.stringValue) == ["80", ""])
                try save(surface, "server-gemini-account-edit")
                app.appearance = NSAppearance(named: .darkAqua)
                try save(surface, "server-gemini-account-edit-dark")
                app.appearance = NSAppearance(named: .aqua)
            }
        }
        var legacy = try JSONSerialization.jsonObject(with: payload) as! JSON
        legacy.removeValue(forKey: "geminiAccounts")
        payload = try JSONSerialization.data(withJSONObject: legacy)
        settings.render(0)
        func buttons(in view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
        }
        let capDeadline = Date() + 3
        while !buttons(in: settings.window!.contentView!).contains(where: { $0.title == "上限" }),
            Date() < capDeadline
        {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let pane = settings.window!.contentView!
        buttons(in: pane).first { $0.title == "上限" }!.performClick(nil)
        settings.window!.contentView = nil
        try save(pane, "server-gemini-caps")
        for dark in [false, true] {
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let strip = Surface(frame: NSRect(x: 0, y: 0, width: 350, height: 112))
            strip.bg = .windowBackgroundColor
            for i in 0..<3 {
                for j in 0..<2 {
                    var p = prefs
                    p.order = Array(prefs.order.prefix(i + 1))
                    if j == 1 { p.perspective = .used }
                    let menu = Tray(prefs: p, data: snap, now: now)
                    let b = NSImageView(
                        frame: NSRect(
                            x: CGFloat(10 + j * 174), y: CGFloat(10 + i * 36), width: menu.width, height: 20)
                    )
                    b.imageScaling = .scaleNone
                    b.image = menu.image()
                    strip.addSubview(b)
                }
            }
            try save(strip, dark ? "menu-dark" : "menu")
        }
        print("PASS synthetic native views", states.count, tray.lines.map(\.text), tray.lines.map(\.pace))
    }
}