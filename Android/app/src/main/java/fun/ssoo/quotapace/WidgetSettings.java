package fun.ssoo.quotapace;

import android.appwidget.AppWidgetManager;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Bundle;
import android.widget.CheckBox;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public final class WidgetSettings extends Screen {
    private RadioGroup choices(String[] labels, int selected) {
        RadioGroup group = new RadioGroup(this);
        body.addView(group, MATCH, WRAP);
        for (int i = 0; i < labels.length; i++) {
            RadioButton option = new RadioButton(this);
            option.setText(labels[i]);
            option.setMinimumHeight(dp(48));
            group.addView(option);
            if (i == selected) option.setChecked(true);
        }
        return group;
    }
    private int index(RadioGroup g) { return g.indexOfChild(g.findViewById(g.getCheckedRadioButtonId())); }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setResult(RESULT_CANCELED);
        int id = getIntent().getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID);
        android.appwidget.AppWidgetProviderInfo info = AppWidgetManager.getInstance(this).getAppWidgetInfo(id);
        if (info == null || !QuotaWidget.owns(this, info.provider)) { finish(); return; }
        content();
        heading("桌面小组件");
        note(body, "只更改当前组件。最多显示三家供应商；均不选择时跟随服务顺序。");
        heading("供应商");
        List<String> current = Prefs.widgetProviders(this, id);
        boolean custom = !current.isEmpty();
        RadioGroup mode = choices(new String[]{"跟随服务顺序", "自选供应商（最多 3 家）"}, custom ? 1 : 0);
        Map<String, CheckBox> boxes = new LinkedHashMap<>();
        boolean[] syncing = {false};
        Runnable sync = () -> {
            if (syncing[0]) return;
            syncing[0] = true;
            boolean customMode = index(mode) == 1;
            int count = 0;
            for (CheckBox box : boxes.values()) if (box.isChecked()) count++;
            for (CheckBox box : boxes.values())
                box.setEnabled(customMode && (box.isChecked() || count < 3));
            syncing[0] = false;
        };
        for (String provider : Quota.IDS) {
            LinearLayout option = box(body, true);
            option.setMinimumHeight(dp(48));
            logo(option, provider, 18);
            CheckBox check = new CheckBox(this);
            check.setText(Quota.label(provider));
            check.setTextColor(TEXT);
            check.setChecked(custom && current.contains(provider));
            check.setMinHeight(dp(48));
            check.setOnCheckedChangeListener((v, checked) -> {
                if (syncing[0]) return;
                int count = 0;
                for (CheckBox box : boxes.values()) if (box.isChecked()) count++;
                if (checked && count > 3) {
                    syncing[0] = true;
                    check.setChecked(false);
                    syncing[0] = false;
                    Toast.makeText(this, "最多选择三家供应商", Toast.LENGTH_SHORT).show();
                    sync.run();
                    return;
                }
                sync.run();
            });
            option.addView(check);
            stretch(check);
            boxes.put(provider, check);
        }
        mode.setOnCheckedChangeListener((group, checkedId) -> sync.run());
        sync.run();
        heading("周额度");
        SharedPreferences p = Prefs.prefs(this);
        RadioGroup perspective = choices(new String[]{"跟随应用 · " + Prefs.mode(Prefs.left(this)), "已用", "剩余"},
                !p.contains("left" + id) ? 0 : Prefs.left(this, id) ? 2 : 1);
        primary(button(body, "保存", () -> {
            int providerIndex = index(mode), perspectiveIndex = index(perspective);
            if (providerIndex == 1) {
                List<String> selected = new ArrayList<>();
                for (String provider : Quota.IDS) if (boxes.get(provider).isChecked()) selected.add(provider);
                if (selected.isEmpty()) {
                    Toast.makeText(this, "请至少选择一家供应商", Toast.LENGTH_SHORT).show();
                    return;
                }
                Prefs.setWidgetProviders(this, id, selected);
            } else {
                Prefs.setWidgetProviders(this, id, List.of());
            }
            SharedPreferences.Editor editor = p.edit();
            if (perspectiveIndex <= 0) editor.remove("left" + id);
            else editor.putBoolean("left" + id, perspectiveIndex == 2);
            editor.apply();
            Sync.load(this, () -> {
                QuotaWidget.updateAll(this);
                SyncJob.start(this);
                setResult(RESULT_OK, new Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id));
                finish();
            });
        }));
    }
}
