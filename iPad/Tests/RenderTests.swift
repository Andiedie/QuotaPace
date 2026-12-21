import XCTest
import SwiftUI
import UIKit
@testable import QuotaPace

private actor TestService {
    static let input = ["Demo", "aB3!"].joined(separator: "-")
    private var codex: String?
    func setCodex(_ detail: String) { codex = detail }
    private var detailStatus = 200
    private(set) var requests = 0
    func setDetailStatus(_ status: Int) { detailStatus = status }

    func reply(_ request: URLRequest) throws -> (Data, Int) {
        requests += 1
        let path = try XCTUnwrap(request.url?.path)
        if path != "/v1/pair" {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        }
        let body: String
        switch path {
        case "/v1/pair":
            let data = try XCTUnwrap(request.httpBody)
            let fields = try JSONDecoder().decode([String: String].self, from: data)
            guard fields == ["device": "iPad", "token": Self.input] else { return (data, 401) }
            body = #"{"token":"fixture","serviceId":"testing","scopes":["summary","detail","wallet"],"deviceId":"test-ipad"}"#
        case "/v1/summary":
            body = #"{"schemaVersion":1,"revision":"a","generatedAt":"2026-01-01T10:00:00Z","pools":[{"id":"codex","label":"Codex","period":"7d","usedPct":28,"expectedUsedPct":92,"paceUsedPp":-64,"observedAt":"2026-01-01T09:55:00Z","nextResetAt":"2026-01-02T17:00:00Z","recoveryPp":12,"status":"ok"}]}"#
        case "/v1/pools/codex":
            if detailStatus != 200 { return (Data(), detailStatus) }
            if let codex { return (Data(codex.utf8), 200) }
            body = #"{"id":"codex","label":"Codex","accounts":[{"label":"账号 0001","email":"long.account.name.for.testing.wrapping.in.split.screen@example.org","plan":"team-premium-enterprise-extended","windows":[{"period":"7d","usedPct":28,"rawUsedPct":28,"capPct":100,"weight":2,"expectedUsedPct":92,"resetAt":"2026-01-02T17:00:00Z","estimated":false}]}],"wallet":{"credits":0,"expiries":[null]}}"#
        case "/v1/forecast":
            body = #"{"events":[{"id":"codex","at":"2026-01-02T17:00:00Z","recoveryPp":12,"afterUsedPct":16}]}"#
        default: return (Data(), 404)
        }
        return (Data(body.utf8), 200)
    }
}

@MainActor final class RenderTests: XCTestCase {
    private func render<Content: View>(_ content: Content, width: CGFloat, name: String,
                                       scheme: ColorScheme = .light) throws -> UIImage {
        let view = content.frame(width: width).background(scheme == .dark ? Color.black : Color.white)
            .environment(\.colorScheme, scheme)
            .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
            .environment(\.locale, Locale(identifier: "zh_CN"))
        let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
        XCTAssertEqual(image.size.width, width, accuracy: 1)
        try save(image, name: name)
        return image
    }

    private func save(_ image: @autoclosure () -> UIImage, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["QUOTAPACE_TEST_IMAGES"] else { return }
        let file = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
        try XCTUnwrap(image().pngData()).write(to: file)
    }

    private func capture(_ view: UIView, name: String) throws {
        try save(UIGraphicsImageRenderer(bounds: view.bounds).image { context in
            view.layer.render(in: context.cgContext)
        }, name: name)
    }

