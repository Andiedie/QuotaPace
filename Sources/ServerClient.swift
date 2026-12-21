import Foundation

// Only this non-secret reference is persisted. Each pairing has its own Keychain item,
// bound to the exact base URL even if someone later edits the preferences file.
struct ServerLink: Codable, Equatable {
    let address: String
    let serviceId: String
    let scopes: [String]
    let pairingID: UUID
    var keyID: String { hashID(address + "\0" + serviceId + "\0" + pairingID.uuidString) }
}

struct ServerKeys {
    let load: (String) -> String?
    let save: (String, String) -> Bool
    private static let service = "fun.ssoo.QuotaPace.server"
    static let keychain = ServerKeys(
        load: { Keys.get($0, service: service) }, save: { Keys.set($0, $1, service: service) })
}

struct AccessError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Pairing {
    let link: ServerLink
    let token: String
}

final class ServerClient {
    typealias Send = (URLRequest) async throws -> (Data, URLResponse)
    private let send: Send
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    init(send: @escaping Send = { try await ServerClient.session.data(for: $0) }) {
        self.send = send
    }

    private static func base(_ address: String) throws -> String {
        guard let base = Source.validate(address), base.hasPrefix("https://"),
            !base.contains(where: { $0.isWhitespace || $0 == "\\" }),
            let parts = URLComponents(string: base), (1...65535).contains(parts.port ?? 443)
        else { throw ReadError("请填写 HTTPS 地址，移除账号、查询参数和片段。") }
        return base
    }

    private static func validToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    func pair(address: String, token: String) async throws -> Pairing {
        struct Reply: Decodable {
            let token, serviceId: String
            let scopes: [String]
        }
        let base = try Self.base(address)
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.utf8.count <= 256, Self.validToken(clean) else {
            throw ReadError("Token 需为 1–256 个可见 ASCII 字符，不能包含空格。")
        }
        let body = try JSONEncoder().encode(["token": clean, "device": "macOS"])
        let reply: Reply = try await request(base, body: body)
        guard Self.validToken(reply.token), reply.token != clean, !reply.serviceId.isEmpty else {
            throw ReadError("服务器未返回有效的设备凭据。")
        }
        let link = ServerLink(address: base, serviceId: reply.serviceId, scopes: reply.scopes, pairingID: UUID())
        return Pairing(link: link, token: reply.token)
    }

    func read(_ link: ServerLink, token: String) async throws -> Snapshot {
        let address = try Self.base(link.address)
        guard address == link.address, Self.validToken(token) else { throw ReadError("连接信息无效，请重新连接。") }
        let snapshot: Snapshot = try await request(address, token: token)
        guard snapshot.groups.allSatisfy({ $0.key == $0.value.id && $0.value.source == "local" }) else {
            throw ReadError("服务器额度分组格式无效。")
        }
        return snapshot
    }

    func collect(_ link: ServerLink, keys: ServerKeys, previous: Snapshot) async -> Outcome {
        do {
            guard let token = keys.load(link.keyID) else { throw AccessError("无法读取钥匙串，请解锁或重新连接。") }
            try Task.checkCancellation()
            let snapshot = try await read(link, token: token)
            return Outcome(snapshot: snapshot, serverMessage: snapshot.errors["local"] ?? "已同步服务器读数")
        } catch {
            // Never keep displaying restricted account data after access has been withdrawn.
            var snapshot = error is AccessError ? Snapshot() : previous
            snapshot.errors["local"] = error.localizedDescription
            return Outcome(snapshot: snapshot, failed: 1, serverMessage: error.localizedDescription)
        }
    }

    func settings(_ link: ServerLink, keys: ServerKeys, change: Data? = nil) async throws -> SharedSettings {
        let address = try Self.base(link.address)
        guard address == link.address, let token = keys.load(link.keyID), Self.validToken(token) else {
            throw SettingsFailure.expired
        }
        try Task.checkCancellation()
        return try await request(address, body: change, token: token, settings: true)
    }

