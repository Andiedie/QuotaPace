package fun.ssoo.quotapace;

import java.io.IOException;
import org.junit.Test;
import static org.junit.Assert.*;

public class StoreTest {
    int status = 200;
    String lastPath;
    final Api api = new Api((url, bearer, body) -> {
        lastPath = url.getPath();
        if (status == 0) throw new IOException();
        String response = switch (lastPath) {
            case "/v1/pair" -> """
                {"token":"test-device","serviceId":"id","scopes":["summary","detail"],"deviceId":"test-id"}
                """;
            case "/v1/summary" -> """
                {"schemaVersion":1,"revision":"r","generatedAt":"2026-12-12T08:00:00Z","pools":[
                 {"id":"codex","period":"7d","usedPct":0,"status":"estimated","observedAt":"2026-12-12T07:05:00Z"}]}
                """;
            case "/v1/pools/codex" -> """
                {"id":"codex","accounts":[{"label":"A","windows":[{"period":"5h","usedPct":12}]}],"wallet":{"credits":123}}
                """;
            case "/v1/forecast" -> """
                {"events":[{"id":"claude","at":"2026-12-13T06:00:00Z","afterUsedPct":30},
                 {"id":"codex","at":"2026-12-12T10:00:00Z","recoveryPp":17,"afterUsedPct":25}]}
                """;
            default -> throw new AssertionError(lastPath);
        };
        return new Api.Reply(status, response);
    });

    Store connected() throws Exception {
        Store s = new Store();
        s.session = api.pair("https://example.org", "test-shared");
        s.refresh(api, "summary", 100L);
        return s;
    }

    @Test public void savedSessionWithoutDeviceIdStillRefreshesDirectly() {
        Store s = Quota.JSON.fromJson("""
            {"session":{"base":"https://example.org","token":"legacy-device","serviceId":"id","scopes":["summary"]}}
            """, Store.class);
        s.refresh(new Api((url, bearer, body) -> {
            assertEquals("/v1/summary", url.getPath());
            assertEquals("Bearer legacy-device", bearer);
            assertNull(body);
            return new Api.Reply(200, """
                {"schemaVersion":1,"revision":"r","generatedAt":"2026-12-12T08:00:00Z","pools":[]}
                """);
        }), "summary", 100L);
        assertNotNull(s.summary);
        assertEquals(100L, s.received);
    }

    @Test public void failedRefreshKeepsTimestampAndRevocationPurges() throws Exception {
        Store s = connected();
        s.refresh(api, "summary", 200L);
        assertEquals(200L, s.received);
        assertEquals("2026-12-12T07:05:00Z", s.summary.oldest());
        assertEquals("≈100%", s.summary.pool("codex").amount(true));
        status = 0;
        s.refresh(api, "summary", 300L);
        assertTrue(s.offline);
        assertNotNull(s.summary);
        assertEquals(200L, s.received);
        status = 401;
        s.refresh(api, "forecast", 400L);
        assertNull(s.session);
        assertNull(s.summary);
        assertEquals(0L, s.received);
        assertEquals("设备授权已失效，请重新连接", s.message);
    }

    @Test public void swappingWholeWalletsChangesOnlyTheirOwners() throws Exception {
        Store s = connected();
        s.session.scopes.add("wallet");
        String full = """
                {"credits":12.50,"quantity":2,"expiries":["2026-12-12T10:00:00Z",null]}""";
        String empty = """
                {"credits":0,"quantity":0,"expiries":[]}""";
        long now = Quota.time("2026-12-12T08:00:00Z");
        for (boolean swapped : new boolean[]{false, true}) {
            String body = """
                    {"id":"codex","accounts":[
                     {"accountKey":"key-A","label":"A","windows":[],"wallet":%s},
                     {"accountKey":"key-B","label":"B","windows":[],"wallet":%s}],"wallet":%s}
                    """.formatted(swapped ? empty : full, swapped ? full : empty, full);
            s.refresh(new Api((url, auth, data) -> new Api.Reply(200, body)), "pools/codex", now);
            var d = s.detail("codex", now);
            assertEquals(12.50, d.wallet.credits, 0);
            for (var account : d.accounts) {
                var w = account.wallet;
                assertNotNull("missing wallet for " + account.label, w);
                assertEquals("key-" + account.label, account.accountKey);
                boolean hasCards = account.label.equals("A") ^ swapped;
                assertEquals(hasCards ? 12.50 : 0, w.credits, 0);
                assertEquals(hasCards ? 2 : 0, w.quantity.intValue());
                assertEquals(hasCards ? java.util.Arrays.asList(Quota.time("2026-12-12T10:00:00Z"), null)
                        : java.util.Collections.emptyList(), w.available(now));
            }
        }
    }

