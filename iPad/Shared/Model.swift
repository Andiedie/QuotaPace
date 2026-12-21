import Foundation

enum Provider: String, Codable, CaseIterable, Identifiable {
    case claude, codex, gemini, opencodeGo = "opencode-go"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .opencodeGo: return "OpenCode Go"
        }
    }
    var asset: String { self == .opencodeGo ? "opencode" : rawValue }
}

enum Wire {
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

struct Summary: Codable {
    let schemaVersion: Int
    let revision: String
    let generatedAt: Date
    let pools: [Pool]
}

struct ReadingIssue: Codable {
    let code, message: String
    let actionRequired: Bool
    let affects: [String]
    let window: String?

    // Only short, single-line explanations belong in quota labels.
    static func explanation(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.count <= 160, !value.contains("@"), !value.contains("://"),
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }
}

struct Pool: Codable, Identifiable {
    enum Status: String, Codable { case ok, stale, estimated, missing, auth, partial }
    let id: Provider
    let label, period: String
    let usedPct, expectedUsedPct, paceUsedPp: Double?
    let nextResetAt: Date?
    let recoveryPp: Double?
    let status: Status
    let reason: String?
    let observedAt, checkedAt: Date?
    var estimated: Bool?
    var issues: [ReadingIssue]?
}

enum Mode: String, Codable, CaseIterable {
    case used = "已用", left = "剩余"
    func percent(_ used: Double?, estimated: Bool = false) -> String {
        guard let used else { return "—" }
        return (estimated ? "≈" : "") + String(format: "%.0f%%", (self == .used ? used : 100 - used).rounded())
    }
    func pace(_ difference: Double?) -> String {
        guard let difference else { return "—" }
        let value = (self == .used ? difference : -difference).rounded()
        return (value < 0 ? "-" : "+") + String(format: "%.0f%%", abs(value))
    }
    func recovery(_ points: Double?) -> String { pace(points.map { -$0 }) }

