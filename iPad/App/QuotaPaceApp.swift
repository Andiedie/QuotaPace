import SwiftUI
import WidgetKit

@main struct QuotaPaceApp: App {
    @StateObject private var model = Dashboard()
    @AppStorage("appearance") private var appearance: Appearance = .system
    @AppStorage("perspective") private var mode: Mode = .used
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    BrandTitle().layoutPriority(1)
                    Spacer(minLength: 0)
                    TimelineView(.periodic(from: .now, by: 60)) { tick in
                        DashboardActions(model: model, now: tick.date)
                    }
                }
                .padding(.horizontal, 20).frame(minHeight: 64).background(Color(.systemBackground))
                Divider()
                if model.session == nil {
                    ConnectionView(model: model)
                } else {
                    DashboardView(model: model, mode: mode)
                }
            }
            .sheet(isPresented: $model.showsSettings) {
                SettingsView(model: model, mode: $mode).id(model.session?.id)
                    .interactiveDismissDisabled(model.savingSettings)
                    .presentationDragIndicator(.visible)
                    .preferredColorScheme(appearance.scheme)
            }
            .tint(.blue)
            .preferredColorScheme(appearance.scheme)
            .task(id: phase == .active ? model.session?.id : nil) {
                guard phase == .active && model.session != nil else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(10 * 60)) }
                    catch { return }
                    await model.sync()
                }
            }
            .onOpenURL { url in
                guard !model.savingSettings, let route = Route(url: url) else { return }
                if route == .settings { model.openSettings() }
                else { model.closeSettings(); model.route = route }
            }
            .onChange(of: phase, initial: true) { _, newValue in
                guard newValue == .active else { return }
                model.restore()
                Task { await model.sync() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .quotaPaceRefresh)) { _ in model.restore() }
        }
    }
}

struct DashboardActions: View {
    @ObservedObject var model: Dashboard
    let now: Date
    var body: some View {
        HStack(spacing: 0) {
            if let snapshot = model.snapshot {
                ViewThatFits(in: .horizontal) {
                    Text("\(Stamp.time(snapshot.receivedAt, now: now)) \(snapshot.offline ? "离线" : "同步")")
                        .fixedSize().font(.subheadline).foregroundStyle(snapshot.offline ? Color.orange : .secondary)
                        .padding(.trailing, 8)
                    if snapshot.offline { Image(systemName: "icloud.slash").foregroundStyle(.orange) }
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            if model.session?.scopes.contains("detail") == true {
                let action = model.showsEmail ? "隐藏邮箱" : "显示邮箱"
                Button { model.showsEmail.toggle() } label: {
                    Image(systemName: model.showsEmail ? "eye" : "eye.slash")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(action).help(action)
            }
            if model.session != nil {
                Button { Task { await model.sync() } } label: {
                    Group {
                        if model.busy { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }.frame(width: 44, height: 44)
                }.disabled(model.busy).accessibilityLabel("同步")
            }
            Button { model.openSettings() } label: {
                Image(systemName: "gearshape").frame(width: 44, height: 44)
            }.accessibilityLabel("设置")
        }.tint(.secondary)
    }
}

struct ConnectionView: View {
    @ObservedObject var model: Dashboard
    @State private var address = ""
    @State private var token = ""
    @FocusState private var field: Field?
    private enum Field { case address, token }
    private var canConnect: Bool { !model.busy && !address.isEmpty && !token.isEmpty }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("服务器地址").font(.headline)
                        TextField("HTTPS 服务器地址", text: $address).keyboardType(.URL)
                            .textInputAutocapitalization(.never).focused($field, equals: .address)
                            .submitLabel(.next).onSubmit { field = .token }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Token").font(.headline)
                        SecureField("输入 Token，区分大小写", text: $token).keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never).focused($field, equals: .token)
                            .submitLabel(.go).onSubmit(connect)
                    }
                    if let message = model.message { Text(message).foregroundStyle(.red).font(.callout) }
                    Button(action: connect) {
                        HStack {
                            if model.busy { ProgressView() }
                            Text(model.busy ? "正在连接…" : "连接服务器").bold()
                        }.frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent).disabled(!canConnect)
                }
                .textFieldStyle(.roundedBorder).autocorrectionDisabled().controlSize(.large)
                .padding(28).frame(maxWidth: 500)
                .background(.background, in: RoundedRectangle(cornerRadius: 26))
                .shadow(color: .black.opacity(0.06), radius: 20, y: 12)
                .padding(20).frame(maxWidth: .infinity)
            }.defaultScrollAnchor(.center)
        }
    }

    private func connect() {
        guard canConnect else { return }
        field = nil
        Task { [address, token] in await model.connect(address: address, token: token) }
        token = ""
    }
}

struct PageProgress: View {
    let message: String

