import SwiftUI
import WidgetKit
import AppIntents

enum SourceChoice: String, AppEnum {
    case automatic, claude, codex, gemini, opencodeGo = "opencode-go"
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "供应商"
    static var caseDisplayRepresentations: [SourceChoice: DisplayRepresentation] = [
        .automatic: "自动 / 留空", .claude: "Claude", .codex: "Codex", .gemini: "Gemini",
        .opencodeGo: "OpenCode Go",
    ]
    var provider: Provider? { Provider(rawValue: rawValue) }
}

enum ViewChoice: String, AppEnum {
    case used, left
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "额度视角"
    static var caseDisplayRepresentations: [ViewChoice: DisplayRepresentation] = [.used: "已用", .left: "剩余"]
    var mode: Mode { self == .used ? .used : .left }
}

struct QuotaConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "每周额度"
    static var description = IntentDescription("按顺序最多显示三家供应商；三个槽位都选自动时按服务顺序显示。")
    // Keep `source` as the first slot so existing widget configurations retain their choice.
    @Parameter(title: "第 1 家", default: .automatic) var source: SourceChoice
    @Parameter(title: "第 2 家", default: .automatic) var second: SourceChoice
    @Parameter(title: "第 3 家", default: .automatic) var third: SourceChoice
    @Parameter(title: "视角", default: .used) var perspective: ViewChoice

    var providers: [Provider] {
        var selected = [Provider]()
        for choice in [source, second, third] {
            guard let provider = choice.provider, !selected.contains(provider) else { continue }
            selected.append(provider)
        }
        return Array(selected.prefix(3))
    }
}

struct QuotaEntry: TimelineEntry {
    let date: Date
    let configuration: QuotaConfiguration
    let snapshot: Snapshot?
    let connected: Bool
    var syncNotice: String?
}

struct QuotaTimeline: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry {
        QuotaEntry(date: .now, configuration: QuotaConfiguration(), snapshot: nil, connected: false)
    }

    func snapshot(for configuration: QuotaConfiguration, in context: Context) async -> QuotaEntry {
        entry(configuration, at: .now)
    }

    private func entry(_ configuration: QuotaConfiguration, at date: Date) -> QuotaEntry {
        let store = SharedStore.live
        return QuotaEntry(date: date, configuration: configuration, snapshot: store.snapshot(), connected: (try? store.session()) != nil)
    }

    func timeline(for configuration: QuotaConfiguration, in context: Context) async -> Timeline<QuotaEntry> {
        // All instances share one fetch. Reloading after a manual sync reuses that snapshot.
        let connected = (try? SharedStore.live.session()) != nil
        var notice: String?
        if connected {
            do { _ = try await Repository.shared.sync(minimumAge: 15 * 60) }
            catch ServiceError.expired { notice = "连接已失效，请重新连接" }
            catch ServiceError.forbidden { notice = "当前连接无权查看额度" }
            catch { notice = "同步失败，轻点查看" }
        }
        let now = Date()
        var first = entry(configuration, at: now)
        first.syncNotice = notice
        let changes = first.snapshot?.summary.transitions(from: now) ?? []
        let future = changes.map { QuotaEntry(date: $0, configuration: configuration, snapshot: first.snapshot, connected: first.connected) }
        let due = now.addingTimeInterval(Summary.widgetRefreshInterval)
        let reset = first.snapshot?.summary.pools.compactMap(\.nextResetAt).filter { $0 > now }.min()
        return Timeline(entries: [first] + future, policy: .after(min(due, reset ?? due)))
    }
}

