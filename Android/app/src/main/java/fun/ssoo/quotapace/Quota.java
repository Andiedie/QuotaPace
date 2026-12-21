package fun.ssoo.quotapace;

import com.google.gson.Gson;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

final class Quota {
    static final Gson JSON = new Gson();
    static final String[] IDS = {"claude", "codex", "gemini", "opencode-go"};

    static String label(String id) {
        if ("claude".equals(id)) return "Claude";
        if ("codex".equals(id)) return "Codex";
        if ("gemini".equals(id)) return "Gemini";
        if ("opencode-go".equals(id)) return "OpenCode Go";
        throw new IllegalArgumentException("未知供应商");
    }

    static long time(String iso) {
        if (iso == null) return 0;
        try { return Instant.parse(iso).toEpochMilli(); }
        catch (RuntimeException e) { return 0; }
    }

    static String when(String iso) { return when(time(iso)); }
    static String when(long ms) {
        if (ms <= 0) return "—";
        return when(ms, System.currentTimeMillis());
    }
    static String when(long ms, long now) {
        if (ms > now) return date(ms, now);
        long minutes = (now - ms) / 60_000L;
        if (minutes == 0) return "刚刚";
        if (minutes < 60) return minutes + " 分钟前";
        if (minutes < 1440) return minutes / 60 + " 小时前";
        return minutes / 1440 + " 天前";
    }

    static String date(long ms, long now) {
        ZoneId zone = ZoneId.systemDefault();
        ZonedDateTime local = Instant.ofEpochMilli(ms).atZone(zone);
        ZonedDateTime today = Instant.ofEpochMilli(now).atZone(zone);
        long days = local.toLocalDate().toEpochDay() - today.toLocalDate().toEpochDay();
        String day = days == 0 ? "今天" : days == 1 ? "明天" : days == 2 ? "后天" :
                days > 2 && days <= 7 ? days + " 天后" : local.format(DateTimeFormatter.ofPattern(
                        today.getYear() == local.getYear() ? "M/d" : "yyyy/M/d", Locale.CHINA));
        return day + " " + local.format(DateTimeFormatter.ofPattern("H:mm", Locale.CHINA));
    }

    static final class Summary {
        int schemaVersion;
        String revision, generatedAt;
        List<Pool> pools;

        Pool pool(String id) {
            for (Pool p : pools) if (p.id.equals(id)) return p;
            return null;
        }

        String oldest() {
            String min = null;
            for (Pool p : pools) if (time(p.observedAt) > 0 && (min == null || time(p.observedAt) < time(min)))
                min = p.observedAt;
            return min;
        }
    }

    static final class Issue {
        String code, message, window;
        boolean actionRequired;
        List<String> affects;

        static Issue first(List<Issue> issues, String period) {
            if (issues != null) for (Issue issue : issues) {
                if (issue == null || !friendly(issue.message)) continue;
                if (issue.window == null || issue.window.equals(period)) return issue;
            }
            return null;
        }

        static boolean friendly(String text) {
            return text != null && !text.trim().isEmpty() && !text.contains("@") && !text.contains("://")
                    && !text.contains("\n") && !text.contains("上次读数已过期或同步失败");
        }

        boolean retained() {
            return "refresh_failed".equals(code) || "source_unavailable".equals(code)
                    || "login_required".equals(code);
        }

        static String retained(String text, String observedAt, long now) {
            long observed = time(observedAt);
            String dated = observed == 0 ? "缓存读数，更新时间未知" : when(observed, now) + "的读数";
            if (text.contains("显示上次读数")) return text.replace("显示上次读数", "沿用" + dated);
            if (text.contains("上次读数")) return text.replace("上次读数", dated);
            return text + " · 沿用" + dated;
        }
    }

    static class Pool {
        String id, label, period, status, reason, observedAt, checkedAt, nextResetAt;
        Double usedPct, expectedUsedPct, paceUsedPp, recoveryPp;

        boolean estimated;
        List<Issue> issues;

        Issue primary() { return Issue.first(issues, period == null ? "7d" : period); }

        boolean retained() {
            Issue first = primary();
            return usedPct != null && (first != null ? first.retained() : "auth".equals(status)
                    || Issue.friendly(reason) && reason.contains("刷新失败"));
        }

        String observation() {
            return when(observedAt);
        }

        String reset(boolean left, long now) {
            long at = time(nextResetAt);
            if (at == 0) return "";
            if (at <= now) return "重置待读";
            String reset = date(at, now) + " 重置";
            return recoveryPp == null ? reset : reset + " " + recovery(recoveryPp, left);
        }