    func reset(at date: Date, recovery points: Double?, now: Date) -> String {
        Stamp.time(date, now: now) + " 重置" + (points.map { " " + recovery($0) } ?? "")
    }
}

enum Stamp {
    static func time(_ date: Date?, now: Date = .now) -> String {
        guard let date else { return "—" }
        if date <= now {
            let minutes = Int(now.timeIntervalSince(date) / 60)
            if minutes < 1 { return "刚刚" }
            if minutes < 60 { return "\(minutes) 分钟前" }
            if minutes < 1440 { return "\(minutes / 60) 小时前" }
            return "\(minutes / 1440) 天前"
        }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day
        let day: String
        switch days {
        case 0: day = "今天"
        case 1: day = "明天"
        case 2: day = "后天"
        default: day = "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
        }
        return day + String(format: " %d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }
}

extension Pool {
    var isEstimated: Bool { estimated == true || status == .estimated }
    private var weeklyIssue: ReadingIssue? { issues?.first { $0.window == nil || $0.window == period } }
    private var explanation: String? {
        if let issue = weeklyIssue { return ReadingIssue.explanation(issue.message) }
        if issues?.isEmpty == false || reason == "上次读数已过期或同步失败" { return nil }
        return ReadingIssue.explanation(reason)
    }

    // WidgetKit gets fixed, short labels, never arbitrary server text.
    func warning(at now: Date) -> String? {
        if status == .auth { return "登录失效" }
        switch weeklyIssue?.code {
        case "login_required": return "登录失效"
        case "refresh_failed", "source_unavailable": return "刷新失败"
        case "unknown_read_time": return "缓存读数"
        case "pending": return "等待首次同步"
        case "pending_reset": return "估算"
        case "missing_reset_time": return "缺重置时间"
        case "missing_cap": return "缺少上限"
        case "missing_weight": return "缺少倍率"
        case "missing_usage", "no_readings": return "暂无读数"
        default: break
        }
        if status == .missing || usedPct == nil { return "暂无读数" }
        if let nextResetAt, nextResetAt <= now { return "重置待读" }
        if isEstimated { return "估算" }
        if status == .stale, let explanation {
            return explanation.contains("缓存") ? "缓存读数" : "刷新失败"
        }
        if status == .partial && (issues?.isEmpty != false || weeklyIssue != nil) { return "部分缺失" }
        if let issue = weeklyIssue { return issue.actionRequired ? "需要处理" : "请查看详情" }
        return nil
    }

    func notice(at now: Date) -> String? {
        guard let warning = warning(at: now) else { return explanation }
        if warning == "重置待读" { return "已到重置时间，等待新读数" }
        if explanation == "刷新失败，显示上次读数", reusedAge(at: now) != nil { return warning }
        return explanation ?? warning
    }

    func reusedAge(at now: Date) -> String? {
        guard usedPct != nil, let observedAt, let warning = warning(at: now),
              warning == "刷新失败" || warning == "登录失效" else { return nil }
        return "沿用 " + Stamp.time(observedAt, now: now)
    }

    func measurement(at now: Date) -> String? {
        if let reused = reusedAge(at: now) { return reused + "的读数" }
        return observedAt.map { Stamp.time($0, now: now) }
    }

    func readingTime(at now: Date) -> String {
        let warning = warning(at: now)
        if let warning, let reused = reusedAge(at: now) { return warning + " · " + reused }
        guard let age = measurement(at: now) else { return warning ?? "—" }
        return warning.map { age + " " + $0 } ?? age
    }
    var paceText: String {
        guard let pace = paceUsedPp?.rounded() else { return "配速未知" }
        if pace == 0 { return "接近匀速" }
        return "比匀速" + (pace > 0 ? "快 " : "慢 ") + String(format: "%.0f 个百分点", abs(pace))
    }
}

extension Summary {
    var earliest: Date? { pools.compactMap(\.observedAt).min() }

    func displayPools(selected: [Provider]) -> [Pool] {
        var unique = [Provider]()
        for provider in selected where !unique.contains(provider) { unique.append(provider) }
        guard !unique.isEmpty else { return Array(pools.prefix(3)) }
        return Array(unique.compactMap { provider in pools.first { $0.id == provider } }.prefix(3))
    }

    func displayPools(fixed: Provider?) -> [Pool] {
        displayPools(selected: fixed.map { [$0] } ?? [])
    }

    static let widgetRefreshInterval: TimeInterval = 30 * 60

    func transitions(from now: Date) -> [Date] {
        let changes = pools.compactMap(\.nextResetAt)
        var dates = Set(changes.filter { $0 > now && $0.timeIntervalSince(now) <= 86400 })
        // Advance relative labels from the same snapshot, without additional fetches.
        if earliest != nil {
            for offset in stride(from: 60.0, through: Self.widgetRefreshInterval, by: 60) {
                dates.insert(now.addingTimeInterval(offset))
            }
        }
        return dates.sorted()
    }
}

struct Snapshot: Codable {
    let summary: Summary
    let receivedAt: Date
    var offline: Bool
    func accepting(_ fresh: Summary, at now: Date) -> Snapshot {
        Snapshot(summary: fresh.revision == summary.revision ? summary : fresh, receivedAt: now, offline: false)
    }
}

enum Route: Hashable {
    case overview, calendar, settings, pool(Provider)
    var url: URL {
        let path: String
        switch self {
        case .pool(let id): path = "pool/" + id.rawValue
        case .overview: path = "overview"
        case .settings: path = "settings"
        case .calendar: path = "calendar"
        }
        return URL(string: "quotapace://" + path)!
    }
    init?(url: URL) {
        // Old bookmarks now open the unified provider detail.
        if url.absoluteString == "quotapace://fable" { self = .pool(.claude); return }
        if url.absoluteString == "quotapace://wallet" { self = .pool(.codex); return }
        let all: [Route] = [.overview, .settings, .calendar] + Provider.allCases.map(Route.pool)
        guard let match = all.first(where: { $0.url == url }) else { return nil }
        self = match
    }
}