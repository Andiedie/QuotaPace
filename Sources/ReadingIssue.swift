import Foundation

/// Actions and affected calculations are data, independent of the display language.
struct ReadingIssue: Codable {
  let code, message: String
  let affects: [String]
  let window: String?
  let actionRequired: Bool
  init(
    _ code: String, _ message: String, _ affects: [String], _ window: String? = nil,
    action: Bool = false
  ) {
    self.code = code
    self.message = message
    self.affects = affects
    self.window = window
    actionRequired = action
  }
  var json: JSON {
    var obj: JSON = [
      "code": code, "message": message, "affects": affects, "actionRequired": actionRequired,
    ]
    if let window { obj["window"] = window }
    return obj
  }
}

extension Account {
  func reading(_ period: String, _ w: Window, offline: Bool) -> (
    status: String, issues: [ReadingIssue]
  ) {
    if w.estimated {
      return (
        "estimated", [ReadingIssue("pending_reset", "重置后还没有新读数，暂按满额估算", ["usage", "pace"], period)]
      )
    }
    guard w.used != nil else {
      return (
        "missing",
        [
          ReadingIssue(
            "missing_usage", "暂未获取用量，请稍后再看", ["usage", "pace", "reset_forecast"], period)
        ]
      )
    }
    guard w.remaining != nil else {
      return (
        "partial",
        [
          ReadingIssue(
            "missing_cap", "无法读取额度上限，请检查 Magpie 账号设置", ["usage", "pace"], period, action: true)
        ]
      )
    }
    if w.reset != nil { return ("ok", []) }
    if w.used == 0 {
      return (offline || failed || measuredAt == nil ? "stale" : "unused", [])
    }
    return (
      "partial",
      [ReadingIssue("missing_reset_time", "未返回重置时间，暂时无法计算配速", ["pace", "reset_forecast"], period)]
    )
  }
  var readingIssues: [ReadingIssue] {
    if failed {
      return [
        ReadingIssue(
          "refresh_failed", windows.isEmpty ? "未能获取额度，请稍后再试" : "刷新失败，显示上次读数", ["freshness"])
      ]
    }
    if windows.isEmpty && excluded.isEmpty {
      return [ReadingIssue("missing_usage", "暂未获取额度，请稍后再看", ["usage", "pace"])]
    }
    if measuredAt == nil {
      return [ReadingIssue("unknown_read_time", "显示缓存数据，实际更新时间未知", ["freshness"])]
    }
    return []
  }
  func readLabel(_ now: Date) -> String {
    if failed {
      return measuredAt.map { "刷新失败，显示" + age($0, now: now) + "的读数" }
        ?? (windows.isEmpty ? "刷新失败，请稍后再试" : "刷新失败，显示缓存数据")
    }
    if measuredAt == nil { return "缓存数据，更新时间未知" }
    return age(read, now: now)
  }
}

extension Pool {
  var noRecovery: String {
    if rows.isEmpty || remaining == nil { return "缺少用量，暂时无法预测重置" }
    if remaining == 100 { return estimated ? "等待重置后的新读数" : "" }
    if rows.contains(where: { $0.reset == nil && $0.remaining != 100 }) { return "缺少重置时间，暂时无法预测" }
    return "未来 7 天内没有重置安排"
  }
  func issues(for key: String) -> [ReadingIssue] {
    guard !rows.isEmpty else { return [] }
    let label = key == "7d" ? "周额度" : (key == "month" ? "月额度" : "Fable")
    let absent = rows.filter { $0.used == nil }.count
    let needsPace = rows.contains { ($0.used ?? 0) != 0 || $0.reset != nil }
    let undated = rows.filter { $0.used != nil && $0.used != 0 && $0.reset == nil }.count
    var result = [ReadingIssue]()
    if absent > 0 {
      result.append(
        ReadingIssue(
          "missing_usage", "\(absent) 个账号未返回\(label)用量，暂时无法计算合计",
          ["usage", "pace", "reset_forecast"], key))
    } else if rows.contains(where: { $0.cap == nil }) {
      result.append(
        ReadingIssue(
          "missing_cap", "缺少\(label)上限，请检查 Magpie 账号设置", ["usage", "pace"], key, action: true))
    } else if remaining == nil
      || (expected == nil && needsPace && undated == 0 && rows.contains(where: { $0.weight == nil }))
    {
      result.append(
        ReadingIssue("missing_weight", "套餐倍率未知，无法合并\(label)或配速", ["usage", "pace"], key))
    }
    if undated > 0 {
      result.append(
        ReadingIssue(
          "missing_reset_time", "\(undated) 个账号缺少\(label)重置时间，无法计算配速，预测可能不完整",
          ["pace", "reset_forecast"], key))
    }
    if estimated {
      result.append(
        ReadingIssue("pending_reset", "\(label)重置后还没有新读数，已重置的账号暂按满额估算", ["usage", "pace"], key))
    }
    return result
  }
}

extension Group {
  var sourceUnavailable: Bool {
    status == "auth"
      || issues?.contains { ["source_unavailable", "pending"].contains($0.code) } == true
  }
  func weeklyIssues(_ now: Date, failed: Bool = false) -> [ReadingIssue] {
    if failed {
      return [
        ReadingIssue(
          "source_unavailable", accounts.isEmpty ? "暂时无法获取额度，请稍后再试" : "刷新失败，显示上次读数", ["freshness"])
      ]
    }
    if let issues { return issues }
    // Older servers had a single text field mixing the age threshold with collection failures.
    if issue?.contains("登录") == true {
      return [
        ReadingIssue(
          "login_required",
          family(provider) == "gemini" ? "Gemini 登录已失效，请在服务器上重新登录 agy" : "登录已失效，请在来源端重新登录",
          ["freshness"], action: true)
      ]
    }
    guard !accounts.isEmpty else {
      return [ReadingIssue("no_readings", "还没有额度读数，请检查来源是否已启用", ["usage"], action: true)]
    }
    let weekly = pool(now)
    var messages = [ReadingIssue]()
    let count = accounts.filter(\.failed).count
    if count > 0 {
      let detail = weekly.used == nil ? "请稍后再试" : "合计包含上次读数"
      messages.append(ReadingIssue("refresh_failed", "\(count) 个账号刷新失败，\(detail)", ["freshness"]))
    } else if accounts.contains(where: { $0.measuredAt == nil }) {
      messages.append(ReadingIssue("unknown_read_time", "部分读数来自缓存，实际更新时间未知", ["freshness"]))
    }
    return messages + weekly.issues(for: "7d")
  }
}
