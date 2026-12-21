package fun.ssoo.quotapace;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.util.ArrayList;
import java.util.List;
import org.junit.Test;
import static org.junit.Assert.*;

public class SettingsTest {
    private static final String DATA = """
            {"revision":"opaque/1","unknown":{},"sources":[
            {"id":"local","name":"本机","url":"http://127.0.0.1:3425","prefix":"","enabled":true,"providers":["claude"],"hasKey":false},
            {"id":"external","name":"团队","url":"https://gw.example.org","prefix":"team","enabled":true,"providers":["codex"],"hasKey":true,"key":"must-not-roundtrip"}],
            "geminiEnabled":true,"geminiCaps":{"5h":80,"7d":null},"refresh":{"staleMinutes":30}}
            """;
    private static final String ACCOUNTS = """
            [{"id":"native","name":"原生 agy","enabled":true,"plan":"pro","caps":{"5h":60,"7d":null},"state":"ready"},
             {"id":"agys:Work","name":"agys / Work","enabled":false,"plan":"unknown","caps":{"5h":null,"7d":42.5},"state":"changed"}]
            """;
    private static String withAccounts(String accounts) {
        return DATA.replace("\"geminiEnabled\"", "\"geminiAccounts\":" + accounts + ",\"geminiEnabled\"");
    }
    private Settings readAccounts(String accounts) {
        return Settings.exchange(new Api((u, a, b) -> new Api.Reply(200, withAccounts(accounts))), session, null).page;
    }

    private final Api.Session session = Quota.JSON.fromJson("""
            {"base":"https://example.org/root","token":"device-test","scopes":["summary"]}
            """, Api.Session.class);
    private final List<JsonObject> posts = new ArrayList<>();
    private final Api api = new Api((url, bearer, body) -> {
        assertEquals("https://example.org/root/v1/settings", url.toString());
        assertEquals("Bearer device-test", bearer);
        if (body != null) posts.add(JsonParser.parseString(body).getAsJsonObject());
        return new Api.Reply(200, body == null ? DATA : DATA.replace("opaque/1", "opaque/2")
                .replace("\"staleMinutes\":30", "\"staleMinutes\":17"));
    });

    @Test public void readThenTestSourceWithoutLeakingOrSavingKey() throws Exception {
        Settings page = api.settings(session, null);
        assertTrue(posts.isEmpty());
        Settings.Source item = page.sources.get(1);
        assertTrue(item.hasKey);
        assertFalse(Quota.JSON.toJson(page).contains("must-not-roundtrip"));
        JsonObject probe = page.source(item, "团队", item.url, "team", true, List.of("codex"), "", false, true);
        Settings response = api.settings(session, probe);
        assertEquals("opaque/2", response.revision);
        assertEquals("test", posts.get(0).get("action").getAsString());
        assertEquals("opaque/1", posts.get(0).get("revision").getAsString());
        assertEquals(3, posts.get(0).size());
        JsonObject source = posts.get(0).getAsJsonObject("source");
        assertFalse(source.has("key"));
        assertEquals("external", source.get("id").getAsString());
        assertThrows(IllegalArgumentException.class, () -> page.source(item, item.name, "https://new.example.org",
                "", true, item.providers, "", false, false));
        api.settings(session, page.source(item, item.name, "https://new.example.org", "", true, item.providers,
                "synthetic", false, false));
        assertEquals("source", posts.get(1).get("action").getAsString());
        assertEquals("synthetic", posts.get(1).getAsJsonObject("source").get("key").getAsString());
        assertFalse(Quota.JSON.toJson(page).contains("synthetic"));
    }

