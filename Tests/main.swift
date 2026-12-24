import AppKit
import Foundation

var tests = 0
func check(_ value: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
  if !value() {
    print("FAIL line \(line): \(message)")
    exit(1)
  }
  tests += 1
}
check(paceText(72, 8) == "+64%", "user example, positive when more remains")
check(paceText(58, 58.35) == "+0%", "signed zero after rounding")
check(paceText(28, 42.48) == "-14%", "negative if ahead of allowance")
check(paceText(17, nil) == "—", "missing expected is unknown")
let now = Date(timeIntervalSince1970: 1_800_000_000)
let h: Double = 3600
let a = Window(id: "a", weight: 5, cap: 80, used: 48, reset: now + 84 * h)
let b = Window(id: "b", weight: 1, cap: 100, used: 20, reset: now + 42 * h)
let weighted = Pool([a, b], now: now)
check(
  percent(weighted.remaining) == "48%" && weighted.pace == "+3%",
  "weighted capacity and independent times")
check(weighted.events.map { percent($0.gain) } == ["4%", "48%"], "recoveries in time order")
var unmeasured = a
unmeasured.used = nil
let partialPool = Pool([unmeasured, b], now: now)
check(
  partialPool.remaining == nil && partialPool.events.first?.gain == weighted.events.first?.gain,
  "the signed change does not depend on a projected balance")
var stale = b
stale.reset = now - h
let renewed = Pool([stale], now: now)
check(
  renewed.estimated && percent(renewed.remaining) == "100%" && renewed.events.isEmpty,
  "overdue reset temporarily at cap")
var missing = a
missing.reset = nil
check(Pool([missing], now: now).pace == "—", "missing time does not invent marker")
missing.weight = nil
check(percent(Pool([missing], now: now).remaining) == "40%", "single account ratio is sufficient")
check(Pool([missing, b], now: now).remaining == nil, "incomparable plans")
var capped = Window(id: "capped", weight: 1, cap: 60, used: 30, reset: now + week / 2)
let cappedPool = Pool([capped], now: now)
check(percent(cappedPool.remaining) == "50%", "provider pool keeps effective cap")
let fullProgress = cappedPool.rawProgress
check(
  percent(fullProgress?.value(.used)) == "30%"
    && percent(fullProgress?.value(.remaining)) == "70%"
    && percent(fullProgress?.expected(.used)) == "30%"
    && percent(fullProgress?.expected(.remaining)) == "70%"
    && fullProgress?.pace(.used) == "+0%" && fullProgress?.surplus == 0,
  "account row displays full-window progress")
check(percent(0.1) == "<1%" && percent(0) == "0%", "avoid false exhaustion")
let example: JSON = [
  "provider": "demo/codex", "plan": "pro", "user": "A@example.org", "balance": "8.32 credits",
  "resets": [
    "count": 3,
    "each": [
      ["id": "a", "until": "2030-12-24T00:00:00Z"], ["id": "b", "until": "2020-12-12T03:00:00Z"],
      ["id": "c"],
    ],
  ],
  "windows": [
    [
      "name": "7 days", "used": 30, "credits": true,
      "resetsAt": "2030-01-01T18:22:33.123456789+01:00",
    ]
  ],
]
let sample = Account.parse(
  example, source: "demo", meta: ["enabled": true, "windows": ["7 days": 80]], rules: [:])!
check(sample.plan == "pro-200" && sample.windows["7d"]?.weight == 20, "codex native plan")
check(
  sample.windows["7d"]?.remaining == 62.5 && sample.windows["7d"]?.reset != nil,
  "window cap and high precision time")
check(
  sample.credits == Decimal(string: "8.32") && sample.tickets(now).count == 2,
  "credit string, expired reset excluded")
check(
  Account.parse(example, source: "demo", meta: ["enabled": false], rules: [:]) == nil,
  "paused account")
check(
  Account.parse(example, source: "local", meta: nil, rules: [:])?.windows["7d"]?.cap == nil,
  "no fabricated cap")
let redact = String(data: try JSONEncoder().encode(sample), encoding: .utf8)!
check(
  !redact.contains("example.org") && !redact.contains("\"id\":\"a\""),
  "no personal data or reset identifier in persisted cache")
let group = Group(id: "local|codex", accounts: [sample])
check(group.wallet(now).credits == Decimal(string: "8.32"), "decimal balance of accounts")
var accounts = example
accounts.removeValue(forKey: "balance")
accounts.removeValue(forKey: "resets")
let partial = Account.parse(accounts, source: "local", meta: [:], rules: [:])!
check(partial.credits == nil && partial.quantity == nil, "keep absent fields in the wire format")
let localOnly = Preferences.initial(rules: [:])
check(
  localOnly.order == ["local|codex", "local|claude", "local|agy-cli"],
  "fresh install only uses loopback")
let multiple = Preferences.initial(rules: ["remotes": ["first": "studio", "last": "lab"]])
check(
  multiple.order == ["first|codex", "first|claude", "local|agy-cli"],
  "select remote by sorted prefix, independent of SSH alias")
var prefs = Preferences.initial(rules: ["remotes": ["demo": "demo-host"]])
check(prefs.sources.map(\.name) == ["本机", "demo-host"], "remote prefix import")
check(prefs.order == ["demo|codex", "demo|claude", "local|agy-cli"], "default order")
prefs.select("local|grok", true)
prefs.select("local|grok", true)
check(prefs.visible.count == 3 && prefs.order.count == 4, "first three, no duplicates")
prefs.move("local|grok", -1)
check(prefs.visible.last == "local|grok", "fourth item into tray")
var menuPrefs = Preferences(
    sources: [Source(id: "local", name: "本机")],
    order: ["local|claude", "local|codex", "local|agy-cli", "local|opencode-go"])
check(
    menuPrefs.visible == ["local|claude", "local|codex", "local|agy-cli"]
        && menuPrefs.menuBar == nil,
    "legacy menu bar shows the first three enabled providers")
menuPrefs.setMenuBar("local|codex", false)
menuPrefs.setMenuBar("local|opencode-go", true)
check(
    menuPrefs.visible == ["local|claude", "local|agy-cli", "local|opencode-go"],
    "menu bar chooses which providers and keeps display order")
menuPrefs.setMenuBar("local|codex", true)
check(menuPrefs.visible.count == 3 && !menuPrefs.visible.contains("local|codex"), "menu bar limits to three")
let menuRoundtrip = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(menuPrefs))
check(menuRoundtrip.menuBar == menuPrefs.menuBar && menuRoundtrip.visible == menuPrefs.visible, "menu bar selection persists")
menuPrefs.select("local|opencode-go", false)
check(!menuPrefs.visible.contains("local|opencode-go"), "deselecting a provider removes its menu bar row")
check(prefs.perspective == .used, "fresh overview starts with usage")
prefs.perspective = .remaining
let src = prefs.sources[1]
check(src.accepts("demo/codex") && !src.accepts("codex"), "source isolation")
check(
  Source.validate("http://host.example:3300") == nil
    && Source.validate("https://test.example/v1") == "https://test.example",
  "trusted network transport")
check(Source.validate("https://me:***@test.example") == nil, "no credentials persisted as URL")
let roundtrip = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
check(roundtrip.order == prefs.order, "selection persists")
let target = Scope.account("demo|codex", sample.id)
let remote = Source(id: "demo", name: "demo-host", prefix: "demo", owner: "demo-host")
let request = try Gateway.request(remote, provider: "codex", user: "test+alias@example.org #1")
let params = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
check(
  request.httpMethod == "POST" && params.first { $0.name == "provider" }?.value == "demo/codex"
    && request.url!.absoluteString.contains("%2B"), "scoped refresh with full identity")
check(tryGatewayRoute(remote) == "/v1/magpie/quotas/cards", "kept path")
func tryGatewayRoute(_ s: Source) -> String? { try? Gateway.request(s).url?.path }
check(
  target.matches(group.id, sample.id) == false && target.matches("demo|codex", sample.id),
  "isolate account source")
check(
  Scope.all.matches("x|y", "test") && !Scope.provider(group.id).matches("remote|codex", sample.id),
  "refresh scope")
let testData = Gateway.assemble(
  [example, example], remote,
  metadata: ["codex": [identity("codex", "A@example.org"): ["enabled": true]]],
  rules: [:])
check(testData["demo|codex"]?.accounts.count == 1, "dedup identical cards")
var uiSample = sample
uiSample.windows["7d"] = Window(
  id: sample.id, weight: 20, cap: 100, used: 28, reset: now + week * 0.08)
let shown = Group(id: "demo|codex", accounts: [uiSample])
let uiSnap = Snapshot(groups: [shown.id: shown])
let tray = Tray(prefs: prefs, data: uiSnap, now: now)
check(
  tray.lines.count == 3 && tray.lines[0].text == "72%" && tray.lines[0].pace == "+64%",
  "tray has percent and signed accessible reading")
check(tray.lines[0].fill == 28 && tray.lines[0].marker == 92, "time and consumption distinct")
check(
  tray.signature == Tray(prefs: prefs, data: uiSnap, now: now + 0.1).signature,
  "no pixel change no redraw")
check(
  !tray.image().isTemplate && tray.image().size.height <= 22,
  "native menu retains custom pace colors")
check(tray.tooltip.contains("+64%") && !tray.tooltip.contains("百分点"), "only signed pace")
let _ = NSApplication.shared
var commands = [Action]()
let panel = QuotaPanel { commands.append($0) }
panel.display(prefs, uiSnap, expanded: [], working: nil, message: nil, now: now)
func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
func labelText() -> [String] { views(panel.view).compactMap { ($0 as? NSTextField)?.stringValue } }
func hasModeControl(_ root: NSView) -> Bool {
  views(root).contains { $0 is NSSegmentedControl || ($0 as? Choice)?.toolTip == "额度视角" }
}
check(
  !hasModeControl(panel.view) && labelText().contains("剩余"),
  "overview labels the value without a mode picker")
check(labelText().contains("+64%") && labelText().contains("72%"), "actual home labels")
check(!labelText().joined().contains("百分点"), "no verbose labels")
check(
  views(panel.view).compactMap { $0 as? NSButton }.contains { $0.title == "全部刷新" }, "all refresh")
