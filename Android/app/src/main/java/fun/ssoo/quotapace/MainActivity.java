package fun.ssoo.quotapace;

import android.appwidget.AppWidgetManager;
import android.app.AlertDialog;
import android.content.Intent;
import android.graphics.Typeface;
import android.os.Bundle;
import android.text.SpannableString;
import android.text.Spanned;
import android.text.style.ForegroundColorSpan;
import android.text.style.StyleSpan;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.view.View;
import android.view.Gravity;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageButton;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Set;

public final class MainActivity extends Screen {
    private static final String[] TABS = {"概览", "重置", "设置"};
    private static final long DAY = 86_400_000L;
    private static final long SYNC_INTERVAL = 10 * 60_000L;
    private static final int SETTINGS = 2;
    private int tab, restoreY, returnTab, returnY;
    private String pool = "";
    private ImageButton up, sync;
    private Api.Session displayedSession;
    private final int[] offsets = new int[2];
    private android.animation.ObjectAnimator spin;
    private final Runnable startSpin = () -> {
        if (sync == null || sync.isEnabled() || !sync.isAttachedToWindow()) return;
        sync.setImageDrawable(icon(R.drawable.ic_sync, BLUE));
        if (!android.animation.ValueAnimator.areAnimatorsEnabled()) return;
        spin = android.animation.ObjectAnimator.ofFloat(sync, View.ROTATION, 0f, 360f);
        spin.setInterpolator(new android.view.animation.LinearInterpolator());
        spin.setDuration(950);
        spin.setRepeatCount(android.animation.ValueAnimator.INFINITE);
        spin.start();
    };
    private int listY;
    private boolean left, needsDetails;
    private long lastSync;
    private int section;
    SettingsPanel panel;
    private AccountDisplay accountDisplay;
    private Set<String> expanded;
    private final Handler clock = new Handler(Looper.getMainLooper());
    private final Runnable redraw = () -> render(true);
    private final Runnable tick = new Runnable() {
        @Override public void run() {
            if (Sync.state != null && Sync.state.session != null && tab != SETTINGS) {
                if (android.os.SystemClock.elapsedRealtime() - lastSync >= SYNC_INTERVAL) refresh();
                else render(true);
            }
            clock.postDelayed(this, 60_000);
        }
    };
    private EditText address, tokenField;
    private TextView connectionStatus;
    private Button submit;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        accountDisplay = getLastNonConfigurationInstance() instanceof AccountDisplay retained
                ? retained : new AccountDisplay();
        expanded = accountDisplay.expanded;
        LinearLayout header = findViewById(R.id.header);
        up = new ImageButton(this);
        feedback(up, 0, 24);
        up.setImageDrawable(icon(R.drawable.ic_back, TEXT));
        up.setScaleType(ImageButton.ScaleType.CENTER);
        up.setVisibility(View.GONE);
        up.setOnClickListener(v -> back());
        header.addView(up, 0, new LinearLayout.LayoutParams(dp(48), dp(48)));
        if (b == null) pool = route(getIntent());
        else {
            tab = b.getInt("tab");
            offsets[0] = b.getInt("overviewY");
            offsets[1] = b.getInt("resetY");
            returnTab = b.getInt("returnTab");
            returnY = b.getInt("returnY");
            listY = b.getInt("listY");
            section = b.getInt("section");
            pool = b.getString("pool", "");
            restoreY = b.getInt("y");
            expanded.addAll(b.getStringArrayList("expanded"));
        }
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(0, this::back);
        }
    }

    // Rotation keeps this session's choice. A new launch starts visible, even after process death.
    @Override public Object onRetainNonConfigurationInstance() { return accountDisplay; }

    @Override protected void onSaveInstanceState(Bundle b) {
        super.onSaveInstanceState(b);
        b.putInt("tab", tab);
        b.putInt("overviewY", offsets[0]);
        b.putInt("resetY", offsets[1]);
        b.putInt("returnTab", returnTab);
        b.putInt("returnY", returnY);
        b.putInt("listY", listY);
        b.putInt("section", panel == null ? section : panel.section);
        b.putString("pool", pool);
        b.putInt("y", scrollPosition());
        // Stable account keys must never enter the system's saved activity state.
        var publicRows = new ArrayList<>(expanded);
        publicRows.removeIf(key -> key.startsWith("key:"));
        b.putStringArrayList("expanded", publicRows);
    }

    private String route(Intent i) {
        String id = i.getStringExtra("pool");
        return Arrays.asList(Quota.IDS).contains(id) ? id : "";
    }
    @Override protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        setIntent(i);
        go(0, route(i));
        listY = 0;
    }
    @Override protected void onResume() {
        super.onResume();
        Sync.listener = redraw;
        refresh();
        clock.postDelayed(tick, 60_000);
    }
    @Override protected void onPause() {
        clock.removeCallbacks(tick);
        stopSpin();
        if (Sync.listener == redraw) Sync.listener = null;
        super.onPause();
    }
    @Override protected void onDestroy() {
        clearPanel();
        super.onDestroy();
    }

    private void clearPanel() {
        if (panel != null && panel.removal != null) panel.removal.dismiss();
        if (panel != null && panel.discard != null) panel.discard.dismiss();
        panel = null;
    }

    @Override public void onBackPressed() { back(); }
    void back() {
        if (panel != null && panel.cancelEdit()) return;
        if (tab == SETTINGS && panel != null) panel.leave(this::closeSettings);
        else if (!pool.isEmpty()) leaveDetail();
        else if (tab != 0) go(0, "");
        else finish();
    }

    private void leaveDetail() {
        pool = "";
        restoreY = listY;
        expanded.clear();
        needsDetails = true;
        render(false);
        transition(false);
    }

    private void transition(boolean forward) {
        reveal(scroll, forward ? 22 : -14);
    }

    private void navigate(int index) {
        if (tab == index) {
            if (scroll != null && tab != SETTINGS) {
                if (android.animation.ValueAnimator.areAnimatorsEnabled()) scroll.smoothScrollTo(0, 0);
                else scroll.scrollTo(0, 0);
            }
            return;
        }
        Runnable change = () -> {
            go(index, "");
            reveal(scroll, 0);
        };
        if (panel != null) panel.leave(change);
        else change.run();
    }

    void closeSettings() {
        clearPanel();
        tab = returnTab;
        restoreY = returnY;
        needsDetails = true;
        Sync.fetch(this, "summary", null);
        render(false);
        reveal(scroll, pool.isEmpty() ? 0 : -14);
    }

    void go(int page, String id) {
        if (tab != SETTINGS && pool.isEmpty()) offsets[tab] = scrollPosition();
        if (page == SETTINGS) {
            if (tab == SETTINGS) return;
            returnTab = tab;
            returnY = scrollPosition();
            restoreY = 0;
            tab = SETTINGS;
            section = 0;
            render(false);
            return;
        }
        if (tab == SETTINGS) Sync.fetch(this, "summary", null);
        if (!id.isEmpty()) listY = tab == page && pool.isEmpty() ? scrollPosition() : 0;
        clearPanel();
        restoreY = id.isEmpty() ? offsets[page] : 0;
        tab = page;
        pool = id;
        expanded.clear();
        needsDetails = true;
        render(false);
        if (!id.isEmpty()) transition(true);
    }
    private void extra(Store s) {
        if (!needsDetails || tab == SETTINGS || s.session == null) return;
        if (pool.isEmpty() && tab == 0 && s.summary == null && !s.offline) return;
        needsDetails = false;
        if (s.permits("forecast")) Sync.fetch(this, "forecast", null);
        if (!pool.isEmpty()) Sync.fetch(this, "pools/" + pool, null);
        else if (tab == 0 && s.summary != null) {
            for (Quota.Pool p : s.summary.pools) {
                if (s.session.has("detail") || (p.id.equals("codex") && s.session.has("wallet")))
                    Sync.fetch(this, "pools/" + p.id, null);
            }
        }
    }
    private void refresh() {
        lastSync = android.os.SystemClock.elapsedRealtime();
        needsDetails = true;
        Sync.fetch(this, "summary", null);
        Store current = Sync.state;
        if (current != null && sync != null && displayedSession == current.session) {
            extra(current);
            updateSync();
        } else redraw.run();
    }

    private int scrollPosition() {
        if (restoreY > 0) return restoreY;
        return scroll == null ? 0 : scroll.getScrollY();
    }

    private void render(boolean preserve) {
        Store s = Sync.state;
        if (s != null && s.session == null && address != null) {
            updateForm(s);
            return;
        }
        // Background widget updates and the minute clock must not replace an active editor.
        if (s != null && panel != null && panel.owner == s.session) return;
        // A sync may publish summary, forecast and several pools. Keep the visible
        // controls mounted, and coalesce the intermediate results while data is visible.
        if (preserve && sync != null && s != null && s.session == displayedSession) {
            extra(s);
            updateSync();
            if (!Sync.busy() || s.summary == null || waitingForSummary) readings(s);
            return;
        }
        int y = preserve ? scrollPosition() : restoreY;
        stopSpin();
        sync = null;
        displayedSession = null;
        root.removeAllViews();
        actions.removeAllViews();
        boolean detail = s != null && s.session != null && tab != SETTINGS && !pool.isEmpty();
        header(detail);
        if (s == null) { content(); pagePlaceholder(3, "正在加载额度"); return; }
        if (s.session == null) {
            clearPanel();
            tab = 0;
            section = 0;
            restoreY = 0;
            pool = "";
            listY = offsets[0] = offsets[1] = 0;
            expanded.clear();
            needsDetails = true;
            connectionForm(s);
            return;
        }
        address = tokenField = null;
        connectionStatus = submit = null;
        left = Prefs.left(this);
        extra(s);
        if (tab == SETTINGS) {
            panel = new SettingsPanel(this, s.session, section);
            panel.start();
        } else {
            displayedSession = s.session;
            toolbar(s.session.has("detail"));
            content();
            readings(s);
        }
        if (!detail) navigation();
        // A queued callback can run before the new ScrollView has a scrollable range.
        // Carry the offset across sync redraws and consume it on the first actual layout.
        restoreY = y;
        if (y > 0) scroll.addOnLayoutChangeListener(new View.OnLayoutChangeListener() {
            @Override public void onLayoutChange(View page, int l, int t, int r, int b,
                                                 int oldL, int oldT, int oldR, int oldB) {
                page.removeOnLayoutChangeListener(this);
                if (page != scroll) return;
                page.scrollTo(0, y);
                restoreY = 0;
            }
        });
    }

    private void navigation() {
        rule(root);
        LinearLayout nav = box(root, true);
        int[] icons = {R.drawable.ic_overview, R.drawable.ic_calendar, R.drawable.ic_settings};
        for (int i = 0; i < TABS.length; i++) {
            int index = i, color = tab == i ? BLUE : MUTED;
            Button item = button(nav, TABS[i], () -> navigate(index));
            item.setSelected(tab == i);
            item.setTextSize(12);
            item.setTypeface(tab == i ? android.graphics.Typeface.DEFAULT_BOLD : android.graphics.Typeface.DEFAULT);
            item.setIncludeFontPadding(false);
            item.setGravity(Gravity.CENTER);
            item.setMinHeight(dp(60));
            item.setMinimumHeight(dp(60));
            feedback(item, 0, 16);
            item.setCompoundDrawablesWithIntrinsicBounds(null, icon(icons[i], color), null, null);
            item.setCompoundDrawablePadding(dp(3));
            item.setTextColor(color);
            pad(item, 2, 9);
            stretch(item);
        }
    }

    private void header(boolean detail) {
        LinearLayout header = findViewById(R.id.header);
        TextView title = findViewById(R.id.brandName);
        findViewById(R.id.logo).setVisibility(detail ? View.GONE : View.VISIBLE);
        header.setPaddingRelative(dp(detail ? 4 : 18), 0, dp(8), 0);
        up.setVisibility(detail ? View.VISIBLE : View.GONE);
        String label = detail ? Quota.label(pool) + " 详情" : getString(R.string.app_name);
        if (!label.contentEquals(title.getText())) title.setText(label);
        if (android.os.Build.VERSION.SDK_INT >= 28) {
            title.setAccessibilityHeading(true);
            if (!label.equals(root.getAccessibilityPaneTitle())) root.setAccessibilityPaneTitle(label);
        }
        // The fixed provider title shares the arrow's hit area; only the arrow is an action.
        header.setTouchDelegate(null);
        if (detail) {
            header.post(() -> {
                if (!up.isShown()) return;
                android.graphics.Rect hit = new android.graphics.Rect();
                up.getHitRect(hit);
                hit.right = title.getRight();
                header.setTouchDelegate(new android.view.TouchDelegate(hit, up));
            });
            String hint = "返回" + TABS[tab];
            up.setContentDescription(hint);
            up.setTooltipText(hint);
        }
    }

    private boolean waitingForSummary;
    private void readings(Store s) {
        waitingForSummary = s == null || s.summary == null;
        clearBody();
        if (s == null || s.session == null) return;
        if (s.offline || s.message != null) {
            LinearLayout notice = box(body, true);
            notice.setBackground(round(CARD, 12));
            pad(notice, 12, 2);
            String issue = s.message != null ? s.message : s.summary == null ? "同步失败，请检查网络"
                    : "同步失败，沿用" + Quota.when(s.received) + "同步的汇总";
            TextView message = text(notice, issue, 14, TEXT);
            message.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
            stretch(message);
            Button retry = button(notice, "重试", () -> { if (!Sync.busy()) refresh(); });
            retry.setEnabled(!Sync.busy());
            gap(body, 8);
            if (s.summary == null && pool.isEmpty() && tab == 0) return;
        }
        if (!pool.isEmpty()) detail(s);
        else if (tab == 0) overview(s);
        else forecast(s, false);
    }

    private ImageButton toolbarButton() {
        ImageButton button = new ImageButton(this);
        feedback(button, 0, 24);
        button.setScaleType(ImageButton.ScaleType.CENTER);
        actions.addView(button, dp(48), dp(48));
        return button;
    }

    private void setAction(ImageButton button, int drawable, String action) {
        button.setImageDrawable(icon(drawable, MUTED));
        button.setContentDescription(action);
        button.setTooltipText(action);
    }

    private void toolbar(boolean hasDetail) {
        if (hasDetail) {
            ImageButton eye = toolbarButton();
            setAction(eye, accountDisplay.icon(), accountDisplay.action());
            eye.setOnClickListener(v -> {
                accountDisplay.toggle();
                setAction(eye, accountDisplay.icon(), accountDisplay.action());
                // Keep toolbar focus and the scroll container, replacing the old name views entirely.
                if (!pool.isEmpty()) readings(Sync.state);
            });
        }
        sync = toolbarButton();
        setAction(sync, R.drawable.ic_sync, "同步读数");
        sync.setOnClickListener(v -> refresh());
        updateSync();
        if (!pool.isEmpty()) {
            ImageButton settings = toolbarButton();
            setAction(settings, R.drawable.ic_settings, "设置");
            settings.setOnClickListener(v -> navigate(SETTINGS));
        }
    }

    private void stopSpin() {
        clock.removeCallbacks(startSpin);
        if (spin != null) spin.cancel();
        spin = null;
        if (sync != null) {
            sync.setRotation(0);
            sync.setEnabled(true);
            setAction(sync, R.drawable.ic_sync, "同步读数");
        }
    }

    private void updateSync() {
        if (!Sync.busy()) { stopSpin(); return; }
        if (!sync.isEnabled()) return;
        sync.setEnabled(false);
        sync.setContentDescription("同步中");
        sync.setTooltipText("同步中");
        clock.postDelayed(startSpin, 160);
    }

    private void updateForm(Store s) {
        connectionStatus.setText(s.message);
        connectionStatus.setVisibility(s.message == null ? View.GONE : View.VISIBLE);
        boolean busy = Sync.busy();
        address.setEnabled(!busy);
        tokenField.setEnabled(!busy);
        submit.setEnabled(!busy);
        submit.setText(busy ? "正在连接…" : "连接服务器");
    }

    private void connectionForm(Store s) {
        content();
        gap(body, 18);
        LinearLayout form = box(body, false);
        strong(form, "服务器地址", 15, TEXT);
        gap(form, 4);
        address = input(form, "https://", InputType.TYPE_TEXT_VARIATION_URI);
        address.setContentDescription("服务器地址");
        address.setImeOptions(EditorInfo.IME_ACTION_NEXT | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        gap(form, 16);
        strong(form, "服务器 Token", 15, TEXT);
        gap(form, 4);
        tokenField = input(form, "请输入服务器 Token", InputType.TYPE_TEXT_VARIATION_PASSWORD);
        tokenField.setContentDescription("服务器 Token");
        address.setOnEditorActionListener((v, action, event) -> {
            if (action != EditorInfo.IME_ACTION_NEXT) return false;
            tokenField.requestFocus();
            return true;
        });
        tokenField.setOnEditorActionListener((v, action, event) -> {
            if (action != EditorInfo.IME_ACTION_DONE) return false;
            if (submit.isEnabled()) submit.performClick();
            return true;
        });
        connectionStatus = text(form, "", 14, RED);
        connectionStatus.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        gap(form, 22);
        submit = button(form, "连接服务器", () -> {
            String base, token;
            try { base = Api.base(address.getText().toString()); }
            catch (IllegalArgumentException e) {
                address.requestFocus();
                address.setError("请填写完整的 https:// 地址，去掉账号、参数和片段");
                return;
            }
            try { token = Api.serverToken(tokenField.getText().toString()); }
            catch (IllegalArgumentException e) {
                tokenField.requestFocus();
                tokenField.setError(tokenField.length() == 0 ? "请填写服务器 Token" : "请检查 Token，最多 256 个英文字符、数字或半角符号，中间不能有空格");
                return;
            }
            hideKeyboard();
            tokenField.setText("");
            Sync.connect(this, base, token);
            render(true);
        });
        primary(submit);
        about();
        updateForm(s);
    }

    void about() {
        String version;
        try {
            var info = getPackageManager().getPackageInfo(getPackageName(), 0);
            long build = android.os.Build.VERSION.SDK_INT >= 28 ? info.getLongVersionCode() : info.versionCode;
            String name = info.versionName == null || info.versionName.trim().isEmpty() ? "—" : info.versionName;
            version = "版本 " + name + "（构建 " + build + "）";
        } catch (android.content.pm.PackageManager.NameNotFoundException e) {
            version = "版本信息不可用";
        }
        LinearLayout row = box(body, true);
        pad(row, 0, 12);
        text(row, "关于", 14, TEXT);
        gap(row, 12);
        TextView value = text(row, version, 14, MUTED);
        stretch(value);
        value.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
    }

    void pin() {
        AppWidgetManager manager = AppWidgetManager.getInstance(this);
        if (!manager.isRequestPinAppWidgetSupported()) {
            note(body, "长按桌面空白处，在小组件列表里选择 QuotaPace 和尺寸。");
            return;
        }
        button(body, "＋ 添加桌面小组件", () -> {
            new AlertDialog.Builder(this).setTitle("选择小组件尺寸")
                    .setAdapter(new WidgetChoices(this, manager), (dialog, index) -> {
                if (!manager.requestPinAppWidget(QuotaWidget.PRESETS[index].component(this), null, null))
                    android.widget.Toast.makeText(this, "请长按桌面空白处添加小组件", android.widget.Toast.LENGTH_LONG).show();
            }).setNegativeButton("取消", null).show();
        });
    }

    private void overview(Store s) {
        if (!s.permits("summary") || s.denied.contains("summary")) { note(body, "当前设备没有汇总权限"); return; }
        if (s.summary == null || s.summary.pools.isEmpty()) {
            if (Sync.busy() && body.getChildCount() == 0) pagePlaceholder(3, "正在加载额度");
            else if (Sync.busy()) placeholder(body, 3, "正在加载额度");
            else note(body, "暂无额度读数，请检查设置中的来源。");
            return;
        }
        for (Quota.Pool p : s.summary.pools) {
            long now = System.currentTimeMillis();
            Store.Detail d = s.detail(p.id, now);
            LinearLayout card = box(body, false);
            rowAction(card, 13, () -> go(0, p.id));
            LinearLayout group = box(card, false);
            meter(group, p, p.id, p.label, d, true);
            if (d != null) {
                if (p.id.equals("claude")) secondary(group, d);
                if (p.id.equals("codex") && d.wallet != null) walletSummary(group, d.wallet, now);
                if (!s.offline && s.failed.contains("pools/" + p.id))
                    note(group, "明细同步失败，沿用" + Quota.when(d.received) + "同步的明细");
            }
            // Announce the visible readings together, with just one focus stop and action.
            group.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
            card.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_YES);
            var announcement = new java.util.StringJoiner("，");
            describe(group, announcement);
            card.setContentDescription(announcement.toString());
            rule(body);
        }
        forecast(s, true);
    }

    private void describe(View view, java.util.StringJoiner words) {
        if (view instanceof TextView t && t.length() > 0) {
            words.add(t.getContentDescription() == null ? t.getText() : t.getContentDescription());
        } else if (view instanceof android.view.ViewGroup group) {
            for (int i = 0; i < group.getChildCount(); i++) describe(group.getChildAt(i), words);
        }
    }

    private void meter(LinearLayout parent, Quota.Pool p, String id, String label, Store.Detail d, boolean link) {
        LinearLayout top = box(parent, true);
        logo(top, id, 23);
        strong(top, label, link ? 18 : 15, TEXT);
        if (link) { chevron(top, false, false); gap(top, 5); }
        String count = Prefs.counts(this) && d != null && d.accounts != null && link
                ? d.accounts.size() + " 个账号" : "";
        if (Prefs.counts(this) && d != null && link) {
            String total = d.totalRateLabel();
            if (!total.isEmpty()) count = count.isEmpty() ? "合计 " + total : count + " · 合计 " + total;
        }
        TextView accounts = text(top, narrow() ? "" : count, 13, MUTED);
        stretch(accounts);
        reading(top, p, link ? 26 : 28);
        if (p.usedPct != null) track(parent, p.usedPct, p.expectedUsedPct, null, 17);
        gap(parent, 4);
        long now = System.currentTimeMillis();
        boolean hasTime = Quota.time(p.observedAt) > 0 && !p.retained();
        boolean hasReset = Quota.time(p.nextResetAt) > 0;
        String state = p.state(now);
        if (!link && d != null && p.issues == null && !Quota.Issue.friendly(p.reason)) {
            String detailNotice = d.notice(now);
            if (!detailNotice.isEmpty()) state = detailNotice;
        }
        LinearLayout meta = box(parent, true);
        if (p.usedPct != null && p.paceUsedPp != null) { pace(meta, p); gap(meta, 9); }
        if (hasTime) { text(meta, p.observation(), 13, MUTED); gap(meta, 8); }
        if (narrow() && !count.isEmpty()) text(meta, count, 13, MUTED);
        boolean stacked = narrow();
        if (hasReset) {
            String next = Quota.time(p.nextResetAt) <= now ? "等待重置后的读数" : p.reset(left, now);
            if (stacked && meta.getChildCount() > 0) text(parent, next, 13, TEXT);
            else {
                if (meta.getChildCount() > 0) stretch(newSpace(meta));
                text(meta, next, 13, TEXT);
            }
        }
        if (!state.isEmpty() && !state.equals("重置待读")) {
            Quota.Issue issue = p.primary();
            boolean warning = issue != null ? issue.actionRequired : "auth".equals(p.status);
            text(parent, state, 13, warning ? RED : MUTED);
        }
    }
    private void reading(LinearLayout row, Quota.Pool p, int size) {
        if (p.usedPct == null) return;
        text(row, Prefs.mode(left), 12, MUTED);
        gap(row, 5);
        strong(row, p.amount(left), size, TEXT);
    }
    private void pace(LinearLayout row, Quota.Pool p) {
        int color = p.paceUsedPp == null || Quota.rounded(p.paceUsedPp) == 0 ? MUTED : p.paceUsedPp > 0 ? RED : GREEN;
        TextView t = strong(row, Quota.pace(p.paceUsedPp, left), 14, color);
        t.setContentDescription(Quota.explain(p.paceUsedPp));
    }
    private void track(LinearLayout row, Double used, Double expected, Double cap, int height) {
        boolean inline = row.getOrientation() == LinearLayout.HORIZONTAL;
        row.addView(new Track(this, used, expected, cap), new LinearLayout.LayoutParams(
                inline ? 0 : MATCH, dp(height), inline ? 1 : 0));
    }
    private void secondary(LinearLayout parent, Store.Detail d) {
        if (d.fable == null && d.usableFablePct == null) return;
        gap(parent, 8);
        LinearLayout top = box(parent, true);
        strong(top, "Fable", 15, TEXT);
        gap(top, 10);
        stretch(text(top, narrow() ? "" : d.usable(), 13, MUTED));
        Quota.Pool f = d.fable;
        if (f != null) reading(top, f, 18);
        if (narrow() && !d.usable().isEmpty()) note(parent, d.usable());
        if (f == null) return;
        if (f.usedPct != null) track(parent, f.usedPct, f.expectedUsedPct, null, 12);
        LinearLayout meta = box(parent, true);
        if (f.usedPct != null && f.paceUsedPp != null) pace(meta, f);
        long now = System.currentTimeMillis();
        if (Quota.time(f.nextResetAt) > 0) {
            if (narrow()) text(parent, f.reset(left, now), 13, TEXT);
            else {
                stretch(newSpace(meta));
                text(meta, f.reset(left, now), 13, TEXT);
            }
        }
        String state = f.state(now);
        if (!state.isEmpty() && !state.equals("重置待读")) note(parent, state);
    }
    private View newSpace(LinearLayout parent) {
        View space = new View(this);
        parent.addView(space);
        return space;
    }

    private void detail(Store s) {
        long now = System.currentTimeMillis();
        Store.Detail d = s.detail(pool, now);
        Quota.Pool common = s.summary == null ? null : s.summary.pool(pool);
        boolean claude = pool.equals("claude");
        boolean hasFable = claude && d != null && (d.fable != null || d.usableFablePct != null);
        String detailNotice = d == null ? "" : d.notice(now);
        String missing = s.denied.contains("summary") || !s.permits("summary") ? "当前设备没有汇总权限"
                : !detailNotice.isEmpty() ? detailNotice : Sync.busy() ? "正在同步…" : "暂无该供应商的汇总";
        if (common != null || hasFable) {
            LinearLayout summary = box(body, false);
            summary.setBackground(round(CARD, 16));
            pad(summary, 14, 10);
            if (common != null) meter(summary, common, pool, claude ? "通用周额度" : "周额度", d, false);
            else note(summary, missing);
            if (hasFable) secondary(summary, d);
        } else note(body, missing);
        String path = "pools/" + pool;
        if (d != null && d.wallet != null) walletSummary(body, d.wallet, now);
        boolean emptyWithReason = d != null && d.accounts != null && d.accounts.isEmpty()
                && (!detailNotice.isEmpty() || common != null && !common.state(now).isEmpty());
        if (!emptyWithReason) heading("账号用量");
        if (!s.permits(path) || s.denied.contains(path)) note(body, "当前设备未获明细权限");
        else if (d == null) {
            if (Sync.busy()) placeholder(body, 2, "正在加载账号明细");
            else note(body, "暂时无法获取明细，请重新同步。");
        }
        else {
            if (s.failed.contains(path)) note(body, "明细同步失败，沿用" + Quota.when(d.received) + "同步的明细");
            if (d.accounts == null) note(body, "未授权账号明细");
            else if (d.accounts.isEmpty()) {
                if (!emptyWithReason) note(body, "暂无账号");
            }
            else for (Store.Account a : d.accounts) account(a, a.week(), now);
            if ("codex".equals(pool)) cardDates(d, now);
        }
        forecast(s, false);
        if (hasFable && d.fable != null) {
            heading("Fable · 未来 7 天自然重置");
            int count = 0;
            for (var e : d.fable.forecast()) {
                long at = Quota.time(e.at);
                if (at <= now || at > now + 7 * DAY) continue;
                resetRow(Quota.date(at, now), e.recoveryPp);
                count++;
            }
            if (count == 0) note(body, Quota.emptyCalendar(java.util.Collections.singletonList(d.fable)));
        }
        gap(body, 16);
    }

    private void resetRow(String at, Double recovery) {
        LinearLayout line = box(body, true);
        pad(line, 0, 5);
        stretch(text(line, at, 15, TEXT));
        strong(line, Quota.recovery(recovery, left), 16, TEXT);
    }

    private void toggle(String key) {
        if (!expanded.add(key)) expanded.remove(key);
        readings(Sync.state);
    }
    private static String rate(Double value) {
        return java.math.BigDecimal.valueOf(value).stripTrailingZeros().toPlainString() + "×";
    }

    private void account(Store.Account a, Store.Window w, long now) {
        String key = a.accountKey == null || a.accountKey.isEmpty() ? "a" + a.index : "key:" + pool + ":" + a.accountKey;
        boolean open = expanded.contains(key);
        rule(body);
        LinearLayout account = box(body, false);
        rowAction(account, 8, () -> toggle(key));
        accountName(account, a, true);
        String plan = a.plan == null ? "" : a.plan.trim();
        if (w != null && w.weight != null && Double.isFinite(w.weight)) {
            String weight = rate(w.weight);
            plan = plan.isEmpty() ? weight : plan + " · " + weight;
        }
        if (!plan.isEmpty()) note(account, plan);
        LinearLayout row = box(account, true);
        if (w != null) track(row, w.rawUsedPct, w.rawExpected(), w.capPct, 13);
        else stretch(newSpace(row));
        windowReading(row, w, 15);
        chevron(row, true, open);
        String notice = a.notice(now);
        if (!notice.isEmpty()) note(account, notice);
        else if (!open && w != null && (w.usedPct == null || w.isEstimate())) note(account, w.notice(a));
        if (a.wallet != null) walletLine(account, a.wallet, false, now);
        if (android.os.Build.VERSION.SDK_INT >= 30) account.setStateDescription(open ? "已展开" : "已收起");
        if (!open) return;
        LinearLayout windows = box(body, false);
        windows.setBackground(round(CARD, 12));
        pad(windows, 12, 8);
        if (notice.isEmpty() && Quota.time(a.observedAt) > 0) note(windows, "更新于" + Quota.when(a.observedAt));
        if (notice.isEmpty() && a.windows.isEmpty()) note(windows, "暂无窗口");
        for (Store.Window window : a.windows) {
            LinearLayout line = box(windows, true);
            pad(text(line, window.name(), 14, TEXT), 0, 4);
            gap(line, 8);
            track(line, window.rawUsedPct, window.rawExpected(), window.capPct, 13);
            windowReading(line, window, 14);
            String explanation = window.notice(a);
            if (!explanation.isEmpty() && !explanation.equals(notice)) note(windows, explanation);
            if (Quota.time(window.resetAt) > 0) note(windows, Quota.when(window.resetAt) + " 重置");
            java.util.List<String> info = new ArrayList<>();
            if (window.weight != null && Double.isFinite(window.weight)) info.add("倍率 " + rate(window.weight));
            if (window.capPct != null) info.add("上限 " + Quota.percent(window.capPct, false));
            Double expected = window.rawExpected();
            if (expected != null) info.add((left ? "匀速应剩 " : "匀速应使用 ") + Quota.percent(expected, left));
            if (!info.isEmpty()) text(windows, String.join(" · ", info), 12, MUTED);
        }
        if (a.wallet != null) {
            int index = 0;
            for (Long at : a.wallet.available(now)) {
                if (at == null) break;
                LinearLayout pair = box(windows, !narrow());
                TextView label = text(pair, "第 " + ++index + " 张到期", 13, MUTED);
                if (!narrow()) stretch(label);
                expiry(pair, at, now, false);
            }
        }
        gap(body, 8);
    }
    private void windowReading(LinearLayout row, Store.Window w, int size) {
        gap(row, 7);
        Double shown = w == null ? null : w.displayUsed();
        if (shown != null) text(row, Prefs.mode(left), 12, MUTED);
        String prefix = w != null && w.isEstimate() && shown != null ? "≈" : "";
        pad(strong(row, w == null ? "—" : prefix + Quota.percent(shown, left), size, TEXT), 5, 0);
    }
    private TextView accountName(LinearLayout parent, Store.Account a, boolean title) {
        String label = accountDisplay.name(a);
        String remark = accountDisplay.remark(a);
        String address = accountDisplay.address(a);
        int size = title ? 15 : 14;
        TextView name;
        if (remark == null) {
            name = title ? strong(parent, label, size, TEXT) : text(parent, label, size, TEXT);
        } else {
            name = text(parent, label, size, TEXT);
            SpannableString styled = new SpannableString(label);
            styled.setSpan(new StyleSpan(Typeface.BOLD), 0, remark.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
            if (address != null) {
                int start = remark.length() + 2;
                styled.setSpan(new StyleSpan(Typeface.NORMAL), start, label.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
                styled.setSpan(new ForegroundColorSpan(MUTED), start, label.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
            }
            name.setText(styled);
            name.setTypeface(Typeface.DEFAULT);
        }
        name.setSaveEnabled(false);
        name.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
        if (android.os.Build.VERSION.SDK_INT >= 30) name.setImportantForContentCapture(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO);
        return name;
    }

    private void expiry(LinearLayout row, long at, long now, boolean suffix) {
        String label = Quota.date(at, now) + (suffix ? " 到期" : "");
        int ink = Wallet.urgent(at, now) ? getColor(R.color.expiry) : MUTED;
        TextView date = text(row, label, 13, ink);
        date.setTooltipText(android.text.format.DateUtils.formatDateTime(this, at,
                android.text.format.DateUtils.FORMAT_SHOW_DATE | android.text.format.DateUtils.FORMAT_SHOW_YEAR
                        | android.text.format.DateUtils.FORMAT_SHOW_TIME));
    }

    private void walletLine(LinearLayout parent, Wallet w, boolean total, long now) {
        var valid = w.available(now);
        if (!w.hasBalance() && valid.isEmpty()) return;
        WalletLine line = new WalletLine(this);
        parent.addView(line, MATCH, WRAP);
        WalletLine figures = new WalletLine(this);
        line.addView(figures, WRAP, WRAP);
        if (w.hasBalance()) strong(figures, total ? w.amount() : w.balance(), 13, TEXT);
        if (!valid.isEmpty()) {
            text(figures, total ? w.cards(now) : "重置卡 " + valid.size() + " 张", 13, TEXT);
            if (valid.get(0) != null) expiry(line, valid.get(0), now, true);
        }
    }

    private void walletSummary(LinearLayout parent, Wallet w, long now) {
        if (!w.hasBalance() && w.available(now).isEmpty()) return;
        gap(parent, 9);
        LinearLayout line = box(parent, false);
        line.setBackground(round(CARD, 12));
        pad(line, 12, 6);
        walletLine(line, w, true, now);
    }

    private void cardDates(Store.Detail detail, long now) {
        var cards = Wallet.byExpiry(detail, now);
        if (cards.isEmpty()) return;
        heading("重置卡");
        int index = 0;
        for (Wallet.Card card : cards) {
            rule(body);
            LinearLayout pair = box(body, !narrow());
            pad(pair, 0, 6);
            TextView name = card.owner == null ? text(pair, "重置卡 " + ++index, 14, TEXT)
                    : accountName(pair, card.owner, false);
            if (!narrow()) { stretch(name); gap(pair, 8); }
            expiry(pair, card.at, now, true);
        }
    }

    private void forecast(Store s, boolean preview) {
        if (body.getChildCount() == 0 && s.forecast == null && s.permits("forecast")
                && !s.denied.contains("forecast") && !s.failed.contains("forecast") && Sync.busy()) {
            pagePlaceholder(1, "正在加载重置时间");
            return;
        }
        gap(body, 10);
        LinearLayout heading = box(body, true);
        String title = preview ? "近期重置" : "七天重置预测";
        if (!pool.isEmpty()) {
            Store.Detail d = s.detail(pool, System.currentTimeMillis());
            title = ("claude".equals(pool) && d != null && d.fable != null ? "通用 · " : "") + "未来 7 天自然重置";
        }
        stretch(strong(heading, title, 17, TEXT));
        if (preview) {
            Button more = button(heading, "未来七天", () -> navigate(1));
            more.setCompoundDrawablesRelativeWithIntrinsicBounds(null, null, icon(R.drawable.ic_next, BLUE), null);
            pad(more, 2, 4);
        }
        if (!s.permits("forecast") || s.denied.contains("forecast")) { note(body, "未授权重置日历"); return; }
        boolean failed = s.failed.contains("forecast");
        if (failed) {
            note(body, s.forecast == null || s.forecastTime == 0 ? "重置日历同步失败，请稍后重试"
                    : "重置日历同步失败，沿用" + Quota.when(s.forecastTime) + "同步的日历");
        }
        if (s.forecast == null) {
            if (!failed && Sync.busy()) placeholder(body, 1, "正在加载重置时间");
            else if (!failed) note(body, "缺少重置数据，暂时无法预测");
            return;
        }
        long now = System.currentTimeMillis();
        int shown = 0;
        String lastDay = "";
        for (Store.Event e : s.forecast.events) {
            long time = Quota.time(e.at);
            if (time <= now || time > now + 7 * DAY || (!pool.isEmpty() && !pool.equals(e.id))) continue;
            String date = Quota.date(time, now);
            if (!pool.isEmpty()) {
                resetRow(date, e.recoveryPp);
                shown++;
                continue;
            }
            boolean grouped = !preview;
            if (grouped) {
                int split = date.lastIndexOf(' ');
                String day = date.substring(0, split);
                if (!day.equals(lastDay)) {
                    gap(body, 12);
                    strong(body, day, 14, MUTED);
                    rule(body);
                    lastDay = day;
                }
                date = date.substring(split + 1);
            }
            LinearLayout line = box(body, true);
            rowAction(line, 6, () -> go(tab, e.id));
            logo(line, e.id, 20);
            LinearLayout event = box(line, false);
            stretch(event);
            strong(event, Quota.label(e.id), 15, TEXT);
            text(event, date, 13, MUTED);
            strong(line, Quota.recovery(e.recoveryPp, left), 17, TEXT);
            chevron(line, false, false);
            if (++shown == 3 && preview) break;
        }
        if (shown == 0 && !failed) {
            note(body, Quota.emptyCalendar(s.summary == null ? null : pool.isEmpty() ? s.summary.pools
                    : java.util.Collections.singletonList(s.summary.pool(pool))));
        }
    }
}
