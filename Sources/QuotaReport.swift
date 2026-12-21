import Foundation

/// Everything in a report uses the same observation time, even across a reset boundary.
struct QuotaReport {
  typealias Failure = QuotaCommand.Failure
  let query: QuotaCommand
  let prefs: Preferences
  let now: Date
  let sections: [Section]
  let selected: Row?
  var mode: Perspective { query.perspective ?? prefs.perspective }
  var walletAllowed: Bool { prefs.server?.scopes.contains("wallet") ?? true }
  static let periods = ["5h", "7d", "fable/7d", "month"]

  struct Row {
    let account: Account
    let code: String
    let name: String
    let index: Int
  }

  struct Section {
    let group: Group
    let checked: Date?
    let failed: Bool
    let rows: [Row]
    var provider: String { family(group.provider) }
  }

  init(query: QuotaCommand, prefs: Preferences, snapshot: Snapshot, now: Date) throws {
    self.query = query
    self.prefs = prefs
    self.now = now
    let groups = prefs.selected.map(snapshot.group).filter {
      query.provider == nil || family($0.provider) == query.provider
    }
    guard !groups.isEmpty else { throw Failure(5, "Mac 应用当前没有选择该供应商。") }
    let ids = Dictionary(grouping: groups, by: { family($0.provider) }).mapValues {
      $0.flatMap { $0.accounts.map(\.id) }
    }
    // Extend only colliding suffixes. Order and provider filtering never determine an account's code.
    var codes = [String: String]()
    for keys in ids.values {
      guard Set(keys).count == keys.count else { throw Failure(4, "账号标识重复，无法区分读数。") }
      var pending = keys
      var length = 4
      while !pending.isEmpty {
        let bySuffix = Dictionary(grouping: pending, by: { String($0.suffix(length)).uppercased() })
        pending = []
        for (code, matching) in bySuffix {
          if matching.count == 1 {
            codes[matching[0]] = code
          } else if length < 64 {
            pending += matching
          } else {
            throw Failure(4, "账号标识无效。")
          }
        }
        length += 1
      }
    }
    sections = groups.map { g in
      let rows = g.accounts.enumerated().map { i, a in
        Row(
          account: a, code: codes[a.id] ?? "",
          name: g.accountName(at: i, emailsHidden: query.hidden),
          index: i + 1)
      }
      return Section(
        group: g, checked: snapshot.checked[g.source], failed: snapshot.errors[g.source] != nil,
        rows: rows)
    }
    if let selector = query.selector {
      let matches = sections.flatMap(\.rows).filter {
        $0.code.lowercased() == selector || $0.account.email?.lowercased() == selector
      }
      guard matches.count == 1 else {
        throw Failure(5, matches.isEmpty ? "未找到账号，请查看供应商列表。" : "匹配到多个账号，请使用唯一代号。")
      }
      selected = matches[0]
    } else {
      selected = nil
    }
  }

