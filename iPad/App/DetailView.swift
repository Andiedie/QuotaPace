import SwiftUI

struct DetailView: View {
    @ObservedObject var model: Dashboard
    let pool: Pool
    let mode: Mode
    var back: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            ProviderHeader(provider: pool.id, back: back)
            Divider()
            GeometryReader { proxy in
                let wide = proxy.size.width >= 625 && typeSize <= .xLarge
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 60)) { tick in
                        DetailContent(model: model, pool: pool, mode: mode, wide: wide, now: tick.date)
                            .frame(minHeight: proxy.size.height, alignment: .top)
                    }
                }.refreshable { await model.sync() }
            }
        }
    }
}

struct ProviderHeader: View {
    let provider: Provider
    let back: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            if let back {
                Button(action: back) {
                    Label("概览", systemImage: "chevron.left").frame(minWidth: 44, minHeight: 44)
                }.accessibilityIdentifier("overview-back")
            }
            ProviderTitle(provider: provider, size: 24).font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }.padding(.horizontal, 18).frame(minHeight: 52)
            .background(.background).accessibilityIdentifier("provider-header")
    }
}

private extension VerticalAlignment {
    enum QuotaTrack: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }
    static let quotaTrack = VerticalAlignment(QuotaTrack.self)
}

struct DetailContent: View {
    @ObservedObject var model: Dashboard
    let pool: Pool
    let mode: Mode
    let wide: Bool
    let now: Date
    private var detail: Details? { model.currentDetail(pool.id, at: now) }
    private var hasFable: Bool { pool.id == .claude && detail?.hasFable == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WeeklyReading(pool: pool, mode: mode, now: now, count: nil,
                          heading: hasFable ? "通用周额度" : "周额度")
            if hasFable, let detail {
                FableReading(detail: detail, mode: mode, now: now)
            }
            if let error = model.detailErrors[pool.id] {
                Text(error).font(.callout).foregroundStyle(.orange)
            }
            if let detail {
                accountsSection(detail)
            } else if let last = model.snapshot?.receivedAt, now.timeIntervalSince(last) >= 86400 {
                Text("超过一天未同步，请重新同步以查看明细。").foregroundStyle(.secondary)
            } else if model.detailErrors[pool.id] == nil {
                PageProgress(message: "正在加载账号明细…")
            }
            VStack(alignment: .leading, spacing: 6) { forecast }
        }.frame(maxWidth: 900, alignment: .leading).padding(.horizontal, wide ? 28 : 16)
            .padding(.vertical, 16).frame(maxWidth: .infinity)
    }

    private struct AccountRow: Identifiable {
        let id, name: String
        let remark, address: String?
        let account: Details.Account
    }

    @ViewBuilder private func accountsSection(_ detail: Details) -> some View {
        let accounts = detail.accounts.enumerated().map { index, account in
            let displayName = model.showsEmail ? account.displayName : "账号 \(index + 1)"
            let remark = model.showsEmail ? account.remarkText : nil
            let address = model.showsEmail ? account.addressText : nil
            let key = account.accountKey.map { "key/" + $0 } ?? "\(index)/\(account.label)"
            return AccountRow(id: "\(pool.id.rawValue)/\(key)", name: displayName,
                              remark: remark, address: address, account: account)
        }
        if let wallet = detail.wallet {
            WalletLabel(wallet: wallet, now: now, accounts: detail.accounts, total: true)
        }
        if !accounts.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("账号明细").font(.headline).padding(.bottom, 10)
                Divider()
                ForEach(accounts) { row in
                    accountView(row)
                    Divider()
                }
            }
        } else if model.session?.scopes.contains("detail") == true {
            Text("暂无账号明细").foregroundStyle(.secondary)
        } else { Text("未授权查看账号明细").foregroundStyle(.secondary) }
        if let wallet = detail.wallet {
            let owners = accounts.compactMap { row in row.account.wallet.map { (name: row.name, wallet: $0) } }
            let cards = wallet.cards(by: owners, at: now)
            if !cards.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("重置卡").font(.headline)
                    ForEach(Array(cards.enumerated()), id: \.offset) { index, card in
                        walletLine(card.owner ?? "重置卡 \(index + 1)") { WalletExpiry(date: card.date, now: now) }
                    }
                }
            }
        }
    }

    private func accountView(_ row: AccountRow) -> some View {
        let account = row.account
        let key = row.id
        let open = model.expanded.contains(key)
        let plan = account.plan.replacingOccurrences(of: "-", with: " ").capitalized
        let name = accountName(row)
        let tier = Text(verbatim: plan).font(.subheadline).foregroundStyle(.secondary)
        let layout = wide ? AnyLayout(HStackLayout(alignment: .quotaTrack, spacing: 16))
                          : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if open { model.expanded.remove(key) } else { model.expanded.insert(key) }
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { name.fixedSize(); tier.fixedSize() }
                            VStack(alignment: .leading, spacing: 4) { name; tier }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.bold())
                            .foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
                    }
                    layout {
                        ForEach(Array(account.windows.enumerated()), id: \.offset) { _, window in
                            reading(window, in: account)
                        }
                    }
                    if let note = account.notice(at: now) {
                        Text(verbatim: note).font(.footnote).foregroundStyle(.orange)
                    }
                    if let wallet = account.wallet { WalletLabel(wallet: wallet, now: now) }
                }.multilineTextAlignment(.leading).foregroundStyle(.primary)
                    .padding(.vertical, 14).padding(.horizontal, 8).frame(minHeight: 60)
                    .contentShape(Rectangle()).accessibilityElement(children: .combine)
            }.buttonStyle(ReadingButtonStyle()).accessibilityValue(open ? "已展开" : "已收起")
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    if let observed = account.observedAt, !account.usesPreviousReading {
                        Text("更新于 \(Stamp.time(observed, now: now))").foregroundStyle(.secondary)
                    }
                    if account.windows.isEmpty { Text("暂无适用窗口").foregroundStyle(.secondary) }
                    ForEach(Array(account.windows.enumerated()), id: \.offset) { _, window in
                        let expected = window.displayExpected.map { " · 匀速应使用 \(Mode.used.percent($0))" } ?? ""
                        Text(
                            verbatim: window.usesEffective
                                ? "\(window.title)\(expected)"
                                : "\(window.title) · 上限 \(Mode.used.percent(window.capPct))" + expected
                        )
                    }
                    if let wallet = account.wallet {
                        ForEach(Array(wallet.dated(at: now).enumerated()), id: \.offset) { index, date in
                            walletLine("重置卡 \(index + 1)") { WalletExpiry(date: date, now: now) }
                        }
                    }
                }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 12)
            }
        }
    }

    private func reading(_ window: Details.Window, in account: Details.Account) -> some View {
        let title = Text(window.title).fontWeight(.semibold)
        let rate = Text(window.weight.map { "\($0.formatted())×" } ?? "—").font(.caption).foregroundStyle(.secondary)
        let value = QuotaValue(mode: mode, used: window.displayUsed, estimated: window.estimated, font: .subheadline.bold())
        let reset = window.resetAt.map { date in
            Text(date > now ? "\(Stamp.time(date, now: now)) 重置" : "重置待读").foregroundStyle(.secondary)
        }
        let pace = window.pace.map { delta in
            Text(mode.pace(delta)).fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(delta.rounded() == 0 ? Color.secondary : (delta > 0 ? .red : .green))
        }
        return VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { title.fixedSize(); rate.fixedSize(); Spacer(minLength: 0); value.fixedSize() }
                VStack(alignment: .leading, spacing: 4) { HStack { title; rate }; value }
            }
            UsageBar(used: window.displayUsed, expected: window.displayExpected, cap: window.displayCap, thickness: 5)
                .alignmentGuide(.quotaTrack) { $0[VerticalAlignment.center] }
            if let reset {
                ViewThatFits(in: .horizontal) {
                    HStack { reset.fixedSize(); Spacer(minLength: 0); pace.fixedSize() }
                    VStack(alignment: .leading, spacing: 4) { reset; pace }
                }.font(.caption)
            }
            if let note = window.notice(in: account) {
                Text(verbatim: note).font(.caption).foregroundStyle(note == "尚未使用" ? Color.secondary : .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    // Keep long addresses intact when they wrap, including in the wallet.
    private func accountName(_ displayName: String) -> some View {
        Text(verbatim: displayName).typesettingLanguage(Locale.Language(identifier: "zxx"))
            .privacySensitive().fixedSize(horizontal: false, vertical: true)
    }

    private func accountName(_ row: AccountRow) -> some View {
        let text: Text
        if let remark = row.remark, let address = row.address {
            text = Text(verbatim: remark).fontWeight(.semibold)
                + Text("  ")
                + Text(verbatim: address).fontWeight(.regular).foregroundColor(.secondary)
        } else if let remark = row.remark {
            text = Text(verbatim: remark).fontWeight(.semibold)
        } else {
            text = Text(verbatim: row.name).fontWeight(.semibold)
        }
        return text.typesettingLanguage(Locale.Language(identifier: "zxx"))
            .privacySensitive().fixedSize(horizontal: false, vertical: true)
    }

    private func walletLine<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        let name = accountName(label)
        let reading = value().monospacedDigit()
        return ViewThatFits(in: .horizontal) {
            HStack { name.fixedSize(); Spacer(minLength: 8); reading.fixedSize() }
            VStack(alignment: .leading, spacing: 4) { name; reading }
        }.frame(maxWidth: .infinity, alignment: .leading).font(.subheadline).padding(.vertical, 4)
            .fixedSize(horizontal: false, vertical: true).privacySensitive().accessibilityElement(children: .combine)
    }

    @ViewBuilder private var forecast: some View {
        Button { model.route = .calendar } label: {
            HStack {
                Text("七天重置预测").font(.headline)
                Spacer()
                Text("全部供应商").font(.subheadline)
                Image(systemName: "chevron.right").font(.caption)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
        if hasFable { Text("通用").font(.subheadline.bold()) }
        EventsView(model: model, mode: mode, now: now, provider: pool.id)
        if hasFable, let fable = detail?.fable {
            Text("Fable").font(.subheadline.bold()).padding(.top, 6)
            EventsView(model: model, mode: mode, now: now, provider: .claude, fableForecast: fable.forecast)
        }
    }
}

struct CalendarView: View {
    @ObservedObject var model: Dashboard
    let mode: Mode
    var body: some View {
        if model.busy && model.forecast == nil && model.forecastError == nil {
            PageProgress(message: "正在加载重置预测…")
        } else {
            ScrollView {
                TimelineView(.periodic(from: .now, by: 60)) { tick in
                    VStack(alignment: .leading, spacing: 12) {
                        Text("七天重置预测").font(.title2.bold())
                        EventsView(model: model, mode: mode, now: tick.date)
                    }.frame(maxWidth: 760, alignment: .leading).padding(24).frame(maxWidth: .infinity)
                }
            }.refreshable { await model.sync() }
        }
    }
}

struct EventsView: View {
    @ObservedObject var model: Dashboard
    let mode: Mode
    let now: Date
    var provider: Provider? = nil
    var limit: Int? = nil
    var fableForecast: Forecast? = nil

    private var usage: [Double?] {
        if fableForecast != nil {
            guard let fable = model.currentDetail(.claude, at: now)?.fable else { return [] }
            return [fable.estimated == true ? nil : fable.usedPct]
        }
        return model.pools.filter { provider == nil || provider == $0.id }.map {
            $0.isEstimated || $0.status == .auth || $0.status == .missing ? nil : $0.usedPct
        }
    }

    var body: some View {
        let source = fableForecast ?? model.forecast
        let issue = fableForecast == nil ? model.forecastError : nil
        let events = source?.upcoming(at: now, provider: provider) ?? []
        VStack(alignment: .leading, spacing: 4) {
            if let issue { Text(issue).font(.footnote).foregroundStyle(.orange) }
            if events.isEmpty {
                if model.busy { ProgressView() }
                else if issue == nil && model.message == nil {
                    Text(source == nil ? "暂无预测数据" : Forecast.emptyText(usage: usage)).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(events.prefix(limit ?? events.count).enumerated()), id: \.offset) { _, event in
                if provider == nil {
                    Button { model.route = .pool(event.id) } label: { row(event) }.buttonStyle(.plain)
                } else {
                    row(event)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ event: Forecast.Event) -> some View {
        let time = Text(Stamp.time(event.at, now: now)).foregroundStyle(.secondary).monospacedDigit()
        let title = provider == nil ? ProviderTitle(provider: event.id, size: 16) : nil
        let change = Text(mode.recovery(event.recoveryPp)).monospacedDigit().fontWeight(.semibold)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { time.fixedSize(); title.fixedSize(); Spacer(minLength: 0); change.fixedSize() }
            VStack(alignment: .leading, spacing: 4) {
                HStack { title; Spacer(); change.fixedSize() }
                time
            }.padding(.vertical, 6)
        }.font(.subheadline).frame(maxWidth: .infinity, minHeight: provider == nil ? 44 : 34, alignment: .leading)
            .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}