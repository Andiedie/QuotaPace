import AppKit

enum Logos {
  private static var cache = [String: NSImage]()
  static func get(_ provider: String, color: Bool = false) -> NSImage? {
    let name = ["codex": "openai", "commandcode-plan": "commandcode", "opencode-go": "opencode"][provider] ?? family(provider)
    let key = color && name == "gemini" ? "gemini-color" : name
    if let found = cache[key] { return found }
    guard
      [
        "gemini", "gemini-color", "claude", "openai", "commandcode", "grok", "deepseek",
        "openrouter", "opencode",
        "devin", "antigravity",
      ].contains(key)
    else { return nil }
    let path =
      Bundle.main.path(forResource: key, ofType: "png") ?? FileManager.default.currentDirectoryPath
      + "/Resources/" + key + ".png"
    guard let image = NSImage(contentsOfFile: path) else { return nil }
    // OpenCode's full-color icon cannot use a template mask without losing its inner detail.
    image.isTemplate = key != "gemini-color" && key != "opencode"
    cache[key] = image
    return image
  }
}
func pill(_ rect: NSRect, _ color: NSColor) {
  guard rect.width > 0 else { return }
  color.setFill()
  NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
}
extension Pool {
  // The two perspectives reverse the sign of the label, never the meaning of the color.
  var surplus: Int? { paceDifference(remaining, expected) }
}

func paceInk(_ surplus: Int?, menu: Bool = false) -> NSColor {
  guard let surplus, surplus != 0 else { return menu ? .labelColor : .secondaryLabelColor }
  let intensity = sqrt(min(1, abs(CGFloat(surplus)) / 100))
  return NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let start: (CGFloat, CGFloat, CGFloat)
    let end: (CGFloat, CGFloat, CGFloat)
    switch (dark, surplus > 0) {
    case (false, false):
      start = (141, 86, 86)
      end = (181, 65, 71)
    case (false, true):
      start = (73, 105, 90)
      end = (35, 115, 78)
    case (true, false):
      start = (224, 174, 172)
      end = (255, 128, 125)
    case (true, true):
      start = (161, 202, 179)
      end = (98, 216, 151)
    }
    // Small menu digits need a little more contrast against a translucent background.
    func channel(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
      let value = (a + (b - a) * intensity) / 255
      guard menu else { return value }
      return dark ? 1 - (1 - value) * 0.88 : value * 0.82
    }
    return NSColor(
      srgbRed: channel(start.0, end.0), green: channel(start.1, end.1),
      blue: channel(start.2, end.2),
      alpha: 1)
  }
}

