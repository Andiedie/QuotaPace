import SwiftUI

enum Appearance: String, CaseIterable {
    case system = "跟随系统", light = "浅色", dark = "深色"
    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor final class SettingsController: ObservableObject {
    @Published private(set) var value: ServerSettings?
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var failed = false

    func load(_ model: Dashboard) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        value = nil
        notice = nil
        do { value = try await model.settings() }
        catch { show(error) }
    }

    @discardableResult func apply(_ action: ServerSettings.Action, model: Dashboard) async -> Bool {
        guard let current = value, !busy else { return false }
        busy = true
        defer { busy = false }
        notice = nil
        do {
            let response = try await model.settings(current.change(action))
            failed = false
            if case .source(_, _, _, true) = action {
                notice = "检测连接成功，尚未保存。"
            } else {
                value = response
                notice = "已保存到服务器。"
                Task { await model.sync() }
            }
            return true
        } catch ServiceError.conflict {
            value = nil
            do {
                value = try await model.settings()
                failed = true
                notice = "其他设备已修改设置，已重新载入。请重新编辑。"
            } catch { show(error) }
        } catch {
            if let reason = error as? ServiceError, [.readOnly, .unsupported, .expired].contains(reason) {
                value = nil
            }
            show(error)
        }
        return false
    }

    private func show(_ error: Error) {
        failed = true
        notice = ((error as? ServiceError) ?? (error is DecodingError ? .incompatible : .unavailable)).localizedDescription
    }
}

private enum SettingsPage: String, CaseIterable, Identifiable {
    case device = "本机显示", sources = "来源", refresh = "自动刷新"
    var id: Self { self }
    var icon: String {
        switch self {
        case .sources: return "externaldrive"
        case .refresh: return "arrow.clockwise"
        case .device: return "eye"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Dashboard
    @Binding var mode: Mode
    @StateObject private var editor = SettingsController()
    @State private var page: SettingsPage = .device
    @State private var column: NavigationSplitViewColumn = .detail
    @State private var visibility: NavigationSplitViewVisibility = .all
    @Environment(\.horizontalSizeClass) private var size

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BrandTitle()
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
                        .font(.title2).frame(width: 44, height: 44).contentShape(Rectangle())
                }.tint(.secondary).accessibilityLabel("关闭设置").keyboardShortcut(.cancelAction)
                    .disabled(model.savingSettings)
            }.padding(.leading, 20).padding(.trailing, 10).frame(minHeight: 64)
            Divider()
            if model.session == nil {
                ScrollView { DeviceSettings(model: model, mode: $mode) }
            } else {
                navigation
            }
        }
    }

    private var navigation: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text("设置").font(.title3.bold()).padding(.leading, 12).padding(.bottom, 12)
                    ForEach(SettingsPage.allCases) { item in
                        Button {
                            page = item
                            column = .detail
                        } label: {
                            Label(item.rawValue, systemImage: item.icon).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                                .padding(.horizontal, 12).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(page == item ? Color.blue : .primary)
                            .background(page == item ? Color.blue.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    }
                }.padding(.horizontal, 12).padding(.vertical, 20)
            }.background(Color(.systemGroupedBackground)).navigationSplitViewColumnWidth(min: 192, ideal: 220, max: 280)
                .toolbar(.hidden, for: .navigationBar)
        } detail: {
            VStack(spacing: 0) {
                if size == .compact || visibility == .detailOnly {
                    Picker("设置", selection: $page) {
                        ForEach(SettingsPage.allCases) { item in Text(item.rawValue).tag(item) }
                    }.pickerStyle(.segmented).frame(minHeight: 48).padding(.horizontal)
                }
                if page == .device {
                    ScrollView { DeviceSettings(model: model, mode: $mode) }
                } else if editor.busy && editor.value == nil {
                    PageProgress(message: "正在加载设置…")
                } else {
                    if editor.busy { ProgressView().padding(.vertical, 8) }
                    if let notice = editor.notice {
                        Text(notice).font(.callout).foregroundStyle(editor.failed ? Color.orange : .green)
                            .padding(.horizontal).padding(.top, 10).accessibilityAddTraits(.isStaticText)
                    }
                    if let settings = editor.value {
                        ScrollView {
                            Group {
                                switch page {
                                case .sources: SourceSettings(settings: settings)
                                case .refresh: RefreshSettings(settings: settings)
                                case .device: EmptyView()
                                }
                            }.id(settings.revision).frame(maxWidth: 710, alignment: .leading).padding(18).frame(maxWidth: .infinity)
                        }.disabled(editor.busy).scrollDismissesKeyboard(.interactively)
                    } else {
                        Button("重新载入") { Task { await editor.load(model) } }.padding()
                    }
                    Spacer(minLength: 0)
                }
            }.toolbar(.hidden, for: .navigationBar)
        }
        .navigationSplitViewStyle(.balanced)
        .environmentObject(editor).environmentObject(model)
        .disabled(model.savingSettings)
        .task(id: page != .device) {
            if page != .device, editor.value == nil { await editor.load(model) }
        }
    }
}

