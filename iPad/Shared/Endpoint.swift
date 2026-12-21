import Foundation

enum ServiceError: Error, LocalizedError {
    case address, invalidToken, rejectedToken, expired, forbidden, unavailable, incompatible, storage
    case readOnly, unsupported, conflict, invalidSettings, gateway, reenterKey

    var errorDescription: String? {
        switch self {
        case .address: return "请输入完整的 HTTPS 服务器地址，去掉账号、查询参数和片段。"
        case .invalidToken: return "Token 需包含 1 至 256 个可见 ASCII 字符，不能含空格。"
        case .rejectedToken: return "服务器拒绝连接，请核对服务器地址和 Token。Token 区分大小写。"
        case .expired: return "设备凭证已失效，请使用服务器地址和 Token 重新连接。"
        case .forbidden: return "此设备无权查看这项数据。"
        case .unavailable: return "暂时无法连接服务器，请检查网络和服务器地址后重试。"
        case .incompatible: return "服务数据格式不兼容。"
        case .reenterKey: return "更换地址后，请重新输入或清除网关密钥。"
        case .readOnly: return "当前连接仅可读取额度，无法管理共享设置。"
        case .unsupported: return "服务器暂不支持共享设置。"
        case .conflict: return "共享设置已变更，请重新载入。"
        case .invalidSettings: return "设置无效，请核对输入。"
        case .gateway: return "无法连接网关，请核对地址和密钥。"
        case .storage: return "无法读取共享存储，请解锁设备并检查签名与共享权限。"
        }
    }
}

enum Endpoint {
    case pair(String), summary, forecast, pool(Provider), settings(Data?)

    static func base(_ address: String) throws -> URL {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, let url = parts.url else { throw ServiceError.address }
        return url
    }

