import Darwin
import Foundation

struct QuotaTerminal {
  typealias Section = QuotaReport.Section
  typealias Row = QuotaReport.Row
  let report: QuotaReport
  let width: Int
  let colors: Bool
  var now: Date { report.now }
  var mode: Perspective { report.mode }
  var hidden: Bool { report.query.hidden }
  static var columns: Int {
    var size = winsize()
    if ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 { return Int(size.ws_col) }
    return max(20, Int(ProcessInfo.processInfo.environment["COLUMNS"] ?? "") ?? 96)
  }
  static var colorEnabled: Bool {
    let env = ProcessInfo.processInfo.environment
    return isatty(STDOUT_FILENO) == 1 && env["NO_COLOR"] == nil && env["TERM"] != "dumb"
  }

  private func paint(_ text: String, _ style: String) -> String {
    colors ? "\u{1B}[\(style)m\(text)\u{1B}[0m" : text
  }
  private func safe(_ text: String) -> String {
    text.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
  }
  // Account for display cells, including CJK characters, without counting our ANSI escapes.
  static func cells(_ text: String) -> Int {
    let plain = text.replacingOccurrences(
      of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression)
    return plain.reduce(0) { result, ch in
      let u = ch.unicodeScalars.first!.value
      switch u {
      case 0x1100...0x115f, 0x2e80...0xa4cf, 0xac00...0xd7a3, 0xf900...0xfaff, 0xfe10...0xfe6f,
        0xff01...0xff60, 0xffe0...0xffe6, 0x1f300...0x1faff, 0x20000...0x3fffd:
        return result + 2
      default: return result + 1
      }
    }
  }
  private func table(_ rows: [[String]], right: Set<Int>) -> [String]? {
    guard let first = rows.first else { return [] }
    let widths = first.indices.map { i in rows.map { Self.cells($0[i]) }.max() ?? 0 }
    guard widths.reduce(0, +) + 2 * (first.count - 1) <= width else { return nil }
    return rows.map { row in
      row.indices.map { i in
        let pad = String(repeating: " ", count: widths[i] - Self.cells(row[i]))
        return right.contains(i) ? pad + row[i] : row[i] + (i == row.count - 1 ? "" : pad)
      }.joined(separator: "  ").replacingOccurrences(
        of: " +$", with: "", options: .regularExpression)
    }
  }
  private func flow(_ fields: [String], indent: String = "  ") -> [String] {
    var lines = [String]()
    var line = indent
    for field in fields where !field.isEmpty {
      if line != indent && Self.cells(line) + 2 + Self.cells(field) > width {
        lines.append(line)
        line = indent
      }
      line += (line == indent ? "" : "  ") + field
    }
    if line != indent { lines.append(line) }
    return lines
  }
  private func bar(_ pool: Pool, account: Bool = false) -> String {
    let n = width < 50 ? 12 : 20
    let cap = account ? pool.rows.first?.cap.flatMap { $0 > 0 && $0 < 100 ? $0 : nil } : nil
    let used = cap == nil ? pool.used : pool.rows.first?.used
    func index(_ percent: Double) -> Int {
      Int((min(100, max(0, percent)) * Double(n) / 100).rounded())
    }
    let mark = pool.tick.map { min(n - 1, index($0 * (cap ?? 100) / 100)) }
    let filled = used.map(index) ?? 0
    var track = ""
    for i in 0..<n {
      if i == mark {
        track += "│"
      } else if let cap, i == min(n - 1, index(cap)) {
        track += "┆"
      } else if used == nil {
        track += "·"
      } else {
        track += i < filled ? "█" : "░"
      }
    }
    return paint(track, "90")
  }
  private func quota(_ pool: Pool) -> String {
    (pool.estimated ? "≈" : "") + percent(mode.value(pool.remaining), precise: true)
  }
  private func pace(_ pool: Pool) -> String {
    let text = mode.pace(pool)
    guard let surplus = paceDifference(pool.remaining, pool.expected), surplus != 0 else {
      return text
    }
    return paint(text, surplus < 0 ? "31" : "32")
  }
  private func expiry(_ t: Date) -> String {
    let text = shortDate(t, now: now)
    return t.timeIntervalSince(now) < 86400 ? paint(text, "38;5;208") : text
  }
  private func wallet(_ credits: Decimal?, _ dates: [Date?], nearest: Bool = true) -> [String] {
    guard report.walletAllowed else { return [] }
    var parts = [String]()
    if let credits, credits > 0 { parts.append(amount(credits) + " Credits") }
    if !dates.isEmpty { parts.append("\(dates.count) 张重置卡") }
    if nearest, let t = dates.first ?? nil { parts.append("最近到期 " + expiry(t)) }
    return parts
  }
  private func title(_ s: Section) -> String {
    let label = safe(report.prefs.providerName(s.group.provider))
    if report.sections.filter({ $0.provider == s.provider }).count > 1,
      let i = report.sections.firstIndex(where: { $0.group.id == s.group.id })
    {
      return "\(label) #\(i + 1)"
    }
    return label
  }
  private func warnings(_ s: Section) -> [String] {
    var issues = s.group.weeklyIssues(now, failed: s.failed)
    if !report.query.calendar && s.group.hasFable {
      issues += s.group.pool(now, "fable/7d").issues(for: "fable/7d")
    }
    return flow(issues.map { paint(safe($0.message), $0.actionRequired ? "1;33" : "33") })
  }
  private func overview(_ sections: [Section]) -> [String] {
    let header = ["供应商", "周额度", mode.label, "配速", "读数", "下次重置", "变化"]
    var rows = [header]
    var notes = [Int: [String]]()
    for s in sections {
      let g = s.group
      let name = title(s) + (report.prefs.showCount ? " (\(g.accounts.count))" : "")
      for key in g.hasFable ? ["7d", "fable/7d"] : ["7d"] {
        let p = g.pool(now, key)
        let main = key == "7d"
        let next = p.events.first
        let date = next?.at ?? p.rows.compactMap(\.reset).min()
        let time = report.incomplete(p) ? "—" : date.map { shortDate($0, now: now) } ?? "—"
        let change = report.incomplete(p) ? "" : next?.gain.map(mode.recovery) ?? ""
        rows.append([
          main ? name : "  └ Fable", bar(p), quota(p), pace(p),
          main ? (s.rows.isEmpty ? "—" : age(g.oldest, now: now)) : "", time, change,
        ])
      }
      var extra = [String]()
      if s.provider == "codex" && report.walletAllowed {
        let assets = g.wallet(now, emailsHidden: hidden)
        extra += wallet(assets.credits, assets.cards.map(\.1))
      }
      notes[rows.count - 1] = flow(extra) + warnings(s)
    }
    let grid = table(rows, right: [2, 3, 4, 6])
    var out = grid.map { [paint($0[0], "1")] } ?? []
    for i in rows.indices.dropFirst() {
      let r = rows[i]
      if let grid {
        out.append(grid[i])
      } else {
        out += flow([paint(r[0], "1"), r[1], mode.label + " " + r[2], "配速 " + r[3]], indent: "")
        out += flow([
          r[4].isEmpty ? "" : "读数 " + r[4],
          r[5] == "—" ? "" : r[5] + " 重置" + (r[6].isEmpty ? "" : " " + r[6]),
        ])
      }
      if let tail = notes[i] { out += tail + [""] }
    }
    return out
  }

