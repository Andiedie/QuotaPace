import AppKit

enum Disclosure: Hashable {
    case provider(String)
    case calendar
    case account(String, String)
    var parent: Disclosure? {
        if case .account(let key, _) = self { return .provider(key) }
        return nil
    }
    var scope: Scope {
        switch self {
        case .calendar: return .all
        case .provider(let key): return .provider(key)
        case .account(let key, let id): return .account(key, id)
        }
    }
}
enum Action: Equatable {
    case toggle(Disclosure)
    case toggleEmails
    case settings
    case refresh(Scope)
    case quit
}
final class CommitButton: NSButton {
    private let save: () -> Void
    init(frame: NSRect, save: @escaping () -> Void) {
        self.save = save
        super.init(frame: frame)
        title = "保存"
        bezelStyle = .rounded
        keyEquivalent = "\r"
        target = self
        action = #selector(commit)
    }
    @objc private func commit() { save() }
    required init?(coder: NSCoder) { fatalError() }
}

final class RefreshThreshold: NSTextField {
    init(_ parent: NSView, value: Int) {
        super.init(frame: NSRect(x: 111, y: 15, width: 68, height: 28))
        parent.text("账号状态超过", 16, 21, 90, 14, .medium)
        parent.text("分钟时刷新", 189, 21, 110, 14, .medium)
        bezelStyle = .roundedBezel
        alignment = .center
        font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        setAccessibilityLabel("账号状态超过多少分钟时刷新")
        stringValue = String(value)
        placeholderString = "30"
        parent.addSubview(self)
    }
    required init?(coder: NSCoder) { fatalError() }
    var minutes: Int? {
        let value = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.allSatisfy({ (48...57).contains($0) }), let minutes = Int(value),
              Preferences.staleRange.contains(minutes) else { return nil }
        return minutes
    }
    static let invalid = "请输入 1–1440 分钟的整数。"
}
class TapButton: NSButton {
    var tapped: (() -> Void)?
    @objc func performTap() { tapped?() }
    init(
        _ frame: NSRect, title: String = "", icon: String? = nil, help: String? = nil, blue: Bool = false,
        size: CGFloat = 13, action: @escaping () -> Void
    ) {
        super.init(frame: frame)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        self.title = title
        self.font = .systemFont(ofSize: size, weight: .medium)
        contentTintColor = blue ? .controlAccentColor : .secondaryLabelColor
        if let icon {
            image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(
                .init(pointSize: size, weight: .medium))
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        if let help {
            toolTip = help
            setAccessibilityLabel(help)
        }
        self.target = self
        self.action = #selector(performTap)
        tapped = action
        focusRingType = .exterior
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil))
    }
    private(set) var hovering = false
    var radius: CGFloat = 7
    weak var excluded: NSButton?
    private func setHover(_ show: Bool) {
        guard show != hovering else { return }
        hovering = show
        needsDisplay = true
    }
    private func moved(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        setHover(
            isEnabled && visibleRect.contains(p) && !(excluded?.frame.contains(convert(p, to: superview)) ?? false)
        )
    }
    override func mouseEntered(with e: NSEvent) { moved(e) }
    override func mouseMoved(with e: NSEvent) { moved(e) }
    override func mouseExited(with e: NSEvent) { setHover(false) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setHover(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (isHighlighted || hovering) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.145 : 0.078).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        guard let icon = image, imagePosition != .imageOnly, !title.isEmpty, let font else {
            super.draw(dirtyRect)
            return
        }
        let tint = isEnabled ? (contentTintColor ?? .labelColor) : .disabledControlTextColor
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: tint]
        let size = (title as NSString).size(withAttributes: attrs)
        let symbol = icon.withSymbolConfiguration(.init(paletteColors: [tint])) ?? icon
        let origin = floor((bounds.width - size.width - symbol.size.width - 4) / 2)
        let rect = NSRect(
            x: origin, y: round(bounds.midY - symbol.size.height / 2), width: symbol.size.width,
            height: symbol.size.height)
        symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        (title as NSString).draw(
            at: NSPoint(x: rect.maxX + 4, y: round(bounds.midY - size.height / 2)), withAttributes: attrs)
    }
    required init?(coder: NSCoder) { fatalError() }
}
// One overlay covers the complete logical row. A refresh button, when present,
// is placed above it and keeps its own target, tracking and accessibility label.
final class RowButton: TapButton {
    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled && (isHighlighted || hovering) else { return }
        NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.094 : 0.048).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}
