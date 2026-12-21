import Foundation

final class MemoryVault: Vault {
    var value: Session?
    func read() throws -> Session? { value }
    func write(_ session: Session?) throws { value = session }
}

enum WalletFixture {
    static let amount = #"{"credits":12.50,"quantity":2,"expiries":["2026-01-01T12:00:00Z",null]}"#
    static let empty = #"{"credits":0,"quantity":0,"expiries":[]}"#
    static func detail(swapped: Bool = false, reversed: Bool = false, numbered: Bool = false) -> String {
        let nameA = numbered ? (reversed ? "账号 2" : "账号 1") : "long.account.for.wallet.testing@example.org"
        let nameB = numbered ? (reversed ? "账号 1" : "账号 2") : "private-b@example.org"
        let remarkA = numbered ? "" : #","remark":"Aster""#
        let remarkB = numbered ? "" : #","remark":"Beryl""#
        let a = #"{"accountKey":"opaque-a","label":"A","observedAt":"2026-01-01T09:58:00Z","email":"\#(nameA)"\#(remarkA),"plan":"team-premium","windows":[{"period":"7d","usedPct":28,"rawUsedPct":28,"capPct":100,"weight":2,"expectedUsedPct":92,"resetAt":"2026-01-02T17:00:00Z","estimated":false}],"wallet":\#(swapped ? empty : amount)}"#
        let b = #"{"accountKey":"opaque-b","label":"B","email":"\#(nameB)"\#(remarkB),"plan":"Pro","windows":[{"period":"7d","usedPct":65,"rawUsedPct":52,"capPct":80,"weight":1,"resetAt":"2026-01-01T17:00:00Z","estimated":false}],"wallet":\#(swapped ? amount : empty)}"#
        let rows = (reversed ? [b, a] : [a, b]).joined(separator: ",")
        return #"{"id":"codex","label":"Codex","accounts":[\#(rows)],"wallet":{"credits":12.50,"quantity":2,"expiries":[null,"2026-01-01T12:00:00Z"],"partial":false,"creditsPartial":false,"cardsPartial":false}}"#
    }
}

private actor Counter {
    var value = 0
    func increment() { value += 1 }
}

#if TEST_BUNDLE
import XCTest
@testable import QuotaPace