    @Test public void codexScopesGateNestedWalletAndOwnerIndependently() throws Exception {
        Store s = connected();
        String payload = """
                {"id":"codex","accounts":[{"accountKey":"opaque-A","email":"a@example.org","windows":[],
                "wallet":{"credits":12.5,"quantity":2,"expiries":[null,null]}}],
                "wallet":{"credits":12.5,"quantity":2,"expiries":[null,null]}}""";
        Api detail = new Api((url, auth, data) -> new Api.Reply(200, payload));
        s.refresh(detail, "pools/codex", 1);
        var d = s.detail("codex", 1);
        assertEquals("opaque-A", d.accounts.get(0).accountKey);
        assertNull(d.accounts.get(0).wallet);
        assertNull(d.wallet);
        s.session.scopes.add("wallet");
        s.refresh(detail, "pools/codex", 2);
        assertNotNull(s.detail("codex", 2).accounts.get(0).wallet);
        String cache = Quota.JSON.toJson(s.copy());
        for (String privateField : new String[]{"opaque-A", "a@example.org", "credits", "expiries", "accountKey"})
            assertFalse(cache.contains(privateField));
        s.session.scopes.remove("detail");
        s.refresh(detail, "pools/codex", 3);
        assertNull(s.detail("codex", 3).accounts);
        assertEquals(2, s.detail("codex", 3).wallet.quantity.intValue());
        s.session.scopes.add("detail");
        s.refresh(new Api((url, auth, data) -> new Api.Reply(200, payload.replace("codex", "gemini"))),
                "pools/gemini", 4);
        assertNull(s.detail("gemini", 4).wallet);
        assertNull(s.detail("gemini", 4).accounts.get(0).wallet);
    }

    @Test public void failedRefreshCannotReuseDetailsAfterScopesNarrow() throws Exception {
        Store s = connected();
        s.session.scopes.add("wallet");
        s.refresh(api, "pools/codex", 10L);
        assertNotNull(s.detail("codex", 10L).wallet);
        status = 0;
        s.refresh(api, "pools/codex", 20L);
        assertNotNull(s.detail("codex", 20L).wallet);
        s.session.scopes.remove("wallet");
        s.refresh(api, "pools/codex", 30L);
        var restricted = s.detail("codex", 30L);
        assertTrue(restricted == null || restricted.wallet == null);
        status = 200;
        s.refresh(api, "pools/codex", 40L);
        assertNotNull(s.detail("codex", 40L).accounts);
        s.session.scopes.remove("detail");
        s.session.scopes.add("wallet");
        status = 0;
        s.refresh(api, "pools/codex", 50L);
        restricted = s.detail("codex", 50L);
        assertTrue(restricted == null || restricted.accounts == null);
    }