    private static func sharedToken(_ value: String) throws -> String {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...256).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw ServiceError.invalidToken }
        return token
    }

    func request(_ base: URL, token: String?) throws -> URLRequest {
        let path: String
        switch self {
        case .pair: path = "pair"
        case .summary: path = "summary"
        case .settings: path = "settings"
        case .forecast: path = "forecast"
        case .pool(let provider): path = "pools/" + provider.rawValue
        }
        let checked = try Self.base(base.absoluteString)
        var request = URLRequest(url: checked.appendingPathComponent("v1/" + path), timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if case .pair(let input) = self {
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(["token": Self.sharedToken(input), "device": "iPad"])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else {
            guard let token, !token.isEmpty, !token.contains(where: { $0.isWhitespace }) else { throw ServiceError.expired }
            request.httpMethod = "GET"
            if case .settings(let body) = self {
                request.cachePolicy = .reloadIgnoringLocalCacheData
                if let body {
                    request.httpMethod = "POST"
                    request.httpBody = body
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
            }
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        return request
    }
}

struct Details: Decodable {
    struct Account: Decodable {
        let label, plan: String
        let email: String?
        var remark: String? = nil
        let windows: [Window]
        var observedAt: Date? = nil
        var accountKey: String? = nil
        var wallet: Wallet? = nil
        var failed, cached: Bool?
        var issues: [ReadingIssue]?

        private var accountIssue: ReadingIssue? { issues?.first { $0.window == nil } }
        var usesPreviousReading: Bool {
            failed == true || cached == true || accountIssue?.affects.contains("freshness") == true
        }

        func notice(at now: Date) -> String? {
            let issue = accountIssue
            let message = ReadingIssue.explanation(issue?.message)
            let hasReading = windows.contains { $0.usedPct != nil || $0.rawUsedPct != nil }
            if failed == true || issue?.code == "refresh_failed" {
                guard hasReading else { return "刷新失败，暂未获取用量，请稍后再试" }
                guard let observedAt else { return "刷新失败，沿用上次读数，更新时间未知" }
                return "刷新失败，沿用 \(Stamp.time(observedAt, now: now))的读数"
            }
            if let message { return message }
            if cached == true, hasReading { return "显示缓存数据，实际更新时间未知" }
            return nil
        }

        var addressText: String? {
            guard let address = email?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !address.isEmpty else { return nil }
            return address
        }

        var remarkText: String? {
            guard let raw = remark else { return nil }
            let printable = raw.unicodeScalars.prefix(4096).map {
                CharacterSet.controlCharacters.contains($0) ? " " : String($0)
            }.joined()
            let collapsed = printable.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !collapsed.isEmpty else { return nil }
            let text = String(collapsed.prefix(120)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            let identity = addressText ?? (label.contains("@") ? label.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
            if let identity {
                let folded = text.lowercased()
                let foldedIdentity = identity.lowercased()
                let local = String(foldedIdentity.split(separator: "@", maxSplits: 1).first ?? "")
                if folded == foldedIdentity || (!local.isEmpty && folded == local) { return nil }
            }
            return text
        }

        var displayName: String {
            if let remark = remarkText {
                return addressText.map { remark + "  " + $0 } ?? remark
            }
            return addressText ?? label
        }
    }
    struct Window: Decodable {
        let period: String
        let weight: Double?
        let usedPct, rawUsedPct, capPct, expectedUsedPct: Double?
        let effectiveUsedPct, effectiveRemainingPct, effectiveExpectedUsedPct, effectivePaceUsedPp: Double?
        let resetAt: Date?
        let estimated: Bool
        var status: String?
        var issues: [ReadingIssue]?
        var usesEffective: Bool {
            period == "fable/7d" && effectiveUsedPct != nil && effectiveUsedPct!.isFinite
        }
        var rawExpected: Double? {
            guard resetAt != nil, let capPct, capPct > 0, let expectedUsedPct else { return nil }
            return min(100, capPct) * min(100, max(0, expectedUsedPct)) / 100
        }
        var displayUsed: Double? {
            let value = usesEffective ? effectiveUsedPct : (rawUsedPct ?? usedPct)
            guard let value, value.isFinite else { return nil }
            return min(100, max(0, value))
        }
        var displayExpected: Double? {
            if usesEffective {
                guard resetAt != nil, let value = effectiveExpectedUsedPct, value.isFinite else { return nil }
                return min(100, max(0, value))
            }
            return rawExpected
        }
        var displayCap: Double? { usesEffective ? nil : capPct }
        var pace: Double? {
            if usesEffective {
                guard resetAt != nil, let used = displayUsed, let expected = displayExpected else { return nil }
                if let pace = effectivePaceUsedPp, pace.isFinite { return pace }
                return used - expected
            }
            guard resetAt != nil, let expectedUsedPct else { return nil }
            if let rawUsedPct, rawUsedPct.isFinite, let expected = rawExpected {
                return min(100, max(0, rawUsedPct)) - expected
            }
            guard let usedPct else { return nil }
            return usedPct - expectedUsedPct
        }

        func notice(in account: Account) -> String? {
            let issue = issues?.first { $0.window == nil || $0.window == period }
            let message = ReadingIssue.explanation(issue?.message)
            if estimated || status == "estimated" { return message ?? "重置后还没有新读数，暂按满额估算" }
            if status == "missing" || (usedPct == nil && rawUsedPct == nil) { return message ?? "暂未获取用量，请稍后再看" }
            if let message { return message }
            guard resetAt == nil else { return nil }
            if rawUsedPct == 0 && (usedPct ?? 0) == 0 {
                guard !account.usesPreviousReading, status == nil || status == "unused" || status == "ok" else { return nil }
                return "尚未使用"
            }
            return "未返回重置时间，暂时无法计算配速"
        }

        var title: String {
            switch period {
            case "5h": return "5h"
            case "7d": return "7d"
            case "fable/7d": return "Fable 7d"
            case "month": return "月额度"
            default: return period
            }
        }
    }
    struct Wallet: Decodable {
        let credits: Double?
        let expiries: [Date?]
        let quantity: Int?
        let partial, creditsPartial, cardsPartial: Bool

        private enum CodingKeys: String, CodingKey {
            case credits, expiries, quantity, partial, creditsPartial, cardsPartial
        }

        init(credits: Double?, expiries: [Date?]) {
            self.credits = credits
            self.expiries = expiries
            quantity = expiries.count
            partial = false
            creditsPartial = false
            cardsPartial = false
        }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            credits = try data.decodeIfPresent(Double.self, forKey: .credits)
            expiries = try data.decodeIfPresent([Date?].self, forKey: .expiries) ?? []
            partial = try data.decodeIfPresent(Bool.self, forKey: .partial) ?? false
            creditsPartial = try data.decodeIfPresent(Bool.self, forKey: .creditsPartial) ?? partial
            cardsPartial = try data.decodeIfPresent(Bool.self, forKey: .cardsPartial) ?? partial
            // Older totals omitted quantity. Explicit null means the count is unknown.
            if data.contains(.quantity) {
                quantity = try data.decodeIfPresent(Int.self, forKey: .quantity)
            } else {
                quantity = cardsPartial && expiries.isEmpty ? nil : expiries.count
            }
        }

        var balanceText: String {
            guard let credits, credits > 0 else { return "" }
            return String(format: "%.2f Credits", credits)
        }

        func countText(at now: Date, accounts: [Account] = []) -> String {
            let known = cardsPartial ? accounts.compactMap(\.wallet).filter { $0.quantity != nil } : []
            let count = known.isEmpty ? availableCount(at: now) : known.reduce(0) { $0 + $1.availableCount(at: now) }
            return count > 0 ? "重置卡 \(count) 张" : ""
        }

        // A missing expiry still consumes one slot. Never allocate from a wire count.
        private var datedSlots: [Date] {
            expiries.prefix(max(0, quantity ?? 0)).compactMap { $0 }
        }

        func availableCount(at now: Date) -> Int {
            max(0, quantity ?? 0) - datedSlots.filter { $0 <= now }.count
        }

        func dated(at now: Date) -> [Date] {
            datedSlots.filter { $0 > now }.sorted()
        }

        func cards(by accounts: [(name: String, wallet: Wallet)], at now: Date) -> [(owner: String?, date: Date)] {
            guard !accounts.isEmpty else { return dated(at: now).map { (nil, $0) } }
            return accounts.flatMap { account in
                account.wallet.dated(at: now).map { (account.name, $0) }
            }.sorted { $0.1 < $1.1 }
        }
    }
    let id: Provider
    let label: String
    let accounts: [Account]
    let wallet: Wallet?
    struct Fable: Decodable {
        let usedPct, expectedUsedPct, paceUsedPp, recoveryPp: Double?
        let nextResetAt: Date?
        let estimated: Bool?
        struct Reset: Decodable {
            let at: Date
            let recoveryPp: Double?
        }
        let events: [Reset]?
        var issues: [ReadingIssue]?

        var notice: String? {
            let issue = issues?.first { $0.window == nil || $0.window == "fable/7d" }
            return ReadingIssue.explanation(issue?.message)
        }

        var forecast: Forecast {
            // An explicit empty list is authoritative. Older servers sent one reset.
            let resets = events ?? nextResetAt.map { [Reset(at: $0, recoveryPp: recoveryPp)] } ?? []
            return Forecast(events: resets.map { .init(id: .claude, at: $0.at, recoveryPp: $0.recoveryPp) })
        }
    }
    let fable: Fable?
    let usableFablePct: Double?
    var issues: [ReadingIssue]?
    var reason: String?
}

extension Details {
    var totalRateLabel: String? {
        guard !accounts.isEmpty else { return nil }
        var total = 0.0
        for account in accounts {
            guard let weight = account.windows.first(where: { $0.period == "7d" })?.weight,
                  weight.isFinite, weight > 0 else { return nil }
            total += weight
        }
        let rounded = (total * 100).rounded() / 100
        var number = String(rounded)
        if number.hasSuffix(".0") { number.removeLast(2) }
        return number + "×"
    }
}