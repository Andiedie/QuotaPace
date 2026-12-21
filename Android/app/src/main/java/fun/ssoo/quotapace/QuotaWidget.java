package fun.ssoo.quotapace;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.util.SizeF;
import android.util.TypedValue;
import android.view.View;
import android.widget.RemoteViews;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

public class QuotaWidget extends AppWidgetProvider {
    // Android's picker requires a distinct receiver for each initial grid size. Keep the
    // original component for 4×2 so upgrading does not orphan widgets on existing desktops.
    public static final class Size5x2 extends QuotaWidget {}
    public static final class Size3x2 extends QuotaWidget {}
    public static final class Size2x2 extends QuotaWidget {}
    public static final class Size1x1 extends QuotaWidget {}
    public static final class Size2x1 extends QuotaWidget {}
    public static final class Size3x1 extends QuotaWidget {}
    public static final class Size4x1 extends QuotaWidget {}
    public static final class Size5x1 extends QuotaWidget {}
    public static final class Size3x3 extends QuotaWidget {}
    public static final class Size4x3 extends QuotaWidget {}
    public static final class Size5x3 extends QuotaWidget {}
    public static final class Size4x4 extends QuotaWidget {}
    public static final class Size5x4 extends QuotaWidget {}

    static final class Preset {
        final Class<? extends QuotaWidget> type;
        final int label, width, height;

        Preset(Class<? extends QuotaWidget> type, int label, int width, int height) {
            this.type = type;
            this.label = label;
            this.width = width;
            this.height = height;
        }

        ComponentName component(Context c) { return new ComponentName(c, type); }
    }

    static final Preset[] PRESETS = {
        new Preset(QuotaWidget.class, R.string.size_4x2, 250, 110),
        new Preset(QuotaWidget.Size5x2.class, R.string.size_5x2, 320, 110),
        new Preset(QuotaWidget.Size3x2.class, R.string.size_3x2, 180, 110),
        new Preset(QuotaWidget.Size2x2.class, R.string.size_2x2, 110, 110),
        new Preset(QuotaWidget.Size1x1.class, R.string.size_1x1, 40, 40),
        new Preset(QuotaWidget.Size2x1.class, R.string.size_2x1, 110, 40),
        new Preset(QuotaWidget.Size3x1.class, R.string.size_3x1, 180, 40),
        new Preset(QuotaWidget.Size4x1.class, R.string.size_4x1, 250, 40),
        new Preset(QuotaWidget.Size5x1.class, R.string.size_5x1, 320, 40),
        new Preset(QuotaWidget.Size3x3.class, R.string.size_3x3, 180, 180),
        new Preset(QuotaWidget.Size4x3.class, R.string.size_4x3, 250, 180),
        new Preset(QuotaWidget.Size5x3.class, R.string.size_5x3, 320, 180),
        new Preset(QuotaWidget.Size4x4.class, R.string.size_4x4, 250, 250),
        new Preset(QuotaWidget.Size5x4.class, R.string.size_5x4, 320, 250)
    };

    static boolean owns(Context c, ComponentName component) {
        for (Preset p : PRESETS) if (p.component(c).equals(component)) return true;
        return false;
    }

    private static final String REFRESH = "fun.ssoo.quotapace.SYNC";
    private static final int FLAGS = PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;

    private static PendingIntent sync(Context c) {
        return PendingIntent.getBroadcast(c, 0, new Intent(c, QuotaWidget.class).setAction(REFRESH), FLAGS);
    }
    private static PendingIntent open(Context c, String id) {
        Intent i = new Intent(c, MainActivity.class).setAction("open." + id).putExtra("pool", id)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        return PendingIntent.getActivity(c, 0, i, FLAGS);
    }

    @Override public void onReceive(Context c, Intent intent) {
        String action = intent.getAction();
        if (REFRESH.equals(action)) {
            updateAll(c);
            SyncJob.start(c);
        } else if (Intent.ACTION_TIME_CHANGED.equals(action) || Intent.ACTION_TIMEZONE_CHANGED.equals(action)) {
            local(c);
        } else super.onReceive(c, intent);
    }

    @Override public void onUpdate(Context c, AppWidgetManager manager, int[] ids) {
        local(c);
        SyncJob.start(c);
    }