    @Test public void sourceRulesProtectLocalAndPreventUnintendedKeyChanges() throws Exception {
        Settings page = api.settings(session, null);
        Settings.Source local = page.sources.get(0), item = page.sources.get(1);
        for (String invalid : new String[]{"http://example.org", "https://user@example.org", "https://example.org?q=x", "https://localhost", "https://127.0.0.1"})
            assertThrows(IllegalArgumentException.class, () -> page.source(null, "新", invalid, "", true, item.providers, "", false, true));
        assertThrows(IllegalArgumentException.class, () -> page.source(local, "本机", item.url, "", true, item.providers, "", false, false));
        assertThrows(IllegalArgumentException.class, () -> page.source(item, "新", item.url, "/team", true, item.providers, "", false, true));
        assertThrows(IllegalArgumentException.class, () -> page.source(item, "新", item.url, "", true, List.of("gemini"), "", false, true));
        assertThrows(IllegalArgumentException.class, () -> page.source(item, "新", item.url, "", true, List.of(), "", false, true));
        assertThrows(IllegalArgumentException.class, () -> page.source(item, "新", item.url, "", true, item.providers, "other", true, true));
        assertTrue(page.source(item, "改", item.url, "", false, item.providers, "", true, false)
                .getAsJsonObject("source").get("clearKey").getAsBoolean());
        JsonObject withOpenCode = page.source(item, "改", item.url, "", true,
                List.of("claude", "codex", "opencode-go"), "", false, false);
        assertEquals("[\"claude\",\"codex\",\"opencode-go\"]",
                withOpenCode.getAsJsonObject("source").get("providers").toString());
        assertEquals("", page.source(null, "新", item.url, "", true, item.providers, "", false, false)
                .getAsJsonObject("source").get("id").getAsString());
        assertEquals("local", page.source(local, "本机", local.url, "a/b", false, item.providers, "", false, false)
                .getAsJsonObject("source").get("id").getAsString());
        assertThrows(IllegalArgumentException.class, () -> page.remove(local));
        assertEquals("external", page.remove(item).get("id").getAsString());
        while (page.sources.size() < 8) page.sources.add(item);
        assertThrows(IllegalArgumentException.class, () -> page.source(null, "新", item.url, "", true, item.providers, "", false, false));
    }

    @Test public void settingsDiscardLegacyAccountConfiguration() {
        String legacy = """
                {"revision":"old","sources":[],"accounts":[{"label":"old","caps":{"7d":80}}],
                 "refresh":{"staleMinutes":45,"geminiEnabled":false}}
                """;
        Settings.Result result = Settings.exchange(new Api((u, a, b) -> new Api.Reply(200, legacy)), session, null);
        assertEquals(200, result.status);
        JsonObject page = Quota.JSON.toJsonTree(result.page).getAsJsonObject();
        assertFalse(page.has("accounts"));
        assertFalse(page.get("geminiEnabled").getAsBoolean());
        assertEquals(45, result.page.refresh.staleMinutes);
    }

    @Test public void refreshSavesJustOneThresholdAndReadsBackTheServerValue() {
        Settings.Result read = Settings.exchange(api, session, null);
        assertEquals(200, read.status);
        Settings page = read.page;
        assertTrue(page.geminiEnabled);
        assertEquals(30, page.refresh.staleMinutes);
        Settings.Result saved = Settings.exchange(api, session, page.refresh(17));
        assertEquals(200, saved.status);
        assertEquals(17, saved.page.refresh.staleMinutes);
        assertEquals("opaque/2", saved.page.revision);
        assertEquals(JsonParser.parseString("""
                {"action":"refresh","revision":"opaque/1","refresh":{"staleMinutes":17}}
                """), posts.get(0));
        for (int n : new int[]{1, 1440})
            assertEquals(n, page.refresh(n).getAsJsonObject("refresh").get("staleMinutes").getAsInt());
        for (int n : new int[]{-1, 0, 1441})
            assertThrows(IllegalArgumentException.class, () -> page.refresh(n));
    }

    @Test public void geminiIsAnIndependentSourceWriteUsingLatestRevision() throws Exception {
        Settings page = api.settings(session, null);
        Settings updated = api.settings(session, page.refresh(17));
        api.settings(session, updated.gemini(false));
        assertEquals(JsonParser.parseString("""
                {"action":"gemini","enabled":false,"revision":"opaque/2"}
                """), posts.get(1));
    }

    @Test public void geminiAccountsAreOptionalAndKeepBothSourcesSeparate() {
        JsonObject page = Quota.JSON.toJsonTree(readAccounts(ACCOUNTS)).getAsJsonObject();
        assertTrue(page.has("geminiAccounts"));
        assertEquals(Quota.JSON.toJsonTree(JsonParser.parseString(ACCOUNTS)), page.get("geminiAccounts"));
        assertTrue(Quota.JSON.toJsonTree(readAccounts("[]")).getAsJsonObject().getAsJsonArray("geminiAccounts").isEmpty());
        assertFalse(Quota.JSON.toJsonTree(Settings.exchange(api, session, null).page).getAsJsonObject().has("geminiAccounts"));
    }

