import Foundation

// Manual operations use the complete in-memory card user value and never the short label.
enum Scope: Equatable {
    case sync, discover, all
    case provider(String)
    case account(String, String)
    var manual: Bool { self != .sync && self != .discover }
    func matches(_ group: String, _ id: String) -> Bool {
        switch self {
        case .all: return true
        case .provider(let key): return group == key
        case .account(let key, let a): return key == group && id == a
        default: return false
        }
    }
    func includes(_ group: String) -> Bool {
        switch self {
        case .account(let id, _), .provider(let id): return id == group
        default: return true
        }
    }
}
struct ReadError: Error, LocalizedError {
    var text: String
    var errorDescription: String? { text }
    init(_ text: String) { self.text = text }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}
private final class Limits {
    // Use only the owner's effective 'on' state, cap settings and rate tier. No authentication material crosses SSH.
    static func fetch(_ s: Source, providers: [String], agent: String?) throws -> JSON {
        let remote = !s.owner.isEmpty
        guard remote || s.isLocal, Source.validHost(s.owner), !providers.isEmpty,
            providers.allSatisfy({
                $0.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil
            })
        else { throw ReadError("需指定上限来源") }
        let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            "Resources/owner.py")
        let url = Bundle.main.url(forResource: "owner", withExtension: "py") ?? local
        let script = try Data(contentsOf: url)
        let p = Process()
        let input = Pipe()
        let output = Pipe()
        p.executableURL = URL(fileURLWithPath: remote ? "/usr/bin/ssh" : "/usr/bin/python3")
        var args = [String]()
        if remote {
            args = [
                "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=6", "-o",
                "ServerAliveInterval=4", "-o", "ServerAliveCountMax=2",
            ]
            if let agent, !agent.isEmpty {
                args += ["-o", "IdentityAgent=" + (agent as NSString).expandingTildeInPath]
            }
            args += [s.owner, "python3"]
        }
        p.arguments = args + ["-"] + providers
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = NSHomeDirectory() + "/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        p.environment = env
        p.standardOutput = output
        p.standardInput = input
        p.standardError = FileHandle.nullDevice
        try p.run()
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 23, execute: timeout)
        defer { timeout.cancel() }
        input.fileHandleForWriting.write(script)
        try? input.fileHandleForWriting.close()
        let response = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let obj = try? JSONSerialization.jsonObject(with: response) as? JSON,
            providers.allSatisfy({ obj[$0] is JSON })
        else { throw ReadError("读取账号上限失败") }
        return obj
    }
}
struct Outcome {
    var snapshot: Snapshot
    var attempts = 0, updated = 0, failed = 0, recent = 0
    var serverMessage: String?
    var message: String {
        if let serverMessage { return serverMessage }
        if failed > 0 { return "\(updated) 个已更新，\(failed) 个失败" + (recent > 0 ? "，\(recent) 个沿用原读数" : "") }
        if recent > 0 { return "\(updated) 个已更新，\(recent) 个沿用原读数" }
        return updated > 0 ? "已更新 \(updated) 个账号" : "已同步 Magpie 读数"
    }
}
final class Gateway {
    private let session: URLSession
    private var limits = [String: (Date, JSON, Set<String>)]()
    private var attempts = [String: Date]()
    private var blocked = [String: Date]()
    private var retries = [String: (count: Int, due: Date)]()
    deinit { session.invalidateAndCancel() }
    init() {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.httpMaximumConnectionsPerHost = 2
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 55
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }
    static func request(_ s: Source, provider: String? = nil, user: String? = nil, key: String? = nil) throws
        -> URLRequest
    {
        guard Source.validate(s.url) == s.url,
            var parts = URLComponents(
                string: s.url + "/v1/magpie/quotas/" + (provider == nil ? "cards" : "refresh"))
        else { throw ReadError("Magpie 地址无效") }
        if let provider {
            var params = [URLQueryItem(name: "provider", value: s.path(provider))]
            if let user, !user.isEmpty { params.append(URLQueryItem(name: "user", value: user)) }
            parts.queryItems = params
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        } else {
            parts.queryItems = [URLQueryItem(name: "kept", value: "1")]
        }
        guard let url = parts.url else { throw ReadError("无效的额度地址") }
        var r = URLRequest(url: url)
        r.httpMethod = provider == nil ? "GET" : "POST"
        r.timeoutInterval = provider == nil ? 12 : 45
        if let key, !key.isEmpty { r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }
    private func fetch(_ r: URLRequest) async throws -> [JSON] {
        let (data, resp) = try await session.data(for: r)
        guard let response = resp as? HTTPURLResponse else { throw ReadError("Magpie 响应无效") }
        switch response.statusCode {
        case 200..<300: break
        case 401, 403: throw ReadError("授权失效，请检查来源密钥")
        case 429:
            let delay = Double(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 300
            blocked[r.url?.host ?? ""] = Date() + max(60, delay)
            throw ReadError("来源限流，稍后再试")
        case 404, 405: throw ReadError("此来源不支持该接口")
        default: throw ReadError("来源返回 HTTP \(response.statusCode)")
        }
        guard data.count < 12 * 1024 * 1024, let obj = try? JSONSerialization.jsonObject(with: data) as? JSON,
            let rows = obj["data"] as? [JSON]
        else { throw ReadError("额度卡格式无法识别") }
        return rows
    }
    func probe(_ s: Source, key: String?) async throws -> [String] {
        let rows = try await fetch(Self.request(s, key: key))
        return Self.providers(rows, s)
    }
    static func providers(_ rows: [JSON], _ s: Source) -> [String] {
        Array(
            Set(
                rows.compactMap { row -> String? in
                    guard let raw = row["provider"] as? String, s.accepts(raw) else { return nil }
                    return raw.split(separator: "/").last.map(String.init)
                })
        ).sorted()
    }
    static func assemble(_ rows: [JSON], _ s: Source, metadata: JSON?, rules: JSON) -> [String: Group] {
        var result = [String: Group]()
        for row in rows {
            guard let raw = row["provider"] as? String, s.accepts(raw),
                let id = raw.split(separator: "/").last.map(String.init)
            else { continue }
            let user = row["user"] as? String ?? ""
            if user.isEmpty && (row["kind"] as? String == "subscription" || row["readError"] != nil) { continue }
            let rid = s.id + "|" + id
            let owner = metadata?[id] as? JSON
            let meta = owner.map { dictionary($0[identity(id, user)]) } ?? (s.fullCaps ? [:] : nil)
            guard let a = Account.parse(row, source: s.id, meta: meta, rules: rules) else { continue }
            var g = result[rid] ?? Group(id: rid, accounts: [])
            if let i = g.accounts.firstIndex(where: { $0.id == a.id }) {
                if (g.accounts[i].read ?? .distantPast) < (a.read ?? .distantPast) { g.accounts[i] = a }
            } else {
                g.accounts.append(a)
            }
            result[rid] = g
        }
        for k in result.keys { result[k]?.accounts.sort { $0.id < $1.id } }
        return result
    }
    private func metadata(_ s: Source, _ ids: [String], _ rules: JSON, _ force: Bool) -> (JSON?, String?) {
        if s.fullCaps && s.owner.isEmpty && !s.isLocal { return (nil, "按返回账号的原始额度计算") }
        let key = [s.id, s.url, s.prefix, s.owner].joined(separator: "|")
        let prev = limits[key]
        if !force, let (date, cached, ps) = prev, Date().timeIntervalSince(date) < 900, Set(ids).isSubset(of: ps) {
            return (cached, nil)
        }
        do {
            let obj = try Limits.fetch(s, providers: ids, agent: rules["identity_agent"] as? String)
            limits[key] = (Date(), obj, Set(ids))
            return (obj, nil)
        } catch {
            if let (date, old, _) = prev { return (old, "上限缓存 · " + shortDate(date)) }
            return (nil, "账号状态和上限待读")
        }
    }
    static func error(_ error: Error) -> String {
        if let e = error as? ReadError { return e.text }
        if let e = error as? URLError, e.code == .timedOut { return "连接超时" }
        return "无法连接 Magpie"
    }
    // Only one pass runs per instance. All local prefix mappings share a single cached GET.
    func collect(_ prefs: Preferences, previous: Snapshot, scope: Scope, progress: ((Snapshot) -> Void)? = nil)
        async -> Outcome
    {
        guard prefs.server == nil else { return Outcome(snapshot: Snapshot(), failed: 1) }
        var out = Outcome(snapshot: previous)
        let rules = prefs.localRules(Storage.rules())
        var shared = [String: [JSON]]()
        let allowed = Set(prefs.sources.map { [$0.id, $0.url, $0.prefix, $0.owner].joined(separator: "|") })
        limits = limits.filter { allowed.contains($0.key) }
        retries = retries.filter { allowed.contains($0.key) }
        attempts = attempts.filter { Date().timeIntervalSince($0.value) < 30 }
        for s in prefs.sources where s.enabled {
            if Task.isCancelled { break }
            let retryKey = [s.id, s.url, s.prefix, s.owner].joined(separator: "|")
            if scope == .sync, let last = retries[retryKey], last.due > Date() { continue }
            let desired = Set(prefs.selected.filter { $0.hasPrefix(s.id + "|") && scope.includes($0) })
            if desired.isEmpty && scope != .discover { continue }
            let endpoint = s.hasKey ? s.id : s.url
            do {
                let apiKey = s.hasKey ? Keys.get(s.id) : nil
                if s.hasKey && apiKey == nil { throw ReadError("无法读取保存的网关密钥") }
                let req = try Self.request(s, key: apiKey)
                if let until = blocked[req.url?.host ?? ""], until > Date() { throw ReadError("来源限流，稍后再试") }
                var rows: [JSON]
                if let cached = shared[endpoint] {
                    rows = cached
                } else {
                    rows = try await fetch(req)
                    shared[endpoint] = rows
                }
                let ids = Self.providers(rows, s)
                out.snapshot.catalog[s.id] = ids
                out.snapshot.checked[s.id] = Date()
                out.snapshot.errors[s.id] = nil
                if desired.isEmpty {
                    retries[retryKey] = nil
                    continue
                }
                guard !ids.isEmpty else { throw ReadError("来源暂未返回额度卡") }
                let (meta, issue) = metadata(s, ids, rules, scope == .discover || scope == .all)
                var groups = Self.assemble(rows, s, metadata: meta, rules: rules)
                let checkedAt = Date()
                var jobs = [(String, String, String, Date?)]()
                for group in groups.values where desired.contains(group.id) {
                    let key = group.id
                    for a in group.accounts {
                        guard
                            scope.matches(key, a.id)
                                || (scope == .sync && prefs.shouldRefresh(read: a.measuredAt, at: checkedAt))
                        else { continue }
                        if Date().timeIntervalSince(attempts[a.id] ?? .distantPast) < 30 {
                            out.recent += 1
                            continue
                        }
                        if meta == nil && !s.fullCaps { continue }
                        guard
                            let row = rows.first(where: { r in
                                guard r["provider"] as? String == s.path(group.provider) else { return false }
                                let h = identity(group.provider, r["user"] as? String ?? "")
                                return a.id == family(group.provider) + "-" + hashID(s.id + "\0" + h).prefix(12)
                            })
                        else { continue }
                        jobs.append((group.id, a.id, row["user"] as? String ?? "", a.measuredAt))
                    }
                }
                var failed = Set<String>()
                var tried = Set<String>()
                func apply(_ groups: [String: Group], _ snapshot: inout Snapshot) {
                    for key in desired {
                        if var group = groups[key] {
                            let old = previous.groups[key]
                            if meta == nil && !s.fullCaps, let old { group = old }
                            group.issue = issue
                            for i in group.accounts.indices {
                                let a = group.accounts[i]
                                if let prior = old?.accounts.first(where: { $0.id == a.id }),
                                    (a.read ?? .distantPast) < (prior.read ?? .distantPast) || a.failed
                                {
                                    group.accounts[i] = prior
                                    group.accounts[i].email = a.email ?? prior.email
                                    group.accounts[i].failed = true
                                }
                                if failed.contains(a.id) { group.accounts[i].failed = true }
                            }
                            // A missing row must not make the pool appear larger. An explicit
                            // disable or a confirmed removal on the owner takes precedence.
                            if let old, meta != nil || s.fullCaps {
                                let states = meta?[group.provider] as? JSON
                                let present = Set(group.accounts.map(\.id))
                                for var prior in old.accounts where !present.contains(prior.id) {
                                    if let states {
                                        let record = states.first {
                                            family(group.provider) + "-" + hashID(s.id + "\0" + $0.key).prefix(12)
                                                == prior.id
                                        }
                                        if record == nil
                                            || record.flatMap({ dictionary($0.value)["enabled"] as? Bool })
                                                == false
                                        {
                                            continue
                                        }
                                    }
                                    prior.failed = true
                                    group.accounts.append(prior)
                                }
                                group.accounts.sort { $0.id < $1.id }
                            }
                            snapshot.groups[key] = group
                        } else if var old = snapshot.groups[key] {
                            let pid = old.provider
                            if let ms = meta?[pid] as? JSON, !ms.isEmpty,
                                ms.values.allSatisfy({ dictionary($0)["enabled"] as? Bool == false })
                            {
                                old.accounts = []
                                old.issue = "账号均已停用"
                            } else {
                                old.issue = "未返回额度卡，保留上次读数"
                            }
                            snapshot.groups[key] = old
                        } else {
                            snapshot.groups[key] = Group(id: key, accounts: [], issue: "没有可用账号或读数")
                        }
                    }
                }
                apply(groups, &out.snapshot)
                progress?(out.snapshot)
                for (key, id, user, _) in jobs {
                    if Task.isCancelled { return out }
                    if (blocked[req.url?.host ?? ""] ?? .distantPast) > Date() {
                        failed.insert(id)
                        out.failed += 1
                        continue
                    }
                    attempts[id] = Date()
                    tried.insert(id)
                    out.attempts += 1
                    do {
                        let r = try Self.request(s, provider: groups[key]?.provider, user: user, key: apiKey)
                        let response = try await fetch(r)
                        let m = Self.assemble(response, s, metadata: meta, rules: rules)[key]?.accounts.first {
                            $0.id == id
                        }
                        if let fresh = m, let i = groups[key]?.accounts.firstIndex(where: { $0.id == id }) {
                            groups[key]?.accounts[i] = fresh
                            apply(groups, &out.snapshot)
                            progress?(out.snapshot)
                        }
                    } catch {
                        failed.insert(id)
                        out.failed += 1
                        out.snapshot.errors[s.id] = Self.error(error)
                    }
                }
                if Task.isCancelled { return out }
                if !tried.isEmpty && (blocked[req.url?.host ?? ""] ?? .distantPast) <= Date() {
                    let check = try await fetch(req)
                    shared[endpoint] = check
                    let verified = Self.assemble(check, s, metadata: meta, rules: rules)
                    for (key, id, _, before) in jobs where tried.contains(id) && !failed.contains(id) {
                        guard let a = verified[key]?.accounts.first(where: { $0.id == id }), !a.failed else {
                            out.failed += 1
                            failed.insert(id)
                            continue
                        }
                        if (a.measuredAt ?? .distantPast) > (before ?? .distantPast) {
                            out.updated += 1
                        } else {
                            out.recent += 1
                        }
                    }
                    apply(verified, &out.snapshot)
                } else if !failed.isEmpty {
                    apply(groups, &out.snapshot)
                }
                retries[retryKey] = nil
                progress?(out.snapshot)
            } catch {
                if Task.isCancelled { return out }
                let failures = (retries[retryKey]?.count ?? 0) + 1
                retries[retryKey] = (failures, Date() + Double(RefreshQueue.retryMinutes(failures) * 60))
                out.failed += 1
                out.snapshot.errors[s.id] = Self.error(error)
                progress?(out.snapshot)
            }
        }
        return out
    }
}
