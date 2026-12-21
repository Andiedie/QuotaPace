package fun.ssoo.quotapace;

import android.app.AlertDialog;
import android.content.res.ColorStateList;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.Spinner;
import android.widget.Switch;
import android.widget.TextView;
import com.google.gson.JsonObject;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Supplier;

/** The editor and its response live only while the settings screen is open. */
final class SettingsPanel {
    private static final String[] TABS = {"本机显示", "自动刷新", "来源"};
    private static final int DEVICE = 0, REFRESH = 1, SOURCES = 2;
    private final MainActivity a;
    final Api.Session owner;
    AlertDialog removal, discard;
    private java.util.function.BooleanSupplier changed = () -> false;
    int section;
    private Settings data;
    private Settings.Source original;
    private enum Editor { NONE, SOURCE, CAPS, ACCOUNTS, ACCOUNT }
    private Editor editor = Editor.NONE;
    private Settings.GeminiAccount account;
    private boolean pending;
    private TextView status;
    private LinearLayout tabs;
    private String message = "";
    private boolean error;

    SettingsPanel(MainActivity activity, Api.Session owner, int section) {
        a = activity;
        this.owner = owner;
        this.section = section >= 0 && section < TABS.length ? section : SOURCES;
    }

    void start() {
        tabs = a.box(a.root, false);
        a.pad(tabs, a.narrow() ? 18 : 24, 10);
        a.content();
        draw();
        if (section != DEVICE) request(null);
    }

    void leave(Runnable action) {
        if ((pending && data != null) || discard != null) return;
        if (!changed.getAsBoolean()) {
            a.hideKeyboard();
            action.run();
            return;
        }
        discard = new AlertDialog.Builder(a).setTitle("放弃未保存的修改？")
                .setNegativeButton("继续编辑", null)
                .setPositiveButton("放弃修改", (dialog, which) -> {
                    if (a.panel != this) return;
                    a.hideKeyboard();
                    changed = () -> false;
                    action.run();
                }).setOnDismissListener(dialog -> discard = null).show();
        discard.getButton(AlertDialog.BUTTON_POSITIVE).setTextColor(a.RED);
    }

    private void page(int index) {
        if (pending && data != null) return;
        section = index;
        editor = Editor.NONE;
        account = null;
        original = null;
        if (data != null) message = "";
        draw();
        a.reveal(a.scroll, 0);
        if (index != DEVICE && data == null && !pending && message.isEmpty()) request(null);
    }

    private void draw() {
        changed = () -> false;
        tabs.removeAllViews();
        a.segments(tabs, TABS, section, index -> leave(() -> page(index)));
        a.clearBody();
        a.scroll.scrollTo(0, 0);
        status = a.text(a.body, "", 14, a.MUTED);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        status.setVisibility(View.GONE);
        if (section == DEVICE) { device(); return; }
        showStatus(pending ? "" : message, !pending && error);
        if (data == null) {
            if (pending) a.pagePlaceholder(2, "正在加载服务器设置");
            else if (!message.isEmpty()) a.button(a.body, "重新加载", () -> request(null));
            return;
        }
        if (section == SOURCES) {
            switch (editor) {
                case SOURCE -> sourceForm();
                case CAPS, ACCOUNT -> geminiForm();
                case ACCOUNTS -> geminiAccounts();
                case NONE -> sources();
            }
        } else refresh();
        if (editor != Editor.SOURCE) {
            a.gap(a.body, 8);
            a.note(a.body, "更改将同步到连接此服务器的所有设备。");
        }
    }