    @Test public void onlyNonZeroAssetsHaveDisplayTextEvenWhenPartial() throws Exception {
        Store s = connected();
        s.session.scopes.add("wallet");
        for (String[] sample : new String[][]{
                {"{\"credits\":null,\"quantity\":null,\"expiries\":[]}", null, null},
                {"{\"credits\":0,\"quantity\":0,\"expiries\":[]}", null, null},
                {"{\"credits\":12.5,\"quantity\":0,\"expiries\":[],\"creditsPartial\":true,\"cardsPartial\":false,\"partial\":true}",
                        "12.50 积分", null},
                {"{\"credits\":0,\"quantity\":1,\"expiries\":[null],\"creditsPartial\":false,\"cardsPartial\":true,\"partial\":true}",
                        null, "1 张重置卡"},
                {"{\"credits\":0,\"quantity\":0,\"expiries\":[],\"creditsPartial\":true,\"cardsPartial\":true}",
                        null, null},
                {"{\"credits\":2,\"expiries\":[null]}", "2.00 积分", "1 张重置卡"},
                {"{\"credits\":null,\"expiries\":[],\"partial\":true}", null, null},
                {"{\"credits\":\"NaN\",\"quantity\":-1,\"expiries\":[]}", null, null}
        }) {
            String json = "{\"id\":\"codex\",\"accounts\":[],\"wallet\":" + sample[0] + "}";
            s.refresh(new Api((url, auth, data) -> new Api.Reply(200, json)), "pools/codex", 1);
            assertFalse(s.failed.contains("pools/codex"));
            var w = s.detail("codex", 1).wallet;
            assertEquals(sample[1], w.amount());
            assertEquals(sample[2], w.cards(1));
            assertEquals(sample[1] == null ? null : sample[1].replace("积分", "Credits"), w.balance());
        }
    }

    @Test public void detailIsEphemeralAndWalletGated() throws Exception {
        Store s = connected();
        s.refresh(api, "pools/codex", 200L);
        assertEquals(12d, s.detail("codex", 200L).accounts.get(0).windows.get(0).usedPct, 0d);
        assertNull(s.detail("codex", 200L).wallet);
        assertFalse(Quota.JSON.toJson(s).contains("windows"));
        status = 403;
        s.refresh(api, "pools/codex", 300L);
        assertNull(s.detail("codex", 300L));
        assertNotNull(s.summary);
        assertTrue(s.denied.contains("pools/codex"));
        s.refresh(api, "summary", 400L);
        assertNull(s.summary);
        assertNotNull(s.session);
    }

    @Test public void detailPrefersEmailWithoutSavingItOrExposingItToWalletOnlySessions() throws Exception {
        Store s = connected();
        String email = "alexandra.verylongaccountname.for.android.detail.123456789@example.org";
        Api detail = new Api((url, auth, body) -> new Api.Reply(200, """
                {"id":"codex","accounts":[
                {"label":"账号 A","email":"%s","plan":"Pro Annual","windows":[]},
                {"label":"账号 B","email":"  ","windows":[]},
                {"label":"账号 C","windows":[]},
                {"label":"%s","email":null,"windows":[]}]}
                """.formatted(email, email)));
        s.refresh(detail, "pools/codex", 200L);
        var accounts = s.detail("codex", 200L).accounts;
        assertEquals(email, accounts.get(0).label);
        assertEquals("Pro Annual", accounts.get(0).plan);
        assertEquals("账号 B", accounts.get(1).label);
        assertEquals("账号 C", accounts.get(2).label);
        assertEquals(email, accounts.get(3).label);
        assertFalse(Quota.JSON.toJson(s.copy()).contains("@example.org"));
        s.session.scopes.remove("detail");
        s.session.scopes.add("wallet");
        s.refresh(detail, "pools/codex", 300L);
        assertNull(s.detail("codex", 300L).accounts);
    }

