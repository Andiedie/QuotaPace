import Foundation

let week: TimeInterval = 7 * 24 * 3600
let month: TimeInterval = 30 * 24 * 3600
func percent(_ value: Double?, precise: Bool = false) -> String {
  guard let value, value.isFinite else { return "—" }
  if value > 1e-9 && value < (precise ? 0.1 : 1) { return precise ? "<0.1%" : "<1%" }
  return String(format: precise && abs(value.rounded() - value) > 0.05 ? "%.1f%%" : "%.0f%%", value)
}
struct Window: Codable, Equatable {
  var id: String
  var weight: Double?
  var cap: Double?
  var used: Double?
  var reset: Date?
  var since: Date? = nil
  var duration: TimeInterval = week
  var estimated = false
  var capacity: Double? {
    guard let cap, let weight, cap > 0, weight > 0 else { return nil }
    return weight * cap / 100
  }
  var remaining: Double? {
    guard let cap, cap > 0, let used, used >= 0 else { return nil }
    return max(0, cap - used) * 100 / cap
  }
  func current(_ now: Date) -> Window {
    var w = self
    if let past = since ?? reset, past <= now, duration > 0 {
      w.estimated = true
      w.used = 0
      if (reset ?? past) <= now {
        w.reset = past + (floor(now.timeIntervalSince(past) / duration) + 1) * duration
      }
    }
    return w
  }
}
/// Full-window quota display for one account row. Unlike a provider Pool, this ignores a cap
/// adjustment so the percentage matches the full-allowance fill and marker.
struct RawProgress {
  let used, remaining, expectedUsed, expectedRemaining: Double?
  var surplus: Int? { paceDifference(remaining, expectedRemaining) }
  func value(_ mode: Perspective) -> Double? { mode == .used ? used : remaining }
  func expected(_ mode: Perspective) -> Double? { mode == .used ? expectedUsed : expectedRemaining }
  func pace(_ mode: Perspective) -> String {
    mode == .used ? paceText(expectedRemaining, remaining) : paceText(remaining, expectedRemaining)
  }
}
extension Pool {
  var rawProgress: RawProgress? {
    guard rows.count == 1, let row = rows.first, let cap = row.cap, cap > 0 else { return nil }
    let scale = min(100, cap)
    let used = row.used.flatMap { $0.isFinite && $0 >= 0 ? min(100, $0) : nil }
    let remaining = used.map { max(0, 100 - $0) }
    let expectedUsed = tick.flatMap {
      $0.isFinite ? min(100, max(0, $0)) * scale / 100 : nil
    }
    return RawProgress(
      used: used, remaining: remaining, expectedUsed: expectedUsed,
      expectedRemaining: expectedUsed.map { max(0, 100 - $0) })
  }
}
struct Recovery {
  let at: Date, ids: [String], gain: Double?
}
struct Pool {
  let rows: [Window]
  let remaining, expected: Double?
  let events: [Recovery]
  var estimated: Bool { rows.contains { $0.estimated } }
  var used: Double? { remaining.map { 100 - $0 } }
  var tick: Double? { expected.map { 100 - $0 } }
  var pace: String { paceText(remaining, expected) }
  init(rows: [Window], remaining: Double?, expected: Double?, events: [Recovery]) {
    self.rows = rows
    self.remaining = remaining
    self.expected = expected
    self.events = events
  }
  init(_ input: [Window], now: Date) {
    let items = input.map { $0.current(now) }
    rows = items
    let capacities = items.compactMap(\.capacity)
    let total = capacities.reduce(0, +)
    func average(_ values: [Double]) -> Double? {
      guard values.count == items.count, let first = values.first else { return nil }
      if values.allSatisfy({ $0 == first }) { return first }
      guard capacities.count == items.count, total > 0 else { return nil }
      return zip(values, capacities).reduce(0) { $0 + $1.0 * $1.1 } / total
    }
    let current = average(items.compactMap(\.remaining))
    remaining = current
    expected = average(
      items.compactMap { w in
        w.reset.map { min(100, max(0, 100 * $0.timeIntervalSince(now) / w.duration)) }
      })
    let entries = items.filter {
      ($0.remaining ?? 100) < 100 && ($0.reset ?? .distantFuture) <= now + week
        && ($0.reset ?? .distantPast) > now
    }
    let groups = Dictionary(grouping: entries, by: { $0.reset! })
    events = groups.keys.sorted().map { t in
      let group = groups[t] ?? []
      var gain: Double?
      if capacities.count == items.count, total > 0 {
        gain = group.reduce(0) { $0 + ($1.capacity ?? 0) * (100 - ($1.remaining ?? 100)) } / total
      } else if items.count == 1 {
        gain = current.map { 100 - $0 }
      }
      return Recovery(at: t, ids: group.map(\.id), gain: gain)
    }
  }
}