    private func request<T: Decodable>(
        _ base: String, body: Data? = nil, token: String? = nil, settings: Bool = false
    ) async throws -> T {
        let pairing = !settings && body != nil
        let path = settings ? "/v1/settings" : (pairing ? "/v1/pair" : "/v1/mac")
        guard let url = URL(string: base + path) else {
            throw ReadError("服务器地址无效。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = body != nil ? "POST" : "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await send(request)
        } catch let e as URLError where e.code == .timedOut {
            throw ReadError("连接服务器超时，请稍后重试。")
        } catch {
            throw ReadError("无法连接 QuotaPace Server，请检查网络和 HTTPS 地址。")
        }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw ReadError("无效的服务器响应。") }
        if settings, let failure = SettingsFailure(rawValue: http.statusCode) { throw failure }
        switch http.statusCode {
        case 200..<300: break
        case 300..<400: throw ReadError("不接受重定向，请使用服务器的最终 HTTPS 地址。")
        case 400 where pairing, 401 where pairing, 410 where pairing: throw ReadError("Token 无效，请核对服务器地址和 Token。")
        case 401: throw AccessError("设备授权已撤销。请在「本机」中删除服务器后重新连接。")
        case 403: throw AccessError("权限不足，请联系管理员检查设备权限。")
        case 429: throw ReadError("请求过于频繁，请稍后重试。")
        default: throw ReadError("服务器返回 HTTP \(http.statusCode)。")
        }
        guard data.count < 12 * 1024 * 1024, let value = try? JSONDecoder().decode(T.self, from: data) else {
            throw ReadError("服务器响应格式无效。")
        }
        return value
    }
}
// Shared settings live only in the settings window. In particular, gateway keys are write-only.
struct SharedSettings: Decodable {
    struct Gateway: Decodable {
        let id: String
        var name, url, prefix: String
        var enabled: Bool
        var providers: [String]
        let hasKey: Bool
    }
    struct Refresh: Decodable {
        let staleMinutes: Int
        fileprivate let geminiEnabled: Bool? // Older servers nested this flag in refresh.
    }
    struct GeminiCaps: Decodable, Equatable {
        let short: Double?
        let weekly: Double?
        enum CodingKeys: String, CodingKey { case short = "5h", weekly = "7d" }
        init(short: Double? = nil, weekly: Double? = nil) {
            self.short = short
            self.weekly = weekly
        }
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            short = try box.decodeIfPresent(Double.self, forKey: .short)
            weekly = try box.decodeIfPresent(Double.self, forKey: .weekly)
        }
        var json: JSON {
            func encoded(_ value: Double?) -> Any { value.map { $0 as Any } ?? NSNull() }
            return ["5h": encoded(short), "7d": encoded(weekly)]
        }
        init(shortText: String, weeklyText: String) throws {
            func percent(_ raw: String, _ label: String) throws -> Double? {
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { return nil }
                guard text.range(of: #"^\d+(?:\.\d{1,2})?$"#, options: .regularExpression) != nil,
                    let value = Double(text), value.isFinite, (0.01...100).contains(value)
                else {
                    throw ReadError("\(label)需为 0.01 到 100 之间的百分比，最多两位小数。")
                }
                return value
            }
            short = try percent(shortText, "5 小时额度")
            weekly = try percent(weeklyText, "每周额度")
        }
    }
    struct GeminiAccount: Decodable {
        let id, name, state: String
        var enabled: Bool
        var plan: String
        var caps: GeminiCaps
        var change: JSON {
            ["action": "geminiAccount", "id": id, "enabled": enabled, "plan": plan, "caps": caps.json]
        }
    }
    let revision: String
    let sources: [Gateway]
    let refresh: Refresh
    let geminiEnabled: Bool
    let geminiCaps: GeminiCaps?
    let geminiAccounts: [GeminiAccount]?

    private enum CodingKeys: CodingKey { case revision, sources, refresh, geminiEnabled, geminiCaps, geminiAccounts }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        revision = try box.decode(String.self, forKey: .revision)
        sources = try box.decode([Gateway].self, forKey: .sources)
        refresh = try box.decode(Refresh.self, forKey: .refresh)
        geminiEnabled = try box.decodeIfPresent(Bool.self, forKey: .geminiEnabled) ?? refresh.geminiEnabled ?? true
        geminiCaps = box.contains(.geminiCaps) ? try? box.decode(GeminiCaps.self, forKey: .geminiCaps) : nil
        geminiAccounts = try box.decodeIfPresent([GeminiAccount].self, forKey: .geminiAccounts)
    }

    func edit(_ source: Gateway, key: String = "", clearKey: Bool = false, test: Bool = false) throws -> Data {
        let original = sources.first { $0.id == source.id }
        guard source.id.isEmpty ? sources.count < 8 : original != nil,
            !source.name.isEmpty, !source.providers.isEmpty,
            Set(source.providers).isSubset(of: ["claude", "codex", "opencode-go"]),
            !source.prefix.hasPrefix("/"), !source.prefix.hasSuffix("/")
        else { throw ReadError("请检查名称、转发前缀和供应商。") }
        if source.id == "local" {
            guard source.url == Source.local else { throw ReadError("服务器本机地址不可修改。") }
        } else {
            guard let url = URLComponents(string: source.url), url.scheme == "https", url.url != nil,
                url.host?.isEmpty == false, url.user == nil, url.password == nil, url.query == nil,
                url.fragment == nil, (1...65535).contains(url.port ?? 443),
                !source.url.contains(where: { $0.isWhitespace || $0 == "\\" })
            else { throw ReadError("请填写 HTTPS 网关地址，移除账号、查询参数和片段。") }
        }
        guard key.isEmpty || !clearKey else { throw ReadError("更换密钥前请取消清除选项。") }
        if original?.hasKey == true && original?.url != source.url && key.isEmpty && !clearKey {
            throw ReadError("更换地址时请重新输入密钥，或清除原密钥。")
        }
        var value: JSON = ["id": source.id, "name": source.name, "url": source.url, "prefix": source.prefix,
                           "enabled": source.enabled, "providers": source.providers]
        if !key.isEmpty { value["key"] = key }
        if clearKey { value["clearKey"] = true }
        return try JSONSerialization.data(withJSONObject: ["revision": revision, "action": test ? "test" : "source",
                                                           "source": value] as JSON)
    }

    func geminiCapsChange(short: String, weekly: String) throws -> Data {
        let caps = try GeminiCaps(shortText: short, weeklyText: weekly)
        return try JSONSerialization.data(withJSONObject: ["revision": revision, "action": "geminiCaps",
                                                           "geminiCaps": caps.json] as JSON)
    }
}

enum SettingsFailure: Int, LocalizedError {
    case invalid = 400, expired = 401, readOnly = 403, unsupported = 404, conflict = 409, gateway = 422
    var errorDescription: String? {
        switch self {
        case .invalid: return "请检查设置内容。"
        case .expired: return "设备授权已失效。请在「本机」中删除服务器后重新连接。"
        case .readOnly: return "当前连接只读，无法管理服务器设置。"
        case .unsupported: return "当前服务器不支持共享设置。"
        case .conflict: return "服务器设置已更新，请重新载入。"
        case .gateway: return "网关不可用，请检查地址、前缀和密钥。"
        }
    }
}
