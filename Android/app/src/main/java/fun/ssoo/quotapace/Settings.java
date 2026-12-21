package fun.ssoo.quotapace;

import com.google.gson.JsonElement;
import com.google.gson.JsonNull;
import com.google.gson.JsonObject;
import com.google.gson.annotations.SerializedName;
import java.net.InetAddress;
import java.net.URI;
import java.net.UnknownHostException;
import java.util.HashSet;
import java.util.List;

/** One response for the active settings screen. Never part of Store or saved activity state. */
final class Settings {
    String revision;
    List<Source> sources;
    Boolean geminiEnabled;
    GeminiCaps geminiCaps;
    List<GeminiAccount> geminiAccounts; // null: legacy caps editor; []: no accounts discovered.
    Refresh refresh;

    enum GeminiPlan {
        @SerializedName("unknown") UNKNOWN("未知"),
        @SerializedName("pro") PRO("Pro"),
        @SerializedName("ultra") ULTRA("Ultra"),
        @SerializedName("ultra-5x") ULTRA_5X("Ultra 5×"),
        @SerializedName("ultra-20x") ULTRA_20X("Ultra 20×");

        private final String label;
        GeminiPlan(String label) { this.label = label; }
        @Override public String toString() { return label; }
    }

    static final class GeminiAccount {
        String id, name, state;
        GeminiPlan plan;
        boolean enabled;
        GeminiCaps caps;

        String stateLabel() {
            return switch (state) {
                case "ready" -> "就绪";
                case "pending" -> "等待采集";
                case "missing" -> "未找到账号";
                case "empty" -> "账号为空";
                case "unsafe" -> "配置不安全";
                case "auth" -> "登录失效";
                case "unavailable" -> "暂不可用";
                case "duplicate" -> "账号重复";
                case "changed" -> "账号已变化，请确认后重新开启";
                case "disabled" -> "已关闭";
                default -> "状态未知";
            };
        }

        // Gson coerces strings to booleans/numbers and treats an absent cap as null.
        // Don't let a partial account response turn into an unintended change on save.
        static GeminiAccount decode(JsonObject row) {
            for (String key : new String[]{"id", "name", "state", "plan"})
                if (!row.getAsJsonPrimitive(key).isString()) throw new IllegalArgumentException();
            if (!row.getAsJsonPrimitive("enabled").isBoolean()) throw new IllegalArgumentException();
            for (String key : new String[]{"5h", "7d"}) {
                JsonElement cap = row.getAsJsonObject("caps").get(key);
                if (cap == null || !cap.isJsonNull() && !cap.getAsJsonPrimitive().isNumber())
                    throw new IllegalArgumentException();
            }
            GeminiAccount account = Quota.JSON.fromJson(row, GeminiAccount.class);
            if (!(account.id.equals("native") || account.id.matches("agys:.+"))
                    || account.name.trim().isEmpty() || account.plan == null
                    || !validCap(account.caps.fiveHour) || !validCap(account.caps.weekly))
                throw new IllegalArgumentException();
            return account;
        }
    }

    static final class GeminiCaps {
        @SerializedName("5h") Double fiveHour;
        @SerializedName("7d") Double weekly;
    }

    static final class Source {
        String id, name, url, prefix;
        Boolean enabled, hasKey;
        List<String> providers;
        boolean local() { return "local".equals(id); }
    }
    static final class Refresh {
        int staleMinutes = 30;
        Boolean geminiEnabled; // Earlier servers nested this source switch under refresh.
    }

    static final class Result {
        final Settings page;
        final int status;
        final String message;
        Result(Settings page, int status, String message) {
            this.page = page;
            this.status = status;
            this.message = message;
        }
    }

    static Result exchange(Api api, Api.Session session, JsonObject command) {
        try {
            Settings s = api.settings(session, command);
            if (s == null || s.revision == null || s.sources == null || s.refresh == null)
                throw new IllegalArgumentException();
            if (s.geminiEnabled == null) s.geminiEnabled = s.refresh.geminiEnabled;
            if (s.geminiEnabled == null) throw new IllegalArgumentException();
            validateMinutes(s.refresh.staleMinutes);
            if (s.geminiAccounts != null) {
                HashSet<String> ids = new HashSet<>();
                for (GeminiAccount account : s.geminiAccounts)
                    if (account == null || !ids.add(account.id)) throw new IllegalArgumentException();
            } else if (s.geminiCaps != null) {
                if (!validCap(s.geminiCaps.fiveHour) || !validCap(s.geminiCaps.weekly))
                    throw new IllegalArgumentException();
            }
            for (Source source : s.sources) {
                if (source.id == null || source.name == null || source.url == null || source.prefix == null
                        || source.providers == null || source.enabled == null || source.hasKey == null)
                    throw new IllegalArgumentException();
            }
            String message = command == null ? "" : "test".equals(command.get("action").getAsString())
                    ? "连接正常 · 未保存" : "已保存到服务器";
            return new Result(s, 200, message);
        } catch (Api.Http e) {
            if (e.status == 409 && command != null) {
                Result latest = exchange(api, session, null);
                if (latest.page == null) return latest;
                return new Result(latest.page, 409, "设置已在别处更改，已重新加载，请核对后再保存");
            }
            return new Result(null, e.status, switch (e.status) {
                case 400 -> "设置无效，请核对输入";
                case 401 -> "设备授权已失效，请重新连接";
                case 403 -> "当前连接只读，仍可调整本机设置";
                case 404 -> "服务器不支持共享设置";
                case 422 -> "网关不可用，请核对地址和密钥";
                default -> "共享设置暂时不可用，请重试";
            });
        } catch (java.io.IOException | RuntimeException e) {
            return new Result(null, 0, "无法确认服务器设置，请检查网络并重试");
        }
    }