private extension View {
    func settingsCard() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(.separator), lineWidth: 0.6))
    }
}

private struct SaveRow: View {
    var cancel: () -> Void
    var save: () -> Void
    var body: some View {
        HStack {
            Text("同步到所有设备").font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Button("取消", action: cancel).buttonStyle(.bordered)
            Button("保存", action: save).buttonStyle(.borderedProminent)
        }
    }
}

struct SourceSettings: View {
    let settings: ServerSettings
    @EnvironmentObject private var model: Dashboard
    @EnvironmentObject private var editor: SettingsController
    @State private var edit: ServerSettings.Source?
    @State private var geminiDraft: ServerSettings.GeminiDraft?

    var body: some View {
        if let edit {
            SourceEditor(source: edit) { self.edit = nil }
        } else if let geminiDraft {
            GeminiEditor(draft: geminiDraft) { self.geminiDraft = nil }
        } else {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Magpie 来源").font(.title2.bold())
                    Spacer()
                    Button {
                        edit = .init(id: "", name: "", url: "", prefix: "", enabled: true, providers: [.claude, .codex], hasKey: false)
                    } label: { Label("添加来源", systemImage: "plus") }.disabled(settings.sources.count >= 8)
                }
                ForEach(settings.sources) { source in
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(source.name).font(.headline)
                                Text(source.url + (source.prefix.isEmpty ? "" : "/" + source.prefix))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("编辑") { edit = source }
                            Toggle(source.name, isOn: Binding(get: { source.enabled }, set: { enabled in
                                var draft = source
                                draft.enabled = enabled
                                Task { await editor.apply(.source(draft), model: model) }
                            })).labelsHidden()
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110))], alignment: .leading) {
                            ForEach(source.providers) { id in
                                ProviderTitle(provider: id).foregroundStyle(.secondary)
                            }
                            Button("检测") { Task { await editor.apply(.source(source, test: true), model: model) } }
                        }.font(.subheadline)
                    }.settingsCard()
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Gemini CLI").font(.headline)
                            if settings.geminiAccounts == nil {
                                Text("由服务器独立采集").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if let caps = settings.geminiCaps {
                            Button("上限") { geminiDraft = .init(legacy: caps) }
                        }
                        Toggle("", isOn: Binding(get: { settings.geminiEnabled }, set: { enabled in
                            Task { await editor.apply(.gemini(enabled), model: model) }
                        })).labelsHidden().accessibilityLabel("Gemini CLI")
                    }
                    if let rows = settings.geminiAccounts {
                        if rows.isEmpty {
                            Text("暂未发现账号").font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text(settings.geminiEnabled ? "新账号默认关闭，开启后由服务器采集。" : "总开关已关闭，服务器暂停采集。")
                                .font(.subheadline).foregroundStyle(.secondary)
                            ForEach(rows) { row in
                                Divider()
                                geminiRow(row)
                            }
                        }
                    }
                }.settingsCard()
            }
        }
    }

    private func geminiRow(_ row: ServerSettings.GeminiAccount) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(verbatim: row.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("编辑") { geminiDraft = .init(row) }
                    .fixedSize().frame(minHeight: 44).accessibilityLabel("编辑 \(row.name)")
                Toggle(row.name, isOn: Binding(get: { row.isOn }, set: { enabled in
                    var draft = row
                    draft.enabled = enabled
                    Task { await editor.apply(.geminiAccount(draft), model: model) }
                })).labelsHidden()
            }
            Text(row.stateLabel).foregroundStyle(row.state == "changed" ? Color.orange : .secondary)
            Text(row.summary).foregroundStyle(.secondary).monospacedDigit()
        }.font(.subheadline)
    }
}

