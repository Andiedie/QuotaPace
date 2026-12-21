package fun.ssoo.quotapace;

final class WidgetPlan {
    static boolean strip(int width, int height) {
        return width < 100 || height < 96;
    }

    static int capacity(int width, int height, float scale) {
        float factor = Math.max(1, scale);
        if (strip(width, height)) return width >= 222 ? 3 : 1;
        return width >= Math.max(176, 156 * factor) ? 3 : 1;
    }

    static int rows(int width, int height, float scale, java.util.List<String> selected) {
        int capacity = capacity(width, height, scale);
        return selected.isEmpty() ? capacity : Math.min(capacity, selected.size());
    }

    // Preserve the single-provider compatibility form used by older callers and checks.
    static int rows(int width, int height, float scale, String fixed) {
        return rows(width, height, scale,
                fixed == null || fixed.isEmpty() ? java.util.List.of() : java.util.List.of(fixed));
    }

    static boolean large(int height, float scale) { return height >= 245 * Math.max(1, scale); }

    static long next(Quota.Summary summary, long now) {
        long next = now + 30 * 60_000L;
        if (summary != null) for (Quota.Pool p : summary.pools) {
            long reset = Quota.time(p.nextResetAt);
            if (reset > now) next = Math.min(next, reset);
        }
        return next;
    }
}