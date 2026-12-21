package fun.ssoo.quotapace;

import java.io.IOException;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** One service per installation. Only the session, summary and forecast persist, encrypted. */
final class Store {
    Api.Session session;
    Quota.Summary summary;
    Forecast forecast;
    long received, forecastTime;
    boolean offline;
    Set<String> denied = new HashSet<>();
    private transient Map<String, Detail> details = new HashMap<>();
    transient String message;
    transient Set<String> failed = new HashSet<>();

    static final class Forecast { List<Event> events; }
    static final class Event {
        String id, at;
        Double recoveryPp;
    }
    // Embedded forecasts belong only to this in-memory detail, never the cached calendar.
    static final class Fable extends Quota.Pool {
        List<Event> events;

        List<Event> forecast() {
            if (events != null) return events;
            if (Quota.time(nextResetAt) == 0) return java.util.Collections.emptyList();
            Event next = new Event();
            next.at = nextResetAt;
            next.recoveryPp = recoveryPp;
            return java.util.Collections.singletonList(next);
        }
    }
    static final class Detail {
        String id, label, observedAt, status, reason;
        List<Quota.Issue> issues;
        List<Account> accounts;
        Wallet wallet;
        Double usableFablePct;
        Fable fable;
        transient long received;
        String notice(long now) {
            Quota.Issue issue = Quota.Issue.first(issues, "7d");
            String message = issue != null ? issue.message : issues == null && Quota.Issue.friendly(reason) ? reason : "";
            if (message.isEmpty() && "auth".equals(status)) message = "来源登录失效，请在采集端重新登录";
            boolean retained = issue != null ? issue.retained() : "auth".equals(status);
            return retained && accounts != null && !accounts.isEmpty()
                    ? Quota.Issue.retained(message, observedAt, now) : message;
        }

        String totalRateLabel() {
            if (accounts == null || accounts.isEmpty()) return "";
            double total = 0;
            for (Account a : accounts) {
                Window w = a.week();
                if (w == null || w.weight == null || !Double.isFinite(w.weight) || w.weight <= 0) return "";
                total += w.weight;
            }
            if (total <= 0) return "";
            return java.math.BigDecimal.valueOf(Math.round(total * 100)).movePointLeft(2)
                    .stripTrailingZeros().toPlainString() + "×";
        }
    }
    static final class Account {
        String label, remark, email, plan, observedAt, accountKey;
        boolean failed, cached;
        List<Quota.Issue> issues;
        Wallet wallet;
        transient int index; // Position within the provider for anonymous labels.
        List<Window> windows;
        String notice(long now) {
            Quota.Issue issue = Quota.Issue.first(issues, null);
            String message = issue == null ? "" : issue.message;
            if (failed || issue != null && issue.retained()) {
                boolean hasReading = windows.stream().anyMatch(w -> w.usedPct != null || w.rawUsedPct != null);
                if (!hasReading) return "刷新失败，暂未获取用量，请稍后再试";
                if (message.isEmpty()) message = "刷新失败，显示上次读数";
                return Quota.Issue.retained(message, observedAt, now);
            }
            if (cached && message.isEmpty()) return Quota.time(observedAt) > 0
                    ? "缓存 · " + Quota.when(Quota.time(observedAt), now) + "的读数" : "显示缓存数据，实际更新时间未知";
            return message;
        }

        Window week() {
            for (Window w : windows) if ("7d".equals(w.period)) return w;
            return null;
        }
    }
    static final class Window {
        String period, resetAt, status;
        List<Quota.Issue> issues;
        Double usedPct, rawUsedPct, capPct, expectedUsedPct, weight;
        Double effectiveUsedPct, effectiveRemainingPct, effectiveExpectedUsedPct, effectivePaceUsedPp;
        boolean effective() {
            return "fable/7d".equals(period) && effectiveUsedPct != null && Double.isFinite(effectiveUsedPct);
        }
        Double rawExpected() {
            if (capPct == null || expectedUsedPct == null || rawUsedPct == null || Quota.time(resetAt) == 0) return null;
            return Math.min(100, capPct) * Math.min(100, Math.max(0, expectedUsedPct)) / 100;
        }
        Double displayExpected() {
            if (effective()) {
                if (effectiveExpectedUsedPct == null || !Double.isFinite(effectiveExpectedUsedPct)
                        || Quota.time(resetAt) == 0) return null;
                return Math.min(100, Math.max(0, effectiveExpectedUsedPct));
            }
            return rawExpected();
        }
        Double displayCap() { return effective() ? null : capPct; }
        Double displayUsed() {
            Double value = effective() ? effectiveUsedPct
                    : rawUsedPct != null && Double.isFinite(rawUsedPct) ? rawUsedPct : usedPct;
            if (value == null || !Double.isFinite(value)) return null;
            return Math.min(100, Math.max(0, value));
        }
        Double displayPace() {
            if (effective()) {
                if (effectivePaceUsedPp != null && Double.isFinite(effectivePaceUsedPp)) return effectivePaceUsedPp;
                Double used = displayUsed(), expected = displayExpected();
                return used == null || expected == null ? null : used - expected;
            }
            Double used = displayUsed(), expected = displayExpected();
            return used == null || expected == null ? null : used - expected;
        }
        boolean estimated;
        boolean isEstimate() { return estimated || "estimated".equals(status); }

