import AppKit
import Foundation

@main struct ServerTests {
    static var count = 0
    static func expect(_ ok: Bool, _ name: String) {
        if !ok {
            print("FAIL", name)
            exit(1)
        }
        count += 1
    }
    static let address = "https://quota.example.invalid/service"
    static let sharedToken = "aB-9!+"
    static let secret = "fixture-only-token"
    static let pairReply = #"{"serviceId":"demo","scopes":["summary","detail","wallet"],"token":"fixture-only-token","deviceId":"demo-device"}"#
    static func response(_ request: URLRequest, _ status: Int = 200, _ body: String) -> (Data, URLResponse) {
        let reply = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), reply)
    }
    static let shared = #"""
        {"revision":"r-A","future":1,
         "sources":[{"id":"local","name":"本机 Magpie","url":"http://127.0.0.1:3425","enabled":true,"prefix":"","providers":["claude","codex"],"hasKey":false},
                    {"id":"gw-a","name":"主网关","url":"https://gateway.example.invalid","enabled":true,"prefix":"team","providers":["claude"],"hasKey":true}],
         "geminiEnabled":true,"refresh":{"staleMinutes":17}}
        """#
    @MainActor static func checkSettings(_ link: ServerLink) async throws {
        var requests = [URLRequest](), code = 200
        let api = ServerClient { request in
            requests.append(request)
            return response(request, code, code == 200 ? shared : "untrusted gateway message")
        }
        let keys = ServerKeys(load: { $0 == link.keyID ? secret : nil }, save: { _, _ in false })
        guard let state = try? await api.settings(link, keys: keys) else {
            expect(false, "settings without account or interval fields")
            return
        }
        expect(requests.count == 1 && requests[0].httpMethod == "GET" && requests[0].httpBody == nil
            && requests[0].url?.absoluteString == address + "/v1/settings"
            && requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer " + secret,
            "older pairing can request shared settings with its own bearer")
        expect(state.revision == "r-A" && state.sources[1].hasKey && state.refresh.staleMinutes == 17,
               "opaque revision, source key flag and threshold")
        let older = #"{"revision":"old","sources":[],"refresh":{"staleMinutes":37,"geminiEnabled":false}}"#
        let legacy = try JSONDecoder().decode(SharedSettings.self, from: Data(older.utf8))
        expect(!legacy.geminiEnabled && legacy.refresh.staleMinutes == 37 && legacy.geminiCaps == nil,
               "read legacy Gemini switch and keep newer caps dormant")
        var source = state.sources[1]
        source.prefix = "new"
        _ = try await api.settings(link, keys: keys, change: state.edit(source, test: true))
        let outgoing = requests.last!
        let json = try JSONSerialization.jsonObject(with: outgoing.httpBody!) as! JSON
        let edited = dictionary(json["source"])
        expect(outgoing.httpMethod == "POST" && outgoing.url == requests[0].url
            && outgoing.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret
            && outgoing.value(forHTTPHeaderField: "Content-Type") == "application/json"
            && json["revision"] as? String == "r-A" && json["action"] as? String == "test"
            && edited["prefix"] as? String == "new" && edited["key"] == nil && edited["hasKey"] == nil,
            "test is separate from save and reuses the stored key only by omission")
        source.url = "https://new.example.invalid"
        do {
            _ = try await api.settings(link, keys: keys, change: state.edit(source))
            expect(false, "changing host requires an explicit credential decision")
        } catch { expect(requests.count == 2, "never send the old gateway key to a new host") }
        _ = try await api.settings(link, keys: keys, change: state.edit(source, clearKey: true))
        let cleared = try JSONSerialization.jsonObject(with: requests.last!.httpBody!) as! JSON
        expect(cleared["action"] as? String == "source" && dictionary(cleared["source"])["clearKey"] as? Bool == true,
               "explicit key deletion is distinct from preserving a key")
        for (status, reason) in [(400,"检查"), (401,"重新连接"), (403,"只读"), (404,"不支持"), (409,"更新"), (422,"网关")] {
            code = status
            do {
                _ = try await api.settings(link, keys: keys)
                expect(false, "reject failed settings request")
            } catch {
                expect(error.localizedDescription.contains(reason) && !error.localizedDescription.contains("untrusted"),
                       "safe actionable settings failure \(status)")
            }
        }
    }
    @MainActor static func manageSettings(_ prefs: Preferences, _ snapshot: Snapshot) async throws {
        var writes = [JSON](), reads = 0, code = 200
        var applied = prefs, savedMinutes = 17
        var geminiEnabled = true
        let editor = SettingsWindow(prefs: prefs, snapshot: snapshot, apply: { applied = $0 }, discover: {},
            manage: { link, data in
                expect(link == prefs.server, "settings use the active link")
                if let data { writes.append(try JSONSerialization.jsonObject(with: data) as! JSON) } else { reads += 1 }
                if let failure = SettingsFailure(rawValue: code) {
                    if code == 409 { code = 200 }
                    throw failure
                }
                if data != nil, let change = writes.last {
                    if let value = dictionary(change["refresh"])["staleMinutes"] as? Int { savedMinutes = value }
                    if let value = change["enabled"] as? Bool { geminiEnabled = value }
                }
                let body = shared.replacingOccurrences(of: "r-A", with: "r-\(writes.count)")
                    .replacingOccurrences(of: #""staleMinutes":17"#, with: "\"staleMinutes\":\(savedMinutes)")
                    .replacingOccurrences(of: #""geminiEnabled":true"#, with: "\"geminiEnabled\":\(geminiEnabled)")
                return try JSONDecoder().decode(SharedSettings.self, from: Data(body.utf8))
            })
        defer { editor.cancelPairing(); editor.close() }
        func children(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(children) }
        func controls<T>(_ type: T.Type) -> [T] { children(editor.window!.contentView!).compactMap { $0 as? T } }
        func labels() -> [String] { controls(NSTextField.self).map(\.stringValue) }
        func input(_ label: String) -> NSTextField {
            let field = controls(NSTextField.self).first { $0.isEditable && $0.accessibilityLabel() == label }
            expect(field != nil, "editable " + label)
            return field!
        }
        func tap(_ label: String) {
            let action = controls(NSButton.self).first { ($0.title == label || $0.toolTip == label) && $0.isEnabled }
            expect(action != nil, "available action " + label)
            action!.performClick(nil)
        }
        func show(_ page: String) {
            let tabs = controls(NSSegmentedControl.self).first!
            let labels = (0..<tabs.segmentCount).map { tabs.label(forSegment: $0) ?? "" }
            expect(labels == ["来源", "自动刷新", "本机"], "no account editor in server settings")
            tabs.selectedSegment = labels.firstIndex(of: page)!
            NSApp.sendAction(tabs.action!, to: tabs.target, from: tabs)
        }
        func waitFor(_ text: String) async throws {
            let end = Date() + 2
            while Date() < end && !labels().contains(where: { $0.contains(text) }) {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            expect(labels().contains { $0.contains(text) }, "settings show " + text)
        }
        try await waitFor("主网关")
        expect(labels().contains("QuotaPace") && labels().contains("Gemini CLI") && reads == 1,
               "branded shared settings load once on open")
        tap("编辑 主网关")
        let name = input("显示名称"), key = input("网关密钥")
        expect(key is NSSecureTextField && key.stringValue.isEmpty, "gateway secrets are never prefilled")
        name.stringValue = "新网关"
        editor.update(prefs, snapshot, busy: true)
        expect(input("显示名称") === name && labels().contains("QuotaPace"), "background sync preserves the draft")
        tap("检测连接")
        try await waitFor("连接正常")
        expect(writes.last?["action"] as? String == "test" && input("显示名称").stringValue == "新网关",
               "connection check does not commit the draft")
        tap("保存")
        try await waitFor("已保存")
        expect(writes.last?["action"] as? String == "source" && dictionary(writes.last?["source"])["name"] as? String == "新网关"
               && applied == prefs, "server save never writes device preferences")
        tap("添加来源")
        input("显示名称").stringValue = "新来源"
        input("网关地址").stringValue = "https://two.example.invalid"
        let newKey = input("网关密钥")
        newKey.stringValue = "test-value"
        tap("保存")
        try await waitFor("已保存")
        let added = dictionary(writes.last?["source"])
        expect(added["id"] as? String == "" && added["key"] as? String == "test-value" && newKey.stringValue.isEmpty,
               "new source sends key once and clears the field")
        tap("编辑 本机 Magpie")
        expect(!input("网关地址").isEnabled && !controls(NSButton.self).contains { $0.title == "移除来源" },
               "local source has a fixed address and cannot be deleted")
        tap("取消")
        tap("编辑 主网关")
        let before = writes.count
        tap("移除来源")
        expect(before == writes.count, "removal needs confirmation")
        tap("确认移除")
        try await waitFor("已移除")
        expect(writes.last?["action"] as? String == "remove" && writes.last?["id"] as? String == "gw-a"
               && writes.last?["revision"] as? String == "r-3", "removal uses current revision and stable source identity")
        let gemini = controls(NSSwitch.self).first { $0.accessibilityLabel() == "Gemini CLI" }!
        expect(gemini.state == .on, "Gemini is a source")
        gemini.state = .off
        NSApp.sendAction(gemini.action!, to: gemini.target, from: gemini)
        try await waitFor("已保存")
        expect(writes.last?["action"] as? String == "gemini" && writes.last?["enabled"] as? Bool == false
               && writes.last?["revision"] as? String == "r-4" && writes.last?.count == 3,
               "Gemini write is separate from refresh")
        show("自动刷新")
        expect(labels().contains("最近读数") && labels().contains(age(snapshot.group("local|claude").oldest)),
               "the observed age is independent of synchronization time")
        expect(controls(NSTextField.self).filter(\.isEditable).count == 1 && controls(Toggle.self).isEmpty
               && controls(Choice.self).isEmpty && labels().contains("账号状态超过") && labels().contains("分钟时刷新"),
               "single shared threshold")
        let field = input("账号状态超过多少分钟时刷新")
        expect(field.stringValue == "17", "use server threshold")
        var justCached = snapshot
        justCached.groups["local|claude"]?.accounts[0].read = Date()
        justCached.groups["local|claude"]?.accounts[0].cached = true
        editor.update(prefs, justCached, busy: true)
        expect(labels().contains("缺少实测时间"), "never present cache age as measured age")
        let beforeInvalid = writes.count
        for invalid in ["", "0", "1441", "1.5", "+4", "1e1"] {
            field.stringValue = invalid
            tap("保存")
            expect(labels().contains { $0.contains("1440") } && writes.count == beforeInvalid,
                   "invalid minutes are not sent")
        }
        field.stringValue = "42"
        editor.update(prefs, snapshot, busy: false)
        tap("保存")
        try await waitFor("已保存")
        expect(writes.last?["action"] as? String == "refresh" && writes.last?["revision"] as? String == "r-5"
               && writes.last?["refresh"] as? [String: Int] == ["staleMinutes": 42] && writes.last?.count == 3
               && applied == prefs, "send only stale minutes with latest revision")
        expect(input("账号状态超过多少分钟时刷新").stringValue == "42", "display acknowledged value")
        code = 409
        let count = writes.count
        tap("保存")

        try await waitFor("重新载入")
        expect(writes.count == count + 1 && reads == 2, "conflict reloads without replaying the write")
        show("来源")
        expect(controls(NSSwitch.self).first { $0.accessibilityLabel() == "Gemini CLI" }?.state == .off,
               "Gemini stays disabled after saving threshold and conflict reload")
        tap("编辑 主网关")
        let discarded = input("网关密钥")
        discarded.stringValue = "discard-me"
        show("本机")
        expect(discarded.stringValue.isEmpty, "switching to local preferences clears the gateway key draft")
        show("来源")
        try await waitFor("主网关")
        code = 403
        tap("重新载入")
        try await waitFor("只读")
        expect(!labels().contains("主网关") && !controls(NSButton.self).contains { $0.title == "添加来源" },
               "read-only access clears prior editable data")
        show("本机")
        expect(controls(Choice.self).contains { $0.toolTip == "外观" } &&
               controls(NSButton.self).contains { $0.title == "显示账号数" }, "server displays device-only preferences")
        expect(!controls(Choice.self).contains { $0.toolTip?.contains("间隔") == true }
               && !controls(NSButton.self).contains { $0.title.contains("邮箱") }, "no local polling or email preference")
        let localOptions = ["显示额度百分比", "显示账号数", "开机启动"]
        let checks = controls(Toggle.self).filter { localOptions.contains($0.title) }
            .sorted { $0.frame.minY < $1.frame.minY }
        expect(Set(checks.map(\.title)) == Set(localOptions) && checks.count == 3,
               "server mode retains the three local options")
        let frames = checks.map { $0.convert($0.bounds, to: editor.window!.contentView) }
        expect(Set(frames.map(\.minX)).count == 1 && frames[1].midY - frames[0].midY == frames[2].midY - frames[1].midY,
               "all three local checkboxes are aligned and equally spaced")
        let menuBarToggles = controls(Toggle.self).filter { !localOptions.contains($0.title) }
        expect(menuBarToggles.count == 4 && Set(menuBarToggles.map(\.title)) == ["Claude", "Codex", "Gemini", "OpenCode Go"],
               "server mode exposes the four menu bar providers")
        let opencodeToggle = menuBarToggles.first { $0.title == "OpenCode Go" }!
        expect(opencodeToggle.state == .off && !opencodeToggle.isEnabled, "a full menu bar keeps the fourth provider disabled")
        menuBarToggles.first { $0.title == "Gemini" }!.performClick(nil)
        let opencodeAfter = controls(Toggle.self).first { $0.title == "OpenCode Go" }!
        expect(opencodeAfter.isEnabled && !applied.visible.contains("local|agy-cli")
               && !applied.visible.contains("local|opencode-go"), "freeing a slot enables another provider")
        opencodeAfter.performClick(nil)
        expect(applied.visible == ["local|claude", "local|codex", "local|opencode-go"]
               && applied.perspective == prefs.perspective && applied.server == prefs.server,
               "server mode changes only the local menu bar rows")
        let mode = controls(Choice.self).first { $0.toolTip == "额度视角" }
        expect(mode?.itemTitles == ["已用", "剩余"] && mode?.title == prefs.perspective.label,
               "the saved perspective is selected in device settings")
        mode!.selectItem(withTitle: prefs.perspective == .used ? "剩余" : "已用")
        NSApp.sendAction(mode!.action!, to: mode!.target, from: mode)
        expect(applied.perspective != prefs.perspective && applied.server == prefs.server && writes.count == count + 1,
               "changing the view keeps the server and does not write shared settings")
    }
    @MainActor static func manageGemini(_ prefs: Preferences, _ snapshot: Snapshot) async throws {
        let shared = #"""
            {"revision":"c-1","geminiEnabled":true,"refresh":{"staleMinutes":30},
             "sources":[{"id":"local","name":"本机 Magpie","url":"http://127.0.0.1:3425","enabled":true,
                         "prefix":"","providers":["claude","codex"],"hasKey":false}],
             "geminiCaps":{"5h":null,"7d":null}}
            """#
        var writes = [JSON](), shortCap: Double?, weeklyCap: Double?
        var accounts: [JSON]?
        let editor = SettingsWindow(prefs: prefs, snapshot: snapshot, apply: { _ in }, discover: {},
            manage: { link, data in
                expect(link == prefs.server, "Gemini caps use the active server")
                if let data {
                    let change = try JSONSerialization.jsonObject(with: data) as! JSON
                    writes.append(change)
                    if change["action"] as? String == "geminiCaps" {
                        let caps = dictionary(change["geminiCaps"])
                        shortCap = caps["5h"] is NSNull ? nil : (caps["5h"] as? NSNumber)?.doubleValue
                        weeklyCap = caps["7d"] is NSNull ? nil : (caps["7d"] as? NSNumber)?.doubleValue
                    } else if change["action"] as? String == "geminiAccount",
                              let index = accounts?.firstIndex(where: { $0["id"] as? String == change["id"] as? String }) {
                        for key in ["enabled", "plan", "caps"] { accounts?[index][key] = change[key] }
                        accounts?[index]["state"] = change["enabled"] as? Bool == true ? "pending" : "disabled"
                    }
                }
                var reply = try JSONSerialization.jsonObject(with: Data(shared.utf8)) as! JSON
                reply["revision"] = "c-\(writes.count + 1)"
                let shortValue: Any = shortCap.map { $0 as Any } ?? NSNull()
                let weeklyValue: Any = weeklyCap.map { $0 as Any } ?? NSNull()
                reply["geminiCaps"] = ["5h": shortValue, "7d": weeklyValue] as JSON
                reply["geminiAccounts"] = accounts
                return try JSONDecoder().decode(SharedSettings.self, from: JSONSerialization.data(withJSONObject: reply))
            })
        defer { editor.cancelPairing(); editor.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func controls<T>(_ type: T.Type) -> [T] {
            descendants(editor.window!.contentView!).compactMap { $0 as? T }
        }
        func labels() -> [String] { controls(NSTextField.self).map(\.stringValue) }
        func input(_ label: String) -> NSTextField {
            let field = controls(NSTextField.self).first { $0.isEditable && $0.accessibilityLabel() == label }
            expect(field != nil, "editable " + label)
            return field!
        }
        func tap(_ label: String) {
            let action = controls(NSButton.self).first { ($0.title == label || $0.toolTip == label) && $0.isEnabled }
            expect(action != nil, "available action " + label)
            action!.performClick(nil)
        }
        func waitFor(_ text: String) async throws {
            let end = Date() + 2
            while Date() < end && !labels().contains(where: { $0.contains(text) }) {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            expect(labels().contains { $0.contains(text) }, "Gemini caps show " + text)
        }
        try await waitFor("Gemini CLI")
        tap("上限")
        expect(!labels().contains { $0.contains("账号上限") }, "Gemini caps have no account default")
        let short = input("5 小时额度（%）"), weekly = input("每周额度（%）")
        expect(short.stringValue == "" && weekly.stringValue == ""
               && short.placeholderString == "100" && weekly.placeholderString == "100"
               && labels().contains("Gemini 上限"),
               "Gemini caps show independent optional window caps")
        for (field, other) in [(short, weekly), (weekly, short)] {
            other.stringValue = ""
            for value in ["0", "101", "1.234", "1e1"] {
                field.stringValue = value
                tap("保存")
                expect(writes.isEmpty && labels().contains { $0.contains("0.01") },
                       "invalid window cap is not sent")
                field.stringValue = ""
            }
        }
        short.stringValue = "60"
        weekly.stringValue = ""
        tap("保存")
        try await waitFor("已保存")
        let first = writes.last!
        let firstCaps = dictionary(first["geminiCaps"])
        expect(writes.count == 1 && first["action"] as? String == "geminiCaps"
               && first["revision"] as? String == "c-1"
               && firstCaps.count == 2
               && (firstCaps["5h"] as? NSNumber)?.doubleValue == 60 && firstCaps["7d"] is NSNull,
               "Gemini cap save sends independent window values with null for blank")
        expect(labels().contains("Gemini CLI") && controls(NSButton.self).contains { $0.title == "上限" },
               "saving returns to sources without losing Gemini controls")
        tap("上限")
        expect(input("5 小时额度（%）").stringValue == "60" && input("每周额度（%）").stringValue == "",
               "Gemini caps show the acknowledged values")
        input("5 小时额度（%）").stringValue = ""
        input("每周额度（%）").stringValue = "45.5"
        tap("保存")
        try await waitFor("已保存")
        let second = writes.last!
        let secondCaps = dictionary(second["geminiCaps"])
        expect(writes.count == 2 && second["revision"] as? String == "c-2"
               && secondCaps["5h"] is NSNull && (secondCaps["7d"] as? NSNumber)?.doubleValue == 45.5,
               "clearing a window restores its default independently")
        tap("上限")
        expect(input("5 小时额度（%）").stringValue == "" && input("每周额度（%）").stringValue == "45.5"
               && input("5 小时额度（%）").placeholderString == "100",
               "cleared window shows the default placeholder")
        input("5 小时额度（%）").stringValue = ""
        input("每周额度（%）").stringValue = ""
        tap("保存")
        try await waitFor("已保存")
        let thirdCaps = dictionary(writes.last!["geminiCaps"])
        expect(writes.count == 3 && writes.last!["revision"] as? String == "c-3"
               && thirdCaps["5h"] is NSNull && thirdCaps["7d"] is NSNull,
               "clearing both window caps is allowed")

        accounts = []
        tap("重新载入")
        try await waitFor("Gemini CLI")
        expect(!controls(NSButton.self).contains { $0.title == "上限" } && labels().contains { $0.contains("暂未发现账号") },
               "an empty account list still replaces legacy Gemini caps")
        let profile = String(repeating: "research-", count: 10) + "east"
        let name = "agys / " + profile, id = "agys:" + profile
        let states = ["ready", "pending", "missing", "empty", "unsafe", "auth", "unavailable", "duplicate", "disabled", "future", "changed"]
        accounts = states.enumerated().map { index, state in
            let native = index == 0, last = state == "changed"
            return ["id": native ? "native" : last ? id : "agys:demo-\(index)",
                    "name": native ? "原生 agy" : last ? name : "agys / demo-\(index)",
                    "plan": native ? "pro" : last ? "ultra-5x" : "unknown", "state": state,
                    "enabled": index < 2, "caps": ["5h": NSNull(), "7d": 62.5] as JSON]
        }
        tap("重新载入")
        try await waitFor("Gemini CLI")
        expect(labels().contains("原生 agy") && labels().contains(name) && !labels().contains(id)
               && !controls(NSButton.self).contains { $0.title == "上限" }
               && controls(NSSwitch.self).contains { $0.accessibilityLabel() == "Gemini CLI" && $0.state == .on },
               "profile names come from settings, not IDs; master switch remains")
        for text in ["就绪", "等待采集", "未找到配置", "配置为空", "配置不安全", "需要登录", "暂不可用", "账号重复", "已关闭", "状态未知", "账号已变化，请重新开启"] {
            expect(labels().contains(text), "localized account state: " + text)
        }
        let title = controls(NSTextField.self).first { $0.stringValue == name }!
        let scroll = controls(OverlayScroll.self).first!
        title.scrollToVisible(title.bounds)
        expect(scroll.documentVisibleRect.minY > 0 && title.visibleRect.contains(title.bounds),
               "last profile reachable by vertical scrolling")
        expect(title.lineBreakMode == .byTruncatingMiddle && title.toolTip == name,
               "a long profile name keeps its ends and full tooltip")
        func toggle(_ label: String) -> NSSwitch {
            let item = controls(NSSwitch.self).first { $0.accessibilityLabel() == label }
            expect(item != nil, "account switch: " + label)
            return item!
        }
        let change = toggle(name)
        expect(change.state == .off && toggle("原生 agy").state == .on && writes.count == 3,
               "changed profiles remain off until explicitly re-enabled")
        change.scrollToVisible(change.bounds)
        change.state = .on
        NSApp.sendAction(change.action!, to: change.target, from: change)
        try await waitFor("已保存")
        let sent = writes.last!, caps = dictionary(sent["caps"])
        expect(writes.count == 4 && sent.count == 6 && sent["action"] as? String == "geminiAccount"
               && sent["revision"] as? String == "c-4" && sent["id"] as? String == id
               && sent["enabled"] as? Bool == true && sent["plan"] as? String == "ultra-5x"
               && caps.count == 2 && caps["5h"] is NSNull && caps["7d"] as? Double == 62.5,
               "re-enabling sends just that row with original plan and both caps")
        let confirmed = toggle(name)
        expect(confirmed.state == .on && confirmed.visibleRect.contains(confirmed.bounds)
               && !labels().contains("账号已变化，请重新开启"), "show the acknowledged row without losing scroll position")

        tap("编辑 " + name)
        let hour = input("5 小时上限（%）"), week = input("每周上限（%）")
        let menu = controls(NSPopUpButton.self).first { $0.accessibilityLabel() == "套餐" }
        expect(menu?.itemTitles == ["未知", "Pro", "Ultra", "Ultra 5×", "Ultra 20×"] && menu?.title == "Ultra 5×"
               && hour.stringValue.isEmpty && hour.placeholderString == "100" && week.stringValue == "62.5"
               && labels().contains("原生 agy") && !toggle("Gemini CLI").isEnabled,
               "edit just one profile in the list with plan and independent caps")
        let save = controls(CommitButton.self).first!
        expect(save.visibleRect.contains(save.bounds) && hour.visibleRect.contains(hour.bounds)
               && menu!.visibleRect.contains(menu!.bounds), "expanding the last row reveals its entire form")
        hour.stringValue = "100.01"
        tap("保存")
        expect(writes.count == 4 && labels().contains { $0.contains("0.01") }, "validate new caps before sending")
        hour.stringValue = " 80.25 "
        week.stringValue = ""
        menu!.selectItem(withTitle: "Ultra 20×")
        editor.update(prefs, snapshot, busy: true)
        expect(input("5 小时上限（%）") === hour, "snapshot sync leaves the profile draft untouched")
        tap("保存")
        try await waitFor("已保存")
        let edit = writes.last!, newCaps = dictionary(edit["caps"])
        expect(writes.count == 5 && edit.count == 6 && edit["action"] as? String == "geminiAccount"
               && edit["revision"] as? String == "c-5" && edit["id"] as? String == id
               && edit["enabled"] as? Bool == true && edit["plan"] as? String == "ultra-20x"
               && newCaps.count == 2 && newCaps["5h"] as? Double == 80.25 && newCaps["7d"] is NSNull,
               "the edited profile uses the latest revision, selected tier and explicit null")
        tap("编辑 " + name)
        expect(input("5 小时上限（%）").stringValue == "80.25" && input("每周上限（%）").stringValue == ""
               && controls(NSPopUpButton.self).first?.title == "Ultra 20×", "reload server-acknowledged row values")
        let draft = toggle(name)
        draft.state = .off
        tap("取消")
        expect(writes.count == 5 && toggle(name).state == .on, "cancel discards the row draft")
        tap("编辑 " + name)
        toggle(name).state = .off
        input("5 小时上限（%）").stringValue = ""
        accounts!.reverse()
        tap("保存")
        try await waitFor("已保存")
        let reset = dictionary(writes.last!["caps"])
        expect(writes.count == 6 && writes.last!["enabled"] as? Bool == false && reset["5h"] is NSNull
               && reset["7d"] is NSNull && toggle(name).state == .off && toggle("原生 agy").state == .on,
               "disable one profile and clear both overrides without touching siblings")
        let moved = toggle(name)
        expect(moved.visibleRect.contains(moved.bounds), "keep the saved account visible when the reply changes its rank")

        accounts = Array(accounts!.reversed().prefix(3))
        tap("重新载入")
        try await waitFor("Gemini CLI")
        let card = toggle("Gemini CLI").superview!
        expect(card.visibleRect.contains(card.bounds), "three Gemini profiles and a gateway fit without clipping")
        tap("编辑 agys / demo-1")
        let expanded = toggle("Gemini CLI").superview!
        expect(expanded.frame.height + 36 <= scroll.contentSize.height, "expanded list leaves room for its heading")
    }
    @MainActor static func main() async throws {
        var calls = [URLRequest]()
        var status = 200
        var payload = pairReply
        let client = ServerClient { request in
            calls.append(request)
            return response(request, status, payload)
        }
        for bad in ["http://localhost", "https://me@x.test", "https://x.test?a", "https://x.test#frag", "https://"] {
            do {
                _ = try await client.pair(address: bad, token: sharedToken)
                expect(false, "reject invalid server")
            } catch { expect(calls.isEmpty, "validate HTTPS before sending shared token") }
        }
        for bad in ["", " \n\t", "a b", "a\nb", "a\tb", "a\u{7f}b", "a５b", String(repeating: "a", count: 257)] {
            do {
                _ = try await client.pair(address: address, token: bad)
                expect(false, "reject invalid token")
            } catch { expect(calls.isEmpty, "invalid token never submitted") }
        }
        guard let pairing = try? await client.pair(address: address + "/", token: " \t" + sharedToken + "\r\n") else {
            expect(false, "accept a mixed-case shared token with hyphens and punctuation")
            return
        }
        let post = calls[0]
        expect(post.url?.absoluteString == address + "/v1/pair" && post.httpMethod == "POST", "pair over HTTPS")
        let body = try JSONDecoder().decode([String: String].self, from: post.httpBody!)
        expect(body == ["token": sharedToken, "device": "macOS"], "preserve token except surrounding whitespace")
        expect(post.value(forHTTPHeaderField: "Content-Type") == "application/json", "JSON pairing request")
        expect(post.value(forHTTPHeaderField: "Authorization") == nil, "no bearer on token exchange")
        expect(pairing.link.serviceId == "demo" && pairing.token == secret, "decode service and credential")
        let saved = try JSONEncoder().encode(pairing.link)
        let json = String(decoding: saved, as: UTF8.self)
        expect(!json.contains(secret) && !json.contains(sharedToken), "no credentials in connection metadata")
        let link = try JSONDecoder().decode(ServerLink.self, from: saved)
        expect(link == pairing.link && link.address == address, "connection restored from non-secret metadata")
        payload = #"{"groups":{"local|claude":{"id":"local|claude","accounts":[]},"local|codex":{"id":"local|codex","accounts":[]},"local|agy-cli":{"id":"local|agy-cli","accounts":[]}},"checked":{"local":1234},"errors":{},"catalog":{}}"#
        let snap = try await client.read(link, token: secret)
        expect(snap.checked["local"] == Date(timeIntervalSinceReferenceDate: 1234), "Swift date epoch")
        let get = calls[1]
        expect(get.url?.absoluteString == address + "/v1/mac" && get.httpMethod == "GET" && get.httpBody == nil,
               "server read uses snapshot endpoint")
        expect(get.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret, "device authorization")
        let email = String(repeating: "w", count: 54) + "+qa@example.org"
        let member: JSON = ["id": "claude-abcd", "plan": "max", "cached": false, "failed": false,
                            "windows": JSON(), "excluded": [String](), "expiries": [Double](), "email": email]
        var wire: JSON = ["groups": ["local|claude": ["id": "local|claude", "accounts": [member]] as JSON],
                          "checked": JSON(), "errors": JSON(), "catalog": JSON()]
        payload = String(decoding: try JSONSerialization.data(withJSONObject: wire), as: UTF8.self)
        let identified = try await client.read(link, token: secret)
        expect(identified.group("local|claude").accounts.first?.alias == email, "decode live server email")
        let cache = try JSONEncoder().encode(identified)
        expect(!String(decoding: cache, as: UTF8.self).contains("@"), "omit server email from encoded snapshot")
        let restoredSnapshot = try JSONDecoder().decode(Snapshot.self, from: cache)
        expect(restoredSnapshot.group("local|claude").accounts.first?.alias == "账号 ABCD", "fallback without email")
        var namedMember = member
        namedMember["remark"] = "Aster"
        wire["groups"] = ["local|claude": ["id": "local|claude", "accounts": [namedMember]] as JSON]
        payload = String(decoding: try JSONSerialization.data(withJSONObject: wire), as: UTF8.self)
        let named = try await client.read(link, token: secret)
        expect(named.group("local|claude").accounts.first?.alias == "Aster  " + email,
               "decode live remark before the mailbox")
        let namedCache = String(decoding: try JSONEncoder().encode(named), as: UTF8.self)
        expect(namedCache.contains("\"remark\":\"Aster\"") && !namedCache.contains("@"),
               "persist remark locally without the mailbox")
        let namedRestored = try JSONDecoder().decode(Snapshot.self, from: Data(namedCache.utf8))
        expect(namedRestored.group("local|claude").accounts.first?.alias == "Aster",
               "restore remark after email is dropped")
        payload = pairReply
        for value in ["!", String(repeating: "~", count: 256)] {
            _ = try await client.pair(address: address, token: " " + value + "\n")
            let sent = try JSONDecoder().decode([String: String].self, from: calls.last!.httpBody!)
            expect(sent["token"] == value, "accept visible ASCII and length boundaries after trimming")
        }
        for (http, reason) in [(401, "撤销"), (403, "权限"), (302, "重定向"), (200, "格式")] {
            status = http
            payload = secret
            do {
                _ = try await client.read(link, token: secret)
                expect(false, "server error")
            } catch {
                expect(error.localizedDescription.contains(reason) && !error.localizedDescription.contains(secret),
                       "actionable error without response body")
            }
        }
        try await checkSettings(link)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let local = Source(id: "local", name: "Local fixture", url: "https://local.invalid", enabled: false)
        var settings = Preferences(sources: [local], order: ["local|codex"])
        let legacy = try JSONEncoder().encode(settings)
        expect(try JSONDecoder().decode(Preferences.self, from: legacy).server == nil, "local by default")
        settings.server = link
        let current = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(settings))
        expect(current == settings && current.order == ["local|codex"], "keep local choices across restart")
        expect(current.visible == ["local|claude", "local|codex", "local|agy-cli"], "server row order ignores local sources")
        expect(!current.shouldRefresh(read: nil, at: Date()), "server never actively polls providers")
        let ref = Date()
        let normal = Window(id: "A", weight: 1, cap: 100, used: 60, reset: ref + week)
        let fable = Window(id: "A", weight: 1, cap: 100, used: 24, reset: ref + week)
        let account = Account(id: "A", plan: "max", read: ref, cached: false, failed: false,
                              windows: ["7d": normal, "fable/7d": fable], excluded: [], expiries: [])
        let claude = Group(id: "local|claude", accounts: [account])
        var remote = snap
        remote.groups[claude.id] = claude
        remote.groups[claude.id]?.accounts[0].email = identified.group(claude.id).accounts[0].email
        let tray = Tray(prefs: current, data: remote, now: ref)
        expect(tray.lines.first?.text == "40%" && !tray.tooltip.contains("Fable"), "server tray uses the common week")
        expect(tray.tooltip.contains("Codex") && tray.tooltip.contains("Gemini") && !tray.tooltip.contains("Local fixture"),
               "server labels do not come from local preferences")
        let panel = QuotaPanel { _ in }
        panel.display(current, remote, expanded: [.provider(claude.id)], working: nil, message: nil, now: ref)
        func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
        let namedPanel = QuotaPanel { _ in }
        namedPanel.display(
            current, named, expanded: [.provider("local|claude")], working: nil, message: nil, now: ref)
        let namedLabels = views(namedPanel.view).compactMap { ($0 as? NSTextField)?.stringValue }
        expect(namedLabels.contains("Aster  " + email), "panel shows remark and email together")
        namedPanel.display(
            current, named, expanded: [.provider("local|claude")], working: nil, message: nil,
            emailsHidden: true, now: ref)
        let hiddenLabels = views(namedPanel.view).compactMap { ($0 as? NSTextField)?.stringValue }
        expect(hiddenLabels.contains("账号 1") && hiddenLabels.allSatisfy { !$0.contains("Aster") && !$0.contains("@") },
               "hidden panel removes remark and email")
        @MainActor func branded(_ root: NSView) -> Bool {
            guard let title = root.subviews.compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == "QuotaPace" }),
                let logo = root.subviews.compactMap({ $0 as? NSImageView }).first(where: {
                    $0.image != nil && $0.frame.minX < 26 && $0.frame.minY < 26 && $0.frame.width >= 22
                }) else { return false }
            return title.frame.minX >= logo.frame.maxX && title.frame.minX < 65 && title.frame.minY < 26
                && title.frame.width >= (title.cell?.cellSize.width ?? 0)
        }
        expect(branded(panel.view), "app icon and name at top left of account details")
        let labels = views(panel.view).compactMap { ($0 as? NSTextField)?.stringValue }
        expect(labels.contains("Codex") && labels.contains("Gemini")
            && labels.contains(percent(claude.pool(ref, "fable/7d").remaining)),
               "server overview")
        let meters = views(panel.view).compactMap { $0 as? Meter }
        expect(meters.first?.used == 60 && labels.contains("Fable") && !labels.contains { $0.contains("实际可用") },
               "common weekly allowance precedes Fable, whose effective usage respects both caps")
        expect(labels.contains("刚刚") && labels.contains { $0.hasSuffix(" 重置 +60%") }
               && !labels.contains { $0.contains("→") }, "relative observation and signed recovery")
        let actions = views(panel.view).compactMap { $0 as? TapButton }.filter { !($0 is RowButton) }
        expect(!actions.contains { $0.title.contains("管理") } && labels.contains(email),
               "the single server account is read-only and shows its full address")
        expect(actions.contains { $0.title == "同步读数" } && !actions.contains { $0.toolTip?.hasPrefix("刷新 ") == true },
               "one read-only sync action without account or provider refreshes")
        try await manageSettings(current, remote)
        try await manageGemini(current, remote)
        settings.server = nil
        expect(try JSONDecoder().decode(Preferences.self, from: legacy) == settings, "local preferences preserved")
        var store = [String: String]()
        var writable = true
        let keys = ServerKeys(load: { store[$0] }, save: { key, value in
            guard writable else { return false }
            store[key] = value.isEmpty ? nil : value
            return true
        })
        let cached = Snapshot(groups: ["local|codex": Group(id: "local|codex", accounts: [account])])
        let board = Dashboard(prefs: settings, snapshot: cached, persistent: false, serverClient: client, serverKeys: keys)
        defer { board.shutdown() }
        payload = pairReply.replacingOccurrences(of: secret, with: sharedToken)
        do {
            try await board.connect(address: address, token: " " + sharedToken + " ")
            expect(false, "do not save a shared token echoed as the device credential")
        } catch {
            expect(store.isEmpty && board.prefs.server == nil && !error.localizedDescription.contains(sharedToken),
                   "reject echoed credential without exposing it or changing local state")
        }
        payload = pairReply
        writable = false
        do {
            try await board.connect(address: address, token: sharedToken)
            expect(false, "deny failed secret storage")
        } catch {
            expect(board.prefs.server == nil && store.isEmpty, "key write failure preserves local mode")
            expect(error.localizedDescription.contains("quotapace") && error.localizedDescription.contains("重试"),
                   "credential file failure allows retry with the same token")
        }
        writable = true
        let snapshotBody = String(decoding: try JSONEncoder().encode(remote), as: UTF8.self)
        var history = [URLRequest]()
        var delay = false
        let transport = ServerClient { request in
            history.append(request)
            if request.httpMethod == "POST" { return response(request, 200, pairReply) }
            if delay { try? await Task.sleep(nanoseconds: 60_000_000) }
            return response(request, status, snapshotBody)
        }
        let live = Dashboard(prefs: settings, snapshot: cached, persistent: false, serverClient: transport, serverKeys: keys)
        defer { live.shutdown() }
        @MainActor func idle(_ dashboard: Dashboard) async throws {
            let until = Date() + 3
            while dashboard.working != nil && Date() < until { try await Task.sleep(nanoseconds: 5_000_000) }
            expect(dashboard.working == nil, "refresh completed")
        }
        try await live.connect(address: address, token: sharedToken)
        expect(live.prefs.server != nil && Array(store.values) == [secret], "store only the device credential")
        expect(live.data.group("local|codex").accounts.isEmpty, "no local cache during server load")
        try await idle(live)
        expect(live.data.group(claude.id).hasFable, "paired dashboard fetched remote snapshot")
        let savedSettings = live.prefs
        let detail = Disclosure.provider(claude.id)
        let child = Disclosure.account(claude.id, account.id)
        live.handle(.toggle(detail))
        live.handle(.toggle(child))
        live.handle(.toggleEmails)
        expect(live.emailsHidden && live.prefs == savedSettings && live.expanded == [detail, child],
               "hiding emails preserves the expanded row and leaves preferences alone")
        let restored = Dashboard(prefs: live.prefs, snapshot: cached, persistent: false, serverClient: transport, serverKeys: keys)
        expect(!restored.emailsHidden, "a fresh session starts with emails visible")
        expect(restored.data.groups.isEmpty, "remote restart ignores local snapshot")
        restored.request(.discover)
        try await idle(restored)
        expect(restored.data.group(claude.id).hasFable && history.filter { $0.httpMethod == "POST" }.count == 1
               && history.last?.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret,
               "reuse saved device key on restart without another token exchange")
        restored.shutdown()
        for scope in [Scope.sync, .all, .account(claude.id, "A"), .provider(claude.id)] {
            let before = history.count
            live.request(scope)
            try await idle(live)
            expect(history.count == before + 1 && history.last?.url?.path == "/service/v1/mac"
                   && history.last?.httpMethod == "GET", "each refresh is exactly one server read")
            expect(live.emailsHidden && live.expanded == [detail, child], "refresh preserves visibility and row state")
        }
        status = 503
        live.request(.sync)
        try await idle(live)
        expect(live.data.group(claude.id).hasFable && live.data.errors["local"] != nil, "transient errors retain server data")
        status = 401
        live.request(.all)
        try await idle(live)
        expect(live.data.groups.isEmpty && live.data.errors["local"]?.contains("撤销") == true
               && live.data.errors["local"]?.contains("本机") == true && live.data.errors["local"]?.contains("重新连接") == true,
               "revocation clears data and points to the device tab for reconnection")
        status = 200
        delay = true
        live.request(.all)
        try await Task.sleep(nanoseconds: 10_000_000)
        try live.disconnect()
        try await idle(live)
        expect(store.isEmpty && live.prefs == settings, "revert removes key and restores local configuration")
        expect(live.data.group("local|codex").accounts.count == 1 && live.data.groups[claude.id] == nil,
               "late server responses cannot overwrite local data")
        var submitted = false, removals = 0
        let editor = SettingsWindow(prefs: settings, snapshot: cached, apply: { _ in }, discover: {},
            connect: { host, value in
                _ = try await client.pair(address: host, token: value)
                submitted = host == address && value == sharedToken
            },
            disconnect: { removals += 1 })
        defer { editor.close() }
        @MainActor func buttons() -> [NSButton] {
            views(editor.window!.contentView!).compactMap { $0 as? NSButton }
        }
        @MainActor func textFields() -> [NSTextField] {
            views(editor.window!.contentView!).compactMap { $0 as? NSTextField }
        }
        @MainActor func tap(_ title: String) {
            guard let button = buttons().first(where: { $0.title == title && $0.isEnabled }) else {
                expect(false, "missing enabled button " + title)
                return
            }
            expect(button.frame.width >= (button.cell?.cellSize.width ?? 0) - 1, "button fits " + title)
            button.performClick(nil)
        }
        editor.render(1)
        expect(branded(editor.window!.contentView!), "local settings identity")
        tap("连接服务器")
        expect(branded(editor.window!.contentView!), "pairing form identity")
        let draft = textFields().first { $0 is NSSecureTextField }!
        draft.stringValue = sharedToken
        tap("取消")
        expect(draft.stringValue.isEmpty && !submitted, "cancel clears unsent credentials")
        tap("连接服务器")
        let fields = textFields().filter { $0.isEditable }
        expect(fields.count == 2 && fields[1] is NSSecureTextField, "HTTPS URL and secure token entry")
        expect(fields.allSatisfy { $0.stringValue.isEmpty }, "no preset production URL or token")
        expect(fields[1].accessibilityLabel() == "Token" && fields[1].placeholderString?.contains("区分大小写") == true,
               "accessible token field explains case sensitivity")
        let hints = textFields().filter { !$0.isEditable && $0.stringValue.contains("Token") }
        expect(hints.contains { $0.stringValue == "Token" } && hints.contains { $0.stringValue.contains("~/.config/quotapace") }
               && hints.allSatisfy { $0.frame.width >= ($0.cell?.cellSize.width ?? 0) }, "visible token and storage hints fit")
        fields[0].stringValue = address
        fields[1].stringValue = sharedToken
        editor.update(settings, cached, busy: true)
        status = 401
        payload = sharedToken
        tap("连接")
        let retryDeadline = Date() + 3
        while !fields[1].isEnabled && Date() < retryDeadline { try await Task.sleep(nanoseconds: 5_000_000) }
        expect(!submitted && fields[1].isEnabled && fields[1].stringValue.isEmpty,
               "a failed connection clears the token and permits retry")
        expect(textFields().contains { $0.stringValue.contains("Token 无效") }
               && textFields().allSatisfy { !$0.stringValue.contains(sharedToken) }, "invalid token error hides credentials")
        status = 200
        payload = pairReply
        fields[1].stringValue = sharedToken
        tap("连接")
        let submitDeadline = Date() + 3
        while !submitted && Date() < submitDeadline { try await Task.sleep(nanoseconds: 5_000_000) }
        expect(submitted && fields[1].stringValue.isEmpty, "settings accepts a retry and clears the token")
        editor.update(current, remote, busy: false)
        expect(!buttons().contains { $0.title == "添加来源…" }, "remote view hides local source editing")
        editor.render(2)
        let serverActions = buttons().map(\.title)
        expect(serverActions.filter { $0 == "删除服务器" }.count == 1 && !serverActions.contains { $0.contains("连接")
               || $0.contains("断开") || $0 == "同步读数" }, "one server action on the device page")
        expect(textFields().contains { $0.stringValue == address } && !textFields().contains { $0.stringValue.contains("Token") },
               "show address without pairing instructions")
        editor.render(0)
        expect(!buttons().contains { $0.toolTip?.hasPrefix("上移 ") == true }, "server order fixed")
        editor.render(2)
        editor.showWindow(nil)
        for confirm in [false, true] {
            tap("删除服务器")
            guard let sheet = editor.window?.attachedSheet, let content = sheet.contentView else {
                expect(false, "removal requires confirmation")
                return
            }
            expect(removals == 0, "opening the confirmation does not remove a connection")
            let options = views(content).compactMap { $0 as? NSButton }
            expect(options.contains { $0.title == "删除" && $0.hasDestructiveAction } && options.contains { $0.title == "取消" },
                   "confirmation offers delete and cancel")
            let label = confirm ? "删除" : "取消"
            options.first { $0.title == label }!.performClick(nil)
            let end = Date() + 4
            while (editor.window?.attachedSheet != nil || (confirm && removals == 0)) && Date() < end {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            expect(editor.window?.attachedSheet == nil && removals == (confirm ? 1 : 0), "only confirm removes the saved server")
        }
        print("PASS \(count) QuotaPace Server checks")
    }
}