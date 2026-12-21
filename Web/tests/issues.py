"""Replay optional schema-1 diagnostics through the authenticated local Web handler."""

from playwright.sync_api import expect

from Web.tests.wallet import refresh, replay


def check_issues(page, store, out, capture, set_perspective):
    original = page.locator(".pool .weekly small").first.inner_text()
    page.locator('.pool[data-provider="claude"]').click()
    data = refresh(page)
    accounts = data["details"]["claude"]["accounts"]
    windows = [next(w for w in a["windows"] if w["period"] == "5h") for a in accounts]
    rows = page.locator(".entry")
    short = rows.locator('[data-period="5h"]')
    timed = windows[1]
    timed.update(rawUsedPct=0, usedPct=0, status="ok", issues=[])
    for i in (0, 2):
        windows[i].update(rawUsedPct=0, usedPct=0, resetAt=None, expectedUsedPct=None)
    windows[0].update(status="unused", issues=[])
    # An older server has no window status or diagnostics.
    for key in ("status", "issues"):
        windows[2].pop(key, None)
    for key in ("failed", "cached", "issues"):
        accounts[2].pop(key, None)
    replay(page, store, data)
    if rows.first.get_attribute("open") is None:
        rows.first.locator("summary").click()
    for mode, amount in [("已用", "0%"), ("剩余", "100%")]:
        set_perspective(page, mode)
        for i in (0, 2):
            reading = short.nth(i)
            expect(reading.locator(".amount")).to_have_text(amount)
            assert "尚未使用" in reading.inner_text(), reading.inner_text()
            expect(reading.locator(".tick, .pace, time, .warning")).to_have_count(0)
            assert "—" not in reading.inner_text() and "匀速" not in reading.locator(
                ".track"
            ).get_attribute("title")
        expect(short.nth(1).locator(".amount")).to_have_text(amount)
        expect(short.nth(1).locator("time")).to_have_attribute("datetime", timed["resetAt"])
        expect(short.nth(1).locator(".tick")).to_have_count(1)
        expect(short.nth(1).locator(".pace")).to_be_visible()
        assert "尚未使用" not in short.nth(1).inner_text()
        assert "重置时间未知" not in rows.first.inner_text()
    set_perspective(page, original)
    check_windows(page, store, out, capture)
    check_reading_notes(page, store, out, capture)
    check_empty_forecasts(page, store, out, capture)
    refresh(page)
    if page.locator("#back").is_visible():
        page.locator("#back").click()


def check_windows(page, store, out, capture):
    data = refresh(page)
    detail = data["details"]["claude"]
    pool = next(p for p in data["summary"]["pools"] if p["id"] == "claude")
    accounts = detail["accounts"]
    short = [next(w for w in a["windows"] if w["period"] == "5h") for a in accounts]
    message = "未返回重置时间，暂时无法计算配速"
    note = {
        "code": "reset_missing",
        "message": message,
        "window": "5h",
        "affects": ["pace"],
        "actionRequired": False,
    }
    for parent in [pool, detail, accounts[0]]:
        parent.update(issues=[note])
    short[0].update(status="partial", resetAt=None, expectedUsedPct=None, issues=[note])
    short[1].update(status="missing", usedPct=None, rawUsedPct=None, resetAt=None, issues=[])
    short[2].update(status="estimated", usedPct=0, rawUsedPct=0, resetAt=None, estimated=True)
    short[3].update(rawUsedPct=0, usedPct=0, resetAt=None, status=None)
    accounts[3].update(failed=True)
    short[4].update(resetAt=None, status=None, issues=[])
    replay(page, store, data)
    first = page.locator(".entry").first
    windows = page.locator('.entry [data-period="5h"]')
    assert message in windows.first.inner_text(), windows.first.inner_text()
    assert first.text_content().count(message) == 1
    expect(first.locator('[data-period="7d"] .pace')).to_be_visible()
    expect(first.locator('[data-period="fable/7d"] .tick')).to_have_count(1)
    expect(page.locator('.pool[data-provider="claude"] .warning, #accounts > .warning')).to_have_count(
        0
    )
    assert "未返回用量" in windows.nth(1).inner_text()
    assert "重置时间" not in windows.nth(1).inner_text()
    assert "估算" in windows.nth(2).inner_text() and "≈" in windows.nth(2).inner_text()
    assert all("尚未使用" not in s for s in windows.all_text_contents())
    assert message in windows.nth(4).inner_text()
    for index in range(5):
        expect(windows.nth(index).locator(".tick, .pace, time")).to_have_count(0)
    size = page.viewport_size
    page.set_viewport_size({"width": 320, "height": 760})
    assert page.locator(".measurement, .window, .warning").evaluate_all(
        "nodes => nodes.every(n => n.scrollWidth <= n.clientWidth + 1)"
    )
    if out:
        capture(page, out / f"{page.context.browser.browser_type.name}-windows.png")
    page.set_viewport_size(size)