    @Test public void hiddenNamesUseOriginalProviderOrderEvenForFable() throws Exception {
        Store s = connected();
        Api claude = new Api((url, auth, body) -> new Api.Reply(200, """
                {"id":"claude","accounts":[
                {"label":"private-label","windows":[{"period":"7d"}]},
                {"id":"private-id","label":"private-hint","email":" private@example.org ",
                 "plan":"Pro","windows":[{"period":"fable/7d","usedPct":27}]},
                {"label":"another@example.org","email":" ","windows":[]}]}
                """));
        s.refresh(claude, "pools/claude", 200L);
        var accounts = s.detail("claude", 200L).accounts;
        var display = new AccountDisplay();
        assertEquals("隐藏邮箱", display.action());
        assertEquals(R.drawable.ic_eye, display.icon());
        assertEquals("private@example.org", display.name(accounts.get(1)));
        display.toggle();
        assertEquals("显示邮箱", display.action());
        assertEquals(R.drawable.ic_eye_off, display.icon());
        assertEquals("账号 1", display.name(accounts.get(0)));
        assertEquals("账号 2", display.name(accounts.get(1)));
        assertEquals("账号 3", display.name(accounts.get(2)));
        Store next = s.copy();
        next.refresh(api, "pools/codex", 300L);
        next.refresh(claude, "pools/claude", 300L);
        assertEquals("账号 1", display.name(next.detail("codex", 300L).accounts.get(0)));
        var refreshed = next.detail("claude", 300L).accounts;
        var fable = refreshed.stream().filter(a -> a.windows.stream()
                .anyMatch(w -> "fable/7d".equals(w.period))).findFirst().orElseThrow();
        assertEquals("账号 2", display.name(fable));
        assertEquals("Pro", fable.plan);
        assertEquals(27d, fable.windows.get(0).usedPct, 0d);
        assertEquals("private@example.org", new AccountDisplay().name(fable));
        display.toggle();
        assertEquals("private-label", display.name(refreshed.get(0)));
        assertEquals("private@example.org", display.name(fable));
        assertEquals("another@example.org", display.name(refreshed.get(2)));
        assertFalse(Quota.JSON.toJson(next).contains("private"));
    }

    @Test public void remarksPrecedeMailboxAndHideTogether() throws Exception {
        Store s = connected();
        Api detail = new Api((url, auth, body) -> new Api.Reply(200, """
                {"id":"claude","accounts":[
                {"label":"fallback","email":"aster@example.org","remark":"  Aster   Team\\n","plan":"Max","windows":[]},
                {"label":"fallback","email":"beryl@example.org","remark":"beryl","plan":"Pro","windows":[]},
                {"label":"fallback","email":null,"remark":"  Cedar  ","plan":"Plus","windows":[]}],
                "fable":{"usedPct":27,"expectedUsedPct":54}}
                """));
        s.refresh(detail, "pools/claude", 200L);
        var accounts = s.detail("claude", 200L).accounts;
        var display = new AccountDisplay();
        assertEquals("aster@example.org", accounts.get(0).label);
        assertEquals("Aster Team", accounts.get(0).remark);
        assertEquals("Aster Team  aster@example.org", display.name(accounts.get(0)));
        assertEquals("Aster Team", display.remark(accounts.get(0)));
        assertEquals("aster@example.org", display.address(accounts.get(0)));
        assertNull("derived local part is not a remark", accounts.get(1).remark);
        assertEquals("beryl@example.org", display.name(accounts.get(1)));
        assertEquals("Cedar", accounts.get(2).remark);
        assertEquals("Cedar", display.name(accounts.get(2)));
        assertNull(display.address(accounts.get(2)));
        display.toggle();
        assertEquals("账号 1", display.name(accounts.get(0)));
        assertNull(display.remark(accounts.get(0)));
        assertNull(display.address(accounts.get(0)));
        assertEquals("账号 2", display.name(accounts.get(1)));
        assertFalse(Quota.JSON.toJson(s.copy()).contains("Aster"));
    }