        String notice(Account account) {
            Quota.Issue issue = Quota.Issue.first(issues, period);
            if (issue != null) return issue.message;
            if (isEstimate()) return "重置后还没有新读数，暂按满额估算";
            if (usedPct == null || "missing".equals(status)) return "暂未获取用量，请稍后再看";
            if (Quota.time(resetAt) > 0) return "";
            if (rawUsedPct != null && rawUsedPct == 0 && usedPct == 0) {
                // Older services omit status. Never infer inactivity from a cached or failed zero.
                boolean valid = !account.failed && !account.cached && (status == null || "unused".equals(status));
                return valid ? "尚未使用" : "";
            }
            return "未返回重置时间，暂时无法计算配速";
        }

        String name() {
            if (period == null) return "7 天";
            return switch (period) {
                case "5h" -> "5 小时";
                case "fable/7d" -> "Fable 周";
                case "month" -> "月额度";
                default -> "7 天";
            };
        }
    }

    private static String cleanRemark(String value, String identity) {
        if (value == null) return null;
        String text = value.replaceAll("[\\p{Cntrl}]", " ").trim().replaceAll("\\s+", " ");
        if (text.isEmpty()) return null;
        if (text.length() > 120) text = text.substring(0, 120).trim();
        if (identity != null && !identity.isEmpty()) {
            String folded = text.toLowerCase(java.util.Locale.ROOT);
            String label = identity.toLowerCase(java.util.Locale.ROOT);
            int at = label.indexOf('@');
            if (folded.equals(label) || at > 0 && folded.equals(label.substring(0, at))) return null;
        }
        return text.isEmpty() ? null : text;
    }
    private static String cleanRemark(String value) { return cleanRemark(value, null); }

    Detail detail(String id, long now) {
        Detail d = details.get(id);
        if (d == null || session == null || now - d.received >= 86_400_000L) return null;
        // A failed fetch can retain a snapshot obtained with broader permissions.
        if (d.accounts != null && !session.has("detail")) return null;
        if ("codex".equals(id) && !session.has("wallet") && (d.wallet != null
                || d.accounts != null && d.accounts.stream().anyMatch(a -> a.wallet != null))) return null;
        return d;
    }

    Store copy() {
        Store next = new Store();
        next.session = session;
        next.summary = summary;
        next.received = received;
        next.forecast = forecast;
        next.forecastTime = forecastTime;
        next.offline = offline;
        next.details.putAll(details);
        next.denied.addAll(denied);
        next.failed.addAll(failed);
        next.message = message;
        return next;
    }

    boolean permits(String path) {
        if (session == null) return false;
        return path.startsWith("pools/") ? session.has("detail") || session.has("wallet") : session.has("summary");
    }

    void refresh(Api api, String path, long now) {
        if (!permits(path)) return;
        try {
            String text = api.get(session, path);
            if (path.equals("summary")) {
                Quota.Summary fresh = Quota.summary(text);
                details.keySet().removeIf(id -> fresh.pool(id) == null);
                summary = fresh;
                received = now;
                offline = false;
            } else if (path.equals("forecast")) {
                Forecast f = Quota.JSON.fromJson(text, Forecast.class);
                for (Event e : f.events) {
                    Quota.label(e.id);
                    if (Quota.time(e.at) == 0) throw new IllegalArgumentException();
                }
                f.events.sort(Comparator.comparingLong(e -> Quota.time(e.at)));
                forecast = f;
                forecastTime = now;
            } else {
                Detail d = Quota.JSON.fromJson(text, Detail.class);
                if (!path.equals("pools/" + d.id)) throw new IllegalArgumentException();
                if (d.fable != null) {
                    d.fable.period = "fable/7d";
                    if (d.fable.observedAt == null) d.fable.observedAt = d.observedAt;
                    if (d.fable.events != null) {
                        d.fable.events.removeIf(e -> e == null || Quota.time(e.at) == 0);
                        d.fable.events.sort(Comparator.comparingLong(e -> Quota.time(e.at)));
                    }
                }
                boolean wallets = "codex".equals(d.id) && session.has("wallet");
                if (!wallets) d.wallet = null;
                else if (d.wallet != null) d.wallet.acceptLegacyTotal();
                if (!session.has("detail")) d.accounts = null;
                int index = 0;
                if (d.accounts != null) for (Account a : d.accounts) {
                    a.index = index++;
                    if (!wallets) a.wallet = null;
                    if (a.windows == null || a.windows.contains(null)) throw new IllegalArgumentException();
                    if (a.email != null && !a.email.trim().isEmpty()) a.label = a.email.trim();
                    a.label = a.label == null ? "" : a.label.trim();
                    a.remark = cleanRemark(a.remark, a.label);
                    if (a.label.isEmpty()) a.label = "账号";
                }
                d.received = now;
                details.put(d.id, d);
            }
            denied.remove(path);
            failed.remove(path);
            message = null;
        } catch (Api.Http ex) {
            if (ex.status == 401) {
                session = null;
                summary = null;
                forecast = null;
                details.clear();
                received = forecastTime = 0;
                offline = false;
                denied.clear();
                failed.clear();
                message = "设备授权已失效，请重新连接";
            } else if (ex.status == 403) {
                denied.add(path);
                failed.remove(path);
                if (path.equals("summary")) {
                    summary = null;
                    received = 0;
                    offline = false;
                } else if (path.equals("forecast")) {
                    forecast = null;
                    forecastTime = 0;
                } else {
                    details.remove(path.substring(6));
                }
            } else failure(path);
        } catch (IOException | RuntimeException ex) {
            failure(path);
        }
    }

    private void failure(String path) {
        failed.add(path);
        if (path.equals("summary")) offline = true;
    }
}