    private void local(Context c) {
        PendingResult result = goAsync();
        Sync.load(c, () -> {
            try { updateAll(c); } finally { if (result != null) result.finish(); }
        });
    }

    @Override public void onAppWidgetOptionsChanged(Context c, AppWidgetManager m, int id, Bundle options) {
        local(c);
    }

    @Override public void onDeleted(Context c, int[] ids) {
        for (int id : ids) Prefs.prefs(c).edit().remove("fixed" + id).remove("providers" + id).remove("left" + id).apply();
    }

    @Override public void onDisabled(Context c) {
        AppWidgetManager manager = AppWidgetManager.getInstance(c);
        for (Preset p : PRESETS) if (manager.getAppWidgetIds(p.component(c)).length != 0) return;
        c.getSystemService(AlarmManager.class).cancel(sync(c));
    }

    static void updateAll(Context c) {
        AppWidgetManager m = AppWidgetManager.getInstance(c);
        Store s = Sync.state;
        if (s == null) return;
        boolean active = false;
        for (Preset p : PRESETS) {
            for (int id : m.getAppWidgetIds(p.component(c))) {
                active = true;
                m.updateAppWidget(id, views(c, s, id, m.getAppWidgetOptions(id), p));
            }
        }
        if (!active) return;
        AlarmManager alarms = c.getSystemService(AlarmManager.class);
        alarms.cancel(sync(c));
        if (s.session != null) {
            long now = System.currentTimeMillis();
            long next = WidgetPlan.next(s.summary, now);
            if (next < now + 1800000L) alarms.set(AlarmManager.RTC, next, sync(c));
        }
    }

