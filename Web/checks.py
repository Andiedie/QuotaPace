"""Exercise the real handler and browser UI over local TLS, using invented accounts only."""

import argparse
import base64
import hashlib
import secrets
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import contextmanager
from datetime import datetime, timedelta
from http.server import SimpleHTTPRequestHandler
from pathlib import Path
from unittest.mock import patch
from zoneinfo import ZoneInfo

from playwright.sync_api import expect, sync_playwright

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent))
sys.path.insert(0, str(ROOT.parent / "Server"))
import preferences
from service import Handler, LocalServer, Store, save
from Web.tests.gemini import check_gemini_accounts
from Web.tests.issues import check_issues
from Web.tests.wallet import check_wallet, refresh, replay

CADDY = (ROOT / "Caddyfile.example").read_text()
CSP = CADDY.split('Content-Security-Policy "', 1)[1].split('"', 1)[0]


def check_site():
    endpoints = "/web/settings /v1/settings"
    assert f"@settings path {endpoints}" in CADDY
    assert f"@small not path {endpoints}" in CADDY
    for group, size in [("settings", "8KB"), ("small", "2KB")]:
        body = CADDY.split(f"request_body @{group} {{", 1)[1].split("}", 1)[0]
        assert body.strip() == f"max_size {size}"
    assert "unsafe-inline" not in CSP and "connect-src 'self'" in CSP
    assets = CADDY.split("@assets path ", 1)[1].splitlines()[0].split()
    assert set(assets) == {
        "/" if f.name == "index.html" else "/" + f.name
        for f in (ROOT / "public").iterdir()
        if not f.name.startswith(".")
    }


class BrowserServer(LocalServer):
    # Unlike production, this one TLS listener serves assets, module preloads and API calls.
    request_queue_size = 32