    @Test public void invalidAccountCannotBeEditedAsADifferentOrDefaultAccount() {
        for (String invalid : new String[]{"[null]", "[{}]", ACCOUNTS.replace("agys:Work", "native"),
                ACCOUNTS.replace("agys:Work", "agys:"), ACCOUNTS.replace("agys:Work", "other"),
                ACCOUNTS.replace("\"enabled\":false", "\"enabled\":\"false\""),
                ACCOUNTS.replace("\"plan\":\"pro\",", ""), ACCOUNTS.replace("\"pro\"", "\"unrecognized\""),
                ACCOUNTS.replace("\"state\":\"ready\"", "\"state\":null"),
                ACCOUNTS.replace("\"name\":\"原生 agy\"", "\"name\":null"),
                ACCOUNTS.replace("\"caps\"", "\"limits\""), ACCOUNTS.replace("\"5h\":null,", ""),
                ACCOUNTS.replace("42.5", "\"42.5\""), ACCOUNTS.replace("42.5", "0"), ACCOUNTS.replace("60", "101")})
            assertNull(invalid, readAccounts(invalid));
    }

    @Test public void accountListReplacesEvenPresentLegacyCapsButNotTheMasterSwitch() {
        for (String accounts : new String[]{ACCOUNTS, "[]"}) {
            Settings page = readAccounts(accounts);
            assertThrows(IllegalArgumentException.class, () -> page.geminiCaps("50", ""));
            Settings.exchange(api, session, page.gemini(false));
            assertEquals(JsonParser.parseString("""
                    {"action":"gemini","revision":"opaque/1","enabled":false}
                    """), posts.get(posts.size() - 1));
        }
    }

    @Test public void geminiAccountWritesOnlyTheChosenRowAndReadsBackTheNewRevision() {
        Api accountsApi = new Api((url, auth, body) -> {
            assertEquals("/root/v1/settings", url.getPath());
            posts.add(JsonParser.parseString(body).getAsJsonObject());
            return new Api.Reply(200, withAccounts(ACCOUNTS).replace("opaque/1", "opaque/2")
                    .replace("changed", "pending").replace("\"plan\":\"unknown\"", "\"plan\":\"ultra-5x\"")
                    .replace("\"enabled\":false", "\"enabled\":true"));
        });
        Settings page = readAccounts(ACCOUNTS);
        Settings.GeminiAccount work = page.geminiAccounts.get(1);
        Settings saved = Settings.exchange(accountsApi, session,
                page.geminiAccount(work, true, Settings.GeminiPlan.ULTRA_5X, "", "42.5")).page;
        assertEquals(JsonParser.parseString("""
                {"action":"geminiAccount","revision":"opaque/1","id":"agys:Work","enabled":true,
                 "plan":"ultra-5x","caps":{"5h":null,"7d":42.5}}
                """), posts.get(0));
        assertEquals("pending", saved.geminiAccounts.get(1).state);
        assertTrue(saved.geminiAccounts.get(1).enabled);
        assertFalse(work.enabled);
        Settings.exchange(accountsApi, session, saved.geminiAccount(saved.geminiAccounts.get(0), false,
                Settings.GeminiPlan.PRO, "", ""));
        assertEquals(JsonParser.parseString("""
                {"action":"geminiAccount","revision":"opaque/2","id":"native","enabled":false,
                 "plan":"pro","caps":{"5h":null,"7d":null}}
                """), posts.get(1));
        assertThrows(IllegalArgumentException.class, () -> saved.geminiAccount(work, true, work.plan, "", ""));
        assertThrows(IllegalArgumentException.class, () -> page.geminiAccount(work, true, work.plan, "0", ""));
        assertThrows(IllegalArgumentException.class, () -> page.geminiAccount(work, true, work.plan, "", "101"));
        assertThrows(IllegalArgumentException.class, () -> page.geminiAccount(work, true, null, "", ""));
    }