    @Test public void unusedRequiresARealZeroAndNoFailureOrEstimate() {
        var a = Quota.JSON.fromJson("""
                {"windows":[{"period":"5h","rawUsedPct":0,"usedPct":0,"resetAt":null}]}
                """, Store.Account.class);
        var w = a.windows.get(0);
        assertEquals("尚未使用", w.notice(a)); // Legacy payload.
        a.cached = true;
        assertEquals("", w.notice(a));
        assertTrue(a.notice(0).contains("缓存"));
        a.cached = false;
        a.failed = true;
        assertEquals("", w.notice(a));
        assertTrue(a.notice(0).contains("刷新失败"));
        a.failed = false;
        w.status = "estimated";
        assertTrue(w.notice(a).contains("估算"));
        w.status = "ok";
        w.resetAt = "2026-12-12T12:00:00Z";
        assertEquals("", w.notice(a));
        w.usedPct = w.rawUsedPct = null;
        assertTrue(w.notice(a).contains("用量"));
        w.resetAt = null;
        w.rawUsedPct = 12d;
        w.usedPct = 15d;
        assertEquals("未返回重置时间，暂时无法计算配速", w.notice(a));
        var month = Quota.JSON.fromJson("""
                {"windows":[{"period":"month","rawUsedPct":0,"usedPct":0,"resetAt":null}]}
                """, Store.Account.class).windows.get(0);
        assertEquals("月额度", month.name());
        assertEquals("尚未使用", month.notice(a));
    }

    @Test public void cachedFailureIsDatedOnlyWhenTheMeasurementIsKnown() {
        var a = Quota.JSON.fromJson("""
                {"failed":true,"cached":true,"observedAt":null,"windows":[{"period":"7d","usedPct":53}],
                 "issues":[{"code":"refresh_failed","message":"刷新失败，显示上次读数","affects":["freshness"]}]}
                """, Store.Account.class);
        long now = Quota.time("2026-12-12T08:30:00Z");
        assertEquals("刷新失败，沿用缓存读数，更新时间未知", a.notice(now));
        a.observedAt = "2026-12-12T08:01:00Z";
        assertEquals("刷新失败，沿用29 分钟前的读数", a.notice(now));
        a.windows.clear();
        assertFalse(a.notice(now).contains("沿用"));
    }

    @Test public void detailKeepsIssueScopesInMemoryOnly() throws Exception {
        Store s = connected();
        String json = """
            {"id":"codex","status":"partial","issues":[{"code":"refresh_failed","message":"1 个账号刷新失败"}],
             "accounts":[{"label":"A","failed":true,"cached":false,"issues":[{"code":"refresh_failed",
              "message":"刷新失败，显示上次读数","affects":["freshness"]}],"windows":[
              {"status":"partial","period":"5h","usedPct":20,"rawUsedPct":20,"resetAt":null,
              "issues":[{"code":"missing_reset_time","message":"未返回重置时间，暂时无法计算配速",
              "actionRequired":false,"affects":["pace","reset_forecast"],"window":"5h"}]}]}]}
            """;
        s.refresh(new Api((url, auth, data) -> new Api.Reply(200, json)), "pools/codex", 1);
        String decoded = Quota.JSON.toJson(s.detail("codex", 1));
        for (String value : new String[]{"1 个账号刷新失败", "刷新失败，显示上次读数", "missing_reset_time",
                "reset_forecast", "\"failed\":true", "\"cached\":false", "\"status\":\"partial\""}) {
            assertTrue(value, decoded.contains(value));
            assertFalse(value, Quota.JSON.toJson(s.copy()).contains(value));
        }
    }

    @Test public void missingResetNeverDrawsAPaceMarkerEvenWithAnOldExpectedValue() {
        Store.Window w = Quota.JSON.fromJson("""
                {"period":"5h","rawUsedPct":0,"usedPct":0,"resetAt":null,"capPct":80,
                 "expectedUsedPct":50,"status":"unused","issues":[]}
                """, Store.Window.class);
        assertNull(w.rawExpected());
        w.rawUsedPct = 12d;
        w.usedPct = 15d;
        assertNull(w.rawExpected());
        w.resetAt = "2026-12-12T12:00:00Z";
        assertEquals(40d, w.rawExpected(), 0d);
    }