    var body: some View {
        ProgressView(message)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DashboardView: View {
    @ObservedObject var model: Dashboard
    let mode: Mode
    @Environment(\.horizontalSizeClass) private var size
    @State private var column: NavigationSplitViewColumn = .sidebar
    @State private var visibility: NavigationSplitViewVisibility = .all

    private func returnToOverview() {
        model.route = .overview
        column = .sidebar
        visibility = .all
    }

    var body: some View {
        if model.busy && model.snapshot == nil && model.forecast == nil {
            PageProgress(message: "正在同步…")
        } else {
            navigation
        }
    }

    private var navigation: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            Overview(model: model, mode: mode)
                .navigationSplitViewColumnWidth(min: 300, ideal: 410, max: 470)
                .toolbar(.hidden, for: .navigationBar)
        } detail: {
            VStack(spacing: 0) {
                let needsBack = size == .compact || visibility == .detailOnly
                let pool = model.pools.first { $0.id == model.selection }
                if needsBack && pool == nil {
                    Button(action: returnToOverview) {
                        Label("概览", systemImage: "chevron.left").frame(minHeight: 44)
                    }.padding(.horizontal).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let message = model.message {
                    Text(message).font(.footnote).padding(8).frame(maxWidth: .infinity).background(.orange.opacity(0.14))
                }
                if model.route == .calendar {
                    CalendarView(model: model, mode: mode)
                } else if let pool {
                    DetailView(model: model, pool: pool, mode: mode, back: needsBack ? returnToOverview : nil).id(pool.id)
                } else if model.busy { PageProgress(message: "正在同步…") }
                else { ContentUnavailableView("暂无读数", systemImage: "chart.bar") }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: model.route, initial: true) { _, route in
            column = route == .overview ? .sidebar : .detail
            if let id = model.selection { Task { await model.loadDetail(id) } }
        }
        .onChange(of: column) { _, value in
            if size == .compact && value == .sidebar { model.route = .overview }
        }
    }
}

struct Overview: View {
    @ObservedObject var model: Dashboard
    let mode: Mode
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 60)) { tick in
                OverviewContent(model: model, mode: mode, now: tick.date)
            }
        }
        .background(scheme == .dark ? Color(white: 0.14) : Color(red: 0.965, green: 0.969, blue: 0.976))
        .refreshable { await model.sync() }
    }
}

struct OverviewContent: View {
    @ObservedObject var model: Dashboard
    let mode: Mode
    let now: Date
    @AppStorage("showCount") private var showCount = true
    @Environment(\.colorScheme) private var scheme
    private let rowInset: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("额度概览").font(.title3.bold())
                .padding(.horizontal, rowInset).padding(.bottom, 12)
            if let message = model.message { Text(message).font(.callout).foregroundStyle(.orange) }
            if model.pools.isEmpty && !model.busy {
                Button("重新同步") { Task { await model.sync() } }.padding()
            }
            ForEach(model.pools) { pool in
                let selected = model.selection == pool.id
                let detail = model.currentDetail(pool.id, at: now)
                Button { model.route = .pool(pool.id) } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        WeeklyReading(pool: pool, mode: mode, now: now,
                                      count: showCount && model.session?.scopes.contains("detail") == true
                                        ? detail?.accounts.count : nil,
                                      totalWeight: showCount && model.session?.scopes.contains("detail") == true
                                        ? detail?.totalRateLabel : nil)
                        if pool.id == .claude, let detail, detail.hasFable {
                            FableReading(detail: detail, mode: mode, now: now)
                        }
                        if let wallet = detail?.wallet {
                            WalletLabel(wallet: wallet, now: now, accounts: detail?.accounts ?? [], total: true)
                        }
                        if let error = model.detailErrors[pool.id], model.session?.scopes.contains("detail") == true {
                            Text(error).font(.footnote).foregroundStyle(.orange)
                        }
                    }
                    .multilineTextAlignment(.leading).foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, rowInset).padding(.vertical, 14)
                    .contentShape(Rectangle()).accessibilityElement(children: .combine)
                }
                .buttonStyle(ReadingButtonStyle()).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("provider-" + pool.id.rawValue)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(scheme == .dark ? Color(.secondarySystemBackground) : .white)
                            .stroke(.primary.opacity(0.08))
                            .shadow(color: .black.opacity(0.035), radius: 2, y: 2)
                    }
                }
                if !selected { Divider().padding(.horizontal, rowInset) }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("近期重置").font(.headline)
                    Spacer()
                    Button("未来七天 ›") { model.route = .calendar }.font(.subheadline.bold())
                }.frame(minHeight: 44)
                EventsView(model: model, mode: mode, now: now, limit: 3)
            }.padding(.horizontal, rowInset).padding(.top, 10)
        }.padding(.horizontal, 12).padding(.vertical, 16)
    }
}

struct ReadingButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.primary.opacity(configuration.isPressed ? 0.11 : 0))
        }
    }
}