    private void showStatus(String text, boolean bad) {
        status.setText(text);
        status.setTextColor(bad ? a.RED : pending ? a.MUTED : a.GREEN);
        status.setVisibility(text.isEmpty() ? View.GONE : View.VISIBLE);
    }
    private void alert(String text) {
        showStatus(text, true);
        a.scroll.smoothScrollTo(0, 0);
    }
    private void submit(Supplier<JsonObject> action) {
        if (pending) return;
        try { request(action.get()); }
        catch (NumberFormatException e) { alert("请填写有效数字"); }
        catch (IllegalArgumentException e) { alert(e.getMessage() == null ? "请核对输入" : e.getMessage()); }
    }
    private static void disable(ViewGroup group, List<View> disabled) {
        for (int i = 0; i < group.getChildCount(); i++) {
            View v = group.getChildAt(i);
            if (v instanceof ViewGroup nested) disable(nested, disabled);
            if (v.isEnabled()) { v.setEnabled(false); disabled.add(v); }
        }
    }
    private void request(JsonObject command) {
        if (pending) return;
        pending = true;
        boolean test = command != null && "test".equals(command.get("action").getAsString());
        List<View> disabled = new ArrayList<>();
        if (command == null) draw();
        else {
            a.hideKeyboard();
            disable(a.body, disabled);
            disable(tabs, disabled);
            showStatus(test ? "正在检测连接…" : "正在保存…", false);
        }
        Sync.settings(a, owner, command, result -> {
            if (a.panel != this || a.isDestroyed() || a.isFinishing()) return;
            pending = false;
            for (View v : disabled) v.setEnabled(true);
            message = result.message;
            error = result.status != 200;
            if (result.page != null) data = result.page;
            if (result.status == 403 || result.status == 404) data = null;
            if (section == DEVICE) return;
            // Testing must leave all unsaved inputs intact, including a just-entered replacement key.
            if (result.status != 409 && editor != Editor.NONE && data != null && (test || error)) {
                showStatus(message, error);
                a.scroll.smoothScrollTo(0, 0);
                return;
            }
            if (error && result.status != 409 && section != SOURCES && data != null) { alert(message); return; }
            closeEditor();
        });
    }

    private void closeEditor() {
        boolean returnToList = editor == Editor.ACCOUNT && data != null && data.geminiAccounts != null;
        editor = returnToList ? Editor.ACCOUNTS : Editor.NONE;
        original = null;
        draw();
        account = null;
    }

