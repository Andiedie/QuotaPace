import AppKit

final class QuotaPanel: NSViewController {
  let send: (Action) -> Void
  private let width: CGFloat = 424, top: CGFloat = 53, footer: CGFloat = 40
  private var content = Surface(), prefs = Preferences(sources: [], order: []), snap = Snapshot()
  private var pos: CGFloat = 0, expanded = [Disclosure](), work: Scope?, now = Date()
  private var scroller = OverlayScroll(), anchors = [Disclosure: NSRect]()
  private var listEnds = [Disclosure: CGFloat]()
  private struct PinnedHeader {
    let row: Disclosure
    let view: Surface
    let divider: Surface
    let start: CGFloat
    let end: CGFloat
  }
  private var headers = [PinnedHeader]()
  private var emailsHidden = false
  // Resolve at draw time so a cached popover can follow a change of appearance.
  private let detailInk = NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return (dark ? NSColor.white : .black).withAlphaComponent(0.65)
  }
  private var mode: Perspective { prefs.perspective }
  init(send: @escaping (Action) -> Void) {
    self.send = send
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func loadView() {
    let surface = Surface(frame: NSRect(x: 0, y: 0, width: width, height: 330))
    // Keep the popover's native rim, but shield both the header and the clear scroll view.
    surface.bg = Palette.paper
    surface.corner = 12
    view = surface
  }
  func display(
    _ prefs: Preferences, _ data: Snapshot, expanded: [Disclosure], working: Scope?,
    message: String?,
    emailsHidden: Bool = false, now: Date = Date()
  ) {
    var offset = scroller.contentView.bounds.minY
    let opening = expanded.first { !self.expanded.contains($0) }
    let changed = opening ?? self.expanded.first { !expanded.contains($0) }
    let oldRect = changed.flatMap { anchors[$0] }
    NotificationCenter.default.removeObserver(
      self, name: NSView.boundsDidChangeNotification,
      object: scroller.contentView)
    headers.removeAll(keepingCapacity: true)
    anchors.removeAll(keepingCapacity: true)
    listEnds.removeAll(keepingCapacity: true)
    self.expanded = expanded
    self.prefs = prefs
    self.snap = data
    self.emailsHidden = emailsHidden
    work = working
    self.now = now
    let send = self.send
    view.appearance = prefs.theme.appearance
    view.subviews = []
    content = Surface(frame: NSRect(x: 0, y: 0, width: width, height: 100))
    pos = 0
    view.brandMark()
    let emailAction = emailsHidden ? "显示邮箱" : "隐藏邮箱"
    view.button(
      298, 10, 32, emailAction, emailsHidden ? "eye.slash" : "eye", emailAction, h: 32, size: 15
    ) {
      send(.toggleEmails)
    }.imagePosition = .imageOnly
    let all = view.button(
      336, 10, 32, prefs.server == nil ? "全部刷新" : "同步读数",
      working == .all ? "hourglass" : "arrow.clockwise",
      prefs.server == nil ? "刷新所有已选供应商" : "读取服务器最新快照", h: 32, size: 15
    ) { send(.refresh(.all)) }
    all.imagePosition = .imageOnly
    all.isEnabled =
      !prefs.selected.isEmpty && working != .all && (prefs.server == nil || working == nil)
    view.button(374, 10, 32, "设置", "gearshape", "打开设置 ⌘,", h: 32, size: 15) {
      send(.settings)
    }.imagePosition = .imageOnly
    let calendar = expanded.contains(.calendar)
    if calendar != self.showingCalendar { offset = 0 }
    showingCalendar = calendar
    if calendar {
      agenda()
    } else if prefs.selected.isEmpty {
      content.text("选择来源与供应商", 18, 40, 388, 16, .semibold, .labelColor, .center)
      content.button(100, 78, 224, "打开设置", "slider.horizontal.3", blue: true) { send(.settings) }
      pos = 150
    } else {
      for (i, k) in prefs.selected.enumerated() {
        if i > 0 { content.line(pos, 18) }
        overview(data.group(k))
      }
    }
    let available = (view.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
    // Give an expanded list room to show its account meters together, without
    // growing indefinitely for large sources or exceeding the current screen.
    let listHeight =
      listEnds.compactMap { key, end in anchors[key].map { end - $0.minY } }.max() ?? 0
    let target = max(660, min(900, top + footer + listHeight + 16))
    let maxH = max(220, min(target, available - 58))
    let height = min(maxH, top + footer + pos)
    let size = NSSize(width: width, height: height)
    // A mounted popover must resize its own window before updating the root view.
    if view.window == nil { view.setFrameSize(size) }
    preferredContentSize = size
    view.line(top - 0.5)
    content.setFrameSize(NSSize(width: width, height: pos))
    scroller = OverlayScroll(
      frame: NSRect(x: 0, y: top, width: width, height: height - top - footer))
    scroller.drawsBackground = false
    scroller.hasVerticalScroller = true
    scroller.autohidesScrollers = true
    scroller.scrollerStyle = .overlay
    scroller.documentView = content
    view.addSubview(scroller)
    if !headers.isEmpty {
      scroller.contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(positionHeaders),
        name: NSView.boundsDidChangeNotification, object: scroller.contentView)
    }
    let bottom = height - footer
    let strip = Surface(frame: NSRect(x: 0, y: bottom, width: width, height: footer))
    strip.bg = NSColor.labelColor.withAlphaComponent(0.035)
    strip.line(0)
    let checked = prefs.selected.compactMap { data.checked[data.group($0).source] }.min()
    let synced = checked.map { age($0, now: now) + " 同步" } ?? "等待同步"
    let status =
      message ?? (working == nil ? synced : (working?.manual == true ? "正在刷新…" : "正在同步…"))
    strip.text(status, 18, 12, 275, 12, .regular, detailInk).toolTip =
      status == synced
      ? checked.map { shortDate($0, now: now, relative: false) + " 同步" } : status
    strip.button(
      309, 5, 104, calendar ? "返回概览" : "重置日历", calendar ? "chevron.left" : "calendar",
      blue: true, h: 30
    ) { send(.toggle(.calendar)) }
    view.addSubview(strip)
    // Keep the clicked row in place. Scroll only enough to expose its first details.
    if let changed, let rect = anchors[changed], let oldRect {
      offset += rect.minY - oldRect.minY
      if opening != nil {
        let end = listEnds[changed].map { $0 + 6 } ?? (rect.maxY + 119)
        let inset = headers.first { $0.row == changed.parent }?.view.frame.height ?? 0
        offset = min(rect.minY - inset - 5, max(offset, end - scroller.bounds.height))
      } else if case .provider = changed {
        // A pinned provider can be far above the current document offset when folded.
        offset = min(offset, rect.minY - 8)
      }
    }
    scroller.contentView.scroll(
      to: NSPoint(x: 0, y: max(0, min(pos - scroller.bounds.height, offset))))
    scroller.reflectScrolledClipView(scroller.contentView)
    positionHeaders()
  }
  @objc private func positionHeaders() {
    let visible = scroller.documentVisibleRect
    for header in headers {
      let height = header.view.frame.height
      // Always leave space to scroll the account list on small displays.
      let y =
        visible.height >= height + 80
        ? max(header.start, min(visible.minY, header.end - height)) : header.start
      guard header.view.frame.minY != y else { continue }
      header.view.setFrameOrigin(NSPoint(x: 0, y: y))
      header.divider.isHidden = y == header.start
    }
  }
  func source(_ g: Group) -> String { prefs.sourceName(g.id) }
  @discardableResult private func disclosure(
    _ row: Disclosure, _ rect: NSRect, _ hint: String, _ reload: TapButton? = nil
  ) -> Bool {
    let send = self.send
    let open = expanded.contains(row)
    anchors[row] = rect
    let button = content.rowAction(rect, hint, excluding: reload) { send(.toggle(row)) }
    button.setAccessibilityValue(open ? "已展开" : "已收起")
    return open
  }
  private func arrow(_ row: Disclosure, _ x: CGFloat, _ y: CGFloat) {
    let open = expanded.contains(row)
    let chevron = NSImageView(frame: NSRect(x: x, y: y, width: 11, height: 12))
    chevron.image = NSImage(
      systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
    chevron.contentTintColor = .secondaryLabelColor
    chevron.setAccessibilityElement(false)
    content.addSubview(chevron)
  }
  @discardableResult private func refresh(
    _ v: NSView, _ scope: Scope, _ x: CGFloat, _ y: CGFloat, _ tip: String
  )
    -> TapButton
  {
    let send = self.send
    let busy = work?.covers(scope) == true
    let b = v.button(
      x, y, 28, "", busy ? "hourglass" : "arrow.clockwise", tip, blue: busy, h: 28, size: 14
    ) {
      send(.refresh(scope))
    }
    b.isEnabled = !busy
    return b
  }
  private var showingCalendar = false

  private func agenda() {
    heading("七天重置预测", "按当前用量")
    let entries = prefs.selected.flatMap { key -> [(Group, Recovery)] in
      let group = snap.group(key)
      return group.pool(now).events.map { (group, $0) }
    }
    if entries.isEmpty {
      let rows = prefs.selected.flatMap { snap.group($0).pool(now).rows }
      let note = Pool(rows, now: now).noRecovery
      if !note.isEmpty {
        content.text(note, 18, pos + 12, 388, 13, .regular, detailInk, .center)
        pos += 67
      }
    }
    for (group, event) in entries.sorted(by: { $0.1.at < $1.1.at }) {
      recoveryRow(group, event, showAccounts: false)
    }
    pos += 8
  }
  private func recoveryRow(_ group: Group, _ event: Recovery, showAccounts: Bool) {
    let row = HoverRow(frame: NSRect(x: 8, y: pos, width: width - 16, height: 41))
    content.addSubview(row)
    let time = shortDate(event.at, now: now)
    let exact = shortDate(event.at, now: now, relative: false)
    row.text(time, 15, showAccounts ? 6 : 12, 162, 13, .medium, .labelColor, .left, true)
    row.text(
      event.gain.map(mode.recovery) ?? "—", 303, showAccounts ? 5 : 11, 90, 14, .semibold,
      .labelColor, .right, true)
    if showAccounts {
      let names = group.accounts.indices.filter { event.ids.contains(group.accounts[$0].id) }
        .map { group.accountName(at: $0, emailsHidden: emailsHidden) }.joined(separator: "、")
      let owner = row.text(names, 15, 26, 275, 12, .regular, detailInk)
      fit(owner, width: 275)
      row.text(relativeTime(event.at, now: now), 300, 26, 93, 12, .regular, detailInk, .right)
      row.frame.size.height = owner.frame.maxY + 4
      row.toolTip = exact + " · " + names
    } else {
      row.logo(group.provider, 172, 11, 19)
      row.text(prefs.providerName(group.provider), 199, 12, 100, 13, .semibold)
      row.toolTip = source(group) + " · " + exact + " · " + relativeTime(event.at, now: now)
    }
    pos += row.frame.height + 2
  }
  private func next(_ pool: Pool) -> String {
    if pool.rows.contains(where: { $0.reset == nil && $0.remaining != 100 }) { return "" }
    if let ev = pool.events.first {
      return shortDate(ev.at, now: now) + " 重置" + (ev.gain.map { " " + mode.recovery($0) } ?? "")
    }
    if let t = pool.rows.compactMap(\.reset).min() { return shortDate(t, now: now) + " 重置" }
    return pool.rows.isEmpty ? "" : pool.noRecovery
  }
  private func warnings(_ g: Group, _ pools: [Pool]) {
    var messages = g.weeklyIssues(now).map(\.message)
    if let source = snap.errors[g.source] { messages = [source] }
    if pools.count > 1 { messages += pools[1].issues(for: "fable/7d").map(\.message) }
    var seen = Set<String>()
    for text in messages where seen.insert(text).inserted {
      let label = content.text(text, 18, pos + 3, 388, 11.5, .medium, .systemOrange)
      label.toolTip = text
      pos += 21
    }
  }
  private func overview(_ g: Group) {
    let row = Disclosure.provider(g.id)
    let document = content
    let origin = pos
    if expanded.contains(row) {
      // Keep the actual provider controls together, including the separate refresh button.
      content = Surface(frame: NSRect(x: 0, y: origin, width: width, height: 1))
      content.bg = Palette.paper
    }
    pos += 14
    let start = pos
    var reload: TapButton?
    var hints = [String]()
    let keys = g.hasFable ? ["7d", "fable/7d"] : ["7d"]
    var pools = [Pool]()
    for (i, key) in keys.enumerated() {
      let p = g.pool(now, key)
      let pace = mode.pace(p)
      pools.append(p)
      let window = key == "7d" ? "通用" : "Fable"
      let value = (p.estimated ? "≈" : "") + percent(mode.value(p.remaining))
      if i > 0 { pos += 14 }
      let primary = i == 0
      let right: CGFloat = primary && prefs.server == nil ? 371 : 402
      let number = content.text(
        value, 0, pos + (primary ? 0 : 1), 90, primary ? 21 : 16,
        .semibold, .labelColor, .right, true)
      fit(number, width: 90)
      number.frame.origin.x = right + 2 - number.frame.width
      let caption = content.text(
        mode.label, number.frame.minX - 36, pos + (primary ? 8 : 5), 30,
        11.5, .regular, detailInk, .right)
      if primary {
        content.logo(g.provider, 23, pos + 3, 21)
        let label = content.text(prefs.providerName(g.provider), 52, pos + 4, 117, 15, .semibold)
        let nameWidth = min(
          117, ceil(label.cell?.cellSize.width ?? label.intrinsicContentSize.width))
        label.frame.size.width = nameWidth + 2
        arrow(row, 54 + nameWidth, pos + 8)
        var items = prefs.server == nil ? [source(g)] : []
        if prefs.showCount {
          items.append("\(g.accounts.count) 个账号")
          if let total = g.totalRateLabel { items.append("合计 " + total) }
        }
        let info = items.joined(separator: " · ")
        let left = 71 + nameWidth
        content.text(
          info, left, pos + 7, max(0, caption.frame.minX - left - 4), 11.5, .regular, detailInk
        )
        .toolTip = info + " · " + age(g.oldest, now: now)
        if prefs.server == nil {
          reload = refresh(
            content, .provider(g.id), 377, pos,
            "刷新 " + source(g) + " · " + prefs.providerName(g.provider))
        }
      } else {
        let sub = content.text(window, 23, pos + 3, 52, 13, .semibold)
        if expanded.contains(row) {
          let left = sub.frame.maxX + 2
          let usable = "实际可用 " + percent(g.usableFable(now), precise: true)
          content.text(usable, left, pos + 4, caption.frame.minX - left - 5, 12, .medium, detailInk)
          hints.append(usable + "（计入通用周额度限制）")
        }
      }
      pos += primary ? 32 : 24
      content.track(p, pos, primary ? 8 : 5, 23, mode: mode)
      pos += primary ? 21 : 17
      let delta = content.text(pace, 23, pos, 61, 13, .semibold, paceInk(p.surplus), .left, true)
      if primary {
        let left = min(85, ceil(delta.cell?.cellSize.width ?? 46) + 30)
        let cached = g.accounts.contains { $0.cached }
        let read = age(g.oldest, now: now) + (cached ? " 缓存" : "")
        content.text(read, left, pos + 1, 188 - left, 11.5, .regular, detailInk)
      }
      content.text(next(p), 190, pos, 212, 12, .medium, detailInk, .right, true)
      pos += 20
      var hint = primary ? prefs.providerName(g.provider) + " · " : ""
      if g.hasFable { hint += window + " · " }
      if primary { hint += source(g) + " · " }
      hint += "\(mode.label) \(value) · 配速 \(pace)"
      if primary { hint += " · " + age(g.oldest, now: now) }
      hint +=
        (mode == .used ? "\n匀速应使用 " : "\n匀速应剩 ") + percent(mode.value(p.expected), precise: true)
      if primary, let read = g.oldest {
        hint += "\n" + shortDate(read, now: now, relative: false) + " 读数"
      }
      if let date = p.events.first?.at ?? p.rows.compactMap(\.reset).min() {
        hint += "\n" + shortDate(date, now: now, relative: false) + " 重置"
      }
      hints.append(hint)
    }
    let wallet =
      g.provider == "codex" && walletVisible ? g.wallet(now, emailsHidden: emailsHidden) : nil
    if let wallet {
      if let summary = walletLine(
        wallet.credits, wallet.cards.count, wallet.cards.first?.1, total: true)
      {
        hints.append(summary)
      }
    } else if g.provider != "codex", g.accounts.allSatisfy({ $0.windows.isEmpty }),
      let b = g.accounts.first?.balance
    {
      content.text(b, 18, pos, 387, 12, .medium)
      pos += 20
    }
    warnings(g, pools)
    let bounds = NSRect(x: 8, y: start - 6, width: width - 16, height: pos - start + 11)
    if disclosure(row, bounds, hints.joined(separator: "\n"), reload) {
      let header = content
      let height = pos - origin + 9
      header.setFrameSize(NSSize(width: width, height: height))
      // Child frames and disclosure anchors remain in their original document coordinates.
      header.setBoundsOrigin(NSPoint(x: 0, y: origin))
      let divider = Surface(
        frame: NSRect(x: 0, y: header.bounds.maxY - 0.5, width: width, height: 0.5))
      divider.bg = .separatorColor
      divider.isHidden = true
      header.addSubview(divider)
      content = document
      detail(g, pools, wallet)
      content.addSubview(header)
      headers.append(
        PinnedHeader(row: row, view: header, divider: divider, start: origin, end: pos + 14))
    }
    pos += 14
  }
  private var walletVisible: Bool { prefs.server?.scopes.contains("wallet") ?? true }
  private func expiryInk(_ date: Date?, normal: NSColor) -> NSColor {
    guard let date, date > now, date.timeIntervalSince(now) < 86400 else { return normal }
    return .systemOrange
  }
  // Summary and account values follow the same visibility rules. Neither owns a button.
  private func walletLine(_ credits: Decimal?, _ count: Int, _ expiry: Date?, total: Bool)
    -> String?
  {
    let balance = credits.flatMap { $0 > 0 ? amount($0) + (total ? " 积分" : " Credits") : nil }
    guard balance != nil || count > 0 else { return nil }
    if total {
      pos += 8
      content.pillBack(18, pos, 388, 34)
    }
    let left: CGFloat = total ? 30 : 35
    let right: CGFloat = total ? 394 : 402
    let y = pos + (total ? 9 : -1)
    let size: CGFloat = total ? 12 : 11.5
    var parts = [String]()
    if let balance {
      content.text(
        balance, left, y, count > 0 ? 143 : right - left, size, total ? .semibold : .medium,
        .labelColor, .left, true)
      parts.append(balance)
    }
    if count > 0 {
      let title = total ? "\(count) 张重置卡" : "重置卡 \(count) 张"
      let x = balance == nil ? left : 181
      content.text(title, x, y, 100, size, .medium)
      parts.append(title)
      if let expiry {
        content.text(
          relativeTime(expiry, now: now) + "到期", right - 112, y, 112, size,
          total ? .medium : .regular, expiryInk(expiry, normal: detailInk), .right, true)
        parts.append(shortDate(expiry, now: now, relative: false) + " 到期")
      }
    }
    pos += total ? 34 : 21
    return parts.joined(separator: " · ")
  }
  private func heading(_ t: String, _ right: String = "") {
    pos += 14
    content.text(t, 23, pos, 184, 13, .semibold)
    content.text(right, 208, pos, 194, 12, .medium, detailInk, .right)
    pos += 25
  }
  // Wrap even uninterrupted local parts. AppKit's text cell includes side insets.
  private func fit(_ label: NSTextField, width: CGFloat) {
    let natural = ceil(label.cell?.cellSize.width ?? label.intrinsicContentSize.width) + 1
    label.frame.size.width = min(natural, width)
    if natural > width {
      label.cell?.isScrollable = false
      label.cell?.wraps = true
      label.maximumNumberOfLines = 0
      label.lineBreakMode = .byCharWrapping
      label.preferredMaxLayoutWidth = width
      let bounds = NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
      label.frame.size.height =
        ceil(label.cell?.cellSize(forBounds: bounds).height ?? label.intrinsicContentSize.height)
        + 2
    }
  }
  private func accountHeader(
    _ identity: (name: String, detail: String?), failed: Bool, plan: String, age: String, y: CGFloat
  ) -> CGFloat {
    let right: CGFloat = prefs.server == nil ? 374 : 402
    let stamp = content.text(
      age, 0, y + 1, 110, 11.5, .regular,
      failed ? .systemOrange : detailInk, .right)
    fit(stamp, width: 115)
    stamp.frame.origin.x = right - stamp.frame.width
    let badge = content.text(plan, 0, y + 1, 155, 11.5, .medium, detailInk)
    let name = content.identity(identity.name, identity.detail, 35, y, 250, 13, detailInk)
    fit(name, width: right - name.frame.minX)
    fit(badge, width: stamp.frame.minX - name.frame.minX - 18)
    if name.frame.maxX + badge.frame.width + 20 <= stamp.frame.minX {
      badge.frame.origin.x = name.frame.maxX + 10
    } else {
      badge.frame.origin = NSPoint(x: name.frame.minX + 4, y: name.frame.maxY + 1)
      stamp.frame.origin.y = badge.frame.minY
    }
    content.pillBack(
      badge.frame.minX - 4, badge.frame.minY - 1, badge.frame.width + 8, badge.frame.height - 2)
    content.addSubview(badge, positioned: .above, relativeTo: nil)
    return max(0, max(badge.frame.maxY, stamp.frame.maxY) - y - 21)
  }
  private func accountRow(at index: Int, in g: Group) {
    let a = g.accounts[index]
    let name = g.accountName(at: index, emailsHidden: emailsHidden)
    let identity = g.accountIdentity(at: index, emailsHidden: emailsHidden)
    let row = Disclosure.account(g.id, a.id)
    content.line(pos, 18)
    let y = pos
    let showWallet = g.provider == "codex" && walletVisible
    let validTickets = showWallet ? a.tickets(now) : []
    let stamp = a.measuredAt.map { age($0, now: now) } ?? "缓存"
    let ageText = a.failed ? "刷新失败 · " + stamp : (a.measuredAt == nil ? "缓存 · 时间未知" : stamp)
    let firstLine = y + 6
    arrow(row, 22, firstLine + 2)
    let plan = a.planSummary(g.provider)
    let body = y + accountHeader(identity, failed: a.failed, plan: plan, age: ageText, y: firstLine)
    let reload =
      prefs.server == nil
      ? refresh(content, .account(g.id, a.id), 377, y + 1, "刷新 " + name) : nil
    let baseline: String
    switch family(g.provider) {
    case "codex": baseline = "Plus"
    case "claude": baseline = "Pro"
    case "gemini": baseline = "Google AI Pro"
    default: baseline = ""
    }
    func relativeRate(_ window: String) -> String {
      guard let rate = a.rateLabel(g.provider, window: window) else { return "未知" }
      return baseline.isEmpty ? rate : rate + " · 相对 " + baseline
    }
    var hint = name + " · " + plan + " · " + a.readLabel(now)
    if let read = a.read { hint += "\n" + shortDate(read, now: now, relative: false) + " 读数" }
    hint += "\n通用周额度倍率 " + relativeRate("7d")
    if a.windows["fable/7d"] != nil {
      hint += "\nFable 7d · 倍率 " + relativeRate("fable/7d")
    }
    let periods = [("5h", "5h"), ("7d", "7d"), ("fable/7d", "Fable 7d"), ("month", "月额度")]
    let columns = periods.filter { !a.excluded.contains($0.0) }.compactMap { id, title in
      a.windows[id].map { (id, title, Pool([$0], now: now)) }
    }
    let gap: CGFloat = 16
    let span = (width - 22 - 35 + gap) / CGFloat(max(1, columns.count))
    for (i, column) in columns.enumerated() {
      let (id, title, pool) = column
      let w = pool.rows[0]
      let progress = pool.rawProgress
      let left = 35 + CGFloat(i) * span
      let right = left + span - gap
      let value = (pool.estimated ? "≈" : "") + percent(progress?.value(mode), precise: true)
      let pace = progress?.pace(mode) ?? "—"
      let info = a.reading(id, w, offline: g.sourceUnavailable || snap.errors[g.source] != nil)
      let time =
        w.reset.map { relativeTime($0, now: now) } ?? (info.status == "unused" ? "尚未使用" : "")
      content.text(title, left, body + 27, 52, 11.5, .medium, detailInk)
      content.text(value, right - 59, body + 25, 59, 13, .semibold, .labelColor, .right, true)
      content.track(
        pool, body + 43, 5, left, trailing: width - right, mode: mode, accountWindow: id)
      content.text(time, left, body + 58, 65, 11.5, .regular, detailInk, .left, true)
      hint += "\n\(title) · \(mode.label) \(value)"
      if progress?.value(mode) != nil && progress?.expected(mode) != nil {
        content.text(
          pace, right - 46, body + 58, 46, 11.5, .medium, paceInk(progress?.surplus), .right, true)
        hint += " · 配速 " + pace
      } else if !time.isEmpty {
        hint += " · " + time
      }
      if let note = info.issues.first { hint += " · " + note.message }
      if let cap = w.cap, cap < 100 { hint += " · 上限 " + percent(cap, precise: true) }
      if let date = w.reset { hint += " · " + shortDate(date, now: now, relative: false) + " 重置" }
    }
    if columns.isEmpty { content.text("暂无额度读数", 35, body + 27, 320, 12, .regular, detailInk) }
    pos = body + (columns.isEmpty ? 49 : 81)
    for (key, title, pool) in columns {
      let state = a.reading(
        key, pool.rows[0], offline: g.sourceUnavailable || snap.errors[g.source] != nil)
      for issue in state.issues {
        content.text(title + " · " + issue.message, 35, pos, 370, 11.5, .regular, detailInk)
        pos += 20
      }
    }
    if showWallet,
      let line = walletLine(a.credits, validTickets.count, validTickets.first ?? nil, total: false)
    {
      hint += "\n" + line
    }
    if disclosure(row, NSRect(x: 8, y: y + 1, width: width - 16, height: pos - y - 2), hint, reload)
    {
      func field(_ key: String, _ value: String, color: NSColor = .labelColor) {
        content.text(key, 35, pos, 152, 12, .regular, detailInk)
        content.text(value, 190, pos, 207, 12, .medium, color, .right, true)
        pos += 20
      }
      pos += 4
      field("通用倍率", relativeRate("7d"))
      if a.windows["fable/7d"] != nil { field("Fable 倍率", relativeRate("fable/7d")) }
      field(a.cached ? "缓存时间" : "读数时间", age(a.read, now: now))
      for (_, title, pool) in columns {
        let w = pool.rows[0]
        let prefix = columns.count > 1 ? title + " · " : ""
        field(prefix + "账号上限", percent(w.cap, precise: true))
        if let expected = pool.rawProgress?.expected(mode) {
          field(
            prefix + (mode == .used ? "匀速应使用" : "匀速应剩"),
            percent(expected, precise: true))
        }
        if let date = w.reset { field(prefix + "重置", shortDate(date, now: now)) }
      }
      for (i, date) in validTickets.compactMap({ $0 }).enumerated() {
        field(
          "第 \(i + 1) 张到期", shortDate(date, now: now), color: expiryInk(date, normal: .labelColor))
      }
      pos += 6
    }
  }
  private func detail(_ g: Group, _ pools: [Pool], _ wallet: Wallet?) {
    pos += 9
    for i in g.accounts.indices { accountRow(at: i, in: g) }
    listEnds[.provider(g.id)] = pos
    if let wallet { cardDates(wallet) }
    for (index, pool) in pools.enumerated() {
      let title = index == 0 ? "通用" : "Fable"
      heading(pools.count == 1 ? "未来 7 天自然重置" : title + " · 未来 7 天自然重置")
      if pool.events.isEmpty {
        let note = pool.noRecovery
        if !note.isEmpty {
          content.text(note, 23, pos, 378, 12, .regular, detailInk)
          pos += 24
        }
      }
      for event in pool.events { recoveryRow(g, event, showAccounts: true) }
    }
    pos += 7
  }
  private func cardDates(_ wallet: Wallet) {
    // Undated cards count in the summary and their account, but have no date to list.
    guard wallet.cards.first?.1 != nil else { return }
    heading("重置卡")
    for case (let name, let date?) in wallet.cards {
      let row = HoverRow(frame: NSRect(x: 8, y: pos, width: width - 16, height: 49))
      content.addSubview(row)
      let owner = row.text(name, 15, 0, 210, 12, .medium)
      fit(owner, width: 210)
      row.frame.size.height = max(49, owner.frame.height + 12)
      owner.frame.origin.y = floor(row.bounds.midY - owner.frame.height / 2)
      row.text(
        shortDate(date, now: now) + " 到期", 230, row.bounds.midY - 17, 163, 12, .medium,
        expiryInk(date, normal: .labelColor), .right, true)
      row.text(
        relativeTime(date, now: now), 230, row.bounds.midY + 2, 163, 11.5, .regular, detailInk,
        .right)
      row.toolTip = shortDate(date, now: now, relative: false) + " 到期"
      pos += row.frame.height + 2
    }
    pos += 4
  }
}