struct Tray {
  struct Line {
    var key: String, provider: String, text: String, pace: String
    var surplus: Int?
    var fill, marker: Double?
    var warning: Bool
    var tip: String
    var boundary: Date?, moving: Bool
  }
  let lines: [Line]
  let numbers: Bool
  var tooltip: String {
    lines.isEmpty ? "QuotaPace · 点击设置来源" : lines.map(\.tip).joined(separator: "\n")
  }
  init(prefs: Preferences, data: Snapshot, now: Date) {
    numbers = prefs.numbers
    lines = prefs.visible.map { k in
      let g = data.group(k)
      let fable = prefs.usesFable(g)
      let pool = g.pool(now, fable ? "fable/7d" : "7d")
      let mode = prefs.perspective
      let text = percent(mode.value(pool.remaining))
      let pace = mode.pace(pool)
      let weekly = g.weeklyIssues(now)
      let notices =
        fable ? weekly.filter { $0.window == nil } + pool.issues(for: "fable/7d") : weekly
      let issue = data.errors[g.source] ?? notices.first?.message
      let name =
        prefs.sourceName(k) + " · " + prefs.providerName(g.provider) + (fable ? " Fable" : "")
      let tip =
        "\(name)　\(mode.label) \(text)　配速 \(pace)　\(age(g.oldest,now:now))"
        + (issue.map { " · " + $0 } ?? "")
      let dates = pool.rows.compactMap(\.reset)
      let starts = dates.map { $0 - week }.filter { $0 > now }
      return Line(
        key: k, provider: g.provider, text: text, pace: pace, surplus: pool.surplus,
        fill: pool.used,
        marker: pool.tick,
        warning: issue != nil || g.accounts.contains { $0.failed }, tip: tip,
        boundary: (dates + starts).min(), moving: starts.isEmpty)
    }
  }
  func nextChange(after now: Date) -> Date? {
    var when = lines.compactMap(\.boundary).min()
    let pixels = trackWidth * 2
    // Between successive reset boundaries all weekly meters have identical slope.
    for line in lines where line.moving && line.fill != nil {
      guard let k = line.marker, k < 100 else { continue }
      let pos = k * pixels / 100
      let t = now + (pos.rounded() + 0.5 - pos) * week / pixels + 0.05
      when = min(when ?? t, t)
      // The rounded pace can change before the marker moves one display pixel.
      if let fill = line.fill {
        let delta = k - fill
        let crossing = now + max(0, delta.rounded() + 0.5 - delta) * week / 100 + 0.06
        when = min(when ?? crossing, crossing)
      }
    }
    return when
  }
  var signature: String {
    let px = trackWidth * 2
    return (numbers ? "N" : "-")
      + lines.map { l in
        let a = Int(((l.fill ?? -100) * px / 100).rounded())
        let b = Int(((l.marker ?? -100) * px / 100).rounded())
        return "\(l.key):\(l.pace):\(l.surplus ?? 0):\(numbers ? l.text:""):\(a)/\(b)/\(l.warning)"
      }.joined(separator: ";")
  }
  private var logo: CGFloat { lines.count == 3 ? 6 : lines.count == 2 ? 8 : 12 }
  private var trackWidth: CGFloat { 58 }
  private var numericWidth: CGFloat {
    numbers ? (lines.count == 3 ? 24 : lines.count == 2 ? 29 : 35) : 0
  }
  private var paceWidth: CGFloat { lines.count == 3 ? 29 : lines.count == 2 ? 35 : 43 }
  var width: CGFloat { logo + 11 + trackWidth + numericWidth + paceWidth }
  func image() -> NSImage {
    if lines.isEmpty,
      let icon = NSImage(
        systemSymbolName: "slider.horizontal.3", accessibilityDescription: "QuotaPace")
    {
      icon.isTemplate = true
      return icon
    }
    let size = NSSize(width: width, height: 20)
    let im = NSImage(size: size, flipped: true) { rect in
      let count = lines.count
      let step: CGFloat = count == 3 ? 7 : 10
      let h: CGFloat = count == 3 ? 3 : count == 2 ? 4 : 6
      let w = trackWidth
      let x = logo + 7
      let scale = max(1, abs(NSGraphicsContext.current?.cgContext.ctm.a ?? 2))
      func align(_ v: Double) -> CGFloat { (v * scale).rounded() / scale }
      let font = NSFont.monospacedDigitSystemFont(
        ofSize: count == 3 ? 6.4 : count == 2 ? 8 : 10, weight: .semibold)
      let ink = NSColor.labelColor
      func drawText(
        _ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor = .labelColor
      ) {
        let line = NSAttributedString(
          string: s, attributes: [.font: font, .foregroundColor: color])
        line.draw(
          at: NSPoint(x: align(x - line.size().width), y: align(y - line.size().height / 2)))
      }
      NSGraphicsContext.current?.imageInterpolation = .high
      for (i, l) in lines.enumerated() {
        let y = rect.midY + (CGFloat(i) - CGFloat(count - 1) / 2) * step
        let box = NSRect(x: 4, y: y - logo / 2, width: logo, height: logo)
        if let image = Logos.get(l.provider) {
          let context = NSGraphicsContext.current?.cgContext
          if image.isTemplate {
            context?.beginTransparencyLayer(auxiliaryInfo: nil)
            image.draw(
              in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
              hints: nil
            )
            ink.setFill()
            box.fill(using: .sourceIn)
            context?.endTransparencyLayer()
          } else {
            image.draw(
              in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
              hints: nil
            )
          }
        } else {
          drawText(String(l.provider.prefix(1)).uppercased(), box.maxX, y, font)
        }
        let rail = NSRect(x: x, y: align(y - h / 2), width: w, height: h)
        if let fill = l.fill {
          pill(rail, ink.withAlphaComponent(0.21))
          pill(
            NSRect(x: x, y: rail.minY, width: align(w * fill / 100), height: h),
            ink.withAlphaComponent(0.94))
          if let marker = l.marker {
            let m = align(x + w * marker / 100)
            let mh = h + (count == 3 ? 3 : 4)
            NSRect(x: m - 1, y: y - mh / 2, width: 2, height: mh).fill(using: .clear)
            ink.setFill()
            NSRect(x: align(m - 0.5), y: align(y - mh / 2), width: 1, height: mh).fill()
          }
        } else {
          for sx in stride(from: rail.minX, to: rail.maxX - 2, by: 5) {
            pill(
              NSRect(x: sx, y: y - 0.5, width: 3, height: 1), ink.withAlphaComponent(0.52))
          }
        }
        if numbers { drawText(l.text, rect.maxX - 4 - paceWidth, y, font) }
        drawText(l.pace, rect.maxX - 4, y, font, paceInk(l.surplus, menu: true))
        if l.warning { pill(NSRect(x: rect.maxX - 2.8, y: y - 1, width: 2, height: 2), ink) }
      }
      return true
    }
    // A template would collapse every pace to the menu bar's single foreground color.
    im.isTemplate = false
    im.cacheMode = .never
    return im
  }
}