struct GeminiEditor: View {
    @State var draft: ServerSettings.GeminiDraft
    let dismiss: () -> Void
    @State private var invalid = false
    @EnvironmentObject private var editor: SettingsController
    @EnvironmentObject private var model: Dashboard

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let row = Binding($draft.row) {
                Text(verbatim: row.wrappedValue.name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("开启账号", isOn: row.enabled)
                    if row.wrappedValue.state == "changed" {
                        Text(row.wrappedValue.stateLabel).font(.footnote).foregroundStyle(.orange)
                    }
                    Divider()
                    LabeledContent("套餐") {
                        Picker("套餐", selection: row.plan) {
                            ForEach(ServerSettings.GeminiPlan.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.menu).labelsHidden()
                    }
                }.settingsCard()
            } else {
                Text("Gemini 上限").font(.title2.bold())
            }
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("5 小时额度（%）") {
                    TextField("100", text: $draft.short).textFieldStyle(.roundedBorder).frame(width: 96)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        .accessibilityLabel("5 小时额度（%）").onChange(of: draft.short) { _, _ in invalid = false }
                }
                Divider()
                LabeledContent("每周额度（%）") {
                    TextField("100", text: $draft.weekly).textFieldStyle(.roundedBorder).frame(width: 96)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        .accessibilityLabel("每周额度（%）").onChange(of: draft.weekly) { _, _ in invalid = false }
                }
                Text("两项上限分别设置，留空按 100% 计算。").font(.footnote).foregroundStyle(.secondary)
            }.settingsCard()
            if invalid {
                Text("额度上限需为 0.01 到 100 之间的百分比，最多两位小数。")
                    .foregroundStyle(.red).font(.footnote)
            }
            SaveRow(cancel: dismiss, save: save)
        }
    }

    private func save() {
        do {
            let action = try draft.action()
            Task {
                if await editor.apply(action, model: model) { dismiss() }
            }
        } catch {
            invalid = true
        }
    }
}

private struct SourceEditor: View {
    @State var source: ServerSettings.Source
    var dismiss: () -> Void
    @State private var key = ""
    @State private var clearKey = false
    @State private var confirm = false
    @EnvironmentObject private var editor: SettingsController
    @EnvironmentObject private var model: Dashboard
    private var local: Bool { source.id == "local" }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text(source.id.isEmpty ? "添加来源" : "编辑来源").font(.title2.bold())
                Spacer()
                if !local && !source.id.isEmpty {
                    Button("移除来源", role: .destructive) { confirm = true }
                        .confirmationDialog("从所有连接的设备移除该来源？", isPresented: $confirm, titleVisibility: .visible) {
                            Button("确认移除", role: .destructive) {
                                Task { if await editor.apply(.remove(source.id), model: model) { dismiss() } }
                            }
                            Button("取消", role: .cancel) {}
                        }
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("显示名称") { TextField("名称", text: $source.name) }
                Divider()
                LabeledContent("网关地址") {
                    if local { Text(source.url) }
                    else { TextField("HTTPS 网关地址", text: $source.url).keyboardType(.URL) }
                }
                Divider()
                LabeledContent("网关密钥") {
                    SecureField(source.hasKey ? "已配置，留空保留" : "可选", text: $key)
                        .disabled(clearKey).privacySensitive()
                }
                if source.hasKey { Toggle("清除密钥", isOn: $clearKey).onChange(of: clearKey) { _, clear in if clear { key = "" } } }
                Divider()
                LabeledContent("转发前缀") { TextField("可选", text: $source.prefix) }
                Toggle("启用来源", isOn: $source.enabled)
            }.textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled().settingsCard()
            Text("供应商").font(.subheadline.bold()).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], alignment: .leading) {
                ForEach([Provider.claude, .codex, .opencodeGo]) { provider in
                    Toggle(isOn: Binding(get: { source.providers.contains(provider) }, set: { on in
                        source.providers.removeAll { $0 == provider }
                        if on { source.providers.append(provider) }
                    })) { ProviderTitle(provider: provider) }.toggleStyle(.button)
                }
            }
            Button { submit(test: true) } label: { Label("检测连接", systemImage: "arrow.clockwise") }
            SaveRow(cancel: dismiss, save: { submit(test: false) })
        }
    }

    private func submit(test: Bool) {
        Task {
            let success = await editor.apply(.source(source, key: key, clearKey: clearKey, test: test), model: model)
            if success && !test { key = ""; dismiss() }
        }
    }
}

