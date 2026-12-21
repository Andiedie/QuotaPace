import CryptoKit
import Foundation

typealias JSON = [String: Any]
func hashID(_ s: String) -> String {
  SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}
func identity(_ provider: String, _ user: String) -> String {
  hashID(provider + "\0" + user.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
}
func num(_ x: Any?) -> Double? {
  guard let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite
  else {
    return nil
  }
  return n.doubleValue
}
func dictionary(_ x: Any?) -> JSON { x as? JSON ?? [:] }
private let basic = ISO8601DateFormatter()
private let fraction: ISO8601DateFormatter = {
  let f = ISO8601DateFormatter()
  f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  return f
}()
func instant(_ v: Any?) -> Date? {
  guard let s = v as? String else { return nil }
  return (s.contains(".") ? fraction : basic).date(from: s)
}
func family(_ provider: String) -> String {
  switch provider {
  case "agy-cli", "agy-tui", "gemini-cli", "antigravity": return "gemini"
  default: return provider
  }
}
func brand(_ provider: String) -> String {
  switch family(provider) {
  case "codex", "openai": return "OpenAI"
  case "claude": return "Claude"
  case "gemini": return "Gemini"
  case "opencode-go": return "OpenCode Go"
  case "commandcode-plan": return "Command Code"
  case "openrouter": return "OpenRouter"
  case "deepseek": return "DeepSeek"
  default: return provider.prefix(1).uppercased() + provider.dropFirst()
  }
}
func planID(_ family: String, _ raw: String, _ meta: JSON) -> String {
  guard !raw.contains("@") else { return "" }
  let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    .replacingOccurrences(
      of: "×", with: "x"
    ).replacingOccurrences(of: "[ _]+", with: "-", options: .regularExpression)
  switch family {
  case "opencode-go":
    return cleaned.isEmpty ? "go" : cleaned
  case "codex":
    return [
      "prolite": "pro-100", "pro": "pro-200", "promax": "pro-500",
      "self_serve_business_prolite": "business-premium",
    ][raw]
      ?? cleaned.replacingOccurrences(of: "chatgpt-", with: "").replacingOccurrences(
        of: "$", with: ""
      )
      .replacingOccurrences(of: "^pro(100|200|500)$", with: "pro-$1", options: .regularExpression)
  case "claude":
    if cleaned == "max" && meta["rate_limit_tier"] as? String == "default_claude_max_20x" {
      return "ultra"
    }
    return [
      "max-20x": "ultra", "max20": "ultra", "max-5x": "max", "max5": "max",
      "team-standard-seat": "team-standard", "team-premium-seat": "team-premium",
    ][cleaned] ?? cleaned
  case "gemini":
    let n = cleaned.replacingOccurrences(of: "google-ai-", with: "")
    // Reserve the plain Ultra default for cards that actually omit the tier.
    if n.contains("ultra") {
      for tier in ["20x", "5x"]
      where n.range(of: "(?<![0-9])" + tier + "(?![0-9])", options: .regularExpression) != nil {
        return "ultra-" + tier
      }
    }
    return n
  default: return cleaned
  }
}
func multiplier(_ f: String, _ plan: String, _ key: String, _ rules: JSON = [:]) -> Double? {
  // Keep legacy provider-wide tier definitions separate from the CLI's account settings.
  let row = dictionary(dictionary(dictionary(rules["weights"])[f])[plan])
  if let x = row[key] ?? row["*"] { return num(x).flatMap { $0 > 0 ? $0 : nil } }
  switch f {
  case "opencode-go": return 1
  case "codex": return ["plus": 1.0, "pro-100": 10, "pro-200": 20, "pro-500": 50][plan]
  case "claude":
    if key == "fable/7d" { return ["max": 2.5, "ultra": 5][plan] }
    return ["pro": 1.0, "max": 5, "ultra": 10, "team-premium": 6.25][plan]
  case "gemini": return ["pro": 1.0, "ultra": 20, "ultra-5x": 5, "ultra-20x": 20][plan]
  default: return nil
  }
}
func rangeKey(_ w: JSON, _ agent: String) -> String? {
  let parts = (w["name"] as? String ?? "").lowercased().components(separatedBy: "·").map {
    $0.trimmingCharacters(in: .whitespaces)
  }
  let lengths = [
    "7d": "7d", "7 days": "7d", "weekly": "7d", "7 day": "7d",
    "5h": "5h", "5 hours": "5h", "5 hour": "5h",
    "month": "month", "monthly": "month", "30 days": "month", "30d": "month",
  ]
  let periods = parts.compactMap { lengths[$0] }
  guard periods.count == 1, let period = periods.first else { return nil }
  let tag = (w["pool"] as? String ?? parts.filter { lengths[$0] == nil }.joined(separator: " · "))
    .lowercased()
  if family(agent) == "gemini" {
    return tag == "gemini" || (tag.isEmpty && ["gemini", "gemini-cli"].contains(agent))
      ? period : nil
  }
  if tag == "fable" && agent == "claude" && period == "7d" { return "fable/7d" }
  return tag.isEmpty ? period : nil
}
func ceiling(_ w: JSON, _ meta: JSON?) -> Double? {
  guard let meta else { return nil }
  let name = (w["name"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespaces)
  if let fixed = num(dictionary(meta["amounts"])[name]), fixed > 0, let limit = num(w["limit"]),
    limit > 0
  {
    return min(100, 100 * fixed / limit)
  }
  if let own = num(dictionary(meta["windows"])[name]), own > 0 { return own }
  if w["aside"] as? Bool != true, let c = num(meta["all"]), c > 0 { return c }
  return 100
}
func creditValue(_ balance: String) -> Decimal? {
  let s = balance.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
  guard
    s.range(
      of: #"^([0-9]+|[0-9]{1,3}(,[0-9]{3})+)(\.[0-9]+)?\s+credits?$"#, options: .regularExpression)
      != nil
  else { return nil }
  return Decimal(
    string: s.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX"))
}
func amount(_ d: Decimal) -> String {
  let n = NSDecimalNumber(decimal: d)
  let printValue = n.stringValue
  let parts = printValue.split(separator: ".")
  return parts.count == 1
    ? printValue + ".00" : (parts.last?.count == 1 ? printValue + "0" : printValue)
}
struct Account: Codable {
  let id, plan: String
  var read: Date?
  var cached: Bool
  var measuredAt: Date? { cached ? nil : read }
  var failed: Bool
  var windows: [String: Window]
  var excluded: [String]
  var credits: Decimal?
  var balance: String?
  var quantity: Int?
  var expiries: [Date?]
  // Never encode the email, raw user value or reset-card identifiers in a snapshot.
  private enum CodingKeys: String, CodingKey {
    case id, plan, read, cached, failed, windows, excluded, credits, balance, quantity, expiries, remark
  }
  var email: String? = nil
  var remark: String? = nil {
    didSet {
      let clean = Account.cleanRemark(remark)
      if remark != clean { remark = clean }
    }
  }
  var shortName: String { "账号 " + id.suffix(4).uppercased() }
  var alias: String {
    let mail = email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if let remark, !remark.isEmpty {
      return mail.isEmpty ? remark : remark + "  " + mail
    }
    return mail.isEmpty ? shortName : mail
  }
  static func cleanRemark(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let printable = raw.unicodeScalars.prefix(4096).map { scalar in
      CharacterSet.controlCharacters.contains(scalar) ? " " : String(scalar)
    }.joined()
    let text = printable.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard !text.isEmpty else { return nil }
    return String(text.prefix(120)).trimmingCharacters(in: .whitespaces)
  }

  func planTitle(_ provider: String) -> String {
    // Keep the label independent of the user's email and opaque workspace identifiers.
    guard !plan.isEmpty, plan.count <= 128,
      plan.range(of: #"^[\p{L}\p{N} ._+()$-]+$"#, options: .regularExpression) != nil
    else { return "套餐未知" }
    switch (family(provider), plan) {
    case ("gemini", "pro"): return "Google AI Pro"
    case ("gemini", "ultra-5x"), ("gemini", "ultra-20x"), ("gemini", "ultra"):
      return "Google AI Ultra"
    default: return plan.replacingOccurrences(of: "-", with: " ").capitalized
    }
  }

  func rateLabel(_ provider: String, window: String) -> String? {
    guard let weight = windows[window]?.weight, weight.isFinite, weight > 0 else { return nil }
    let f = family(provider)
    let key = f == "gemini" ? "gemini/" + window : window
    let standard = multiplier(f, plan, key)
    let estimate = weight != standard
    let number = String(weight)
    let formatted = number.hasSuffix(".0") ? String(number.dropLast(2)) : number
    return (estimate ? "≈" : "") + formatted + "×"
  }

  func planSummary(_ provider: String) -> String {
    let title = planTitle(provider)
    guard let rate = rateLabel(provider, window: "7d") else { return title }
    return title + " · " + rate
  }

  static func displayEmail(_ raw: String) -> String? {
    // Some gateways append a workspace name or wrap the address in angle brackets.
    guard
      let r = raw.range(
        of: #"[^\s<>(),;:\[\]@]+@[\p{L}\d_.-]+\.[\p{L}0-9-]+"#, options: .regularExpression)
    else { return nil }
    return String(raw[r])
  }
  func tickets(_ now: Date) -> [Date?] {
    // Old snapshots may omit dates for some cards. Fill slots before removing expired ones.
    let count = min(1000, max(0, quantity ?? 0))
    var dates = Array(expiries.prefix(count))
    dates += Array(repeating: nil, count: count - dates.count)
    return dates.filter { ($0 ?? .distantFuture) > now }
      .sorted { ($0 ?? .distantFuture) < ($1 ?? .distantFuture) }
  }
  static func parse(_ item: JSON, source: String, meta: JSON?, rules: JSON) -> Account? {
    guard let raw = item["provider"] as? String,
      let provider = raw.split(separator: "/").last.map(String.init),
      meta?["enabled"] as? Bool != false
    else { return nil }
    let user = item["user"] as? String ?? ""
    let f = family(provider)
    let id = f + "-" + hashID(source + "\0" + identity(provider, user)).prefix(12)
    let plan = planID(f, item["plan"] as? String ?? "", meta ?? [:])
    var excluded = [String]()
    var windows = [String: Window]()
    for row in item["windows"] as? [JSON] ?? [] {
      guard let key = rangeKey(row, provider) else { continue }
      let weightKey = f == "gemini" ? "gemini/" + key : key
      if row["unlimited"] as? Bool == true {
        excluded.append(key)
        continue
      }
      let awaiting = row["notReadSince"] != nil && !(row["notReadSince"] is NSNull)
      let used =
        awaiting || !(row["text"] as? String ?? "").isEmpty || row["balance"] != nil
        ? nil : num(row["used"])
      windows[key] = Window(
        id: id, weight: multiplier(f, plan, weightKey, rules), cap: ceiling(row, meta), used: used,
        reset: instant(row["resetsAt"]), since: instant(row["notReadSince"]),
        duration: key == "5h" ? 5 * 3600 : (key == "month" ? month : week))
    }
    if windows["fable/7d"] == nil && ["pro", "team-standard"].contains(plan) {
      excluded.append("fable/7d")
    }
    let balance = item["balance"] as? String
    let resets = dictionary(item["resets"])
    var exp = [Date?]()
    var seen = Set<String>()
    for v in (resets["each"] as? [JSON] ?? []).prefix(1000) {
      if let uid = v["id"] as? String, !uid.isEmpty, !seen.insert(uid).inserted { continue }
      exp.append(instant(v["until"]))
    }
    let count =
      (resets["count"] as? Int).map { min(1000, max(0, $0)) } ?? (exp.isEmpty ? nil : exp.count)
    if let count {
      if exp.isEmpty && count > 0 { exp.append(instant(resets["until"])) }
      exp = Array(exp.prefix(count))
      exp += Array(repeating: nil, count: max(0, count - exp.count))
    }
    let read = instant(item["readAt"])
    return Account(
      id: String(id), plan: plan, read: read ?? instant(item["asOf"]), cached: read == nil,
      failed: item["readError"] != nil, windows: windows, excluded: excluded,
      credits: balance.flatMap(creditValue),
      balance: balance.flatMap { $0.count <= 80 && !$0.contains("@") ? $0 : nil }, quantity: count,
      expiries: exp, email: displayEmail(user),
      remark: Self.cleanRemark(meta?["remark"] as? String))
  }
}
// The API includes an optional live address. Keep it out of the synthesized snapshot encoder.
extension Account {
  private enum LiveKeys: String, CodingKey { case email }

  init(from decoder: Decoder) throws {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    let live = try decoder.container(keyedBy: LiveKeys.self)
    let plan = try box.decode(String.self, forKey: .plan)
    self.init(
      id: try box.decode(String.self, forKey: .id), plan: plan.contains("@") ? "" : plan,
      read: try box.decodeIfPresent(Date.self, forKey: .read),
      cached: try box.decode(Bool.self, forKey: .cached),
      failed: try box.decode(Bool.self, forKey: .failed),
      windows: try box.decode([String: Window].self, forKey: .windows),
      excluded: try box.decode([String].self, forKey: .excluded),
      credits: try box.decodeIfPresent(Decimal.self, forKey: .credits),
      balance: try box.decodeIfPresent(String.self, forKey: .balance),
      quantity: try box.decodeIfPresent(Int.self, forKey: .quantity),
      expiries: try box.decodeIfPresent([Date?].self, forKey: .expiries) ?? [],
      email: (try? live.decode(String.self, forKey: .email)).flatMap(Self.displayEmail),
      remark: Self.cleanRemark(try box.decodeIfPresent(String.self, forKey: .remark)))
  }
}
struct Wallet {
  let credits: Decimal
  let cards: [(String, Date?)]
  var countText: String { "\(cards.count) 张" }
}
struct Group: Codable {
  let id: String
  var accounts: [Account]
  var issue: String? = nil
  var status: String? = nil
  var issues: [ReadingIssue]? = nil
  var source: String { String(id.split(separator: "|").first ?? "") }
  var provider: String { String(id.split(separator: "|").last ?? "") }
  var oldest: Date? {
    accounts.contains { $0.read == nil } ? nil : accounts.compactMap(\.read).min()
  }
  var measurementAge: String {
    guard !accounts.isEmpty else { return "—" }
    guard accounts.allSatisfy({ $0.measuredAt != nil }) else { return "缺少实测时间" }
    return age(oldest)
  }
  var totalRateLabel: String? {
    guard !accounts.isEmpty else { return nil }
    var total = 0.0
    for a in accounts {
      guard let weight = a.windows["7d"]?.weight, weight.isFinite, weight > 0 else { return nil }
      total += weight
    }
    let rounded = (total * 100).rounded() / 100
    var number = String(rounded)
    if number.hasSuffix(".0") { number.removeLast(2) }
    return number + "×"
  }
  var hasFable: Bool { provider == "claude" && accounts.contains { $0.windows["fable/7d"] != nil } }
  // Use the full provider order, even for a subset of resets or tickets sorted by expiry.
  func accountIdentity(at index: Int, emailsHidden: Bool) -> (name: String, detail: String?) {
    if emailsHidden { return ("账号 \(index + 1)", nil) }
    let account = accounts[index]
    if let remark = account.remark {
      let mail = account.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return (remark, mail.isEmpty ? nil : mail)
    }
    return (account.alias, nil)
  }
  func accountName(at index: Int, emailsHidden: Bool) -> String {
    let identity = accountIdentity(at: index, emailsHidden: emailsHidden)
    return [identity.name, identity.detail].compactMap { $0 }.joined(separator: "  ")
  }
  func pool(_ now: Date, _ key: String = "7d") -> Pool {
    Pool(
      accounts.filter { !$0.excluded.contains(key) }.map { a in
        a.windows[key] ?? Window(id: a.id, weight: nil, cap: nil, used: nil, reset: nil)
      }, now: now)
  }
  func usableFable(_ now: Date) -> Double? {
    let rows = pool(now, "fable/7d").rows
    var total = 0.0
    var left = 0.0
    for f in rows {
      guard let w = accounts.first(where: { $0.id == f.id })?.windows["7d"]?.current(now),
        let fc = f.capacity, let wc = w.capacity, let fl = f.remaining, let wl = w.remaining
      else { return nil }
      total += fc
      left += min(fc * fl, wc * wl)
    }
    return total > 0 ? left / total : nil
  }
  func wallet(_ now: Date, emailsHidden: Bool = false) -> Wallet {
    let total = accounts.compactMap(\.credits).reduce(Decimal(0), +)
    var cards = [(String, Date?)]()
    for (index, account) in accounts.enumerated() {
      let owner = accountName(at: index, emailsHidden: emailsHidden)
      for date in account.tickets(now) { cards.append((owner, date)) }
    }
    cards.sort { ($0.1 ?? .distantFuture) < ($1.1 ?? .distantFuture) }
    return Wallet(credits: total, cards: cards)
  }
}