def check_reading_notes(page, store, out, capture):
    data = refresh(page)
    claude, codex, gemini, opencode = data["summary"]["pools"]
    detail = data["details"]["claude"]
    first, cached, missing, normal = detail["accounts"][:4]
    cards = page.locator(".pool")
    geminiCard = page.locator('.pool[data-provider="gemini"]')
    rows = page.locator(".entry")
    for item in (claude, detail):
        item.update(status="stale", reason=None, issues=[])
    # Older services combine age and errors. Do not infer failure from that label.
    codex.update(status="stale", reason="上次读数已过期或同步失败")
    codex.pop("issues", None)
    replay(page, store, data)
    assert not page.locator(".warning").count(), page.locator(".warning").all_text_contents()
    expect(cards.first.locator(".weekly time.age")).to_have_attribute("datetime", claude["observedAt"])

    problem = {
        "code": "refresh_failed",
        "message": "上游刷新失败",
        "actionRequired": False,
        "affects": ["weekly"],
    }
    for item in (claude, detail):
        item.update(reason=problem["message"], issues=[problem])
    first.update(failed=True, cached=True, issues=[problem])
    cached.update(failed=False, cached=True, observedAt=None, issues=[])
    missing.update(failed=True, cached=False, observedAt=None, windows=[], issues=[])
    login = {
        "code": "auth",
        "message": "登录已失效，请在采集端重新登录",
        "actionRequired": True,
        "affects": ["weekly"],
    }
    gemini.update(status="auth", reason=login["message"], issues=[login])
    replay(page, store, data)
    expect(cards.first.locator(".warning")).to_contain_text(problem["message"])
    expect(geminiCard.locator(".warning")).to_contain_text(login["message"])
    assert "沿用" in cards.first.inner_text() and "沿用" in geminiCard.inner_text()
    assert page.locator("#accounts").text_content().count(problem["message"]) == 1
    assert "沿用" in rows.first.inner_text() and "刷新失败" in rows.first.inner_text()
    stamp = rows.first.locator("time.age")
    expect(stamp).to_have_attribute("datetime", first["observedAt"])
    assert stamp.get_attribute("title")
    assert "缓存" in rows.nth(1).inner_text() and "失败" not in rows.nth(1).inner_text()
    assert "刷新失败" in rows.nth(2).inner_text() and "沿用" not in rows.nth(2).inner_text()
    expect(rows.nth(3).locator(".warning")).to_have_count(0)
    expect(rows.nth(3).locator("time.age")).to_have_attribute("datetime", normal["observedAt"])
    assert "读数过期" not in page.locator("#board").text_content()
    if out:
        capture(page, out / f"{page.context.browser.browser_type.name}-issues.png")
    # Failure can coexist with cached data and an otherwise partial summary.
    cache = {
        "code": "cached",
        "message": "使用缓存读数",
        "actionRequired": False,
        "affects": ["weekly"],
    }
    claude.update(status="partial")
    first.update(issues=[cache, problem])
    cached.update(issues=[cache])
    # Avoid showing either a stale wallet note or an email from a diagnostic.
    normal["issues"] = [
        dict(cache, affects=["wallet"], message="钱包无权限"),
        dict(cache, message=normal["email"]),
    ]
    data["scopes"].remove("wallet")
    replay(page, store, data)
    assert "沿用" in cards.first.text_content()
    assert "刷新失败" in rows.first.inner_text()
    assert rows.nth(1).inner_text().count("缓存") == 1
    assert "钱包" not in page.locator("#board").text_content()
    page.locator("#privacy").click()
    assert "@example.org" not in page.content()
    page.locator("#privacy").click()
    # With no detail permission a weekly issue must still be explained once.
    data.update(details={}, scopes=["summary"])
    claude.pop("reason")
    replay(page, store, data)
    assert cards.first.text_content().count(problem["message"]) == 1
    expect(page.locator(".entry, .wallet-line, #wallet")).to_have_count(0)
    assert "钱包" not in page.locator("#board").text_content()


def check_empty_forecasts(page, store, out, capture):
    data = refresh(page)
    data["forecast"]["events"] = []
    claude, codex, gemini, opencode = data["summary"]["pools"]
    for pool in (claude, codex, gemini, opencode):
        pool.update(usedPct=0, nextResetAt=None, recoveryPp=None, paceUsedPp=None)
    detail = data["details"]["claude"]
    detail["fable"].update(usedPct=None, nextResetAt=None, events=[], paceUsedPp=None)
    replay(page, store, data)
    recent = page.locator("#recent .empty")
    assert "消耗" in recent.text_content(), recent.text_content()
    assert "消耗" in page.locator(".schedule.common .empty").text_content()
    assert "缺少" in page.locator(".schedule.fable .empty").text_content()
    assert "消耗" in page.locator(".provider-head .weekly .upcoming").text_content()
    assert "缺少" in page.locator(".provider-head .submeter .upcoming").text_content()
    claude.update(usedPct=18, expectedUsedPct=None)
    gemini.update(usedPct=None)
    replay(page, store, data)
    assert "重置时间" in page.locator(".schedule.common .empty").text_content()
    assert "缺少" in recent.text_content()
    if page.locator("#back").is_visible():
        page.locator("#back").click()
    page.locator("#more").click()
    expect(page.locator("#forecast .empty")).to_have_text(recent.text_content())
    if out:
        capture(page, out / f"{page.context.browser.browser_type.name}-empty.png")
    if page.locator("#back").is_visible():
        page.locator("#back").click()