  private func rowName(_ row: Row) -> String { safe(row.name) }
  private func label(_ period: String) -> String {
    period == "fable/7d" ? "Fable" : (period == "month" ? "月" : period)
  }
  private func freshness(_ a: Account) -> String {
    a.readLabel(now)
  }
  private func accounts(_ s: Section) -> [String] {
    guard !s.rows.isEmpty else { return [] }
    let keys = QuotaReport.periods.filter { key in
      s.rows.contains { $0.account.windows[key] != nil }
    }
    let prefix = hidden ? [] : ["代号"]
    let header = prefix + ["账号", "套餐"] + keys.map { label($0) + " " + mode.label } + ["读数"]
    var rows = [header]
    for row in s.rows {
      let a = row.account
      let values = keys.map { key -> String in
        guard let w = a.windows[key] else { return "—" }
        let p = key == "fable/7d" ? (a.fableColumnPool(now) ?? Pool([w], now: now)) : Pool([w], now: now)
        return quota(p)
      }
      let base = (hidden ? [] : [row.code]) + [rowName(row), a.planSummary(s.group.provider)]
      rows.append(base + values + [freshness(a)])
    }
    let grid = table(rows, right: Set((prefix.count + 2)..<header.count))
    var out = [paint("账号明细", "1")]
    if let grid { out.append(grid[0]) }
    for (i, row) in s.rows.enumerated() {
      let a = row.account
      if let grid {
        out.append(grid[i + 1])
      } else {
        out += flow(
          [hidden ? "" : row.code, rowName(row), a.planSummary(s.group.provider)], indent: "")
        out += flow(
          keys.enumerated().map { j, k in
            label(k) + " " + mode.label + " " + rows[i + 1][prefix.count + 2 + j]
          } + [freshness(a)])
      }
      for key in keys where !a.excluded.contains(key) {
        guard let w = a.windows[key] else { continue }
        let info = a.reading(key, w.current(now), offline: s.failed || s.group.sourceUnavailable)
        if info.status == "unused" { out += flow([label(key) + " 尚未使用"]) }
        out += flow(info.issues.map { label(key) + " · " + $0.message })
      }
      if s.provider == "codex" { out += flow(wallet(a.credits, a.tickets(now))) }
    }
    if s.provider == "codex", report.walletAllowed {
      let cards = s.group.wallet(now, emailsHidden: hidden).cards
      let dated = cards.compactMap { name, date in date.map { (safe(name), $0) } }
      if !dated.isEmpty {
        out += ["", paint("重置卡到期", "1")]
        for (name, t) in dated {
          out += flow([expiry(t), name, relativeTime(t, now: now)], indent: "")
        }
      }
    }
    return out + [""]
  }
  private func detail(_ row: Row, _ s: Section) -> [String] {
    let a = row.account
    var out = flow([title(s), rowName(row), hidden ? "" : row.code], indent: "")
    out += flow(
      [a.planSummary(s.group.provider), freshness(a), a.read.map(report.timestamp) ?? ""],
      indent: "")
    if report.selected != nil {
      let causes = s.group.weeklyIssues(now, failed: s.failed).filter {
        ["source_unavailable", "login_required", "pending"].contains($0.code)
      }
      out += flow(causes.map { safe($0.message) })
    }
    if a.windows.isEmpty { out.append("暂无额度读数") }
    for key in QuotaReport.periods {
      guard !a.excluded.contains(key), let w = a.windows[key] else { continue }
      let raw = Pool([w], now: now)
      let p = key == "fable/7d" ? (a.fableColumnPool(now) ?? raw) : raw
      let v = raw.rows[0]
      let heading =
        key == "7d" ? "7 天额度" : (key == "5h" ? "5 小时额度" : (key == "month" ? "月额度" : "Fable · 7 天额度"))
      out += ["", paint(heading, "1")]
      let info = a.reading(key, v, offline: s.failed || s.group.sourceUnavailable)
      let paceLabel = p.tick != nil && p.used != nil ? "配速 " + pace(p) : ""
      out += flow([bar(p, account: true), mode.label + " " + quota(p), paceLabel])
      if info.status == "unused" {
        out += flow(["尚未使用"])
        continue
      }
      var extras = [
        "倍率 " + (a.rateLabel(s.group.provider, window: key) ?? "—"),
      ]
      if key != "fable/7d" {
        extras.insert("上限 " + percent(v.cap, precise: true), at: 0)
        extras.insert("原始已用 " + percent(v.used, precise: true), at: 1)
      }
      extras.append(p.tick.map { "匀速应使用 " + percent($0, precise: true) } ?? "")
      out += flow(extras)
      if let reset = v.reset {
        out += flow(["重置时间 " + shortDate(reset, now: now), report.timestamp(reset)])
      }
      out += flow(info.issues.map(\.message))
    }
    if s.provider == "codex", report.walletAllowed {
      let dates = a.tickets(now)
      let benefits = wallet(a.credits, dates, nearest: false)
      if !benefits.isEmpty {
        out += ["", paint("账户权益", "1")] + flow(benefits)
        for (i, t) in dates.compactMap({ $0 }).enumerated() {
          out += flow(["第 \(i+1) 张到期 " + expiry(t), report.timestamp(t)])
        }
      }
    }
    return out
  }
  private func schedule(
    _ pairs: [(Section, Recovery)], heading: String, global: Bool, empty: String
  ) -> [String] {
    var lines = [paint(heading + " · 未来 7 天自然重置", "1")]
    if pairs.isEmpty && !empty.isEmpty { lines.append("  " + empty) }
    for (s, event) in pairs {
      let names = report.owners(s, event).map(rowName)
      let fields = [
        shortDate(event.at, now: now), global ? title(s) : "", event.gain.map(mode.recovery) ?? "—",
      ]
      lines += flow(fields + names, indent: "")
    }
    return lines + [""]
  }
  func render() -> String {
    let query = report.query
    let source = report.prefs.server == nil ? "本地快照" : ""
    var lines =
      flow(
        [paint("QuotaPace", "1"), shortDate(now, now: now, relative: false), mode.label, source],
        indent: "")
      + [""]
    if let row = report.selected,
      let s = report.sections.first(where: { $0.rows.contains { $0.account.id == row.account.id } })
    {
      lines += detail(row, s)
    } else if query.calendar {
      for s in report.sections {
        let notes = warnings(s)
        if !notes.isEmpty { lines += [title(s)] + notes }
      }
    } else if query.all || query.provider != nil {
      for s in report.sections {
        lines += overview([s])
        if query.all {
          for row in s.rows { lines += detail(row, s) + [""] }
        } else {
          lines += accounts(s)
        }
        for key in s.group.hasFable ? ["7d", "fable/7d"] : ["7d"] {
          let pairs = s.group.pool(now, key).events.map { (s, $0) }
          lines += schedule(
            pairs, heading: key == "7d" ? "通用" : "Fable", global: false,
            empty: s.group.pool(now, key).noRecovery)
        }
      }
    } else {
      lines += overview(report.sections)
    }
    if query.calendar || query.all {
      let pools = report.sections.map { $0.group.pool(now) }
      let empty = Pool(pools.flatMap(\.rows), now: now).noRecovery
      lines += schedule(report.calendarEvents(), heading: "通用日历", global: true, empty: empty)
    }
    while lines.last == "" { lines.removeLast() }
    return lines.joined(separator: "\n")
  }
}