    private JsonObject command(String action) {
        JsonObject obj = new JsonObject();
        obj.addProperty("action", action);
        obj.addProperty("revision", revision);
        return obj;
    }

    private static void validateMinutes(int minutes) {
        if (minutes < 1 || minutes > 1440) throw new IllegalArgumentException("请填写 1 至 1440 之间的整数");
    }

    JsonObject refresh(int minutes) {
        validateMinutes(minutes);
        JsonObject values = new JsonObject();
        values.addProperty("staleMinutes", minutes);
        JsonObject cmd = command("refresh");
        cmd.add("refresh", values);
        return cmd;
    }

    JsonObject gemini(boolean enabled) {
        JsonObject cmd = command("gemini");
        cmd.addProperty("enabled", enabled);
        return cmd;
    }

    private static boolean validCap(Double value) {
        return value == null || (Double.isFinite(value) && value >= 0.01 && value <= 100);
    }

    static Double parseCap(String text) {
        String trimmed = text == null ? "" : text.trim();
        if (trimmed.isEmpty()) return null;
        if (!trimmed.matches("\\d+(?:\\.\\d{1,2})?")) throw new IllegalArgumentException();
        double value = Double.parseDouble(trimmed);
        if (!(value >= 0.01 && value <= 100) || !Double.isFinite(value))
            throw new IllegalArgumentException();
        return value;
    }

    static String capText(Double value) {
        return value == null ? "" : java.math.BigDecimal.valueOf(value).stripTrailingZeros().toPlainString();
    }

    private static void addCap(JsonObject target, String name, Double value) {
        if (value == null) target.add(name, JsonNull.INSTANCE);
        else if (value == Math.rint(value)) target.addProperty(name, value.longValue());
        else target.addProperty(name, value);
    }

    private static JsonObject caps(String fiveHour, String weekly) {
        JsonObject caps = new JsonObject();
        addCap(caps, "5h", parseCap(fiveHour));
        addCap(caps, "7d", parseCap(weekly));
        return caps;
    }

    JsonObject geminiCaps(String fiveHour, String weekly) {
        if (geminiAccounts != null) throw new IllegalArgumentException();
        JsonObject cmd = command("geminiCaps");
        cmd.add("geminiCaps", caps(fiveHour, weekly));
        return cmd;
    }

    JsonObject geminiAccount(GeminiAccount account, boolean enabled, GeminiPlan plan, String fiveHour, String weekly) {
        if (geminiAccounts == null || !geminiAccounts.contains(account) || plan == null)
            throw new IllegalArgumentException();
        JsonObject cmd = command("geminiAccount");
        cmd.addProperty("id", account.id);
        cmd.addProperty("enabled", enabled);
        cmd.add("plan", Quota.JSON.toJsonTree(plan));
        cmd.add("caps", caps(fiveHour, weekly));
        return cmd;
    }

    JsonObject remove(Source item) {
        if (item.local()) throw new IllegalArgumentException("无法移除内置来源");
        JsonObject cmd = command("remove");
        cmd.addProperty("id", item.id);
        return cmd;
    }

    private static boolean publicGateway(String url) {
        try {
            String host = URI.create(Api.base(url)).getHost();
            // Only parse literal addresses here. DNS and reachability are checked by the server.
            if (!host.startsWith("[") && !host.matches("[0-9.]+"))
                return host.contains(".") && !host.toLowerCase(java.util.Locale.ROOT).endsWith(".localhost");
            InetAddress ip = InetAddress.getByName(host);
            return !ip.isAnyLocalAddress() && !ip.isLoopbackAddress() && !ip.isSiteLocalAddress()
                    && !ip.isLinkLocalAddress() && !ip.isMulticastAddress();
        } catch (IllegalArgumentException | UnknownHostException e) { return false; }
    }

    JsonObject source(Source old, String name, String url, String prefix, boolean enabled,
                      List<String> providers, String key, boolean clear, boolean test) {
        if (name.trim().isEmpty()) throw new IllegalArgumentException("请填写显示名称");
        if (old == null && sources.size() >= 8) throw new IllegalArgumentException("最多添加 8 个来源");
        if (old != null && old.local()) {
            if (!"http://127.0.0.1:3425".equals(url)) throw new IllegalArgumentException("内置来源地址固定");
        } else if (!publicGateway(url)) throw new IllegalArgumentException("请填写公网 HTTPS 网关地址");
        if (!prefix.isEmpty()) for (String part : prefix.split("/", -1)) {
            if (part.isEmpty() || part.equals(".") || part.equals("..") || part.matches(".*[?#\\\\\\s].*"))
                throw new IllegalArgumentException("请核对转发前缀");
        }
        if (providers.isEmpty() || !java.util.Arrays.asList("claude", "codex", "opencode-go").containsAll(providers))
            throw new IllegalArgumentException("请选择 Claude、Codex 或 OpenCode Go");
        if (clear && !key.isEmpty()) throw new IllegalArgumentException("请取消清除密钥后再输入新密钥");
        if (old != null && old.hasKey && !old.url.equals(url) && key.isEmpty() && !clear)
            throw new IllegalArgumentException("更改地址时请重新输入或清除密钥");
        JsonObject cmd = command(test ? "test" : "source");
        JsonObject row = new JsonObject();
        row.addProperty("id", old == null ? "" : old.id);
        row.addProperty("name", name);
        row.addProperty("url", url);
        row.addProperty("prefix", prefix);
        row.addProperty("enabled", enabled);
        row.add("providers", Quota.JSON.toJsonTree(providers));
        if (!key.isEmpty()) row.addProperty("key", key);
        if (clear) row.addProperty("clearKey", true);
        cmd.add("source", row);
        return cmd;
    }
}