    boolean cancelEdit() {
        if (editor == Editor.NONE) return false;
        if (!pending) leave(() -> {
            message = "";
            error = false;
            closeEditor();
            a.reveal(a.scroll, 0);
        });
        return true;
    }
    private LinearLayout title(String label) {
        LinearLayout row = a.box(a.body, true);
        row.setMinimumHeight(a.dp(48));
        a.stretch(a.strong(row, label, 17, a.TEXT));
        return row;
    }
    private LinearLayout row(LinearLayout parent, String label) {
        LinearLayout row = a.box(parent, true);
        row.setMinimumHeight(a.dp(48));
        a.stretch(a.text(row, label, 14, a.TEXT));
        return row;
    }
    private void pair(LinearLayout parent, String label, String value) {
        LinearLayout row = a.box(parent, true);
        row.setMinimumHeight(a.dp(46));
        a.text(row, label, 14, a.TEXT);
        a.gap(row, 12);
        TextView v = a.text(row, value, 14, a.MUTED);
        a.stretch(v);
        v.setGravity(Gravity.END);
    }
    private Switch toggle(LinearLayout row, String name, boolean selected) {
        Switch sw = new Switch(a);
        sw.setChecked(selected);
        sw.setContentDescription(name);
        sw.setMinHeight(a.dp(48));
        sw.setMinWidth(a.dp(48));
        int[][] states = {{android.R.attr.state_checked}, {}};
        sw.setThumbTintList(new ColorStateList(states, new int[]{a.getColor(R.color.enabled), a.MUTED}));
        row.addView(sw, Screen.WRAP, Screen.WRAP);
        return sw;
    }
    private EditText field(LinearLayout parent, String label, String value, String hint, int type) {
        LinearLayout line = a.box(parent, true);
        line.setMinimumHeight(a.dp(52));
        TextView title = a.text(line, label, 14, a.TEXT);
        title.setMinWidth(a.dp(a.narrow() ? 78 : 103));
        EditText field = a.input(line, hint, type);
        field.setContentDescription(label);
        field.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
        field.setText(value);
        a.stretch(field);
        return field;
    }
    private Button saveBar(Runnable cancel, Runnable save) {
        LinearLayout bar = a.box(a.body, true);
        a.pad(bar, 0, 12);
        bar.addView(new View(a), new LinearLayout.LayoutParams(0, 1, 1));
        a.button(bar, "取消", cancel);
        a.gap(bar, 10);
        Button apply = a.button(bar, "保存", save);
        a.primary(apply);
        apply.setLayoutParams(new LinearLayout.LayoutParams(Screen.WRAP, Screen.WRAP));
        a.pad(apply, 22, 6);
        return apply;
    }
    private void confirm(String prompt, String action, Runnable run) {
        new AlertDialog.Builder(a).setTitle(prompt).setNegativeButton("取消", null)
                .setPositiveButton(action, (dialog, which) -> run.run()).show();
    }
    private void chip(LinearLayout parent, String id, boolean enabled) {
        if (!Arrays.asList(Quota.IDS).contains(id)) return;
        LinearLayout chip = a.box(parent, true);
        chip.setLayoutParams(new LinearLayout.LayoutParams(Screen.WRAP, Screen.WRAP));
        chip.setBackground(a.round(a.CARD, 8));
        a.pad(chip, 6, 5);
        a.logo(chip, id, 16);
        a.text(chip, Quota.label(id), 14, a.TEXT);
        if (!enabled) chip.setAlpha(.65f);
        a.gap(parent, 6);
    }
    private void open(Editor next) {
        editor = next;
        message = "";
        error = false;
        draw();
        a.reveal(a.scroll, 18);
    }
    private void edit(Settings.Source source) {
        original = source;
        open(Editor.SOURCE);
    }
    private void sources() {
        LinearLayout header = title("Magpie 来源");
        if (data.sources.size() < 8) a.button(header, "＋ 添加来源", () -> edit(null));
        for (Settings.Source s : data.sources) {
            LinearLayout group = a.card();
            LinearLayout top = a.box(group, true);
            LinearLayout address = a.box(top, false);
            a.stretch(address);
            a.strong(address, s.name, 16, a.TEXT);
            a.note(address, s.url.replaceFirst("^https://", "") + (s.prefix.isEmpty() ? "" : " / " + s.prefix));
            a.button(top, "编辑", () -> edit(s));
            Switch active = toggle(top, s.name, s.enabled);
            active.setOnCheckedChangeListener((v, checked) -> submit(() -> data.source(s, s.name, s.url, s.prefix,
                    checked, s.providers, "", false, false)));
            LinearLayout line = a.box(group, !a.narrow());
            LinearLayout logos = a.box(line, true);
            if (!a.narrow()) a.stretch(logos);
            for (String id : s.providers) chip(logos, id, s.enabled);
            a.button(line, "检测", () -> submit(() -> data.source(s, s.name, s.url, s.prefix, s.enabled,
                    s.providers, "", false, true))).setTextSize(13);
        }
        a.heading("独立采集");
        LinearLayout group = a.card();
        LinearLayout top = a.box(group, true);
        a.stretch(a.strong(top, "Gemini CLI", 16, a.TEXT));
        if (data.geminiAccounts != null) a.button(top, "管理账号", () -> open(Editor.ACCOUNTS));
        else if (data.geminiCaps != null) a.button(top, "上限", () -> open(Editor.CAPS));
        Switch enabled = toggle(top, "Gemini CLI", data.geminiEnabled);
        enabled.setOnCheckedChangeListener((v, checked) -> submit(() -> data.gemini(checked)));
        a.note(group, "服务器本机");
        LinearLayout line = a.box(group, true);
        chip(line, "gemini", data.geminiEnabled);
    }
    private static String limit(Double value) {
        return value == null ? "100%" : Settings.capText(value) + "%";
    }
    private void geminiAccounts() {
        a.button(title("Gemini 账号"), "返回来源", this::cancelEdit);
        if (data.geminiAccounts.isEmpty()) {
            a.note(a.body, "服务器暂未发现 Gemini 账号。");
            return;
        }
        a.note(a.body, data.geminiEnabled ? "新发现的账号默认关闭，开启后由服务器采集。"
                : "Gemini CLI 已关闭。请在来源中打开总开关后再采集。");
        for (Settings.GeminiAccount item : data.geminiAccounts) {
            a.rule(a.body);
            LinearLayout row = a.box(a.body, true);
            a.rowAction(row, 8, () -> {
                account = item;
                open(Editor.ACCOUNT);
            });
            LinearLayout info = a.box(row, false);
            a.stretch(info);
            a.strong(info, item.name, 16, a.TEXT);
            String state = item.stateLabel();
            if (!"disabled".equals(item.state)) state = (item.enabled ? "已开启" : "已关闭") + " · " + state;
            a.text(info, state, 13, "changed".equals(item.state) ? a.RED : a.MUTED);
            a.note(info, item.plan + " · 5 小时 " + limit(item.caps.fiveHour) + " · 每周 " + limit(item.caps.weekly));
            a.chevron(row, false, false);
            if (account != null && item.id.equals(account.id) && !error) {
                // The server may reorder rows. Bring the edited ID back into view after layout.
                row.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
                    if (ob == ot) v.requestRectangleOnScreen(new android.graphics.Rect(0, 0, r - l, b - t), true);
                });
            }
        }
    }
    private void geminiForm() {
        Settings.GeminiAccount item = account;
        title(item == null ? "Gemini 上限" : item.name);
        LinearLayout form = a.card();
        if (item == null) {
            capFields(form, data.geminiCaps, () -> false, data::geminiCaps);
            return;
        }
        boolean confirm = "changed".equals(item.state);
        a.text(form, item.stateLabel(), 14, confirm ? a.RED : a.MUTED);
        boolean initial = item.enabled && !confirm;
        Switch active = toggle(row(form, "启用账号"), "启用账号", initial);
        a.rule(form);
        Spinner plan = new Spinner(a);
        plan.setContentDescription("套餐");
        plan.setMinimumHeight(a.dp(48));
        plan.setSaveEnabled(false);
        var adapter = new ArrayAdapter<>(a, android.R.layout.simple_spinner_item, Settings.GeminiPlan.values());
        adapter.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        plan.setAdapter(adapter);
        plan.setSelection(item.plan.ordinal());
        row(form, "套餐").addView(plan, Screen.WRAP, Screen.WRAP);
        a.rule(form);
        capFields(form, item.caps, () -> active.isChecked() != initial || plan.getSelectedItem() != item.plan,
                (shortCap, weekCap) -> data.geminiAccount(item, active.isChecked(),
                        (Settings.GeminiPlan) plan.getSelectedItem(), shortCap, weekCap));
    }
    private void capFields(LinearLayout form, Settings.GeminiCaps caps, java.util.function.BooleanSupplier otherChanges,
                           java.util.function.BiFunction<String, String, JsonObject> command) {
        String initialShort = Settings.capText(caps.fiveHour);
        String initialWeek = Settings.capText(caps.weekly);
        int type = InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_FLAG_DECIMAL;
        EditText shortCap = field(form, "5 小时额度（%）", initialShort, "100", type);
        EditText weekCap = field(form, "每周额度（%）", initialWeek, "100", type);
        shortCap.setInputType(type);
        weekCap.setInputType(type);
        a.note(form, "两项上限分别设置，留空按 100% 计算。");
        changed = () -> otherChanges.getAsBoolean() || !value(shortCap).equals(initialShort)
                || !value(weekCap).equals(initialWeek);
        saveBar(this::cancelEdit, () -> {
            boolean shortOk = capFieldValid(shortCap), weekOk = capFieldValid(weekCap);
            if (!shortOk || !weekOk) return;
            submit(() -> command.apply(value(shortCap), value(weekCap)));
        });
    }
    private boolean capFieldValid(EditText field) {
        try { Settings.parseCap(value(field)); return true; }
        catch (IllegalArgumentException invalid) {
            field.requestFocus();
            field.setError("请输入 0.01 到 100 之间的百分比，最多两位小数");
            return false;
        }
    }
    private void sourceForm() {
        Settings.Source s = original;
        boolean add = s == null;
        LinearLayout header = title(add ? "添加来源" : "编辑来源");
        if (!add && !s.local()) a.button(header, "移除来源", () -> confirm("移除「" + s.name + "」？", "移除",
                () -> submit(() -> data.remove(s)))).setTextColor(a.RED);
        LinearLayout form = a.card();
        EditText name = field(form, "显示名称", add ? "" : s.name, "来源名称", 0);
        EditText url = field(form, "网关地址", add ? "" : s.url, "https://", InputType.TYPE_TEXT_VARIATION_URI);
        if (!add && s.local()) url.setEnabled(false);
        EditText key = field(form, "网关密钥", "", !add && s.hasKey ? "已配置 · 留空保留" : "可选",
                InputType.TYPE_TEXT_VARIATION_PASSWORD);
        Switch clear = !add && s.hasKey ? toggle(row(form, "清除密钥"), "清除密钥", false) : null;
        if (clear != null) clear.setOnCheckedChangeListener((v, checked) -> {
            if (checked) key.setText("");
            key.setEnabled(!checked);
        });
        EditText prefix = field(form, "转发前缀", add ? "" : s.prefix, "可选", 0);
        Switch active = toggle(row(form, "启用来源"), "启用来源", add || s.enabled);
        a.note(a.body, "供应商");
        LinearLayout options = a.box(a.body, !a.narrow());
        Map<String, CheckBox> choices = new LinkedHashMap<>();
        for (String id : new String[]{"claude", "codex", "opencode-go"}) {
            LinearLayout option = a.box(options, true);
            if (!a.narrow()) a.stretch(option);
            a.logo(option, id, 17);
            CheckBox check = new CheckBox(a);
            check.setChecked(add || s.providers.contains(id));
            check.setText(Quota.label(id));
            check.setTextColor(a.TEXT);
            check.setMinHeight(a.dp(48));
            option.addView(check);
            a.stretch(check);
            choices.put(id, check);
        }
        java.util.function.Function<Boolean, JsonObject> draft = test -> {
            List<String> providers = new ArrayList<>();
            choices.forEach((id, option) -> { if (option.isChecked()) providers.add(id); });
            return data.source(s, value(name), value(url), value(prefix), active.isChecked(), providers,
                    value(key), clear != null && clear.isChecked(), test);
        };
        changed = () -> !value(name).equals(add ? "" : s.name) || !value(url).equals(add ? "" : s.url)
                || !value(prefix).equals(add ? "" : s.prefix) || key.length() > 0
                || (clear != null && clear.isChecked()) || active.isChecked() != (add || s.enabled)
                || choices.entrySet().stream().anyMatch(entry -> entry.getValue().isChecked()
                        != (add || s.providers.contains(entry.getKey())));
        a.button(a.body, "测试连接", () -> submit(() -> draft.apply(true)));
        saveBar(this::cancelEdit, () -> submit(() -> draft.apply(false)));
    }
    private String value(EditText input) { return input.getText().toString().trim(); }

    private void refresh() {
        LinearLayout threshold = a.box(a.card(), true);
        threshold.setMinimumHeight(a.dp(52));
        TextView before = a.text(threshold, "账号状态超过", 14, a.TEXT);
        a.stretch(before);
        before.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
        a.gap(threshold, 8);
        EditText age = a.input(threshold, "30", 0);
        age.setInputType(InputType.TYPE_CLASS_NUMBER);
        age.setContentDescription("账号状态超过多少分钟时刷新");
        age.setText(String.format(java.util.Locale.ROOT, "%d", data.refresh.staleMinutes));
        age.setGravity(Gravity.CENTER);
        age.setEms(3);
        age.setMinWidth(a.dp(64));
        age.setLayoutParams(new LinearLayout.LayoutParams(Screen.WRAP, Screen.WRAP));
        a.gap(threshold, 8);
        a.stretch(a.text(threshold, "分钟时刷新", 14, a.TEXT));
        int initial = data.refresh.staleMinutes;
        changed = () -> !value(age).equals(Integer.toString(initial));
        Button save = saveBar(() -> leave(() -> page(REFRESH)), () -> {
            if (!changed.getAsBoolean()) return;
            int minutes;
            try { minutes = Integer.parseInt(value(age)); }
            catch (NumberFormatException ignored) { minutes = 0; }
            if (minutes < 1 || minutes > 1440) {
                age.requestFocus();
                age.setError("请输入 1 到 1440 之间的整数");
                return;
            }
            int valid = minutes;
            submit(() -> data.refresh(valid));
        });
        save.setEnabled(false);
        age.addTextChangedListener(new android.text.TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) {}
            @Override public void afterTextChanged(android.text.Editable value) {
                save.setEnabled(changed.getAsBoolean());
                save.setAlpha(save.isEnabled() ? 1f : .55f);
            }
        });
        save.setAlpha(.55f);
        age.setOnEditorActionListener((v, action, event) -> {
            if (action != android.view.inputmethod.EditorInfo.IME_ACTION_DONE) return false;
            if (save.isEnabled()) save.performClick();
            else a.hideKeyboard();
            return true;
        });
        Quota.Summary summary = Sync.state.summary;
        if (summary != null && !summary.pools.isEmpty()) {
            a.heading("上次读数");
            LinearLayout reads = a.card();
            for (Quota.Pool p : summary.pools) {
                LinearLayout line = a.box(reads, true);
                line.setMinimumHeight(a.dp(44));
                a.logo(line, p.id, 17);
                a.stretch(a.text(line, p.label, 14, a.TEXT));
                a.note(line, Quota.when(p.observedAt));
            }
        }
    }
    private void device() {
        LinearLayout group = a.card();
        LinearLayout mode = a.narrow() ? group : row(group, "额度视角");
        if (a.narrow()) a.text(group, "额度视角", 14, a.TEXT);
        LinearLayout choices = a.segments(mode, new String[]{Prefs.mode(false), Prefs.mode(true)},
                Prefs.left(a) ? 1 : 0, index -> {
                    boolean left = index == 1;
                    if (left == Prefs.left(a)) return;
                    Prefs.prefs(a).edit().putBoolean("left", left).apply();
                    QuotaWidget.updateAll(a);
                    int offset = a.scroll.getScrollY();
                    draw();
                    a.scroll.scrollTo(0, offset);
                });
        if (!a.narrow()) choices.setLayoutParams(new LinearLayout.LayoutParams(a.dp(136), Screen.WRAP));
        a.rule(group);
        Switch counts = toggle(row(group, "显示账号数"), "显示账号数", Prefs.counts(a));
        counts.setOnCheckedChangeListener((v, checked) -> Prefs.prefs(a).edit().putBoolean("counts", checked).apply());
        a.rule(group);
        a.text(group, "外观", 14, a.TEXT);
        a.segments(group, new String[]{"跟随系统", "浅色", "深色"}, Prefs.theme(a), index -> {
            if (index == Prefs.theme(a)) return;
            Prefs.prefs(a).edit().putInt("theme", index).apply();
            a.recreate();
        });
        a.gap(group, 6);
        a.pin();
        a.heading("服务器连接");
        LinearLayout service = a.card();
        pair(service, "地址", owner.base);
        a.rule(service);
        pair(service, "最近同步", Quota.when(Sync.state.received));
        a.rule(service);
        Button remove = a.button(service, "删除服务器", this::confirmRemoval);
        remove.setTextColor(a.RED);
        remove.setLayoutParams(new LinearLayout.LayoutParams(Screen.MATCH, Screen.WRAP));
        a.about();
    }

    private void confirmRemoval() {
        if (removal != null) return;
        removal = new AlertDialog.Builder(a).setTitle("删除服务器？")
                .setMessage("只从本机移除服务器连接、凭据和缓存，不影响服务器和其他设备。")
                .setNegativeButton("取消", null)
                .setPositiveButton("删除服务器", (dialog, which) -> {
                    if (a.panel == this && Sync.state.session == owner) Sync.disconnect(a);
                })
                .setOnDismissListener(dialog -> removal = null)
                .show();
        removal.getButton(AlertDialog.BUTTON_POSITIVE).setTextColor(a.RED);
    }
}