    @Test public void usesRawScaleForAccountPaceAndReportsUsableFable() {
        Store.Detail detail = Quota.JSON.fromJson("""
            {"id":"claude","usableFablePct":40,"accounts":[{"windows":[
             {"period":"7d","capPct":80,"rawUsedPct":30,"expectedUsedPct":50,"resetAt":"2026-12-12T12:00:00Z"},
             {"period":"5h","capPct":80}]}]}
            """, Store.Detail.class);
        assertEquals(40d, detail.usableFablePct, 0d);
        assertEquals(40d, detail.accounts.get(0).week().rawExpected(), 0d);
        assertEquals(30d, detail.accounts.get(0).week().displayUsed(), 0d);
        assertNull(detail.accounts.get(0).windows.get(1).rawExpected());
        var capped = Quota.JSON.fromJson("""
            {"period":"7d","capPct":60,"rawUsedPct":30,"usedPct":50,
             "expectedUsedPct":50,"resetAt":"2026-12-12T12:00:00Z"}
            """, Store.Window.class);
        assertEquals(30d, capped.displayUsed(), 0d);
        assertTrue(Quota.percent(capped.displayUsed(), false).equals("30%"));
        assertTrue(Quota.percent(capped.displayUsed(), true).equals("70%"));
        capped.rawUsedPct = null;
        assertEquals(50d, capped.displayUsed(), 0d);
    }

    @Test public void fableAccountUsesEffectiveCapacityWithoutNominalCap() {
        Store.Window fable = Quota.JSON.fromJson("""
            {"period":"fable/7d","capPct":80,"rawUsedPct":30,"usedPct":50,"expectedUsedPct":50,
             "resetAt":"2026-12-12T12:00:00Z","effectiveUsedPct":60,"effectiveRemainingPct":40,
             "effectiveExpectedUsedPct":55,"effectivePaceUsedPp":5}
            """, Store.Window.class);
        assertTrue(fable.effective());
        assertEquals(60d, fable.displayUsed(), 0d);
        assertEquals(55d, fable.displayExpected(), 0d);
        assertEquals(5d, fable.displayPace(), 0d);
        assertNull(fable.displayCap());
        fable.effectiveExpectedUsedPct = null;
        assertNull(fable.displayExpected());
        fable.effectiveUsedPct = null;
        assertFalse(fable.effective());
        assertEquals(30d, fable.displayUsed(), 0d);
        assertEquals(40d, fable.displayExpected(), 0d);
        assertEquals(80d, fable.displayCap(), 0d);
    }

    @Test public void ordersForecastWithoutInventingNumbers() throws Exception {
        Store s = connected();
        s.refresh(api, "forecast", 300L);
        assertEquals("codex", s.forecast.events.get(0).id);
        assertEquals("-17%", Quota.recovery(s.forecast.events.get(0).recoveryPp, false));
        assertEquals("—", Quota.recovery(s.forecast.events.get(1).recoveryPp, true));
        assertFalse(Quota.JSON.toJson(s).contains("afterUsedPct"));
    }

    @Test public void overviewKeepsSeparateWeeklyFableAndWalletInMemory() throws Exception {
        Store s = connected();
        s.session.scopes.add("wallet");
        s.refresh(new Api((url, auth, body) -> new Api.Reply(200, """
                {"id":"claude","usableFablePct":27,"accounts":[],"unknown":true,
                 "fable":{"usedPct":36,"expectedUsedPct":58,"paceUsedPp":-22,"afterUsedPct":null}}
                """)), "pools/claude", 120L);
        Store copy = s.copy();
        copy.refresh(api, "pools/codex", 150L);
        assertEquals(36d, copy.detail("claude", 150L).fable.usedPct, 0d);
        assertEquals(27d, copy.detail("claude", 150L).usableFablePct, 0d);
        assertEquals(123d, copy.detail("codex", 150L).wallet.credits, 0d);
        assertNull(s.detail("codex", 150L));
        assertNull(copy.detail("claude", 120L + 86_400_000L));
        assertFalse(Quota.JSON.toJson(copy).contains("usableFablePct"));
        status = 403;
        copy.refresh(api, "pools/codex", 160L);
        assertNull(copy.detail("codex", 160L));
        assertNotNull(copy.detail("claude", 160L));
        status = 401;
        copy.refresh(api, "summary", 170L);
        assertNull(copy.detail("claude", 170L));
    }

