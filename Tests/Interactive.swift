import AppKit
import QuartzCore

// Exercise only this process's own AppKit windows and controls. No input event injection.
@main struct Interactive {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let runner = Runner()
        app.delegate = runner
        withExtendedLifetime(runner) { app.run() }
    }
}
@MainActor final class Runner: NSObject, NSApplicationDelegate {
    private func verify(_ value: Bool, _ text: String) {
        if !value {
            print("FAIL", text)
            exit(1)
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.run() }
    }
    private func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    private func exerciseThreshold() {
        var settings = Preferences.initial(rules: [:])
        let editor = SettingsWindow(prefs: settings, snapshot: Snapshot(), apply: { settings = $0 }, discover: {})
        editor.render(2)
        editor.showWindow(self)
        guard let window = editor.window else { exit(1) }
        defer { editor.close() }
        for value in ["", "0", "4.5", "1441", "1", "1440", "37"] {
            let fields = all(window.contentView!)
            let field = fields.compactMap { $0 as? NSTextField }.first { $0.isEditable }!
            field.stringValue = value
            fields.compactMap { $0 as? NSButton }.first { $0.title == "保存" }!.performClick(nil)
            verify(settings.staleMinutes == (["1", "1440", "37"].contains(value) ? Int(value)! : 30),
                   "inline minute validation")
        }
        print("PASS threshold validation and save")
    }
    private func run() {
        var prefs: Preferences
        let snap: Snapshot
        if CommandLine.arguments.contains("--demo") {
            prefs = Preferences.initial(rules: [:])
            var data = Snapshot()
            let now = Date()
            for key in prefs.selected {
                var group = Group(id: key, accounts: [])
                for i in 1...(group.provider == "claude" ? 12 : 2) {
                    let provider = group.provider
                    let plan = provider == "claude" ? "max" : (provider == "codex" ? "pro" : "Google AI Pro")
                    let card: JSON = ["provider": provider, "user": "demo-\(provider)-\(i)@example.org", "plan": plan]
                    var account = Account.parse(card, source: group.source, meta: [:], rules: [:])!
                    account.read = now
                    account.cached = false
                    let keys = provider == "claude" && i == 1 ? ["5h", "7d", "fable/7d"] : ["7d"]
                    for period in keys {
                        account.windows[period] = Window(id: account.id, weight: 1, cap: 100, used: Double(20 * (i % 4)),
                                                         reset: now + 3600 * Double(i))
                    }
                    if provider == "codex" && i == 1 {
                        account.credits = Decimal(string: "12.50")
                        account.quantity = 2
                        account.expiries = [now + 7200, nil]
                    }
                    group.accounts.append(account)
                }
                data.groups[key] = group
                data.checked[group.source] = now
            }
            snap = data
        } else {
            guard let cached: Snapshot = Storage.load("snapshot") else { exit(1) }
            snap = cached
            prefs = Preferences.load()
        }
        prefs.fable.removeAll()
        let board = Dashboard(prefs: prefs, snapshot: snap, persistent: false)
        board.paint()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.exercise(board, prefs) }
    }
    private func exercise(_ board: Dashboard, _ prefs: Preferences) {
        let initial = board.paintCount
        for _ in 0..<100 { board.paint() }
        verify(board.paintCount == initial, "unchanged tray redrew")
        guard let button = board.item.button else { exit(1) }
        print("button", button.bounds, "image", button.image?.size as Any, "redraws", board.paintCount - initial)
        print(
            "status", button.window?.isVisible as Any, button.window?.frame as Any, button.action as Any,
            button.isEnabled)
        if CommandLine.arguments.count > 2, !CommandLine.arguments[2].hasPrefix("--"),
           let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) {
            button.cacheDisplay(in: button.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        button.performClick(nil)
        RunLoop.main.run(until: Date() + 0.12)
        guard let pop = board.popup, let panel = pop.contentViewController as? QuotaPanel, pop.isShown else {
            print("popover did not open")
            exit(1)
        }
        // Exercise both activation paths. An accessory can remain inactive while its popover is visible.
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        RunLoop.main.run(until: Date() + 0.06)
        verify(board.popup == nil && !pop.isShown, "losing app focus dismisses the popover")
        button.performClick(nil)
        RunLoop.main.run(until: Date() + 0.06)
        verify(board.popup === pop && pop.isShown, "click restores the closed panel")
        let workspace = NSWorkspace.shared.notificationCenter
        if let other = NSWorkspace.shared.runningApplications.first(where: {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }) {
            workspace.post(
                name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                userInfo: [NSWorkspace.applicationUserInfoKey: other])
            verify(board.popup == nil, "other foreground app closes even if status item never became key")
            button.performClick(nil)
        }
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        verify(board.popup == nil, "space switch closes overview")
        button.performClick(nil)
        button.performClick(nil)
        verify(board.popup == nil, "second menu click closes")
        button.performClick(nil)
        RunLoop.main.run(until: Date() + 0.06)
        verify(board.popup === pop && pop.isShown, "panel reusable after repeated focus changes")
        let esc = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.view.window!.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
            keyCode: 53)!
        NSApp.sendEvent(esc)
        RunLoop.main.run(until: Date() + 0.05)
        verify(board.popup == nil, "escape dismisses the active popover")
        button.performClick(nil)
        RunLoop.main.run(until: Date() + 0.06)
        verify(board.popup === pop && pop.isShown, "reopen after escape")
        print("PASS dismiss on focus loss, app switch, Space, repeated click and escape")
        let root = panel.view
        func checkBackdrop() {
            guard let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else {
                print("FAIL cannot inspect mounted panel")
                exit(1)
            }
            root.cacheDisplay(in: root.bounds, to: bitmap)
            let inset = Int(7 * CGFloat(bitmap.pixelsWide) / root.bounds.width)
            for y in [bitmap.pixelsHigh / 2, bitmap.pixelsHigh - 3 * inset] {
                let coverage = bitmap.colorAt(x: inset, y: y)?.alphaComponent ?? 0
                verify(coverage > 0.99, "mounted header and scrolling content shield the backdrop")
            }
        }
        func checkPlacement() {
            guard let frame = root.window?.frame else {
                print("window missing")
                exit(1)
            }
            print("panel frame", frame, "target", panel.preferredContentSize, "actual", root.bounds.size)
            verify(
                frame.height >= panel.preferredContentSize.height
                    && root.bounds.height == panel.preferredContentSize.height, "window fits current route")
            verify(NSScreen.screens.contains { $0.frame.contains(frame) }, "popover must fit inside one display")
            checkBackdrop()
        }
        checkPlacement()
        func tap(_ name: String, reading: String? = nil) {
            guard
                let b = all(root).compactMap({ $0 as? TapButton }).first(where: {
                    $0.toolTip?.hasPrefix(name) == true || $0.title == name
                })
            else {
                print("FAIL missing", name)
                exit(1)
            }
            b.scrollToVisible(b.bounds)
            root.layoutSubtreeIfNeeded()
            var p = NSPoint(x: b.bounds.midX, y: b.bounds.midY)
            if let reading {
                let label = b.superview!.subviews.compactMap { $0 as? NSTextField }.first {
                    b.frame.contains($0.frame) && $0.stringValue.contains(reading)
                }
                guard let label else { print("FAIL secondary reading"); exit(1) }
                p = label.convert(NSPoint(x: label.bounds.midX, y: label.bounds.midY), to: b)
            }
            let hit = root.hitTest(b.convert(p, to: root.superview))
            verify(hit === b, "hit test " + name)
            b.performClick(nil)
            RunLoop.main.run(until: Date() + 0.25)
            checkPlacement()
        }
        func titles() -> [String] { all(root).compactMap { ($0 as? NSTextField)?.stringValue } }
        guard let key = prefs.selected.first(where: { $0.hasSuffix("|codex") }),
            let claude = prefs.selected.first(where: { $0.hasSuffix("|claude") }),
            let first = board.data.group(key).accounts.first
        else { exit(1) }
        guard
            let row = all(root).compactMap({ $0 as? RowButton }).first(where: {
                $0.toolTip?.hasPrefix("Codex · ") == true
            })
        else { exit(1) }
        let refresh = row.excluded!
        func move(_ p: NSPoint) {
            let e = NSEvent.mouseEvent(
                with: .mouseMoved, location: row.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: row.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
            row.mouseMoved(with: e)
        }
        move(NSPoint(x: row.bounds.maxX - 6, y: row.bounds.midY))
        verify(row.hovering, "hover covers right end of progress bar")
        move(refresh.convert(NSPoint(x: 14, y: 14), to: row))
        verify(!row.hovering, "refresh excluded from hover")
        func hover(_ b: TapButton) {
            let point = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
            let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: b.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
            b.mouseMoved(with: event)
            verify(b.hovering, "button hover")
            b.mouseExited(with: event)
            verify(!b.hovering, "button hover clears")
        }
        hover(refresh as! TapButton)
        for title in ["全部刷新", "设置"] {
            hover(all(root).compactMap { $0 as? TapButton }.first { $0.title == title }!)
        }
        verify(
            !all(root).compactMap { $0 as? NSButton }.contains { $0.title == "读图说明" || $0.toolTip == "返回" },
            "no help or back")
        func checkAccountList(_ key: String, _ window: String) {
            verify(!titles().contains { $0.contains("上限内") || $0 == "账号明细" }, "no redundant list headings")
            let meters = all(root).compactMap { $0 as? Meter }
            let rows = all(root).compactMap { $0 as? RowButton }.filter { b in
                board.data.group(key).accounts.contains { a in b.toolTip?.hasPrefix(a.alias + " · ") == true }
            }
            let list = all(root).compactMap { $0 as? NSScrollView }.first!
            let visible = list.documentVisibleRect
            print(
                "list", board.data.group(key).provider, window, "visible rows",
                rows.filter { visible.contains($0.frame) }.count, "of", rows.count, "viewport", visible, "last",
                rows.last?.frame as Any)
            verify(rows.count == board.data.group(key).accounts.count, "all accounts visible in the list")
            for row in rows {
                let bars = meters.filter { $0.superview === row.superview && row.frame.contains($0.frame) }
                let account = board.data.group(key).accounts.first {
                    row.toolTip?.hasPrefix($0.alias + " · ") == true
                }!
                let keys = ["5h", "7d", "fable/7d"].filter { account.windows[$0] != nil }
                verify(bars.compactMap(\.windowKey) == keys, "one meter per reported allowance")
                verify(
                    bars.allSatisfy { !row.excluded!.frame.intersects($0.frame) }, "account meter clear of refresh"
                )
                if rows.count <= 7 && (root.window?.screen?.visibleFrame.height ?? 0) > 850 {
                    verify(
                        visible.contains(row.frame), "fit up to seven accounts without scrolling on this display")
                    let plan = account.planSummary(board.data.group(key).provider)
                    let badge = row.superview!.subviews.compactMap { $0 as? NSTextField }.first {
                        row.frame.contains($0.frame) && $0.stringValue == plan
                    }!
                    let badgeCenter = NSPoint(x: badge.bounds.midX, y: badge.bounds.midY)
                    verify(root.hitTest(badge.convert(badgeCenter, to: root.superview)) === row,
                        "clicking a plan toggles the same account")
                    for bar in bars {
                        let hit = root.hitTest(
                            bar.convert(NSPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: root.superview))
                        verify(hit === row, "clicking the meter toggles its own row")
                    }
                    let reload = row.excluded!
                    let target = root.hitTest(reload.convert(NSPoint(x: 14, y: 14), to: root.superview))
                    verify(target === reload, "individual refresh remains clickable")
                }
            }
        }
        let demo = CommandLine.arguments.contains("--demo")
        tap("Codex · ", reading: demo ? "积分" : nil)
        checkAccountList(key, "7d")
        verify(
            board.expanded == [.provider(key)] && titles().contains("Claude") && titles().contains("QuotaPace"),
            "provider stays inline")
        tap(first.alias + " · ")
        verify(titles().contains("通用倍率") && board.expanded.last == .account(key, first.id), "inline account")
        tap(first.alias + " · ")
        verify(!titles().contains("通用倍率"), "account collapses")
        if demo {
            verify(titles().contains("重置卡") && titles().contains("12.50 Credits"), "card dates and account funds")
        }
        tap("Codex · ", reading: demo ? "张重置卡" : nil)
        verify(board.expanded.isEmpty, "card summary closes Codex")
        tap("Claude · ", reading: "Fable")
        verify(board.expanded == [.provider(claude)], "Fable expands Claude")
        verify(!titles().contains { $0.hasPrefix("实际可用") }, "Fable effective allowance in Claude")
        checkAccountList(claude, "7d + Fable")
        root.layoutSubtreeIfNeeded()
        guard let scroll = all(root).compactMap({ $0 as? NSScrollView }).first, let doc = scroll.documentView
        else { exit(1) }
        verify(scroll.scrollerStyle == .overlay, "overlay style")
        doc.scrollToVisible(NSRect(x: 1, y: doc.bounds.maxY - 2, width: 10, height: 2))
        verify(scroll.documentVisibleRect.maxY >= doc.bounds.maxY - 1, "last recovery visible")
        if demo {
            let header = all(root).compactMap { $0 as? RowButton }.first { $0.toolTip?.hasPrefix("Claude · ") == true }!
            let pinned = header.convert(header.bounds, to: scroll)
            verify(scroll.documentVisibleRect.minY > header.frame.minY && abs(pinned.minY - 8) <= 1,
                   "Claude stays pinned when scrolled to the last forecast")
            let control = header.excluded!
            let center = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
            verify(root.hitTest(control.convert(center, to: root.superview)) === control, "pinned refresh target")
            let before = scroll.documentVisibleRect.minY
            tap("Claude · ", reading: "Fable")
            verify(before > 0 && board.expanded.isEmpty, "pinned Fable folds the provider")
        } else {
            tap("Claude · ")
        }
        verify(board.expanded.isEmpty, "all providers collapse")
        tap("Gemini · ")
        guard let gemini = prefs.selected.first(where: { family(board.data.group($0).provider) == "gemini" })
        else { exit(1) }
        verify(board.expanded.contains(.provider(gemini)), "Gemini expands")
        checkAccountList(gemini, "7d")
        tap("Gemini · ")
        verify(board.expanded.isEmpty, "last provider collapses")
        verify(pop.contentSize == panel.preferredContentSize, "popover size")
        print("PASS AppKit hover, provider and account expansion, scrolling, placement")
        let control = all(root).compactMap { $0 as? TapButton }.first { $0.title == "全部刷新" }!
        pop.close()
        board.showPanel()
        verify(
            board.popup?.contentViewController === panel && control.window != nil,
            "quick reopen reuses mounted controls")
        board.popup?.close()
        var next = prefs
        next.staleMinutes = prefs.staleMinutes == 15 ? 30 : 15
        board.configure(next)
        board.showPanel()
        verify(
            board.popup?.contentViewController !== panel && board.prefs.staleMinutes == next.staleMinutes,
            "no reuse after settings change")
        verify(
            !all(board.popup!.contentViewController!.view).contains { $0 is Choice }, "no interval picker in popup"
        )
        board.popup?.close()
        board.configure(prefs)
        let n = Int(CommandLine.arguments.dropFirst().first ?? "1") ?? 1
        var samples = [Double]()
        for _ in 0..<n {
            autoreleasepool {
                let start = CACurrentMediaTime()
                board.showPanel()
                guard let p = board.popup, p.isShown, let win = p.contentViewController?.view.window else {
                    print("missing window")
                    exit(1)
                }
                win.displayIfNeeded()
                CATransaction.flush()
                samples.append((CACurrentMediaTime() - start) * 1000)
                p.close()
            }
        }
        print(
            "open until window draw submission in ms", samples.count, "first after invalidation", samples[0],
            "p50", samples.sorted()[max(0, n / 2 - 1)],
            "p95", samples.sorted()[Int(ceil(Double(n) * 0.95)) - 1])
        board.shutdown()
        exerciseThreshold()
        NSApp.terminate(nil)
    }
}
