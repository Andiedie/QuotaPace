import Foundation
import Security

struct Source: Codable, Equatable {
    static let local = "http://127.0.0.1:3425"
    var id: String = UUID().uuidString
    var name: String
    var url: String = local
    var prefix: String = ""
    var owner: String = ""
    var enabled = true
    var hasKey = false
    var fullCaps = false
    func allowsReuse(at address: String) -> Bool { !hasKey || url == address }
    var isLocal: Bool { url == Self.local && prefix.isEmpty }
    func accepts(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.contains("|") && parts.dropLast().joined(separator: "/") == prefix
            && !(parts.last ?? "").isEmpty
    }
    func path(_ provider: String) -> String { prefix.isEmpty ? provider : prefix + "/" + provider }
    static func validate(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/v1") { s.removeLast(3) }
        guard let c = URLComponents(string: s), let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
            c.query == nil, c.fragment == nil, c.url != nil,
            c.scheme == "https" || (c.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host))
        else { return nil }
        return s
    }
    static func validHost(_ s: String) -> Bool {
        s.isEmpty || s.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.@-]*$"#, options: .regularExpression) != nil
    }
}
enum Perspective: String, Codable, CaseIterable {
    case remaining, used
    var label: String { self == .used ? "已用" : "剩余" }
    func value(_ remaining: Double?) -> Double? { self == .used ? remaining.map { 100 - $0 } : remaining }
    func pace(_ pool: Pool) -> String {
        self == .used ? paceText(pool.expected, pool.remaining) : pool.pace
    }
    func recovery(_ gain: Double) -> String { (self == .used ? "-" : "+") + percent(gain, precise: true) }
}
enum DisplayTheme: String, Codable, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}
struct Preferences: Codable, Equatable {
    var sources: [Source]
    var order: [String]
    var fable: Set<String> = []
    var numbers = true
    static let staleRange = 1...1440
    var staleMinutes = 30
    var perspective: Perspective = .remaining
    var showCount = true
    var theme: DisplayTheme = .system
    // Menu bar rows selected by this Mac. Absent keeps the first three enabled providers.
    var menuBar: [String]? = nil
    static let menuBarLimit = 3
    // Local sources, ordering and threshold remain intact while the server is active.
    var server: ServerLink? = nil
    // Optional local SSH socket imported when retiring the legacy Python client.
    var identityAgent: String? = nil
    func localRules(_ rules: JSON) -> JSON {
        var local = rules
        if let identityAgent, !identityAgent.isEmpty { local["identity_agent"] = identityAgent }
        return local
    }
    private static let serverRows = ["local|claude", "local|codex", "local|agy-cli", "local|opencode-go"]
    func usesFable(_ group: Group) -> Bool {
        group.hasFable && server == nil && fable.contains(group.id)
    }
    func providerName(_ provider: String) -> String {
        provider == "codex" ? "Codex" : brand(provider)
    }
    func sourceName(_ key: String) -> String {
        server == nil ? (source(key)?.name ?? "") : "服务器"
    }
    func shouldRefresh(read: Date?, at now: Date) -> Bool {
        server == nil && now.timeIntervalSince(read ?? .distantPast) > Double(staleMinutes) * 60
    }
    var selected: [String] {
        if server != nil { return Self.serverRows }
        return order.filter { key in sources.contains { $0.enabled && key.hasPrefix($0.id + "|") } }
    }
    var visible: [String] {
        guard let menuBar else { return Array(selected.prefix(Self.menuBarLimit)) }
        let chosen = Set(menuBar)
        return Array(selected.filter(chosen.contains).prefix(Self.menuBarLimit))
    }
    mutating func setMenuBar(_ id: String, _ flag: Bool) {
        var chosen = visible
        if flag {
            guard selected.contains(id), chosen.count < Self.menuBarLimit, !chosen.contains(id) else { return }
            chosen.append(id)
        } else {
            chosen.removeAll { $0 == id }
        }
        menuBar = chosen
    }
    func source(_ key: String) -> Source? { sources.first { key.hasPrefix($0.id + "|") } }
    static func initial(rules: JSON) -> Preferences {
        var sources = [Source(id: "local", name: "本机")]
        let remotes = rules["remotes"] as? [String: String] ?? [:]
        for id in remotes.keys.sorted() where !id.isEmpty && id != "local" && !id.contains("|") {
            guard let alias = remotes[id], Source.validHost(alias) else { continue }
            sources.append(Source(id: id, name: alias, prefix: id, owner: alias))
        }
        let owner = sources.dropFirst().first?.id ?? "local"
        return Preferences(sources: sources, order: [owner + "|codex", owner + "|claude", "local|agy-cli"],
                           perspective: .used)
    }
    mutating func select(_ id: String, _ flag: Bool) {
        if !flag {
            order.removeAll { $0 == id }
            menuBar = menuBar?.filter { $0 != id }
        } else if !order.contains(id) { order.append(id) }
    }
    mutating func move(_ id: String, _ delta: Int) {
        guard let index = order.firstIndex(of: id), order.indices.contains(index + delta) else { return }
        order.swapAt(index, index + delta)
    }
    mutating func remove(_ id: String) {
        sources.removeAll { $0.id == id }
        order.removeAll { $0.hasPrefix(id + "|") }
        fable = fable.filter { !$0.hasPrefix(id + "|") }
        menuBar = menuBar?.filter { !$0.hasPrefix(id + "|") }
    }
    static func load() -> Preferences { Storage.load("preferences") ?? initial(rules: Storage.rules()) }
}
// Keep existing sources, ordering and refresh settings when opening 1.0 preferences.
// Keychain identifiers are retained only for the one-time migration of legacy items.
extension Preferences {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sources: try box.decode([Source].self, forKey: .sources),
            order: try box.decode([String].self, forKey: .order))
        fable = try box.decodeIfPresent(Set<String>.self, forKey: .fable) ?? []
        numbers = try box.decodeIfPresent(Bool.self, forKey: .numbers) ?? true
        if let saved = try? box.decode(Int.self, forKey: .staleMinutes), Self.staleRange.contains(saved) {
            staleMinutes = saved
        }
        perspective = try box.decodeIfPresent(Perspective.self, forKey: .perspective) ?? .remaining
        showCount = try box.decodeIfPresent(Bool.self, forKey: .showCount) ?? true
        theme = (try? box.decode(DisplayTheme.self, forKey: .theme)) ?? .system
        menuBar = try box.decodeIfPresent([String].self, forKey: .menuBar)
        server = try box.decodeIfPresent(ServerLink.self, forKey: .server)
        identityAgent = try box.decodeIfPresent(String.self, forKey: .identityAgent)
    }
}
struct Snapshot: Codable {
    var groups: [String: Group] = [:]
    var checked: [String: Date] = [:]
    var errors: [String: String] = [:]
    var catalog: [String: [String]] = [:]
    func group(_ key: String) -> Group { groups[key] ?? Group(id: key, accounts: []) }
    mutating func purge(_ id: String) {
        groups = groups.filter { $0.value.source != id }
        catalog[id] = nil
        checked[id] = nil
        errors[id] = nil
    }
}
enum Storage {
    static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "MagpieQuota", isDirectory: true)
    }
    static func rules() -> JSON {
        let path = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config"
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path + "/magpie-quota/config.json")) else {
            return [:]
        }
        return dictionary(try? JSONSerialization.jsonObject(with: d))
    }
    static func load<T: Decodable>(_ file: String) -> T? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(file + ".json")) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    static func save<T: Encodable>(_ item: T, _ file: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let to = dir.appendingPathComponent(file + ".json")
        try JSONEncoder().encode(item).write(to: to, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
    }
}
enum Keys {
  private static let lock = NSLock()
  private static var url: URL {
    let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
      ?? NSHomeDirectory() + "/.config"
    return URL(fileURLWithPath: base).appendingPathComponent("quotapace", isDirectory: true)
      .appendingPathComponent("secrets.json")
  }
  private static func read() -> [String: [String: String]] {
    guard let data = try? Data(contentsOf: url) else { return [:] }
    return (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
  }
  private static func write(_ store: [String: [String: String]]) -> Bool {
    let fm = FileManager.default
    let folder = url.deletingLastPathComponent()
    do {
      try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
      let data = try JSONEncoder().encode(store)
      try data.write(to: url, options: .atomic)
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      return true
    } catch { return false }
  }
  private static func legacyQuery(_ id: String, _ service: String) -> JSON {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service, kSecAttrAccount as String: id,
      kSecAttrSynchronizable as String: false,
    ]
  }
  private static func legacyGet(_ id: String, service: String) -> String? {
    var q = legacyQuery(id, service)
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }
  static func get(_ id: String, service: String = "fun.ssoo.MagpieQuota.gateway") -> String? {
    lock.lock()
    defer { lock.unlock() }
    var store = read()
    if let value = store[service]?[id], !value.isEmpty { return value }
    // Read legacy Keychain entries at most once, then keep the secret in the private file.
    if let value = legacyGet(id, service: service), !value.isEmpty {
      store[service, default: [:]][id] = value
      _ = write(store)
      return value
    }
    return nil
  }
  static func set(_ id: String, _ value: String, service: String = "fun.ssoo.MagpieQuota.gateway") -> Bool {
    lock.lock()
    defer { lock.unlock() }
    var store = read()
    if value.isEmpty {
      store[service]?.removeValue(forKey: id)
      if store[service]?.isEmpty == true { store.removeValue(forKey: service) }
      let removed = write(store)
      var q = legacyQuery(id, service)
      if SecItemDelete(q as CFDictionary) == errSecSuccess { q = [:] }
      return removed
    }
    store[service, default: [:]][id] = value
    return write(store)
  }
}
