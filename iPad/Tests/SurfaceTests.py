"""Offline checks for app and extension targets, without starting a simulator."""
import json
import shutil
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def source(name):
    return (ROOT / name).read_text()


class SurfaceTests(unittest.TestCase):
    def test_brand_is_outside_navigation(self):
        app = source("App/QuotaPaceApp.swift")
        window = app.split("WindowGroup {")[1].split(".onOpenURL")[0]
        self.assertLess(window.find("BrandTitle("), window.find("ConnectionView("))
        self.assertIn("BrandTitle(", window)
        self.assertIn("DashboardView(", window)
        self.assertIn("SettingsView(", window)
        shared = source("Shared/Presentation.swift")
        self.assertRegex(shared, r'(?s)struct BrandTitle.*?Image\("QuotaPaceLogo"\).*?Text\("QuotaPace"\)')
        self.assertIn("BrandTitle(", source("Widget/QuotaPaceWidget.swift"))

    @unittest.skipUnless(shutil.which("magick"), "ImageMagick required for pixel comparison")
    def test_home_icon_matches_header(self):
        icon = ROOT / "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
        header = ROOT / "Shared/Logos.xcassets/QuotaPaceLogo.imageset/icon-192.png"
        size = subprocess.check_output(["magick", "identify", "-format", "%wx%h %[opaque]", icon], text=True)
        self.assertEqual(size.lower(), "1024x1024 true")

        def pixels(path):
            return subprocess.check_output(["magick", path, "-resize", "64x64!", "-depth", "8", "RGB:-"])

        # Allow for antialiasing at different source resolutions.
        actual, reference = pixels(icon), pixels(header)
        self.assertEqual(len(actual), len(reference))
        mse = sum((a - b) ** 2 for a, b in zip(actual, reference)) / len(reference)
        self.assertLess(mse ** 0.5, 6)

    def test_images_in_both_targets(self):
        for image, filename in [("QuotaPaceLogo", "icon-192"), ("claude", "claude"),
                                ("codex", "codex"), ("gemini", "gemini"), ("opencode", "opencode")]:
            folder = ROOT / "Shared/Logos.xcassets" / (image + ".imageset")
            self.assertTrue((folder / "Contents.json").is_file(), image)
            item = json.loads((folder / "Contents.json").read_text())["images"][0]
            self.assertEqual((folder / item["filename"]).read_bytes(),
                             (ROOT.parent / "Web/public" / (filename + ".png")).read_bytes())
        phases = source("QuotaPace.xcodeproj/project.pbxproj").split("Begin PBXResourcesBuildPhase")[1]
        self.assertEqual(phases.count("Logos.xcassets in Resources"), 2)

    def test_email_control_in_shared_header_is_session_only(self):
        app = source("App/QuotaPaceApp.swift")
        window = app.split("WindowGroup {")[1].split("Divider()")[0]
        self.assertIn("DashboardActions(model: model", window)
        actions = app.split("struct DashboardActions:")[1].split("struct ConnectionView:")[0]
        self.assertIn('model.showsEmail ? "eye" : "eye.slash"', actions)
        self.assertIn('model.showsEmail ? "隐藏邮箱" : "显示邮箱"', actions)
        self.assertIn(".accessibilityLabel(", actions.split("arrow.clockwise")[0])
        self.assertIn(".help(", actions)
        self.assertIn("model.showsEmail.toggle()", actions)
        self.assertIn("@Published var showsEmail = true", source("App/Dashboard.swift"))
        for path in ["App/QuotaPaceApp.swift", "App/DetailView.swift", "App/Dashboard.swift"]:
            self.assertNotRegex(source(path), r"(?i)(AppStorage|SceneStorage|UserDefaults).*email")

    def test_long_email_only_in_account_detail(self):
        detail = source("App/DetailView.swift")
        self.assertIn(r'let displayName = model.showsEmail ? account.displayName : "账号 \(index + 1)"', detail)
        self.assertIn("Text(verbatim: displayName)", detail)
        self.assertEqual(detail.count("account.displayName"), 1)
        self.assertIn("let remark = model.showsEmail ? account.remarkText : nil", detail)
        self.assertIn("let address = model.showsEmail ? account.addressText : nil", detail)
        self.assertIn("Text(verbatim: remark)", detail)
        self.assertIn("Text(verbatim: address)", detail)
        self.assertIn(".foregroundColor(.secondary)", detail)
        self.assertNotRegex(detail, r"\.(accessibility\w+|help)\([^\n]*(account\.|key\b)")
        self.assertNotIn(".blur(", detail)
        self.assertIn(".privacySensitive()", detail)
        self.assertTrue(".typesettingLanguage(" in detail, "avoid inserting word hyphens in identifiers")
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", detail)
        for path in ["App/SettingsView.swift", "Shared/Storage.swift", "Widget/QuotaPaceWidget.swift",
                     "Shared/Presentation.swift"]:
            self.assertNotRegex(source(path), r"(?i)email|邮箱|account\.displayName")

    def test_expanded_account_shows_its_own_observation_and_reset(self):
        content = source("App/DetailView.swift").rsplit("if open {", 1)[1].split("private func reading", 1)[0]
        self.assertIn("account.observedAt", content)
        self.assertIn("更新于", content)
        self.assertIn("window.resetAt.map", source("App/DetailView.swift"))

    def test_wallet_names_and_ids_stay_out_of_shared_surfaces(self):
        for path in ["Shared/Storage.swift", "Shared/Presentation.swift", "Widget/QuotaPaceWidget.swift"]:
            self.assertNotRegex(source(path), r"(?i)accountKey|\.wallet\b|credits|expiries|重置卡")
        detail = source("App/DetailView.swift")
        self.assertNotRegex(detail, r"\.(accessibility\w+|help)\([^\n]*(accountKey|displayName|email|row\.id|account\.label)")
        app = source("App/QuotaPaceApp.swift")
        wallet = app.split("struct WalletLabel:")[1]
        self.assertNotRegex(wallet, r"accountKey|displayName|\.email|\.label\b|\bmode\b")
        self.assertIn(".privacySensitive()", wallet)
        self.assertNotIn("七天内到期", detail)

    def test_provider_card_has_one_target_and_no_asset_placeholders(self):
        app = source("App/QuotaPaceApp.swift")
        card = app.split("ForEach(model.pools) { pool in")[1].split('Text("近期重置")')[0]
        self.assertEqual(card.count("Button {"), 1)
        self.assertIn(".contentShape(Rectangle())", card)
        self.assertIn(".accessibilityElement(children: .combine)", card)
        self.assertIn("configuration.isPressed", app)
        self.assertEqual(app.split("struct WeeklyReading:")[1].count('"chevron.right"'), 1)
        detail = source("App/DetailView.swift")
        for text in ["已知", "余额未知", "重置卡未知", "到期时间未知", "待核实", "账号余额", "cardsOpen", "DisclosureGroup", "isFable"]:
            self.assertFalse(text in app + detail + source("Shared/Endpoint.swift"), text)
        self.assertIn(".dated(at: now)", detail)
        self.assertLess(detail.index("ForEach(accounts)"), detail.index(".cards(by:"))

    def test_single_detail_pins_provider_above_scroll(self):
        detail = source("App/DetailView.swift")
        container = detail.split("struct DetailContent:")[0]
        self.assertIn("ProviderHeader(", container)
        self.assertLess(container.index("ProviderHeader("), container.index("ScrollView {"))
        self.assertEqual(detail.count("ForEach(accounts)"), 1)
        self.assertIn("fable.forecast", detail)
        self.assertIn("provider: pool.id", detail)
        self.assertIn("通用", detail)
        self.assertNotIn(".route = .fable", detail)
        self.assertNotIn(".route = .wallet", detail)

    def test_full_page_waits_keep_cached_content_and_local_progress(self):
        app = source("App/QuotaPaceApp.swift")
        settings = source("App/SettingsView.swift")
        detail = source("App/DetailView.swift")
        self.assertIn("model.busy && model.snapshot == nil", app)
        self.assertIn("model.busy && model.forecast == nil", detail)
        self.assertIn("editor.busy && editor.value == nil", settings)
        self.assertIn("if editor.busy { ProgressView()", settings)
        self.assertIn("if model.busy { ProgressView() } else", app)
        self.assertIn("if model.busy { ProgressView() }", detail)
        self.assertIn("PageProgress(", detail.split("struct DetailContent:")[1].split("private struct AccountRow")[0])
        self.assertIn(".frame(maxWidth: .infinity, maxHeight: .infinity)", app.split("struct PageProgress:")[1])

    def test_sidebar_and_account_surfaces(self):
        app = source("App/QuotaPaceApp.swift")
        detail = source("App/DetailView.swift")
        self.assertIn("NavigationSplitView(", app)
        for title in ["额度概览", "近期重置", "Fable", "重置卡"]:
            self.assertIn(title, app + detail)
        for title in ["账号明细", "七天重置预测", "通用", "Fable"]:
            self.assertIn(title, detail)
        for text in ["进度条显示原始", "已计入通用", "轨道始终", "已连接 QuotaPace", "服务检查", "假设此后"]:
            self.assertNotIn(text, app + detail)
        self.assertIn(".refreshable", app)
        self.assertIn(".refreshable", detail)

    def test_matching_version_across_targets(self):
        project = source("QuotaPace.xcodeproj/project.pbxproj")
        self.assertEqual(project.count("MARKETING_VERSION = 1.1.3;"), 6)
        self.assertEqual(project.count("CURRENT_PROJECT_VERSION = 11;"), 6)

    def test_offline_about_uses_installed_version(self):
        settings = source("App/SettingsView.swift")
        device = settings.split("struct DeviceSettings:")[1]
        self.assertIn('Text("关于")', device)
        self.assertIn('LabeledContent("QuotaPace"', device)
        for key in ["CFBundleShortVersionString", "CFBundleVersion"]:
            self.assertIn(f'Bundle.main.object(forInfoDictionaryKey: "{key}")', device)
        self.assertNotIn("1.0.4", device)
        self.assertNotIn('if model.session != nil', source("App/QuotaPaceApp.swift").split("Divider()")[0])
        self.assertIn("if model.session == nil", settings.split("struct SettingsView:")[1])

    def test_reading_time_in_app_and_widget(self):
        app = source("App/QuotaPaceApp.swift")
        widget = source("Shared/Presentation.swift")
        self.assertNotIn("实测", app + widget + source("App/SettingsView.swift"))
        self.assertIn("ReadingTime(pool: pool, now: now)", app)
        self.assertIn("ReadingTime(pool: pool, now: now, compact: true)", widget.split("struct PoolRow:")[1])
        self.assertIn("pool.readingTime(at: now)", widget)

    def test_seven_day_forecast_is_a_list_of_changes(self):
        detail = source("App/DetailView.swift")
        for removed in ["Charts", "Chart(", "ForecastChart", "AreaMark", "LineMark", ".chart", "AxisMarks", "→",
                        "change.before", "change.after", "last.after", "重置后"]:
            self.assertFalse(removed in detail, removed)
        self.assertIn("EventsView(", source("App/QuotaPaceApp.swift"))
        self.assertEqual(detail.count("EventsView("), 3)
        events = detail.split("struct EventsView:")[1]
        for text in [".upcoming(", "Stamp.time(", "ProviderTitle(", "mode.recovery(event.recoveryPp)"]:
            self.assertIn(text, events)
        self.assertNotRegex(events, r"mode\.percent|UsageBar|Grid\(|Table\(")

    def test_next_reset_uses_recovery_only(self):
        detail = source("App/DetailView.swift")
        for path, field in [("App/QuotaPaceApp.swift", "pool.recoveryPp"), ("App/QuotaPaceApp.swift", "fable.recoveryPp"),
                            ("Shared/Presentation.swift", "pool.recoveryPp")]:
            code = source(path)
            self.assertTrue("mode.reset(" in code, path)
            self.assertIn(field, code)
            self.assertNotIn("afterUsedPct", code)
            self.assertNotIn("重置后", code)
        self.assertNotIn("expiry.formatted", detail)
        self.assertNotIn("short: true", source("Widget/QuotaPaceWidget.swift"))

    def test_only_device_settings_can_edit_perspective(self):
        app = source("App/QuotaPaceApp.swift")
        settings = source("App/SettingsView.swift")
        device = settings.split("struct DeviceSettings:")[1]
        readings = app.split("struct DashboardView:")[1] + source("App/DetailView.swift") + source("Shared/Presentation.swift")
        self.assertNotRegex(readings, r'Picker\(|\$mode|@Binding var mode|@AppStorage\("perspective"\)')
        self.assertEqual(app.count('@AppStorage("perspective")'), 1)
        self.assertIn("SettingsView(model: model, mode: $mode)", app)
        self.assertIn("DashboardView(model: model, mode: mode)", app)
        self.assertEqual(settings.count("selection: $mode"), 1)
        self.assertIn('Picker("额度视角", selection: $mode)', device)
        self.assertIn("Mode.allCases", device)
        widget = source("Widget/QuotaPaceWidget.swift")
        self.assertIn('default: .used) var perspective', widget)
        self.assertIn('entry.configuration.perspective.mode', widget)
        self.assertIn('entry.configuration.providers', widget)
        self.assertIn('opencodeGo = "opencode-go"', widget)
        self.assertIn('@Parameter(title: "第 1 家", default: .automatic)', widget)
        self.assertIn('@Parameter(title: "第 2 家", default: .automatic)', widget)
        self.assertIn('@Parameter(title: "第 3 家", default: .automatic)', widget)
        self.assertNotIn("@AppStorage", widget)

    def test_account_readings_include_perspective(self):
        detail = source("App/DetailView.swift")
        reading = detail.split("private func reading(")[1].split("private func accountName(")[0]
        self.assertIn("QuotaValue(mode: mode, used: window.displayUsed", reading)
        self.assertIn("window.estimated", reading)
        self.assertNotIn('Text("周额度\\(mode.rawValue)', detail)

    def test_labeled_readings_and_fable_pace(self):
        app = source("App/QuotaPaceApp.swift")
        shared = source("Shared/Presentation.swift")
        self.assertTrue("struct QuotaValue:" in shared)
        value = shared.split("struct QuotaValue:")[1].split("enum PoolLayout")[0]
        self.assertLess(value.index("Text(mode.rawValue)"), value.index("mode.percent("))
        self.assertIn(".caption", value)
        self.assertIn("QuotaValue(", shared.split("struct PoolRow:")[1])
        self.assertIn("QuotaValue(", app.split("struct WeeklyReading:")[1].split("struct FableReading:")[0])
        fable = app.split("struct FableReading:")[1].split("struct WalletLabel:")[0]
        self.assertLess(fable.index("QuotaValue("), fable.index("UsageBar("))
        self.assertLess(fable.index("UsageBar("), fable.index("mode.pace("))
        self.assertIn(".padding(.horizontal, rowInset)", app)

    def test_medium_widget_identifies_the_reused_reading(self):
        row = source("Shared/Presentation.swift").split("if layout == .medium {")[1].split("} else { bar }")[0]
        self.assertIn("pool.warning(at: now)", row)
        self.assertIn("pool.reusedAge(at: now)", row)

    def test_fable_issues_and_first_sync_are_scoped(self):
        app = source("App/QuotaPaceApp.swift")
        fable = app.split("struct FableReading:")[1].split("struct WalletLabel:")[0]
        self.assertIn("fable.notice", fable)
        self.assertIn('case "pending"', source("Shared/Model.swift"))
        self.assertNotIn("estimated: pool.isEstimated, now: now", app + source("App/DetailView.swift"))

    def test_detail_and_forecast_failures_have_context(self):
        dashboard = source("App/Dashboard.swift")
        self.assertIn("当前连接无权查看账号明细", dashboard)
        self.assertIn("当前连接无权查看重置预测", dashboard)
        self.assertIn("沿用", dashboard)
        self.assertNotIn("detailErrors[id] = explanation(error)", dashboard)

    def test_scoped_notices_and_forecast(self):
        app = source("App/QuotaPaceApp.swift")
        detail = source("App/DetailView.swift")
        widget = source("Widget/QuotaPaceWidget.swift")
        self.assertNotIn("if let reason = pool.reason", app)
        self.assertNotIn("暂无重置事件", detail)
        self.assertIn("Forecast.emptyText", detail)
        self.assertIn(".forbidden", widget)
        self.assertIn(".expired", widget)
        self.assertNotIn(".reason", widget)

    def test_window_messages_follow_the_window(self):
        detail = source("App/DetailView.swift")
        reading = detail.split("private func reading(")[1].split("private func accountName(")[0]
        self.assertNotIn("重置时间未知", reading)
        self.assertIn("window.notice", reading)
        self.assertIn("window.pace", reading)
        self.assertIn("account.notice", detail)

    def test_read_only_account_details(self):
        detail = source("App/DetailView.swift")
        self.assertIn("WeeklyReading(", detail)
        self.assertIn("window.displayCap", detail)
        self.assertIn("window.displayExpected", detail)
        self.assertIn("window.usesEffective", detail)
        self.assertIn("window.weight", detail)
        self.assertIn("HStackLayout(alignment: .quotaTrack", detail)
        self.assertIn(".alignmentGuide(.quotaTrack)", detail)
        self.assertIn("UsageBar(", detail)
        app = "\n".join(path.read_text() for path in (ROOT / "App").glob("*.swift"))
        code = app + source("Shared/Settings.swift")
        for removed in ["账号与额度", "管理账号", "计入额度", "恢复自动设置", "AccountEditor", "AccountSettings",
                        "manageAccounts", "settingsProvider", "resetAccount", "case account(", "ServerSettings.Account"]:
            self.assertFalse(removed in code, removed)
        self.assertNotRegex(source("Shared/Settings.swift"), r"\baccounts?\b")

    def test_single_refresh_threshold_and_separate_gemini(self):
        settings = source("App/SettingsView.swift")
        refresh = settings.split("struct RefreshSettings:")[1].split("struct DeviceSettings:")[0]
        sources = settings.split("struct SourceSettings:")[1].split("struct SourceEditor:")[0]
        self.assertEqual(refresh.count("TextField("), 1)
        for label in ["账号状态超过", "分钟时刷新", ".numberPad", ".refresh("]:
            self.assertIn(label, refresh)
        self.assertNotRegex(refresh, r"Toggle\(|[Gg]emini|[Mm]agpie")
        self.assertIn("Gemini CLI", sources)
        self.assertIn(".gemini(", sources)
        self.assertNotIn(".refresh(", sources)
        code = settings + source("App/QuotaPaceApp.swift") + source("Shared/Settings.swift")
        for obsolete in ["同步间隔", "syncMinutes", "magpieMinutes", "geminiMinutes", "refreshStale"]:
            self.assertFalse(obsolete in code, obsolete)

    def test_gemini_caps_editor_has_two_independent_windows(self):
        settings = source("App/SettingsView.swift")
        sources = settings.split("struct SourceSettings:")[1].split("struct SourceEditor:")[0]
        self.assertEqual(sources.count('Button("上限")'), 1)
        self.assertIn("if let caps = settings.geminiCaps", sources)
        self.assertIn(".init(legacy: caps)", sources)
        self.assertIn('Text("Gemini 上限")', sources)
        for label in ["5 小时额度（%）", "每周额度（%）"]:
            self.assertIn(label, sources)
        self.assertEqual(sources.count('TextField("100"'), 2)
        self.assertNotIn("账号上限", sources)
        self.assertNotIn("沿用账号上限", sources)
        self.assertIn("try draft.action()", sources)
        self.assertIn(".geminiCaps(", source("Shared/Settings.swift"))
        self.assertIn(".accessibilityLabel(\"Gemini CLI\")", sources)

    def test_gemini_rows_and_editor_use_the_shared_settings_flow(self):
        settings = source("App/SettingsView.swift")
        sources = settings.split("struct SourceSettings:")[1].split("struct SourceEditor:")[0]
        self.assertRegex(settings, r"ScrollView \{\s*Group \{\s*switch page \{\s*case .sources: SourceSettings")
        for item in ["if let rows = settings.geminiAccounts", "ForEach(rows)", "Text(verbatim: row.name)",
                     "row.stateLabel", "row.summary", "row.isOn", ".geminiAccount(", "暂未发现账号",
                     "新账号默认关闭", "暂停采集", 'Toggle("开启账号"', 'Picker("套餐"', "GeminiPlan.allCases",
                     "留空按 100%", "SaveRow(", "editor.apply("]:
            self.assertIn(item, sources)
        self.assertIn('LabeledContent("套餐")', sources)
        self.assertNotRegex(sources, r"Text\((verbatim: )?row\.id|@AppStorage")

    def test_connect_only_when_disconnected(self):
        app = source("App/QuotaPaceApp.swift")
        self.assertRegex(app, r"if model.session == nil \{\s*ConnectionView\(model: model\)\s*\} else \{\s*DashboardView")
        login = app.split("struct ConnectionView:")[1].split("struct DashboardView:")[0]
        self.assertIn('model.busy ? "正在连接…" : "连接服务器"', login)
        self.assertEqual(app.count("连接服务器"), 1)
        self.assertNotRegex(login, "设备凭证|钥匙串")
        self.assertNotIn("连接服务器", source("App/SettingsView.swift"))
        widget = source("Widget/QuotaPaceWidget.swift")
        self.assertIn('if !entry.connected { Text("连接服务器") }', widget)
        self.assertRegex(widget, r'if entry.connected \{\s*Button\(intent: SyncIntent\(')

    def test_delete_requires_local_confirmation(self):
        settings = source("App/SettingsView.swift")
        device = settings.split("struct DeviceSettings:")[1]
        for path in ["App/QuotaPaceApp.swift", "App/DetailView.swift", "Widget/QuotaPaceWidget.swift"]:
            self.assertNotIn("删除服务器", source(path))
        self.assertNotRegex(settings, "断开连接|本机权限|服务计算|编辑主屏幕|生效范围")
        self.assertIn("if let session = model.session", device)
        self.assertIn('Button("删除服务器", role: .destructive) { confirm = true }', device)
        self.assertIn('.alert("删除服务器？", isPresented: $confirm)', device)
        self.assertIn('Button("取消", role: .cancel) {}', device)
        self.assertIn('Button("删除服务器", role: .destructive) { model.disconnect() }', device)
        self.assertIn("仅从本机移除", device)
        self.assertIn("不影响服务器和其他设备", device)
        self.assertEqual(settings.count("model.disconnect()"), 1)

    def test_settings_controls_and_legacy_preferences(self):
        app = source("App/QuotaPaceApp.swift")
        settings = ROOT / "App/SettingsView.swift"
        self.assertTrue(settings.is_file())
        controls = settings.read_text()
        for label in ["来源", "自动刷新", "本机显示", "添加来源", "编辑来源", "移除来源",
                      "检测连接", "清除密钥",
                      "显示账号数", "外观", "删除服务器"]:
            self.assertIn(label, controls)
        for action in [".refresh(", ".source(", ".remove("]:
            self.assertIn(action, controls)
        self.assertIn("SecureField(", controls)
        self.assertIn(".confirmationDialog(", controls)
        self.assertIn("NavigationSplitView(", controls)
        self.assertIn('@AppStorage("perspective")', app)
        for key in ["showCount", "appearance"]:
            self.assertIn('@AppStorage("' + key + '")', app)
            self.assertIn('@AppStorage("' + key + '")', controls)
        self.assertIn(".preferredColorScheme(", app)
        self.assertIn("Task.sleep(", app)

    def test_large_text_overview_prioritizes_names_and_stacks_wallet(self):
        app = source("App/QuotaPaceApp.swift")
        weekly = app.split("struct WeeklyReading:")[1].split("struct FableReading:")[0]
        self.assertIn("totalWeight", weekly)
        self.assertIn("合计", weekly)
        self.assertIn(".layoutPriority(1)", weekly.split("private var title:")[1])
        wallet = app.split("struct WalletLabel:")[1]
        self.assertIn("ViewThatFits(in: .horizontal)", wallet)
        self.assertIn("VStack(alignment: .leading", wallet)

    def test_local_settings_navigation(self):
        settings = source("App/SettingsView.swift")
        navigation = settings.split("struct SettingsView:")[1].split("private extension View")[0]
        self.assertIn("page: SettingsPage = .device", navigation)
        self.assertIn("page != .device", navigation)
        self.assertIn("size == .compact || visibility == .detailOnly", navigation)
        self.assertIn('Picker("设置", selection: $page)', navigation)
        self.assertIn(".pickerStyle(.segmented)", navigation)
        app = source("App/QuotaPaceApp.swift")
        self.assertNotIn('"完成"', app + settings)
        self.assertNotIn('"此设备"', navigation)
        self.assertNotIn('"服务器"', navigation)
        self.assertIn(".sheet(isPresented:", app)
        self.assertIn(".interactiveDismissDisabled(model.savingSettings)", app)
        self.assertIn(".dismiss)", settings)
        self.assertIn('Button("取消", action: cancel)', settings)
        self.assertIn('Button("保存", action: save)', settings)
        self.assertIn('Label("概览", systemImage: "chevron.left")', source("App/DetailView.swift"))
        self.assertIn("column = route == .overview ? .sidebar : .detail", app)


if __name__ == "__main__":
    unittest.main()