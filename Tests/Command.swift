import Foundation

@main struct CommandTests {
  static var count = 0
  static func check(_ value: Bool, _ note: String, line: Int = #line) {
    guard value else {
      print("FAIL \(line) \(note)")
      exit(1)
    }
    count += 1
  }

  static func main() async throws {
    let now = instant("2026-12-17T18:00:00+08:00")!
    let link = ServerLink(
      address: "https://example.org", serviceId: "fixture", scopes: ["detail", "wallet"],
      pairingID: UUID())
    var prefs = Preferences(
      sources: [Source(id: "local", name: "Test")], order: ["local|codex"], perspective: .used,
      server: link)
    let a = Account(
      id: "codex-00000001a71c", plan: "plus", read: now - 240, cached: false, failed: false,
      windows: [
        "7d": Window(
          id: "codex-00000001a71c", weight: 1, cap: 80, used: 48, reset: now + 42 * 3600),
        "5h": Window(
          id: "codex-00000001a71c", weight: 1, cap: 100, used: 35, reset: now + 9000,
          duration: 18000),
      ],
      excluded: [], credits: 12.5, quantity: 3, expiries: [now - 2, now + 7200],
      email: "lin@example.org")
    var snap = Snapshot(
      groups: ["local|codex": Group(id: "local|codex", accounts: [a])], checked: ["local": now - 30]
    )
    var httpStatus = 200
    let keys = ServerKeys(
      load: { key in
        check(key == link.keyID, "Use the existing pairing")
        return "fixture-credential"
      }, save: { _, _ in fatalError("must not persist anything") })
    let client = ServerClient { request in
      check(
        request.httpMethod == "GET" && request.url?.absoluteString == "https://example.org/v1/mac"
          && request.httpBody == nil, "only GET the existing Mac snapshot")
      let data = try JSONEncoder().encode(snap)
      var document = dictionary(try JSONSerialization.jsonObject(with: data))
      var groups = dictionary(document["groups"])
      for (key, g) in snap.groups {
        var group = dictionary(groups[key])
        var rows = group["accounts"] as! [JSON]
        for i in rows.indices { rows[i]["email"] = g.accounts[i].email }
        group["accounts"] = rows
        groups[key] = group
      }
      document["groups"] = groups
      return (
        try JSONSerialization.data(withJSONObject: document),
        HTTPURLResponse(
          url: request.url!, statusCode: httpStatus, httpVersion: nil, headerFields: nil)!
      )
    }
    func answer(_ args: [String], width: Int = 98, colors: Bool = false) async throws -> String {
      let command = try QuotaCommand(args)
      return try await command.execute(
        preferences: { prefs }, local: { snap }, client: client, keys: keys,
        clock: { now }, width: width, colors: colors)
    }
    func json(_ args: [String]) async throws -> JSON {
      let text = try await answer(args + ["--json"])
      check(
        !text.contains("fixture-credential") && !text.contains("https://")
          && !text.contains("\u{1b}"),
        "clean machine output")
      return dictionary(try JSONSerialization.jsonObject(with: Data(text.utf8)))
    }
    let originalSnapshot = snap
    func short(_ used: Double?, _ reset: Date?, failed: Bool = false) {
      var row = a
      row.windows["5h"]?.used = used
      row.windows["5h"]?.reset = reset
      row.failed = failed
      snap.groups["local|codex"]?.accounts = [row]
    }
    func shortResult() async throws -> JSON {
      let obj = try await json(["codex", "A71C"])
      return dictionary(dictionary(obj["windows"])["5h"])
    }
    short(0, nil)
    let inactive = try await shortResult()
    check(inactive["status"] as? String == "unused", "zero with no reset is an unused short window")
    check(
      inactive["paceUsedPp"] is NSNull && inactive["remainingPct"] as? Double == 100
        && (inactive["issues"] as? [JSON])?.isEmpty == true, "unused is normal")
    let clean = try await json(["codex"])
    check(clean["status"] as? String == "ok", "short window does not taint weekly pool")
    let inactiveText = try await answer(["--all"])
    check(
      inactiveText.contains("尚未使用") && !inactiveText.contains("配速 —")
        && !inactiveText.contains("部分读数不完整") && !inactiveText.contains("匀速应使用 —"), "idle text")
    short(0, now + 9000)
    let active = try await shortResult()
    check(
      active["status"] as? String == "ok" && active["expectedUsedPct"] as? Double == 50,
      "active zero has pace")
    short(0, now - 1)
    let pending = try await shortResult()
    check(pending["status"] as? String == "estimated", "pending reset is not unused")
    short(30, nil)
    let noDate = try await shortResult()
    check(
      (noDate["issues"] as? [JSON])?.first?["code"] as? String == "missing_reset_time",
      "missing reset scoped")
    let usage = try await answer(["--all"])
    check(
      usage.components(separatedBy: "未返回重置时间").count == 2 && !usage.contains("部分读数"),
      "one direct explanation")
    let cal = try await answer(["calendar"])
    check(!cal.contains("配速") && !cal.contains("时间不全"), "only weekly issues in calendar")
    short(nil, nil, failed: true)
    let failed = try await shortResult()
    check(
      failed["status"] as? String == "missing" && failed["usedPct"] is NSNull,
      "no false zero on failure")
    snap = originalSnapshot
    do {
      let account = try await json(["codex", "A71C"])
      let weekly = dictionary(dictionary(account["windows"])["7d"])
      check(num(weekly["usedPct"]) == 60 && num(weekly["remainingPct"]) == 40, "effective quota")
      check(num(weekly["rawUsedPct"]) == 48 && num(weekly["capPct"]) == 80, "original scale")
      check(num(weekly["paceUsedPp"]) == -15 && num(weekly["expectedUsedPct"]) == 75, "pace sign")
      check(
        account["email"] as? String == a.email && account["accountKey"] as? String == a.id,
        "authorized identity")
      let wallet = dictionary(account["wallet"])
      let dates = wallet["expiries"] as? [Any] ?? []
      check(
        num(wallet["credits"]) == 12.5 && dates.count == 2 && dates.last is NSNull,
        "wallet includes undated only once")
    } catch { check(false, "account query failed: \(error)") }
    let c = Account(
      id: "claude-00000000ab12", plan: "max", read: now - 60, cached: false, failed: false,
      windows: [
        "7d": Window(id: "claude-00000000ab12", weight: 5, cap: 100, used: 90, reset: now + week),
        "fable/7d": Window(
          id: "claude-00000000ab12", weight: 2.5, cap: 100, used: 30, reset: now + 3600),
      ],
      excluded: [], expiries: [], email: "alex@example.org")
    snap.groups["local|claude"] = Group(id: "local|claude", accounts: [c])
    snap.groups["local|agy-cli"] = Group(id: "local|agy-cli", accounts: [], issue: "采集端需重新登录")
    let full = try await json(["--all"])
    let providers = full["providers"] as? [JSON] ?? []
    check(
      providers.compactMap { $0["provider"] as? String } == ["claude", "codex", "gemini", "opencode-go"],
      "ordered providers")
    let fable = dictionary(providers[0]["fable"])
    check(
      num(fable["usableFablePct"]) == 20 && (fable["events"] as? [JSON])?.count == 1,
      "separate Fable recovery and actual allowance")
    check(providers[2]["status"] as? String == "auth", "reauthentication is not zero quota")
    let events = full["events"] as? [JSON] ?? []
    check(
      events.count == 2 && num(events[0]["recoveryPp"]) == 60
        && instant(events.last?["at"]) == now + week,
      "common schedule includes seven days exactly")
    check((try await json(["calendar"])["events"] as? [JSON])?.count == 2, "calendar events")
    check(
      (try await json([])["providers"] as? [JSON])?.first?["accounts"] == nil,
      "overview excludes account details"
    )
    let anon = try await answer(["--all", "--hide-email", "--json"])
    check(
      !anon.contains("@") && !anon.contains("a71c") && !anon.contains("A71C")
        && !anon.contains("accountKey")
        && anon.contains("账号 1"), "hidden details and schedule")
    var remarked = a
    remarked.remark = "Aster"
    snap.groups["local|codex"]?.accounts = [remarked]
    let namedJson = try await json(["codex", "A71C"])
    check(
      namedJson["remark"] as? String == "Aster" && namedJson["email"] as? String == a.email,
      "visible JSON keeps remark beside email")
    let namedHidden = try await answer(["codex", "--hide-email"])
    check(
      namedHidden.contains("账号 1") && !namedHidden.contains("Aster") && !namedHidden.contains("@"),
      "hidden terminal removes remark and email")
    let namedVisible = try await answer(["codex"])
    check(namedVisible.contains("Aster  lin@example.org"), "visible terminal shows both identity parts")
    snap.groups["local|codex"]?.accounts = [a]
    let byEmail = try await json(["codex", "LIN@example.org", "--remaining"])
    check(byEmail["code"] as? String == "A71C", "lookup by email")
    prefs.server = ServerLink(
      address: link.address, serviceId: link.serviceId, scopes: ["detail"],
      pairingID: link.pairingID)
    let restricted = try await json(["codex"])
    check(
      restricted["wallet"] is NSNull
        && (restricted["accounts"] as? [JSON])?.first?["wallet"] is NSNull,
      "wallet permission enforced")
    prefs.server = link
    httpStatus = 401
    do {
      _ = try await json([])
      check(false, "cannot fall back to previous data")
    } catch let e as QuotaCommand.Failure { check(e.code == 3, "expired authorization") }
    for (http, target, forbidden) in [(401, "重新连接", "权限不足"), (403, "权限", "已失效")] {
      httpStatus = http
      do {
        _ = try await answer([])
        check(false, "access denied")
      } catch let e as QuotaCommand.Failure {
        check(
          e.code == 3 && e.message.contains(target) && !e.message.contains(forbidden),
          "separate device access errors")
      }
    }
    httpStatus = 200
    do {
      let summary = try await answer([])
      for word in [
        "QuotaPace", "Claude (1)", "Fable", "实际可用 20%", "Codex (1)", "12.50 Credits", "2 张重置卡",
        "配速", "读数",
        "-15%", "-60%", "重新登录 agy", "█", "│",
      ] {
        check(summary.contains(word), "overview needs \(word)")
      }
      check(!summary.contains("@") && !summary.contains("\u{1B}"), "plain overview")
      let claude = try await answer(["claude"])
      check(
        claude.contains("通用") && claude.contains("Fable") && claude.contains("-90%")
          && claude.contains("-30%"),
        "both schedules")
      let detail = try await answer(["codex"])
      check(
        detail.contains("A71C") && detail.contains("lin@example.org") && detail.contains("5h")
          && detail.contains("7d") && detail.contains("重置卡"), "account table")
      let single = try await answer(["codex", "a71c"])
      for word in [
        "上限 80%", "原始已用 48%", "已用 60%", "匀速应使用 75%", "5 小时", "7 天", "-15%", "第 1 张到期",
        "12.50 Credits",
      ] {
        check(single.contains(word), "single needs \(word)")
      }
      let calendar = try await answer(["calendar", "--remaining"])
      check(
        calendar.contains("+60%") && calendar.contains("+90%") && !calendar.contains("Fable"),
        "calendar uses signed common change")
      let all = try await answer(["--all", "--hide-email", "--remaining"], width: 42)
      check(
        !all.contains("@") && !all.contains("A71C") && all.contains("账号 1")
          && all.contains("剩余 40%")
          && all.contains("+15%"), "narrow, anonymous, remaining")
      let color = try await answer(["--all"], colors: true)
      let plain = try await answer(["--no-color"], colors: true)
      check(color.contains("\u{1B}[") && !plain.contains("\u{1B}"), "color switch")
    } catch { check(false, "terminal query failed: \(error)") }
    let b = Account(
      id: "codex-00000002a71c", plan: "plus", read: now, cached: false, failed: false,
      windows: [
        "7d": Window(id: "codex-00000002a71c", weight: 1, cap: 80, used: 0, reset: now + week + 1)
      ],
      excluded: [], credits: 0, quantity: 0, expiries: [], email: "kai@example.org")
    snap.groups["local|codex"]?.accounts = [a, b]
    let first = try await json(["codex", "lin@example.org"])
    let longer = first["code"] as? String ?? ""
    check(longer == "1A71C", "lengthen colliding codes")
    snap.groups["local|codex"]?.accounts.reverse()
    check(
      (try await json(["codex", longer]))["email"] as? String == a.email, "stable after reordering")
    let zero = try await answer(["codex", "2A71C"])
    check(
      zero.contains("已用 0%") && !zero.contains("Credits") && !zero.contains("重置卡"),
      "zero vs missing")
    let anon2 = try await answer(["codex", "--hide-email"])
    check(
      anon2.contains("账号 2") && !anon2.contains("A71C") && !anon2.contains("@"),
      "wallet and event labels")
    do {
      _ = try await json(["codex", "A71C"])
      check(false, "short collision")
    } catch let e as QuotaCommand.Failure { check(e.code == 5, "ambiguous suffix rejected") }
    let old = prefs
    prefs.server = nil
    snap.groups["local|codex"]?.accounts[0].read = now - 3600
    let local = try await json(["codex"])
    check(
      local["source"] as? String == "localSnapshot" && local["status"] as? String == "stale",
      "local fallback reports staleness")
    snap.groups["local|codex"]?.accounts[0].windows["7d"]?.reset = now - 1
    snap.groups["local|codex"]?.accounts[0].read = now
    let estimated = try await json(["codex", "2A71C"])
    check(estimated["status"] as? String == "estimated", "post-reset estimate")
    prefs = old
    var file = dictionary(try JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs)))
    file["identityAgent"] = "/example/agent.sock"
    let imported = try JSONDecoder().decode(
      Preferences.self, from: JSONSerialization.data(withJSONObject: file))
    let persisted = dictionary(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(imported)))
    check(
      persisted["identityAgent"] as? String == "/example/agent.sock"
        && prefs.server == imported.server,
      "retain local SSH agent with server connected")
    check(
      imported.localRules([:])["identity_agent"] as? String == "/example/agent.sock",
      "local metadata still uses existing agent")
    check(
      prefs.localRules(["identity_agent": "old"])["identity_agent"] as? String == "old",
      "other users retain old fallback")
    let ca = try await json(["claude", "AB12"])
    check(
      num(dictionary(dictionary(ca["windows"])["fable/7d"])["usableFablePct"]) == 20,
      "Fable actual available per account")
    let missing = try await json(["gemini"])
    check(dictionary(missing["weekly"])["remainingPct"] is NSNull, "unknown value stays null")
    let rendered = try await answer([])
    check(!rendered.contains(" \n"), "no trailing blanks in incomplete rows")
    prefs.showCount = false
    prefs.perspective = .remaining
    let custom = try await answer([])
    check(!custom.contains("Claude (1)") && custom.contains("+90%"), "Mac display preferences")
    let override = try await answer(["--used"])
    check(override.contains("-90%") && prefs.perspective == .remaining, "transient overrides")
    let noAccess = ServerKeys(load: { _ in nil }, save: { _, _ in false })
    do {
      _ = try await QuotaCommand([]).execute(
        preferences: { prefs }, local: { fatalError("Never read cached local data") },
        client: client,
        keys: noAccess)
      check(false, "missing grant must stop")
    } catch let e as QuotaCommand.Failure { check(e.code == 3, "cannot read grant") }
    httpStatus = 503
    do {
      _ = try await json([])
      check(false, "service down")
    } catch let e as QuotaCommand.Failure { check(e.code == 4, "transport errors") }
    httpStatus = 200
    print("Command checks passed: \(count)")
  }
}