    @Test public void fableUsesProviderMeasurementWhenWindowHasNoOwnTime() throws Exception {
        Store s = connected();
        s.refresh(new Api((url, auth, body) -> new Api.Reply(200, """
                {"id":"claude","observedAt":"2026-12-12T07:05:00Z","checkedAt":"2026-12-12T08:05:00Z",
                 "fable":{"usedPct":12,"expectedUsedPct":null},"accounts":[]}
                """)), "pools/claude", 600L);
        assertEquals("2026-12-12T07:05:00Z", s.detail("claude", 600L).fable.observedAt);
    }

    @Test public void claudeReadsKeyUsableAndInlineEventsWithoutPollutingTheCalendar() throws Exception {
        Store s = connected();
        s.refresh(api, "forecast", 100L);
        String payload = """
            {"id":"claude","accounts":[{"accountKey":"opaque-A","label":"A","windows":[]}],
             "usableFablePct":52.6,"fable":{"usedPct":0,"nextResetAt":"2026-12-12T09:00:00Z","recoveryPp":6,
             "events":[{"at":"2026-12-12T12:00:00Z","recoveryPp":9,"afterUsedPct":81},
                       {"at":"2026-12-12T09:00:00Z","recoveryPp":6,"afterUsedPct":null}]}}
            """;
        s.refresh(new Api((url, auth, data) -> new Api.Reply(200, payload)), "pools/claude", 150L);
        var d = s.detail("claude", 150L);
        assertEquals("opaque-A", d.accounts.get(0).accountKey);
        assertEquals("0%", d.fable.amount(false));
        assertEquals(2, d.fable.forecast().size());
        assertEquals("-6%", Quota.recovery(d.fable.forecast().get(0).recoveryPp, false));
        assertEquals("+9%", Quota.recovery(d.fable.forecast().get(1).recoveryPp, true));
        String decoded = Quota.JSON.toJson(d.fable);
        assertTrue(decoded.contains("2026-12-12T12:00:00Z"));
        assertFalse(decoded.contains("afterUsedPct"));
        assertEquals(2, s.forecast.events.size());
        assertFalse(Quota.JSON.toJson(s).contains("2026-12-12T12:00:00Z"));
        assertFalse(Quota.JSON.toJson(s).contains("opaque-A"));
    }

    @Test public void providerHeaderSumsKnownWeeklyMultipliers() {
        var d = Quota.JSON.fromJson("""
            {"accounts":[{"label":"A","windows":[{"period":"7d","weight":20}]},
                         {"label":"B","windows":[{"period":"5h","weight":1},{"period":"7d","weight":10}]}]}
            """, Store.Detail.class);
        assertEquals("30×", d.totalRateLabel());
        d.accounts.get(1).windows.get(1).weight = null;
        assertEquals("", d.totalRateLabel());
        d.accounts = java.util.Collections.emptyList();
        assertEquals("", d.totalRateLabel());
    }

    @Test public void onlyAnAbsentFableSeriesFallsBackToNextReset() {
        var d = Quota.JSON.fromJson("""
            {"fable":{"nextResetAt":"2026-12-12T10:00:00Z","recoveryPp":11}}
            """, Store.Detail.class);
        assertEquals(1, d.fable.forecast().size());
        assertEquals(d.fable.nextResetAt, d.fable.forecast().get(0).at);
        assertEquals("-11%", Quota.recovery(d.fable.forecast().get(0).recoveryPp, false));
        d.fable.events = java.util.Collections.emptyList();
        assertTrue(d.fable.forecast().isEmpty());
    }
}