    // SwiftUI installs native controls only after the host joins a window.
    private func mount(_ controller: UIViewController, width: CGFloat, height: CGFloat) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        return window
    }

    private func temporaryStore() throws -> SharedStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return SharedStore(directory: directory, vault: MemoryVault())
    }

    func testOfflineAboutAndLoadingPositions() async throws {
        let store = try temporaryStore()
        let started = expectation(description: "Initial request is pending")
        let pending = AsyncStream<Void>.makeStream()
        defer { pending.continuation.finish() }
        let repo = Repository(store: store, client: Client { _ in
            started.fulfill()
            for await _ in pending.stream {}
            throw ServiceError.unavailable
        })
        let model = Dashboard(store: store, repo: repo)
        model.openSettings()
        XCTAssertTrue(model.showsSettings)
        let settings = UIHostingController(rootView: SettingsView(model: model, mode: .constant(.used)))
        let sheet = mount(settings, width: 375, height: 720)
        try capture(settings.view, name: "about-offline")
        sheet.isHidden = true
        model.closeSettings()
        let session = Session(id: UUID(), base: try Endpoint.base("https://example.invalid"), serviceId: "test",
                              token: "fixture", scopes: ["summary", "detail"])
        try store.replace(with: session)
        model.restore()
        let sync = Task { await model.sync() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(model.busy)
        let service = TestService()
        _ = try await Repository(store: store, client: Client { try await service.reply($0) }).sync()
        let cached = Dashboard(store: store, repo: repo)
        let pool = try XCTUnwrap(cached.pools.first)
        func indicators(_ view: UIView) -> [UIView] {
            (view is UIActivityIndicatorView ? [view] : []) + view.subviews.flatMap(indicators)
        }
        for (width, height): (CGFloat, CGFloat) in [(1194, 834), (834, 1194), (375, 834)] {
            func check<V: View>(_ content: V, _ name: String, top: CGFloat = 0) async throws {
                let host = UIHostingController(rootView: VStack(spacing: 0) {
                    HStack { BrandTitle(); Spacer() }.padding(.horizontal, 20).frame(height: 64)
                    Divider()
                    content
                }.environment(\.horizontalSizeClass, width < 600 ? .compact : .regular))
                host.additionalSafeAreaInsets = UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
                let window = mount(host, width: width, height: height)
                defer { window.isHidden = true }
                try await Task.sleep(for: .milliseconds(90))
                host.view.layoutIfNeeded()
                try capture(host.view, name: "wait-\(name)-\(Int(width))")
                let area = host.view.safeAreaLayoutGuide.layoutFrame.inset(by: .init(top: 65 + top, left: 0, bottom: 0, right: 0))
                let spinner = try XCTUnwrap(indicators(host.view).first)
                let frame = spinner.convert(spinner.bounds, to: host.view)
                XCTAssertEqual(frame.midX, area.midX, accuracy: 1)
                XCTAssertEqual(frame.midY, area.midY, accuracy: 24)
            }
            try await check(DashboardView(model: model, mode: .used), "initial")
            try await check(DetailView(model: cached, pool: pool, mode: .used), "detail", top: 53)
            try await check(CalendarView(model: model, mode: .used), "calendar")
            try await check(PageProgress(message: "正在加载设置…"), "settings")
        }
        pending.continuation.finish()
        await sync.value
        XCTAssertFalse(model.busy)
    }

    func testSettingsConflictAndReadOnly() async throws {
        let store = try temporaryStore()
        let session = Session(id: UUID(), base: try Endpoint.base("https://example.invalid"), serviceId: "test",
                              token: "fixture", scopes: ["summary", "detail"])
        try store.replace(with: session)
        let client = Client { request in
            XCTAssertEqual(request.url?.path, "/v1/settings")
            return (Data(#"{"revision":"rev:x","sources":[{"id":"gateway","name":"Demo","url":"https://gateway.invalid","prefix":"team","enabled":true,"providers":["claude","codex"],"hasKey":true}],"geminiEnabled":true,"refresh":{"staleMinutes":30},"extra":0}"#.utf8), request.httpMethod == "POST" ? 409 : 200)
        }
        let model = Dashboard(store: store, repo: Repository(store: store, client: client))
        model.route = .pool(.claude)
        model.openSettings()
        XCTAssertTrue(model.showsSettings)
        XCTAssertEqual(model.route, .pool(.claude))
        let editor = SettingsController()
        await editor.load(model)
        let config = try XCTUnwrap(editor.value)
        XCTAssertTrue(config.geminiEnabled)
        XCTAssertEqual(config.staleMinutes, 30)
        for width: CGFloat in [272, 640] {
            let refresh = RefreshSettings(settings: config).environmentObject(model).environmentObject(editor)
                .frame(width: width)
            let controller = UIHostingController(rootView: refresh)
            let size = controller.sizeThatFits(in: CGSize(width: width, height: 820))
            XCTAssertEqual(size.width, width, accuracy: 1)
            XCTAssertGreaterThan(size.height, 100)
        }
        let saved = await editor.apply(.refresh(17), model: model)
        XCTAssertFalse(saved)
        XCTAssertEqual(editor.value?.revision, "rev:x")
        XCTAssertTrue(editor.notice?.contains("重新载入") == true)
        let denied = Dashboard(store: store, repo: Repository(store: store, client: Client { _ in (Data(), 403) }))
        await editor.load(denied)
        XCTAssertNil(editor.value)
        XCTAssertEqual(editor.notice, ServiceError.readOnly.localizedDescription)
        XCTAssertEqual(denied.session?.id, session.id)
        model.closeSettings()
        XCTAssertFalse(model.showsSettings)
        XCTAssertEqual(model.route, .pool(.claude))
        for width: CGFloat in [320, 1180] {
            let controller = UIHostingController(rootView: SettingsView(model: model, mode: .constant(.left)))
            let window = mount(controller, width: width, height: 820)
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(120))
            controller.view.layoutIfNeeded()
            try capture(controller.view, name: "settings-panel-\(Int(width))")
            XCTAssertGreaterThan(controller.sizeThatFits(in: controller.view.bounds.size).height, 0)
        }
    }

    private var geminiSettings: Data {
        let names = (1...14).map { "Demo-\($0)" } + ["very-long-synthetic-name-for-the-last-row"]
        let siblings = names.map { name in
            #"{"id":"agys:\#(name)","name":"agys / \#(name)","enabled":false,"plan":"ultra-5x","caps":{"5h":null,"7d":42.5},"state":"changed"}"#
        }.joined(separator: ",")
        return Data(#"""
        {"revision":"v1","sources":[],"refresh":{},"geminiEnabled":true,"geminiCaps":{"7d":55},"geminiAccounts":[
          {"id":"native","name":"原生 agy","enabled":true,"plan":"pro","caps":{"5h":60,"7d":null},"state":"ready"},
          \#(siblings)]}
        """#.utf8)
    }

    func testGeminiConflictReloadsSettings() async throws {
        let store = try temporaryStore()
        let session = Session(id: UUID(), base: try Endpoint.base("https://example.invalid"), serviceId: "test",
                              token: "fixture", scopes: ["summary", "manage"])
        try store.replace(with: session)
        let data = geminiSettings
        let model = Dashboard(store: store, repo: Repository(store: store, client: Client { request in
            XCTAssertEqual(request.url?.path, "/v1/settings")
            return (data, request.httpMethod == "POST" ? 409 : 200)
        }))
        let editor = SettingsController()
        await editor.load(model)
        let config = try XCTUnwrap(editor.value)
        let last = try XCTUnwrap(config.geminiAccounts?.last)
        var draft = last
        draft.enabled = true
        let saved = await editor.apply(.geminiAccount(draft), model: model)
        XCTAssertFalse(saved)
        XCTAssertTrue(editor.notice?.contains("重新载入") == true)
        XCTAssertEqual(editor.value?.geminiAccounts?.last, last)
    }

    func testGeminiSourcesScrollAndEdit() throws {
        let store = try temporaryStore()
        let model = Dashboard(store: store, repo: Repository(store: store, client: Client { _ in
            XCTFail("Rendering must not save settings")
            throw ServiceError.unavailable
        }))
        let editor = SettingsController()
        let config = try Wire.decode(ServerSettings.self, geminiSettings)
        let rows = try XCTUnwrap(config.geminiAccounts)
        let last = try XCTUnwrap(rows.last)
        func controls<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
            let here = (view as? T).map { [$0] } ?? []
            return here + view.subviews.flatMap { controls(type, in: $0) }
        }
        for width: CGFloat in [320, 710] {
            let host = UIHostingController(rootView: ScrollView {
                SourceSettings(settings: config).padding(18)
            }.environmentObject(editor).environmentObject(model))
            host.overrideUserInterfaceStyle = width < 600 ? .dark : .light
            let window = mount(host, width: width, height: 640)
            defer { window.isHidden = true }
            let scroll = try XCTUnwrap(controls(UIScrollView.self, in: host.view).max { $0.contentSize.height < $1.contentSize.height })
            XCTAssertLessThanOrEqual(scroll.contentSize.width, width + 1)
            let bottom = scroll.contentSize.height - scroll.bounds.height
            XCTAssertGreaterThan(bottom, 640)
            let switches = controls(UISwitch.self, in: host.view)
            XCTAssertEqual(switches.count, rows.count + 1)
            XCTAssertEqual(switches.filter(\.isOn).count, 2)
            try capture(host.view, name: "gemini-\(Int(width))")
            scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            host.view.layoutIfNeeded()
            let tail = try XCTUnwrap(switches.last)
            XCTAssertTrue(host.view.bounds.contains(tail.convert(tail.bounds, to: host.view)))
            XCTAssertFalse(tail.isOn)
            try capture(host.view, name: "gemini-scrolled-\(Int(width))")
            let form = UIHostingController(rootView: GeminiEditor(draft: .init(last), dismiss: {})
                .padding(18).environmentObject(editor).environmentObject(model))
            let formWindow = mount(form, width: width, height: 640)
            defer { formWindow.isHidden = true }
            let fields = controls(UITextField.self, in: form.view)
            XCTAssertEqual(fields.map { $0.text ?? "" }, ["", "42.5"])
            let leftEdges = fields.map { $0.convert($0.bounds, to: form.view).minX }
            XCTAssertEqual(try XCTUnwrap(leftEdges.first), try XCTUnwrap(leftEdges.last), accuracy: 1)
            XCTAssertEqual(controls(UISwitch.self, in: form.view).map(\.isOn), [false])
            for field in fields {
                XCTAssertTrue(form.view.bounds.contains(field.convert(field.bounds, to: form.view)))
                XCTAssertGreaterThan(field.bounds.width, 45)
            }
            try capture(form.view, name: "gemini-editor-\(Int(width))")
        }
    }

    func testDeviceSettingsRestoresAndChangesPerspective() throws {
        let store = try temporaryStore()
        let session = Session(id: UUID(), base: try Endpoint.base("https://example.invalid/team"),
                              serviceId: "test", token: "fixture", scopes: ["summary"])
        try store.replace(with: session)
        let model = Dashboard(store: store, repo: Repository(store: store, client: Client { _ in
            XCTFail("Local settings must not write to the server")
            throw ServiceError.unavailable
        }))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("剩余", forKey: "perspective")
        let mode = AppStorage(wrappedValue: Mode.used, "perspective", store: defaults)
        let view = DeviceSettings(model: model, mode: mode.projectedValue).defaultAppStorage(defaults)
        func segment(in view: UIView) -> UISegmentedControl? {
            if let control = view as? UISegmentedControl { return control }
            for child in view.subviews {
                if let control = segment(in: child) { return control }
            }
            return nil
        }
        for width: CGFloat in [320, 820] {
            let controller = UIHostingController(rootView: view)
            let window = mount(controller, width: width, height: 680)
            defer { window.isHidden = true }
            let control = try XCTUnwrap(segment(in: controller.view))
            let frame = control.convert(control.bounds, to: controller.view)
            XCTAssertTrue(controller.view.bounds.contains(frame))
            XCTAssertGreaterThan(frame.width, 100)
            XCTAssertEqual(control.titleForSegment(at: 0), "已用")
            XCTAssertEqual(control.titleForSegment(at: 1), "剩余")
            XCTAssertEqual(control.selectedSegmentIndex, 1)
            try capture(controller.view, name: "settings-\(Int(width))")
        }
        mode.projectedValue.wrappedValue = .used
        XCTAssertEqual(defaults.string(forKey: "perspective"), "已用")
        model.disconnect()
        XCTAssertEqual(defaults.string(forKey: "perspective"), "已用")
    }

    func testConnectionViewAfterRejectedToken() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let client = Client { request in try await service.reply(request) }
        let model = Dashboard(store: store, repo: Repository(store: store, client: client))
        await model.connect(address: "https://example.invalid", token: "wrong-token")
        XCTAssertEqual(model.message, ServiceError.rejectedToken.localizedDescription)
        XCTAssertNil(model.session)
        XCTAssertNil(try store.session())
        XCTAssertFalse(model.busy)
    }

    func testConnectionFormLayout() throws {
        let store = try temporaryStore()
        let repo = Repository(store: store, client: Client { _ in throw ServiceError.unavailable })
        let model = Dashboard(store: store, repo: repo)
        model.message = ServiceError.rejectedToken.localizedDescription
        for width: CGFloat in [320, 700] {
            let view = UIHostingController(rootView: ConnectionView(model: model))
            let window = mount(view, width: width, height: 850)
            defer { window.isHidden = true }
            XCTAssertGreaterThan(view.sizeThatFits(in: view.view.bounds.size).height, 0)
            try capture(view.view, name: "connection-\(Int(width))")
        }
    }

    private func sampleDashboard(repeatAccounts: Int = 2, liveClock: Bool = false) async throws -> Dashboard {
        let store = try temporaryStore()
        let session = Session(id: UUID(), base: try Endpoint.base("https://example.invalid"), serviceId: "test",
                              token: "fixture", scopes: ["summary", "detail", "wallet"])
        try store.replace(with: session)
        let baseTime = try Date("2026-01-01T10:00:00Z", strategy: .iso8601)
        let shift = liveClock ? Date().timeIntervalSince(baseTime) : 0
        let client = Client { request in
            let body: String
            switch request.url?.path {
            case "/v1/summary":
                body = #"""
                {"schemaVersion":1,"revision":"b","generatedAt":"2026-01-01T10:00:00Z","pools":[
                  {"id":"claude","label":"Claude","period":"7d","usedPct":56,"expectedUsedPct":42,"paceUsedPp":14,"status":"ok","observedAt":"2026-01-01T09:55:00Z","nextResetAt":"2026-01-01T17:00:00Z","recoveryPp":17},
                  {"id":"codex","label":"Codex","period":"7d","usedPct":20,"expectedUsedPct":44,"paceUsedPp":-24,"status":"estimated","observedAt":"2026-01-01T09:59:30Z"},
                  {"id":"gemini","label":"Gemini","period":"7d","status":"missing"}]}
                """#
            case "/v1/pools/claude":
                let accounts = (1...repeatAccounts).map { index in
                    #"""
                    {"label":"Example","accountKey":"example-\#(index)","email":"quota+\#(index)@example.org","plan":"team-premium",
                     "observedAt":"2026-01-01T09:55:00Z","windows":[
                      {"period":"5h","weight":5,"usedPct":0,"rawUsedPct":0,"capPct":100,"expectedUsedPct":6,"resetAt":"2026-01-01T14:42:00Z","estimated":false},
                      {"period":"7d","weight":6.25,"usedPct":56,"rawUsedPct":42,"capPct":75,"expectedUsedPct":42,"resetAt":"2026-01-01T17:00:00Z","estimated":false},
                      {"period":"fable/7d","weight":3.125,"usedPct":36,"rawUsedPct":36,"capPct":100,
                       "effectiveUsedPct":48,"effectiveRemainingPct":52,"effectiveExpectedUsedPct":58,
                       "effectivePaceUsedPp":-10,"expectedUsedPct":58,"resetAt":"2026-01-02T04:00:00Z","estimated":false}]}
                    """#
                }.joined(separator: ",")
                body = #"""
                {"id":"claude","label":"Claude","accounts":[\#(accounts)],
                 "fable":{"usedPct":36,"expectedUsedPct":58,"paceUsedPp":-22,"nextResetAt":"2026-01-02T04:00:00Z","recoveryPp":14,
                    "events":[{"at":"2026-01-05T10:00:00Z","recoveryPp":22},{"at":"2026-01-02T04:00:00Z","recoveryPp":14}]},
                 "usableFablePct":22}
                """#
            case "/v1/pools/codex":
                body = WalletFixture.detail()
            case "/v1/pools/gemini": body = #"{"id":"gemini","label":"Gemini","accounts":[]}"#
            case "/v1/forecast":
                body = #"{"events":[{"id":"claude","at":"2026-01-01T17:00:00Z","recoveryPp":17},{"id":"codex","at":"2026-01-02T12:00:00Z"}]}"#
            default: throw ServiceError.unavailable
            }
            var wire = body
            if liveClock {
                let matches = body.matches(of: try Regex(#"2026-01-0\dT\d\d:\d\d:\d\dZ"#))
                for timestamp in Set(matches.map({ String(body[$0.range]) })) {
                    let value = try Date(timestamp, strategy: .iso8601).addingTimeInterval(shift)
                    wire = wire.replacingOccurrences(of: timestamp, with: value.ISO8601Format())
                }
            }
            return (Data(wire.utf8), 200)
        }
        let model = Dashboard(store: store, repo: Repository(store: store, client: client))
        await model.sync()
        return model
    }

    func testScopedWindowNoticesAndWidgetAges() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let fixture = #"""
        {"id":"codex","label":"Codex","reason":null,"issues":[],"accounts":[
         {"label":"Example","plan":"Pro","email":"example@example.org","failed":false,"cached":false,"issues":[],"windows":[
          {"period":"5h","weight":1,"usedPct":0,"rawUsedPct":0,"capPct":100,"resetAt":null,"estimated":false,"status":"unused","issues":[]},
          {"period":"7d","weight":1,"usedPct":28,"rawUsedPct":28,"capPct":100,"expectedUsedPct":92,"resetAt":"2026-01-02T17:00:00Z","estimated":false}]},
         {"label":"Example B","plan":"Pro","windows":[
          {"period":"5h","weight":1,"usedPct":15,"rawUsedPct":15,"capPct":100,"resetAt":null,"estimated":false,"status":"partial"},
          {"period":"7d","weight":1,"usedPct":28,"rawUsedPct":28,"capPct":100,"expectedUsedPct":92,"resetAt":"2026-01-02T17:00:00Z","estimated":false}]}]}
        """#
        await service.setCodex(fixture)
        let model = Dashboard(store: store, repo: Repository(store: store, client: Client { try await service.reply($0) }))
        await model.connect(address: "https://example.invalid", token: TestService.input)
        model.showsEmail = false
        let pool = try XCTUnwrap(model.pools.first)
        let now = try XCTUnwrap(model.snapshot?.summary.generatedAt)
        let data = try XCTUnwrap(model.currentDetail(.codex, at: now))
        XCTAssertEqual(data.issues?.count, 0)
        XCTAssertNil(pool.notice(at: now))
        XCTAssertEqual(data.accounts[0].windows[0].notice(in: data.accounts[0]), "尚未使用")
        XCTAssertEqual(data.accounts[1].windows[0].notice(in: data.accounts[1]), "未返回重置时间，暂时无法计算配速")
        for account in data.accounts { XCTAssertEqual(account.windows[1].pace, -64) }
        let failed = try Wire.decode(Pool.self, Data(#"{"id":"codex","label":"Codex","period":"7d","status":"stale","usedPct":28,"observedAt":"2026-01-01T09:55:00Z","issues":[{"code":"refresh_failed","message":"刷新失败，显示上次读数","affects":["freshness"],"actionRequired":false}]}"#.utf8))
        for mode in Mode.allCases {
            let scheme: ColorScheme = mode == .used ? .light : .dark
            for width: CGFloat in [320, 625, 834] {
                let view = DetailContent(model: model, pool: pool, mode: mode, wide: width >= 625, now: now)
                    .dynamicTypeSize(width == 320 ? .xxLarge : .large).fixedSize(horizontal: false, vertical: true)
                let image = try render(view, width: width, name: "scoped-\(mode)-\(Int(width))", scheme: scheme)
                XCTAssertGreaterThan(image.size.height, 400)
            }
            for layout in [PoolLayout.small, .medium, .large] {
                let row = PoolRow(pool: failed, mode: mode, now: now, layout: layout)
                let image = try render(row, width: layout == .small ? 138 : 310,
                                       name: "failed-\(layout)-\(mode)", scheme: scheme)
                XCTAssertLessThanOrEqual(image.size.height, layout == .medium ? 42 : 140)
                if layout == .medium { XCTAssertGreaterThan(image.size.height, 22) }
            }
        }
    }

    func testBothClaudeForecastsAndWindowRates() async throws {
        let model = try await sampleDashboard()
        let pool = try XCTUnwrap(model.pools.first)
        let now = try XCTUnwrap(model.snapshot?.summary.generatedAt)
        let detail = try XCTUnwrap(model.details[.claude])
        let windows = try XCTUnwrap(detail.accounts.first?.windows)
        XCTAssertEqual(windows.map(\.title), ["5h", "7d", "Fable 7d"])
        XCTAssertEqual(windows.map(\.weight), [5, 6.25, 3.125])
        XCTAssertEqual(windows.first?.usedPct, 0)
        XCTAssertEqual(windows.last?.displayUsed, 48)
        XCTAssertNil(windows.last?.displayCap)
        XCTAssertEqual(Set(windows.compactMap(\.resetAt)).count, 3)
        XCTAssertEqual(model.forecast?.upcoming(at: now, provider: .claude).map(\.recoveryPp), [17])
        XCTAssertEqual(detail.fable?.forecast.upcoming(at: now).map(\.recoveryPp), [14, 22])
        XCTAssertEqual(detail.usableFablePct, 22)
        for width: CGFloat in [320, 580, 625, 834] {
            for mode in Mode.allCases {
                model.showsEmail = mode == .used
                let view = DetailContent(model: model, pool: pool, mode: mode, wide: width >= 625, now: now)
                    .fixedSize(horizontal: false, vertical: true)
                let image = try render(view, width: width, name: "claude-\(mode)-\(Int(width))",
                                       scheme: mode == .used ? .light : .dark)
                XCTAssertGreaterThan(image.size.height, 440)
            }
        }
    }

    func testPinnedDetailInPortraitLandscapeAndSplit() async throws {
        let model = try await sampleDashboard(repeatAccounts: 12, liveClock: true)
        let pool = try XCTUnwrap(model.pools.first)
        model.route = .pool(.claude)
        model.showsEmail = false
        func scrollers(_ view: UIView) -> [UIScrollView] {
            let here = (view as? UIScrollView).map { [$0] } ?? []
            return here + view.subviews.flatMap(scrollers)
        }
        for size in [CGSize(width: 834, height: 1194), CGSize(width: 1194, height: 834), CGSize(width: 320, height: 680)] {
            let compact = size.width < 600
            let mode: Mode = compact ? .left : .used
            let view = VStack(spacing: 0) {
                HStack(spacing: 8) {
                    BrandTitle().layoutPriority(1)
                    Spacer(minLength: 0)
                    DashboardActions(model: model, now: .now)
                }.padding(.horizontal, 20).frame(minHeight: 64)
                Divider()
                DetailView(model: model, pool: pool, mode: mode, back: compact ? { model.route = .overview } : nil)
            }.environment(\.horizontalSizeClass, compact ? .compact : .regular)
            let host = UIHostingController(rootView: view)
            host.overrideUserInterfaceStyle = compact ? .dark : .light
            let window = mount(host, width: size.width, height: size.height)
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(120))
            host.view.layoutIfNeeded()
            let scroll = try XCTUnwrap(scrollers(host.view).max { $0.contentSize.height < $1.contentSize.height })
            let position = scroll.convert(scroll.bounds, to: host.view)
            XCTAssertGreaterThanOrEqual(position.minY, 110)
            XCTAssertLessThanOrEqual(position.maxY, host.view.bounds.maxY + 1)
            let bottom = scroll.contentSize.height - scroll.bounds.height
            XCTAssertGreaterThan(bottom, 100)
            try capture(host.view, name: "mounted-\(Int(size.width))")
            scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            host.view.layoutIfNeeded()
            XCTAssertEqual(scroll.convert(scroll.bounds, to: host.view).minY, position.minY, accuracy: 1)
            XCTAssertEqual(scroll.contentOffset.y, bottom, accuracy: 1)
            try capture(host.view, name: "scrolled-\(Int(size.width))")
            scroll.setContentOffset(.zero, animated: false)
            XCTAssertEqual(scroll.contentOffset.y, 0, accuracy: 1)
        }
    }

    func testMountedSplitNavigation() async throws {
        let model = try await sampleDashboard(liveClock: true)
        model.showsEmail = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        for size in [CGSize(width: 1194, height: 834), CGSize(width: 834, height: 1194), CGSize(width: 320, height: 720)] {
            model.route = .overview
            let compact = size.width < 600
            let view = VStack(spacing: 0) {
                HStack(spacing: 8) {
                    BrandTitle().layoutPriority(1)
                    Spacer(minLength: 0)
                    DashboardActions(model: model, now: .now)
                }.padding(.horizontal, 20).frame(minHeight: 64)
                Divider()
                DashboardView(model: model, mode: .used)
            }.environment(\.horizontalSizeClass, compact ? .compact : .regular)
            let host = UIHostingController(rootView: view)
            // NavigationSplitView needs an active scene to present subsequent destinations.
            let window = UIWindow(windowScene: scene)
            let parent = UIViewController()
            window.rootViewController = parent
            parent.addChild(host)
            host.view.frame = CGRect(origin: .zero, size: size)
            parent.view.addSubview(host.view)
            host.didMove(toParent: parent)
            window.isHidden = false
            defer { window.isHidden = true; window.windowScene = nil }
            var previous: Data?
            try await Task.sleep(for: .milliseconds(250))
            for destination in [Route.pool(.claude), .pool(.codex), .overview] {
                model.route = destination
                try await Task.sleep(for: .milliseconds(520))
                host.view.layoutIfNeeded()
                XCTAssertEqual(model.route, destination)
                let target = destination == .overview ? "overview" : (model.selection?.rawValue ?? "missing")
                XCTAssertNotEqual(target, "missing")
                // Capture UIKit's sidebar material and template symbols after compositing.
                let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                    XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
                }
                let bytes = try XCTUnwrap(image.pngData())
                XCTAssertNotEqual(previous, bytes, "Destination did not repaint at \(size.width): \(target)")
                previous = bytes
                try save(image, name: "dashboard-\(target)-\(Int(size.width))")
            }
        }
    }

    func testOverviewLoadsAllProvidersForSidebar() async throws {
        let model = try await sampleDashboard()
        XCTAssertEqual(model.details[.claude]?.fable?.usedPct, 36)
        XCTAssertEqual(model.details[.codex]?.wallet?.credits, 12.5)
        model.route = .pool(.claude)
        XCTAssertEqual(model.selection, .claude)
        model.route = .pool(.codex)
        XCTAssertEqual(model.selection, .codex)
        let now = try XCTUnwrap(model.snapshot?.summary.generatedAt)
        for mode in Mode.allCases {
            for width: CGFloat in [300, 355, 410] {
                let size: DynamicTypeSize = width == 355 ? .accessibility2 : .large
                let content = OverviewContent(model: model, mode: mode, now: now)
                    .environment(\.dynamicTypeSize, size)
                let image = try render(content, width: width, name: "overview-\(mode)-\(Int(width))",
                                       scheme: mode == .used ? .light : .dark)
                XCTAssertGreaterThan(image.size.height, 250)
            }
        }
    }

    func testEmailVisibilityLastsForThisDashboardOnly() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let repo = Repository(store: store, client: Client { try await service.reply($0) })
        let model = Dashboard(store: store, repo: repo)
        await model.connect(address: "https://example.invalid", token: TestService.input)
        let now = try XCTUnwrap(model.snapshot?.receivedAt)
        XCTAssertTrue(model.showsEmail)
        XCTAssertEqual(model.route, .overview)
        let actions = TimelineView(.periodic(from: now, by: 60)) { _ in
            DashboardActions(model: model, now: now)
        }
        let visible = try render(actions, width: 132, name: "actions-visible")
        XCTAssertEqual(visible.size.height, 44, accuracy: 1)
        let wide = try render(actions, width: 320, name: "actions-wide")
        XCTAssertEqual(wide.size.height, visible.size.height, accuracy: 1)
        model.showsEmail.toggle()
        model.route = .pool(.codex)
        model.expanded.insert("codex/0/账号 0001")
        model.openSettings()
        model.closeSettings()
        XCTAssertFalse(model.showsSettings)
        model.restore()
        await model.sync()
        XCTAssertFalse(model.showsEmail)
        XCTAssertTrue(Dashboard(store: store, repo: repo).showsEmail)
        let hidden = try render(actions, width: 132, name: "actions-hidden")
        XCTAssertNotEqual(visible.pngData(), hidden.pngData())
        model.showsEmail.toggle()
        XCTAssertTrue(model.showsEmail)
        XCTAssertTrue(model.expanded.contains("codex/0/账号 0001"))
    }

    func testHiddenRowsMatchNumberedAccountsIncludingFable() async throws {
        // Compare the whole rendered row with a fixture that contains only the expected names.
        func dashboard(numbered: Bool) async throws -> Dashboard {
            let store = try temporaryStore()
            try store.replace(with: Session(id: UUID(), base: try Endpoint.base("https://example.invalid"),
                                            serviceId: "test", token: "fixture", scopes: ["summary", "detail"]))
            let client = Client { request in
                let body: String
                switch request.url?.path {
                case "/v1/summary":
                    body = #"{"schemaVersion":1,"revision":"a","generatedAt":"2026-01-01T10:00:00Z","pools":[{"id":"claude","label":"Claude","period":"7d","status":"ok"},{"id":"codex","label":"Codex","period":"7d","status":"ok"}]}"#
                case "/v1/pools/claude":
                    let first = numbered ? "账号 1" : "private.first@example.org"
                    let second = numbered ? "账号 2" : "private.second+test@example.org"
                    let fallback = numbered ? "账号 3" : "账号 9876"
                    let remarkA = numbered ? "" : #","remark":"Aster""#
                    let remarkB = numbered ? "" : #","remark":"Beryl""#
                    body = #"""
                    {"id":"claude","label":"Claude","usableFablePct":40,"accounts":[
                      {"label":"id-777","email":"\#(first)"\#(remarkA),"plan":"Pro","windows":[]},
                      {"label":"id-888","email":"\#(second)"\#(remarkB),"plan":"Max","windows":[{"period":"fable/7d","estimated":false,"usedPct":25}]},
                      {"label":"\#(fallback)","plan":"Max","windows":[{"period":"fable/7d","estimated":false,"usedPct":60}]}]}
                    """#
                case "/v1/pools/codex":
                    let label = numbered ? "账号 1" : "fallback@example.org"
                    body = #"{"id":"codex","label":"Codex","accounts":[{"label":"\#(label)","email":" ","plan":"Pro","windows":[]}]}"#
                case "/v1/forecast": body = #"{"events":[]}"#
                default: throw ServiceError.unavailable
                }
                return (Data(body.utf8), 200)
            }
            let model = Dashboard(store: store, repo: Repository(store: store, client: client))
            model.showsEmail = numbered
            await model.sync()
            model.expanded.insert("claude/1/id-888")
            return model
        }
        let hidden = try await dashboard(numbered: false)
        let reference = try await dashboard(numbered: true)
        for route in [Route.pool(.claude), .pool(.codex)] {
            hidden.route = route
            reference.route = route
            let provider = try XCTUnwrap(hidden.selection)
            let pool = try XCTUnwrap(hidden.pools.first { $0.id == provider })
            XCTAssertFalse(try XCTUnwrap(hidden.details[provider]).accounts.isEmpty)
            let now = try XCTUnwrap(hidden.snapshot?.summary.generatedAt)
            for width: CGFloat in [320, 834] {
                func rows(_ model: Dashboard, _ name: String) throws -> Data {
                    let view = DetailContent(model: model, pool: pool, mode: .used, wide: width >= 625, now: now)
                        .fixedSize(horizontal: false, vertical: true) // Match the enclosing ScrollView.
                    let image = try render(view, width: width, name: "\(name)-\(route)-\(Int(width))",
                                           scheme: width == 320 ? .light : .dark)
                    return try XCTUnwrap(image.pngData())
                }
                let expected = try rows(reference, "reference")
                XCTAssertEqual(try rows(hidden, "hidden"), expected, "\(route) at \(width)")
                hidden.showsEmail.toggle()
                XCTAssertNotEqual(try rows(hidden, "visible"), expected)
                hidden.showsEmail.toggle()
                XCTAssertTrue(hidden.expanded.contains("claude/1/id-888"))
            }
        }
    }

    func testWalletUnknownDatesAndUrgencyBoundary() throws {
        let now = try Date("2026-01-01T10:00:00Z", strategy: .iso8601)
        let expiry = now.addingTimeInterval(86400)
        func check(_ time: Date, _ color: Color, _ name: String) throws {
            let value = WalletExpiry(date: expiry, now: time)
            let reference = Text(Stamp.time(expiry, now: time) + " 到期").foregroundStyle(color)
            let actual = try render(value, width: 240, name: "wallet-" + name)
            let expected = try render(reference, width: 240, name: "reference-" + name)
            XCTAssertEqual(actual.pngData(), expected.pngData())
        }
        try check(now, .secondary, "24h")
        try check(now.addingTimeInterval(1), .orange, "under-24h")
        func label(_ input: String, _ name: String) throws -> UIImage {
            let wallet = try Wire.decode(Details.Wallet.self, Data(input.utf8))
            let view = VStack(spacing: 0) { Color.clear.frame(height: 2); WalletLabel(wallet: wallet, now: now) }
            return try render(view, width: 215, name: "wallet-" + name)
        }
        let unknown = try label(#"{"credits":null,"quantity":null,"expiries":[]}"#, "unknown")
        let zero = try label(WalletFixture.empty, "zero")
        let undated = try label(#"{"credits":0,"quantity":1,"expiries":[null]}"#, "undated")
        XCTAssertEqual(unknown.pngData(), zero.pngData())
        XCTAssertEqual(zero.size.height, 2, accuracy: 0.5)
        XCTAssertGreaterThan(undated.size.height, zero.size.height)
    }

    func testLegacyAggregateAndHistoryOnDetailFailure() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let model = Dashboard(store: store, repo: Repository(store: store, client: Client { try await service.reply($0) }))
        await service.setCodex(#"{"id":"codex","label":"Codex","accounts":[{"label":"Example","plan":"Plus","windows":[]}],"wallet":{"credits":12.5,"expiries":[null,"2026-01-01T12:00:00Z"]}}"#)
        await model.connect(address: "https://example.invalid", token: TestService.input)
        let pool = try XCTUnwrap(model.pools.first)
        let now = try XCTUnwrap(model.snapshot?.summary.generatedAt)
        let view = DetailContent(model: model, pool: pool, mode: .used, wide: false, now: now)
        _ = try render(view, width: 375, name: "legacy-aggregate")
        let wallet = try XCTUnwrap(model.details[.codex]?.wallet)
        XCTAssertEqual(wallet.cards(by: [], at: now).count, 1)
        XCTAssertNil(wallet.cards(by: [], at: now).first?.owner)
        await service.setDetailStatus(503)
        await model.sync()
        XCTAssertTrue(model.detailErrors[.codex]?.contains("沿用") == true)
        XCTAssertEqual(model.currentDetail(.codex, at: now)?.wallet?.credits, 12.5)
        _ = try render(view, width: 375, name: "legacy-history")
        await service.setDetailStatus(403)
        await model.sync()
        XCTAssertNil(model.currentDetail(.codex, at: now))
        XCTAssertEqual(model.detailErrors[.codex], "当前连接无权查看账号明细。")
        XCTAssertNotNil(model.session)
    }

    func testDatedCardOwnersSortWithoutUndatedRows() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let model = Dashboard(store: store, repo: Repository(store: store, client: Client { try await service.reply($0) }))
        let body = WalletFixture.detail()
            .replacingOccurrences(of: WalletFixture.empty, with: #"{"credits":0,"quantity":2,"expiries":["2026-01-03T10:00:00Z","2026-01-01T11:00:00Z"]}"#)
            .replacingOccurrences(of: #""quantity":2,"expiries":[null,"2026-01-01T12:00:00Z"]"#,
                                  with: #""quantity":4,"expiries":[null,"2026-01-01T12:00:00Z","2026-01-03T10:00:00Z","2026-01-01T11:00:00Z"]"#)
        await service.setCodex(body)
        await model.connect(address: "https://example.invalid", token: TestService.input)
        let pool = try XCTUnwrap(model.pools.first)
        let now = try XCTUnwrap(model.snapshot?.summary.generatedAt)
        let detail = try XCTUnwrap(model.details[.codex])
        let wallet = try XCTUnwrap(detail.wallet)
        let owners = detail.accounts.compactMap { account in account.wallet.map { (account.label, $0) } }
        XCTAssertEqual(wallet.countText(at: now), "重置卡 4 张")
        XCTAssertEqual(wallet.cards(by: owners, at: now).map(\.owner), ["B", "A", "B"])
        model.showsEmail = false
        model.expanded.insert("codex/key/opaque-b")
        _ = try render(DetailContent(model: model, pool: pool, mode: .used, wide: true, now: now),
                       width: 834, name: "wallet-sorted")
    }

    func testCodexCollapsedRowsFollowWalletSwap() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let model = Dashboard(store: store, repo: Repository(store: store, client: Client { try await service.reply($0) }))
        await service.setCodex(WalletFixture.detail())
        await model.connect(address: "https://example.invalid", token: TestService.input)
        let pool = try XCTUnwrap(model.pools.first)
        let now = try XCTUnwrap(model.snapshot?.summary.generatedAt)
        func rows(_ name: String) throws -> Data {
            let view = DetailContent(model: model, pool: pool, mode: .used, wide: true, now: now)
                .fixedSize(horizontal: false, vertical: true)
            let image = try render(view, width: 834, name: name)
            return try XCTUnwrap(image.pngData())
        }
        let first = try rows("wallet-before")
        let total = try XCTUnwrap(model.details[.codex]?.wallet)
        await service.setCodex(WalletFixture.detail(swapped: true))
        await model.sync()
        XCTAssertEqual(model.details[.codex]?.wallet?.credits, total.credits)
        XCTAssertEqual(model.details[.codex]?.wallet?.expiries, total.expiries)
        XCTAssertNotEqual(try rows("wallet-after"), first, "Swapping complete wallets must change collapsed Codex rows")
    }

    func testCodexExpansionSurvivesRefreshAndReordering() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let model = Dashboard(store: store, repo: Repository(store: store, client: Client { try await service.reply($0) }))
        await service.setCodex(WalletFixture.detail())
        await model.connect(address: "https://example.invalid", token: TestService.input)
        let pool = try XCTUnwrap(model.pools.first)
        let now = try XCTUnwrap(model.snapshot?.summary.generatedAt)
        model.route = .pool(.codex)
        model.showsEmail = false
        func rows(_ name: String, width: CGFloat = 834, size: DynamicTypeSize = .large,
                  mode: Mode = .used, time: Date? = nil) throws -> UIImage {
            let view = DetailContent(model: model, pool: pool, mode: mode, wide: width >= 625, now: time ?? now)
                .environment(\.dynamicTypeSize, size).fixedSize(horizontal: false, vertical: true)
            return try render(view, width: width, name: "wallet-" + name, scheme: mode == .used ? .light : .dark)
        }
        let closed = try rows("closed")
        model.expanded.insert("codex/key/opaque-a")
        let open = try rows("open")
        XCTAssertGreaterThan(open.size.height, closed.size.height + 60, "Account A opens with window details and only its dated card")
        await service.setCodex(WalletFixture.detail(reversed: true))
        await model.sync()
        let reordered = try rows("reordered")
        XCTAssertEqual(reordered.size.height, open.size.height, accuracy: 1)
        XCTAssertNotEqual(reordered.pngData(), open.pngData())
        let later = try rows("expired", time: now.addingTimeInterval(7200))
        XCTAssertLessThan(later.size.height, reordered.size.height, "The known card expires exactly at the deadline")
        let summary = reordered
        let remaining = try rows("remaining", mode: .left)
        XCTAssertEqual(remaining.size.height, summary.size.height, accuracy: 1)
        XCTAssertNotEqual(remaining.pngData(), summary.pngData())
        let wallets = try XCTUnwrap(model.details[.codex]?.accounts).compactMap(\.wallet)
        XCTAssertEqual(wallets.map { $0.countText(at: now) }, ["", "重置卡 2 张"])
        XCTAssertEqual(wallets.map(\.balanceText), ["", "12.50 Credits"])
        let narrow = try rows("narrow", width: 320, mode: .left)
        let large = try rows("large", width: 320, size: .accessibility2, mode: .left)
        XCTAssertGreaterThan(large.size.height, narrow.size.height)
        model.showsEmail = true
        XCTAssertNotEqual(try rows("visible").pngData(), summary.pngData())
        _ = try rows("long-address", width: 320, size: .accessibility2)
        await service.setCodex(WalletFixture.detail(reversed: true, numbered: true))
        await model.sync()
        XCTAssertEqual(try rows("numbered").pngData(), summary.pngData(), "All balance and card names follow the same privacy switch")
        let cache = try JSONEncoder().encode(XCTUnwrap(store.snapshot()))
        for value in ["example.org", "opaque-", "accountKey", "wallet", "credits", "expiries", "quantity"] {
            XCTAssertFalse(String(decoding: cache, as: UTF8.self).contains(value))
        }
    }

    func testLocalRemovalAndReconnect() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let client = Client { request in try await service.reply(request) }
        let repo = Repository(store: store, client: client)
        let model = Dashboard(store: store, repo: repo)
        let address = "https://example.invalid"
        await model.connect(address: address, token: TestService.input)
        let original = try XCTUnwrap(model.session?.id)
        let saved = try XCTUnwrap(store.snapshot())
        let requestsBefore = await service.requests
        model.route = .pool(.codex)
        model.expanded.insert("row")
        model.openSettings()
        await model.connect(address: "https://another.invalid", token: TestService.input)
        model.closeSettings()
        XCTAssertFalse(model.showsSettings)
        XCTAssertEqual(model.route, .pool(.codex))
        XCTAssertEqual(try store.session()?.id, original)
        XCTAssertEqual(store.snapshot()?.receivedAt, saved.receivedAt)
        XCTAssertEqual(store.snapshot()?.summary.revision, saved.summary.revision)
        XCTAssertNotNil(model.details[.codex]?.wallet)
        XCTAssertNotNil(model.forecast)
        XCTAssertTrue(model.expanded.contains("row"))

        model.openSettings()
        model.disconnect()
        XCTAssertNil(try store.session())
        XCTAssertNil(store.snapshot())
        XCTAssertNil(Dashboard(store: store, repo: repo).session)
        XCTAssertNil(model.session)
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.forecast)
        XCTAssertTrue(model.details.isEmpty && model.expanded.isEmpty)
        XCTAssertEqual(model.route, .overview)
        let requestsAfter = await service.requests
        XCTAssertEqual(requestsAfter, requestsBefore)
        await model.connect(address: address, token: TestService.input)
        XCTAssertNotEqual(try XCTUnwrap(model.session?.id), original)
        XCTAssertEqual(model.selection, .codex)
    }

    func testConnectToRevocation() async throws {
        let store = try temporaryStore()
        let service = TestService()
        let client = Client { request in try await service.reply(request) }
        let repo = Repository(store: store, client: client)
        let model = Dashboard(store: store, repo: repo)
        await model.connect(address: "https://example.invalid", token: " \(TestService.input)\n")
        XCTAssertEqual(try store.session()?.token, "fixture")
        XCTAssertEqual(Dashboard(store: store, repo: repo).session?.id, model.session?.id)
        let pool = try XCTUnwrap(model.pools.first)
        XCTAssertEqual(model.selection, .codex)
        XCTAssertEqual(model.details[.codex]?.accounts.first?.windows.first?.usedPct, 28)
        XCTAssertEqual(model.details[.codex]?.wallet?.credits, 0)
        XCTAssertEqual(model.forecast?.events.first?.recoveryPp, 12)
        let generated = try XCTUnwrap(model.snapshot?.summary.generatedAt)
        for mode in Mode.allCases {
            let list = EventsView(model: model, mode: mode, now: generated).frame(width: 250)
            let image = try XCTUnwrap(ImageRenderer(content: list).uiImage)
            XCTAssertGreaterThanOrEqual(image.size.height, 44)
        }
        XCTAssertEqual(model.details[.codex]?.accounts.first?.displayName,
                       "long.account.name.for.testing.wrapping.in.split.screen@example.org")
        model.expanded.insert("codex/0/账号 0001")
        for width: CGFloat in [320, 580, 625, 834] {
            let detail = DetailContent(model: model, pool: pool, mode: .left, wide: width >= 625, now: generated)
            let image = try render(detail, width: width, name: "detail-\(Int(width))", scheme: width == 580 ? .dark : .light)
            XCTAssertGreaterThan(image.size.height, 200)
        }
        await service.setDetailStatus(403)
        await model.sync()
        XCTAssertNil(model.details[.codex])
        XCTAssertNotNil(model.session)
        XCTAssertNotNil(model.snapshot)
        await service.setDetailStatus(401)
        await model.sync()
        XCTAssertNil(model.session)
        XCTAssertEqual(model.message, ServiceError.expired.localizedDescription)
        XCTAssertNil(model.forecast)
        XCTAssertNil(store.snapshot())
        XCTAssertNil(try store.session())
    }

    func testBrandAssetsAndTitle() throws {
        for asset in ["QuotaPaceLogo"] + Provider.allCases.map(\.asset) {
            XCTAssertNotNil(UIImage(named: asset))
        }
        for appearance in [ColorScheme.light, .dark] {
            let brand = BrandTitle().environment(\.colorScheme, appearance)
            let image = try XCTUnwrap(ImageRenderer(content: brand).uiImage)
            XCTAssertGreaterThan(image.size.width, image.size.height)
        }
    }

    func testFableSeparatesQuotaFromPace() throws {
        let detail = try Wire.decode(Details.self, Data(#"{"id":"claude","label":"Claude","accounts":[],"fable":{"usedPct":28,"expectedUsedPct":54,"paceUsedPp":-26,"recoveryPp":17},"usableFablePct":22}"#.utf8))
        for mode in Mode.allCases {
            for width: CGFloat in [220, 410] {
                let view = FableReading(detail: detail, mode: mode).frame(width: width)
                let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
                XCTAssertGreaterThan(image.size.height, 50)
            }
        }
    }

    func testProviderLayouts() throws {
        let pool = Pool(id: .claude, label: "Claude", period: "7d", usedPct: 72, expectedUsedPct: 58,
                        paceUsedPp: 14, nextResetAt: Date().addingTimeInterval(3600), recoveryPp: 47,
                        status: .ok, reason: nil, observedAt: Date(), checkedAt: Date())
        for mode in Mode.allCases {
            for layout in [PoolLayout.small, .medium, .large, .sidebar] {
                let view = PoolRow(pool: pool, mode: mode, now: Date(), layout: layout)
                let image = try render(view, width: layout == .small ? 138 : 310,
                                       name: "row-\(layout)-\(mode)", scheme: mode == .used ? .light : .dark)
                XCTAssertLessThanOrEqual(image.size.height, layout == .medium ? 42 : 140)
            }
        }
    }
}