package fun.ssoo.quotapace;

import org.junit.Test;
import static org.junit.Assert.*;

public class QuotaTest {
    @Test public void perspectiveChangesSignsButKeepsPaceMeaning() {
        assertEquals("72%", Quota.percent(72d, false));
        assertEquals("28%", Quota.percent(72d, true));
        assertEquals("+14%", Quota.pace(14d, false));
        assertEquals("−14%", Quota.pace(14d, true));
        assertEquals("比匀速快 14 个百分点", Quota.explain(14d));
        assertEquals("+0%", Quota.pace(0.2, true));
        assertEquals("−2%", Quota.pace(-1.5, false));
        assertEquals("—", Quota.percent(null, true));
        assertEquals("—", Quota.pace(null, false));
        assertEquals("100%", Quota.percent(0d, true));
    }
    @Test public void summaryPreservesOrderReadsAndReversal() {
        String data = """
            {"schemaVersion":1,"revision":"v1","generatedAt":"2026-05-01T00:12:00Z","pools":[
            {"id":"codex","period":"7d","usedPct":72,"paceUsedPp":14,"status":"ok","recoveryPp":47,"afterUsedPct":25,
             "observedAt":"2026-05-01T00:02:00Z","nextResetAt":"2026-05-01T01:00:00Z"},
            {"id":"claude","period":"7d","usedPct":null,"status":"missing","observedAt":null}]}
            """;
        Quota.Summary s = Quota.summary(data);
        assertEquals("codex",s.pools.get(0).id);
        assertEquals("+47%", Quota.recovery(s.pool("codex").recoveryPp, true));
        assertEquals("—",s.pool("claude").amount(true));
        assertEquals("重置待读",s.pool("codex").state(Quota.time("2026-05-01T01:00:01Z")));
        assertEquals("2026-05-01T00:02:00Z",s.oldest());
        assertThrows(IllegalArgumentException.class, () -> Quota.summary(data.replace(":1,",":2,")));
    }

    @Test public void compactMonitorUsesMeasurementTimeAndDistinctFableAvailability() {
        Quota.Pool p = Quota.JSON.fromJson("""
            {"usedPct":56,"observedAt":"2026-05-01T10:05:00Z","checkedAt":"2026-05-01T10:25:00Z",
            "nextResetAt":"2099-05-01T10:00:00Z","recoveryPp":17,"afterUsedPct":43}
            """, Quota.Pool.class);
        assertEquals(Quota.when(p.observedAt), p.observation());
        assertTrue(p.reset(false, 0).endsWith(" 重置 -17%"));
        assertTrue(p.reset(true, 0).endsWith(" 重置 +17%"));
        assertEquals("重置待读", p.reset(false, Long.MAX_VALUE));
        Store.Detail d = Quota.JSON.fromJson("""
            {"id":"claude","usableFablePct":23,"fable":{"usedPct":36,"estimated":true}}
            """, Store.Detail.class);
        assertEquals("≈36%", d.fable.amount(false));
        assertEquals("≈64%", d.fable.amount(true));
        Wallet w = Quota.JSON.fromJson("{\"credits\":125.5,\"expiries\":[null,null]}", Wallet.class);
        w.acceptLegacyTotal();
        assertEquals("125.50 积分", w.amount());
        assertEquals("2 张重置卡", w.cards(0));
    }

    @Test public void cardCountFollowsRenderClockAndNullDatesSortLast() {
        long now = Quota.time("2026-12-12T08:00:00Z");
        Wallet w = Quota.JSON.fromJson("""
                {"credits":12.5,"quantity":6,"expiries":[null,"2026-12-13T08:00:00Z","bogus",
                 "2026-12-12T08:00:00.001Z","2026-12-12T07:00:00Z","2026-12-12T08:00:00Z"]}""", Wallet.class);
        assertEquals(java.util.Arrays.asList(now + 1, now + 86_400_000, null, null), w.available(now));
        assertEquals("4 张重置卡", w.cards(now));
        assertEquals("3 张重置卡", w.cards(now + 1));
        assertEquals("2 张重置卡", w.cards(now + 86_400_000));
        assertEquals("12.50 Credits", w.balance());
        assertEquals("4 张重置卡", w.cards(now));
    }