    private static RemoteViews views(Context c, Store s, int id, Bundle b, Preset preset) {
        if (Build.VERSION.SDK_INT >= 31) {
            List<SizeF> sizes = b.getParcelableArrayList(AppWidgetManager.OPTION_APPWIDGET_SIZES);
            if (sizes != null && !sizes.isEmpty() && sizes.size() <= 16) {
                Map<SizeF, RemoteViews> layouts = new HashMap<>();
                for (SizeF size : sizes) layouts.put(size, render(c, s, id, (int)size.getWidth(), (int)size.getHeight()));
                return new RemoteViews(layouts);
            }
        }
        int w = b.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, preset.width);
        int h = b.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, preset.height);
        return new RemoteViews(render(c, s, id, b.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, w), h),
                render(c, s, id, w, b.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, h)));
    }

    private static void placeholder(Context c, RemoteViews root, Store s, int widget, boolean empty) {
        String hint = s.session == null ? "连接服务器" : !empty ? "重新选择" :
                !s.permits("summary") || s.denied.contains("summary") ? "未授权" : s.offline ? "离线 · 重试" : "暂时无数据";
        root.setViewVisibility(R.id.empty, View.VISIBLE);
        root.setTextViewText(R.id.empty, hint);
        if (!empty) {
            Intent config = new Intent(c, WidgetSettings.class).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widget);
            root.setOnClickPendingIntent(R.id.widget, PendingIntent.getActivity(c, widget, config, FLAGS));
        }
    }

    private static int logo(Quota.Pool p) {
        return switch (p.id) {
            case "claude" -> R.drawable.widget_claude;
            case "codex" -> R.drawable.widget_codex;
            case "opencode-go" -> R.drawable.widget_opencode;
            default -> R.drawable.widget_gemini;
        };
    }

    private static List<Quota.Pool> pools(Store s, List<String> custom) {
        List<Quota.Pool> selected = new java.util.ArrayList<>();
        if (s.summary == null) return selected;
        if (custom.isEmpty()) return s.summary.pools;
        for (Quota.Pool p : s.summary.pools) if (custom.contains(p.id)) selected.add(p);
        return selected;
    }

    private static RemoteViews strip(Context c, Store s, int widget, int width, int height,
                                     List<Quota.Pool> selected, boolean single, boolean left) {
        RemoteViews root = new RemoteViews(c.getPackageName(), R.layout.strip);
        root.setOnClickPendingIntent(R.id.widget, open(c, ""));
        root.removeAllViews(R.id.rows);
        int count = selected.size();
        int cell = width / count;
        String mode = Prefs.mode(left);
        for (int i = 0; i < count; i++) {
            Quota.Pool p = selected.get(i);
            RemoteViews row = new RemoteViews(c.getPackageName(), R.layout.tile);
            row.setTextViewCompoundDrawables(R.id.name, logo(p), 0, 0, 0);
            boolean tiny = cell < 70;
            row.setTextViewText(R.id.name, tiny ? mode : p.label + (s.offline ? " !" : ""));
            row.setTextViewText(R.id.mode, mode);
            row.setViewVisibility(R.id.mode, tiny ? View.GONE : View.VISIBLE);
            row.setTextViewText(R.id.amount, p.amount(left));
            row.setTextViewText(R.id.pace, Quota.pace(p.paceUsedPp, left));
            row.setTextColor(R.id.pace, Track.paceColor(p.paceUsedPp));
            row.setViewVisibility(R.id.pace, cell >= 134 ? View.VISIBLE : View.GONE);
            row.setTextViewTextSize(R.id.name, TypedValue.COMPLEX_UNIT_DIP, tiny ? 9 : 11);
            row.setTextViewTextSize(R.id.mode, TypedValue.COMPLEX_UNIT_DIP, 10);
            row.setTextViewTextSize(R.id.amount, TypedValue.COMPLEX_UNIT_DIP, tiny ? 11 : height < 50 || cell < 90 ? 14 : 17);
            row.setTextViewTextSize(R.id.pace, TypedValue.COMPLEX_UNIT_DIP, 12);
            row.setContentDescription(R.id.row, p.label + "，" + mode + p.amount(left) + "，" +
                    (s.offline ? "离线" : p.widgetState(System.currentTimeMillis())));
            row.setOnClickPendingIntent(R.id.row, open(c, p.id));
            root.addView(R.id.rows, row);
        }
        return root;
    }

    static RemoteViews render(Context c, Store s, int widget, int width, int height) {
        List<String> custom = Prefs.widgetProviders(c, widget);
        boolean left = Prefs.left(c, widget);
        float scale = c.getResources().getConfiguration().fontScale;
        boolean large = WidgetPlan.large(height, scale);
        boolean empty = s.summary == null || s.summary.pools.isEmpty();
        List<Quota.Pool> selected = empty ? List.of() : pools(s, custom);
        boolean missing = empty || (!custom.isEmpty() && selected.isEmpty());
        if (WidgetPlan.strip(width, height)) {
            if (missing) {
                RemoteViews stripRoot = new RemoteViews(c.getPackageName(), R.layout.strip);
                stripRoot.setOnClickPendingIntent(R.id.widget, open(c, ""));
                stripRoot.removeAllViews(R.id.rows);
                placeholder(c, stripRoot, s, widget, empty);
                return stripRoot;
            }
            int count = Math.min(WidgetPlan.rows(width, height, scale, custom), selected.size());
            return strip(c, s, widget, width, height, selected.subList(0, count), count == 1, left);
        }
        RemoteViews root = new RemoteViews(c.getPackageName(), R.layout.widget);
        if (missing) {
            root.setViewVisibility(R.id.refresh, View.GONE);
            placeholder(c, root, s, widget, empty);
            return root;
        }
        int count = Math.min(WidgetPlan.rows(width, height, scale, custom), selected.size());
        boolean single = count == 1;
        boolean dense = width < 225 * Math.max(1, scale) || height < 125 * Math.max(1, scale);
        boolean compact = single ? width < 139 * Math.max(1, scale) : width < 220;
        int side = Math.round((compact ? 5 : 12) * c.getResources().getDisplayMetrics().density);
        int vertical = Math.round(5 * c.getResources().getDisplayMetrics().density);
        root.setViewPadding(R.id.widget, side, vertical, side, vertical);
        root.setTextViewTextSize(R.id.brandName, TypedValue.COMPLEX_UNIT_SP, compact ? 10 : 12);
        root.setViewVisibility(R.id.title, single ? View.GONE : View.VISIBLE);
        if (dense) {
            root.setTextViewTextSize(R.id.refresh, TypedValue.COMPLEX_UNIT_DIP, 18);
            root.setTextViewTextSize(R.id.brandName, TypedValue.COMPLEX_UNIT_DIP, single ? 10 : 11);
            root.setTextViewTextSize(R.id.title, TypedValue.COMPLEX_UNIT_DIP, 11);
        }
        root.setTextViewText(R.id.oldest, "");
        root.setViewVisibility(R.id.empty, View.GONE);
        root.removeAllViews(R.id.rows);
        root.setOnClickPendingIntent(R.id.widget, open(c, ""));
        root.setViewVisibility(R.id.refresh, s.session == null ? View.GONE : View.VISIBLE);
        root.setOnClickPendingIntent(R.id.refresh, sync(c));
        Quota.Pool target = selected.get(0);
        String mode = Prefs.mode(left);
        boolean inlineMode = single || width >= 270;
        if (single) root.setOnClickPendingIntent(R.id.widget, open(c, target.id));
        else {
            String title = s.offline ? "离线" : "周额度";
            root.setTextViewText(R.id.title, inlineMode ? title : dense ? (s.offline ? "离线 " : "") + mode : title + " · " + mode);
            if (width >= 275 * Math.max(1, scale) && s.summary.oldest() != null)
                root.setTextViewText(R.id.oldest, "最早 " + Quota.when(s.summary.oldest()));
        }
        long now = System.currentTimeMillis();
        for (int i = 0; i < count; i++) {
            Quota.Pool p = selected.get(i);
            RemoteViews row = new RemoteViews(c.getPackageName(), single ? R.layout.single : R.layout.row);
            String state = p.widgetState(now);
            row.setTextViewCompoundDrawables(R.id.name, logo(p), 0, 0, 0);
            String name = p.label;
            if (single && s.offline) name += " 离线";
            else if (single && width >= 180 * scale) name += " 周额度";
            if (!large && !single && !state.isEmpty() && !state.equals("估算")) name = p.label + " !";
            row.setTextViewText(R.id.name, name);
            if (inlineMode) row.setTextViewText(R.id.mode, mode);
            else row.setViewVisibility(R.id.mode, View.GONE);
            row.setTextViewText(R.id.amount, p.amount(left));
            row.setTextViewText(R.id.pace, Quota.pace(p.paceUsedPp, left));
            row.setTextColor(R.id.pace, Track.paceColor(p.paceUsedPp));
            row.setImageViewBitmap(R.id.track, Track.bitmap(p));
            if (single && (height < 142 * scale || compact)) {
                row.setTextViewTextSize(R.id.amount, TypedValue.COMPLEX_UNIT_SP, 17);
                row.setTextViewTextSize(R.id.pace, TypedValue.COMPLEX_UNIT_SP, 12);
            }
            if (dense) {
                row.setTextViewTextSize(R.id.name, TypedValue.COMPLEX_UNIT_DIP, 11);
                row.setTextViewTextSize(R.id.mode, TypedValue.COMPLEX_UNIT_DIP, 10);
                row.setTextViewTextSize(R.id.pace, TypedValue.COMPLEX_UNIT_DIP, 11);
                row.setTextViewTextSize(R.id.amount, TypedValue.COMPLEX_UNIT_DIP, single ? 17 : 14);
                row.setTextViewTextSize(R.id.info, TypedValue.COMPLEX_UNIT_DIP, 10);
            }
            String read = Quota.time(p.observedAt) > 0 ? (p.retained() ? "沿用 " : "读数 ") + p.observation() : "";
            boolean showReset = large || (single && height >= 130 * (dense ? 1 : Math.max(1, scale)));
            String info = read;
            if (!state.isEmpty() && !(showReset && state.equals("重置待读")))
                info += (info.isEmpty() ? "" : " · ") + state;
            if (showReset && Quota.time(p.nextResetAt) > 0) info += (info.isEmpty() ? "" : "\n") + p.reset(left, now);
            if (large || (single && height >= 105)) row.setTextViewText(R.id.info, info);
            else if (!single && height >= 175 * Math.max(1, scale)) row.setTextViewText(R.id.info, p.reset(left, now));
            else row.setViewVisibility(R.id.info, View.GONE);
            row.setContentDescription(R.id.row, p.label + "，" + mode + p.amount(left) + "，" +
                    Quota.explain(p.paceUsedPp) + "，" + info);
            row.setOnClickPendingIntent(R.id.row, open(c, p.id));
            root.addView(R.id.rows, row);
        }
        return root;
    }
}