struct WeeklyReading: View {
    let pool: Pool
    let mode: Mode
    let now: Date
    let count: Int?
    var totalWeight: String? = nil
    var heading: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { title.fixedSize(); Spacer(minLength: 0); value.fixedSize() }
                VStack(alignment: .leading) { title; value }
            }
            UsageBar(used: pool.usedPct, expected: pool.expectedUsedPct)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { stamp.fixedSize(); Spacer(minLength: 0); reset.fixedSize() }
                VStack(alignment: .leading, spacing: 4) { stamp; reset }
            }.font(.subheadline)
            if let reason = pool.notice(at: now) {
                Text(verbatim: reason).font(.footnote).foregroundStyle(.orange)
            }
        }.contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    @ViewBuilder private var title: some View {
        if let heading {
            Text(heading).font(.headline)
        } else {
            let provider = HStack(spacing: 5) {
                ProviderTitle(provider: pool.id, size: 24).font(.title3).layoutPriority(1)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            if let count {
                let summary = totalWeight.map { "\(count) 个账号 · 合计 \($0)" } ?? "\(count) 个账号"
                let accounts = Text(summary).font(.subheadline).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack { provider.fixedSize(); accounts.fixedSize() }
                    VStack(alignment: .leading, spacing: 4) { provider; accounts }
                }
            } else { provider }
        }
    }
    private var value: some View {
        QuotaValue(mode: mode, used: pool.usedPct, estimated: pool.isEstimated, font: .title.bold())
    }
    private var stamp: some View {
        HStack(spacing: 7) {
            Pace(pool: pool, mode: mode)
            ReadingTime(pool: pool, now: now)
        }
    }
    @ViewBuilder private var reset: some View {
        if let date = pool.nextResetAt, date > now {
            Text(mode.reset(at: date, recovery: pool.recoveryPp, now: now)).foregroundStyle(.secondary)
        }
    }
}

extension Details {
    var hasFable: Bool { fable != nil || usableFablePct != nil }
}

struct FableReading: View {
    let detail: Details
    let mode: Mode
    var now: Date = .now

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let label = Text("Fable").font(.headline)
            let actual = Text("实际可用 \(Mode.used.percent(detail.usableFablePct))")
                .foregroundStyle(.secondary).monospacedDigit()
            let value = QuotaValue(mode: mode, used: detail.fable?.usedPct,
                                   estimated: detail.fable?.estimated ?? false, font: .headline)
            ViewThatFits(in: .horizontal) {
                HStack { label.fixedSize(); actual.fixedSize(); Spacer(minLength: 0); value.fixedSize() }
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack { label.fixedSize(); Spacer(); value.fixedSize() }
                        VStack(alignment: .leading) { label; value }
                    }
                    actual
                }
            }
            if let fable = detail.fable {
                UsageBar(used: fable.usedPct, expected: fable.expectedUsedPct, thickness: 5)
                let change = fable.paceUsedPp.map { pace in
                    Text(mode.pace(pace)).fontWeight(.semibold).monospacedDigit()
                        .foregroundStyle(pace.rounded() == 0 ? Color.secondary : (pace > 0 ? .red : .green))
                }
                ViewThatFits(in: .horizontal) {
                    HStack { change.fixedSize(); Spacer(minLength: 0); reset(fable).fixedSize() }
                    VStack(alignment: .leading, spacing: 4) { change; reset(fable) }
                }
                if let notice = fable.notice {
                    Text(verbatim: notice).font(.footnote).foregroundStyle(.orange)
                }
            }
        }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func reset(_ fable: Details.Fable) -> some View {
        if let date = fable.nextResetAt {
            if date > now {
                Text(mode.reset(at: date, recovery: fable.recoveryPp, now: now)).foregroundStyle(.secondary)
            } else { Text("重置待读").foregroundStyle(.orange) }
        }
    }
}

struct WalletLabel: View {
    let wallet: Details.Wallet
    let now: Date
    var accounts: [Details.Account] = []
    var total = false

    var body: some View {
        let balance = wallet.balanceText
        let count = wallet.countText(at: now, accounts: accounts)
        if !balance.isEmpty || !count.isEmpty {
            let credits = balance.isEmpty ? nil : Text(total ? balance.replacingOccurrences(of: "Credits", with: "积分") : balance).fontWeight(.semibold)
            let cards = count.isEmpty ? nil : Text(count)
            let expiry = count.isEmpty ? nil : wallet.dated(at: now).first.map { WalletExpiry(date: $0, now: now) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { credits.fixedSize(); cards.fixedSize(); Spacer(minLength: 0); expiry.fixedSize() }
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { credits.fixedSize(); cards.fixedSize() }
                        VStack(alignment: .leading, spacing: 4) { credits; cards }
                    }
                    expiry
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .font(.subheadline).monospacedDigit().multilineTextAlignment(.leading)
                .padding(.horizontal, total ? 10 : 0).padding(.vertical, total ? 8 : 2)
                .background(.quaternary.opacity(total ? 0.55 : 0), in: RoundedRectangle(cornerRadius: 10))
                .fixedSize(horizontal: false, vertical: true).privacySensitive()
                .accessibilityElement(children: .combine)
        }
    }
}

struct WalletExpiry: View {
    let date: Date
    let now: Date
    var body: some View {
        Text(Stamp.time(date, now: now) + " 到期")
            .foregroundStyle(date.timeIntervalSince(now) < 86400 ? Color.orange : .secondary)
    }
}