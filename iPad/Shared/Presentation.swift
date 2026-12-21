#if os(iOS)
import SwiftUI

struct BrandTitle: View {
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 5 : 10) {
            Image("QuotaPaceLogo").resizable()
                .frame(width: compact ? 17 : 30, height: compact ? 17 : 30)
                .clipShape(RoundedRectangle(cornerRadius: compact ? 4 : 7, style: .continuous))
                .accessibilityHidden(true)
            Text("QuotaPace").font(compact ? .caption.bold() : .title3.bold())
                .lineLimit(1).minimumScaleFactor(0.75)
        }.accessibilityAddTraits(.isHeader)
    }
}

struct ProviderTitle: View {
    let provider: Provider
    var size: CGFloat = 18
    var body: some View {
        HStack(spacing: 7) {
            Image(provider.asset).renderingMode(provider == .codex ? .template : .original)
                .resizable().scaledToFit().foregroundStyle(.primary)
                .frame(width: size, height: size).accessibilityHidden(true)
            Text(provider.title).fontWeight(.semibold)
        }.accessibilityElement(children: .combine)
    }
}

struct UsageBar: View {
    let used: Double?
    var expected: Double? = nil
    var cap: Double? = nil
    var thickness: CGFloat = 7

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color(.tertiarySystemFill))
                if let used {
                    Capsule().fill(Color(.label).opacity(0.82)).frame(width: width * fraction(used))
                }
                if let expected { marker(expected, width, .secondary) }
                if let cap, cap < 100 { marker(cap, width, .purple) }
            }
            .frame(height: thickness).position(x: width / 2, y: (thickness + 8) / 2)
        }
        .frame(height: thickness + 8).accessibilityHidden(true)
    }

    private func fraction(_ value: Double) -> CGFloat { CGFloat(min(max(value, 0), 100) / 100) }
    private func marker(_ value: Double, _ width: CGFloat, _ color: Color) -> some View {
        Capsule().fill(color).frame(width: 2, height: thickness + 7)
            .background(.background, in: Capsule().inset(by: -1))
            .offset(x: max(0, width - 2) * fraction(value))
    }
}

struct Pace: View {
    let pool: Pool
    let mode: Mode
    private var tint: Color {
        let pace = pool.paceUsedPp?.rounded() ?? 0
        return pace == 0 ? .secondary : (pace > 0 ? .red : .green)
    }
    var body: some View {
        if let delta = pool.paceUsedPp {
            Text(mode.pace(delta)).fontWeight(.semibold).foregroundStyle(tint)
                .monospacedDigit().accessibilityLabel(pool.paceText)
        }
    }
}

struct QuotaValue: View {
    let mode: Mode
    let used: Double?
    let estimated: Bool
    let font: Font

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(mode.rawValue).font(.caption).foregroundStyle(.secondary)
            Text(mode.percent(used, estimated: estimated)).font(font).monospacedDigit()
        }.lineLimit(1).accessibilityElement(children: .combine)
    }
}

struct ReadingTime: View {
    let pool: Pool
    let now: Date

    var compact = false
    var body: some View {
        if compact {
            Text(pool.readingTime(at: now))
                .foregroundStyle(pool.warning(at: now) == nil ? Color.secondary : .orange)
        } else if let age = pool.measurement(at: now) {
            Text(age).foregroundStyle(.secondary)
        }
    }
}

enum PoolLayout { case sidebar, small, medium, large }

struct PoolRow: View {
    let pool: Pool
    let mode: Mode
    let now: Date
    let layout: PoolLayout
    private var reading: some View {
        let size: Font.TextStyle = layout == .small ? .title2 : (layout == .medium ? .body : .title3)
        return QuotaValue(mode: mode, used: pool.usedPct, estimated: pool.isEstimated,
                          font: .system(size, design: .rounded, weight: .bold))
    }
    private var bar: some View { UsageBar(used: pool.usedPct, expected: pool.expectedUsedPct) }
    private var pace: some View { Pace(pool: pool, mode: mode).font(.subheadline) }

    var body: some View {
        Group {
            if layout == .medium {
                HStack(spacing: 6) {
                    ProviderTitle(provider: pool.id).frame(width: 82, alignment: .leading)
                    if let warning = pool.warning(at: now) {
                        VStack(spacing: 0) {
                            Text(warning).font(.caption)
                            if let age = pool.reusedAge(at: now) { Text(age).font(.caption2) }
                        }.foregroundStyle(.orange).frame(maxWidth: .infinity)
                    } else { bar }
                    reading.frame(width: 82, alignment: .trailing)
                    pace.frame(width: 44, alignment: .trailing)
                }
            } else {
                VStack(alignment: .leading, spacing: layout == .small ? 3 : 6) {
                    HStack {
                        ProviderTitle(provider: pool.id)
                        Spacer(minLength: 2)
                        if layout == .small { pace }
                        else { reading }
                    }
                    if layout == .small { reading }
                    bar
                    HStack(spacing: 6) {
                        if let date = pool.nextResetAt, date > now {
                            Text(mode.reset(at: date, recovery: pool.recoveryPp, now: now)).foregroundStyle(.secondary)
                        }
                        if layout != .small { Spacer(minLength: 3); pace }
                    }.font(.caption)
                    ReadingTime(pool: pool, now: now, compact: true).font(.caption)
                }
            }
        }
        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.72)
        .frame(maxWidth: .infinity).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
#endif