    @Test public void urgencyIsStrictAndSortingKeepsEachCardOwner() {
        long now = Quota.time("2026-12-12T08:00:00Z");
        assertFalse(Wallet.urgent(null, now));
        assertFalse(Wallet.urgent(now, now));
        assertTrue(Wallet.urgent(now + 86_399_999, now));
        assertFalse(Wallet.urgent(now + 86_400_000, now));
        var detail = Quota.JSON.fromJson("""
                {"id":"codex","accounts":[
                {"label":"A","wallet":{"quantity":3,"expiries":[null,"2026-12-13T08:00:00Z","2026-12-12T08:00:00Z"]}},
                {"label":"B","wallet":{"quantity":2,"expiries":["2026-12-12T09:00:00Z",null]}}]}""", Store.Detail.class);
        var cards = Wallet.byExpiry(detail, now);
        assertEquals(2, cards.size());
        assertEquals(2, detail.accounts.get(0).wallet.available(now).size());
        assertEquals(2, detail.accounts.get(1).wallet.available(now).size());
        assertEquals("B", cards.get(0).owner.label);
        assertTrue(Wallet.urgent(cards.get(0).at, now));
        assertEquals("A", cards.get(1).owner.label);
        assertFalse(Wallet.urgent(cards.get(1).at, now));
    }

    @Test public void olderCountsIncludeUndatedCardsWithoutInventingDates() {
        Wallet w = Quota.JSON.fromJson("""
            {"quantity":3,"expiries":["2026-12-12T08:00:00Z"]}""", Wallet.class);
        assertEquals(java.util.Arrays.asList(null, null), w.available(Quota.time("2026-12-12T08:00:00Z")));
        assertEquals("2 张重置卡", w.cards(Quota.time("2026-12-12T08:00:00Z")));
        assertNull(Quota.JSON.fromJson("{\"quantity\":1000000000}", Wallet.class).cards(1));
    }

    @Test public void malformedWalletDoesNotInventCardsOrLoseTheAccount() {
        Store.Detail detail = Quota.JSON.fromJson("""
                {"id":"codex","accounts":[{"windows":[{"period":"7d","usedPct":23}],
                 "wallet":{"credits":{},"quantity":1,"expiries":[null,null]}}]}""", Store.Detail.class);
        var account = detail.accounts.get(0);
        assertEquals(23, account.week().usedPct, 0);
        assertNull(account.wallet.balance());
        assertNull(account.wallet.cards(0));
        assertTrue(account.wallet.available(0).isEmpty());
    }

    @Test public void listUsesOnlyTheSignedRecoveryAndNeverInfersItFromTheBalance() {
        assertEquals("-17%", Quota.recovery(17d, false));
        assertEquals("+17%", Quota.recovery(17d, true));
        assertEquals("+0%", Quota.recovery(0.1, false));
        assertEquals("—", Quota.recovery(null, true));
        assertEquals("—", Quota.recovery(Double.NaN, false));
    }

    @Test public void nextResetUsesLocalDayAndRecoveryEvenWhenBalanceIsUnavailable() {
        java.time.ZonedDateTime now = java.time.ZonedDateTime.of(2026, 12, 31, 23, 0, 0, 0,
                java.time.ZoneId.systemDefault());
        long reference = now.toInstant().toEpochMilli();
        Quota.Pool p = new Quota.Pool();
        p.nextResetAt = now.plusHours(2).toInstant().toString();
        p.recoveryPp = 16.6;
        assertEquals("明天 1:00 重置 -17%", p.reset(false, reference));
        assertEquals("明天 1:00 重置 +17%", p.reset(true, reference));
        p.recoveryPp = null;
        assertEquals("明天 1:00 重置", p.reset(false, reference));
        p.nextResetAt = null;
        assertEquals("", p.reset(false, reference));
    }

    @Test public void calendarNeedsCompleteReadingsBeforePromisingNoUsage() {
        var p = Quota.JSON.fromJson("""
                {"status":"stale","reason":null,"issues":[],"usedPct":0}
                """, Quota.Pool.class);
        var pools = java.util.Collections.singletonList(p);
        assertTrue(Quota.emptyCalendar(pools).contains("暂无消耗"));
        p.usedPct = 0.1;
        assertTrue(Quota.emptyCalendar(pools).contains("无法预测"));
        p.nextResetAt = "2026-12-12T09:00:00Z";
        assertEquals("未来七天暂无重置", Quota.emptyCalendar(pools));
        p.usedPct = null;
        assertTrue(Quota.emptyCalendar(pools).contains("无法预测"));
        p.usedPct = 0d;
        p.status = "partial";
        p.issues = null;
        assertTrue(Quota.emptyCalendar(pools).contains("无法预测"));
    }

