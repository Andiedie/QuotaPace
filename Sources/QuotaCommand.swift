import Foundation

struct QuotaCommand {
  static let help = """
    QuotaPace · 只读查询，沿用 Mac 应用的连接与显示设置

    quotapace                         查看周额度、配速和下次重置
    quotapace claude|codex|gemini|opencode-go 查看账号、权益和七天预测
    quotapace codex 代号或邮箱        单个账号的全部窗口
    quotapace calendar               通用周额度的七天重置日历
    quotapace --all                  查看全部详情和日历

    --json            输出 JSON，百分比和百分点均为数字
    --used            本次显示已用
    --remaining       本次显示剩余
    --hide-email      隐藏邮箱和稳定账号标识
    --no-color        关闭颜色
    --help            查看帮助
    --version         查看版本
    """

  struct Failure: Error {
    let code: Int32
    let message: String
    init(_ code: Int32, _ message: String) {
      self.code = code
      self.message = message
    }
    static let usage = Failure(2, "参数无效，请用 quotapace --help 查看用法。")
  }

  var provider: String?
  var selector: String?
  var calendar = false, all = false, json = false, hidden = false, noColor = false
  var perspective: Perspective?

  init(_ args: [String]) throws {
    var positional = [String]()
    for arg in args {
      switch arg {
      case "--json": json = true
      case "--all": all = true
      case "--hide-email": hidden = true
      case "--no-color": noColor = true
      case "--used" where perspective != .remaining: perspective = .used
      case "--remaining" where perspective != .used: perspective = .remaining
      default:
        guard !arg.hasPrefix("-"), !arg.isEmpty else { throw Failure.usage }
        positional.append(arg)
      }
    }
    guard let first = positional.first?.lowercased() else { return }
    guard !all, positional.count <= 2 else { throw Failure.usage }
    if first == "calendar", positional.count == 1 {
      calendar = true
      return
    }
    guard ["claude", "codex", "gemini", "opencode-go"].contains(first) else { throw Failure.usage }
    provider = first
    selector = positional.dropFirst().first?.lowercased()
  }

  static func main(_ args: [String]) async -> Int32 {
    if args == ["--help"] || args == ["-h"] {
      print(help)
      return 0
    }
    if args == ["--version"] {
      let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      print("QuotaPace " + (version ?? "dev"))
      return 0
    }
    do {
      let query = try QuotaCommand(args)
      print(try await query.execute())
      return 0
    } catch {
      let failure = error as? Failure ?? Failure(4, "无法读取额度，请检查 Mac 应用中的连接。")
      FileHandle.standardError.write(Data(("quotapace: " + failure.message + "\n").utf8))
      return failure.code
    }
  }

  func execute(
    preferences: () -> Preferences? = { Storage.load("preferences") },
    local: () -> Snapshot? = { Storage.load("snapshot") },
    client: ServerClient = ServerClient(), keys: ServerKeys = .keychain,
    clock: () -> Date = Date.init, width: Int = QuotaTerminal.columns,
    colors: Bool = QuotaTerminal.colorEnabled
  ) async throws -> String {
    guard let prefs = preferences() else { throw Failure(3, "无法读取 Mac 应用的现有设置。") }
    let snapshot: Snapshot
    if let link = prefs.server {
      guard link.scopes.contains("detail") else { throw Failure(3, "当前授权没有 Mac 额度明细权限。") }
      guard let token = keys.load(link.keyID) else { throw Failure(3, "无法读取 Mac 应用的钥匙串授权。") }
      do {
        snapshot = try await client.read(link, token: token)
      } catch let error as AccessError {
        throw Failure(3, error.localizedDescription)
      } catch let error as ReadError {
        throw Failure(4, error.text)
      }
      guard preferences()?.server == link else { throw Failure(3, "查询期间连接已变更，请重新查询。") }
    } else {
      // Local mode has only the app's saved snapshot. Never invoke Gateway.collect here.
      guard let saved = local() else { throw Failure(4, "尚无本地快照，请先在 Mac 应用中同步。") }
      snapshot = saved
    }
    let report = try QuotaReport(query: self, prefs: prefs, snapshot: snapshot, now: clock())
    if !json {
      return QuotaTerminal(report: report, width: width, colors: colors && !noColor).render()
    }
    let data = try JSONSerialization.data(
      withJSONObject: report.document(), options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
  }
}