  private let formatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.timeZone = .current
    return f
  }()
  func timestamp(_ date: Date) -> String { formatter.string(from: date) }
  private func value<T>(_ x: T?) -> Any {
    if let x { return x }
    return NSNull()
  }
  private func date(_ d: Date?) -> Any { value(d.map(timestamp)) }
  private func measures(_ pool: Pool) -> JSON {
    let pace = pool.used.flatMap { used in pool.tick.map { used - $0 } }
    return [
      "usedPct": value(pool.used), "remainingPct": value(pool.remaining),
      "expectedUsedPct": value(pool.tick),
      "paceUsedPp": value(pace), "estimated": pool.estimated,
    ]
  }
  private func identity(_ row: Row) -> JSON {
    if query.hidden { return ["alias": row.name] }
    return [
      "accountKey": row.account.id, "code": row.code, "email": value(row.account.email),
      "remark": value(row.account.remark),
    ]
  }
  func accountStatus(_ a: Account) -> String {
    if a.failed { return "failed" }
    if a.windows.isEmpty { return "missing" }
    if prefs.server == nil && prefs.shouldRefresh(read: a.measuredAt, at: now) { return "stale" }
    let states = a.windows.filter { !a.excluded.contains($0.key) }.map {
      a.reading($0.key, $0.value.current(now), offline: false).status
    }
    if states.contains("estimated") { return "estimated" }
    if a.measuredAt == nil || states.contains(where: { !["unused", "ok"].contains($0) }) {
      return "partial"
    }
    return "ok"
  }
  private func wallet(_ credits: Decimal?, _ quantity: Int?, _ dates: [Date?]) -> Any {
    guard walletAllowed, credits != nil || quantity != nil else { return NSNull() }
    return [
      "credits": value(credits), "quantity": value(quantity), "expiries": dates.map(date),
      "nearestExpiryAt": date(dates.compactMap { $0 }.min()),
    ] as JSON
  }
  private func account(_ row: Row, _ section: Section) -> JSON {
    let a = row.account
    var out = identity(row)
    out["provider"] = section.provider
    out["plan"] = a.plan
    out["readAt"] = date(a.measuredAt)
    out["cachedAt"] = date(a.cached ? a.read : nil)
    out["status"] = accountStatus(a)
    out["failed"] = a.failed
    out["issues"] = a.readingIssues.map(\.json)
    out["excluded"] = a.excluded.filter(Self.periods.contains)
    var windows = JSON()
    for key in Self.periods {
      guard !a.excluded.contains(key), let original = a.windows[key] else { continue }
      let raw = Pool([original], now: now)
      let rawWindow = raw.rows[0]
      let pool = key == "fable/7d" ? (a.fableColumnPool(now) ?? raw) : raw
      var metrics = measures(pool)
      let state = a.reading(key, rawWindow, offline: section.failed || section.group.sourceUnavailable)
      metrics["status"] = state.status
      metrics["issues"] = state.issues.map(\.json)
      metrics["rawUsedPct"] = value(rawWindow.used)
      metrics["capPct"] = value(rawWindow.cap)
      metrics["weight"] = value(rawWindow.weight)
      metrics["weightEstimated"] =
        a.rateLabel(section.group.provider, window: key)?.hasPrefix("≈") ?? false
      metrics["resetAt"] = date(rawWindow.reset)
      if key == "fable/7d" {
        metrics["usableFablePct"] = value(a.fableProgress(now)?.remaining)
      }
      windows[key] = metrics
    }
    out["windows"] = windows
    if section.provider == "codex" {
      let dates = a.tickets(now)
      out["wallet"] = wallet(a.credits, a.quantity.map { _ in dates.count }, dates)
    }
    return out
  }
  func status(_ section: Section) -> String {
    let g = section.group
    if section.failed { return "stale" }
    if let status = g.status { return status }
    if g.issue?.contains("登录") == true { return "auth" }
    if g.accounts.isEmpty { return "missing" }
    if g.issue?.contains("过期") == true || g.issue?.contains("同步失败") == true { return "stale" }
    if prefs.server == nil
      && g.accounts.contains(where: { prefs.shouldRefresh(read: $0.measuredAt, at: now) })
    {
      return "stale"
    }
    if g.pool(now).estimated { return "estimated" }
    if !g.weeklyIssues(now).isEmpty { return "partial" }
    return "ok"
  }

  func calendarEvents() -> [(Section, Recovery)] {
    sections.flatMap { section in section.group.pool(now).events.map { (section, $0) } }
      .sorted { $0.1.at < $1.1.at }
  }

  func owners(_ section: Section, _ recovery: Recovery) -> [Row] {
    let ids = Set(recovery.ids)
    return section.rows.filter { ids.contains($0.account.id) }
  }

  private func event(_ section: Section, _ recovery: Recovery) -> JSON {
    [
      "provider": section.provider, "at": timestamp(recovery.at),
      "recoveryPp": value(recovery.gain),
      "owners": owners(section, recovery).map(identity),
    ]
  }

  func incomplete(_ pool: Pool) -> Bool {
    pool.rows.contains { $0.reset == nil && $0.remaining != 100 }
  }

  private func summary(_ section: Section, _ key: String, detail: Bool) -> JSON {
    let pool = section.group.pool(now, key)
    var out = measures(pool)
    let next = pool.events.first
    out["nextResetAt"] = date(
      incomplete(pool) ? nil : (next?.at ?? pool.rows.compactMap(\.reset).min()))
    out["recoveryPp"] = value(incomplete(pool) ? nil : next?.gain)
    let issues = pool.issues(for: key)
    out["note"] = value(issues.first?.message)
    out["issues"] = issues.map(\.json)
    if detail { out["events"] = pool.events.map { event(section, $0) } }
    return out
  }

  private func provider(_ section: Section, detail: Bool) -> JSON {
    let g = section.group
    var out: JSON = [
      "provider": section.provider, "status": status(section), "accountCount": g.accounts.count,
      "issues": g.weeklyIssues(now, failed: section.failed).map(\.json),
      "readAt": date(g.accounts.contains { $0.cached } ? nil : g.oldest),
      "checkedAt": date(section.checked), "weekly": summary(section, "7d", detail: detail),
    ]
    if g.hasFable {
      var fable = summary(section, "fable/7d", detail: detail)
      fable["usableFablePct"] = value(g.usableFable(now))
      out["fable"] = fable
    }
    if section.provider == "codex" {
      let w = g.wallet(now)
      let balance = g.accounts.contains { $0.credits != nil } ? w.credits : nil
      let count = g.accounts.contains { $0.quantity != nil } ? w.cards.count : nil
      out["wallet"] = wallet(balance, count, w.cards.map(\.1))
    }
    if detail { out["accounts"] = section.rows.map { account($0, section) } }
    return out
  }

  func document() -> JSON {
    var out = JSON()
    if let row = selected,
      let section = sections.first(where: { s in s.rows.contains { $0.account.id == row.account.id }
        })
    {
      out = account(row, section)
      out["providerStatus"] = status(section)
      out["providerIssues"] = section.group.weeklyIssues(now, failed: section.failed).map(\.json)
      out["checkedAt"] = date(section.checked)
    } else if query.provider != nil, sections.count == 1 {
      out = provider(sections[0], detail: true)
    } else {
      out["providers"] = sections.map { provider($0, detail: query.all || query.provider != nil) }
      if query.calendar || query.all { out["events"] = calendarEvents().map { event($0.0, $0.1) } }
    }
    out["schemaVersion"] = 1
    out["asOf"] = timestamp(now)
    out["source"] = prefs.server == nil ? "localSnapshot" : "server"
    out["walletAllowed"] = walletAllowed
    return out
  }
}