    @Test public void summaryCacheDiscardsPrivateAndOutOfScopeMessages() {
        var s = Quota.summary("""
                {"schemaVersion":1,"revision":"r","generatedAt":"2026-12-12T08:00:00Z","pools":[
                {"id":"codex","period":"7d","usedPct":12,"status":"partial","reason":"a@example.org",
                 "issues":[{"message":"a@example.org"},null,{"code":"missing_reset_time","window":"5h",
                 "message":"短窗口缺少重置时间","affects":["pace"]}]}]}
                """);
        assertEquals("", s.pool("codex").state(0));
        String cache = Quota.JSON.toJson(s);
        assertFalse(cache.contains("@"));
        assertFalse(cache.contains("短窗口"));
    }

    @Test public void structuredIssuesWinOverTheLegacyReasonAndStayInTheirOwnWindow() {
        var p = Quota.JSON.fromJson("""
                {"period":"7d","status":"stale","usedPct":41,"reason":"通用提示",
                 "issues":[{"code":"missing_usage","window":"fable/7d","message":"Fable 用量未知"},
                           {"code":"unknown_read_time","message":"部分读数来自缓存，实际更新时间未知",
                            "affects":["freshness"]}]}
                """, Quota.Pool.class);
        assertEquals("部分读数来自缓存，实际更新时间未知", p.state(0));
    }

    @Test public void ageIsNotARefreshFailure() {
        var p = Quota.JSON.fromJson("""
                {"usedPct":24,"status":"stale","reason":"上次读数已过期或同步失败"}
                """, Quota.Pool.class);
        assertEquals("", p.state(0));
        p = Quota.JSON.fromJson("""
                {"usedPct":24,"status":"stale","reason":null,"issues":[]}
                """, Quota.Pool.class);
        assertEquals("", p.state(0));
        p.status = "stale";
        p.issues = null;
        p.reason = "来源刷新失败";
        assertTrue(p.state(0).contains("刷新失败"));
    }

    @Test public void refreshFailureUsesMeasurementAndShowsOnlyOneSpecificCause() {
        var p = Quota.JSON.fromJson("""
                {"usedPct":24,"status":"stale","observedAt":"2026-12-12T08:00:00Z",
                 "checkedAt":"2026-12-12T08:29:00Z","reason":"来源刷新失败",
                 "issues":[{"code":"refresh_failed","message":"来源刷新失败","actionRequired":false,
                            "affects":["summary"]}]}
                """, Quota.Pool.class);
        assertEquals("来源刷新失败 · 沿用30 分钟前的读数", p.state(Quota.time("2026-12-12T08:30:00Z")));
    }

    @Test public void observationOnlyShowsReadingTimeAndPreservesStatus() {
        long now = System.currentTimeMillis();
        Quota.Pool p = new Quota.Pool();
        p.checkedAt = java.time.Instant.ofEpochMilli(now).toString();
        assertEquals("—", p.observation());
        assertEquals("暂无读数", p.state(now));
        p.observedAt = java.time.Instant.ofEpochMilli(now - 300_000L).toString();
        p.usedPct = 72d;
        p.status = "estimated";
        assertEquals("5 分钟前", p.observation());
        assertEquals("≈28%", p.amount(true));
        assertEquals("估算", p.state(now));
        p.status = "stale";
        assertEquals("", p.state(now));
        p.status = "auth";
        assertEquals("登录失效 · 沿用5 分钟前的读数", p.state(now));
        p.status = "partial";
        assertEquals("部分缺失", p.state(now));
    }

    @Test public void readingsShowElapsedTimeInsteadOfTheWallClock() {
        long now = System.currentTimeMillis();
        assertEquals("刚刚", Quota.when(now));
        assertEquals("5 分钟前", Quota.when(now - 5 * 60_000L));
        assertEquals("2 小时前", Quota.when(now - 2 * 3_600_000L));
        assertEquals("3 天前", Quota.when(now - 3 * 86_400_000L));
        assertEquals("—", Quota.when("invalid"));
    }
}