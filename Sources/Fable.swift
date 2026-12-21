import Foundation

/// One account's Fable allowance after applying the shared weekly headroom.
struct FableState {
  let id: String
  let usedUnits, usableUnits, effectiveUnits: Double
  let fableReset, weeklyReset: Date?
  let expectedUsed: Double?
  let estimated: Bool
}

private func remainingUnits(_ capacity: Double, _ remaining: Double) -> Double {
  max(0, min(100, remaining)) * capacity / 100
}

func fableState(_ account: Account, now: Date, resetFable: Bool = false, resetWeekly: Bool = false) -> FableState? {
  guard let fableRaw = account.windows["fable/7d"], let weeklyRaw = account.windows["7d"] else { return nil }
  let fable = fableRaw.current(now)
  let weekly = weeklyRaw.current(now)
  guard let fc = fable.capacity, let wc = weekly.capacity,
    let fRemaining = fable.remaining, let wRemaining = weekly.remaining
  else { return nil }
  let usedUnits = resetFable ? 0 : fc * (100 - fRemaining) / 100
  let fUsable = remainingUnits(fc, resetFable ? 100 : fRemaining)
  let wUsable = remainingUnits(wc, resetWeekly ? 100 : wRemaining)
  let usable = min(fUsable, wUsable)
  let tick = fable.reset.map {
    min(100, max(0, 100 - $0.timeIntervalSince(now) * 100 / fable.duration))
  }
  return FableState(
    id: account.id, usedUnits: usedUnits, usableUnits: usable,
    effectiveUnits: usedUnits + usable, fableReset: fable.reset, weeklyReset: weekly.reset,
    expectedUsed: tick, estimated: fable.estimated || weekly.estimated)
}

extension Account {
  func fableProgress(_ now: Date) -> RawProgress? {
    guard let state = fableState(self, now: now) else { return nil }
    let effective = state.effectiveUnits
    let used = effective > 0 ? state.usedUnits * 100 / effective : 100
    let remaining = effective > 0 ? state.usableUnits * 100 / effective : 0
    return RawProgress(
      used: used, remaining: remaining,
      expectedUsed: state.expectedUsed,
      expectedRemaining: state.expectedUsed.map { 100 - $0 })
  }

  func fableColumnPool(_ now: Date) -> Pool? {
    guard let progress = fableProgress(now), let state = fableState(self, now: now) else { return nil }
    let row = Window(
      id: id, weight: 1, cap: 100, used: progress.used,
      reset: state.fableReset ?? state.weeklyReset, duration: week,
      estimated: state.estimated)
    return Pool(
      rows: [row], remaining: progress.remaining,
      expected: progress.expectedRemaining, events: [])
  }
}

extension Group {
  func fablePool(_ now: Date) -> Pool {
    let eligible = accounts.filter { !$0.excluded.contains("fable/7d") }
    let states = eligible.compactMap { fableState($0, now: now) }
    guard !eligible.isEmpty, states.count == eligible.count else {
      let rows = eligible.map {
        $0.windows["fable/7d"] ?? Window(id: $0.id, weight: nil, cap: nil, used: nil, reset: nil)
      }
      return Pool(rows: rows, remaining: nil, expected: nil, events: [])
    }
    func totals(_ input: [FableState]) -> (used: Double, usable: Double, effective: Double) {
      let used = input.reduce(0) { $0 + $1.usedUnits }
      let usable = input.reduce(0) { $0 + $1.usableUnits }
      return (used, usable, used + usable)
    }
    let (used, usable, effective) = totals(states)
    let remaining = effective > 0 ? usable * 100 / effective : 0
    let measured = states.filter { $0.effectiveUnits > 0 }
    var expected: Double?
    if effective > 0, !measured.isEmpty, measured.allSatisfy({ $0.expectedUsed != nil }) {
      expected = measured.reduce(0) { $0 + $1.expectedUsed! * $1.effectiveUnits } / effective
    }
    let expectedRemaining = expected.map { 100 - $0 }
    let times = Set(
      states.flatMap { [$0.fableReset, $0.weeklyReset].compactMap { $0 } }
        .filter { $0 > now && $0 <= now + week })
    var doneFable = Set<String>(), doneWeekly = Set<String>()
    var previousUsed: Double? = effective > 0 ? used * 100 / effective : nil
    var previousUsable = usable
    var events = [Recovery]()
    for t in times.sorted() {
      for state in states {
        if state.fableReset == t { doneFable.insert(state.id) }
        if state.weeklyReset == t { doneWeekly.insert(state.id) }
      }
      let updated = eligible.compactMap {
        fableState($0, now: now, resetFable: doneFable.contains($0.id),
                   resetWeekly: doneWeekly.contains($0.id))
      }
      guard updated.count == eligible.count else { continue }
      let (nextUsedUnits, nextUsable, nextEffective) = totals(updated)
      let nextUsed = nextEffective > 0 ? nextUsedUnits * 100 / nextEffective : nil
      let gain = previousUsed.flatMap { before in nextUsed.map { before - $0 } }
      if nextUsable > previousUsable + 1e-9, let gain, gain > 0 {
        let ids = states.filter { $0.fableReset == t || $0.weeklyReset == t }.map(\.id)
        events.append(Recovery(at: t, ids: ids, gain: gain))
      }
      previousUsable = nextUsable
      previousUsed = nextUsed
    }
    let rows = states.map { state -> Window in
      let effectiveUnits = state.effectiveUnits
      let usedPct = effectiveUnits > 0 ? state.usedUnits * 100 / effectiveUnits : 100
      return Window(
        id: state.id, weight: 1, cap: 100, used: usedPct,
        reset: state.fableReset ?? state.weeklyReset, duration: week,
        estimated: state.estimated)
    }
    return Pool(
      rows: rows, remaining: remaining, expected: expectedRemaining, events: events)
  }
}