final class ContractTests: XCTestCase {
    func testContracts() async throws { try await Checks.main() }
}
#else
@main enum Runner {
    static func main() async throws { try await Checks.main() }
}
#endif
struct Checks {
    private static func checkGeminiLabels() throws {
        let plans = ServerSettings.GeminiPlan.allCases
        precondition(plans.map(\.rawValue) == ["unknown", "pro", "ultra", "ultra-5x", "ultra-20x"])
        precondition(plans.map(\.title) == ["套餐未知", "Pro", "Ultra", "Ultra 5×", "Ultra 20×"])
        let labels = ["ready": "就绪", "pending": "等待采集", "missing": "未找到配置", "empty": "配置为空",
                      "unsafe": "配置不安全", "auth": "需要登录", "unavailable": "暂不可用", "duplicate": "账号重复",
                      "changed": "账号已变化，请重新开启", "disabled": "已关闭", "future": "状态未知"]
        for (state, label) in labels {
            let data = Data(#"{"id":"native","name":"原生 agy","enabled":true,"plan":"ultra-20x","caps":{"5h":null,"7d":42.5},"state":"\#(state)"}"#.utf8)
            let row = try Wire.decode(ServerSettings.GeminiAccount.self, data)
            precondition(row.stateLabel == label && row.isOn == (state != "changed"))
            precondition(row.summary == "Ultra 20× · 5 小时 100% · 每周 42.5%")
        }
        print("PASS Gemini state fallback, reconfirmation and plan / cap summaries")
    }

    private static func checkGeminiDraft() throws {
        let changed = ServerSettings.GeminiAccount(id: "agys:Lab", name: "agys / Lab", state: "changed",
                                                   enabled: true, plan: .ultra, caps: .init(weekly: 67.25))
        var draft = ServerSettings.GeminiDraft(changed)
        precondition(draft.short.isEmpty && draft.weekly == "67.25" && draft.row?.plan == .ultra)
        draft.weekly = " "
        draft.short = "55.5"
        guard case .geminiAccount(let cleared) = try draft.action() else { preconditionFailure() }
        precondition(!cleared.enabled && cleared.caps == .init(short: 55.5))
        draft.row?.enabled = true
        draft.row?.plan = .ultra20x
        guard case .geminiAccount(let edited) = try draft.action() else { preconditionFailure() }
        precondition(edited.id == changed.id && edited.enabled && edited.plan == .ultra20x)
        precondition(changed.caps == .init(weekly: 67.25) && changed.plan == .ultra)
        draft.weekly = "100.1"
        precondition((try? draft.action()) == nil)
        let legacy = ServerSettings.GeminiDraft(legacy: .init(short: 25))
        guard case .geminiCaps(25, nil) = try legacy.action() else { preconditionFailure() }
        print("PASS Gemini edits are independent, validate caps and require explicit re-enabling")
    }

    private static func checkPoolIssues(at now: Date) throws {
        func pool(_ code: String, _ message: String, _ status: String = "stale", window: String? = nil) throws -> Pool {
            let scope = window.map { #", "window":"\#($0)""# } ?? ""
            let text = #"""
            {"id":"gemini","label":"Gemini","period":"7d","usedPct":30,"status":"\#(status)","observedAt":"2026-01-01T09:55:00Z",
             "issues":[{"code":"\#(code)","message":"\#(message)","actionRequired":true,"affects":["freshness"]\#(scope)}]}
            """#
            return try Wire.decode(Pool.self, Data(text.utf8))
        }
        let pending = try pool("pending", "等待来源首次同步，请稍后再看", "missing")
        precondition(pending.warning(at: now) == "等待首次同步")
        let fable = try Wire.decode(Details.Fable.self, Data(#"{"issues":[{"code":"missing_usage","message":"Fable 暂无用量","actionRequired":false,"affects":["usage"],"window":"fable/7d"}]}"#.utf8))
        precondition(fable.notice == "Fable 暂无用量")
        let failed = try pool("refresh_failed", "刷新失败，显示上次读数")
        precondition(failed.warning(at: now) == "刷新失败", "Widget must distinguish a refresh failure from age")
        precondition(failed.readingTime(at: now) == "刷新失败 · 沿用 5 分钟前")
        precondition(failed.reusedAge(at: now) == "沿用 5 分钟前" && failed.notice(at: now) == "刷新失败")
        let cached = try pool("unknown_read_time", "部分读数来自缓存，实际更新时间未知")
        precondition(cached.warning(at: now) == "缓存读数")
        let auth = try pool("login_required", "Gemini 登录已失效，请在服务器上重新登录 agy", "auth")
        precondition(auth.warning(at: now) == "登录失效" && auth.notice(at: now)?.contains("agy") == true)
        let roundTrip = try JSONDecoder().decode(Pool.self, from: JSONEncoder().encode(auth))
        precondition(roundTrip.issues?.first?.actionRequired == true && roundTrip.issues?.first?.affects == ["freshness"])
        let short = try pool("missing_reset_time", "未返回重置时间，暂时无法计算配速", "ok", window: "5h")
        precondition(short.warning(at: now) == nil)
        let sensitive = try pool("refresh_failed", "private@example.org")
        precondition(!sensitive.readingTime(at: now).contains("@") && sensitive.notice(at: now) == "刷新失败")
        print("PASS weekly and WidgetKit issue scope, cache, age, failure and privacy")
    }

    private static func checkWindows(at now: Date) throws {
        let body = #"""
        {"label":"Example","plan":"Pro","observedAt":"2026-01-01T09:55:00Z","failed":false,"cached":false,"issues":[],"windows":[
          {"period":"5h","rawUsedPct":0,"usedPct":0,"capPct":80,"estimated":false,"expectedUsedPct":50,"resetAt":null,"status":"unused","issues":[]},
          {"period":"7d","rawUsedPct":40,"usedPct":50,"capPct":80,"estimated":false,"expectedUsedPct":40,"resetAt":"2026-01-02T10:00:00Z","status":"ok","issues":[]}]}
        """#
        let account = try Wire.decode(Details.Account.self, Data(body.utf8))
        let short = account.windows[0], week = account.windows[1]
        precondition(short.rawExpected == nil, "Never show a pace marker without a reset time")
        precondition(week.rawExpected == 32 && week.displayUsed == 40)
        precondition(Mode.left.percent(short.displayUsed) == "100%"
          && Mode.left.percent(week.displayUsed) == "60%")
        precondition(short.notice(in: account) == "尚未使用" && short.pace == nil)
        precondition(week.notice(in: account) == nil && week.pace == 8 && account.notice(at: now) == nil)
        func variant(_ flags: String, _ slot: String) throws -> Details.Account {
            let json = #"{"label":"Example","plan":"Pro",\#(flags)"windows":[{"period":"5h",\#(slot)}]}"#
            return try Wire.decode(Details.Account.self, Data(json.utf8))
        }
        let zero = #""rawUsedPct":0,"usedPct":0,"estimated":false"#
        let old = try variant("", zero)
        precondition(old.windows[0].notice(in: old) == "尚未使用")
        let timed = try variant("", zero + #", "resetAt":"2026-01-01T12:00:00Z","expectedUsedPct":60,"capPct":80"#)
        precondition(timed.windows[0].notice(in: timed) == nil && timed.windows[0].pace == -48)
        precondition(timed.windows[0].rawExpected == 48 && timed.windows[0].displayUsed == 0)
        let used = try variant("", #""rawUsedPct":2,"usedPct":2,"estimated":false,"issues":[{"code":"missing_reset_time","message":"未返回重置时间，暂时无法计算配速","actionRequired":false,"affects":["pace","reset_forecast"],"window":"5h"}]"#)
        precondition(used.windows[0].notice(in: used) == "未返回重置时间，暂时无法计算配速" && used.windows[0].pace == nil)
        let estimated = try variant("", #""rawUsedPct":0,"usedPct":0,"estimated":true"#)
        precondition(estimated.windows[0].notice(in: estimated)?.contains("估算") == true)
        let missing = try variant("", #""estimated":false,"status":"missing""#)
        precondition(missing.windows[0].notice(in: missing)?.contains("用量") == true)
        let cached = try variant(#""cached":true,"#, zero)
        precondition(cached.windows[0].notice(in: cached) == nil && cached.notice(at: now)?.contains("缓存") == true)
        let failed = try variant(#""failed":true,"observedAt":"2026-01-01T09:55:00Z","#, zero)
        precondition(failed.windows[0].notice(in: failed) == nil && failed.notice(at: now) == "刷新失败，沿用 5 分钟前的读数")
        let offline = try variant("", zero + #", "status":"stale""#)
        precondition(offline.windows[0].notice(in: offline) == nil)
        let empty = try variant(#""failed":true,"#, #""estimated":false"#)
        precondition(empty.notice(at: now)?.contains("沿用") == false)
        let month = try Wire.decode(Details.Window.self, Data(#"{"period":"month","usedPct":0,"rawUsedPct":0,"estimated":false,"resetAt":null,"status":"unused"}"#.utf8))
        let zeroAccount = try variant("", zero)
        precondition(month.title == "月额度" && month.notice(in: zeroAccount) == "尚未使用")
        print("PASS scoped window states, timed and unused 5h/month, legacy, cache and failed readings")
    }

    private static func checkWallet(at now: Date) throws {
        func wallet(_ input: String) throws -> Details.Wallet {
            try Wire.decode(Details.Wallet.self, Data(input.utf8))
        }
        let amount = try wallet(WalletFixture.amount)
        let expiry = now.addingTimeInterval(7200)
        precondition(amount.balanceText == "12.50 Credits" && amount.quantity == 2)
        precondition(amount.dated(at: now) == [expiry] && amount.availableCount(at: now) == 2)
        precondition(amount.dated(at: expiry).isEmpty && amount.availableCount(at: expiry) == 1)
        let empty = try wallet(WalletFixture.empty)
        precondition(empty.balanceText.isEmpty && empty.quantity == 0)
        let unknown = try wallet(#"{"credits":null,"quantity":null,"expiries":[]}"#)
        precondition(unknown.balanceText.isEmpty && unknown.quantity == nil)
        let partial = try wallet(#"{"credits":12.5,"quantity":0,"partial":true,"creditsPartial":true,"cardsPartial":false,"expiries":[]}"#)
        precondition(partial.balanceText == "12.50 Credits")
        precondition(partial.countText(at: now).isEmpty)
        precondition(unknown.countText(at: now).isEmpty)
        let cards = try wallet(#"{"credits":0,"quantity":2,"partial":true,"creditsPartial":false,"cardsPartial":true,"expiries":[null,"2026-01-01T12:00:00Z"]}"#)
        precondition(cards.balanceText.isEmpty && cards.dated(at: now) == [expiry] && cards.availableCount(at: now) == 2)
        precondition(cards.countText(at: expiry) == "重置卡 1 张")
        // A partial aggregate may include dates from an account with an unknown count.
        let mixed = try wallet(#"{"credits":0,"quantity":0,"cardsPartial":true,"expiries":["2026-01-01T12:00:00Z"]}"#)
        precondition(mixed.countText(at: now).isEmpty && mixed.dated(at: now).isEmpty,
                     "Dates alone must not increase the known card subtotal")
        let legacy = try wallet(#"{"credits":0,"expiries":[null],"partial":true}"#)
        let missing = try wallet(#"{"credits":null,"expiries":[],"partial":true}"#)
        precondition(legacy.quantity == 1 && missing.quantity == nil)
        let old = Details.Wallet(credits: 0, expiries: [])
        precondition(old.quantity == 0)
        let later = Details.Wallet(credits: 0, expiries: [nil, expiry.addingTimeInterval(60)])
        let owners = cards.cards(by: [("B", later), ("A", amount)], at: now)
        precondition(owners.map(\.owner) == ["A", "B"])
        precondition(owners.map(\.date) == [expiry, expiry.addingTimeInterval(60)])
        let anonymous = legacy.cards(by: [], at: now)
        precondition(anonymous.isEmpty && legacy.countText(at: now) == "重置卡 1 张")
        let oldTotal = amount.cards(by: [], at: now)
        precondition(oldTotal.count == 1 && oldTotal[0].owner == nil && oldTotal[0].date == expiry)
        let sparse = try wallet(#"{"quantity":3,"expiries":["2026-01-01T12:00:00Z"]}"#)
        precondition(sparse.dated(at: now) == [expiry] && sparse.availableCount(at: now) == 3)
        precondition(sparse.countText(at: expiry) == "重置卡 2 张")
        let onlyBalance = try wallet(#"{"credits":12.5}"#)
        precondition(onlyBalance.balanceText == "12.50 Credits" && onlyBalance.countText(at: now).isEmpty)
        let absentCount = try wallet(#"{"quantity":null,"expiries":["2026-01-01T12:00:00Z"]}"#)
        precondition(absentCount.dated(at: now).isEmpty && absentCount.countText(at: now).isEmpty)
        let fractional = try wallet(#"{"credits":0,"quantity":1,"expiries":["2026-01-01T12:00:00.125Z"]}"#)
        precondition(fractional.dated(at: expiry) == [expiry.addingTimeInterval(0.125)])
        print("PASS wallet values, expiry boundary, partial subtotals and old totals")
    }

    static func main() async throws {
        let raw = #"{"schemaVersion":1,"revision":"a","generatedAt":"2026-01-01T10:00:00Z","pools":[{"id":"claude","label":"Claude","period":"7d","usedPct":72,"expectedUsedPct":58,"paceUsedPp":14,"nextResetAt":"2026-01-01T10:20:00Z","recoveryPp":47,"afterUsedPct":25,"status":"ok","reason":null,"observedAt":"2026-01-01T09:55:00Z","checkedAt":"2026-01-01T10:00:00Z"}]}"#
        let summary = try Wire.decode(Summary.self, Data(raw.utf8))
        let p = summary.pools[0]
        precondition(Mode.used.percent(p.usedPct) == "72%")
        precondition(Mode.left.percent(p.usedPct) == "28%")
        precondition(Mode.left.pace(p.paceUsedPp) == "-14%")
        precondition(Mode.used.pace(0.1) == "+0%" && Mode.left.pace(0.2) == "+0%")
        precondition(Mode.used.recovery(p.recoveryPp) == "-47%")
        precondition(Mode.left.percent(nil) == "—" && Mode.left.percent(0) == "100%")
        print("PASS summary, missing values, perspective, pace and reset")
        let now = summary.generatedAt
        try checkPoolIssues(at: now)
        try checkWindows(at: now)
        try checkWallet(at: now)
        do {
            _ = try Wire.decode(Details.Fable.self, Data(#"{"events":[{"at":"bad-date"}]}"#.utf8))
            preconditionFailure("Invalid Fable event was silently discarded")
        } catch is DecodingError {}
        func fableForecast(_ json: String) throws -> [Forecast.Event] {
            try Wire.decode(Details.Fable.self, Data(json.utf8)).forecast.upcoming(at: now)
        }
        let future = try fableForecast(#"""
        {"nextResetAt":"2026-01-02T10:00:00Z","recoveryPp":77,"events":[
          {"at":"2026-01-08T10:00:01Z","recoveryPp":3},
          {"at":"2026-01-08T10:00:00Z","recoveryPp":null},
          {"at":"2026-01-01T10:00:00Z","recoveryPp":9},
          {"at":"2026-01-03T10:00:00Z","recoveryPp":17,"afterUsedPct":null},
          {"at":"2026-01-02T10:00:00Z","recoveryPp":2,"afterUsedPct":91}]}
        """#)
        precondition(future.allSatisfy { $0.id == .claude })
        precondition(future.map { Mode.used.recovery($0.recoveryPp) } == ["-2%", "-17%", "—"])
        let none = try fableForecast(#"{"events":[],"nextResetAt":"2026-01-02T10:00:00Z","recoveryPp":17}"#)
        let older = try fableForecast(#"{"nextResetAt":"2026-01-02T10:00:00Z","recoveryPp":17}"#)
        precondition(none.isEmpty && older.map { Mode.left.recovery($0.recoveryPp) } == ["+17%"])
        print("PASS independent seven-day Fable events, explicit empty and legacy next reset")
        precondition(Mode.used.recovery(17) == "-17%" && Mode.left.recovery(17) == "+17%")
        precondition(Mode.used.recovery(nil) == "—" && Mode.left.recovery(nil) == "—")
        precondition(Stamp.time(nil, now: now) == "—" && Stamp.time(now, now: now) == "刚刚")
        precondition(Stamp.time(p.observedAt, now: now) == "5 分钟前")
        precondition(Stamp.time(now.addingTimeInterval(-3600), now: now) == "1 小时前")
        precondition(Stamp.time(now.addingTimeInterval(-86400), now: now) == "1 天前")
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        let today = calendar.date(byAdding: .hour, value: 1, to: day)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        precondition(Stamp.time(today, now: day) == "今天 1:00")
        precondition(Mode.used.reset(at: tomorrow, recovery: 17, now: day) == "明天 1:00 重置 -17%")
        precondition(Mode.left.reset(at: tomorrow, recovery: 17, now: day) == "明天 1:00 重置 +17%")
        precondition(Mode.left.reset(at: tomorrow, recovery: nil, now: day) == "明天 1:00 重置")
        print("PASS relative timestamps and signed reset changes in both perspectives")
        precondition(p.readingTime(at: now) == "5 分钟前" && p.warning(at: now) == nil)
        precondition(p.readingTime(at: p.nextResetAt!) == "25 分钟前 重置待读")
        for (status, label) in [(Pool.Status.estimated, "估算"), (.missing, "暂无读数"), (.auth, "登录失效"),
                                (.partial, "部分缺失")] {
            let example = raw.replacingOccurrences(of: "\"ok\"", with: "\"\(status.rawValue)\"")
            let pool = try Wire.decode(Summary.self, Data(example.utf8)).pools[0]
            let expected = status == .auth ? "登录失效 · 沿用 5 分钟前" : "5 分钟前 " + label
            precondition(pool.readingTime(at: now) == expected)
        }
        let missing = try Wire.decode(Pool.self, Data(#"{"id":"gemini","label":"Gemini","period":"7d","status":"ok"}"#.utf8))
        precondition(missing.readingTime(at: now) == "暂无读数")
        let normal = try Wire.decode(Pool.self, Data(#"{"id":"codex","label":"Codex","period":"7d","usedPct":0,"status":"ok","observedAt":"2026-01-01T10:00:00Z"}"#.utf8))
        precondition(normal.readingTime(at: now) == "刚刚")
        precondition(normal.readingTime(at: now.addingTimeInterval(45 * 60)) == "45 分钟前", "Age alone is not a failure")
        let aged = try Wire.decode(Pool.self, Data(#"{"id":"codex","label":"Codex","period":"7d","usedPct":0,"status":"stale","reason":null,"issues":[],"observedAt":"2026-01-01T08:00:00Z"}"#.utf8))
        precondition(aged.warning(at: now) == nil && aged.readingTime(at: now) == "2 小时前")
        print("PASS plain reading ages, missing values and warning states")
        precondition(summary.transitions(from: now).contains(p.nextResetAt!))
        let cached = Snapshot(summary: summary, receivedAt: now, offline: false)
        let next = cached.accepting(summary, at: now.addingTimeInterval(600))
        precondition(next.receivedAt > now && next.summary.pools[0].observedAt == p.observedAt)
        precondition(Route(url: Route.pool(.codex).url) == .pool(.codex))
        precondition(Route(url: URL(string: "quotapace://pool/unknown")!) == nil)
        precondition(Route(url: Route.overview.url) == .overview)
        print("PASS timeline, timestamps and links")
        precondition(Route(url: URL(string: "quotapace://fable")!) == .pool(.claude))
        precondition(Route(url: URL(string: "quotapace://wallet")!) == .pool(.codex))
        for destination in [Route.calendar, .settings] {
            precondition(Route(url: destination.url) == destination)
        }
        let base = try Endpoint.base("https://example.invalid/prefix/")
        for invalid in ["http://example.invalid", "https://name@example.invalid", "https://example.invalid/?key=value", "https://example.invalid/#fragment"] {
            precondition((try? Endpoint.base(invalid)) == nil)
        }
        precondition(Route.pool(.codex).url.absoluteString == "quotapace://pool/codex")
        let sharedToken = ["Test", "aB9_!"].joined(separator: "-")
        let visibleASCII = String(decoding: 33...126, as: UTF8.self)
        for token in [sharedToken, "!", visibleASCII, String(repeating: "~", count: 256)] {
            let pair = try Endpoint.pair(" \t\(token)\r\n").request(base, token: nil)
            precondition(pair.url?.absoluteString == "https://example.invalid/prefix/v1/pair")
            precondition(pair.httpMethod == "POST" && pair.value(forHTTPHeaderField: "Authorization") == nil)
            precondition(pair.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let json = try JSONDecoder().decode([String: String].self, from: pair.httpBody!)
            precondition(json == ["token": token, "device": "iPad"])
        }
        for invalid in ["", " \t\n", "a b", "a\tb", "a\nb", "a\u{0}", "\u{7f}", "６", String(repeating: "a", count: 257)] {
            do { _ = try Endpoint.pair(invalid).request(base, token: nil); preconditionFailure() }
            catch let error as ServiceError {
                precondition(error == .invalidToken && error.localizedDescription.contains("Token"))
            }
        }
        for resource in [Endpoint.summary,.forecast,.pool(.gemini)] {
            let req = try resource.request(base, token: "fixture")
            precondition(req.httpMethod == "GET" && req.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            precondition(req.url!.path.hasPrefix("/prefix/v1/") && req.url!.query == nil)
        }
        let details = try Wire.decode(Details.self, Data(#"{"id":"codex","label":"Codex","accounts":[],"wallet":{"credits":0,"expiries":[null]}}"#.utf8))
        precondition(details.wallet?.credits == 0)
        print("PASS endpoint validation, request contract, nullable wallet")
        for status in [400, 401] {
            do { try Client.validate(status: status, pairing: true); preconditionFailure() }
            catch let error as ServiceError {
                precondition(error == .rejectedToken && error.localizedDescription.contains("Token"))
            }
        }
        do { try Client.validate(status: 403, pairing: true); preconditionFailure() }
        catch let error as ServiceError { precondition(error == .forbidden) }
        for status in [302, 404, 429, 503] {
            do { try Client.validate(status: status, pairing: true); preconditionFailure() }
            catch let error as ServiceError { precondition(error == .unavailable) }
        }
        precondition(ServiceError.expired.localizedDescription.contains("重新连接"))
        for (status, expected) in [(401, ServiceError.expired), (403, .forbidden), (302, .unavailable)] {
            do { try Client.validate(status: status, pairing: false); preconditionFailure() }
            catch let value as ServiceError { precondition(value == expected) }
        }
        precondition(Forecast.emptyText(usage: [0, 0]) == "尚无消耗，暂无额度可恢复")
        precondition(Forecast.emptyText(usage: [0, nil]).contains("数据不足"))
        precondition(Forecast.emptyText(usage: []).contains("数据不足"))
        precondition(Forecast.emptyText(usage: [8]).contains("重置时间"))
        print("PASS forecast distinguishes missing usage from zero consumption")
        let forecast = try Wire.decode(Forecast.self, Data(#"{"events":[{"id":"codex","at":"2026-01-04T10:00:00Z","recoveryPp":10,"afterUsedPct":null},{"id":"claude","at":"2026-01-02T10:00:00Z","recoveryPp":0,"afterUsedPct":20}]}"#.utf8))
        precondition(forecast.upcoming(at: now).map(\.id) == [.claude,.codex])
        precondition(forecast.upcoming(at: now).map { Mode.left.recovery($0.recoveryPp) } == ["+0%", "+10%"])
        precondition(forecast.upcoming(at: now.addingTimeInterval(86400)).count == 1)
        precondition((try? Client.parseSummary(Data(raw.replacingOccurrences(of: "Version\":1", with: "Version\":2").utf8))) == nil)
        print("PASS connection errors, forecast and schema")
        let timeline = Forecast(events: [
            .init(id: .claude, at: now.addingTimeInterval(604800), recoveryPp: 5),
            .init(id: .claude, at: now.addingTimeInterval(60), recoveryPp: 17),
            .init(id: .codex, at: now.addingTimeInterval(120), recoveryPp: nil),
            .init(id: .claude, at: now.addingTimeInterval(604801), recoveryPp: 1),
            .init(id: .claude, at: now, recoveryPp: 3)
        ])
        let events = timeline.upcoming(at: now)
        precondition(events.map(\.id) == [.claude, .codex, .claude])
        precondition(events.map { Mode.used.recovery($0.recoveryPp) } == ["-17%", "—", "-5%"])
        let filtered = timeline.upcoming(at: now, provider: .claude)
        precondition(filtered.map { Mode.left.recovery($0.recoveryPp) } == ["+17%", "+5%"])
        print("PASS chronological seven-day reset list, provider filter, partial values and boundary")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = MemoryVault()
        let store = SharedStore(directory: directory, vault: vault)
        let response = Data(#"{"token":"fixture","serviceId":"dev","scopes":["summary","detail"],"deviceId":"test-device"}"#.utf8)
        let connection = Repository(store: store, client: Client { request in
            let json = try JSONDecoder().decode([String: String].self, from: request.httpBody!)
            precondition(json == ["token": sharedToken, "device": "iPad"])
            return (response, 200)
        })
        let session = try await connection.connect(address: base.absoluteString, token: " \(sharedToken) ")
        precondition(session.scopes.contains("summary") && session.token == "fixture" && session.serviceId == "dev")
        precondition(vault.value?.token == session.token)
        let saved = try JSONEncoder().encode(vault.value)
        precondition(!String(decoding: saved, as: UTF8.self).contains(sharedToken))
        let echo = Repository(store: store, client: Client { _ in (response, 200) })
        do {
            _ = try await echo.connect(address: base.absoluteString, token: " fixture ")
            preconditionFailure("A shared token cannot serve as a device credential")
        } catch let error as ServiceError { precondition(error == .incompatible) }
        precondition(vault.value?.id == session.id)
        print("PASS shared token exchange and device credential isolation")
        let counter = Counter()
        let repo = Repository(store: store, client: Client { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            await counter.increment()
            try await Task.sleep(nanoseconds: 30_000_000)
            return (Data(raw.utf8), 200)
        })
        async let first = repo.sync()
        async let second = repo.sync()
        _ = try await (first, second)
        let count = await counter.value
        precondition(count == 1 && store.snapshot()?.summary.revision == "a")
        let bytes = try Data(contentsOf: directory.appendingPathComponent("summary.json"))
        let cache = String(decoding: bytes, as: UTF8.self)
        precondition(!cache.contains(session.token) && !cache.contains(sharedToken))
        for status in [503,403,401] {
            let failing = Repository(store: store, client: Client { _ in (Data(), status) })
            do { _ = try await failing.sync(); preconditionFailure() } catch {}
            let current = try store.session()
            if status == 503 { precondition(store.snapshot()?.offline == true) }
            else { precondition(store.snapshot() == nil) }
            precondition((current == nil) == (status == 401))
        }
        // A session saved by the previous app version has no server-side device ID.
        let legacy = #"{"id":"00000000-0000-4000-8000-000000000001","base":"https://example.invalid/prefix/","serviceId":"dev","token":"existing","scopes":["summary","detail"]}"#
        let replacement = try JSONDecoder().decode(Session.self, from: Data(legacy.utf8))
        try store.replace(with: replacement)
        try store.revoke(session)
        let active = try store.session()
        precondition(active?.id == replacement.id)
        print("PASS coalescing, private cache, offline, forbidden, revocation and reconnect race")
        let granted = Repository(store: store, client: Client { request in
            precondition(request.url!.path == "/prefix/v1/pools/codex")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer existing")
            return (Data(#"{"id":"codex","label":"Codex","accounts":[{"label":"A","plan":"Pro","windows":[{"period":"fable/7d","usedPct":50,"rawUsedPct":40,"capPct":80,"resetAt":null,"estimated":true}]}],"wallet":{"credits":42,"expiries":[]}}"#.utf8), 200)
        })
        let limited = try await granted.detail(.codex, session: replacement)
        let window = limited.accounts[0].windows[0]
        precondition(limited.wallet == nil && window.title == "Fable 7d" && Mode.left.percent(window.displayUsed, estimated: window.estimated) == "≈60%")
        let sample = try Wire.decode(Details.self, Data(#"{"id":"claude","label":"Claude","usableFablePct":40,"accounts":[{"label":"A","plan":"Max","windows":[{"period":"7d","capPct":80,"rawUsedPct":30,"usedPct":37.5,"expectedUsedPct":50,"resetAt":"2026-01-03T10:00:00Z","estimated":false}]}]}"#.utf8))
        precondition(sample.usableFablePct == 40 && sample.accounts[0].windows[0].rawExpected == 40)
        precondition(sample.accounts[0].windows[0].displayUsed == 30 && sample.accounts[0].windows[0].pace == -10)
        precondition(window.rawExpected == nil)
        let effective = try Wire.decode(
            Details.Window.self,
            Data(
                #"{"period":"fable/7d","rawUsedPct":30,"usedPct":37.5,"capPct":80,"expectedUsedPct":50,"effectiveUsedPct":60,"effectiveRemainingPct":40,"effectiveExpectedUsedPct":55,"effectivePaceUsedPp":5,"resetAt":"2026-01-03T10:00:00Z","estimated":false}"#
                    .utf8))
        precondition(effective.usesEffective && effective.displayUsed == 60)
        precondition(effective.displayExpected == 55 && effective.displayCap == nil && effective.pace == 5)
        let address = String(repeating: "long", count: 15) + "+qa@example.org"
        let names = Data(#"""
        {"id":"claude","label":"Claude","accounts":[
          {"email":" \#(address) ","label":"账号 0001","remark":"  Aster   Team\n","plan":"team-premium","windows":[]},
          {"email":null,"label":"账号 0002","remark":"Beryl","plan":"Max","windows":[]},
          {"email":"  ","label":"账号 0003","plan":"Pro","windows":[]},
          {"label":"账号 0004","plan":"Pro","windows":[]}]}
        """#.utf8)
        let accountRepo = Repository(store: store, client: Client { _ in (names, 200) })
        let accounts = try await accountRepo.detail(.claude, session: replacement).accounts
        precondition(accounts.map(\.displayName) == ["Aster Team  " + address, "Beryl", "账号 0003", "账号 0004"])
        precondition(accounts[0].remarkText == "Aster Team" && accounts[0].addressText == address)
        precondition(accounts[1].remarkText == "Beryl" && accounts[1].addressText == nil)
        precondition(accounts[0].plan == "team-premium")
        precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("summary.json").path))
        print("PASS long account email, label fallback and memory-only detail")
        print("PASS cap-adjusted account marker and usable Fable")
        let curated = #"{"schemaVersion":1,"revision":"a","generatedAt":"2026-01-01T10:00:00Z","pools":[{"id":"claude","label":"Claude","period":"7d","usedPct":72,"status":"ok"},{"id":"codex","label":"Codex","period":"7d","usedPct":28,"status":"ok"},{"id":"gemini","label":"Gemini","period":"7d","usedPct":18,"status":"ok"},{"id":"opencode-go","label":"OpenCode Go","period":"7d","usedPct":12,"status":"ok"}]}"#
        let all = try Wire.decode(Summary.self, Data(curated.utf8))
        precondition(all.pools.map(\.id) == [.claude, .codex, .gemini, .opencodeGo])
        precondition(all.displayPools(selected: []).map(\.id) == [.claude, .codex, .gemini])
        precondition(all.displayPools(selected: [.opencodeGo, .claude]).map(\.id) == [.opencodeGo, .claude])
        precondition(all.displayPools(selected: [.opencodeGo, .opencodeGo, .gemini, .codex]).map(\.id)
                     == [.opencodeGo, .gemini, .codex])
        precondition(all.displayPools(fixed: .codex).map(\.id) == [.codex])
        let rated = try Wire.decode(
            Details.self,
            Data(#"{"id":"claude","label":"Claude","accounts":[{"label":"A","plan":"max","windows":[{"period":"7d","weight":20,"estimated":false}]},{"label":"B","plan":"max","windows":[{"period":"7d","weight":10,"estimated":false}]}]}"#.utf8))
        precondition(rated.totalRateLabel == "30×")
        let unrated = try Wire.decode(
            Details.self,
            Data(#"{"id":"claude","label":"Claude","accounts":[{"label":"A","plan":"max","windows":[{"period":"7d","weight":20,"estimated":false}]},{"label":"B","plan":"max","windows":[{"period":"7d","estimated":false}]}]}"#.utf8))
        precondition(unrated.totalRateLabel == nil)
        precondition(Mode.used.percent(all.pools.first { $0.id == .opencodeGo }?.usedPct) == "12%")
        precondition(summary.earliest == p.observedAt)
        let transitions = summary.transitions(from: now)
        precondition(transitions == Array(Set(transitions)).sorted())
        precondition(transitions.contains(p.nextResetAt!) && !transitions.contains(now.addingTimeInterval(40 * 60)))
        precondition(transitions.first == now.addingTimeInterval(60), "Widget reading age must advance offline")
        precondition(transitions.contains(now.addingTimeInterval(5 * 60)))
        precondition(transitions.contains(now.addingTimeInterval(30 * 60)))
        print("PASS existing session, scoped detail, account windows and widget selection")
        let claude = Repository(store: store, client: Client { _ in
            (Data(#"{"id":"claude","label":"Claude","accounts":[{"label":"A","plan":"team-premium","windows":[{"period":"7d","weight":6.25,"usedPct":72,"estimated":false}]}],"fable":{"usedPct":36,"expectedUsedPct":58,"paceUsedPp":-22,"nextResetAt":"2026-01-02T01:00:00Z","recoveryPp":17,"afterUsedPct":19,"extra":true},"usableFablePct":28}"#.utf8), 200)
        })
        let detail = try await claude.detail(.claude, session: replacement)
        precondition(detail.fable?.recoveryPp == 17)
        precondition(detail.fable?.usedPct == 36 && detail.fable?.paceUsedPp == -22 && detail.usableFablePct == 28)
        precondition(detail.accounts.first?.windows.first?.weight == 6.25 && limited.fable == nil)
        let walletOnly = Session(id: replacement.id, base: base, serviceId: "dev", token: "existing", scopes: ["wallet"])
        let codex = Repository(store: store, client: Client { _ in (Data(WalletFixture.detail().utf8), 200) })
        let detailOnly = try await codex.detail(.codex, session: replacement)
        precondition(detailOnly.wallet == nil && detailOnly.accounts.allSatisfy { $0.wallet == nil })
        precondition(detailOnly.accounts.map(\.accountKey) == ["opaque-a", "opaque-b"])
        let totals = try await codex.detail(.codex, session: walletOnly)
        precondition(totals.accounts.isEmpty && totals.wallet?.quantity == 2)
        let both = Session(id: replacement.id, base: base, serviceId: "dev", token: "existing", scopes: ["wallet", "detail"])
        let bothDetail = try await codex.detail(.codex, session: both)
        precondition(bothDetail.accounts.map { $0.wallet?.credits } == [12.50, 0])
        precondition(bothDetail.accounts.map { $0.wallet?.quantity } == [2, 0])
        precondition(Stamp.time(bothDetail.accounts[0].observedAt, now: now) == "2 分钟前")
        precondition(bothDetail.accounts[1].observedAt == nil)
        for provider in [Provider.claude, .gemini] {
            let body = WalletFixture.detail().replacingOccurrences(of: "codex", with: provider.rawValue)
            let other = Repository(store: store, client: Client { _ in (Data(body.utf8), 200) })
            let filtered = try await other.detail(provider, session: both)
            precondition(filtered.wallet == nil && filtered.accounts.allSatisfy { $0.wallet == nil })
        }
        let oldAccount = Details.Account(label: "Old", plan: "Pro", email: nil, windows: [])
        precondition(oldAccount.accountKey == nil && oldAccount.wallet == nil)
        print("PASS independent Codex wallet and account grants, legacy account, other providers")
        let hidden = try await claude.detail(.claude, session: walletOnly)
        precondition(hidden.fable == nil && hidden.usableFablePct == nil && hidden.accounts.isEmpty)
        print("PASS independent Fable metrics, scope and account weight")
        let configuration = Data(#"{"revision":"rev:x","sources":[{"id":"gateway","name":"Demo","url":"https://gateway.invalid","prefix":"team","enabled":true,"providers":["claude","codex"],"hasKey":true}],"geminiEnabled":true,"geminiCaps":{"5h":80,"7d":null},"refresh":{"staleMinutes":30},"extra":0}"#.utf8)
        let manager = Repository(store: store, client: Client { request in
            precondition(request.url?.path == "/prefix/v1/settings" && request.httpMethod == "GET")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer existing")
            precondition(request.httpBody == nil && request.cachePolicy == .reloadIgnoringLocalCacheData)
            return (configuration, 200)
        })
        let settings = try await manager.settings(session: replacement)
        precondition(settings.revision == "rev:x" && settings.sources[0].hasKey)
        precondition(settings.geminiEnabled && settings.staleMinutes == 30)
        precondition(settings.geminiCaps?.short == 80 && settings.geminiCaps?.weekly == nil)
        let legacyConfig = try Wire.decode(ServerSettings.self, Data(#"{"revision":"old","sources":[],"refresh":{"geminiEnabled":false,"staleMinutes":45}}"#.utf8))
        precondition(!legacyConfig.geminiEnabled && legacyConfig.staleMinutes == 45)
        precondition(legacyConfig.geminiCaps == nil)
        try checkGeminiLabels()
        try checkGeminiDraft()
        precondition(settings.geminiAccounts == nil && legacyConfig.geminiAccounts == nil)
        let multi = Data(#"""
        {"revision":"g1","sources":[],"refresh":{"staleMinutes":30},"geminiEnabled":true,
         "geminiCaps":{"5h":90,"7d":85},"geminiAccounts":[
            {"id":"native","name":"原生 agy","enabled":true,"plan":"pro","caps":{"5h":65,"7d":null},"state":"ready"},
            {"id":"agys:Lab","name":"agys / Lab","enabled":false,"plan":"unknown","caps":{"5h":null,"7d":42.5},"state":"changed"}]}
        """#.utf8)
        let gemini = try await Repository(store: store, client: Client { request in
            precondition(request.httpMethod == "GET" && request.url?.path == "/prefix/v1/settings")
            return (multi, 200)
        }).settings(session: replacement)
        guard let rows = gemini.geminiAccounts else { preconditionFailure("Gemini accounts missing") }
        precondition(gemini.geminiEnabled && gemini.geminiCaps == nil)
        precondition(rows.map(\.id) == ["native", "agys:Lab"] && rows.map(\.name) == ["原生 agy", "agys / Lab"])
        precondition(rows[0].enabled && rows[0].plan == .pro && rows[0].caps == .init(short: 65))
        precondition(!rows[1].enabled && rows[1].plan == .unknown && rows[1].caps == .init(weekly: 42.5))
        precondition(rows[1].state == "changed")
        let noRows = try Wire.decode(ServerSettings.self, Data(#"{"revision":"none","sources":[],"refresh":{},"geminiEnabled":false,"geminiAccounts":[],"geminiCaps":{"7d":70}}"#.utf8))
        precondition(noRows.geminiAccounts?.isEmpty == true && noRows.geminiCaps == nil)
        print("PASS optional Gemini accounts, explicit empty list and no legacy cap inheritance")
        var draft = rows[1]
        draft.enabled = true
        draft.plan = .ultra5x
        draft.caps = .init()
        let writerGemini = Repository(store: store, client: Client { request in
            precondition(request.httpMethod == "POST" && request.url?.path == "/prefix/v1/settings")
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(Set(json.keys) == ["action", "revision", "id", "enabled", "plan", "caps"])
            precondition(json["action"] as? String == "geminiAccount" && json["revision"] as? String == "g1")
            precondition(json["id"] as? String == "agys:Lab" && json["enabled"] as? Bool == true)
            precondition(json["plan"] as? String == "ultra-5x")
            let caps = json["caps"] as! [String: Any]
            precondition(Set(caps.keys) == ["5h", "7d"] && caps["5h"] is NSNull && caps["7d"] is NSNull)
            return (Data(#"""
            {"revision":"g2","sources":[],"refresh":{},"geminiEnabled":true,"geminiAccounts":[
                {"id":"agys:Lab","name":"agys / Lab","enabled":true,"plan":"ultra-5x","caps":{"5h":null,"7d":null},"state":"pending"},
                {"id":"native","name":"原生 agy","enabled":true,"plan":"pro","caps":{"5h":65,"7d":null},"state":"ready"}]}
            """#.utf8), 200)
        })
        let reloaded = try await writerGemini.settings(session: replacement, change: gemini.change(.geminiAccount(draft)))
        precondition(reloaded.revision == "g2" && reloaded.geminiAccounts?.last == rows[0])
        precondition(reloaded.geminiAccounts?.first?.state == "pending" && reloaded.geminiAccounts?.first?.plan == .ultra5x)
        for row in rows {
            let data = try reloaded.change(.geminiAccount(row)).body()
            let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(json["id"] as? String == row.id && json["enabled"] as? Bool == row.enabled)
            precondition(json["revision"] as? String == "g2" && json["plan"] as? String == row.plan.rawValue)
            let caps = json["caps"] as! [String: Any]
            precondition((caps["5h"] as? Double) == row.caps.short && (caps["5h"] is NSNull) == (row.caps.short == nil))
            precondition((caps["7d"] as? Double) == row.caps.weekly && (caps["7d"] is NSNull) == (row.caps.weekly == nil))
        }
        precondition((try? noRows.change(.geminiAccount(draft)).body()) == nil)
        precondition((try? settings.change(.geminiAccount(draft)).body()) == nil)
        precondition((try? gemini.change(.geminiCaps(30, nil)).body()) == nil)
        for bad in [0, -1, 0.001, 100.01, Double.nan, Double.infinity] {
            draft.caps = .init(short: bad)
            precondition((try? gemini.change(.geminiAccount(draft)).body()) == nil)
            draft.caps = .init(weekly: bad)
            precondition((try? gemini.change(.geminiAccount(draft)).body()) == nil)
        }
        print("PASS single Gemini row write, explicit nullable caps, identity and revision after reorder")
        let defaults = try Wire.decode(ServerSettings.self, Data(#"{"revision":"new","sources":[],"geminiEnabled":false,"refresh":{"geminiEnabled":true}}"#.utf8))
        precondition(!defaults.geminiEnabled && defaults.staleMinutes == 30)
        for (status, expected) in [(403, ServiceError.readOnly), (404, .unsupported), (409, .conflict),
                                   (400, .invalidSettings), (422, .gateway), (503, .unavailable)] {
            let failing = Repository(store: store, client: Client { _ in (configuration, status) })
            do { _ = try await failing.settings(session: replacement); preconditionFailure() }
            catch let failure as ServiceError { precondition(failure == expected) }
            precondition(vault.value?.id == replacement.id)
        }
        precondition(store.snapshot() == nil)
        print("PASS uncached settings, legacy scope and status handling")
        var source = settings.sources[0]
        source.enabled = false
        let change = settings.change(.source(source))
        let writer = Repository(store: store, client: Client { request in
            precondition(request.url?.path == "/prefix/v1/settings" && request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer existing")
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(json["revision"] as? String == "rev:x" && json["action"] as? String == "source")
            let body = json["source"] as! [String: Any]
            precondition(body["key"] == nil && body["enabled"] as? Bool == false && body["id"] as? String == "gateway")
            return (Data(String(decoding: configuration, as: UTF8.self).replacingOccurrences(of: "rev:x", with: "new").utf8), 200)
        })
        let updated = try await writer.settings(session: replacement, change: change)
        precondition(updated.revision == "new")
        func payload(_ action: ServerSettings.Action) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: settings.change(action).body()) as! [String: Any]
        }
        source.url = "https://other.invalid"
        precondition((try? payload(.source(source))) == nil)
        let changed = try payload(.source(source, clearKey: true))
        precondition((changed["source"] as? [String: Any])?["clearKey"] as? Bool == true)
        let probe = try payload(.source(source, key: "synthetic", test: true))
        precondition(probe["action"] as? String == "test" && (probe["source"] as? [String: Any])?["key"] as? String == "synthetic")
        source.providers = [.gemini]
        precondition((try? payload(.source(source, clearKey: true))) == nil)
        source.providers = [.opencodeGo]
        let opencodeSource = try payload(.source(source, clearKey: true))
        precondition((opencodeSource["source"] as? [String: Any])?["providers"] as? [String] == ["opencode-go"])
        source.providers = [.claude]
        source.prefix = "/test/"
        precondition((try? payload(.source(source, clearKey: true))) == nil)
        source.prefix = ""
        source.url = "https://user@host.invalid/"
        precondition((try? payload(.source(source, clearKey: true))) == nil)
        precondition((try? payload(.remove("local"))) == nil)
        let remove = try payload(.remove("gateway"))
        precondition(remove["id"] as? String == "gateway" && remove["action"] as? String == "remove")
        print("PASS revisioned source writes, key handling, connection tests and removal")
        for minutes in [1, 30, 1440] {
            precondition(ServerSettings.parseMinutes(String(minutes)) == minutes)
            let cadence = try payload(.refresh(minutes))
            precondition(Set(cadence.keys) == ["action", "revision", "refresh"])
            precondition(cadence["action"] as? String == "refresh" && cadence["revision"] as? String == "rev:x")
            precondition(cadence["refresh"] as? [String: Int] == ["staleMinutes": minutes])
        }
        for invalid in ["", "0", "-1", "+1", "1.5", "1e2", "1441", "30 分钟"] {
            precondition(ServerSettings.parseMinutes(invalid) == nil)
        }
        for minutes in [-1, 0, 1441] { precondition((try? payload(.refresh(minutes))) == nil) }
        let capsPayload = try payload(.geminiCaps(60, nil))
        let capsBody = capsPayload["geminiCaps"] as? [String: Any]
        precondition(Set(capsPayload.keys) == ["action", "revision", "geminiCaps"]
                     && capsPayload["action"] as? String == "geminiCaps"
                     && capsPayload["revision"] as? String == "rev:x"
                     && (capsBody?["5h"] as? NSNumber)?.doubleValue == 60 && capsBody?["7d"] is NSNull)
        let clearedCaps = try payload(.geminiCaps(nil, 45.5))
        let clearedBody = clearedCaps["geminiCaps"] as? [String: Any]
        precondition(clearedBody?["5h"] is NSNull
                     && (clearedBody?["7d"] as? NSNumber)?.doubleValue == 45.5)
        let emptyCaps = try payload(.geminiCaps(nil, nil))
        let emptyBody = emptyCaps["geminiCaps"] as? [String: Any]
        precondition(emptyBody?["5h"] is NSNull && emptyBody?["7d"] is NSNull)
        for invalid in [(0.0, Optional<Double>.none), (101.0, nil), (0.001, nil), (1.234, 101.0)] {
            precondition((try? payload(.geminiCaps(invalid.0, invalid.1))) == nil)
        }
        let cap60 = try ServerSettings.parseCap("60"), cap455 = try ServerSettings.parseCap("45.5")
        precondition(cap60 == 60 && cap455 == 45.5)
        let capBlank = try ServerSettings.parseCap("  "), cap001 = try ServerSettings.parseCap("0.01")
        let cap100 = try ServerSettings.parseCap("100")
        precondition(capBlank == nil && cap001 == 0.01 && cap100 == 100)
        for invalid in ["0", "-1", "101", "0.001", "1.234", "1e1", "abc", "30 分钟"] {
            var threw = false
            do { _ = try ServerSettings.parseCap(invalid) } catch { threw = true }
            precondition(threw, invalid)
        }
        precondition(ServerSettings.capText(60.0) == "60" && ServerSettings.capText(45.5) == "45.5"
                     && ServerSettings.capText(0.01) == "0.01" && ServerSettings.capText(nil) == "")
        let writes = Repository(store: store, client: Client { request in
            precondition(request.url?.path == "/prefix/v1/settings" && request.httpMethod == "POST")
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            if json["action"] as? String == "refresh" {
                precondition(json["revision"] as? String == "rev:x" && json["refresh"] as? [String: Int] == ["staleMinutes": 17])
                return (Data(#"{"revision":"rev:y","sources":[],"geminiEnabled":true,"refresh":{"staleMinutes":17}}"#.utf8), 200)
            }
            precondition(Set(json.keys) == ["action", "revision", "enabled"])
            precondition(json["action"] as? String == "gemini" && json["enabled"] as? Bool == false)
            precondition(json["revision"] as? String == "rev:y")
            return (Data(#"{"revision":"rev:z","sources":[],"geminiEnabled":false,"refresh":{"staleMinutes":17}}"#.utf8), 200)
        })
        let threshold = try await writes.settings(session: replacement, change: settings.change(.refresh(17)))
        precondition(threshold.staleMinutes == 17 && threshold.geminiEnabled)
        let disabled = try await writes.settings(session: replacement, change: threshold.change(.gemini(false)))
        precondition(disabled.revision == "rev:z" && !disabled.geminiEnabled && disabled.staleMinutes == 17)
        let capsWriter = Repository(store: store, client: Client { request in
            precondition(request.url?.path == "/prefix/v1/settings" && request.httpMethod == "POST")
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(json["action"] as? String == "geminiCaps" && json["revision"] as? String == "rev:z")
            let body = json["geminiCaps"] as! [String: Any]
            precondition((body["5h"] as? NSNumber)?.doubleValue == 60 && body["7d"] is NSNull)
            return (Data(#"{"revision":"rev:w","sources":[],"geminiEnabled":false,"geminiCaps":{"5h":60,"7d":null},"refresh":{"staleMinutes":17}}"#.utf8), 200)
        })
        let capsSaved = try await capsWriter.settings(session: replacement, change: disabled.change(.geminiCaps(60, nil)))
        precondition(capsSaved.revision == "rev:w" && capsSaved.geminiCaps?.short == 60 && capsSaved.geminiCaps?.weekly == nil)
        print("PASS independent refresh and Gemini writes, revision, integer bounds and legacy reads")
        let revoked = Repository(store: store, client: Client { _ in (configuration, 401) })
        do { _ = try await revoked.settings(session: replacement, change: change); preconditionFailure() }
        catch let failure as ServiceError { precondition(failure == .expired && vault.value == nil) }
        print("PASS refresh bounds and expired authorization")
    }
}