class Site(Handler, SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Content-Security-Policy", CSP)
        super().end_headers()

    def __init__(self, *args):
        super().__init__(*args, directory=str(ROOT / "public"))

    def send_json(self, code, body, *, cookie=None):
        # A service worker can bypass Playwright page.route in WebKit. Substitute only
        # successful, authenticated data responses on this local test server.
        if code == 200 and self.path == "/web/data":
            body = getattr(self.server.store, "fixture_response", body)
        store = self.server.store
        if code == 200 and self.path == "/web/settings" and hasattr(store, "fixture_gemini"):
            accounts = store.fixture_gemini
            if accounts is None:
                body.pop("geminiAccounts", None)  # Older servers only support geminiCaps.
            else:
                body["geminiAccounts"] = accounts
        return super().send_json(code, body, cookie=cookie)

    def do_GET(self):
        gate = getattr(self.server.store, "gate", None)
        if gate and self.path == gate[0]:
            gate[1].set()
            gate[2].wait(timeout=15)
        if self.path == "/web/data" and getattr(self.server.store, "pause", False):
            self.server.store.pause = False
            self.server.store.started.set()
            self.server.store.release.wait(timeout=12)
            return
        if self.path == "/web/settings" and getattr(self.server.store, "legacy", False):
            return self.send_error(404)
        if self.path.startswith("/web/"):
            return Handler.do_GET(self)
        return SimpleHTTPRequestHandler.do_GET(self)


LONG_EMAIL = "project-infrastructure-and-release-coordination+quota@example.org"


def sample():
    now = int(time.time())
    tomorrow = datetime.fromtimestamp(now, ZoneInfo("Asia/Shanghai")) + timedelta(days=1)
    data = {}
    for name, values in [
        ("claude", [72, 45, 28, 81, 32, 60, 51]),
        ("codex", [31, 90]),
        ("gemini", [22]),
    ]:
        items: list[dict] = []
        for i, value in enumerate(values):
            day = 86400
            reset = now + [9000, 70000, 150000, 268000, 302000, 422000, 506000][i]
            if name == "gemini":
                reset += 2 * day
            if name == "codex":
                reset += day
                if i == 0:
                    reset = int(tomorrow.replace(hour=1, minute=0, second=0).timestamp())
            plan = {
                "claude": ["max", "team-premium", "pro"][i % 3],
                "codex": "pro-200",
                "gemini": "ultra",
            }[name]
            week = {
                "weight": [5, 6.25, 1][i % 3] if name == "claude" else 20,
                "used": value,
                "cap": 80 if i == 0 else 100,
                "reset": reset,
            }
            windows = {
                "7d": week,
                "5h": dict(week, used=(value * 3) % 83, cap=100, reset=now + 4600 + i * 1400),
            }
            if plan == "max":
                windows["fable/7d"] = dict(week, weight=2.5, used=[22, 32, 24][i // 3])
            items.append(
                {
                    "id": f"{name}-{i + 1:012x}",
                    "plan": plan,
                    "read": now - 180 - i * 60,
                    "windows": windows,
                    "excluded": [] if plan == "max" else ["fable/7d"],
                }
            )
            if name == "codex":
                items[-1].update(
                    credits=0 if i else 12.5,
                    quantity=0 if i else 2,
                    expiries=[] if i else [now + 4 * 3600, None],
                )
            if i != 2:
                items[-1]["email"] = (
                    LONG_EMAIL if name == "claude" and i == 1 else f"{name}.team{i + 1}@example.org"
                )
        data[name] = {"checked": now - 60, "accounts": items}
    data["opencode-go"] = {
        "checked": now - 60,
        "accounts": [
            {
                "id": "opencode-go-000000000001",
                "plan": "go",
                "read": now - 120,
                "remark": "主账号",
                "windows": {
                    "5h": {"weight": 1, "used": 40, "cap": 100, "reset": now + 3000},
                    "7d": {"weight": 1, "used": 20, "cap": 100, "reset": now + 6 * 3600},
                    "month": {"weight": 1, "used": 60, "cap": 100, "reset": now + 15 * 86400},
                },
                "excluded": [],
            }
        ],
    }
    return data


def capture(page, path, *, full_page=False):
    # Playwright briefly injects an empty "body {}" style to sync WebKit animations.
    # Keep the production CSP and check this event only during a WebKit screenshot.
    assert not page.evaluate("window.violations")
    page.mouse.move(0, 0)
    failures = page.evaluate("""async () => {
        const errors = [];
        await Promise.all([...document.images].filter(img => img.offsetWidth).map(img => img.decode().catch(e => {
            errors.push({src: img.getAttribute('src'), cls: img.className, message: e.message});
        })));
        await Promise.all(document.getAnimations().filter(a => a.effect.getTiming().iterations !== Infinity)
            .map(a => a.finished.catch(() => {})));
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        return errors;
    }""")
    assert not failures, failures
    page.screenshot(caret="initial", path=path, full_page=full_page)
    if page.context.browser.browser_type.name == "webkit":
        events = page.evaluate("window.violations.splice(0)")
        assert events in ([], [["style-src-elem", "inline", 5, ""]]), events


def check_brand(page):
    brand = page.locator(".brand:visible")
    expect(brand).to_have_text("QuotaPace")
    logo = brand.locator("img")
    expect(logo).to_have_attribute("src", "/icon-192.png")
    box = logo.bounding_box()
    assert box["x"] <= 40 and box["y"] <= 24 and box["width"] >= 24, box
    assert logo.evaluate("img => img.complete && img.naturalWidth > 0")


def check_sources(page, store, engine, out):
    def click(name):
        page.get_by_role("button", name=name, exact=True).click()

    status = page.locator("#settings-message")
    click("编辑")
    check_brand(page)
    expect(page.get_by_label("网关地址")).to_have_attribute("readonly", "")
    expect(page.get_by_text("移除来源")).to_have_count(0)
    click("取消")
    click("添加来源")
    long_name = "工作室 <test> ProjectInfrastructureAndReleaseCoordination"
    page.get_by_label("显示名称").fill(long_name)
    address = page.get_by_label("网关地址")
    address.fill("http://quota.invalid")
    click("保存")
    expect(status).to_contain_text("HTTPS")
    address.fill("https://quota.invalid")
    page.get_by_label("转发前缀").fill("team")
    page.get_by_label("启用来源").uncheck()
    click("Codex")
    if out:
        capture(page, out / f"{engine}-edit.png")
    key = secrets.token_urlsafe(32)
    password = page.get_by_label("网关密钥", exact=True)
    expect(password).to_have_attribute("type", "password")
    password.fill(key)
    # Replace only the upstream probe. The HTTP handler validates the real draft.
    with patch("service.check_source", side_effect=OSError) as probe:
        click("检测连接")
        expect(status).to_contain_text("无法连接网关")
        assert probe.call_count == 1
        probe.side_effect = None
        click("检测连接")
        expect(status).to_contain_text("连接正常")
        assert probe.call_count == 2
        assert probe.call_args.args[0]["prefix"] == "team"
        assert len(store.config()["sources"]) == 1
    click("保存")
    expect(page.locator(".source-row")).to_have_count(3)
    expect(page.locator("#shared")).to_contain_text(long_name)
    assert page.locator("#settings-body").evaluate("n => n.scrollWidth <= n.clientWidth + 1")
    saved = store.config()["sources"][1]
    assert saved["key"] == key and saved["providers"] == ["claude"] and not saved["enabled"]
    page.locator(".source-row").nth(1).get_by_text("编辑").click()
    expect(password).to_have_value("")
    assert key not in page.content() + page.evaluate("JSON.stringify([localStorage,sessionStorage])")
    page.get_by_label("显示名称").fill("备用网关")
    click("保存")
    expect(page.locator(".source-row").nth(1)).to_contain_text("备用网关")
    assert store.config()["sources"][1]["key"] == key
    page.locator(".source-row").nth(1).get_by_text("编辑").click()
    address.fill("https://next.invalid")
    click("保存")
    expect(status).to_contain_text("重新输入")
    page.get_by_label("清除密钥").check()
    click("保存")
    expect(page.locator(".source-row").nth(1)).to_contain_text("next.invalid")
    assert "key" not in store.config()["sources"][1]
    page.locator(".source-row").nth(1).get_by_text("编辑").click()
    click("移除来源")
    assert len(store.config()["sources"]) == 2
    click("确认移除")
    expect(page.locator(".source-row")).to_have_count(2)
    assert len(store.config()["sources"]) == 1


def check_refresh(page, store, engine, out):
    status = page.locator("#settings-message")

    def save_change(control, **fields):
        revision = store.config()["revision"]
        with page.expect_response(lambda res: res.url.endswith("/web/settings")) as reply:
            control.click()
        response = reply.value
        assert response.status == 200
        assert response.request.post_data_json == {
            "deviceId": store.devices()[0]["id"],
            "revision": revision,
            **fields,
        }
        expect(status).to_contain_text("已保存")
        assert response.json() == preferences.public(store.config())
        assert "accounts" not in response.json()

    page.get_by_role("button", name="自动刷新").click()
    expect(page.locator("#editor input, #editor select")).to_have_count(1)
    expect(page.locator("#editor label")).to_have_text("账号状态超过 分钟时刷新")
    minutes = page.get_by_role("spinbutton", name="账号状态超过", exact=False)
    expect(minutes).to_have_value("30")
    if out:
        capture(page, out / f"{engine}-refresh.png")
    save_button = page.get_by_role("button", name="保存", exact=True)
    for value in ["", "0", "1.5", "1441"]:
        minutes.fill(value)
        save_button.click()
        expect(status).to_contain_text("1440")
    assert store.config()["refresh"] == {"staleMinutes": 30}
    minutes.fill("7")
    # Another manager saves first. A stale submission must reload the new revision.
    config = store.config()
    config["revision"] = "other-manager"
    config["refresh"]["staleMinutes"] = 13
    save(store.settings, config)
    with page.expect_response(lambda res: res.url.endswith("/web/settings")) as reply:
        save_button.click()
    assert reply.value.status == 409
    expect(status).to_contain_text("重新加载")
    expect(minutes).to_have_value("13")
    expect(page.locator("#tools")).to_be_hidden()
    for value in [1, 1440]:
        minutes.fill(str(value))
        expect(status).to_be_empty()
        save_change(save_button, action="refresh", refresh={"staleMinutes": value})
        assert store.config()["refresh"] == {"staleMinutes": value}
    page.locator('[data-tab="sources"]').click()
    gemini = page.get_by_role("switch", name="Gemini CLI")
    expect(gemini).to_be_checked()
    for enabled in [False, True]:
        save_change(gemini, action="gemini", enabled=enabled)
        expect(gemini).to_be_checked(checked=enabled)
        assert store.config()["geminiEnabled"] is enabled
        assert store.config()["refresh"] == {"staleMinutes": 1440}


def check_gemini_caps(page, store, engine, out):
    store.fixture_gemini = None
    page.get_by_role("button", name="关闭设置").click()
    page.get_by_role("button", name="设置", exact=True).click()
    status = page.locator("#settings-message")
    page.get_by_role("button", name="上限", exact=True).click()
    expect(page.locator("#editor h2")).to_have_text("Gemini 上限")
    expect(page.get_by_label("账号上限（%）")).to_have_count(0)
    short = page.get_by_label("5 小时额度（%）")
    weekly = page.get_by_label("每周额度（%）")
    expect(short).to_have_value("")
    expect(weekly).to_have_value("")
    expect(short).to_have_attribute("placeholder", "100")
    expect(weekly).to_have_attribute("placeholder", "100")
    if out:
        capture(page, out / f"{engine}-gemini-caps.png")
    before = store.config()
    for field, other in [(short, weekly), (weekly, short)]:
        other.fill("")
        for value in ["0", "101", "1.234", "1e1"]:
            field.fill(value)
            page.get_by_role("button", name="保存", exact=True).click()
            expect(status).to_contain_text("0.01")
            assert store.config() == before
            field.fill("")
    short.fill("60")
    weekly.fill("")
    with page.expect_response(lambda res: res.url.endswith("/web/settings")) as reply:
        page.get_by_role("button", name="保存", exact=True).click()
    response = reply.value
    assert response.status == 200
    assert response.request.post_data_json == {
        "deviceId": store.devices()[0]["id"],
        "revision": before["revision"],
        "action": "geminiCaps",
        "geminiCaps": {"5h": 60, "7d": None},
    }
    expect(status).to_contain_text("已保存")
    assert store.config()["geminiCaps"] == {"5h": 60, "7d": None}
    expect(page.locator("#editor h2")).to_have_text("Magpie 来源")
    page.get_by_role("button", name="上限", exact=True).click()
    expect(short).to_have_value("60")
    expect(weekly).to_have_value("")
    short.fill("")
    weekly.fill("45.5")
    revision = store.config()["revision"]
    with page.expect_response(lambda res: res.url.endswith("/web/settings")) as reply:
        page.get_by_role("button", name="保存", exact=True).click()
    assert reply.value.status == 200
    assert reply.value.request.post_data_json == {
        "deviceId": store.devices()[0]["id"],
        "revision": revision,
        "action": "geminiCaps",
        "geminiCaps": {"5h": None, "7d": 45.5},
    }
    expect(status).to_contain_text("已保存")
    assert store.config()["geminiCaps"] == {"5h": None, "7d": 45.5}
    page.get_by_role("button", name="上限", exact=True).click()
    expect(short).to_have_value("")
    expect(weekly).to_have_value("45.5")
    short.fill("")
    weekly.fill("")
    revision = store.config()["revision"]
    with page.expect_response(lambda res: res.url.endswith("/web/settings")) as reply:
        page.get_by_role("button", name="保存", exact=True).click()
    assert reply.value.status == 200
    assert reply.value.request.post_data_json == {
        "deviceId": store.devices()[0]["id"],
        "revision": revision,
        "action": "geminiCaps",
        "geminiCaps": {"5h": None, "7d": None},
    }
    expect(status).to_contain_text("已保存")
    assert store.config()["geminiCaps"] == {"5h": None, "7d": None}
    page.get_by_role("button", name="上限", exact=True).click()
    expect(short).to_have_value("")
    expect(weekly).to_have_value("")
    page.get_by_role("button", name="取消", exact=True).click()
    expect(page.locator("#editor h2")).to_have_text("Magpie 来源")
    del store.fixture_gemini


def check_offline(page, store):
    device_id = store.devices()[0]["id"]
    before = page.locator(".pool .quota").all_text_contents()
    page.context.set_offline(True)
    try:
        page.get_by_role("button", name="立即同步").click()
        expect(page.locator("#notice")).to_contain_text("上次成功读取")
        timestamp = page.locator("#last-sync time").get_attribute("datetime")
        assert page.locator("#notice time").count() == 1, page.locator("#notice").inner_text()
        expect(page.locator("#notice time")).to_have_attribute("datetime", timestamp)
        assert page.locator(".pool .quota").all_text_contents() == before
        page.get_by_role("button", name="设置", exact=True).click()
        page.get_by_role("button", name="本机显示").click()
        page.get_by_role("button", name="删除服务器").click()
        dialog = page.get_by_role("dialog")
        dialog.get_by_role("button", name="确认删除").click()
        expect(dialog.get_by_role("alert")).to_contain_text("重试")
        expect(dialog.get_by_role("button", name="确认删除")).to_be_enabled()
        expect(dialog.get_by_role("button", name="取消")).to_be_focused()
        assert store.devices()[0]["id"] == device_id
        page.keyboard.press("Escape")
        page.get_by_role("button", name="关闭设置").click()
    finally:
        page.context.set_offline(False)
    expect(page.locator("#notice")).to_be_empty()
    expect(page.locator("#board")).to_be_visible()
    assert page.locator(".pool .quota").all_text_contents() == before


def check_about(page, container, out=None):
    button = page.locator(container).get_by_role("button", name="关于", exact=True)
    expect(button).to_be_visible()
    button.click()
    dialog = page.get_by_role("dialog", name="关于 QuotaPace")
    expect(dialog).to_be_visible()
    expect(dialog).to_contain_text("Web 版 1.8.0")
    assert dialog.evaluate("e => e.scrollWidth <= e.clientWidth")
    if out:
        capture(page, out / f"{page.context.browser.browser_type.name}-about.png")
    if container == "#pair":
        dialog.get_by_role("button", name="关闭关于").click()
    else:
        page.keyboard.press("Escape")
    expect(dialog).to_be_hidden()
    expect(page.locator(container)).to_be_visible()


def check_logout(page, store, out=None):
    engine = page.context.browser.browser_type.name
    remove = page.get_by_role("button", name="删除服务器", exact=True)
    connect = page.get_by_role("button", name="连接服务器", exact=True)
    expect(connect).to_have_count(0)
    expect(remove).to_have_count(1)
    expect(page.locator("#host")).to_have_text(page.evaluate("location.origin"))
    device_id = store.devices()[0]["id"]
    prefs = page.evaluate("JSON.stringify(localStorage)")
    config = store.config()
    text = page.locator("#device").inner_text()
    assert not any(s in text for s in [device_id, "退出此浏览器", "实测", "概览计算", "读取权限"])
    dialog = page.get_by_role("dialog", name="删除服务器？")
    cancel = dialog.get_by_role("button", name="取消")
    confirm = dialog.get_by_role("button", name="确认删除")
    requests = []

    def record(req):
        if req.url.endswith("/web/logout"):
            requests.append(req)

    page.on("request", record)
    remove.focus()
    remove.press("Enter")
    expect(dialog).to_be_visible()
    expect(dialog).to_have_accessible_description(
        "仅在此浏览器中移除连接并退出登录，不影响服务器和其他设备。"
    )
    expect(cancel).to_be_focused()
    if out:
        capture(page, out / f"{engine}-confirm.png")
    cancel.click()
    expect(dialog).to_be_hidden()
    expect(remove).to_be_focused()
    remove.click()
    page.keyboard.press("Escape")
    expect(dialog).to_be_hidden()
    expect(page.locator("#device")).to_be_visible()
    assert not requests and store.devices()[0]["id"] == device_id
    assert page.evaluate("JSON.stringify(localStorage)") == prefs and store.config() == config
    remove.click()
    # Wait separately for the local HTTPS round trip and for the signed-out UI.
    with page.expect_response(lambda res: res.url.endswith("/web/logout"), timeout=18000) as reply:
        confirm.click()
    page.remove_listener("request", record)
    assert len(requests) == 1 and requests[0].method == "POST"
    assert requests[0].post_data_json == {"deviceId": device_id}
    assert reply.value.status == 200 and reply.value.json().get("disconnected") is True
    assert not store.devices()
    expect(page.locator("#pair")).to_be_visible()
    expect(dialog).to_be_hidden()
    expect(connect).to_be_visible()
    expect(remove).to_have_count(0)
    assert page.evaluate("JSON.stringify(localStorage)") == prefs and store.config() == config
    assert "@example.org" not in page.content()
    assert (
        page.evaluate("""async () => (await fetch('/web/data', {
        headers: {'X-QuotaPace':'web'}, cache:'no-store'
    })).status""")
        == 401
    )


@contextmanager
def waiting_for(store, path):
    # Let a real response finish only after the intermediate UI has been inspected.
    started, release = threading.Event(), threading.Event()
    store.gate = (path, started, release)
    try:
        yield started
    finally:
        store.gate = None
        release.set()


def connect_wait(page, store, box):
    button = page.locator("#connect")
    with waiting_for(store, "/web/data") as requested:
        button.click()
        assert requested.wait(timeout=15)
        expect(button).to_be_disabled()
        expect(button).to_have_attribute("aria-busy", "true", timeout=1000)
        assert button.bounding_box() == box
        expect(page.locator("#token")).to_have_value("")
        expect(page.locator("#loading")).to_be_hidden()
    expect(button).to_be_enabled()


def check_loading(page, store, out):
    brand = page.locator(".brand").bounding_box()
    with waiting_for(store, "/web/data") as requested:
        page.reload(wait_until="domcontentloaded")
        assert requested.wait(timeout=15)
        loading = page.locator("#loading")
        expect(loading).to_be_visible()
        assert page.locator(".brand").bounding_box() == brand
        expect(page.locator("#pair:visible, #board:visible")).to_have_count(0)
        assert not loading.inner_text().strip(), "unexpected loading text"
        assert not loading.locator("button, input, a").count()
        assert "@example.org" not in page.content()
        sample = loading.locator(".track").first
        expect(sample).to_be_visible()
        track = sample.bounding_box()
        assert loading.evaluate("e => e.scrollWidth <= e.clientWidth")
        if out:
            capture(page, out / f"{page.context.browser.browser_type.name}-loading.png")
    expect(page.locator("#board")).to_be_visible()
    expect(loading).to_be_hidden()
    assert page.locator(".brand").bounding_box() == brand
    real = page.locator(".pool > .weekly > .track").first.bounding_box()
    for key in ("x", "y", "width"):
        assert abs(track[key] - real[key]) < 2, (track, real)
    # Restoring a history entry must clear old data without flashing the sign-in form.
    page.emulate_media(reduced_motion="reduce")
    with waiting_for(store, "/web/data") as requested:
        initial = loading.evaluate("""e => {
            getComputedStyle(e).opacity;
            window.dispatchEvent(new PageTransitionEvent('pageshow', {persisted:true}));
            return getComputedStyle(e).opacity;
        }""")
        assert requested.wait(timeout=15)
        assert initial == "0", "quick requests must skip the placeholder even with reduced motion"
        expect(page.locator("#pair")).to_be_hidden()
        expect(loading).to_have_css("opacity", "1")
        expect(loading.locator(".block").first).to_have_css("animation-name", "none")
        assert "@example.org" not in page.content()
    expect(page.locator("#board")).to_be_visible()
    expect(loading).to_be_hidden()
    page.emulate_media(reduced_motion="no-preference")


def check_pending_controls(page, store):
    # The existing readings stay legible during a manual sync.
    before = page.locator(".pool .quota").all_text_contents()
    with waiting_for(store, "/web/data") as requested:
        page.locator("#refresh").click()
        assert requested.wait(timeout=15)
        expect(page.locator("#loading")).to_be_hidden()
        assert page.locator(".pool .quota").all_text_contents() == before
        expect(page.locator("#refresh")).to_be_disabled()
        assert page.locator("#refresh svg").evaluate(
            "e=>parseFloat(getComputedStyle(e).animationDelay) > 0"
        )
    expect(page.locator("#refresh")).to_be_enabled()
    with waiting_for(store, "/web/settings") as requested:
        page.get_by_role("button", name="设置", exact=True).click()
        assert requested.wait(timeout=15)
        expect(page.locator("#settings-message")).to_be_empty()
        editor = page.locator("#editor")
        expect(editor).to_have_attribute("aria-busy", "true")
        expect(editor.locator("h2")).to_have_text("Magpie 来源")
        expect(editor.locator("input,button")).to_have_count(0)
        heading = editor.locator("h2").bounding_box()
        page.locator('[data-tab="refresh"]').click()
        expect(editor.locator("h2")).to_have_text("刷新条件")
        page.locator('[data-tab="device"]').click()
        expect(page.locator("#device")).to_be_visible()
        page.locator('[data-tab="sources"]').click()
    expect(editor).to_have_attribute("aria-busy", "false")
    expect(editor.get_by_role("switch", name="Gemini CLI")).to_be_visible()
    assert editor.locator("h2").bounding_box() == heading
    page.get_by_role("button", name="关闭设置").click()


def check_overlap(page, store):
    # An in-flight snapshot must not prevent fresh data after a settings save.
    store.started = threading.Event()
    store.release = threading.Event()
    store.pause = True
    try:
        page.locator("#refresh").click()
        assert store.started.wait(timeout=3)
        page.get_by_role("button", name="设置", exact=True).click()
        with page.expect_response(lambda res: res.url.endswith("/web/data"), timeout=4000):
            page.get_by_role("switch", name="Gemini CLI").click()
        expect(page.locator('.pool[data-provider="gemini"] .pct')).to_have_text("—")
        page.get_by_role("switch", name="Gemini CLI").click()
        expect(page.locator('.pool[data-provider="gemini"] .pct')).not_to_have_text("—")
        page.get_by_role("button", name="关闭设置").click()
    finally:
        store.release.set()


def check_hover(page, selector):
    items = page.locator(selector)
    for item in items.all() if selector == ".pool" else [items.first, items.last]:
        item.hover()
        assert item.evaluate("""node => {
            const s = getComputedStyle(node);
            return parseFloat(s.paddingLeft) >= 12 && parseFloat(s.paddingRight) >= 12
                && parseFloat(s.paddingTop) >= 8 && parseFloat(s.paddingBottom) >= 8
                && parseFloat(s.borderRadius) >= 9;
        }"""), selector
        expect(item).not_to_have_css("background-color", "rgba(0, 0, 0, 0)")
        if selector == ".pool":
            gaps = item.evaluate("""button => {
                const card = button.parentElement;
                const outer = card.getBoundingClientRect(), inner = button.getBoundingClientRect();
                const radius = node => parseFloat(getComputedStyle(node).borderRadius);
                return [inner.left - outer.left, inner.top - outer.top,
                    outer.right - inner.right, outer.bottom - inner.bottom,
                    radius(card) - radius(button)];
            }""")
            assert gaps == [0] * 5, f"Provider hover inset (left, top, right, bottom, radius): {gaps}"


def check_email_privacy(page, store, out):
    engine = page.context.browser.browser_type.name
    phone = page.viewport_size["width"] <= 800
    eye = page.get_by_role("button", name="隐藏邮箱", exact=True)
    reveal = page.get_by_role("button", name="显示邮箱", exact=True)
    owners = page.locator(".entry .owner")
    rows = page.locator(".entry")

    def check_hidden(numbers):
        expect(reveal).to_be_visible()
        expect(reveal).to_have_attribute("title", "显示邮箱")
        expect(reveal.locator("use")).to_have_attribute("href", "#eye-off")
        expect(owners).to_have_text([f"账号 {number}" for number in numbers])
        # Check hidden panels, attributes and accessible names as well as rendered text.
        markup = page.content() + page.locator("body").aria_snapshot()
        assert "@example.org" not in markup and "账号 0003" not in markup
        assert "@example.org" not in page.evaluate("JSON.stringify([localStorage,sessionStorage])")

    expect(eye).to_be_visible()
    expect(eye).to_have_attribute("title", "隐藏邮箱")
    assert eye.evaluate("e => !!e.closest('#tools')")
    size = page.viewport_size
    page.set_viewport_size(dict(size, width=320))
    age = page.locator("#last-sync time")
    stamp = age.text_content()
    age.evaluate("e => e.textContent = '59 分钟前'")
    assert page.locator(".toolbar").evaluate("""bar => {
        const box = name => bar.querySelector(name).getBoundingClientRect();
        const age = box('#last-sync'), eye = box('#privacy');
        return age.left >= box('.brand').right + 6 && age.height < 22 &&
            eye.width >= 44 && eye.height >= 44 && box('#refresh').right <= innerWidth;
    }""")
    age.evaluate("(e,stamp) => e.textContent = stamp", stamp)
    page.set_viewport_size(size)
    expect(eye.locator("use")).to_have_attribute("href", "#eye")
    storage = page.evaluate("JSON.stringify(localStorage)")
    rows.nth(1).locator("summary").click()
    amounts = rows.locator("summary .amount").all_text_contents()
    eye.press("Enter")
    check_hidden(range(1, 8))
    expect(reveal).to_be_focused()
    expect(page.locator(".entry[open] .owner")).to_have_text("账号 2")
    assert rows.locator("summary .amount").all_text_contents() == amounts
    assert page.evaluate("JSON.stringify(localStorage)") == storage
    if out:
        capture(page, out / f"{engine}-private.png")
    with waiting_for(store, "/web/data") as requested:
        page.locator("#refresh").click()
        assert requested.wait(timeout=15)
        check_hidden(range(1, 8))
    expect(page.locator("#refresh")).to_be_enabled()
    check_hidden(range(1, 8))
    expect(page.locator(".entry[open] .owner")).to_have_text("账号 2")
    if phone:
        page.locator("#back").click()
    page.locator("#fable").click()
    check_hidden(range(1, 8))
    if phone:
        page.locator("#back").click()
    page.locator('.pool[data-provider="codex"]').click()
    check_hidden([1, 2])
    page.get_by_role("button", name="设置", exact=True).click()
    expect(page.locator("#tools")).to_be_hidden()
    assert not page.get_by_role("button", name="完成", exact=True).count(), "redundant Done"
    page.get_by_role("button", name="关闭设置").click()
    check_hidden([1, 2])
    page.reload()
    expect(page.locator("#board")).to_be_visible()
    check_hidden(range(1, 8))
    # A cached history page should never restore the previously visible names.
    reveal.click()
    page.evaluate("""() => {
        window.dispatchEvent(new PageTransitionEvent('pagehide', {persisted:true}));
        sessionStorage.setItem('qp.hideEmails','1');
    }""")
    assert "@example.org" not in page.content()
    page.evaluate("window.dispatchEvent(new PageTransitionEvent('pageshow', {persisted:true}))")
    expect(page.locator("#board")).to_be_visible()
    check_hidden(range(1, 8))
    if phone:
        page.locator('.pool[data-provider="claude"]').click()
    rows.first.locator("summary").click()
    reveal.click()
    expect(eye).to_be_visible()
    expect(page.locator(".entry[open] .owner")).to_have_text("claude.team1@example.org")
    expect(owners.nth(1)).to_have_text(LONG_EMAIL)
    expect(owners.nth(2)).to_have_text("账号 0003")
    rows.first.locator("summary").click()
    assert page.evaluate("JSON.stringify(localStorage)") == storage


def check_remarks(page, store, out):
    data = refresh(page)
    accounts = data["details"]["claude"]["accounts"]
    account = accounts[0]
    email = account["email"]
    account["remark"] = "Aster"
    replay(page, store, data)
    owner = page.locator(".entry .owner").first
    expect(owner).to_have_text(f"Aster {email}")
    styles = owner.evaluate("""node => {
        const remark = node.querySelector('.remark'), mail = node.querySelector('.email');
        if (!remark || !mail) return null;
        const r = getComputedStyle(remark), m = getComputedStyle(mail), o = getComputedStyle(node);
        return {remark: remark.textContent, email: mail.textContent,
                rw: parseInt(r.fontWeight), mw: parseInt(m.fontWeight),
                rc: r.color, mc: m.color, display: o.display};
    }""")
    assert styles and styles["remark"] == "Aster" and styles["email"] == email, styles
    assert styles["rw"] >= 600 and styles["mw"] == 400 and styles["rc"] != styles["mc"], styles
    page.locator("#privacy").click()
    expect(page.locator(".entry .owner").first).to_have_text("账号 1")
    assert page.locator(".owner .remark, .owner .email").count() == 0
    assert (
        "Aster" not in page.locator("body").inner_text()
        and email not in page.locator("body").inner_text()
    )
    page.locator("#privacy").click()
    expect(owner).to_have_text(f"Aster {email}")
    refresh(page)


def check_pinned(page, source, phone, out):
    size = page.viewport_size
    page.set_viewport_size(dict(size, height=630))
    stage = page.locator("#stage")
    header = stage.locator(".provider-head")
    y = header.bounding_box()["y"]
    stage.evaluate("s => s.scrollTop = s.scrollHeight")
    assert stage.evaluate("s => s.scrollTop > 150")
    assert abs(header.bounding_box()["y"] - y) <= 1, "Provider summary scrolled away"
    assert header.evaluate("""h => {
        const b = h.getBoundingClientRect();
        return h.contains(document.elementFromPoint(b.x + 20, b.bottom - 6)) &&
            getComputedStyle(h).backgroundColor !== 'rgba(0, 0, 0, 0)';
    }""")
    if out:
        capture(page, out / f"{page.context.browser.browser_type.name}-pinned.png")
    if phone:
        expect(page.locator("#back")).to_be_visible()
    stage.evaluate("s => s.scrollTop = 0")
    page.set_viewport_size(size)


def check_detail_events(page, source, mode):
    expected = [e for e in source["forecast"]["events"] if e["id"] == "claude"]
    fable = source["details"]["claude"]["fable"]["events"]
    assert len(expected) == 7 and len(fable) == 3
    for period, events in [("common", expected), ("fable", fable)]:
        rows = page.locator(f"#accounts .schedule.{period} li")
        expect(rows).to_have_count(len(events))
        for row, event in zip(rows.all(), events):
            expect(row.locator("time")).to_have_attribute("datetime", event["at"])
            expect(row.locator(".gain")).to_have_text(recovery(event, mode))


def check_owners(page):
    owners = page.locator(".entry .owner")
    expect(owners.nth(0)).to_have_text("claude.team1@example.org")
    expect(owners.nth(1)).to_have_text(LONG_EMAIL)
    expect(owners.nth(2)).to_have_text("账号 0003")
    assert "@example.org" not in page.evaluate("JSON.stringify([localStorage,sessionStorage])")
    size = page.viewport_size
    long_entry = page.locator(".entry").nth(1)
    for width in [320, 390, 801, 1024, 1180, 1360]:
        page.set_viewport_size(dict(size, width=width))
        assert long_entry.evaluate("""node => {
            const {left, right} = node.getBoundingClientRect();
            const owner = node.querySelector('.owner');
            const tier = node.querySelector('.tier');
            return right > left && left >= 0 && right <= innerWidth && [owner,tier].every(cell =>
                cell.scrollWidth <= cell.clientWidth + 1 && cell.scrollHeight <= cell.clientHeight + 1
            ) && owner.getBoundingClientRect().width >= node.clientWidth * 0.34;
        }"""), width
    page.set_viewport_size(size)


def recovery(item, mode):
    sign = "-" if mode == "已用" else "+"
    return f"{sign}{int(item['recoveryPp'] + 0.5)}%"


def check_reset_colors(page):
    colors = page.evaluate("""() => {
        const color = node => getComputedStyle(node).color;
        const resets = [...document.querySelectorAll('.gain')];
        const paces = [...document.querySelectorAll('.pace.fast, .pace.slow')];
        return {
            resets: resets.map(node => [node.textContent, color(node), color(node.parentElement)]),
            paces: paces.map(color),
        };
    }""")
    assert colors["resets"] and colors["paces"]
    for label, actual, neutral in colors["resets"]:
        assert actual == neutral and actual not in colors["paces"], (label, actual, neutral)


def check_quota(card, data, mode):
    used = data["usedPct"]
    shown = used if mode == "已用" else 100 - used
    assert card.locator(".quota").all_text_contents() == [f"{mode} {int(shown + 0.5)}%"]
    assert card.evaluate("""card => {
        const label = card.querySelector('.quota small');
        const amount = card.querySelector('.pct');
        const pace = card.querySelector('.pace');
        return parseFloat(getComputedStyle(label).fontSize) < parseFloat(getComputedStyle(amount).fontSize)
            && label.getBoundingClientRect().right <= amount.getBoundingClientRect().left
            && amount.getBoundingClientRect().bottom <= pace.getBoundingClientRect().top;
    }""")
    expect(card.locator(".upcoming")).to_have_text(
        card.locator("time").last.text_content() + " 重置 " + recovery(data, mode)
    )


def check_forecast(page, source, mode):
    expect(page.locator("#forecast")).to_be_visible()
    if page.locator("#back").is_visible():
        expect(page.locator(".heading")).to_contain_text(f"{mode}额度变化")
    check_reset_colors(page)
    expect(page.locator("#forecast :is(svg,canvas,table,.track)")).to_have_count(0)
    events = source["forecast"]["events"]
    assert len(events) == 11
    assert [e["at"] for e in events] == sorted(e["at"] for e in events)
    labels = {p["id"]: p["label"] for p in source["summary"]["pools"]}
    for selector, expected in [("#recent", events[:3]), ("#forecast", events)]:
        rows = page.locator(f"{selector} li")
        expect(rows).to_have_count(len(expected))
        for i, event in enumerate(expected):
            row = rows.nth(i)
            stamp = row.locator("time")
            expect(stamp).to_have_attribute("datetime", event["at"])
            assert stamp.get_attribute("title")
            assert stamp.text_content()
            label = labels[event["id"]]
            assert row.text_content() == stamp.text_content() + label + recovery(event, mode)


def check_readings(readings, records):
    assert readings.count() == len(records)
    for index, record in enumerate(records):
        reading = readings.nth(index)
        stamp = record["observedAt"]
        observed = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
        minutes = int((time.time() - observed.timestamp()) // 60)
        assert reading.text_content() == f"{minutes} 分钟前", reading.text_content()
        clock = reading.locator("time")
        expect(clock).to_have_attribute("datetime", stamp)
        exact = observed.astimezone(ZoneInfo("Asia/Shanghai")).strftime("%Y-%m-%d %H:%M:%S")
        expect(clock).to_have_attribute("title", exact)


def set_perspective(page, label):
    settings = page.get_by_role("button", name="设置", exact=True)
    settings.press("Enter")
    expect(page.get_by_role("button", name="来源", exact=True)).to_be_focused()
    assert page.get_by_role("button", name="完成", exact=True).count() == 0
    expect(page.locator("#tabs h3")).to_have_count(0)
    device = page.get_by_role("button", name="本机显示", exact=True)
    device.click()
    expect(page.locator('#tabs [aria-pressed="true"]')).to_have_text(["本机显示"])
    assert device.evaluate("""button => {
        const bg = node => getComputedStyle(node).backgroundColor;
        const tabs = button.parentElement;
        return bg(button) !== bg(tabs) && [...tabs.querySelectorAll('button')].every(item =>
            (bg(item) !== 'rgba(0, 0, 0, 0)') === (item === button));
    }""")
    group = page.get_by_role("group", name="额度视角")
    expect(group.get_by_role("button")).to_have_text(["已用", "剩余"])
    group.get_by_role("button", name=label).click()
    expect(group.get_by_role("button", pressed=True)).to_have_text(label)
    expect(page.locator('#navigation [aria-pressed="true"]')).to_have_count(1)
    expect(page.locator("#mobile-settings")).to_have_attribute("aria-pressed", "true")
    page.keyboard.press("Escape")
    expect(settings).to_be_focused()


def check_older_claude(page, store):
    page.locator("#fable").click()
    data = refresh(page)
    details = data["details"]["claude"]
    first = details["fable"].pop("events")[0]
    week = next(w for w in details["accounts"][0]["windows"] if w["period"] == "7d")
    week.update(usedPct=0, rawUsedPct=0, estimated=False)
    replay(page, store, data)
    schedule = page.locator(".schedule.fable")
    expect(schedule.locator("li")).to_have_count(1)
    expect(schedule.locator("time")).to_have_attribute("datetime", first["at"])
    mode = page.locator(".provider-head .weekly small").inner_text()
    expect(schedule.locator(".gain")).to_have_text(recovery(first, mode))
    amount = page.locator('.entry [data-period="7d"] .amount').first
    expect(amount).to_have_text("0%" if mode == "已用" else "100%")
    details["fable"]["recoveryPp"] = None
    replay(page, store, data)
    expect(schedule.locator(".gain")).to_have_text("—")
    refresh(page)
    if page.locator("#back").is_visible():
        page.locator("#back").click()


def check_return(page):
    size = page.viewport_size
    page.set_viewport_size({"width": 360, "height": 570})
    page.locator("#home").click()
    overview = page.locator("#overview")
    card = page.locator('.pool[data-provider="claude"]')
    overview.evaluate("n => n.scrollTop = 48")
    old = overview.evaluate("n => n.scrollTop")
    assert old > 0
    page.locator("#fable").click()
    row = page.locator(".entry summary").nth(4)
    row.focus()
    row.press("Enter")
    expect(page.locator(".entry[open]")).to_have_count(1)
    assert row.evaluate("""s => {
        const b = s.getBoundingClientRect();
        return b.top >= document.querySelector('.provider-head').getBoundingClientRect().bottom - 1
            && s.contains(document.elementFromPoint(b.x + 20, b.y + 20));
    }"""), "Expanded account obscured by sticky header"
    page.locator("#stage").evaluate("n => n.scrollTop = n.scrollHeight")
    page.locator("#back").press("Enter")
    assert overview.evaluate("n => n.scrollTop") == old, "Lost position returning to overview"
    assert card.evaluate("n => n === document.activeElement"), "Return focus missed the provider"
    card.press("Enter")
    expect(page.locator(".entry[open] summary")).to_have_count(1)
    page.locator(".entry[open] summary").press("Enter")
    page.locator("#back").click()
    overview.evaluate("n => n.scrollTop = 0")
    page.set_viewport_size(size)
    for card in page.locator("#pools .pool").all():
        expect(card.locator(".chev")).to_be_visible(timeout=1000)


def check_narrow(page, store, engine, out):
    size = page.viewport_size
    page.set_viewport_size({"width": 320, "height": 640})
    data = sample()
    name = "ProjectInfrastructureAndReleaseCoordination"
    data["claude"]["accounts"][1]["plan"] = name
    save(store.snapshot, data)
    with patch.dict("views.LABELS", claude=name):
        page.locator("#refresh").click()
        expect(page.locator(".pool .name").first).to_contain_text(name)

    def fits(selector):
        items = page.locator(selector)
        assert items.count() and items.evaluate_all("""nodes => nodes.every(n =>
            n.clientWidth && n.scrollWidth <= n.clientWidth + 1 &&
            n.getBoundingClientRect().right <= innerWidth)"""), selector

    def beside_logo(title):
        assert title.evaluate("""node => {
            const logo = node.querySelector('img').getBoundingClientRect();
            const range = document.createRange();
            range.selectNodeContents(node);
            return [...range.getClientRects()].some(r => r.left >= logo.right &&
                r.width > 40 && r.top < logo.bottom && r.bottom > logo.top);
        }"""), "The logo must share a line with the provider name"

    fits("#overview, .pool, #recent .event .vendor")
    beside_logo(page.locator(".pool .name").first)
    page.locator(".pool").first.click()
    expect(page.locator("#accounts h2")).to_contain_text(name)
    expect(page.locator(".tier").nth(1)).to_contain_text(name)
    fits("#stage, #accounts h2, .tier, .identity-line .owner, .reset-owners")
    # Inline owner names can wrap across several lines and have zero clientWidth.
    assert page.locator(".reset-owners .owner").evaluate_all("""names => names.length && names.every(n => {
        const parent = n.parentElement.getBoundingClientRect();
        return n.getClientRects().length && [...n.getClientRects()].every(r =>
            r.width > 0 && r.left >= parent.left - 1 && r.right <= parent.right + 1);
    })""")
    beside_logo(page.locator("#accounts h2"))
    if out:
        capture(page, out / f"{engine}-narrow.png")
    page.locator("#mobile-settings").click()
    page.locator('[data-tab="device"]').click()
    fits("#settings-body, #device .seg, #host, #logout")
    page.locator("#logout").click()
    fits("dialog[open], dialog[open] .actions")
    page.keyboard.press("Escape")
    page.locator("#home").click()
    expect(page.locator('#navigation [aria-pressed="true"]')).to_have_text(["概览"])
    page.set_viewport_size(size)


def check_team_plan(page, store):
    data = sample()
    data["codex"]["accounts"][0]["plan"] = "team"
    for key in ("7d", "5h"):
        data["codex"]["accounts"][0]["windows"][key]["weight"] = 1
    save(store.snapshot, data)
    page.get_by_role("button", name="设置", exact=True).click()
    page.locator('[data-tab="device"]').click()
    counts = page.get_by_label("显示账号数")
    if not counts.is_checked():
        counts.check()
    page.get_by_role("button", name="关闭设置").click()
    with page.expect_response(lambda res: res.url.endswith("/web/data")):
        page.locator("#refresh").click()
    expect(page.locator('.pool[data-provider="codex"] .weight')).to_have_text("合计 21×")
    page.locator('.pool[data-provider="codex"]').click()
    expect(page.locator(".entry .tier").first).to_have_text("Team · 1×")
    if page.locator("#back").is_visible():
        page.locator("#back").click()
    save(store.snapshot, sample())


def check_permissions(page, store):
    # The same-origin check is independent of both login and the management scope.
    grant = store.devices()[0]["id"]
    with patch.object(Site, "web_request", return_value=False):
        page.get_by_role("button", name="设置", exact=True).click()
        expect(page.locator("#shared")).to_contain_text("同源")
        expect(page.locator("#shared")).not_to_contain_text("只读")
        page.get_by_role("button", name="关闭设置").click()
        with page.expect_response("**/web/data") as response:
            page.locator("#refresh").click()
        assert response.value.status == 403
        expect(page.locator("#pair-error")).to_contain_text("同源")
        expect(page.locator(".entry, .pool")).to_have_count(0)
        assert "@example.org" not in page.content()
        page.locator("#token").fill("test-only")
        with page.expect_response("**/web/pair") as response:
            page.locator("#connect").click()
        assert response.value.status == 403
        expect(page.locator("#connect")).to_be_enabled()
        expect(page.locator("#pair-error")).to_contain_text("同源")
    assert store.devices()[0]["id"] == grant
    page.reload()
    expect(page.locator("#board")).to_be_visible()

    def deny_read(handler):
        handler.send_json(403, {"error": "forbidden"})

    with patch.object(Site, "do_GET", deny_read):
        page.locator("#refresh").click()
        expect(page.locator("#pair-error")).to_contain_text("权限")
        expect(page.locator("#pair-error")).not_to_contain_text("失效")
    page.reload()
    expect(page.locator("#board")).to_be_visible()
    assert store.devices()[0]["id"] == grant


def check_measurements(page, store):
    data = sample()
    del data["claude"]["accounts"][0]["windows"]["7d"]
    data["codex"]["accounts"][0]["windows"]["7d"]["reset"] = int(time.time()) - 3
    data["gemini"]["error"] = "auth"
    del data["gemini"]["accounts"][0]["read"]
    save(store.snapshot, data)
    with page.expect_response(lambda res: res.url.endswith("/web/data")):
        page.locator("#refresh").click()
    expect(page.locator('.pool[data-provider="claude"] .weekly .pct')).to_have_text("—")
    expect(page.locator('.pool[data-provider="codex"] .pct')).to_contain_text("≈")
    gemini = page.locator('.pool[data-provider="gemini"]')
    expect(gemini.locator(".warning")).to_contain_text("登录")
    expect(gemini.locator(".read")).to_have_text("沿用上次读数")
    expect(gemini.locator(".read time")).to_have_count(0)
    expect(page.locator('.pool[data-provider="codex"] .warning')).to_contain_text("估算")
    page.locator('.pool[data-provider="codex"]').click()
    page.locator(".entry summary").first.click()
    expect(page.locator('.entry [data-period="7d"]').first).to_contain_text("估算")
    if page.locator("#back").is_visible():
        page.locator("#back").click()
    page.locator('.pool[data-provider="claude"]').click()
    expect(page.locator('.entry summary [data-period="7d"] .amount').first).to_have_text("—")
    expect(page.locator('.entry summary [data-period="7d"] .track').first).to_have_attribute(
        "aria-label", "原始已用 —"
    )
    page.locator(".entry summary").first.click()
    expect(page.locator(".entry").first).to_contain_text("暂无周额度读数")
    save(store.snapshot, sample())


def check(engine, url, store, out, cert, secret):
    # Chromium validates worker scripts outside the page's TLS context. Trust only the test key.
    args = []
    if engine.name == "chromium":
        pub = subprocess.check_output(["openssl", "x509", "-in", cert, "-pubkey", "-noout"])
        der = subprocess.check_output(["openssl", "pkey", "-pubin", "-outform", "DER"], input=pub)
        pin = base64.b64encode(hashlib.sha256(der).digest()).decode()
        args.append("--ignore-certificate-errors-spki-list=" + pin)
    browser = engine.launch(timeout=60000, args=args)
    try:
        phone = engine.name == "webkit"
        context = browser.new_context(
            ignore_https_errors=phone,
            locale="zh-CN",
            timezone_id="Asia/Shanghai",
            viewport={"width": 390, "height": 844} if phone else {"width": 1360, "height": 960},
        )
        page = context.new_page()
        errors = []
        page.add_init_script("""window.violations = [];
            addEventListener('securitypolicyviolation', e => violations.push([e.effectiveDirective, e.blockedURI, e.lineNumber, e.sourceFile]))""")
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.set_default_timeout(15000)
        response = page.goto(url)
        assert response.status == 200, response.status
        assert page.title() == "QuotaPace", page.title()
        expect(page.locator("#pair")).to_be_visible()
        expect(page.get_by_role("button", name="删除服务器")).to_have_count(0)
        assert page.get_by_role("button", name="连接服务器", exact=True).count() == 1
        check_brand(page)
        if out:
            capture(page, out / f"{engine.name}-pair.png", full_page=True)
        address = page.get_by_label("服务器地址", exact=True)
        password = page.get_by_label("Token", exact=True)
        connect_box = page.locator("#connect").bounding_box()
        expect(address).to_have_value(url.rstrip("/"))
        expect(password).to_have_attribute("type", "password")
        expect(page.locator("#pair-form input")).to_have_count(2)
        check_about(page, "#pair")
        address.fill("http://example.invalid")
        page.locator("#connect").click()
        expect(page.locator("#pair-error")).to_contain_text("HTTPS")
        address.fill("https://quota.example.org")
        password.fill(secret)
        page.locator("#connect").click()
        expect(page.locator("#pair-error a")).to_have_attribute("href", "https://quota.example.org/")
        expect(password).to_have_value("")
        assert not store.devices()
        address.fill(url)
        password.fill(secret.swapcase())
        page.locator("#connect").click()
        expect(page.locator("#pair-error")).to_contain_text("Token 无效", timeout=20000)
        assert not store.devices()
        password.fill(secret)
        with page.expect_response(lambda res: res.url.endswith("/web/data")) as reply:
            connect_wait(page, store, connect_box)
        source = reply.value.json()
        expect(page.locator("#board")).to_be_visible()
        check_brand(page)
        assert not page.evaluate("document.cookie")
        assert len(store.devices()) == 1
        expect(password).to_have_value("")
        assert secret not in page.url and secret not in page.content()
        assert secret not in page.evaluate("JSON.stringify([localStorage,sessionStorage])")
        assert page.evaluate("Object.keys(localStorage).every(k=>['qp.theme','qp.mode'].includes(k))")
        assert not errors, errors
        expect(page.locator(".pool")).to_have_count(4)
        for card in page.locator("#pools .block").all():
            assert card.get_by_role("button").count() == 1, (
                "One action per provider, including Fable and wallet"
            )
            expect(card.locator(".pool .chev")).to_have_count(1)
        expect(page.locator(".pool #fable")).to_have_count(1)
        expect(page.locator('[data-provider="codex"] .wallet-line')).to_have_count(1)
        expect(page.locator("#recent .event")).to_have_count(3)
        check_reset_colors(page)
        expect(page.locator("#pools .logo")).to_have_count(4)
        assert "刚刚" in page.locator("#last-sync").text_content()
        check_readings(page.locator(".pool .read"), source["summary"]["pools"])
        assert page.locator("[data-mode]").count() == 2, "Only one perspective selector is allowed"
        expect(page.locator('#device [role="group"][aria-label="额度视角"]')).to_have_count(1)
        expect(page.get_by_role("group", name="额度视角")).to_have_count(0)
        assert page.locator("#pools time").evaluate_all(r"""times => times.length >= 7 && times.every(
            t => t.dateTime && /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/.test(t.title))""")
        expect(page.locator(".pool .count").first).to_have_text("7 个账号")
        expect(page.locator('.pool[data-provider="claude"] .weight')).to_have_text("合计 29.5×")
        expect(page.locator('.pool[data-provider="codex"] .weight')).to_have_text("合计 40×")
        expect(page.locator('.pool[data-provider="gemini"] .weight')).to_have_text("合计 20×")
        expect(page.locator('.pool[data-provider="opencode-go"] .weight')).to_have_text("合计 1×")
        expect(page.locator("#accounts .provider-head .weight")).to_have_text("合计 29.5×")
        assert not any(text in page.content() for text in ["怎么看配速", "已计入通用周额度"])
        for i, pool in enumerate(source["summary"]["pools"]):
            check_quota(page.locator(".pool .weekly").nth(i), pool, "已用")
        fable = source["details"]["claude"]["fable"]
        check_quota(page.locator("#fable"), fable, "已用")
        codex = page.locator('.pool[data-provider="codex"]')
        expect(codex.locator(".quota")).to_have_text("已用 67%")
        expect(codex.locator(".upcoming")).to_have_text("明天 1:00 重置 -17%")
        gemini = page.locator('.pool[data-provider="gemini"] .upcoming time')
        assert gemini.text_content().startswith(("后天 ", "3 天后 ")), gemini.text_content()
        expect(page.locator("#fable .quota")).to_have_text(f"已用 {int(fable['usedPct'] + 0.5)}%")
        pace = fable["paceUsedPp"]
        amount = int(abs(pace) + 0.5)
        pace_text = "±0%" if amount == 0 else ("+" if pace > 0 else "-") + f"{amount}%"
        expect(page.locator("#fable .pace")).to_have_text(pace_text)
        if not phone:
            for selector in [".pool", ".entry summary", "#recent .event"]:
                check_hover(page, selector)
            page.mouse.move(0, 0)
            page.locator("#stage, #overview").evaluate_all(
                "nodes => nodes.forEach(n => n.scrollTop = 0)"
            )
        if out:
            capture(page, out / f"{engine.name}-board.png")
            if phone:
                page.set_viewport_size({"width": 1180, "height": 820})
                capture(page, out / "tablet.png")
                assert (
                    page.locator(".tier")
                    .nth(1)
                    .evaluate("n => n.offsetHeight <= 1.5 * parseFloat(getComputedStyle(n).lineHeight)")
                )
                page.set_viewport_size({"width": 390, "height": 844})
        if phone:
            expect(page.locator("#accounts")).to_be_hidden()
            page.locator('.pool[data-provider="claude"]').click()
            expect(page.locator("#pools")).to_be_hidden()
            expect(page.locator(".heading")).to_contain_text("周额度已用")
            expect(page.get_by_role("button", name="返回概览", exact=True)).to_be_visible()
            assert page.locator(".heading").bounding_box()["height"] <= 48
        else:
            overview = page.locator("#pools").bounding_box()
            detail = page.locator("#accounts").bounding_box()
            assert overview["x"] + overview["width"] <= detail["x"]
            page.locator('.pool[data-provider="claude"]').click()
        check_brand(page)
        expect(page.locator(".entry")).to_have_count(7)
        check_owners(page)
        expect(page.locator("#accounts .submeter")).to_have_count(1)
        expect(page.locator("#accounts .weekly .quota")).to_have_count(1)
        expect(page.locator(".entry .window").filter(has_text="Fable")).to_have_count(3)
        expect(page.locator(".entry summary .extra-period").filter(has_text="Fable")).to_have_count(3)
        check_pinned(page, source, phone, out)
        if phone:
            assert page.locator(".identity-line").evaluate_all("""items => items.every(item => {
                const rect = s => item.querySelector(s).getBoundingClientRect();
                return rect('.chev').left >= rect('.read').right && rect('.chev').top < rect('.read').bottom;
            })"""), "chevron should stay alongside the time"
        check_detail_events(page, source, "已用")
        check_readings(page.locator(".entry .read"), source["details"]["claude"]["accounts"])
        expect(page.locator(".entry button, #accounts input, #accounts select")).to_have_count(0)
        expect(page.locator(".entry .tier").nth(1)).to_have_text("Team Premium · 6.25×")
        week = next(
            w for w in source["details"]["claude"]["accounts"][0]["windows"] if w["period"] == "7d"
        )
        expect(page.locator(".entry").first.locator('[data-period="7d"] .amount').first).to_have_text(
            f"{int(week['rawUsedPct'] + 0.5)}%"
        )
        raw_expected = min(100, week["capPct"]) * min(100, max(0, week["expectedUsedPct"])) / 100
        raw_delta = min(100, max(0, week["rawUsedPct"])) - raw_expected
        amount = int(abs(raw_delta) + 0.5)
        raw_pace = "±0%" if amount == 0 else ("+" if raw_delta > 0 else "-") + f"{amount}%"
        expect(page.locator(".entry").first.locator('[data-period="7d"] .pace').first).to_have_text(
            raw_pace
        )
        expect(page.locator("#accounts svg, #accounts canvas, #trend, .axis")).to_have_count(0)
        page.locator(".entry summary").first.click()
        if out:
            capture(page, out / f"{engine.name}-detail.png")
        assert page.locator(".entry").first.locator(".cap").first.get_attribute("data-at") == "80"
        for i, window in enumerate(source["details"]["claude"]["accounts"][0]["windows"]):
            raw = float(
                page.locator(".entry")
                .first.locator(".window")
                .nth(i)
                .locator(".tick")
                .get_attribute("data-at")
            )
            if window["period"] == "fable/7d":
                assert abs(raw - min(100, max(0, window["effectiveExpectedUsedPct"]))) < 0.00001
            else:
                assert abs(raw - window["capPct"] * window["expectedUsedPct"] / 100) < 0.00001
        # Privacy checks trigger new snapshots. First compare pace with its original response.
        page.locator(".entry summary").first.click()
        check_email_privacy(page, store, out)
        check_remarks(page, store, out)
        page.locator("#calendar" if phone else "#more").click()
        check_brand(page)
        check_forecast(page, source, "已用")
        if not phone:
            check_hover(page, "#forecast .event")
        if out:
            capture(page, out / f"{engine.name}-forecast.png")
        set_perspective(page, "剩余")
        expect(page.locator("#calendar")).to_have_attribute("aria-pressed", "true")
        check_forecast(page, source, "剩余")
        set_perspective(page, "已用")
        check_forecast(page, source, "已用")
        if phone:
            page.locator("#home").click()
        page.locator("#fable").click()
        expect(page.locator("#accounts")).not_to_contain_text("实际可用")
        expect(page.locator(".entry")).to_have_count(7)
        check_quota(page.locator("#accounts .submeter"), fable, "已用")
        check_reset_colors(page)
        if out:
            capture(page, out / f"{engine.name}-fable.png")
        if phone:
            page.locator("#back").click()
        before = page.locator(".pool .pct").first.inner_text()
        # Both schedules use the same saved perspective as the overview.
        set_perspective(page, "剩余")
        for i, pool in enumerate(source["summary"]["pools"]):
            check_quota(page.locator(".pool .weekly").nth(i), pool, "剩余")
        check_quota(page.locator("#fable"), fable, "剩余")
        if phone:
            page.locator("#fable").click()
        check_detail_events(page, source, "剩余")
        if phone:
            page.locator("#back").click()
        expect(codex.locator(".quota")).to_have_text("剩余 33%")
        expect(codex.locator(".upcoming")).to_have_text("明天 1:00 重置 +17%")
        after = page.locator(".pool .pct").first.inner_text()
        assert float(before.rstrip("%")) + float(after.rstrip("%")) == 100
        page.locator('.pool[data-provider="codex"] .wallet-line').click()
        expect(page.locator(".entry")).to_have_count(2)
        expect(page.locator(".provider-head .wallet-line")).to_contain_text("12.50")
        expect(page.locator(".provider-head .wallet-line")).to_contain_text("2 张")
        expect(page.locator(".wallet-link, #wallet summary, .balance")).to_have_count(0)
        expect(page.locator("#wallet .card-expiry")).to_have_count(1)
        assert "未知" not in page.locator("#accounts").inner_text()
        check_wallet(page, store, out, capture, set_perspective)
        page.get_by_role("button", name="设置", exact=True).click()
        check_brand(page)
        expect(page.locator('#navigation [aria-pressed="true"]')).to_have_count(1)
        expect(page.locator("#mobile-settings")).to_have_attribute("aria-pressed", "true")
        expect(page.locator("#shared")).to_contain_text("本机 Magpie")
        expect(page.locator("#shared")).to_contain_text("Gemini CLI")
        expect(page.locator("[data-tab]")).to_have_text(["来源", "自动刷新", "本机显示"])
        expect(page.locator("#options")).not_to_contain_text("邮箱")
        expect(page.locator(".source-row button.chip")).to_have_count(0)
        if out:
            capture(page, out / f"{engine.name}-settings.png")
        check_sources(page, store, engine.name, out)
        check_refresh(page, store, engine.name, out)
        check_gemini_caps(page, store, engine.name, out)
        check_gemini_accounts(page, store, out, capture)
        page.locator('[data-tab="device"]').click()
        expect(page.locator('#options [data-mode="left"]')).to_have_attribute("aria-pressed", "true")
        if out:
            capture(page, out / f"{engine.name}-device.png")
        check_about(page, "#device", out)
        page.locator('[data-theme="dark"]').click()
        page.get_by_label("显示账号数").uncheck()
        expect(page.locator("#device select, #device input[type=number]")).to_have_count(0)
        page.get_by_role("button", name="关闭设置").click()
        expect(page.locator('#navigation [aria-pressed="true"]')).to_have_count(1)
        expect(page.locator("#home")).to_have_attribute("aria-pressed", "true")
        violations = page.evaluate("window.violations")
        assert not violations, violations[:3]
        check_loading(page, store, out)
        check_pending_controls(page, store)
        expect(page.locator("html")).to_have_class("dark")
        expect(page.locator(".pool .weekly .quota small")).to_have_text(["剩余"] * 4)
        expect(page.locator('#device [data-mode="left"]')).to_have_attribute("aria-pressed", "true")
        expect(page.locator(".pool .count")).to_have_count(0)
        expect(page.locator(".pool .weight")).to_have_count(0)
        expect(page.locator("#accounts .provider-head .weight")).to_have_count(0)
        check_reset_colors(page)
        if out:
            page.mouse.move(0, 0)
            capture(page, out / f"{engine.name}-dark-board.png")
        page.locator("#calendar" if phone else "#more").click()
        check_forecast(page, source, "剩余")
        if out:
            capture(page, out / f"{engine.name}-dark-forecast.png")
        if phone:
            page.locator("#home").click()
        if out:
            page.locator("#fable").click()
            capture(page, out / f"{engine.name}-dark-fable.png")
            if phone:
                page.locator("#back").click()
        prefs = set(page.evaluate("Object.keys(localStorage)"))
        assert prefs <= {"qp.theme", "qp.mode", "qp.showCount"}
        page.locator('.pool[data-provider="opencode-go"]').click()
        expect(page.locator(".entry")).to_have_count(1)
        expect(page.locator("#accounts .logo")).to_have_attribute("src", "/opencode.png")
        expect(page.locator(".entry .owner")).to_have_text("主账号")
        expect(page.locator(".entry .tier")).to_contain_text("Go · 1×")
        expect(page.locator(".entry .window")).to_have_count(3)
        expect(page.locator('.entry .window[data-period="month"]')).to_contain_text("月额度")
        expect(page.locator('.entry .window[data-period="month"] .amount')).to_contain_text("40%")
        if phone:
            page.locator("#back").click()
        page.locator('.pool[data-provider="gemini"]').click()
        if phone:
            expect(page.locator(".heading")).to_contain_text("周额度剩余")
        expect(page.locator(".entry")).to_have_count(1)
        expect(page.locator("#accounts .logo")).to_have_attribute("src", "/gemini.png")
        assert page.locator("#accounts .logo").evaluate(
            "async img => {await img.decode(); return img.naturalWidth}"
        )
        cap = page.locator('.entry .window[data-period="7d"] .cap')
        expect(cap).to_have_count(1)
        assert cap.get_attribute("data-at") == "80"
        expect(page.locator('.entry .window[data-period="5h"] .cap')).to_have_count(0)
        if out:
            capture(page, out / f"{engine.name}-dark.png")
        for width in [320, 375, 430, 768, 834, 1024, 1180, 1440]:
            page.set_viewport_size({"width": width, "height": 950})
            assert page.evaluate("""document.body.scrollWidth<=innerWidth &&
                ['overview','stage'].every(id => {const n=document.getElementById(id);
                return n.scrollWidth <= n.clientWidth + 1})"""), width
        page.set_viewport_size(
            {"width": 390, "height": 844} if phone else {"width": 1360, "height": 960}
        )
        page.get_by_role("button", name="设置", exact=True).click()
        page.locator('[data-tab="device"]').click()
        if out:
            capture(page, out / f"{engine.name}-dark-device.png")
        check_logout(page, store, out)
        if out:
            capture(page, out / f"{engine.name}-dark-pair.png")
        expect(page.locator('link[rel="manifest"]')).to_have_count(1)
        manifest = page.evaluate("fetch('/manifest.webmanifest').then(r=>r.json())")
        assert manifest["display"] == "standalone" and manifest["start_url"] == "/"
        assert {i["sizes"] for i in manifest["icons"]} >= {"192x192", "512x512"}
        page.locator("#pair .install-help").click()
        expect(page.locator("#install-guide")).to_be_visible()
        page.locator("#install-guide .dismiss").click()
        password.fill(secret)
        page.locator("#connect").click()
        expect(page.locator("#board")).to_be_visible()
        check_overlap(page, store)
        check_offline(page, store)
        check_older_claude(page, store)
        check_return(page)
        check_narrow(page, store, engine.name, out)
        check_team_plan(page, store)
        check_permissions(page, store)
        check_issues(page, store, out, capture, set_perspective)
        check_measurements(page, store)
        page.get_by_role("button", name="设置", exact=True).click()
        page.locator('[data-tab="device"]').click()
        page.get_by_role("button", name="删除服务器").click()
        expect(page.get_by_role("dialog").get_by_role("alert")).to_be_empty()
        # Another tab replaces this connection before the confirmation. Keep the new grant.
        store.revoke(store.devices()[0]["id"])
        code = store.invite(["summary"])
        page.evaluate(
            "async code => {await fetch('/web/pair',{method:'POST',headers:{'X-QuotaPace':'web','Content-Type':'application/json'},body:JSON.stringify({device:'test',code})})}",
            code,
        )
        replacement = store.devices()[0]["id"]
        with page.expect_response(lambda r: r.url.endswith("/web/logout")) as reply:
            page.get_by_role("button", name="确认删除").click()
        assert reply.value.status == 409
        expect(page.get_by_role("dialog")).to_have_count(0)
        expect(page.locator("#panels")).to_be_visible()
        assert store.devices()[0]["id"] == replacement
        expect(page.locator("#board")).to_be_visible()
        expect(page.locator("#accounts")).to_be_hidden()
        expect(page.locator("#tools #privacy")).to_be_hidden()
        expect(page.locator(".entry")).to_have_count(0)
        assert "@example.org" not in page.content()
        if phone:
            page.locator("#calendar").click()
        expect(page.locator("#forecast .event")).to_have_count(11)
        store.legacy = True
        page.get_by_role("button", name="设置", exact=True).click()
        expect(page.locator("#shared")).to_contain_text("不支持")
        page.get_by_role("button", name="关闭设置").click()
        store.legacy = False
        page.get_by_role("button", name="设置", exact=True).click()
        expect(page.locator("#shared")).to_contain_text("只读")
        expect(page.locator("#shared input")).to_have_count(0)
        page.locator('[data-tab="device"]').click()
        expect(page.get_by_label("同步间隔")).to_have_count(0)
        page.get_by_role("button", name="关闭设置").click()
        store.revoke(store.devices()[0]["id"])
        page.locator("#refresh").click()
        expect(page.locator("#pair")).to_be_visible()
        expect(page.locator("#pair-error")).to_contain_text("授权已失效")
        expect(page.locator(".pool")).to_have_count(0)
        if engine.name == "chromium":
            page.wait_for_function("navigator.serviceWorker.controller?.state === 'activated'")
            cdp = context.new_cdp_session(page)
            assert not cdp.send("Page.getAppManifest")["errors"]
            assert not cdp.send("Page.getInstallabilityErrors")["installabilityErrors"]
            assert page.evaluate("caches.keys()") == ["quotapace-ui-24"]
            cached = page.evaluate(
                "async () => (await (await caches.open((await caches.keys())[0])).keys()).map(r=>new URL(r.url).pathname)"
            )
            assert set(cached) == {
                "/" if f.name == "index.html" else "/" + f.name
                for f in (ROOT / "public").iterdir()
                if not f.name.startswith(".") and f.name != "sw.js"
            }
            context.set_offline(True)
            page.reload(wait_until="domcontentloaded")
            expect(page.locator("#pair-error")).to_contain_text("无法连接")
            expect(page.locator(".pool")).to_have_count(0)
            assert "@example.org" not in page.content()
            print("offline shell only, no cached quota responses")
            context.set_offline(False)
        assert not errors, errors
        print(
            engine.name,
            "branding, login, split view, email privacy, relative times, Fable, signed resets, "
            "wallet ownership, expiry, reordering, permissions, window and account issues, empty forecasts, "
            "Gemini accounts and legacy caps, refresh, conflicts, local perspective, read-only, CSP, "
            "keyboard navigation, long titles, responsive widths, offline recovery, logout confirmation "
            "and device change passed",
        )
    finally:
        browser.close()


def main():
    check_site()
    parser = argparse.ArgumentParser()
    parser.add_argument("cert")
    parser.add_argument("key")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--engine", choices=("chromium", "webkit", "both"), default="both")
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(exist_ok=True, parents=True)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(args.cert, args.key)
    with (
        tempfile.TemporaryDirectory() as tmp,
        patch("service.RULES", Path(tmp) / "rules.json"),  # Never load a developer's settings.
        patch("service.discover", return_value=None),
        BrowserServer(("127.0.0.1", 0), Site) as api,
        sync_playwright() as p,
    ):
        api.socket = tls.wrap_socket(api.socket, server_side=True)
        threading.Thread(target=api.serve_forever, daemon=True).start()
        try:
            for engine in (p.chromium, p.webkit):
                if args.engine not in ("both", engine.name):
                    continue
                secret = "Aa.-_" + secrets.token_urlsafe(25)
                api.store = Store(
                    Path(tmp) / engine.name,
                    server_token_hash=hashlib.sha256(secret.encode()).hexdigest(),
                    manage=True,
                )
                save(api.store.settings, preferences.defaults())
                save(api.store.snapshot, sample())
                check(
                    engine,
                    f"https://127.0.0.1:{api.server_port}/",
                    api.store,
                    args.output,
                    args.cert,
                    secret,
                )
        finally:
            api.shutdown()


if __name__ == "__main__":
    main()