func checkEye(_ panel: QuotaPanel, hidden: Bool) -> TapButton {
  let title = hidden ? "显示邮箱" : "隐藏邮箱"
  let header = panel.view.subviews.compactMap { $0 as? TapButton }
  let eyes = header.filter { $0.toolTip == title && $0.accessibilityLabel() == title }
  check(eyes.count == 1, "one accessible email action in the fixed header: \(title)")
  let eye = eyes[0]
  let refresh = header.first { ["全部刷新", "同步读数"].contains($0.title) }!
  check(
    eye.isEnabled && eye.frame.size == refresh.frame.size && eye.frame.midY == refresh.frame.midY
      && eye.frame.maxX < refresh.frame.minX, "email action has its own target beside refresh")
  let symbol = NSImage(
    systemSymbolName: hidden ? "eye.slash" : "eye", accessibilityDescription: nil)?
    .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
  check(
    eye.imagePosition == .imageOnly && eye.image != nil
      && eye.image?.tiffRepresentation == symbol?.tiffRepresentation,
    "eye depicts the current email visibility")
  return eye
}
checkEye(panel, hidden: false).performClick(nil)
check(commands == [.toggleEmails], "email visibility is actionable before opening details")
panel.display(prefs, uiSnap, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
check(labelText().contains("未来 7 天自然重置") && labelText().contains(uiSample.alias), "account details")
check(
  labelText().contains("重置卡") && labelText().filter { $0 == "Pro 200 · 20×" }.count == 1,
  "card dates follow a single list of accounts")
check(
  labelText().contains("8.32 Credits") && labelText().contains(where: { $0.contains("到期") }),
  "credit and ticket dates")
var newPrefs = prefs
let editor = SettingsWindow(prefs: prefs, snapshot: uiSnap, apply: { newPrefs = $0 }, discover: {})
let tabButtons = views(editor.window!.contentView!).compactMap { $0 as? NSButton }
check(tabButtons.contains { $0.title == "显示额度百分比" }, "display preferences")
tabButtons.first { $0.title == "显示额度百分比" }!.performClick(nil)
check(!newPrefs.numbers, "changing setting updates model")
editor.render(1)
check(
  views(editor.window!.contentView!).compactMap { $0 as? NSButton }.contains {
    $0.title == "添加来源…"
  },
  "source chooser")
editor.render(2)
let refreshLabels = views(editor.window!.contentView!).compactMap {
  ($0 as? NSTextField)?.stringValue
}
check(
  refreshLabels.contains("账号状态超过") && refreshLabels.contains("分钟时刷新")
    && !views(editor.window!.contentView!).contains { $0 is Toggle || $0 is Choice },
  "one local refresh rule")
var justCached = uiSnap
justCached.groups[shown.id]?.accounts[0].read = Date()
justCached.groups[shown.id]?.accounts[0].cached = true
editor.update(newPrefs, justCached, busy: false)
let cacheLabels = views(editor.window!.contentView!).compactMap {
  ($0 as? NSTextField)?.stringValue
}
check(
  cacheLabels.contains("最近读数") && cacheLabels.contains("缺少实测时间") && !cacheLabels.contains("刚刚"),
  "automatic refresh ignores a recent cache timestamp even while editing")
editor.update(newPrefs, uiSnap, busy: false)
editor.render(0)
func controls(_ editor: SettingsWindow) -> [NSButton] {
  views(editor.window!.contentView!).compactMap { $0 as? NSButton }
}
controls(editor).first { $0.toolTip == "上移 Claude · demo-host" }?.performClick(nil)
check(newPrefs.order.first == "demo|claude", "move real provider up")
let menuBarChecks = controls(editor).compactMap { $0 as? Toggle }.filter { $0.title == "菜单栏" }
check(menuBarChecks.count == 4, "each local provider has a menu bar checkbox")
menuBarChecks.first { $0.toolTip?.contains("Codex") == true }!.performClick(nil)
check(newPrefs.visible == ["demo|claude", "local|grok"], "local menu bar selection drops one row")
let freedSlot = controls(editor).compactMap { $0 as? Toggle }.first {
    $0.title == "菜单栏" && $0.toolTip?.contains("Gemini") == true
}
check(freedSlot?.isEnabled == true && freedSlot?.state == .off, "free menu bar slot enables another row")
freedSlot?.performClick(nil)
check(newPrefs.visible == ["demo|claude", "local|grok", "local|agy-cli"], "local menu bar fills a freed slot")
var alternatePrefs = prefs
let alternate = SettingsWindow(
  prefs: prefs, snapshot: Snapshot(catalog: ["local": ["agy-cli", "devin"]]),
  apply: { alternatePrefs = $0 },
  discover: {})
alternate.render(1)
controls(alternate).first { $0.title == "Devin" }?.performClick(nil)
check(
  alternatePrefs.selected.contains("local|devin")
    && !alternatePrefs.visible.contains("local|devin"),
  "choose provider from catalog")
alternate.render(2)
var queue = RefreshQueue()
queue.enqueue(.sync)
queue.enqueue(target)
queue.enqueue(.provider(shown.id))
queue.enqueue(.provider(shown.id))
check(
  queue.take() == .provider(shown.id) && queue.take() == .sync && queue.take() == nil,
  "manual before sync, merge contained requests")
queue.enqueue(.provider(shown.id))
queue.enqueue(.all)
queue.enqueue(target)
check(queue.take() == .all && queue.take() == nil, "merge all")
let changeTime = tray.nextChange(after: now)
check(
  changeTime != nil && changeTime! > now + 60 && changeTime! < now + 6000,
  "schedule next visible physical pixel"
)
check(
  Tray(prefs: prefs, data: uiSnap, now: changeTime! + 0.1).signature != tray.signature,
  "scheduled tick actually visible")
var empty = prefs
empty.order = []
check(
  Tray(prefs: empty, data: uiSnap, now: now).nextChange(after: now) == nil, "no slot, no wakeup")
var clean = uiSnap
clean.purge("demo")
check(clean.groups.isEmpty, "forget deleted source")
check(RefreshQueue.retryMinutes(1) == 1 && RefreshQueue.retryMinutes(8) == 15, "bounded backoff")
MainActor.assumeIsolated {
  let dashboard = Dashboard(prefs: prefs, snapshot: uiSnap, persistent: false)
  dashboard.paint(at: now)
  let firstPaint = dashboard.paintCount
  dashboard.paint(at: now + 0.1)
  check(dashboard.paintCount == firstPaint && firstPaint == 1, "no redraw on unchanged tray")
  check(
    dashboard.item.button?.image?.isTemplate == false,
    "status button must not flatten the pace colors")
  var changed = prefs
  changed.order.removeAll()
  dashboard.configure(changed)
  check(dashboard.nextSync == nil, "no polling when nothing is selected")
  changed = prefs
  dashboard.configure(changed)
  check(
    (dashboard.nextSync?.timeIntervalSinceNow ?? 0) > 0, "internal polling resumes with a source")
  let scheduled = dashboard.nextSync
  changed.staleMinutes = 45
  dashboard.configure(changed)
  check(
    dashboard.nextSync == scheduled && dashboard.working == nil,
    "threshold edit leaves next sync in place")
  let parent = Disclosure.provider(shown.id)
  let child = Disclosure.account(shown.id, uiSample.id)
  dashboard.handle(.toggle(parent))
  dashboard.handle(.toggle(child))
  check(dashboard.expanded == [parent, child], "account expands below provider")
  dashboard.handle(.toggle(.provider("demo|claude")))
  dashboard.handle(.toggle(parent))
  check(
    dashboard.expanded == [.provider("demo|claude")], "closing Codex clears only its own children")
  dashboard.handle(.toggle(.provider("demo|claude")))
  check(dashboard.expanded.isEmpty, "toggle again folds section")
  let connected = QuotaPanel { dashboard.handle($0) }
  connected.display(dashboard.prefs, uiSnap, expanded: [], working: nil, message: nil, now: now)
  let device = SettingsWindow(
    prefs: dashboard.prefs, snapshot: uiSnap,
    apply: { dashboard.configure($0) }, discover: {})
  let mode = controls(device).compactMap { $0 as? Choice }.first { $0.toolTip == "额度视角" }!
  mode.selectItem(withTitle: "已用")
  NSApp.sendAction(mode.action!, to: mode.target, from: mode)
  check(dashboard.prefs.perspective == .used, "only settings change the perspective")
  device.close()
  views(connected.view).compactMap { $0 as? TapButton }.first { $0.title == "重置日历" }?.performClick(
    nil)
  connected.display(
    dashboard.prefs, uiSnap, expanded: dashboard.expanded, working: nil, message: nil, now: now)
  check(!hasModeControl(connected.view), "calendar has no perspective switch")
  let calendar = views(connected.view).compactMap { ($0 as? NSTextField)?.stringValue }
  check(
    calendar.contains("七天重置预测") && calendar.contains("-28%") && calendar.contains("QuotaPace")
      && !calendar.contains { $0.contains("→") || $0 == "0%" || $0 == "28%" },
    "calendar shows only signed recovery in used view")
  var edited = prefs
  edited.remove("demo")
  dashboard.configure(edited)
  check(dashboard.data.groups.isEmpty, "deleted provider absent from dashboard")
  dashboard.shutdown()
}
panel.display(prefs, uiSnap, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
let header = views(panel.view).compactMap { $0 as? NSTextField }.first {
  $0.stringValue == "Codex"
}!
check(header.frame.width >= header.cell!.cellSize.width, "provider heading does not truncate")
let mounted = NSWindow(
  contentRect: panel.view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
mounted.contentView = panel.view
panel.view.layoutSubtreeIfNeeded()
let scroll = views(panel.view).compactMap { $0 as? NSScrollView }.first!
scroll.scrollerStyle = .legacy
check(scroll.scrollerStyle == .overlay, "overlay after AppKit input preference change")
check(percent(0.2) == "<1%" && percent(0) == "0%", "distinguish exhausted and tiny")

MainActor.assumeIsolated {
  let d = Dashboard(prefs: prefs, snapshot: uiSnap, persistent: false)
  d.paint(at: now)
  check(
    d.item.length == 128 && d.item.button?.image?.size.width == 128,
    "fixed status item includes system padding")
  var compact = prefs
  compact.numbers = false
  d.configure(compact)
  check(
    d.item.length == 104 && d.item.button?.image?.size.width == 104,
    "compact status item includes system padding")
  d.shutdown()
}
panel.display(prefs, uiSnap, expanded: [], working: nil, message: nil, now: now)
func tapTestButton(_ hint: String) {
  views(panel.view).compactMap { $0 as? TapButton }.first { $0.toolTip == hint }?.performClick(nil)
}
tapTestButton("刷新所有已选供应商")
check(commands.last == .refresh(.all), "click refresh all")
tapTestButton("刷新 demo-host · Codex")
check(commands.last == .refresh(.provider(shown.id)), "click refresh provider")
panel.display(prefs, uiSnap, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
tapTestButton("刷新 " + uiSample.alias)
check(commands.last == .refresh(.account(shown.id, uiSample.id)), "click refresh account")
panel.display(
  prefs, uiSnap, expanded: [.provider(shown.id)], working: .provider(shown.id), message: nil,
  now: now)
check(
  views(panel.view).compactMap { $0 as? TapButton }.first { $0.toolTip == "刷新 " + uiSample.alias }?
    .isEnabled
    == false, "account refresh disabled while provider refreshes")

var eligible = example
eligible["plan"] = "ChatGPT Pro$200"
check(
  Account.parse(eligible, source: "demo", meta: [:], rules: [:])?.windows["7d"]?.weight == 20,
  "normalize alternate Codex tier names")
// A plan identifies a subscription. A rate is relative to that provider's baseline, before caps.
func planCard(_ provider: String, _ raw: String, _ rules: JSON = [:], meta: JSON = [:]) -> Account {
  var window: JSON = ["name": "7 days", "used": 30]
  if family(provider) == "gemini" { window["pool"] = "Gemini" }
  let card: JSON = [
    "provider": provider, "user": "plan@example.org", "plan": raw, "windows": [window],
  ]
  return Account.parse(card, source: "demo", meta: meta, rules: rules)!
}
for (raw, value) in [
  ("plus", "Plus · 1×"), ("team", "Team · 1×"), ("prolite", "Pro 100 · 10×"),
  ("pro", "Pro 200 · 20×"), ("promax", "Pro 500 · 50×"),
] {
  check(
    planCard("codex", raw, meta: ["all": 60]).planSummary("codex") == value,
    "plan multiplier is independent of account cap")
}
check(
  planCard("codex", "ChatGPT Team").planSummary("codex") == "Team · 1×",
  "ChatGPT Team shares the Plus rate")
let premium = planCard("claude", "Team Premium Seat")
let seatRules: JSON = ["accounts": [premium.id: ["plan": "max", "weights": ["7d": 17]] as JSON]]
check(
  planCard("claude", "Team Premium Seat", seatRules).planSummary("claude")
    == "Team Premium · 6.25×",
  "Magpie tier takes precedence over retired CLI account overrides")
check(
  premium.windows["7d"]?.weight == 6.25 && premium.rateLabel("claude", window: "7d") == "6.25×",
  "Team Premium total and detail share the weekly rate")
var tenRate = uiSample
tenRate.windows["7d"] = Window(id: tenRate.id, weight: 10, cap: 100, used: 20, reset: now + week)
let rateGroup = Group(id: shown.id, accounts: [uiSample, tenRate])
check(rateGroup.totalRateLabel == "30×", "provider total sums every account weekly rate")
var missingRate = tenRate
missingRate.windows["7d"]?.weight = nil
check(
  Group(id: shown.id, accounts: [uiSample, missingRate]).totalRateLabel == nil
    && Group(id: shown.id, accounts: []).totalRateLabel == nil,
  "unknown or absent account rates omit the provider total")
panel.display(
  prefs, Snapshot(groups: [rateGroup.id: rateGroup]), expanded: [], working: nil, message: nil, now: now)
check(
  labelText().contains { $0.contains("2 个账号") && $0.contains("合计 30×") },
  "provider header shows account count and total weekly rate")
panel.display(
  prefs, Snapshot(groups: [shown.id: shown]), expanded: [], working: nil, message: nil, now: now)
check(
  multiplier("claude", "team-premium", "fable/7d") == nil,
  "a weekly rate never implies a Fable rate")
check(
  planCard("agy-cli", "Google AI Pro").planSummary("agy-cli") == "Google AI Pro · 1×",
  "exact Google baseline")
check(
  planCard("agy-cli", "Google AI Ultra 20x").planSummary("agy-cli") == "Google AI Ultra · 20×",
  "no duplicate suffix")
let googleUltra = planCard("agy-cli", "Google AI Ultra")
check(
  googleUltra.planSummary("agy-cli") == "Google AI Ultra · 20×",
  "unqualified Google AI Ultra defaults to 20x")
check(
  googleUltra.windows["7d"]?.weight == 20
    && googleUltra.rateLabel("agy-cli", window: "7d") == "20×",
  "Google AI Ultra uses the same multiplier for display and the pool")
check(
  planCard("agy-cli", "Google AI Ultra 5×").planSummary("agy-cli") == "Google AI Ultra · 5×",
  "an explicit lower tier takes priority")
check(
  planCard("agy-cli", "Google AI Ultra 30x").windows["7d"]?.weight == nil,
  "unrecognized Ultra variants do not fall back to the generic rate")
let optOut: JSON = ["accounts": [googleUltra.id: ["weights": ["gemini/7d": NSNull()]]]]
check(
  planCard("agy-cli", "Google AI Ultra", optOut).planSummary("agy-cli") == "Google AI Ultra · 20×",
  "a legacy per-account multiplier cannot hide the measured tier")
let customUltra: JSON = ["weights": ["gemini": ["ultra": ["gemini/7d": 5]]]]
check(
  planCard("agy-cli", "Google AI Ultra", customUltra).windows["7d"]?.weight == 5,
  "a custom Ultra rate still overrides the default")
check(
  planCard("agy-cli", "Google AI Ultra", meta: ["all": 50]).windows["7d"]?.capacity == 10,
  "personal caps reduce capacity without changing the tier")
check(planCard("codex", "").planSummary("codex") == "套餐未知", "no plan is not a free plan")
check(planCard("claude", "team").planSummary("claude") == "Team", "no invented organizational rate")
check(
  planCard("codex", "user@example.org").planSummary("codex") == "套餐未知",
  "private strings are not plan labels")
check(
  planCard("claude", "max", meta: ["rate_limit_tier": "default_claude_max_20x"]).planSummary(
    "claude")
    == "Ultra · 10×", "use effective weekly weight for legacy labels")
let encodedSeat = try! JSONEncoder().encode(premium)
let decodedSeat = try! JSONDecoder().decode(Account.self, from: encodedSeat)
check(
  decodedSeat.planSummary("claude") == premium.planSummary("claude"),
  "same plan after loading a snapshot")
var staleCard = example
staleCard["windows"] = [["name": "7 days", "used": 0, "notReadSince": "unavailable"]]
check(
  Account.parse(staleCard, source: "demo", meta: [:], rules: [:])?.windows["7d"]?.remaining == nil,
  "invalid reset marker cannot imply 100%")
var expiredCard = uiSample
expiredCard.expiries = [now - 5]
expiredCard.quantity = 1
let pastWallet = Group(id: shown.id, accounts: [expiredCard])
panel.display(
  prefs, Snapshot(groups: [shown.id: pastWallet]), expanded: [.provider(shown.id)], working: nil,
  message: nil,
  now: now
)
check(
  !labelText().contains { $0.contains("到期") || $0.contains("重置卡") }, "expired cards leave no notice"
)
var zero = uiSample
zero.windows["7d"]?.reset = now + week * 0.7235
let balanced = Group(id: shown.id, accounts: [zero])
panel.display(
  prefs, Snapshot(groups: [shown.id: balanced]), expanded: [], working: nil, message: nil, now: now)
check(labelText().contains("+0%") && !labelText().contains("-0%"), "signed zero on overview")

let keyed = Source(id: "keyed", name: "Keyed", url: "https://one.example", hasKey: true)
check(
  !keyed.allowsReuse(at: "https://two.example") && keyed.allowsReuse(at: "https://one.example"),
  "saved key bound to original endpoint")
let snapshotID = UUID().uuidString
let mockValue = "synthetic-" + UUID().uuidString
check(
  Keys.set(snapshotID, mockValue) && Keys.get(snapshotID) == mockValue, "scratch secret file readback")
check(Keys.set(snapshotID, "") && Keys.get(snapshotID) == nil, "scratch secret file cleanup")
let notReady = NSRect.zero
check(
  !Dashboard.canAnchor(notReady) && Dashboard.canAnchor(NSRect(x: 0, y: 0, width: 96, height: 22)),
  "defer opening until status bar has a frame")

let mixedWallet = Group(id: shown.id, accounts: [uiSample, partial]).wallet(now)
check(
  mixedWallet.countText == "2 张" && mixedWallet.credits == uiSample.credits, "sum available values")
check(
  Group(id: shown.id, accounts: [partial]).wallet(now).cards.isEmpty,
  "no card field contributes no cards")
panel.display(prefs, uiSnap, expanded: [], working: nil, message: nil, now: now)
let providerAreas = views(panel.view).compactMap { $0 as? RowButton }.filter {
  $0.toolTip?.hasPrefix("Codex · ") == true
}
let firstMeter = views(panel.view).compactMap { $0 as? Meter }.first!
check(
  providerAreas.count == 1 && providerAreas[0].frame.minX < firstMeter.frame.minX
    && providerAreas[0].frame.maxX > firstMeter.frame.maxX,
  "one continuous full-width pressed provider area")
let firstArea = providerAreas[0]
let actionRefresh = views(panel.view).compactMap { $0 as? TapButton }.first {
  $0.toolTip == "刷新 demo-host · Codex"
}!
let refreshPt = NSPoint(x: actionRefresh.frame.midX, y: actionRefresh.frame.midY)
check(
  firstArea.superview!.hitTest(
    firstArea.superview!.convert(refreshPt, to: firstArea.superview!.superview))
    === actionRefresh, "refresh stays independently clickable")
check(firstArea.trackingAreas.count > 0, "hover on full row")
func checkProviderHit(_ row: RowButton, _ field: String, _ key: String) {
  let matches = rowItems(row, NSTextField.self).filter { $0.stringValue == field }
  check(matches.count == 1, "secondary reading belongs to provider hit area")
  let frame = matches[0].frame
  let point = NSPoint(x: frame.midX, y: frame.midY)
  let parent = row.superview!
  let hit = parent.hitTest(parent.convert(point, to: parent.superview)) as? RowButton
  check(hit === row, "secondary reading clicks the same provider")
  let before = commands.count
  hit?.performClick(nil)
  check(
    commands.count == before + 1 && commands.last == .toggle(.provider(key)),
    "exactly one provider toggle")
  check(
    rowItems(row, NSImageView.self).filter { $0.frame.width == 11 }.count == 1,
    "one disclosure arrow")
}
checkProviderHit(firstArea, "8.32 积分", shown.id)
checkProviderHit(firstArea, "2 张重置卡", shown.id)
check(sample.alias == "A@example.org", "email in live account label")
var namedSample = Account.parse(
  example, source: "local", meta: ["enabled": true, "remark": "Aster"], rules: [:])!
check(
  namedSample.remark == "Aster" && namedSample.alias == "Aster  A@example.org",
  "remark precedes mailbox in the plain account identity")
namedSample.remark = "  Aster\n  Team "
let remarkGroup = Group(id: "local|codex", accounts: [namedSample])
check(
  remarkGroup.accountName(at: 0, emailsHidden: false) == "Aster Team  A@example.org"
    && remarkGroup.accountName(at: 0, emailsHidden: true) == "账号 1",
  "hidden mode removes both remark and mailbox")
let remarkEncoded = String(data: try JSONEncoder().encode(namedSample), encoding: .utf8)!
check(
  remarkEncoded.contains("\"remark\":\"Aster Team\"") && !remarkEncoded.contains("@"),
  "remark persists in the local snapshot without the mailbox")
var uiNamed = uiSnap
uiNamed.groups[shown.id]?.accounts[0].remark = "Aster"
let namedAlias = uiNamed.groups[shown.id]!.accounts[0].alias
check(namedAlias == "Aster  A@example.org", "fixture alias includes both parts")
panel.display(prefs, uiNamed, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
check(labelText().contains(namedAlias), "visible account row keeps remark and mailbox")
let namedField = views(panel.view).compactMap { $0 as? NSTextField }.first {
  $0.stringValue == namedAlias
}!
let namedAttr = namedField.attributedStringValue
let remarkFont = namedAttr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
let mailFont = namedAttr.attribute(.font, at: namedAttr.length - 1, effectiveRange: nil) as? NSFont
let remarkColor = namedAttr.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
let mailColor = namedAttr.attribute(.foregroundColor, at: namedAttr.length - 1, effectiveRange: nil) as? NSColor
check(
  remarkFont != nil && mailFont != nil && remarkColor != nil && mailColor != nil
    && NSFontManager.shared.weight(of: remarkFont!) > NSFontManager.shared.weight(of: mailFont!)
    && remarkColor != mailColor,
  "remark is emphasized and the mailbox is muted")
panel.display(
  prefs, uiNamed, expanded: [.provider(shown.id)], working: nil, message: nil,
  emailsHidden: true, now: now)
check(
  !labelText().joined().contains("Aster") && !labelText().joined().contains("A@example.org")
    && labelText().contains("账号 1"), "hidden account row removes remark and mailbox")
var suffixCard = example
suffixCard["user"] = "qa+test@example.org #company"
let organization = Account.parse(suffixCard, source: "local", meta: [:], rules: [:])!
check(
  organization.alias == "qa+test@example.org", "trim organization suffix without losing plus tags")
let reloadedSample = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(sample))
check(!reloadedSample.alias.contains("@"), "live email is never written to disk")
check(
  group.wallet(now).cards.allSatisfy { $0.0 == "A@example.org" }, "card owner label follows email")
var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs)) as! JSON
legacy.removeValue(forKey: "perspective")
legacy["showEmail"] = false
let oldSettings = try JSONDecoder().decode(
  Preferences.self, from: JSONSerialization.data(withJSONObject: legacy))
panel.display(
  oldSettings, uiSnap, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
check(labelText().contains(uiSample.alias), "retired email switch cannot hide a single account")
check(oldSettings == prefs, "preserve existing settings on upgrade")
var usage = prefs
usage.perspective = .used
let encodedPrefs = try JSONEncoder().encode(usage)
let savedPrefs = try JSONDecoder().decode(Preferences.self, from: encodedPrefs)
check(
  savedPrefs.perspective == .used
    && !String(decoding: encodedPrefs, as: UTF8.self).contains("showEmail"),
  "retain perspective without writing the retired switch")
let usageTray = Tray(prefs: usage, data: uiSnap, now: now)
check(
  usageTray.lines[0].text == "28%" && usageTray.lines[0].pace == "-64%"
    && usageTray.tooltip.contains("已用 28%"),
  "used view on menu and tooltip")
check(
  usageTray.lines[0].fill == 28 && usageTray.lines[0].marker == 92,
  "used track and time both advance")
check(
  usageTray.image().size.width >= 120 && tray.image().size.width == usageTray.image().size.width,
  "pace column visible with stable width")
check(usage.perspective.pace(balanced.pool(now)) == "+0%", "positive rounded zero in both modes")
check(
  usage.perspective.pace(
    Pool([Window(id: "pace", weight: 1, cap: 100, used: 72, reset: now + week * 0.76)], now: now))
    == "+48%",
  "spent above time budget is positive in usage view")
let choices = controls(editor).compactMap { $0 as? Choice }
let perspectiveMenu = choices.first { $0.toolTip == "额度视角" }
check(
  perspectiveMenu?.itemTitles == ["已用", "剩余"] && perspectiveMenu?.title == "剩余",
  "settings perspective")
let displayOptions = ["显示额度百分比", "显示账号数", "开机启动"]
let displayChecks = controls(editor).compactMap { $0 as? Toggle }
  .filter { displayOptions.contains($0.title) }.sorted { $0.frame.minY < $1.frame.minY }
check(
  displayChecks.map(\.title) == displayOptions, "display choices precede startup")
let displayFrames = displayChecks.map { $0.convert($0.bounds, to: editor.window!.contentView) }
check(
  Set(displayFrames.map(\.minX)).count == 1
    && displayFrames[1].midY - displayFrames[0].midY == displayFrames[2].midY
      - displayFrames[1].midY,
  "align local checkboxes and use a constant row height")
perspectiveMenu?.selectItem(withTitle: "已用")
perspectiveMenu?.choose()
check(newPrefs.perspective == .used, "change global perspective")
check(!controls(editor).contains { $0.title.contains("邮箱") }, "no email preference in settings")
do {
  var idle = uiSample
  idle.windows["5h"] = Window(
    id: idle.id, weight: 1, cap: 100, used: 0, reset: nil, duration: 18000)
  idle.read = now
  idle.failed = false
  idle.cached = false
  func shortLabels() -> [String] {
    let group = Group(id: shown.id, accounts: [idle])
    panel.display(
      usage, Snapshot(groups: [shown.id: group]),
      expanded: [.provider(shown.id), .account(shown.id, idle.id)], working: nil, message: nil,
      now: now)
    return Array(labelText())
  }
  let zeroLabels = shortLabels()
  check(
    zeroLabels.contains("尚未使用") && !zeroLabels.contains("5h · 匀速应使用"),
    "unused 5h has no pace placeholder")
  idle.windows["5h"]?.used = 15
  check(
    shortLabels().contains(where: { $0.contains("未返回重置时间") }),
    "explain missing reset on its own row")
  idle.windows["5h"]?.reset = now + 9000
  idle.windows["5h"]?.used = 0
  check(!shortLabels().contains("尚未使用"), "active zero still has a paced window")
}
let delayed = Group(
  id: shown.id, accounts: [uiSample], issue: "上次读数已过期或同步失败", status: "stale", issues: [])
let delayedTray = Tray(prefs: prefs, data: Snapshot(groups: [shown.id: delayed]), now: now)
check(
  !delayedTray.lines[0].warning && !delayedTray.tooltip.contains("同步失败"),
  "age alone never signals failure in the status item")
var edgeSample = uiSample
edgeSample.windows["7d"] = Window(
  id: sample.id, weight: 20, cap: 100, used: 49.51, reset: now + week * 0.5)
let edgeSnap = Snapshot(groups: [shown.id: Group(id: shown.id, accounts: [edgeSample])])
let edgeTray = Tray(prefs: prefs, data: edgeSnap, now: now)
let edgeDue = edgeTray.nextChange(after: now)!
check(
  edgeDue < now + 62 && edgeTray.lines[0].pace == "+0%"
    && Tray(prefs: prefs, data: edgeSnap, now: edgeDue).lines[0].pace == "+1%",
  "time wakeup at pace rounding edge")
check(
  edgeTray.signature != Tray(prefs: prefs, data: edgeSnap, now: edgeDue).signature,
  "redraw when only signed text changes")
panel.display(usage, uiSnap, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
check(
  labelText().contains("QuotaPace") && labelText().contains("Claude")
    && labelText().contains(uiSample.alias),
  "expanding details keeps overview and other providers")
for perspective in [prefs, usage] {
  panel.display(
    perspective, uiSnap, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
  let text = labelText()
  check(
    !text.contains {
      $0.contains("上限内") || $0 == "账号明细" || $0 == "重置后" + perspective.perspective.label
    },
    "do not repeat the perspective or add a caption above the first account")
  check(
    !hasModeControl(panel.view) && text.contains(perspective.perspective.label)
      && !text.contains("重置后")
      && !text.contains { $0.contains("→") } && text.contains("Pro 200 · 20×"),
    "no before or after balances")
}

check(
  !views(panel.view).compactMap { $0 as? NSButton }.contains {
    $0.title == "读图说明" || $0.toolTip == "返回"
  },
  "no help or navigation")
check(
  labelText().contains("已用") && labelText().contains("28%") && labelText().contains("-64%")
    && labelText().contains("-28%") && labelText().contains { $0.hasSuffix(" 重置 -28%") },
  "used view covers inline account, pace, and projected usage")
check(labelText().contains(uiSample.alias), "email in used view")
check(
  labelText().contains("重置卡") && labelText().contains("8.32 积分"), "wallet unchanged in used mode")
let subrow = Disclosure.account(shown.id, uiSample.id)
panel.display(
  prefs, uiSnap, expanded: [.provider(shown.id), subrow], working: nil, message: nil, now: now)
check(
  labelText().contains("QuotaPace") && labelText().contains("Pro 200 · 20×")
    && labelText().contains("通用倍率")
    && labelText().contains(uiSample.alias), "account row reveals additional information in place")
check(
  views(panel.view).compactMap { $0 as? RowButton }.allSatisfy {
    $0.radius <= 10 && $0.frame.minX >= 8 && $0.frame.maxX <= 416
  }, "consistent rounded row margins")
var longNameSample = uiSample
longNameSample.email = String(repeating: "w", count: 55) + "+business@example.org"
let namedGroup = Group(id: shown.id, accounts: [longNameSample])
panel.display(
  prefs, Snapshot(groups: [shown.id: namedGroup]), expanded: [.provider(shown.id)], working: nil,
  message: nil, now: now)
let countdownText = shortDate(namedGroup.pool(now).events.first!.at, now: now)
let countdownField = views(panel.view).compactMap { $0 as? NSTextField }.first {
  $0.stringValue.contains(countdownText)
}
check(
  countdownField != nil && countdownField!.frame.width >= countdownField!.cell!.cellSize.width,
  "countdown stays visible alongside long emails")
let rowFrames = views(panel.view).compactMap { $0 as? RowButton }.map(\.frame).sorted {
  $0.minY < $1.minY
}
check(
  zip(rowFrames, rowFrames.dropFirst()).allSatisfy { $0.maxY <= $1.minY },
  "hover surfaces never overlap")
// One provider disclosure must be enough to see each account's own usage and pace.
var individual = organization
individual.windows["7d"] = Window(
  id: individual.id, weight: 5, cap: 80, used: 48, reset: now + 84 * h)
let twoAccounts = Group(id: shown.id, accounts: [uiSample, individual])
let rowSnapshot = Snapshot(groups: [shown.id: twoAccounts])
func rowFor(_ name: String) -> RowButton {
  views(panel.view).compactMap { $0 as? RowButton }.first {
    $0.toolTip?.hasPrefix(name + " · ") == true
  }!
}
func rowItems<T: NSView>(_ row: RowButton, _ type: T.Type) -> [T] {
  row.superview!.subviews.compactMap { $0 as? T }.filter { row.frame.contains($0.frame) }
}
func rowText(_ row: RowButton) -> [String] { rowItems(row, NSTextField.self).map(\.stringValue) }
func checkPrivateLabels(_ accounts: [Account]) {
  let strings = views(panel.view).flatMap { view -> [String] in
    [
      view.toolTip, view.accessibilityLabel(), view.accessibilityTitle(), view.accessibilityHelp(),
      view.accessibilityValue() as? String, view.accessibilityIdentifier(),
      (view as? NSTextField)?.stringValue, (view as? NSButton)?.title,
    ].compactMap { $0 }
  }
  let forbidden = ["@", "example.org"] + accounts.flatMap { [$0.id, $0.shortName, $0.alias] }
  check(
    !strings.contains { text in forbidden.contains(where: text.contains) },
    "account labels, hints and accessibility contain no address or identifier")
}
do {
  var unnamed = individual
  unnamed.email = nil
  let members = [unnamed, longNameSample]
  let data = Snapshot(groups: [shown.id: Group(id: shown.id, accounts: members)])
  let open: [Disclosure] = [.provider(shown.id), subrow]
  panel.display(
    prefs, data, expanded: open, working: nil, message: nil, emailsHidden: true, now: now)
  checkPrivateLabels(members)
  let numbered = views(panel.view).compactMap { $0 as? RowButton }.filter {
    $0.toolTip?.hasPrefix("账号 ") == true
  }
  check(
    numbered.map { String($0.toolTip!.prefix(4)) } == ["账号 1", "账号 2"],
    "one row per original account")
  check(
    labelText().filter { $0.hasPrefix("账号 ") }.suffix(2) == ["账号 2", "账号 1"],
    "reset order retains the original account numbers")
  let second = rowFor("账号 2")
  check(
    rowText(second).contains("Pro 200 · 20×") && labelText().contains("通用倍率"),
    "concealing a long name keeps the plan and expanded account details")
  second.performClick(nil)
  check(commands.last == .toggle(subrow), "numbered row still addresses the original account")
  tapTestButton("刷新 账号 2")
  check(
    commands.last == .refresh(.account(shown.id, uiSample.id)), "refresh retains account identity")
  checkEye(panel, hidden: true).performClick(nil)
  check(commands.last == .toggleEmails, "show emails from the same toolbar")
  panel.display(prefs, data, expanded: open, working: nil, message: nil, now: now)
  check(
    labelText().contains(unnamed.shortName) && labelText().contains(longNameSample.alias),
    "restoring visibility recovers both original labels")
}
// The plan stays visible without opening a nested account.
do {
  panel.display(
    prefs, uiSnap, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
  let row = rowFor(uiSample.alias)
  check(
    rowText(row).contains("Pro 200 · 20×"), "Codex plan and multiplier on the collapsed account row"
  )
  check(row.toolTip?.contains("Pro 200 · 20×") == true, "plan also accessible through the row")
  let fields = rowItems(row, NSTextField.self)
  let badge = fields.first { $0.stringValue == "Pro 200 · 20×" }!
  let name = fields.first { $0.stringValue == uiSample.alias }!
  let headerFields = fields.filter { $0.frame.minY < row.frame.minY + 15 }
  check(
    headerFields.count == 3
      && headerFields.allSatisfy { $0.frame.width >= $0.cell!.cellSize.width },
    "native text cell padding does not clip the name, plan or age")
  check(
    badge.frame.minX >= name.frame.maxX && badge.frame.width >= badge.intrinsicContentSize.width
      && !badge.frame.intersects(row.excluded!.frame),
    "plan fits next to name without blocking refresh")
}
func testAccountMeters(_ settings: Preferences) {
  panel.display(
    settings, rowSnapshot, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
  for a in twoAccounts.accounts {
    let button = rowFor(a.alias)
    let bars = rowItems(button, Meter.self)
    check(
      bars.count == 1, "each collapsed account has its own progress bar after expanding provider")
    let pool = Pool([a.windows["7d"]!], now: now)
    let progress = pool.rawProgress
    check(
      bars[0].used == a.windows["7d"]!.used
        && bars[0].tick == progress?.expectedUsed
        && bars[0].cap == (a.id == individual.id ? 80 : nil),
      "account cap and reset determine its bar and marker")
    check(
      rowText(button).contains(progress?.pace(settings.perspective) ?? ""),
      "signed account pace immediately visible in selected mode")
    check(
      rowText(button).contains(percent(progress?.value(settings.perspective), precise: true)),
      "account percentage uses current perspective")
    if a.id == individual.id {
      check(
        rowText(button).contains(settings.perspective == .used ? "48%" : "52%")
          && rowText(button).contains(settings.perspective == .used ? "+8%" : "-8%"),
        "capped account displays full progress and raw pace")
    }
    check(
      !button.excluded!.frame.intersects(bars[0].frame), "account refresh does not overlap meter")
    check(
      button.frame.maxX - bars[0].frame.maxX >= 12
        && rowItems(button, NSImageView.self).allSatisfy {
          $0.frame.minX - button.frame.minX >= 12
        }, "account hover leaves a margin around both the chevron and meter")
  }
  check(!labelText().contains("通用倍率"), "account details stay folded")
}
testAccountMeters(prefs)
testAccountMeters(usage)
for settings in [prefs, usage] {
  var seatWithTime = premium
  seatWithTime.read = now - 18 * 60
  let localSeat = Group(id: "demo|claude", accounts: [seatWithTime])
  panel.display(
    settings, Snapshot(groups: [localSeat.id: localSeat]), expanded: [.provider(localSeat.id)],
    working: nil, message: nil, now: now)
  let r = rowFor(premium.alias)
  check(
    rowText(r).contains("Team Premium · 6.25×") && r.toolTip?.contains("6.25× · 相对 Pro") == true
      && r.toolTip?.contains("≈6.25×") == false, "exact Team Premium in both perspectives")
  check(r.toolTip?.contains("通用周额度") == true, "rate basis in account hint")
  check(
    rowItems(r, NSTextField.self).filter { $0.frame.minY < r.frame.minY + 15 }
      .allSatisfy { $0.frame.width >= $0.cell!.cellSize.width },
    "full Team Premium badge and timestamp fit")
  let google = Group(id: "local|agy-cli", accounts: [googleUltra])
  panel.display(
    settings, Snapshot(groups: [google.id: google]),
    expanded: [.provider(google.id), .account(google.id, googleUltra.id)],
    working: nil, message: nil, now: now)
  let googleRow = rowFor(googleUltra.alias)
  check(
    rowText(googleRow).contains("Google AI Ultra · 20×")
      && labelText().contains("20× · 相对 Google AI Pro"),
    "Google AI Ultra badge and expanded detail agree in both modes")
  check(
    googleRow.toolTip?.contains("Google AI Ultra · 20×") == true,
    "Google AI Ultra hover text includes the exact multiplier")
}
let longTier = "Enterprise Research Subscription With Extended Weekly Allowance"
let tierCard = planCard("claude", longTier)
let tierGroup = Group(id: "demo|claude", accounts: [tierCard])
panel.display(
  prefs, Snapshot(groups: [tierGroup.id: tierGroup]), expanded: [.provider(tierGroup.id)],
  working: nil, message: nil, now: now)
let tierRow = rowFor(tierCard.alias)
let longBadge = rowItems(tierRow, NSTextField.self).first { $0.stringValue == longTier }
check(
  longBadge?.maximumNumberOfLines == 0 && (longBadge?.frame.height ?? 0) > 25,
  "a long reported tier wraps rather than disappearing or clipping")
let redactedPlan = try JSONEncoder().encode(planCard("codex", "user@example.org"))
check(
  !String(decoding: redactedPlan, as: UTF8.self).contains("@"),
  "a malformed plan cannot cache an address")
var crowded = longNameSample
crowded.failed = true
crowded.read = now - 55 * 60
do {
  let crowdedGroup = Group(id: shown.id, accounts: [crowded])
  panel.display(
    prefs, Snapshot(groups: [shown.id: crowdedGroup]), expanded: [.provider(shown.id)],
    working: nil, message: nil, now: now)
  let row = rowFor(crowded.alias)
  let fields = rowItems(row, NSTextField.self)
  let name = fields.first { $0.stringValue == crowded.alias }!
  let badge = fields.first { $0.stringValue == crowded.planSummary("codex") }!
  let stamp = fields.first { $0.stringValue.contains("失败") }!
  check(
    name.maximumNumberOfLines == 0 && name.lineBreakMode == .byCharWrapping
      && name.frame.height > 30,
    "long address wraps in full inside row")
  check(
    !name.frame.intersects(badge.frame) && !name.frame.intersects(stamp.frame)
      && !stamp.frame.intersects(badge.frame) && !name.frame.intersects(row.excluded!.frame),
    "name, tier, failed timestamp and refresh do not overlap")
  check(
    rowItems(row, Meter.self).allSatisfy { $0.frame.minY > badge.frame.maxY },
    "meters below the header")
  let names = views(panel.view).compactMap { $0 as? NSTextField }.filter {
    $0.stringValue == crowded.alias
  }
  check(
    names.count > 1 && names.allSatisfy { $0.maximumNumberOfLines == 0 && $0.frame.height > 30 },
    "each reset-card and recovery row wraps the full email")

}
// Wallet values belong to their account, even with all account details folded.
var perAccount = individual
perAccount.credits = Decimal(string: "12345.67")
perAccount.quantity = 3
perAccount.expiries = [now + 7 * 24 * h, now - h, now + 3 * h]
let splitWallet = Group(id: shown.id, accounts: [perAccount, partial, expiredCard])
let splitSnapshot = Snapshot(groups: [shown.id: splitWallet])
panel.display(
  prefs, splitSnapshot, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
check(
  labelText().filter { $0 == "3小时后到期" }.count == 2, "wallet summary and account show nearest expiry"
)
let perAccountRow = rowFor(perAccount.alias)
check(
  rowText(perAccountRow).contains("12345.67 Credits"),
  "show individual Credits directly in the account row")
check(rowText(perAccountRow).contains("重置卡 2 张"), "show unexpired reset count on that same account")
check(
  rowText(perAccountRow).contains("3小时后到期"),
  "earliest valid card expiry, independent of source order")
check(
  rowItems(perAccountRow, NSTextField.self).first { $0.stringValue.hasSuffix("到期") }?.textColor
    == .systemOrange, "urgent card highlighted on its own account")
check(!labelText().contains("通用倍率"), "no nested click required for credits or cards")
panel.display(
  prefs, Snapshot(groups: [shown.id: Group(id: shown.id, accounts: [partial])]),
  expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
func checkEmptyWallet() {
  let text = labelText() + views(panel.view).compactMap(\.toolTip)
  check(
    !text.contains { line in
      ["重置卡", "积分", "Credits", "余额", "已知", "到期"].contains(where: line.contains)
    }, "no empty wallet line or placeholder in the overview, account, dates or tooltips")
}
checkEmptyWallet()
panel.display(
  prefs, Snapshot(groups: [shown.id: pastWallet]), expanded: [.provider(shown.id)], working: nil,
  message: nil, now: now)
let noneText = rowText(rowFor(expiredCard.alias))
check(
  noneText.contains("8.32 Credits")
    && !noneText.contains { $0.contains("重置卡") || $0.hasSuffix("到期") },
  "expired cards excluded from inline inventory")
// Wallet totals cannot distinguish a wallet swap. Exercise the actual disclosure rows.
do {
  var owner = individual
  owner.email = "first@example.org"
  owner.credits = Decimal(string: "12.50")
  owner.quantity = 2
  owner.expiries = [nil, now + h]
  var other = uiSample
  other.email = "second@example.org"
  other.credits = 0
  other.quantity = 0
  other.expiries = []
  check(owner.id != other.id, "wallet fixtures have separate identities")
  let selection: [Disclosure] = [.provider(shown.id), .account(shown.id, owner.id)]
  func render(_ members: [Account], _ p: Preferences, hidden: Bool = false) {
    let data = Snapshot(groups: [shown.id: Group(id: shown.id, accounts: members)])
    panel.display(
      p, data, expanded: selection, working: nil, message: nil, emailsHidden: hidden, now: now)
  }
  render([owner, other], prefs)
  check(rowText(rowFor(owner.alias)).contains("12.50 Credits"), "credits on first owner")
  check(
    !rowText(rowFor(other.alias)).contains { $0.contains("Credits") || $0.contains("重置卡") },
    "zero account contributes no wallet row")
  check(owner.tickets(now).first! == now + h, "dated cards precede undated cards")
  check(
    labelText().contains("2 张重置卡") && !labelText().contains { $0.contains("到期时间未知") },
    "undated card counts without an invented date")
  let due = shortDate(now + h, now: now)
  check(
    views(panel.view).compactMap { $0 as? NSTextField }.contains {
      $0.stringValue == due && $0.textColor == .systemOrange
    }, "account detail highlights imminent expiry")
  swap(&owner.credits, &other.credits)
  swap(&owner.quantity, &other.quantity)
  swap(&owner.expiries, &other.expiries)
  render([other, owner], usage, hidden: true)
  checkPrivateLabels([other, owner])
  check(rowText(rowFor("账号 1")).contains("12.50 Credits"), "balance follows swapped owner")
  check(!rowText(rowFor("账号 2")).contains { $0.contains("重置卡") }, "cards leave the first owner")
  let dates = views(panel.view).compactMap { $0 as? HoverRow }.filter {
    $0.toolTip?.hasSuffix(" 到期") == true
  }
  check(
    dates.count == 1
      && dates[0].subviews.compactMap { ($0 as? NSTextField)?.stringValue }.contains("账号 1"),
    "dated card follows the swapped owner after renumbering")
  check(
    labelText().contains("通用倍率") && !labelText().contains("第 1 张到期"),
    "expanded owner survives reorder")
  other.quantity = 1
  other.expiries = [now + 24 * h]
  render([other, owner], prefs)
  let exact = rowItems(rowFor(other.alias), NSTextField.self).first {
    $0.stringValue.hasSuffix("到期")
  }
  check(
    exact != nil && exact?.textColor != .systemOrange,
    "exactly one day is outside the warning window")
  other.quantity = 2
  other.expiries = [nil, nil]
  render([other, owner], prefs)
  check(
    rowText(rowFor(other.alias)).contains("重置卡 2 张") && !labelText().contains { $0.contains("到期") },
    "quantity only when no card has a date")
  render([owner, partial], prefs)
  checkEmptyWallet()
  var cardsOnly = other
  cardsOnly.credits = nil
  cardsOnly.expiries = [now + h]
  render([cardsOnly, partial], prefs)
  check(
    labelText().contains("2 张重置卡") && rowText(rowFor(cardsOnly.alias)).contains("重置卡 2 张")
      && !labelText().contains { $0.contains("已知") || $0.contains("积分") || $0.contains("Credits") },
    "cards alone, including a missing date in a legacy snapshot")
  cardsOnly.expiries = [now]
  check(
    cardsOnly.tickets(now).count == 1 && cardsOnly.tickets(now)[0] == nil,
    "expiry deducted before display")
  var limited = prefs
  limited.server = ServerLink(
    address: "https://demo.example.org", serviceId: "demo",
    scopes: ["summary", "detail"], pairingID: UUID())
  render([other, owner], limited)
  check(
    !labelText().contains { $0.contains("Credits") || $0.contains("重置卡") || $0.contains("积分") },
    "no wallet fields or link without the wallet scope")
}
let multiCard: JSON = [
  "provider": "claude", "user": "demo@example.org", "plan": "max",
  "windows": [
    ["name": "5 hours", "used": 24, "resetsAt": "2026-12-14T03:00:00Z"],
    ["name": "7 days", "used": 40, "resetsAt": "2026-12-16T00:00:00Z"],
    ["name": "7 days · Fable", "used": 30, "resetsAt": "2026-12-18T00:00:00Z"],
  ],
]
let multiNow = instant("2026-12-14T00:00:00Z")!
check(shortDate(multiNow + 48 * h, now: multiNow).hasPrefix("后天 "), "upcoming dates are relative")
let noon = Calendar.current.startOfDay(for: multiNow) + 12 * h
let earlierOnSeventhDay = noon + week - h
check(
  shortDate(earlierOnSeventhDay, now: noon) == "7 天后 11:00"
    && relativeTime(earlierOnSeventhDay, now: noon) == "7天后",
  "expiry and reset countdown agree on calendar days")
let multi = Account.parse(
  multiCard, source: "demo", meta: ["all": 80, "windows": ["5 hours": 60]], rules: [:])!
check(
  Set(multi.windows.keys) == ["5h", "7d", "fable/7d"],
  "keep the optional five-hour window alongside both weekly ones")
let five = multi.windows["5h"]!
check(
  five.duration == 5 * h && five.cap == 60 && five.remaining == 60, "independent 5h cap and period")
check(
  Pool([five], now: multiNow).tick == 40
    && five.current(multiNow + 4 * h).reset == multiNow + 8 * h,
  "5h pace and rollover")
check(
  rangeKey(["name": "5 hours", "pool": "Claude & GPT"], "agy-cli") == nil
    && rangeKey(["name": "5 hours", "pool": "Gemini"], "agy-cli") == "5h",
  "isolate Gemini short pool")
check(
  rangeKey(["name": "5h"], "codex") == "5h"
    && rangeKey(["name": "5 hours · Other"], "codex") == nil,
  "ignore model-specific windows")
panel.display(
  prefs, rowSnapshot, expanded: [.provider(shown.id)], working: nil, message: nil, now: now)
let cappedMeter = rowItems(rowFor(individual.alias), Meter.self)[0]
check(
  cappedMeter.used == 48 && cappedMeter.tick == 40,
  "draw spend and time budget on the full allowance scale")
let multiGroup = Group(id: "demo|claude", accounts: [multi])
let multiSnap = Snapshot(groups: [multiGroup.id: multiGroup])
let quietFableCards: [JSON] = [
  [
    "provider": "claude", "user": "quiet@example.org", "plan": "ultra",
    "windows": [
      ["name": "7 days", "used": 10, "resetsAt": "2026-12-16T00:00:00Z"],
      ["name": "7 days · Fable", "used": 0],
    ],
  ],
  [
    "provider": "claude", "user": "active@example.org", "plan": "ultra",
    "windows": [
      ["name": "7 days", "used": 10, "resetsAt": "2026-12-16T00:00:00Z"],
      ["name": "7 days · Fable", "used": 30, "resetsAt": "2026-12-18T00:00:00Z"],
    ],
  ],
]
var quietFableAccounts = quietFableCards.compactMap {
  Account.parse($0, source: "demo", meta: ["all": 100], rules: [:])
}
let quietFable = Group(id: "demo|claude", accounts: quietFableAccounts).pool(
  multiNow, "fable/7d")
check(
  quietFableAccounts.count == 2
    && quietFableAccounts[0].windows["fable/7d"]?.reset == multiNow + 48 * h
    && quietFableAccounts[0].windows["fable/7d"]?.reset == quietFableAccounts[0].windows["7d"]?.reset,
  "an unused Fable window borrows the weekly reset time")
check(
  quietFable.issues(for: "fable/7d").isEmpty
    && abs((quietFable.remaining ?? -1) - 85) < 1e-9
    && abs((quietFable.expected ?? -1) - 300.0 / 7.0) < 1e-9,
  "an unused Fable window with the borrowed cycle has a pace")
let usedFableCard: JSON = [
  "provider": "claude", "user": "used@example.org", "plan": "ultra",
  "windows": [
    ["name": "7 days", "used": 10, "resetsAt": "2026-12-16T00:00:00Z"],
    ["name": "7 days · Fable", "used": 3],
  ],
]
let usedFable = Account.parse(
  usedFableCard, source: "demo", meta: ["all": 100], rules: [:])
check(
  usedFable?.windows["fable/7d"]?.reset == nil,
  "a used Fable window without a reset time does not borrow the weekly cycle")
quietFableAccounts[0].windows["fable/7d"]?.weight = nil
check(
  Group(id: "demo|claude", accounts: quietFableAccounts).pool(multiNow, "fable/7d")
    .issues(for: "fable/7d").first?.code == "missing_weight",
  "a genuinely missing Fable rate still reports missing_weight")
do {
  var basic = planCard("claude", "pro")
  basic.email = nil
  let claude = Group(id: multiGroup.id, accounts: [basic, multi])
  var early = individual
  early.email = nil
  early.expiries = [multiNow - h, multiNow + h]
  early.quantity = 2
  let codex = Group(id: shown.id, accounts: [uiSample, early])
  let data = Snapshot(groups: [shown.id: codex, claude.id: claude])
  let open: [Disclosure] = [.provider(shown.id), .provider(claude.id)]
  panel.display(
    prefs, data, expanded: open, working: .all, message: nil, emailsHidden: true, now: multiNow)
  checkPrivateLabels(codex.accounts + claude.accounts)
  let owners = views(panel.view).compactMap { $0 as? HoverRow }.flatMap { row in
    row.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.filter { $0.hasPrefix("账号 ") }
  }
  let tickets = views(panel.view).compactMap { $0 as? HoverRow }.filter {
    $0.toolTip?.hasSuffix(" 到期") == true
  }
  check(
    tickets.map { $0.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.first } == [
      "账号 2", "账号 1",
    ],
    "ordered dated tickets use the original provider positions")
  check(
    owners.last == "账号 2" && !labelText().contains { $0.contains("到期待核实") },
    "Fable reset uses original account position and expired cards leave no trace")
  let rows = views(panel.view).compactMap { $0 as? RowButton }.filter {
    $0.toolTip?.hasPrefix("账号 ") == true
  }
  check(
    rows.map { String($0.toolTip!.prefix(4)) } == ["账号 1", "账号 2", "账号 1", "账号 2"],
    "numbering restarts for each provider while reloading")
  checkEye(panel, hidden: true).performClick(nil)
  check(commands.last == .toggleEmails, "visibility is independent of an in-flight refresh")
}
for config in [prefs, usage] {
  let mode = config.perspective
  panel.display(config, multiSnap, expanded: [], working: nil, message: nil, now: multiNow)
  let row = rowFor("Claude")
  checkProviderHit(row, "Fable", multiGroup.id)
  check(
    views(panel.view).compactMap { $0 as? RowButton }.filter {
      $0.toolTip?.hasPrefix("Claude · ") == true
    }.count == 1,
    "one focus target for Claude")
  let boundary = rowItems(row, NSTextField.self).first { $0.stringValue == "Fable" }!.frame.minY
  for key in ["通用", "Fable"] {
    let fields = rowItems(row, NSTextField.self).filter {
      ($0.frame.midY < boundary) == (key == "通用")
    }
    let p = multiGroup.pool(multiNow, key == "通用" ? "7d" : "fable/7d")
    let delta = fields.first { $0.stringValue == mode.pace(p) }!
    let number = fields.first { $0.stringValue == percent(mode.value(p.remaining)) }!
    let label = fields.first { $0.stringValue == mode.label }
    check(
      label != nil && label!.frame.maxX < number.frame.minX
        && label!.font!.pointSize < number.font!.pointSize,
      "small active perspective label precedes each quota")
    check(
      delta.frame.minY >= number.frame.maxY && delta.frame.minX - row.frame.minX >= 12,
      "pace below quota with horizontal hover padding")
  }
  let base = Calendar.current.startOfDay(for: multiNow) + 12 * h
  let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: base)! - 11 * h
  var first = uiSample
  var second = individual
  first.cached = false
  second.cached = false
  first.read = base - 300
  first.windows["7d"] = Window(id: first.id, weight: 1, cap: 100, used: 34, reset: tomorrow)
  second.read = base
  second.windows["7d"] = Window(id: second.id, weight: 1, cap: 100, used: 100, reset: tomorrow + h)
  let forecast = Snapshot(
    groups: [shown.id: Group(id: shown.id, accounts: [second, first])], checked: ["demo": base])
  let change = mode == .used ? "-17%" : "+17%"
  panel.display(
    config, forecast, expanded: [.provider(shown.id)], working: nil, message: nil, now: base)
  check(
    labelText().contains("明天 1:00 重置 " + change) && labelText().contains("5 分钟前")
      && labelText().contains("刚刚 同步"), "relative times and percentage point restoration")
  for laterUsage: Double? in [73, nil] {
    second.windows["7d"]?.used = laterUsage
    let updated = Snapshot(groups: [shown.id: Group(id: shown.id, accounts: [second, first])])
    panel.display(
      config, updated, expanded: [.provider(shown.id)], working: nil, message: nil, now: base)
    check(
      labelText().contains("明天 1:00 重置 " + change) && labelText().contains(change),
      "later consumption cannot change the first reset on the card or in details")
  }
  panel.display(config, forecast, expanded: [.calendar], working: nil, message: nil, now: base)
  let agenda = labelText()
  let rows = views(panel.view).compactMap { $0 as? HoverRow }
  check(
    rows.count == 2
      && rows.allSatisfy { row in
        !row.trackingAreas.isEmpty
          && row.subviews.allSatisfy {
            $0.frame.minX >= 12 && $0.frame.maxX <= row.frame.width - 12
          }
      }, "passive hover highlights have horizontal padding")
  check(
    agenda.contains("Codex") && agenda.contains("明天 1:00") && agenda.contains("明天 2:00")
      && agenda.firstIndex(of: "明天 1:00")! < agenda.firstIndex(of: "明天 2:00")!
      && agenda.filter { $0.hasSuffix("%") } == [change, mode == .used ? "-50%" : "+50%"]
      && !views(panel.view).contains { $0 is Meter || $0 is Choice },
    "ordered calendar is a list of deltas only")
}

do {
  panel.display(
    prefs, multiSnap, expanded: [.provider(multiGroup.id)], working: nil, message: nil,
    now: multiNow)
  let row = rowFor(multi.alias)
  check(!labelText().contains { $0.contains("上限内") || $0 == "账号明细" }, "no redundant captions")
  check(!labelText().contains { $0.contains("实际可用") }, "no nominal Fable caption")
  check(
    labelText().contains("通用 · 未来 7 天自然重置") && labelText().contains("Fable · 未来 7 天自然重置"),
    "separate forecasts share the single Claude detail")
  let bars = rowItems(row, Meter.self).sorted { $0.frame.minX < $1.frame.minX }
  check(
    bars.map(\.windowKey) == ["5h", "7d", "fable/7d"],
    "show all reported windows on one line in the single Claude disclosure")
  check(
    Set(bars.map { $0.frame.minY }).count == 1
      && zip(bars, bars.dropFirst()).allSatisfy { $0.frame.maxX + 8 < $1.frame.minX },
    "distinct horizontal meters")
  check(
    bars.map(\.cap) == [60, 80, nil] && bars.map(\.used) == [24, 40, 37.5] && bars.first?.tick == 24,
    "purple caps on nominal windows and effective Fable progress per window")
  let fableRemaining = multiGroup.pool(multiNow, "fable/7d").remaining
  check(
    ["5h", "7d", "Fable 7d", "76%", "60%", percent(fableRemaining, precise: true)]
      .allSatisfy(rowText(row).contains),
    "every bar has a label and effective Fable percentage")
  check(
    row.toolTip?.contains("5h · 剩余 76%") == true
      && row.toolTip?.contains("7d · 剩余 60%") == true
      && row.toolTip?.contains("Fable 7d · 剩余 " + percent(fableRemaining, precise: true)) == true,
    "tooltips also use the effective Fable scale")
  check(rowText(row).contains("Max · 5×"), "general plan label stays stable in the combined list")
  check(
    row.toolTip?.contains("Fable 7d · 倍率 2.5×") == true,
    "Fable rate includes its window name in hover")
  panel.display(
    prefs, multiSnap, expanded: [.provider(multiGroup.id), .account(multiGroup.id, multi.id)],
    working: nil, message: nil, now: multiNow)
  check(
    !labelText().contains("套餐") && !labelText().contains("Max"),
    "no duplicate plan in the expanded row")
  check(
    ["Max · 5×", "通用倍率", "5× · 相对 Pro", "Fable 倍率", "2.5× · 相对 Pro"].allSatisfy(
      labelText().contains),
    "expanded account names both rates and the common reference plan")
}
var pair = multi
pair.windows.removeValue(forKey: "5h")
let pairGroup = Group(id: multiGroup.id, accounts: [pair])
panel.display(
  prefs, Snapshot(groups: [pairGroup.id: pairGroup]), expanded: [.provider(pairGroup.id)],
  working: nil,
  message: nil, now: multiNow)
check(
  rowItems(rowFor(pair.alias), Meter.self).map(\.windowKey) == ["7d", "fable/7d"],
  "absent 5h never implies empty allowance")
panel.display(
  prefs, multiSnap, expanded: [.provider(multiGroup.id)], working: nil, message: nil, now: multiNow)
check(
  ["3小时后", "2天后", "4天后"].allSatisfy(rowText(rowFor(multi.alias)).contains),
  "short reset time for each account window")
check(
  rowFor(multi.alias).toolTip?.contains(shortDate(multiNow + 3 * h, now: multiNow, relative: false))
    == true,
  "hover provides the precise time")
check(
  !labelText().joined().contains("最早读数") && !labelText().joined().contains("按之后"),
  "suppress permanent captions")
check(
  !views(panel.view).contains { $0 is Choice } && !labelText().contains("自动刷新"),
  "keep automatic sync in settings only")
check(labelText().contains(where: { $0.hasSuffix(" 重置 +50%") }), "overview shows signed recovery")
check(
  [
    relativeTime(now + 1, now: now), relativeTime(now + 180, now: now),
    relativeTime(now + h, now: now),
    relativeTime(now + 86400, now: now),
  ] == ["即将", "3分钟后", "1小时后", "1天后"], "relative time boundaries")
check(
  views(panel.view).compactMap { $0 as? TapButton }.contains {
    $0.title == "设置" && $0.image != nil
  },
  "compact settings with gear")
let visibleButtons = views(panel.view).compactMap { $0 as? TapButton }.filter {
  !($0 is RowButton) && $0.isEnabled
}
check(
  visibleButtons.count > 3
    && visibleButtons.allSatisfy { button in
      button.trackingAreas.contains { $0.owner as? NSView === button }
    },
  "all refresh and settings actions track hover")
check(
  controls(editor).compactMap { $0 as? TapButton }.allSatisfy { button in
    button.trackingAreas.contains { $0.owner as? NSView === button }
  }, "settings controls track hover")
let settingsAction = visibleButtons.first { $0.title == "设置" }!
settingsAction.performClick(nil)
check(commands.last == .settings, "settings action still works")
check(
  controls(editor).contains { $0.title == "开机启动" },
  "offer native login item on the first settings tab")
var loginEnabled = false
var prompts = 0
var needsConsent = false
let loginTester = SettingsWindow(
  prefs: prefs, snapshot: uiSnap, apply: { _ in }, discover: {},
  login: LoginItem(
    status: { needsConsent ? .requiresApproval : (loginEnabled ? .enabled : .notRegistered) },
    set: { loginEnabled = $0 }, openSettings: { prompts += 1 }))
let loginButton = controls(loginTester).first { $0.title == "开机启动" }!
check(loginButton.state == .off && !loginEnabled, "opening settings never enables login")
loginButton.performClick(nil)
check(loginEnabled && loginButton.state == .on, "login toggle registers service")
loginButton.performClick(nil)
check(!loginEnabled && loginButton.state == .off, "login toggle unregisters service")
needsConsent = true
NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
loginButton.performClick(nil)
check(
  !loginEnabled && loginButton.state == .off && prompts == 1,
  "pending approval opens macOS login settings")
needsConsent = false
loginEnabled = true
NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
check(loginButton.state == .on, "reflect external login item changes")
let providerHint = views(panel.view).compactMap { $0 as? RowButton }.first {
  $0.toolTip?.hasPrefix("Claude · 通用") == true
}?.toolTip
check(providerHint?.contains("匀速应剩") == true, "preserve the precise expected level on hover")
let overLimit = Window(id: "over", weight: 1, cap: 80, used: 93, reset: multiNow + 84 * h)
let trackHost = Surface(frame: NSRect(x: 0, y: 0, width: 160, height: 26))
trackHost.track(Pool([overLimit], now: multiNow), 0, accountWindow: "7d")
let overTrack = trackHost.subviews.first as! Meter
check(
  overTrack.cap == 80 && overTrack.used == 93 && overTrack.tick == 40,
  "over-limit fill goes past the violet marker")
check(
  overTrack.accessibilityLabel()?.contains("上限 80%") == true,
  "announce the cap without relying on color")
check(visibleButtons.allSatisfy { !$0.title.contains("…") }, "no ellipses in overview actions")
let fromCLI = Account.parse(
  multiCard, source: "demo", meta: [:], rules: ["accounts": [multi.id: ["not_applicable": ["5h"]]]])!
check(
  fromCLI.windows["5h"] != nil && fromCLI.windows.count == 3,
  "legacy overrides cannot remove real readings")
// Old files may contain a polling frequency and an opt-in flag. Only an explicit threshold survives.
func readSettings(_ raw: JSON) -> Preferences {
  try! JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: raw))
}
var oldRefresh: JSON = ["sources": [], "order": [], "minutes": 0, "active": false]
check(
  readSettings(oldRefresh).staleMinutes == 30 && localOnly.staleMinutes == 30,
  "single default threshold")
oldRefresh["staleMinutes"] = -1
check(readSettings(oldRefresh).staleMinutes == 30, "ignore invalid legacy minutes")
oldRefresh["staleMinutes"] = 37
let savedRefresh = readSettings(oldRefresh)
let savedJSON = try JSONEncoder().encode(savedRefresh)
let savedFields = try JSONSerialization.jsonObject(with: savedJSON) as! JSON
check(
  savedFields["minutes"] == nil && savedFields["active"] == nil, "retire polling and opt-in flags")
let restoredRefresh = try JSONDecoder().decode(Preferences.self, from: savedJSON)
check(
  restoredRefresh == savedRefresh && restoredRefresh.staleMinutes == 37,
  "custom threshold survives relaunch")
func thresholdField() -> NSTextField {
  let fields = views(alternate.window!.contentView!).compactMap { $0 as? NSTextField }.filter(
    \.isEditable)
  check(
    fields.count == 1 && fields.first?.accessibilityLabel() == "账号状态超过多少分钟时刷新",
    "local automatic refresh has one inline field")
  return fields[0]
}
func saveThreshold(_ value: String) {
  let field = thresholdField()
  field.stringValue = value
  alternate.update(alternatePrefs, uiSnap, busy: true)
  check(
    thresholdField() === field && field.stringValue == value, "background sync keeps local edits")
  controls(alternate).first { $0.title == "保存" }!.performClick(nil)
}
for invalid in ["0", "", "3.2", "1441", "+9"] {
  saveThreshold(invalid)
  check(
    alternatePrefs.staleMinutes == 30
      && views(alternate.window!.contentView!).contains {
        ($0 as? NSTextField)?.stringValue.contains("1440") == true
      }, "show inline validation without saving")
}
for value in [1, 1440, 37] {
  saveThreshold(String(value))
  check(
    alternatePrefs.staleMinutes == value && thresholdField().stringValue == String(value),
    "store local threshold")
}
let policy = restoredRefresh
check(!policy.shouldRefresh(read: now - 37 * 60, at: now), "the threshold is strict")
check(
  policy.shouldRefresh(read: now - 37 * 60 - 1, at: now), "one second past the threshold is stale")
check(policy.shouldRefresh(read: nil, at: now), "unknown age needs a measurement")

// Both the overview and the expanded account should follow the same economic meaning.
func paceColors(_ delta: Int, _ mode: Perspective, _ appearance: NSAppearance.Name) -> [NSColor] {
  var who = uiSample
  who.windows["7d"] = Window(
    id: sample.id, weight: 1, cap: 100, used: 50 - Double(delta), reset: now + week / 2)
  let group = Group(id: shown.id, accounts: [who])
  var config = prefs
  config.perspective = mode
  panel.display(
    config, Snapshot(groups: [shown.id: group]), expanded: [.provider(shown.id)], working: nil,
    message: nil, now: now)
  let text = mode.pace(group.pool(now))
  var colors: [NSColor] = []
  NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
    for field in views(panel.view).compactMap({ $0 as? NSTextField })
    where field.stringValue == text {
      if let rgb = field.textColor?.usingColorSpace(.sRGB) { colors.append(rgb) }
    }
  }
  return colors
}
for appearance in [NSAppearance.Name.aqua, .darkAqua] {
  for delta in [-45, -5, 0, 5, 45] {
    let colors = paceColors(delta, .remaining, appearance)
    let swapped = paceColors(delta, .used, appearance)
    check(
      colors.count == 2 && colors == swapped && colors[0] == colors[1],
      "consistent pace colors in both views, including accounts")
    let c = colors[0]
    if delta != 0 {
      check(
        delta < 0
          ? c.redComponent > max(c.greenComponent, c.blueComponent)
          : c.greenComponent > max(c.redComponent, c.blueComponent), "overspend red, spare green")
      check(c.saturationComponent < 0.73, "muted palette")
    } else {
      check(abs(c.redComponent - c.greenComponent) < 0.03, "rounded zero is neutral")
    }
  }
  for sign in [-1, 1] {
    let ramps = [1, 5, 15, 30, 50].map { paceColors(sign * $0, .used, appearance)[0] }
    check(
      zip(ramps, ramps.dropFirst()).allSatisfy { $0.saturationComponent < $1.saturationComponent },
      "larger deviations deepen the hue")
  }
}

// Sample rendered text instead of testing only the palette or the NSImage flag.
func inkCounts(_ icon: NSImage, _ appearance: NSAppearance.Name) -> (
  red: Int, green: Int, neutral: Int
) {
  let width = Int(icon.size.width * 2)
  let height = Int(icon.size.height * 2)
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  bitmap.size = icon.size
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  let dark = appearance == .darkAqua
  NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
    let area = NSRect(origin: .zero, size: icon.size)
    (dark ? NSColor.black : .white).setFill()
    area.fill()
    icon.draw(in: area)
  }
  NSGraphicsContext.restoreGraphicsState()
  var red = 0
  var green = 0
  var neutral = 0
  for x in 0..<width {
    for y in 0..<height {
      let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
      let diff = color.redComponent - color.greenComponent
      if x >= width - 65 {
        if diff > 0.07 { red += 1 }
        if diff < -0.07 { green += 1 }
      } else if abs(diff) < 0.03 && (dark ? color.greenComponent > 0.6 : color.greenComponent < 0.4)
      {
        neutral += 1
      }
    }
  }
  return (red, green, neutral)
}
var fast = uiSample
fast.windows["7d"]?.used = 82
fast.windows["7d"]?.reset = now + week * 0.76
let fastSnap = Snapshot(groups: [shown.id: Group(id: shown.id, accounts: [fast])])
var hidden = usage
hidden.numbers = false
for config in [prefs, usage, hidden] {
  let positive = Tray(prefs: config, data: uiSnap, now: now).image()
  let negative = Tray(prefs: config, data: fastSnap, now: now).image()
  for appearance in [NSAppearance.Name.aqua, .darkAqua] {
    let free = inkCounts(positive, appearance)
    let excess = inkCounts(negative, appearance)
    check(
      free.green > 12 && free.red == 0 && excess.red > 12 && excess.green == 0,
      "menu pace is colored in both views, even without numbers")
    check(
      free.neutral > 100 && excess.neutral > 100, "menu rail stays legible after appearance changes"
    )
  }
}
check(
  Tray(prefs: empty, data: uiSnap, now: now).image().isTemplate, "setup symbol retains system tint")

// Render the panel over two opposite backdrops. Neither the header nor the scrolling
// area should pick up the color of a window behind the popover.
func backdropSamples(_ panel: QuotaPanel, _ color: NSColor, _ appearance: NSAppearance.Name)
  -> [NSColor]
{
  let view = panel.view
  let host = Surface(frame: view.bounds)
  host.bg = color
  let window = NSWindow(
    contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.appearance = NSAppearance(named: appearance)
  window.contentView = host
  host.addSubview(view)
  host.layoutSubtreeIfNeeded()
  host.displayIfNeeded()
  let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
  host.cacheDisplay(in: host.bounds, to: rep)
  let scale = CGFloat(rep.pixelsWide) / host.bounds.width
  let samples = [24, 84, Int(host.bounds.height) - 30].map { y -> NSColor in
    rep.colorAt(x: Int(scale * 7), y: Int(scale * CGFloat(y)))!.usingColorSpace(.sRGB)!
  }
  view.removeFromSuperview()
  window.contentView = nil
  return samples
}
let legibilityPanel = QuotaPanel { _ in }
for appearance in [NSAppearance.Name.aqua, .darkAqua] {
  for state: [Disclosure] in [[], [.provider(shown.id)]] {
    legibilityPanel.display(prefs, uiSnap, expanded: state, working: nil, message: nil, now: now)
    let light = backdropSamples(legibilityPanel, .white, appearance)
    let dark = backdropSamples(legibilityPanel, .black, appearance)
    check(
      zip(light, dark).allSatisfy { abs($0.redComponent - $1.redComponent) < 0.01 },
      "opaque across header, overview and expanded rows")
    check(
      light.allSatisfy { appearance == .aqua ? $0.redComponent > 0.85 : $0.redComponent < 0.25 },
      "background tracks appearance")
  }
}
// Small timestamp labels should still have at least 4.5:1 contrast in each appearance.
let countdownLabel = views(legibilityPanel.view).compactMap { $0 as? NSTextField }.first {
  $0.stringValue.contains("重置 +")
}!
for name in [NSAppearance.Name.aqua, .darkAqua, .vibrantLight, .vibrantDark] {
  NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
    let bg = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)!.greenComponent
    let text = countdownLabel.textColor!.usingColorSpace(.sRGB)!
    let fg = bg + (text.greenComponent - bg) * text.alphaComponent
    func luminance(_ level: CGFloat) -> CGFloat {
      level <= 0.04045 ? level / 12.92 : pow((level + 0.055) / 1.055, 2.4)
    }
    let ratio = (luminance(max(bg, fg)) + 0.05) / (luminance(min(bg, fg)) + 0.05)
    check(ratio >= 4.5, "readable reset time on a solid background")
  }
}
var legacyDisplay = legacy
legacyDisplay.removeValue(forKey: "showCount")
legacyDisplay.removeValue(forKey: "theme")
let oldDisplay = readSettings(legacyDisplay)
check(oldDisplay == prefs, "old settings retain account counts and system appearance")
let displayPrefs = SettingsWindow(
  prefs: oldDisplay, snapshot: uiSnap, apply: { newPrefs = $0 }, discover: {})
func appearanceMenu() -> Choice? {
  controls(displayPrefs).compactMap { $0 as? Choice }.first { $0.toolTip == "外观" }
}
check(appearanceMenu()?.itemTitles == ["跟随系统", "浅色", "深色"], "native theme options")
appearanceMenu()?.selectItem(withTitle: "深色")
if let item = appearanceMenu() { NSApp.sendAction(item.action!, to: item.target, from: item) }
controls(displayPrefs).first { $0.title == "显示账号数" }?.performClick(nil)
let restoredDisplay = try JSONDecoder().decode(
  Preferences.self, from: JSONEncoder().encode(newPrefs))
panel.display(restoredDisplay, uiSnap, expanded: [], working: nil, message: nil, now: now)
check(
  panel.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    && !labelText().contains { $0.contains("个账号") },
  "device appearance and account count survive restart")
check(
  controls(displayPrefs).contains { $0.title == "显示账号数" && $0.state == .off }, "saved count setting"
)
check(editor.window?.title == "QuotaPace 设置", "new settings window identity")
check(
  Tray(prefs: Preferences(sources: [], order: []), data: Snapshot(), now: now).tooltip.hasPrefix(
    "QuotaPace"),
  "empty tray identifies QuotaPace")

// Scroll the real clip view far enough for two successive provider headers to pin.
do {
  var codex = [Account]()
  var claude = [Account]()
  for i in 0..<13 {
    var card = example
    card["user"] = "codex-\(i)@example.org"
    codex.append(Account.parse(card, source: "demo", meta: [:], rules: [:])!)
    var other = multiCard
    other["user"] = "claude-\(i)@example.org"
    claude.append(Account.parse(other, source: "demo", meta: [:], rules: [:])!)
  }
  let data = Snapshot(groups: [
    shown.id: Group(id: shown.id, accounts: codex),
    multiGroup.id: Group(id: multiGroup.id, accounts: claude),
  ])
  let codexRow = Disclosure.provider(shown.id)
  let claudeRow = Disclosure.provider(multiGroup.id)
  func renderSticky(_ rows: [Disclosure], hidden: Bool = false) -> NSScrollView {
    panel.display(
      prefs, data, expanded: rows, working: nil, message: nil, emailsHidden: hidden, now: multiNow)
    panel.view.layoutSubtreeIfNeeded()
    return views(panel.view).compactMap { $0 as? NSScrollView }.first!
  }
  func jump(_ scroll: NSScrollView, _ y: CGFloat) {
    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
    scroll.reflectScrolledClipView(scroll.contentView)
    panel.view.layoutSubtreeIfNeeded()
  }
  func top(_ row: NSView, in scroll: NSScrollView) -> CGFloat {
    row.convert(row.bounds, to: scroll).minY
  }
  func hit(_ target: NSView) -> NSView? {
    let center = NSPoint(x: target.bounds.midX, y: target.bounds.midY)
    return panel.view.hitTest(target.convert(center, to: panel.view.superview))
  }
  let list = renderSticky([codexRow, claudeRow])
  jump(list, 0)
  let first = rowFor("Codex")
  let next = rowFor("Claude")
  let home = top(first, in: list)
  let boundary = top(next, in: list) - home
  func hasDivider(_ row: NSView) -> Bool {
    let parent = row.superview!
    return parent.subviews.contains {
      !$0.isHidden && $0.frame.height == 0.5 && $0.frame.maxY == parent.bounds.maxY
    }
  }
  check(!hasDivider(first), "no extra border before scrolling")
  jump(list, 430)
  check(hasDivider(first), "pinned header separates its totals from scrolling accounts")
  check(top(first, in: list) == home, "Codex stays below toolbar while scrolling its accounts")
  check(
    hit(first) === first && hit(first.excluded!) === first.excluded,
    "pinned controls override rows underneath")
  let credits = rowItems(first, NSTextField.self).first { $0.stringValue.hasSuffix(" 积分") }!
  check(hit(credits) === first, "pinned credit line toggles its original provider")
  jump(list, boundary - 35)
  check(
    top(first, in: list) < home && top(first, in: list) + first.frame.height <= top(next, in: list),
    "incoming section pushes prior header without overlapping")
  jump(list, boundary + 360)
  check(top(next, in: list) == home && hit(next) === next, "second provider replaces pinned header")
  let fable = rowItems(next, NSTextField.self).first { $0.stringValue == "Fable" }!
  check(hit(fable) === next, "pinned Fable remains part of Claude")
  let account = rowFor(claude[5].alias)
  jump(list, account.frame.minY - 12)
  let opened = renderSticky([codexRow, claudeRow, .account(multiGroup.id, claude[5].id)])
  let shownAccount = rowFor(claude[5].alias)
  check(
    top(shownAccount, in: opened) >= top(rowFor("Claude"), in: opened)
      + rowFor("Claude").frame.height
      && hit(shownAccount) === shownAccount,
    "opening a partly hidden account brings it below the sticky header")
  let updated = renderSticky([codexRow, claudeRow], hidden: true)
  let pinned = rowFor("Claude")
  check(
    top(pinned, in: updated) == home && hit(pinned) === pinned, "repaint restores pinned position")
  checkPrivateLabels(codex + claude)
  pinned.performClick(nil)
  check(commands.last == .toggle(claudeRow), "click pinned header to collapse")
  let folded = renderSticky([codexRow])
  check(
    top(rowFor("Claude"), in: folded) >= 0
      && top(rowFor("Claude"), in: folded) < folded.bounds.height,
    "collapse does not jump beyond the provider")
  jump(folded, 0)
  check(
    top(rowFor("Codex"), in: folded) == home && hit(rowFor("Codex")) === rowFor("Codex"),
    "back to original location and hit area")
  check(!hasDivider(rowFor("Codex")), "sticky divider goes away at the top")
  let calendar = renderSticky([codexRow, .calendar])
  jump(calendar, 300)
  check(!views(calendar).contains { $0 is RowButton }, "calendar has no pinned provider")
}

// Both modes have one compact tab row. Closing the window is not a save action.
do {
  for linked in [false, true] {
    var p = prefs
    if linked {
      p.server = ServerLink(
        address: "https://settings.example.org", serviceId: "demo",
        scopes: ["summary", "manage"], pairingID: UUID())
    }
    let settings = SettingsWindow(prefs: p, snapshot: uiSnap, apply: { _ in }, discover: {})
    let window = settings.window!
    let size = window.contentView!.bounds.size
    for page in 0...2 {
      settings.render(page)
      let root = window.contentView!
      let all = views(root)
      let labels = all.compactMap { ($0 as? NSTextField)?.stringValue }
      let buttons = all.compactMap { $0 as? NSButton }
      if page == (linked ? 2 : 0) {
        let about = buttons.filter { $0.title == "关于" }
        check(about.count == 1 && about[0].isEnabled, "About is reachable in both settings modes")
        let version = all.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("版本 ") }
        check(version != nil && version!.frame.maxX <= about[0].frame.minX, "version is visible beside About")
      }
      if linked && page == 0 {
        let loading = all.compactMap { $0 as? NSTextField }.first { $0.stringValue == "正在读取服务器设置…" }
        check(loading != nil, "first shared settings read is visible")
        let rect = loading!.convert(loading!.bounds, to: root)
        check(abs(rect.midY - (root.bounds.height + 52) / 2) < 12 && abs(rect.midX - root.bounds.midX) < 2,
              "center initial settings load inside the empty pane")
      }
      check(!buttons.contains { $0.title == "完成" }, "no redundant Done in either settings mode")
      check(!labels.contains("服务器设置") && !labels.contains("本机设置"), "no repeating scope title")
      let tabs = all.compactMap { $0 as? NSSegmentedControl }
      let brand = root.subviews.compactMap { $0 as? NSTextField }.first {
        $0.stringValue == "QuotaPace"
      }!
      check(
        tabs.count == 1 && tabs[0].selectedSegment == page
          && abs(tabs[0].frame.midY - brand.frame.midY) < 4
          && tabs[0].frame.minX > brand.frame.maxX && tabs[0].frame.maxX <= root.bounds.width - 16,
        "one tab strip shares the brand row and stays aligned")
      check(
        root.bounds.size == size && root.subviews.allSatisfy { root.bounds.contains($0.frame) },
        "no layout jumps or clipped panels between settings tabs")
      if linked {
        check(
          root.bounds.height < 640
            && root.subviews.contains { $0.frame.minY > 52 && $0.frame.minY < 80 },
          "server content follows header without an empty row")
      }
    }
    check(
      window.styleMask.contains(.closable)
        && window.standardWindowButton(.closeButton)?.isEnabled == true,
      "native close control remains available")
    settings.cancelPairing()
    settings.close()
  }
}
print("PASS \(tests) assertions")