        String amount(boolean left) {
            return (usedPct != null && (estimated || "estimated".equals(status)) ? "≈" : "") + percent(usedPct, left);
        }

        // The launcher has room for a short status only. Never forward server prose to it.
        String widgetState(long now) {
            Issue issue = primary();
            if ("auth".equals(status) || issue != null && "login_required".equals(issue.code)) return "登录失效";
            if (retained()) return "刷新失败";
            if (issue != null && "unknown_read_time".equals(issue.code)) return "缓存";
            if (usedPct == null || "missing".equals(status)) return "暂无读数";
            if (time(nextResetAt) > 0 && time(nextResetAt) <= now) return "重置待读";
            if (estimated || "estimated".equals(status)) return "估算";
            if (issue != null && "missing_reset_time".equals(issue.code)) return "缺少重置时间";
            return issue != null || issues == null && "partial".equals(status) ? "部分缺失" : "";
        }

        String state(long now) {
            Issue first = primary();
            // An empty array is an explicit result. Only older responses need the reason fallback.
            String message = first != null ? first.message : issues == null && Issue.friendly(reason) ? reason : "";
            if (message.isEmpty() && "auth".equals(status)) message = "登录失效";
            if (!message.isEmpty()) return retained() ? Issue.retained(message, observedAt, now) : message;
            return widgetState(now);
        }
    }

    static String emptyCalendar(List<? extends Pool> pools) {
        boolean missing = pools == null || pools.isEmpty();
        boolean consumed = false;
        if (pools != null) for (Pool p : pools) {
            if (p == null || p.usedPct == null || !Double.isFinite(p.usedPct) || p.retained()
                    || p.estimated || "estimated".equals(p.status) || "missing".equals(p.status)
                    || "partial".equals(p.status) && p.issues == null) {
                missing = true;
                continue;
            }
            if (p.issues != null) for (Issue issue : p.issues) {
                if (issue != null && issue.affects != null && (issue.affects.contains("reset_forecast")
                        || issue.affects.contains("freshness"))) missing = true;
            }
            if (p.usedPct > 0) {
                consumed = true;
                if (time(p.nextResetAt) == 0) missing = true;
            }
        }
        if (missing) return "缺少有效用量或重置时间，暂时无法预测";
        return consumed ? "未来七天暂无重置" : "本期暂无消耗，没有需要恢复的额度";
    }

    static Summary summary(String body) {
        Summary s = JSON.fromJson(body, Summary.class);
        if (s == null || s.schemaVersion != 1 || s.pools == null || time(s.generatedAt) == 0 || s.revision == null)
            throw new IllegalArgumentException("汇总格式不兼容");
        Set<String> ids = new HashSet<>();
        for (Pool pool : s.pools) {
            if (pool == null || !ids.add(pool.id) || !"7d".equals(pool.period))
                throw new IllegalArgumentException("无效额度池");
            pool.label = label(pool.id);
            // Only safe weekly notices can enter the encrypted summary or a widget.
            if (!Issue.friendly(pool.reason)) pool.reason = null;
            if (pool.issues != null) pool.issues.removeIf(issue -> issue == null || !Issue.friendly(issue.message)
                    || issue.window != null && !pool.period.equals(issue.window)
                    || issue.code != null && !issue.code.matches("[a-zA-Z0-9_-]+")
                    || issue.affects != null && issue.affects.stream().anyMatch(a -> a == null || !a.matches("[a-zA-Z0-9_-]+")));
        }
        return s;
    }

    static String recovery(Double points, boolean left) {
        if (points == null || !Double.isFinite(points)) return "—";
        int n = rounded(left ? points : -points);
        return (n < 0 ? "-" : "+") + Math.abs(n) + "%";
    }
    static String percent(Double x, boolean left) {
        return x == null || !Double.isFinite(x) ? "—" : Math.round(left ? 100-x : x) + "%";
    }
    static int rounded(double x) { return (int)(Math.signum(x)*Math.round(Math.abs(x))); }
    static String pace(Double x, boolean left) {
        if (x == null || !Double.isFinite(x)) return "—";
        int n = rounded(left ? -x : x);
        return (n < 0 ? "−" : "+") + Math.abs(n) + "%";
    }
    static String explain(Double x) {
        if (x == null) return "暂无配速";
        int n = rounded(x);
        return n == 0 ? "接近匀速" : "比匀速"+(n > 0 ? "快 " : "慢 ")+Math.abs(n)+" 个百分点";
    }
}