    @Test public void geminiPlanPickerCoversAllWireValues() {
        String[] values = {"unknown", "pro", "ultra", "ultra-5x", "ultra-20x"};
        String[] labels = {"未知", "Pro", "Ultra", "Ultra 5×", "Ultra 20×"};
        Settings page = readAccounts(ACCOUNTS);
        Settings.GeminiPlan[] plans = Settings.GeminiPlan.values();
        assertEquals(values.length, plans.length);
        for (int i = 0; i < values.length; i++) {
            Settings.GeminiAccount row = readAccounts(ACCOUNTS.replace("\"pro\"", "\"" + values[i] + "\"")).geminiAccounts.get(0);
            assertEquals(plans[i], row.plan);
            assertEquals(labels[i], row.plan.toString());
            assertEquals(values[i], page.geminiAccount(page.geminiAccounts.get(0), true, row.plan, "", "")
                    .get("plan").getAsString());
        }
    }

    @Test public void geminiCapsSaveTwoIndependentWindowsAndAllowBlankDefaults() throws Exception {
        Settings page = api.settings(session, null);
        assertNotNull(page.geminiCaps);
        assertEquals(80.0, page.geminiCaps.fiveHour, 0);
        assertNull(page.geminiCaps.weekly);
        Settings.exchange(api, session, page.geminiCaps("60", ""));
        assertEquals(JsonParser.parseString("""
                {"action":"geminiCaps","revision":"opaque/1","geminiCaps":{"5h":60,"7d":null}}
                """), posts.get(0));
        Settings.exchange(api, session, page.geminiCaps("", "45.5"));
        assertEquals(JsonParser.parseString("""
                {"action":"geminiCaps","revision":"opaque/1","geminiCaps":{"5h":null,"7d":45.5}}
                """), posts.get(1));
        Settings.exchange(api, session, page.geminiCaps("", ""));
        assertEquals(JsonParser.parseString("""
                {"action":"geminiCaps","revision":"opaque/1","geminiCaps":{"5h":null,"7d":null}}
                """), posts.get(2));
        for (String invalid : new String[]{"0", "101", "-1", "0.001", "1.234", "1e1", "abc", "30 分钟"})
            assertThrows(IllegalArgumentException.class, () -> page.geminiCaps(invalid, ""));
        assertThrows(IllegalArgumentException.class, () -> page.geminiCaps("", "101"));
        assertEquals("60", Settings.capText(60.0));
        assertEquals("45.5", Settings.capText(45.5));
        assertEquals("0.01", Settings.capText(0.01));
        assertEquals("", Settings.capText(null));
        for (String malformed : new String[]{"0.001", "101", "-1"})
            assertNull(Settings.exchange(new Api((url, auth, body) -> new Api.Reply(200,
                    DATA.replace("\"5h\":80", "\"5h\":" + malformed))), session, null).page);
    }

    @Test public void conflictReloadsOnceWithoutReplayingOrEchoingInput() throws Exception {
        List<String> methods = new ArrayList<>();
        Api conflict = new Api((url, bearer, body) -> {
            methods.add(body == null ? "GET" : "POST");
            return body == null ? new Api.Reply(200, DATA.replace("opaque/1", "changed"))
                    : new Api.Reply(409, "sensitive");
        });
        JsonObject save = api.settings(session, null).refresh(10);
        Settings.Result result = Settings.exchange(conflict, session, save);
        assertEquals(List.of("POST", "GET"), methods);
        assertEquals("changed", result.page.revision);
        assertEquals(409, result.status);
        assertTrue(result.message.contains("重新加载"));
        for (int code : new int[]{400, 401, 403, 404, 422, 500}) {
            Settings.Result bad = Settings.exchange(new Api((u, b, data) -> new Api.Reply(code, "sensitive")), session, save);
            assertNull(bad.page);
            assertEquals(code, bad.status);
            assertFalse(bad.message.contains("sensitive"));
            if (code == 403) assertTrue(bad.message.contains("只读"));
            if (code == 404) assertTrue(bad.message.contains("不支持"));
        }
        assertNull(Settings.exchange(new Api((u,b,d) -> new Api.Reply(200, "{}")), session, null).page);
        assertNull(Settings.exchange(new Api((u,b,d) -> new Api.Reply(200, DATA.replace("\"providers\"", "\"invalid\""))), session, null).page);
    }

    @Test public void invalidThresholdCannotBecomeASuccessfulSave() {
        for (String invalid : new String[]{"0", "1441", "1.5"}) {
            Settings.Result malformed = Settings.exchange(new Api((url, auth, body) -> new Api.Reply(200,
                    DATA.replace("\"staleMinutes\":30", "\"staleMinutes\":" + invalid))), session, null);
            assertNull(malformed.page);
            assertNotEquals(200, malformed.status);
        }
    }
}