struct QuotaWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: QuotaEntry
    private var mode: Mode { entry.configuration.perspective.mode }
    private var selected: [Provider] { entry.configuration.providers }
    private var pools: [Pool] { entry.snapshot?.summary.displayPools(selected: selected) ?? [] }
    private var offline: Bool { entry.snapshot?.offline == true }

    var body: some View {
        Group {
            if family == .systemSmall {
                if pools.count > 1 {
                    compactSmall
                } else if let pool = pools.first {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 3) {
                            BrandTitle(compact: true)
                            if offline { Image(systemName: "icloud.slash").foregroundStyle(.orange).accessibilityLabel("离线") }
                        }
                        PoolRow(pool: pool, mode: mode, now: entry.date, layout: .small)
                    }.widgetURL(Route.pool(pool.id).url)
                } else {
                    VStack(alignment: .leading) {
                        BrandTitle(compact: true)
                        empty.frame(maxHeight: .infinity)
                    }.frame(maxWidth: .infinity, alignment: .leading).widgetURL(Route.overview.url)
                }
            } else {
                VStack(spacing: 0) {
                    header
                    if pools.isEmpty { empty.frame(maxHeight: .infinity) }
                    ForEach(pools) { pool in
                        if family == .systemLarge { Divider() }
                        Link(destination: Route.pool(pool.id).url) {
                            PoolRow(pool: pool, mode: mode, now: entry.date, layout: family == .systemMedium ? .medium : .large)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                        }
                    }
                }.widgetURL(Route.overview.url)
            }
        }
        .containerBackground(.background, for: .widget)
        .privacySensitive()
    }

    // Small widgets with two or three providers drop pace, reset and reading time so every
    // selected row remains legible. ViewThatFits keeps fewer rows at large text sizes.
    private var compactSmall: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                BrandTitle(compact: true)
                if offline { Image(systemName: "icloud.slash").foregroundStyle(.orange).accessibilityLabel("离线") }
                Spacer(minLength: 0)
            }
            ViewThatFits(in: .vertical) {
                compactRows(Array(pools.prefix(3)))
                compactRows(Array(pools.prefix(2)))
                compactRows(Array(pools.prefix(1)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(Route.overview.url)
    }

    private func compactRows(_ rows: [Pool]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows) { pool in
                Link(destination: Route.pool(pool.id).url) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 3) {
                            Image(pool.id.asset).renderingMode(pool.id == .codex ? .template : .original)
                                .resizable().scaledToFit().foregroundStyle(.primary)
                                .frame(width: 11, height: 11).accessibilityHidden(true)
                            Text(pool.id.title).font(.caption2.weight(.semibold))
                                .lineLimit(1).minimumScaleFactor(0.55)
                            Spacer(minLength: 2)
                            Text(verbatim: "\(mode.rawValue) \(mode.percent(pool.usedPct, estimated: pool.isEstimated))")
                                .font(.caption2.weight(.semibold)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.65)
                        }
                        UsageBar(used: pool.usedPct, expected: pool.expectedUsedPct, thickness: 3)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 2) {
            Link(destination: Route.overview.url) {
                HStack {
                    BrandTitle(compact: true)
                    Spacer(minLength: 2)
                    if offline { Text("离线").font(.caption).foregroundStyle(.orange) }
                    if let oldest = pools.compactMap(\.observedAt).min() {
                        Text("最早 \(Stamp.time(oldest, now: entry.date))").font(.caption).foregroundStyle(.secondary)
                    }
                }.lineLimit(1).minimumScaleFactor(0.7).contentShape(Rectangle())
            }
            if entry.connected {
                Button(intent: SyncIntent()) {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.teal)
                        .frame(width: 40, height: family == .systemLarge ? 44 : 32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("同步")
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 5) {
            if let notice = entry.syncNotice { Text(notice) }
            else if !entry.connected { Text("连接服务器") }
            else if !selected.isEmpty && entry.snapshot != nil { Text("请长按重新选择供应商") }
            else { Text("暂无读数，轻点查看") }
        }.font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
}

@main struct QuotaPaceWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "QuotaPace", intent: QuotaConfiguration.self, provider: QuotaTimeline()) { entry in
            QuotaWidgetView(entry: entry)
        }
        .configurationDisplayName("QuotaPace 周额度")
        .description("查看配速、最近读数和下次重置。轻点供应商打开明细。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