struct RefreshSettings: View {
    let settings: ServerSettings
    @State private var stale: String
    @State private var invalid = false
    @EnvironmentObject private var editor: SettingsController
    @EnvironmentObject private var model: Dashboard

    init(settings: ServerSettings) {
        self.settings = settings
        _stale = State(initialValue: String(settings.staleMinutes))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("自动刷新").font(.title2.bold())
            let minutes = TextField("30", text: $stale)
                .textFieldStyle(.roundedBorder).keyboardType(.numberPad).multilineTextAlignment(.center)
                .monospacedDigit().frame(width: 78).accessibilityLabel("账号状态刷新阈值，单位为分钟")
                .onChange(of: stale) { invalid = false }
            ViewThatFits(in: .horizontal) {
                HStack { Text("账号状态超过"); minutes; Text("分钟时刷新") }
                VStack(alignment: .leading) {
                    Text("账号状态超过")
                    HStack { minutes; Text("分钟时刷新") }
                }
            }.settingsCard()
            if invalid { Text("请输入 1 至 1440 之间的整数分钟。").foregroundStyle(.red).font(.footnote) }
            SaveRow(cancel: {
                stale = String(settings.staleMinutes)
                invalid = false
            }, save: {
                guard let minutes = ServerSettings.parseMinutes(stale) else { invalid = true; return }
                Task { await editor.apply(.refresh(minutes), model: model) }
            })
            if !model.pools.isEmpty {
                Text("最近读数").font(.headline)
                VStack(spacing: 14) {
                    ForEach(model.pools) { pool in
                        LabeledContent { Text(Stamp.time(pool.observedAt)) } label: { ProviderTitle(provider: pool.id) }
                    }
                }.settingsCard()
            }
        }
    }
}

struct DeviceSettings: View {
    @ObservedObject var model: Dashboard
    @Binding var mode: Mode
    @AppStorage("showCount") private var showCount = true
    @AppStorage("appearance") private var appearance: Appearance = .system
    @State private var confirm = false

    private var version: String {
        let release = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "版本 \(release)（构建 \(build)）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("本机显示").font(.title3.bold())
            VStack(spacing: 16) {
                LabeledContent("额度视角") {
                    Picker("额度视角", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
                    }.pickerStyle(.segmented).frame(maxWidth: 160)
                }
                Divider()
                Toggle("显示账号数", isOn: $showCount)
                Divider()
                LabeledContent("外观") {
                    Picker("外观", selection: $appearance) {
                        ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden()
                }
            }.settingsCard()
            if let session = model.session {
                Text("服务器连接").font(.headline)
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: session.base.absoluteString).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let last = model.snapshot {
                        Text("上次同步 · \(Stamp.time(last.receivedAt))").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Divider()
                    Button("删除服务器", role: .destructive) { confirm = true }
                        .frame(minHeight: 44)
                        .alert("删除服务器？", isPresented: $confirm) {
                            Button("取消", role: .cancel) {}
                            Button("删除服务器", role: .destructive) { model.disconnect() }
                        } message: {
                            Text("仅从本机移除连接并清除缓存，不影响服务器和其他设备。")
                        }
                }.settingsCard()
            }
            Text("关于").font(.headline).accessibilityAddTraits(.isHeader)
            LabeledContent("QuotaPace", value: version).settingsCard()
        }.frame(maxWidth: 710, alignment: .leading).padding(18).frame(maxWidth: .infinity)
    }
}