extension NSView {
    @discardableResult func rowAction(
        _ rect: NSRect, _ hint: String, excluding refresh: NSButton? = nil, _ block: @escaping () -> Void
    ) -> RowButton {
        let b = RowButton(rect, help: hint, action: block)
        b.excluded = refresh
        addSubview(b)
        b.radius = 10
        if let refresh { addSubview(refresh, positioned: .above, relativeTo: b) }
        return b
    }
}
final class Choice: NSPopUpButton {
    var pick: ((Int) -> Void)?
    init(_ frame: NSRect, items: [String], current: Int, help: String, _ change: @escaping (Int) -> Void) {
        super.init(frame: frame, pullsDown: false)
        addItems(withTitles: items)
        selectItem(at: current)
        font = .systemFont(ofSize: 12)
        controlSize = .small
        target = self
        action = #selector(choose)
        pick = change
        toolTip = help
        setAccessibilityLabel(help)
    }
    @objc func choose() { pick?(indexOfSelectedItem) }
    required init?(coder: NSCoder) { fatalError() }
}
extension DisplayTheme {
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}
enum Palette {
    static let paper = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.115, green: 0.12, blue: 0.135, alpha: 1) : .white
    }
    static let fill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.9, green: 0.91, blue: 0.92, alpha: 1)
            : NSColor(srgbRed: 0.22, green: 0.23, blue: 0.25, alpha: 1)
    }
}
final class Surface: NSView {
    override var isFlipped: Bool { true }
    var bg: NSColor?
    var corner: CGFloat = 0
    var border: NSColor?
    override func draw(_ dirtyRect: NSRect) {
        if let bg {
            bg.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: corner, yRadius: corner).fill()
        }
        if let border {
            border.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: corner, yRadius: corner).stroke()
        }
    }
}
// A passive list item highlights under the pointer without offering a button action.
final class HoverRow: NSView {
    override var isFlipped: Bool { true }
    private var hovered = false { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        guard hovered else { return }
        NSColor.labelColor.withAlphaComponent(0.048).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }
}
final class Meter: NSView {
    var used: Double?, tick: Double?, cap: Double?
    var windowKey: String?
    private func mark(_ fraction: Double, on track: NSRect, width: CGFloat, inset: CGFloat, color: NSColor) {
        let half = width / 2
        let x = ((track.minX + track.width * fraction / 100) * 2).rounded() / 2
        let rect = NSRect(
            x: min(max(0, x - half), bounds.width - width), y: inset, width: width,
            height: bounds.height - 2 * inset)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: half, yRadius: half).fill()
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 4)
        let dark = NSColor.labelColor
        if let used {
            pill(r, dark.withAlphaComponent(0.125))
            pill(
                NSRect(x: r.minX, y: r.minY, width: r.width * used / 100, height: r.height),
                Palette.fill)
            if let tick {
                mark(tick, on: r, width: 3, inset: 0, color: Palette.paper)
                mark(tick, on: r, width: 1.5, inset: 0.5, color: dark.withAlphaComponent(0.73))
            }
        } else {
            for x in stride(from: r.minX, to: r.maxX - 5, by: 9) {
                pill(NSRect(x: x, y: r.midY - 1, width: 5, height: 2), .tertiaryLabelColor)
            }
        }
        if let cap {
            let violet =
                effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.66, green: 0.59, blue: 1, alpha: 1)
                : NSColor(srgbRed: 0.32, green: 0.24, blue: 1, alpha: 1)
            mark(cap, on: r, width: 3, inset: 0, color: violet)
        }
    }
}
extension NSView {
    @discardableResult func text(
        _ value: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ size: CGFloat = 13,
        _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor, _ align: NSTextAlignment = .left,
        _ digits: Bool = false
    ) -> NSTextField {
        let label = NSTextField(labelWithString: value)
        label.font =
            digits
            ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        label.alignment = align
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.frame = NSRect(x: x - 2, y: y, width: width + 4, height: ceil(size * 1.48) + 2)
        if label.intrinsicContentSize.width > width + 4 { label.toolTip = value }
        addSubview(label)
        return label
    }
    @discardableResult func identity(
        _ name: String, _ detail: String?, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
        _ size: CGFloat = 13, _ muted: NSColor = .secondaryLabelColor
    ) -> NSTextField {
        let value = NSMutableAttributedString(
            string: name,
            attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ])
        if let detail, !detail.isEmpty {
            value.append(
                NSAttributedString(
                    string: "  " + detail,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: size, weight: .regular),
                        .foregroundColor: muted,
                    ]))
        }
        let label = NSTextField(labelWithAttributedString: value)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.frame = NSRect(x: x - 2, y: y, width: width + 4, height: ceil(size * 1.48) + 2)
        label.toolTip = [name, detail].compactMap { $0 }.joined(separator: "  ")
        addSubview(label)
        return label
    }
    @discardableResult func button(
        _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ title: String = "", _ icon: String? = nil,
        _ help: String? = nil, blue: Bool = false, h: CGFloat = 26, size: CGFloat = 13,
        _ block: @escaping () -> Void
    ) -> TapButton {
        let b = TapButton(
            NSRect(x: x, y: y, width: width, height: h), title: title, icon: icon, help: help, blue: blue,
            size: size, action: block)
        addSubview(b)
        return b
    }
    func line(_ y: CGFloat, _ pad: CGFloat = 0) {
        let sep = Surface(frame: NSRect(x: pad, y: y, width: bounds.width - pad * 2, height: 0.5))
        sep.bg = .separatorColor
        addSubview(sep)
    }
    func brandMark() {
        let path = Bundle.main.path(forResource: "QuotaPace", ofType: "icns")
            ?? FileManager.default.currentDirectoryPath + "/Resources/QuotaPace.icns"
        let icon = NSImageView(frame: NSRect(x: 15, y: 11, width: 30, height: 30))
        icon.image = NSImage(contentsOfFile: path) ?? NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        addSubview(icon)
        text("QuotaPace", 51, 16, 108, 16, .semibold)
    }
    func logo(_ p: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
        if let im = Logos.get(p, color: true) {
            let v = NSImageView(frame: NSRect(x: x, y: y, width: size, height: size))
            v.image = im
            v.imageScaling = .scaleProportionallyUpOrDown
            if im.isTemplate {
                v.contentTintColor =
                    p == "claude" ? NSColor(srgbRed: 0.8, green: 0.37, blue: 0.2, alpha: 1) : .labelColor
            }
            v.setAccessibilityElement(false)
            addSubview(v)
        } else {
            text(String(brand(p).prefix(1)), x, y, size, size * 0.8, .semibold, .labelColor, .center)
        }
    }
    func track(
        _ pool: Pool, _ y: CGFloat, _ h: CGFloat = 8, _ pad: CGFloat = 18, trailing: CGFloat? = nil,
        mode: Perspective = .remaining, accountWindow: String? = nil
    ) {
        let bar = Meter(
            frame: NSRect(x: pad - 1, y: y, width: bounds.width - pad - (trailing ?? pad) + 2, height: h + 8))
        bar.used = pool.used
        bar.tick = pool.tick
        bar.windowKey = accountWindow
        // Account tracks span the original allowance; the percentage and pace use the same scale.
        let progress = accountWindow == nil ? nil : pool.rawProgress
        if let progress {
            if let row = pool.rows.first, let cap = row.cap, cap > 0, cap < 100 { bar.cap = cap }
            bar.used = progress.used
            bar.tick = progress.expectedUsed
        }
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.image)
        let limit = bar.cap.map { "，上限 " + percent($0, precise: true) } ?? ""
        let shown = progress?.value(mode) ?? mode.value(pool.remaining)
        let pace = progress?.pace(mode) ?? mode.pace(pool)
        bar.setAccessibilityLabel(
            (accountWindow.map { $0 + " " } ?? "")
                + "\(mode.label) \(percent(shown))，配速 \(pace)" + limit)
        addSubview(bar)
    }
    func pillBack(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        let shape = Surface(frame: NSRect(x: x, y: y, width: width, height: height))
        shape.bg = NSColor.labelColor.withAlphaComponent(0.048)
        shape.corner = 9
        addSubview(shape)
    }
}