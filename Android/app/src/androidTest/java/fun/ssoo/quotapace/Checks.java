package fun.ssoo.quotapace;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.Instrumentation;
import android.content.Context;
import android.content.Intent;
import android.os.Bundle;
import android.text.method.PasswordTransformationMethod;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageButton;
import android.widget.RemoteViews;
import android.widget.TextView;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.util.List;

/** Runs only on a disposable emulator using synthetic responses. */
public final class Checks extends Instrumentation {
    private boolean preview, walletOnly, loadingOnly, geminiOnly;
    @Override public void onCreate(Bundle args) {
        preview = "true".equals(args.getString("preview"));
        walletOnly = "true".equals(args.getString("wallet"));
        loadingOnly = "true".equals(args.getString("loading"));
        geminiOnly = "true".equals(args.getString("gemini"));
        start();
    }

    // The disposable emulator uses only the synthetic responses below.
    private void capture(View v, String name) {
        if (!preview) return;
        android.graphics.Bitmap image = android.graphics.Bitmap.createBitmap(
                v.getWidth(), v.getHeight(), android.graphics.Bitmap.Config.ARGB_8888);
        v.draw(new android.graphics.Canvas(image));
        var path = new java.io.File(getTargetContext().getCacheDir(), "qp-" + name + ".png");
        try (var out = new java.io.FileOutputStream(path)) {
            check(image.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out), "render " + name);
        } catch (java.io.IOException e) { throw new AssertionError(e); }
        finally { image.recycle(); }
    }

    // Capture the system compositor as well as the view tree. A secure window
    // can still paint into View.draw() even though a normal screenshot is blank.
    private void systemScreenshot(Activity a, String name) {
        if (!preview) return;
        android.os.SystemClock.sleep(300);
        waitForIdleSync();
        android.graphics.Rect frame = new android.graphics.Rect();
        runOnMainSync(() -> {
            View content = a.findViewById(R.id.page);
            check(a.hasWindowFocus() && content.getGlobalVisibleRect(frame), "visible " + name);
            check((a.getWindow().getAttributes().flags & WindowManager.LayoutParams.FLAG_SECURE) == 0,
                    "screenshots blocked on " + name);
        });
        var image = getUiAutomation().takeScreenshot();
        check(image != null, "system screenshot " + name);
        if (image.getConfig() == android.graphics.Bitmap.Config.HARDWARE) {
            var source = image;
            image = source.copy(android.graphics.Bitmap.Config.ARGB_8888, false);
            source.recycle();
        }
        var path = new java.io.File(getTargetContext().getCacheDir(), "qp-system-" + name + ".png");
        try (var out = new java.io.FileOutputStream(path)) {
            int low = 255, high = 0;
            for (int y = frame.top + 4; y < frame.bottom - 4; y += 6)
                for (int x = frame.left + 4; x < frame.right - 4; x += 6) {
                    int value = android.graphics.Color.green(image.getPixel(x, y));
                    low = Math.min(low, value);
                    high = Math.max(high, value);
                }
            check(high - low > 80, "blank system capture on " + name);
            check(image.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, out), "write " + name);
        } catch (java.io.IOException e) { throw new AssertionError(e); }
        finally { image.recycle(); }
    }

    private void widgets(Context c, Store state) {
        var manager = android.appwidget.AppWidgetManager.getInstance(c);
        var installed = new java.util.HashMap<android.content.ComponentName, android.appwidget.AppWidgetProviderInfo>();
        for (var provider : manager.getInstalledProviders())
            if (provider.provider.getPackageName().equals(c.getPackageName())) installed.put(provider.provider, provider);
        check(installed.size() == 14 && QuotaWidget.PRESETS.length == installed.size(), "widget receiver count");
        for (var preset : QuotaWidget.PRESETS) runOnMainSync(() -> {
            var provider = installed.remove(preset.component(c));
            String name = c.getString(preset.label);
            check(provider != null && QuotaWidget.owns(c, provider.provider), "configure " + name);
            check(name.equals(provider.loadLabel(c.getPackageManager())), "launcher label " + name);
            check(provider.previewImage != 0 && provider.loadPreviewImage(c, 0) != null, "preview " + name);
            if (android.os.Build.VERSION.SDK_INT >= 31)
                check(name.endsWith(provider.targetCellWidth + "×" + provider.targetCellHeight), "grid " + name);
            int w = preset.width, h = preset.height;
            View view = QuotaWidget.render(c, state, 123, w, h).apply(c, new FrameLayout(c));
            float density = c.getResources().getDisplayMetrics().density;
            int width = Math.round(w * density), height = Math.round(h * density);
            view.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY));
            view.layout(0, 0, width, height);
            capture(view, "widget-" + name.substring(name.lastIndexOf(' ') + 1).replace('×', 'x'));
            ViewGroup rows = view.findViewById(R.id.rows);
            if (w >= 250 && h == 110) check(rows.getChildCount() == 3, "two-row grid needs three providers " + name);
            for (int i = 0; i < rows.getChildCount(); i++) {
                View row = rows.getChildAt(i);
                TextView amount = row.findViewById(R.id.amount);
                android.graphics.Rect bounds = new android.graphics.Rect();
                check(amount.getHeight() > 0 && amount.getWidth() > 0 && amount.getLocalVisibleRect(bounds)
                        && bounds.height() >= amount.getHeight() - 1 && amount.getLayout().getEllipsisCount(0) == 0,
                        "clipped value " + name);
                if (rows.getChildCount() > 1 && h >= 110) {
                    View track = row.findViewById(R.id.track);
                    check(track.getWidth() > 0 && amount.getLeft() - track.getRight() >= 3 * density,
                            "space between track and reading " + name);
                }
                check(row.hasOnClickListeners() && row.getContentDescription().toString().contains("已用"),
                        "widget row action " + name);
            }
        });
        check(installed.isEmpty(), "unlisted provider");
        runOnMainSync(() -> {
            Prefs.setWidgetProviders(c, 140, List.of("claude", "gemini"));
            check(Prefs.widgetProviders(c, 140).equals(List.of("claude", "gemini")), "custom widget selection");
            View two = QuotaWidget.render(c, state, 140, 250, 110).apply(c, new FrameLayout(c));
            check(((ViewGroup) two.findViewById(R.id.rows)).getChildCount() == 2, "custom two-provider widget");
            String content = text(two);
            check(content.contains("Claude") && content.contains("Gemini") && !content.contains("Codex"),
                    "custom providers replace service order");
            View small = QuotaWidget.render(c, state, 140, 150, 155).apply(c, new FrameLayout(c));
            check(((ViewGroup) small.findViewById(R.id.rows)).getChildCount() == 1
                    && text(small).contains("Claude") && !text(small).contains("Gemini"),
                    "small custom widget keeps the first selected provider");
            Prefs.prefs(c).edit().remove("providers140").putString("fixed140", "gemini").apply();
            check(Prefs.widgetProviders(c, 140).equals(List.of("gemini")), "legacy fixed provider migrates");
            Prefs.setWidgetProviders(c, 140, List.of());
            check(Prefs.widgetProviders(c, 140).isEmpty() && !Prefs.prefs(c).contains("fixed140"),
                    "auto mode clears fixed and custom choices");
            Prefs.prefs(c).edit().remove("providers140").remove("fixed140").apply();
        });
    }


    private String text(View v) {
        StringBuilder b = new StringBuilder();
        if (v instanceof TextView) b.append(((TextView) v).getText());
        if (v instanceof ViewGroup) {
            ViewGroup g = (ViewGroup) v;
            for (int i = 0; i < g.getChildCount(); i++) {
                View child = g.getChildAt(i);
                if (child.getVisibility() == View.VISIBLE) b.append(text(child));
            }
        }
        return b.toString();
    }

    private void check(boolean ok, String msg) {
        if (!ok) throw new AssertionError(msg);
    }

    private View find(View view, String label) {
        if (view instanceof TextView) {
            TextView t = (TextView) view;
            if (label.contentEquals(t.getText()) || label.equals(String.valueOf(t.getHint()))) return t;
        }
        if (view instanceof ViewGroup) {
            ViewGroup g = (ViewGroup) view;
            for (int i = 0; i < g.getChildCount(); i++) {
                View match = find(g.getChildAt(i), label);
                if (match != null) return match;
            }
        }
        return null;
    }

    private int buttons(View view, String label) {
        if (view instanceof Button button && label.contentEquals(button.getText())) return 1;
        int count = 0;
        if (view instanceof ViewGroup group) {
            for (int i = 0; i < group.getChildCount(); i++) count += buttons(group.getChildAt(i), label);
        }
        return count;
    }

    private void readOnlyMode(View decor) {
        check(buttons(decor, "已用") == 0 && buttons(decor, "剩余") == 0, "mode controls outside device settings");
        check(buttons(decor, "连接服务器") == 0 && buttons(decor, "删除服务器") == 0, "unexpected server action");
    }

    private View toolbarAction(Activity activity, String action) {
        ViewGroup actions = activity.findViewById(R.id.actions);
        for (int i = 0; i < actions.getChildCount(); i++) {
            View item = actions.getChildAt(i);
            if (!action.equals(item.getContentDescription())) continue;
            check(item.isEnabled() && item.isClickable() && action.equals(item.getTooltipText()), "toolbar action");
            check(item instanceof ImageButton icon && icon.getDrawable() != null
                    && icon.getScaleType() == ImageButton.ScaleType.CENTER, "toolbar icon at intrinsic size");
            if (item.isLaidOut()) {
                int size = Math.round(48 * item.getResources().getDisplayMetrics().density);
                check(item.getWidth() >= size && item.getHeight() >= size && item.getRight() <= actions.getWidth(),
                        "toolbar action clipped");
            }
            return item;
        }
        throw new AssertionError("missing toolbar action " + action);
    }

    private View detailHeader(Activity activity, String title, String up) {
        ViewGroup header = activity.findViewById(R.id.header);
        View arrow = header.getChildAt(0);
        check(arrow instanceof ImageButton && arrow.isShown() && arrow.isClickable()
                && up.equals(arrow.getContentDescription()), "missing leading back button to " + up);
        check(text(header).contains(title) && !text(header).contains("QuotaPace"), "detail title " + title);
        check(buttons(activity.getWindow().getDecorView(), "概览") == 0, "top-level tabs on a detail page");
        if (arrow.isLaidOut() && !header.isLayoutRequested()) {
            int dp48 = Math.round(48 * arrow.getResources().getDisplayMetrics().density);
            check(arrow.getLeft() < dp48 / 2 && arrow.getWidth() >= dp48 && arrow.getHeight() >= dp48,
                    "back geometry");
            TextView heading = activity.findViewById(R.id.brandName);
            check(heading.getLeft() >= arrow.getRight() && heading.getWidth() > 0
                    && heading.getLayout().getEllipsisCount(0) == 0
                    && heading.getLayout().getLineEnd(0) == heading.length(), "clipped detail heading");
        }
        return arrow;
    }

    private static int findStyle(android.text.style.StyleSpan[] spans, android.text.Spanned text, int at) {
        for (var span : spans) if (text.getSpanStart(span) <= at && at < text.getSpanEnd(span)) return span.getStyle();
        return -1;
    }
    private static Integer findInk(android.text.style.ForegroundColorSpan[] spans, android.text.Spanned text, int at) {
        for (var span : spans) if (text.getSpanStart(span) <= at && at < text.getSpanEnd(span)) return span.getForegroundColor();
        return null;
    }

    private void checkHidden(View view) {
        var node = view.createAccessibilityNodeInfo();
        String fields = "" + node.getText() + node.getContentDescription() + node.getHintText() + view.getTooltipText();
        if (android.os.Build.VERSION.SDK_INT >= 30) fields += node.getStateDescription();
        node.recycle();
        if (view instanceof TextView t) fields += "" + t.getText() + t.getHint();
        for (String fragment : new String[]{"@", "alexandra", "example.org", "private-", "Aster", "Beryl", "账号 A", "账号 B"})
            check(!fields.contains(fragment), "hidden identity exposed in UI or accessibility");
        if (view instanceof ViewGroup group)
            for (int i = 0; i < group.getChildCount(); i++) checkHidden(group.getChildAt(i));
    }

    private static final String ALICE = "alice@example.org";
    private static final String EMPTY = "{\"credits\":0,\"quantity\":0,\"expiries\":[]}";
    private static final String UNKNOWN = "{\"credits\":null,\"quantity\":null,\"expiries\":[]}";

    private String wallets(String a, String b, String total, boolean reverse) {
        String first = """
                {"accountKey":"private-key-A","email":"alice@example.org","plan":"Pro","windows":[
                {"period":"7d","usedPct":33,"rawUsedPct":33,"capPct":100},
                {"period":"5h","usedPct":20,"rawUsedPct":20,"capPct":100}],"wallet":%s}""".replace("%s", a);
        String second = """
                {"accountKey":"private-key-B","label":"账号 B","plan":"Plus","windows":[
                {"period":"7d","usedPct":64,"rawUsedPct":64,"capPct":100}],"wallet":%s}""".replace("%s", b);
        return "{\"id\":\"codex\",\"accounts\":[" + (reverse ? second + "," + first : first + "," + second)
                + "],\"wallet\":" + total + "}";
    }

    private View clickable(View parent, String label) {
        View v = find(parent, label);
        check(v != null, "missing clickable field: " + label);
        while (!v.isClickable()) v = (View) v.getParent();
        return v;
    }

    private void refreshWallet(MainActivity a, java.util.concurrent.atomic.AtomicReference<String> reply,
                               String next) throws Exception {
        reply.set(next);
        runOnMainSync(() -> toolbarAction(a, "同步读数").performClick());
        settle();
    }

    private void noPlaceholders(View view) {
        String all = text(view);
        for (String phrase : new String[]{"待核实", "已知", "未知", "0.00 Credits", "0.00 积分", "0 张重置卡",
                "重置卡 0 张", "Credit 余额", "部分账号的钱包数据缺失"})
            check(!all.contains(phrase), "asset placeholder: " + phrase);
    }

    private boolean assets(View row) {
        String all = text(row);
        return all.contains("Credits") || all.contains("积分") || all.contains("重置卡") || all.contains("到期");
    }

    private int clicks(View root) {
        int n = root.isClickable() ? 1 : 0;
        if (root instanceof ViewGroup group)
            for (int i = 0; i < group.getChildCount(); i++) n += clicks(group.getChildAt(i));
        return n;
    }

    private void accountWallets(Context c, Store seed, String summary, java.time.Instant now) throws Exception {
        String soon = now.plusSeconds(7200).toString();
        String expiry = Quota.when(soon) + " 到期";
        String full = """
                {"credits":12.50,"quantity":2,"expiries":["%s",null]}""".replace("%s", soon);
        String initial = wallets(full, EMPTY, full, false);
        var reply = new java.util.concurrent.atomic.AtomicReference<>(initial);
        Sync.state = Quota.JSON.fromJson(Quota.JSON.toJson(seed), Store.class);
        Sync.api = new Api((url, auth, body) -> new Api.Reply(200, switch (url.getPath()) {
            case "/v1/summary" -> summary.replace("\"status\":\"stale\"", "\"status\":\"ok\",\"observedAt\":\""
                    + now.minusSeconds(300) + "\",\"paceUsedPp\":-14,\"expectedUsedPct\":42");
            case "/v1/settings" -> SETTINGS;
            case "/v1/forecast" -> "{\"events\":[]}";
            case "/v1/pools/codex" -> reply.get();
            default -> throw new AssertionError(url.getPath());
        }));
        MainActivity a = (MainActivity) startActivitySync(new Intent(c, MainActivity.class)
                .putExtra("pool", "codex").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        settle();
        systemScreenshot(a, "codex");
        runOnMainSync(() -> {
            View first = clickable(a.body, ALICE);
            View second = clickable(a.body, "账号 B");
            check(text(first).contains("12.50 Credits重置卡 2 张" + expiry), "collapsed A must show its wallet below the track");
            check(!assets(second), "zero balance and zero cards must be absent");
            noPlaceholders(a.body);
            String all = text(a.body);
            check(clicks(a.body) == 2 && all.contains("重置卡" + ALICE + expiry)
                    && all.indexOf("Credits") == all.lastIndexOf("Credits"), "one list, dated cards always visible");
            check(find(a.body, "第 1 张到期") == null && !text(a.body).contains("private-key"), "collapsed details");
            TextView date = (TextView) find(first, expiry);
            int color = date.getCurrentTextColor();
            check(color == a.getColor(R.color.expiry) && color == ((TextView) find(a.body, expiry)).getCurrentTextColor(),
                    "urgent expiry must use orange in account and summary");
            int[] track = new int[2], balance = new int[2], end = new int[2];
            View progress = findTrack(first);
            progress.getLocationOnScreen(track);
            find(first, "12.50 Credits").getLocationOnScreen(balance);
            date.getLocationOnScreen(end);
            check(balance[1] >= track[1] + progress.getHeight(), "wallet above progress bar");
            // Latin and CJK fallback fonts can give these two views different heights.
            int balanceHeight = find(first, "12.50 Credits").getHeight();
            int offset = end[1] + date.getHeight() / 2 - (balance[1] + balanceHeight / 2);
            if (a.getResources().getConfiguration().screenWidthDp <= 320
                    && a.getResources().getConfiguration().fontScale >= 1.4f)
                check(end[1] >= balance[1] + balanceHeight, "narrow expiry should wrap below the balance");
            else if (!a.narrow()) check(Math.abs(offset) <= 1, "wallet fields should share the same center");
            for (String label : new String[]{"12.50 Credits", "重置卡 2 张", expiry}) {
                TextView t = (TextView) find(first, label);
                check(t.getLineCount() == 1 && t.getLayout().getEllipsisCount(0) == 0
                        && t.getLayout().getLineWidth(0) <= t.getWidth() + 1, "wallet clipped");
            }
            View widget = QuotaWidget.render(c, Sync.state, 123, 350, 300).apply(c, new FrameLayout(c));
            checkHidden(widget);
            check(!text(widget).contains("12.50") && !text(widget).contains("重置卡"), "wallet in widget");
        });
        runOnMainSync(() -> clickable(a.body, ALICE).performClick());
        settle();
        runOnMainSync(() -> {
            check(find(a.body, "第 1 张到期") != null && find(a.body, "第 2 张到期") == null
                    && !text(a.body).contains("未知"), "expanded dates");
            toolbarAction(a, "隐藏邮箱").performClick();
            checkHidden(a.getWindow().getDecorView());
        });
        systemScreenshot(a, "codex-expanded");
        runOnMainSync(() -> {
            selectMode(a, true);
            check(text(clickable(a.body, "账号 1")).contains("12.50 Credits重置卡 2 张" + expiry)
                    && find(a.body, "第 1 张到期") != null, "perspective changed wallet");
            selectMode(a, false);
            clickable(a.body, "账号 1").performClick();
        });
        settle();
        runOnMainSync(() -> {
            checkHidden(a.getWindow().getDecorView());
            check(text(a.body).contains("重置卡账号 1" + expiry) && clicks(a.body) == 2, "private owners");
        });
        systemScreenshot(a, "wallet");
        runOnMainSync(() -> {
            toolbarAction(a, "显示邮箱").performClick();
            check(text(a.body).contains(ALICE + expiry), "reveal owner");
            clickable(a.body, ALICE).performClick();
            toolbarAction(a, "隐藏邮箱").performClick();
        });
        refreshWallet(a, reply, wallets(EMPTY, full, full, false));
        runOnMainSync(() -> {
            checkHidden(a.getWindow().getDecorView());
            check(!assets(clickable(a.body, "账号 1"))
                    && text(clickable(a.body, "账号 2")).contains("12.50 Credits重置卡 2 张" + expiry)
                    && text(a.body).contains("重置卡账号 2" + expiry) && text(a.body).contains("12.50 积分")
                    && find(a.body, "第 1 张到期") == null, "swapped wallets");
        });
        systemScreenshot(a, "swapped");
        refreshWallet(a, reply, wallets(EMPTY, full, full, true));
        runOnMainSync(() -> {
            checkHidden(a.getWindow().getDecorView());
            check(find(a.body, "5 小时") != null && find(a.body, "第 1 张到期") == null
                    && text(a.body).contains("重置卡账号 1" + expiry), "reordered disclosure moved");
            Bundle saved = new Bundle();
            a.onSaveInstanceState(saved);
            check(!saved.getStringArrayList("expanded").toString().contains("private-key"), "key in saved state");
            toolbarAction(a, "显示邮箱").performClick();
            check(!assets(clickable(a.body, ALICE))
                    && text(clickable(a.body, "账号 B")).contains("12.50 Credits"), "reordered owners");
        });
        systemScreenshot(a, "reordered");
        String partial = full.replace("{", "{\"creditsPartial\":true,\"cardsPartial\":true,\"partial\":true,");
        refreshWallet(a, reply, wallets(UNKNOWN, full, partial, false));
        runOnMainSync(() -> {
            noPlaceholders(a.body);
            check(text(a.body).contains("12.50 积分2 张重置卡") && !assets(clickable(a.body, ALICE)), "partial totals");
        });
        systemScreenshot(a, "partial");
        refreshWallet(a, reply, wallets(UNKNOWN, UNKNOWN, UNKNOWN, false));
        runOnMainSync(() -> {
            noPlaceholders(a.body);
            check(!assets(a.body) && clicks(a.body) == 2, "all missing should omit asset UI");
        });
        systemScreenshot(a, "unknown");
        String secondDate = now.plusSeconds(172800).toString();
        String dated = full.replace("null", "\"" + secondDate + "\"");
        String cards = "{\"quantity\":1,\"expiries\":[\"" + soon + "\"]}";
        String later = cards.replace(soon, secondDate);
        refreshWallet(a, reply, wallets(later, cards, dated.replace("12.50", "0"), false));
        runOnMainSync(() -> {
            String all = text(a.body);
            check(!all.contains("积分") && !all.contains("Credits") && all.contains("重置卡账号 B" + expiry
                    + ALICE + Quota.when(secondDate) + " 到期"), "date order independent of account order");
        });
        systemScreenshot(a, "ordered");
        refreshWallet(a, reply, wallets(dated, EMPTY, dated, false));
        runOnMainSync(() -> check(find(a.body, "第 2 张到期") != null, "all dated cards in open account"));
        String credit = "{\"credits\":1.25,\"quantity\":0,\"expiries\":[]}";
        refreshWallet(a, reply, wallets(credit, EMPTY, credit, false));
        runOnMainSync(() -> check(text(a.body).contains("1.25 Credits") && !text(a.body).contains("重置卡"),
                "balance without cards"));
        String stale = full.replace(soon, now.minusSeconds(1).toString());
        refreshWallet(a, reply, wallets(stale, EMPTY, stale, false));
        runOnMainSync(() -> check(text(a.body).contains("1 张重置卡") && text(clickable(a.body, ALICE)).contains("重置卡 1 张")
                && find(a.body, "重置卡") == null && !text(a.body).contains("到期"), "undated count only"));
        refreshWallet(a, reply, "{}");
        runOnMainSync(() -> check(text(a.body).contains("明细同步失败") && text(a.body).contains("1 张重置卡")
                && !text(a.body).contains(expiry), "failed refresh must flag previous readings"));
        systemScreenshot(a, "stale");
        refreshWallet(a, reply, wallets("null", "null", full.replace("\"quantity\":2,", ""), false));
        runOnMainSync(() -> {
            check(!text(a.body).contains("Credits") && text(a.body).contains("12.50 积分2 张重置卡")
                    && text(a.body).contains("重置卡重置卡 1" + expiry) && !text(a.body).contains(ALICE + expiry),
                    "legacy dates without attributed owners");
            Sync.state.session.scopes.remove("detail");
        });
        refreshWallet(a, reply, initial);
        runOnMainSync(() -> {
            String content = text(a.body);
            check(content.contains("12.50 积分") && content.contains("重置卡 1" + expiry) && !content.contains(ALICE)
                    && !content.contains("账号 B") && !content.contains("Credits"), "wallet-only grant");
            Sync.state.session.scopes.add("detail");
            Sync.state.session.scopes.remove("wallet");
        });
        refreshWallet(a, reply, initial);
        runOnMainSync(() -> {
            String detail = text(a.body);
            check(!detail.contains("钱包") && !detail.contains("积分") && !detail.contains("重置卡")
                    && !detail.contains("Credits") && detail.contains(ALICE), "detail-only scope");
            a.finish();
        });
        waitForIdleSync();
        Sync.state = null;
        Vault.write(c, seed);
    }

    private void readingNotices(Context c, Store seed, java.time.Instant now) throws Exception {
        String observed = now.minusSeconds(420).toString();
        String soon = now.plusSeconds(7200).toString();
        String summary = """
                {"schemaVersion":1,"revision":"notices","generatedAt":"OBS","pools":[
                 {"id":"codex","period":"7d","status":"stale","issues":[],"reason":null,
                  "usedPct":0,"observedAt":"OBS","expectedUsedPct":13,"paceUsedPp":-13}]}
                """.replace("OBS", observed);
        String detail = """
                {"id":"codex","issues":[],"accounts":[{"label":"private-hint","observedAt":"OBS",
                 "failed":false,"cached":false,"issues":[],"windows":[
                 {"period":"5h","status":"unused","rawUsedPct":0,"usedPct":0,"capPct":80,
                  "expectedUsedPct":null,"resetAt":null,"issues":[]},
                 {"period":"7d","status":"ok","rawUsedPct":0,"usedPct":0,"capPct":80,
                  "expectedUsedPct":25,"resetAt":"SOON","issues":[]}]}]}
                """.replace("OBS", observed).replace("SOON", soon);
        var reply = new java.util.concurrent.atomic.AtomicReference<>(detail);
        var weekly = new java.util.concurrent.atomic.AtomicReference<>(summary);
        var http = new java.util.concurrent.atomic.AtomicInteger(200);
        Sync.state = Quota.JSON.fromJson(Quota.JSON.toJson(seed), Store.class);
        Sync.api = new Api((url, auth, body) -> switch (url.getPath()) {
            case "/v1/summary" -> new Api.Reply(200, weekly.get());
            case "/v1/pools/codex" -> new Api.Reply(http.get(), reply.get());
            case "/v1/settings" -> new Api.Reply(200, SETTINGS);
            case "/v1/forecast" -> new Api.Reply(200, "{\"events\":[]}");
            default -> throw new AssertionError(url.getPath());
        });
        MainActivity a = (MainActivity) startActivitySync(new Intent(c, MainActivity.class)
                .putExtra("pool", "codex").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        settle();
        runOnMainSync(() -> {
            toolbarAction(a, "隐藏邮箱").performClick();
            clickable(a.body, "账号 1").performClick();
            String all = text(a.body);
            check(all.contains("5 小时已用0%尚未使用") && !all.contains("读数延迟") && !all.contains("重置 —"),
                    "show real zero as unused without a reset placeholder");
            check(!findTrack((View) find(a.body, "5 小时").getParent()).getContentDescription().toString().contains("匀速"),
                    "do not announce an unused pace");
            check(all.contains(Quota.when(soon) + " 重置") && all.contains("−13%") && all.contains("暂无消耗"),
                    "weekly reset, pace and empty calendar");
            checkHidden(a.body);
            View widget = QuotaWidget.render(c, Sync.state, 123, 350, 300).apply(c, new FrameLayout(c));
            check(!text(widget).contains("重置 —") && !text(widget).contains("读数延迟"), "quiet widget");
        });
        systemScreenshot(a, "unused");
        runOnMainSync(() -> {
            selectMode(a, true);
            check(text(a.body).contains("5 小时剩余100%尚未使用"), "unused remaining");
            selectMode(a, false);
        });
        settle();
        String missing = detail.replace("\"status\":\"unused\",\"rawUsedPct\":0,\"usedPct\":0",
                "\"status\":\"partial\",\"rawUsedPct\":12,\"usedPct\":15");
        refreshWallet(a, reply, missing);
        runOnMainSync(() -> {
            String all = text(a.body);
            String problem = "未返回重置时间，暂时无法计算配速";
            check(all.contains("5 小时已用12%" + problem) && all.indexOf(problem) == all.lastIndexOf(problem)
                    && all.contains("−13%") && !all.contains("部分缺失"), "only explain the affected window");
        });
        systemScreenshot(a, "missing-reset");
        refreshWallet(a, reply, detail.replace("\"failed\":false", "\"failed\":true"));
        runOnMainSync(() -> check(text(a.body).contains("刷新失败") && text(a.body).contains("沿用")
                && text(a.body).contains("分钟前的读数") && !text(a.body).contains("尚未使用"), "retained reading"));
        String login = "来源登录失效，请在服务器重新登录";
        weekly.set(summary.replace("\"usedPct\":0", "\"usedPct\":null").replace("\"issues\":[],\"reason\":null",
                "\"issues\":[{\"code\":\"login_required\",\"message\":\"" + login + "\",\"actionRequired\":true,"
                        + "\"affects\":[\"freshness\"]}],\"reason\":\"" + login + "\""));
        refreshWallet(a, reply, "{\"id\":\"codex\",\"accounts\":[]}");
        runOnMainSync(() -> {
            String all = text(a.body);
            check(all.contains(login) && all.indexOf(login) == all.lastIndexOf(login) && !all.contains("暂无读数")
                    && !all.contains("暂无消耗") && all.contains("无法预测"), "source login, no duplicate and missing data");
            View widget = QuotaWidget.render(c, Sync.state, 123, 350, 300).apply(c, new FrameLayout(c));
            check(text(widget).contains("登录失效") && !text(widget).contains(login), "compact, private widget status");
        });
        http.set(403);
        refreshWallet(a, reply, detail);
        runOnMainSync(() -> check(text(a.body).contains("明细权限") && Sync.state.session != null,
                "permission denial cannot drop session"));
        http.set(401);
        refreshWallet(a, reply, detail);
        runOnMainSync(() -> {
            check(text(a.root).contains("设备授权已失效") && Sync.state.session == null, "device revocation");
            a.finish();
        });
        waitForIdleSync();
        Sync.state = null;
        Vault.write(c, seed);
    }

    private View findTrack(View root) {
        if (root instanceof Track) return root;
        if (root instanceof ViewGroup group) for (int i = 0; i < group.getChildCount(); i++) {
            View track = findTrack(group.getChildAt(i));
            if (track != null) return track;
        }
        return null;
    }

    private void providerEntry(View root, String label, String secondary) {
        View card = clickable(root, label);
        check(clickable(root, secondary) == card && clicks(card) == 1 && card.isFocusable(),
                "single accessible provider target: " + label);
        check(card.getBackground() instanceof android.graphics.drawable.RippleDrawable
                && countViews(card, android.widget.ImageView.class) == 2, "one provider chevron and ripple");
        var node = card.createAccessibilityNodeInfo();
        check(node.isClickable() && node.getContentDescription() != null
                && node.getContentDescription().toString().contains(secondary)
                && node.getContentDescription().toString().contains(label), "complete provider announcement");
        node.recycle();
    }

    private void pressField(View parent, String label) {
        int[] point = new int[2];
        runOnMainSync(() -> {
            View target = find(parent, label);
            android.graphics.Rect visible = new android.graphics.Rect();
            check(target.getGlobalVisibleRect(visible), "tap target visible: " + label);
            point[0] = visible.centerX();
            point[1] = visible.centerY();
        });
        long down = android.os.SystemClock.uptimeMillis();
        for (int action : new int[]{android.view.MotionEvent.ACTION_DOWN, android.view.MotionEvent.ACTION_UP}) {
            var event = android.view.MotionEvent.obtain(down, android.os.SystemClock.uptimeMillis(), action,
                    point[0], point[1], 0);
            event.setSource(android.view.InputDevice.SOURCE_TOUCHSCREEN);
            sendPointerSync(event);
            event.recycle();
            if (action == android.view.MotionEvent.ACTION_DOWN) android.os.SystemClock.sleep(135);
        }
    }

    private void claudeResets(MainActivity a, boolean left) {
        String all = text(a.body);
        String sign = left ? "+" : "-";
        int common = all.indexOf("通用 · 未来 7 天自然重置");
        int fable = all.indexOf("Fable · 未来 7 天自然重置");
        check(common > all.indexOf("账号用量") && fable > common && all.substring(common, fable).contains(sign + "17%")
                && !all.substring(common).contains(sign + "9%") && all.substring(fable).contains(sign + "8%")
                && all.indexOf(sign + "20%", fable) > all.indexOf(sign + "8%", fable)
                && !all.contains(sign + "77%") && !all.contains(sign + "88%"), "separate ordered seven-day series");
        for (String gain : new String[]{"17%", "8%", "20%"})
            check(((TextView) find(a.body, sign + gain)).getCurrentTextColor() == a.TEXT, "neutral recovery");
        check(((TextView) find(a.body, left ? "−14%" : "+14%")).getCurrentTextColor() == a.RED
                && ((TextView) find(a.body, left ? "+26%" : "−26%")).getCurrentTextColor() == a.GREEN,
                "pace direction and color");
    }

    private void emailPrivacy(Context c) throws Exception {
        MainActivity activity = (MainActivity) startActivitySync(new Intent(c, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        settle();
        systemScreenshot(activity, "overview");
        var prefs = Prefs.prefs(c).getAll();
        runOnMainSync(() -> {
            View root = activity.getWindow().getDecorView();
            toolbarAction(activity, "隐藏邮箱").performClick();
            providerEntry(root, "Claude", "Fable");
            providerEntry(root, "Codex", "314.00 积分");
        });
        pressField(activity.body, "Fable");
        settle();
        systemScreenshot(activity, "claude");
        runOnMainSync(() -> {
            View root = activity.getWindow().getDecorView();
            detailHeader(activity, "Claude 详情", "返回概览");
            check(find(root, "账号 1") != null && find(root, "账号 2") != null && clicks(activity.body) == 2,
                    "one merged account list");
            claudeResets(activity, false);
            clickable(root, "账号 2").performClick();
            String all = text(root);
            check(all.contains("通用周额度") && !all.contains("实际可用") && all.contains("5 小时")
                    && all.contains("已用0%") && all.contains("已用62%") && all.contains("7 天") && all.contains("Fable 周")
                    && all.contains("倍率 2×") && all.contains("倍率 5×") && all.contains("倍率 1.5×")
                    && all.contains("匀速应使用 88%") && all.contains("更新于") && all.contains("分钟前"),
                    "all periods, weights, effective Fable and observation");
            for (var w : Sync.state.detail("claude", System.currentTimeMillis()).accounts.get(1).windows)
                check(all.contains(Quota.when(w.resetAt) + " 重置"), "window reset");
            checkHidden(root);
        });
        settle();
        systemScreenshot(activity, "hidden");
        runOnMainSync(() -> {
            detailHeader(activity, "Claude 详情", "返回概览");
            capture(activity.findViewById(R.id.screen), "fable");
            selectMode(activity, true);
            claudeResets(activity, true);
            selectMode(activity, false);
        });
        settle();
        runOnMainSync(() -> {
            toolbarAction(activity, "同步读数").performClick();
            toolbarAction(activity, "显示邮箱");
            checkHidden(activity.getWindow().getDecorView());
        });
        settle();
        ActivityMonitor monitor = addMonitor(MainActivity.class.getName(), null, false);
        runOnMainSync(activity::recreate);
        Activity recreated = monitor.waitForActivityWithTimeout(10000);
        removeMonitor(monitor);
        check(recreated != null && recreated != activity, "activity recreation");
        settle();
        runOnMainSync(() -> {
            View root = recreated.getWindow().getDecorView();
            check(find(root, "账号 2") != null && find(root, "Fable 周") != null, "expanded Fable after recreation");
            checkHidden(root);
            View eye = toolbarAction(recreated, "显示邮箱");
            eye.performClick();
            check(find(root, "Beryl  private-fable@example.org") != null && find(root, "Fable 周") != null, "reveal Fable");
            check(eye == toolbarAction(recreated, "隐藏邮箱"), "keep the focused toolbar button attached");
            eye.performClick();
            checkHidden(root);
            detailHeader(recreated, "Claude 详情", "返回概览").performClick();
            brand(recreated);
            find(root, "重置").performClick();
            toolbarAction(recreated, "显示邮箱");
            check(prefs.equals(Prefs.prefs(c).getAll()), "session visibility must not edit preferences");
            recreated.finish();
        });
        waitForIdleSync();
    }

    private void syncAndTabs(MainActivity a) throws Exception {
        Api normal = Sync.api;
        java.util.concurrent.CountDownLatch hold = new java.util.concurrent.CountDownLatch(1);
        Sync.api = new Api((url, auth, body) -> {
            try { hold.await(60, java.util.concurrent.TimeUnit.SECONDS); }
            catch (InterruptedException ex) { throw new java.io.IOException(ex); }
            throw new java.io.IOException("offline");
        });
        View[] stable = new View[3];
        try {
            runOnMainSync(() -> {
                stable[0] = a.scroll;
                stable[1] = find(a.root, "概览");
                stable[2] = toolbarAction(a, "同步读数");
                stable[2].performClick();
                check(stable[0] == a.scroll && stable[1] == find(a.root, "概览") && stable[2].isAttachedToWindow(),
                        "refresh detached the reading surface");
                check(!stable[2].isEnabled() && find(a.body, "72%") != null, "refresh should keep the readings");
                check(stable[2].getRotation() == 0, "instant sync flashed");
            });
            // Observe animation progress on real frames even on a loaded test host.
            long end = android.os.SystemClock.uptimeMillis() + 4500;
            boolean[] moved = new boolean[1];
            do {
                android.os.SystemClock.sleep(90);
                runOnMainSync(() -> moved[0] = stable[2].getRotation() != 0);
            } while (android.animation.ValueAnimator.areAnimatorsEnabled() && !moved[0]
                    && android.os.SystemClock.uptimeMillis() < end);
            runOnMainSync(() -> {
                check("同步中".contentEquals(stable[2].getContentDescription()), "slow sync accessible state");
                if (android.animation.ValueAnimator.areAnimatorsEnabled())
                    check(moved[0], "slow sync does not animate");
                else check(stable[2].getRotation() == 0, "motion disabled");
                capture(a.findViewById(R.id.screen), "sync");
            });
        } finally { hold.countDown(); }
        settle();
        Sync.api = normal;
        runOnMainSync(() -> {
            check(stable[2] == toolbarAction(a, "同步读数") && stable[2].getRotation() == 0, "sync never settled");
            View retry = find(a.body, "重试");
            check(retry != null && find(a.body, "72%") != null, "retry with cached values");
            capture(a.findViewById(R.id.screen), "offline");
            retry.performClick();
        });
        settle();
        runOnMainSync(() -> {
            check(find(a.body, "重试") == null && !text(a.body).contains("重置 —"), "recovered without empty metadata");
            find(a.root, "重置").performClick();
        });
        settle();
        android.os.SystemClock.sleep(260);
        runOnMainSync(() -> {
            capture(a.findViewById(R.id.screen), "resets");
            find(a.root, "概览").performClick();
        });
        settle();
        runOnMainSync(() -> checkSelection(a, "概览"));
    }

    private void checkSelection(MainActivity a, String selected) {
        for (String label : new String[]{"概览", "重置", "设置"}) {
            Button item = (Button) find(a.root, label);
            boolean active = label.equals(selected);
            check(item.isSelected() == active && item.getCurrentTextColor() == (active ? a.BLUE : a.MUTED),
                    "one active tab: " + label);
            check(item.getMinimumHeight() >= a.dp(48), "tab target");
            check(item.getBackground() instanceof android.graphics.drawable.RippleDrawable,
                    "device-dependent tab background: " + label);
            var image = android.graphics.Bitmap.createBitmap(120, 72, android.graphics.Bitmap.Config.ARGB_8888);
            var bg = item.getBackground();
            var bounds = bg.copyBounds();
            try {
                bg.setBounds(0, 0, 120, 72);
                item.setPressed(true);
                item.setPressed(false);
                bg.jumpToCurrentState();
                bg.draw(new android.graphics.Canvas(image));
                check(android.graphics.Color.alpha(image.getPixel(60, 36)) == 0, "resting tab has a fill");
            } finally { bg.setBounds(bounds); image.recycle(); }
        }
    }

    private void verifyPinned(MainActivity a, String provider) {
        View arrow = detailHeader(a, provider + " 详情", "返回概览");
        int[] y = new int[2], p = new int[2];
        arrow.getLocationOnScreen(y);
        a.scroll.getLocationOnScreen(p);
        check(y[1] + arrow.getHeight() <= p[1] && arrow.isShown() && !a.scroll.canScrollVertically(1),
                "pinned header and bottom of list");
        var end = a.body.getChildAt(a.body.getChildCount() - 1);
        end.getLocationOnScreen(y);
        check(y[1] >= p[1] && y[1] + end.getHeight() <= p[1] + a.scroll.getHeight(), "last event obscured");
    }

    private void returnToScrollPosition(Context c) throws Exception {
        MainActivity a = (MainActivity) startActivitySync(new Intent(c, MainActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        settle();
        syncAndTabs(a);
        // A short viewport makes the overview scroll even on a large emulator.
        runOnMainSync(() -> {
            var params = a.root.getLayoutParams();
            ((android.widget.LinearLayout.LayoutParams) params).weight = 0;
            params.height = a.dp(310);
            a.root.setLayoutParams(params);
        });
        waitForIdleSync();
        runOnMainSync(() -> {
            checkSelection(a, "概览");
            a.scroll.scrollTo(0, 75);
            find(a.root, "重置").performClick();
        });
        settle();
        runOnMainSync(() -> find(a.root, "概览").performClick());
        settle();
        runOnMainSync(() -> {
            check(a.scroll.getScrollY() == 75, "switching tabs lost overview position");
            a.scroll.scrollTo(0, 60);
            check(a.scroll.getScrollY() == 60, "scroll fixture");
            clickable(a.body, "Claude").performClick();
            detailHeader(a, "Claude 详情", "返回概览");
            clickable(a.body, "private-first").performClick();
            clickable(a.body, "Beryl  private-fable@example.org").performClick();
            check(find(a.body, "暂无窗口") != null && find(a.body, "Fable 周") != null, "both accounts expanded");
        });
        settle();
        runOnMainSync(() -> {
            a.scroll.fullScroll(View.FOCUS_DOWN);
            a.scroll.scrollTo(0, a.body.getHeight());
        });
        settle();
        runOnMainSync(() -> {
            check(a.scroll.getScrollY() > a.scroll.getHeight(), "long scroll fixture");
            verifyPinned(a, "Claude");
            toolbarAction(a, "同步读数").performClick();
        });
        settle();
        runOnMainSync(() -> {
            check(find(a.body, "暂无窗口") != null && find(a.body, "Fable 周") != null, "disclosures after sync");
            verifyPinned(a, "Claude");
        });
        sendKeyDownUpSync(android.view.KeyEvent.KEYCODE_BACK);
        settle();
        runOnMainSync(() -> {
            brand(a);
            check(a.scroll.getScrollY() == 60 && find(a.root, "概览").isSelected(),
                    "overview scroll after system back: " + a.scroll.getScrollY());
        });
        if (android.os.Build.VERSION.SDK_INT >= 29) delayedLayoutOnReturn(a);
        runOnMainSync(a::finish);
        waitForIdleSync();
    }

    @android.annotation.TargetApi(29)
    private void delayedLayoutOnReturn(MainActivity a) throws Exception {
        runOnMainSync(() -> {
            a.scroll.scrollTo(0, 90);
            check(a.scroll.getScrollY() == 90, "second scroll fixture");
            a.go(0, "codex");
        });
        settle();
        // Hold layout for one message loop to exercise returning before the new list is measured.
        runOnMainSync(() -> {
            a.root.suppressLayout(true);
            detailHeader(a, "Codex 详情", "返回概览").performClick();
        });
        try {
            settle();
            runOnMainSync(() -> check(!a.scroll.isLaidOut(), "expected deferred list layout"));
        } finally {
            runOnMainSync(() -> a.root.suppressLayout(false));
        }
        settle();
        runOnMainSync(() -> {
            brand(a);
            check(a.scroll.isLaidOut() && a.scroll.getScrollY() == 90,
                    "overview scroll after delayed layout: " + a.scroll.getScrollY());
        });
    }

    // Read the actual size chooser without placing a widget on the test launcher.
    @android.annotation.TargetApi(29)
    private void verifyPicker(Activity activity) {
        View decor = activity.getWindow().getDecorView();
        View add = find(decor, "＋ 添加桌面小组件");
        if (!android.appwidget.AppWidgetManager.getInstance(activity).isRequestPinAppWidgetSupported()) {
            check(add == null && text(decor).contains("长按桌面空白处"), "picker fallback");
            return;
        }
        check(add != null && add.performClick(), "size picker button");
        for (View window : android.view.inspector.WindowInspector.getGlobalWindowViews()) {
            if (find(window, "选择小组件尺寸") == null) continue;
            android.widget.ListView choices = pickerList(window);
            check(choices != null && choices.getCount() == 14, "size picker count");
            for (int i = 0; i < choices.getCount(); i++)
                check(activity.getString(QuotaWidget.PRESETS[i].label).equals(choices.getItemAtPosition(i)),
                        "size picker label " + i);
            for (int i = 0; i < choices.getCount(); i++) {
                View row = choices.getAdapter().getView(i, null, choices);
                check(countViews(row, android.widget.ImageView.class) == 1 && countViews(row, TextView.class) >= 2,
                        "preview and description for " + i);
            }
            find(window, "取消").performClick();
            return;
        }
        throw new AssertionError("missing size picker");
    }

    private android.widget.ListView pickerList(View v) {
        if (v instanceof android.widget.ListView list) return list;
        if (v instanceof ViewGroup group) for (int i = 0; i < group.getChildCount(); i++) {
            android.widget.ListView list = pickerList(group.getChildAt(i));
            if (list != null) return list;
        }
        return null;
    }

    private void selectMode(MainActivity activity, boolean left) {
        View decor = activity.getWindow().getDecorView();
        View settings = find(decor, "设置");
        if (settings == null) {
            ViewGroup actions = decor.findViewById(R.id.actions);
            settings = actions.getChildAt(actions.getChildCount() - 1);
            check("设置".equals(settings.getContentDescription()), "detail settings action");
        }
        settings.performClick();
        find(decor, "本机显示").performClick();
        check(buttons(decor, "已用") == 1 && buttons(decor, "剩余") == 1, "one perspective selector");
        check(find(decor, Prefs.mode(Prefs.left(getTargetContext()))).isSelected(), "saved selection");
        find(decor, Prefs.mode(left)).performClick();
        check(find(decor, Prefs.mode(left)).isSelected() && !find(decor, Prefs.mode(!left)).isSelected(), "selection changed");
        check(Prefs.left(getTargetContext()) == left, "perspective saved");
        check(find(decor, "完成") == null && find(decor, "本机设置") == null && find(decor, "服务器设置") == null,
                "settings use native back without redundant chrome");
        activity.back();
        readOnlyMode(decor);
    }

    private int countViews(View view, Class<?> type) {
        if (type.isInstance(view)) return 1;
        int count = 0;
        if (view instanceof ViewGroup group) {
            for (int i = 0; i < group.getChildCount(); i++) count += countViews(group.getChildAt(i), type);
        }
        return count;
    }

    private void settle() throws Exception {
        for (int round = 0; round < 8; round++) {
            Sync.await();
            waitForIdleSync();
            if (!Sync.busy()) return;
        }
        throw new AssertionError("sync did not settle");
    }

    private void brand(Activity activity) {
        android.widget.ImageView logo = activity.findViewById(R.id.logo);
        TextView name = activity.findViewById(R.id.brandName);
        check(logo.getDrawable() != null && logo.isShown() && name.isShown()
                && "QuotaPace".contentEquals(name.getText()), "brand");
        if (logo.isLaidOut()) check(logo.getRight() <= name.getLeft(), "logo precedes name");
    }

    private static final String EMAIL = "alexandra.verylongaccountname.for.android.detail.123456789@example.org";
    private static final String PLAN = "Pro Annual · Enterprise Development Team International Subscription";
    private static final String SETTINGS = """
            {"revision":"ui-1","sources":[{"id":"local","name":"本机 Magpie","url":"http://127.0.0.1:3425","prefix":"",
            "enabled":true,"providers":["claude","codex"],"hasKey":false}],
            "geminiEnabled":true,"geminiCaps":{"5h":80,"7d":null},"refresh":{"staleMinutes":30}}
            """;

    private <T extends View> T control(View parent, String description, Class<T> type) {
        var matches = new java.util.ArrayList<View>();
        parent.findViewsWithText(matches, description, View.FIND_VIEWS_WITH_CONTENT_DESCRIPTION);
        for (View match : matches) if (type.isInstance(match) && description.equals(match.getContentDescription()))
            return type.cast(match);
        throw new AssertionError("missing control: " + description);
    }

    private void geminiAccounts(Context c, Store seed, String summary) throws Exception {
        JsonObject settings = JsonParser.parseString(SETTINGS).getAsJsonObject();
        var accounts = new com.google.gson.JsonArray();
        settings.add("geminiAccounts", accounts);
        accounts.add(JsonParser.parseString("""
                {"id":"native","name":"原生 agy","enabled":true,"plan":"pro","caps":{"5h":60,"7d":null},"state":"ready"}
                """));
        String[] states = {"pending", "missing", "empty", "unsafe", "auth", "unavailable", "duplicate", "future", "disabled"};
        for (int i = 0; i < 32; i++) {
            JsonObject row = JsonParser.parseString("""
                    {"enabled":false,"plan":"unknown","caps":{"5h":null,"7d":null}}
                    """).getAsJsonObject();
            row.addProperty("id", "agys:Team" + i);
            row.addProperty("name", "agys / Team" + i);
            row.addProperty("state", i < states.length ? states[i] : "disabled");
            accounts.add(row);
        }
        var writes = new java.util.concurrent.atomic.AtomicInteger();
        String last = "agys / Work";
        accounts.add(JsonParser.parseString("""
                {"id":"agys:Work","name":"agys / Work","enabled":false,"plan":"unknown","caps":{"5h":null,"7d":42.5},"state":"changed"}
                """));
        Sync.state = Quota.JSON.fromJson(Quota.JSON.toJson(seed), Store.class);
        Sync.api = new Api((url, auth, body) -> new Api.Reply(200, switch (url.getPath()) {
            case "/v1/summary" -> summary;
            case "/v1/forecast" -> "{\"events\":[]}";
            case "/v1/pools/gemini" -> """
                    {"id":"gemini","accounts":[{"label":"示例甲","accountKey":"a","windows":[
                    {"period":"7d","usedPct":50,"rawUsedPct":30,"capPct":60}]},
                    {"label":"示例乙","accountKey":"b","windows":[{"period":"7d","usedPct":0,"rawUsedPct":0}]}]}
                    """;
            case "/v1/settings" -> {
                if (body != null) {
                    JsonObject request = JsonParser.parseString(body).getAsJsonObject();
                    if (writes.incrementAndGet() == 1) {
                        check(request.equals(JsonParser.parseString("""
                                {"action":"geminiAccount","revision":"ui-1","id":"agys:Work","enabled":true,
                                 "plan":"ultra-20x","caps":{"5h":62.5,"7d":null}}
                                """)), "post only the edited account, both caps explicit");
                        JsonObject work = accounts.get(accounts.size() - 1).getAsJsonObject();
                        for (String key : new String[]{"enabled", "plan", "caps"}) work.add(key, request.get(key));
                        work.addProperty("state", "pending");
                        settings.addProperty("revision", "ui-2");
                    } else {
                        check(request.equals(JsonParser.parseString("""
                                {"action":"gemini","revision":"ui-2","enabled":false}
                                """)), "master switch remains independent");
                        settings.addProperty("geminiEnabled", false);
                        settings.add("geminiAccounts", new com.google.gson.JsonArray());
                    }
                }
                yield settings.toString();
            }
            default -> throw new AssertionError(url.getPath());
        }));
        MainActivity a = (MainActivity) startActivitySync(new Intent(c, MainActivity.class)
                .putExtra("pool", "gemini").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        settle();
        runOnMainSync(() -> {
            check(text(clickable(a.body, "示例甲")).contains("已用30%") && text(clickable(a.body, "示例乙")).contains("已用0%"),
                    "Gemini uses existing multi-account raw quota rows");
            toolbarAction(a, "设置").performClick();
            find(a.root, "来源").performClick();
        });
        settle();
        runOnMainSync(() -> {
            check(find(a.body, "管理账号") != null && find(a.body, "上限") == null
                    && countViews(a.body, android.widget.Switch.class) == 2, "account management replaces only legacy caps");
            find(a.body, "管理账号").performClick();
            String list = text(a.body);
            check(list.contains("原生 agy") && list.contains("Pro") && list.contains("60%") && !list.contains("agys:"),
                    "Gemini names, plan and caps, no internal IDs");
            for (String label : new String[]{"就绪", "等待采集", "未找到账号", "账号为空", "配置不安全", "登录失效",
                    "暂不可用", "账号重复", "状态未知", "已关闭", "账号已变化，请确认后重新开启"})
                check(list.contains(label), "missing Gemini state " + label);
        });
        settle();
        systemScreenshot(a, "gemini-accounts");
        runOnMainSync(() -> a.scroll.scrollTo(0, a.body.getHeight()));
        waitForIdleSync();
        runOnMainSync(() -> {
            android.graphics.Rect visible = new android.graphics.Rect();
            View row = clickable(a.body, last);
            check(a.scroll.getScrollY() > 0 && row.getGlobalVisibleRect(visible) && visible.height() == row.getHeight(),
                    "last Gemini account fully reachable");
        });
        android.os.SystemClock.sleep(230);
        pressField(a.body, last);
        settle();
        systemScreenshot(a, "gemini-editor");
        runOnMainSync(() -> {
            check(text(a.body).contains(last) && text(a.body).contains("重新开启") && text(a.body).contains("留空"),
                    "confirm the changed account and explain blank limits");
            var enabled = control(a.body, "启用账号", android.widget.Switch.class);
            var plan = control(a.body, "套餐", android.widget.Spinner.class);
            EditText shortCap = control(a.body, "5 小时额度（%）", EditText.class);
            EditText weekCap = control(a.body, "每周额度（%）", EditText.class);
            check(!enabled.isChecked() && plan.getSelectedItemPosition() == 0 && shortCap.length() == 0
                    && "42.5".contentEquals(weekCap.getText()), "own values without legacy or native caps");
            check((shortCap.getInputType() & android.text.InputType.TYPE_MASK_CLASS) == android.text.InputType.TYPE_CLASS_NUMBER,
                    "decimal number keyboard");
            String[] labels = {"未知", "Pro", "Ultra", "Ultra 5×", "Ultra 20×"};
            for (int i = 0; i < labels.length; i++) check(labels[i].equals(plan.getItemAtPosition(i).toString()), "plan " + i);
            enabled.performClick();
            plan.setSelection(4);
            a.back();
            check(a.panel.discard != null && a.panel.discard.isShowing(), "account edits prompt on back");
            a.panel.discard.getButton(AlertDialog.BUTTON_NEGATIVE).performClick();
            shortCap.setText("101");
            find(a.body, "保存").performClick();
            check(shortCap.getError() != null && writes.get() == 0, "invalid account cap blocked locally");
            shortCap.setText("62.5");
            weekCap.setText("");
            find(a.body, "保存").performClick();
        });
        settle();
        runOnMainSync(() -> {
            View row = clickable(a.body, last);
            check(writes.get() == 1 && text(row).contains("等待采集") && text(row).contains("Ultra 20×")
                    && text(row).contains("62.5%") && !text(row).contains("42.5%"), "saved row from server");
            check(row.getGlobalVisibleRect(new android.graphics.Rect()), "return to edited row");
            row.performClick();
            check(control(a.body, "启用账号", android.widget.Switch.class).isChecked()
                    && control(a.body, "每周额度（%）", EditText.class).length() == 0, "reopen saved row");
            find(a.body, "取消").performClick();
            check(find(a.body, "原生 agy") != null && a.panel.discard == null, "cancel returns to account list");
            a.back();
            check(find(a.body, "管理账号") != null, "native back returns to sources");
            control(a.body, "Gemini CLI", android.widget.Switch.class).performClick();
        });
        settle();
        runOnMainSync(() -> {
            check(writes.get() == 2 && !control(a.body, "Gemini CLI", android.widget.Switch.class).isChecked()
                    && find(a.body, "上限") == null, "empty list still supersedes legacy caps");
            find(a.body, "管理账号").performClick();
            check(text(a.body).contains("暂未发现") && countViews(a.body, EditText.class) == 0, "empty account list");
            a.finish();
        });
        waitForIdleSync();
        Sync.state = null;
        Vault.write(c, seed);
    }

    private void checkLoading(MainActivity a, String label, String name) {
        android.os.SystemClock.sleep(350);
        waitForIdleSync();
        systemScreenshot(a, name);
        runOnMainSync(() -> {
            View loader = a.body.getChildAt(a.body.getChildCount() - 1);
            check(loader != null && label.equals(loader.getContentDescription()) && loader.getAlpha() > 0,
                    "missing " + label);
            int delta = loader.getTop() + loader.getBottom() - a.scroll.getHeight();
            android.util.Log.i("QuotaPaceChecks", name + " top=" + loader.getTop() + " bottom="
                    + loader.getBottom() + " viewport=" + a.scroll.getHeight());
            if (loader.getHeight() <= a.scroll.getHeight() - 2 * a.body.getPaddingTop())
                check(Math.abs(delta) <= 2, name + " center offset " + delta / 2f + "px");
            else check(loader.getTop() >= 0 && a.scroll.canScrollVertically(1), "short viewport");
        });
    }

    private void checkAbout(Activity activity) {
        try {
            var info = activity.getPackageManager().getPackageInfo(activity.getPackageName(), 0);
            long build = android.os.Build.VERSION.SDK_INT >= 28 ? info.getLongVersionCode() : info.versionCode;
            View page = activity.findViewById(R.id.page);
            check(find(page, "关于") != null, "missing About");
            check(find(page, "版本 " + info.versionName + "（构建 " + build + "）") != null,
                    "About must show installed version and build");
        } catch (android.content.pm.PackageManager.NameNotFoundException e) {
            throw new AssertionError(e);
        }
    }

    private Store firstLaunch(Context c, String data) throws Exception {
        Vault.clear(c);
        var hold = new java.util.concurrent.CountDownLatch(1);
        var started = new java.util.concurrent.CountDownLatch(1);
        Sync.state = null;
        Sync.api = new Api((url, auth, body) -> {
            if (url.getPath().equals("/v1/pair")) {
                check(auth == null, "unexpected authorization header");
                JsonObject request = JsonParser.parseString(body).getAsJsonObject();
                check(request.size() == 2 && request.get("device").getAsString().equals("Android"), "device");
                String token = request.get("token").getAsString();
                if (token.equals("test-denied")) return new Api.Reply(403, "test-denied");
                if (token.equals("test-invalid")) return new Api.Reply(401, "test-invalid");
                check(token.equals("test-Shared"), "server token changed");
                return new Api.Reply(200, """
                    {"token":"test-device","serviceId":"test","scopes":["summary","detail","wallet"],"deviceId":"id"}
                    """);
            }
            if (url.getPath().equals("/v1/forecast")) return new Api.Reply(200, "{\"events\":[]}");
            if (url.getPath().startsWith("/v1/pools/")) return new Api.Reply(200,
                    "{\"id\":\"" + url.getPath().substring(10) + "\",\"accounts\":[]}");
            if (url.getPath().equals("/v1/settings")) return new Api.Reply(200, SETTINGS);
            check(url.getPath().equals("/v1/summary") && body == null && "Bearer test-device".equals(auth), "first sync");
            started.countDown();
            try { hold.await(60, java.util.concurrent.TimeUnit.SECONDS); }
            catch (InterruptedException e) { throw new java.io.IOException(e); }
            return new Api.Reply(200, data);
        });
        Intent start = new Intent(c, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TASK);
        Activity a = startActivitySync(start);
        Sync.await();
        waitForIdleSync();
        systemScreenshot(a, "connect");
        runOnMainSync(() -> {
            View root = a.getWindow().getDecorView();
            brand(a);
            checkAbout(a);
            capture(a.findViewById(R.id.screen), "connect");
            check(buttons(root, "连接服务器") == 1 && countViews(root, Button.class) == 1
                    && countViews(root, EditText.class) == 2, "single connection action");
            check((a.getWindow().getAttributes().flags & WindowManager.LayoutParams.FLAG_SECURE) == 0, "screenshots must be allowed");
            View widget = QuotaWidget.render(c, Sync.state, 123, 150, 155).apply(c, new FrameLayout(c));
            check(text(widget).contains("连接服务器") && widget.findViewById(R.id.refresh).getVisibility() == View.GONE,
                    "signed-out widget");
            TextView field = (TextView) find(root, "https://");
            check(field != null && field.length() == 0, "address must be blank");
            EditText secret = (EditText) find(root, "请输入服务器 Token");
            check(secret.length() == 0 && secret.getTransformationMethod() instanceof PasswordTransformationMethod, "mask");
            check(!secret.isSaveEnabled() && !secret.isImportantForAutofill(), "sensitive field state");
            check((secret.getImeOptions() & EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING) != 0, "keyboard learning");
            View submit = find(root, "连接服务器");
            check((field.getImeOptions() & EditorInfo.IME_MASK_ACTION) == EditorInfo.IME_ACTION_NEXT,
                    "keyboard next to token");
            field.setText("http://example.org");
            submit.performClick();
            check(field.getError() != null, "insecure address not rejected");
            field.setText("https://example.org");
            submit.performClick();
            check(secret.getError() != null, "empty token not rejected");
            secret.setText("test invalid");
            submit.performClick();
            check(secret.getError() != null, "internal space not rejected");
            secret.setText("test-invalid");
            submit.performClick();
            check(secret.length() == 0, "rejected input retained");
        });
        Sync.await();
        waitForIdleSync();
        check(Vault.read(c).session == null, "rejected credentials saved");
        runOnMainSync(() -> {
            View root = a.getWindow().getDecorView();
            check(text(root).contains("服务器 Token 无效") && !text(root).contains("未获授权")
                    && !text(root).contains("test-invalid"), "401 requires the correct token");
            ((EditText) find(root, "请输入服务器 Token")).setText("test-denied");
            find(root, "连接服务器").performClick();
        });
        settle();
        runOnMainSync(() -> {
            View root = a.getWindow().getDecorView();
            check(text(root).contains("未获授权") && !text(root).contains("无效")
                    && !text(root).contains("test-denied"), "403 is a separate permission error");
            EditText secret = (EditText) find(root, "请输入服务器 Token");
            secret.setText(" test-Shared ");
            find(root, "连接服务器").performClick();
            check(secret.length() == 0, "input retained");
        });
        try {
            check(started.await(15, java.util.concurrent.TimeUnit.SECONDS), "first sync not started");
            MainActivity activity = (MainActivity) a;
            checkLoading(activity, "正在加载额度", "loading");
            runOnMainSync(() -> find(activity.root, "重置").performClick());
            checkLoading(activity, "正在加载重置时间", "loading-reset");
            runOnMainSync(() -> {
                find(activity.root, "设置").performClick();
                checkAbout(activity);
                find(activity.root, "来源").performClick();
            });
            checkLoading(activity, "正在加载服务器设置", "loading-settings");
            runOnMainSync(() -> find(activity.root, "本机显示").performClick());
            waitForIdleSync();
            runOnMainSync(() -> activity.scroll.fullScroll(View.FOCUS_DOWN));
            systemScreenshot(activity, "about");
            runOnMainSync(() -> find(activity.root, "概览").performClick());
        } finally { hold.countDown(); }
        // Pair, summary and overview details are scheduled by successive UI callbacks.
        settle();
        Store saved = Vault.read(c);
        check(saved.summary != null && "test-device".equals(saved.session.token), "Keystore round trip");
        check(!Quota.JSON.toJson(saved).contains("test-Shared"), "server token saved");
        String prefs = c.getSharedPreferences("vault", 0).getAll().toString();
        check(!prefs.contains("test-Shared") && !prefs.contains("test-device"), "plaintext");
        runOnMainSync(() -> {
            String content = text(a.getWindow().getDecorView());
            check(content.contains("概览") && !content.contains("test-Shared") && !content.contains("test-device"), "overview");
            a.finish();
        });
        waitForIdleSync();
        Sync.state = null;
        return saved;
    }

    private void removeServer(MainActivity activity, Context c) throws Exception {
        Store original = Sync.state;
        java.util.Map<String, ?> cache = c.getSharedPreferences("vault", 0).getAll();
        java.util.Map<String, ?> display = Prefs.prefs(c).getAll();
        java.util.concurrent.atomic.AtomicInteger calls = new java.util.concurrent.atomic.AtomicInteger();
        Sync.api = new Api((url, auth, body) -> {
            calls.incrementAndGet();
            throw new AssertionError("local action made a request");
        });
        runOnMainSync(() -> {
            View root = activity.getWindow().getDecorView();
            check(buttons(root, "连接服务器") == 0 && buttons(root, "删除服务器") == 1
                    && !text(root).contains("断开") && !text(root).contains("退出"), "one removal action");
            find(root, "删除服务器").performClick();
            AlertDialog dialog = activity.panel.removal;
            check(dialog != null && dialog.isShowing(), "confirmation required");
            String prompt = text(dialog.getWindow().getDecorView());
            check(prompt.contains("只从本机移除") && prompt.contains("不影响服务器和其他设备"), "scope of removal");
            Button cancel = dialog.getButton(AlertDialog.BUTTON_NEGATIVE);
            check("取消".contentEquals(cancel.getText()), "cancel label");
            cancel.performClick();
        });
        waitForIdleSync();
        settle();
        check(Sync.state == original && cache.equals(c.getSharedPreferences("vault", 0).getAll())
                && display.equals(Prefs.prefs(c).getAll()) && calls.get() == 0, "cancel leaves connection intact");
        runOnMainSync(() -> {
            View root = activity.getWindow().getDecorView();
            check(find(root, "本机显示").isSelected(), "cancel stays on device settings");
            find(root, "删除服务器").performClick();
            Button confirm = activity.panel.removal.getButton(AlertDialog.BUTTON_POSITIVE);
            check("删除服务器".contentEquals(confirm.getText()), "confirm label");
            confirm.performClick();
        });
        waitForIdleSync();
        settle();
        check(calls.get() == 0 && c.getSharedPreferences("vault", 0).getAll().isEmpty(), "local removal only");
        check(Sync.state.session == null && Sync.state.summary == null && Sync.state.forecast == null
                && Sync.state.detail("codex", System.currentTimeMillis()) == null, "cached readings removed");
        check(display.equals(Prefs.prefs(c).getAll()), "display choices retained");
        runOnMainSync(() -> {
            View root = activity.getWindow().getDecorView();
            check(buttons(root, "连接服务器") == 1 && buttons(root, "删除服务器") == 0
                    && find(root, "设置") == null && !text(root).contains("example.org"), "back to blank form");
            activity.finish();
        });
    }

    @Override public void onStart() {
        Bundle result = new Bundle();
        Context c = getTargetContext();
        try {
            Prefs.prefs(c).edit().clear().putBoolean("left", true).putBoolean("left123", false)
                    .putString("fixed123", "codex").commit();
            check(Prefs.left(c) && !Prefs.left(c, 123) && Prefs.fixed(c, 123).equals("codex"), "legacy widget choices");
            check(Prefs.theme(c) == 0 && Prefs.counts(c), "display defaults");
            Prefs.prefs(c).edit().clear().commit();
            java.time.Instant now = java.time.Instant.now();
            String soon = now.plusSeconds(3600).toString();
            String later = now.plusSeconds(7200).toString();
            String forecast = String.format("""
                    {"events":[{"id":"codex","at":"%s","recoveryPp":9,"afterUsedPct":12},
                    {"id":"claude","at":"%s","recoveryPp":17,"afterUsedPct":25},
                    {"id":"gemini","at":"%s","recoveryPp":99}]}
                    """, later, soon, now.plusSeconds(8 * 86400).toString());
            String data = String.format("""
                {"schemaVersion":1,"revision":"r1","generatedAt":"2026-12-12T08:00:00Z","pools":[
                {"id":"claude","period":"7d","usedPct":72,"paceUsedPp":14,"expectedUsedPct":58,"status":"ok","observedAt":"%s","nextResetAt":"%s","recoveryPp":17,"afterUsedPct":25},
                {"id":"codex","period":"7d","usedPct":28,"status":"stale"},
                {"id":"gemini","period":"7d","status":"missing"}]}
                """, now.minusSeconds(300).toString(), soon);
            Store s = firstLaunch(c, data);
            if (loadingOnly) {
                result.putString("checks", "About, loading, first sync passed");
                finish(Activity.RESULT_OK, result);
                return;
            }
            if (!walletOnly) geminiAccounts(c, s, data);
            if (geminiOnly) {
                result.putString("checks", "Gemini accounts passed");
                finish(Activity.RESULT_OK, result);
                return;
            }
            if (!walletOnly) readingNotices(c, s, now);
            accountWallets(c, s, data, now);
            if (walletOnly) {
                result.putString("checks", "Codex wallets, swap, reorder, expiry, privacy, missing data, scopes passed");
                finish(Activity.RESULT_OK, result);
                return;
            }
            // Use complete synthetic samples for launcher previews. The drag cases below
            // separately exercise stale and missing measurements.
            Store demo = new Store();
            demo.session = s.session;
            demo.summary = Quota.summary(data);
            for (String id : new String[]{"codex", "gemini"}) {
                Quota.Pool p = demo.summary.pool(id);
                boolean codex = id.equals("codex");
                p.status = "ok";
                p.usedPct = codex ? 28d : 51d;
                p.expectedUsedPct = codex ? 42d : 55d;
                p.paceUsedPp = p.usedPct - p.expectedUsedPct;
                p.observedAt = now.minusSeconds(codex ? 120 : 240).toString();
                p.nextResetAt = now.plusSeconds(codex ? 43200 : 86400).toString();
                p.recoveryPp = codex ? 9d : 21d;
            }
            widgets(c, demo);
            for (int[] size : new int[][]{{110,110},{150,155},{220,145},{305,158},{350,300}}) {
                RemoteViews rv = QuotaWidget.render(c, s, 123, size[0], size[1]);
                runOnMainSync(() -> {
                    View v = rv.apply(c, new FrameLayout(c));
                    String content = text(v);
                    check(content.contains("QuotaPace"), "widget brand");
                    check(content.contains("已用") && content.contains("72%") && content.contains("+14%"), "widget usage");
                    float density = c.getResources().getDisplayMetrics().density;
                    int width = Math.round(size[0] * density), height = Math.round(size[1] * density);
                    v.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY));
                    v.layout(0, 0, width, height);
                    TextView amount = v.findViewById(R.id.amount);
                    check(amount.getWidth() > 0 && amount.getLayout().getEllipsisCount(0) == 0, "widget amount clipped");
                    if (size[0] == 220) check(text(v.findViewById(R.id.title)).contains("已用"), "shared widget mode");
                    else check(content.contains("已用72%"), "inline widget mode");
                    check(content.contains("Gemini") == (size[0] > 200), "widget providers");
                    check(!content.contains("25%") && !content.contains("→"), "widget hides balance");
                    check(content.contains("重置 -17%") == (size[1] > 245 || size[0] == 150), "widget reset");
                });
            }
            java.util.concurrent.atomic.AtomicInteger writes = new java.util.concurrent.atomic.AtomicInteger();
            Sync.api = new Api((url, auth, body) -> new Api.Reply(200, switch (url.getPath()) {
                case "/v1/settings" -> {
                    check("Bearer test-device".equals(auth), "settings authorization");
                    if (body != null) {
                        JsonObject request = JsonParser.parseString(body).getAsJsonObject();
                        int n = writes.incrementAndGet();
                        JsonObject expected = JsonParser.parseString(switch (n) {
                            case 1 -> "{\"revision\":\"ui-1\",\"action\":\"geminiCaps\",\"geminiCaps\":{\"5h\":60,\"7d\":null}}";
                            case 2 -> "{\"revision\":\"ui-2\",\"action\":\"gemini\",\"enabled\":false}";
                            default -> "{\"revision\":\"ui-3\",\"action\":\"refresh\",\"refresh\":{\"staleMinutes\":15}}";
                        }).getAsJsonObject();
                        check(request.equals(expected), "unexpected settings write");
                    }
                    String current = SETTINGS.replace("ui-1", "ui-" + (writes.get() + 1));
                    if (writes.get() >= 1) current = current.replace("\"5h\":80", "\"5h\":60");
                    if (writes.get() >= 2) current = current.replace("\"geminiEnabled\":true", "\"geminiEnabled\":false");
                    if (writes.get() == 3) current = current.replace("\"staleMinutes\":30", "\"staleMinutes\":15");
                    yield current;
                }
                case "/v1/pools/claude" -> String.format("""
                    {"id":"claude","accounts":[{"label":"private-first","accountKey":"private-A","windows":[]},
                    {"accountKey":"private-B","label":"private-hint","email":"private-fable@example.org","remark":"Beryl",
                     "plan":"Max","observedAt":"%s","windows":[
                      {"period":"5h","usedPct":0,"rawUsedPct":0,"weight":2,"capPct":100,"resetAt":"%s"},
                      {"period":"7d","usedPct":72,"rawUsedPct":72,"weight":5,"capPct":100,"resetAt":"%s"},
                      {"period":"fable/7d","usedPct":28,"rawUsedPct":28,"weight":1.5,"capPct":100,"resetAt":"%s",
                       "effectiveUsedPct":62,"effectiveRemainingPct":38,"effectiveExpectedUsedPct":88,"effectivePaceUsedPp":-26}]}],
                     "usableFablePct":38,"fable":{"usedPct":62,"expectedUsedPct":88,"paceUsedPp":-26,
                         "nextResetAt":"%s","recoveryPp":8,"events":[
                         {"at":"%s","recoveryPp":20,"afterUsedPct":0},
                         {"at":"%s","recoveryPp":8,"afterUsedPct":null},
                         {"at":"%s","recoveryPp":77},{"at":"%s","recoveryPp":88}]}}
                    """, now.minusSeconds(180), now.plusSeconds(300), soon, later, later,
                    now.plusSeconds(172800), later, now.minusSeconds(500), now.plusSeconds(691200));
                case "/v1/pools/gemini" -> "{\"id\":\"gemini\",\"accounts\":[]}";
                case "/v1/summary" -> data;
                case "/v1/pools/codex" -> String.format("""
                    {"id":"codex","accounts":[{"label":"账号 A","email":"%s","remark":"Aster","plan":"%s","observedAt":"%s","windows":[
                    {"period":"7d","usedPct":33,"rawUsedPct":26,"expectedUsedPct":50,"weight":5,"capPct":80},
                    {"period":"5h","usedPct":45,"rawUsedPct":36,"capPct":80}]},
                    {"label":"账号 B","windows":[]}],"wallet":{"credits":314,"expiries":[null]}}
                    """, EMAIL, PLAN, now.minusSeconds(300).toString());
                case "/v1/forecast" -> forecast;
                default -> throw new AssertionError(url.getPath());
            }));
            emailPrivacy(c);
            returnToScrollPosition(c);
            Intent i = new Intent(c, MainActivity.class).putExtra("pool", "codex").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            Activity a = startActivitySync(i);
            settle();
            runOnMainSync(() -> {
                String content = text(a.getWindow().getDecorView());
                detailHeader(a, "Codex 详情", "返回概览");
                capture(a.findViewById(R.id.screen), "detail");
                View decor = a.getWindow().getDecorView();
                readOnlyMode(decor);
                check(content.contains("已用28%"), "detail perspective label");
                check(content.contains("Codex") && content.contains("账号 B") && content.contains("314"), "detail");
                check(!content.contains("管理账号") && countViews(decor, EditText.class) == 0, "read-only account detail");
                check(!content.contains("账号 A") && content.contains(EMAIL), "prefer email over label");
                TextView email = (TextView) find(decor, "Aster  " + EMAIL);
                TextView plan = (TextView) find(decor, PLAN + " · 5×");
                for (TextView line : new TextView[]{email, plan}) {
                    check(line != null && line.getLayout() != null && line.getLineCount() > 0, "account layout");
                    int last = line.getLineCount() - 1;
                    check(line.getLayout().getEllipsisCount(last) == 0
                            && line.getLayout().getLineEnd(last) == line.length(), "account text clipped");
                }
                check(!email.isSaveEnabled() && !email.isImportantForAutofill(), "email view privacy");
                check(!Quota.JSON.toJson(Sync.state).contains(EMAIL)
                        && !Quota.JSON.toJson(Sync.state).contains("Aster"), "email in snapshot");
                android.text.Spanned shown = (android.text.Spanned) email.getText();
                android.text.style.StyleSpan[] fonts = shown.getSpans(0, shown.length(), android.text.style.StyleSpan.class);
                android.text.style.ForegroundColorSpan[] inks = shown.getSpans(0, shown.length(), android.text.style.ForegroundColorSpan.class);
                check(shown.toString().equals("Aster  " + EMAIL)
                        && findStyle(fonts, shown, 0) == android.graphics.Typeface.BOLD
                        && findStyle(fonts, shown, shown.length() - 1) == android.graphics.Typeface.NORMAL
                        && findInk(inks, shown, shown.length() - 1) == ((MainActivity) a).MUTED, "remark emphasis and muted mailbox");
                View widget = QuotaWidget.render(c, Sync.state, 123, 350, 300).apply(c, new FrameLayout(c));
                check(!text(widget).contains(EMAIL), "email in widget");
                ((View) email.getParent()).performClick();
                check(text(decor).contains("上限 80%") && text(decor).contains("5 小时"), "account windows");
                check(!text(decor).contains("实测") && text(decor).contains("分钟前"), "account observation");
                check(text(decor).contains("已用26%") && text(decor).contains("已用36%"), "window labels");
                check(text(decor).contains("上限 80%") && text(decor).contains("5 小时"), "account windows");
                toolbarAction(a, "隐藏邮箱").performClick();
                check(find(decor, "账号 1") != null && find(decor, "账号 2") != null
                        && find(decor, PLAN + " · 5×") != null && find(decor, "5 小时") != null, "hidden account state");
                checkHidden(decor);
            });
            settle();
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                selectMode((MainActivity) a, true);
                checkHidden(decor);
                toolbarAction(a, "显示邮箱").performClick();
                check(text(decor).contains(EMAIL) && text(decor).contains("剩余74%")
                        && text(decor).contains("剩余64%"), "settings preserve expanded detail");
                selectMode((MainActivity) a, false);
                detailHeader(a, "Codex 详情", "返回概览").performClick();
            });
            settle();
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                brand(a);
                capture(a.findViewById(R.id.screen), "home");
                String overview = text(decor);
                check(!overview.contains("实测") && !overview.contains("读数延迟") && overview.contains("暂无读数"),
                        "relative readings retain warnings");
                check(!overview.contains("实际可用") && overview.contains("已用62%") && overview.contains("已用72%")
                        && overview.contains("314.00 积分") && overview.contains("近期重置"), "overview details");
                check(overview.contains("重置 -17%") && find(decor, "-17%") != null
                        && !overview.contains("→") && !overview.contains("25%"), "recovery, no balance");
                check(find(decor, "62%").getParent() != find(decor, "−26%").getParent()
                        && countViews(decor, Track.class) == 3, "only measured pools have tracks, Fable pace is separate");
                readOnlyMode(decor);
                Prefs.prefs(c).edit().putBoolean("left124", false).apply();
                selectMode((MainActivity) a, true);
                check(text(decor).contains("−14%") && text(decor).contains("剩余28%")
                        && text(decor).contains("重置 +17%") && find(decor, "+17%") != null, "remaining perspective");
                View widget = QuotaWidget.render(c, Sync.state, 123, 350, 300).apply(c, new FrameLayout(c));
                check(text(widget).contains("剩余28%") && text(widget).contains("重置 +17%"), "widget perspective");
                View fixed = QuotaWidget.render(c, Sync.state, 124, 350, 300).apply(c, new FrameLayout(c));
                check(text(fixed).contains("已用72%") && text(fixed).contains("重置 -17%"), "widget override");
            });
            settle();
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                find(decor, "重置").performClick();
                readOnlyMode(decor);
                brand(a);
                String list = text(decor);
                checkSelection((MainActivity) a, "重置");
                check(list.contains("七天重置预测") && list.contains("Claude") && list.contains("Codex")
                        && list.contains("+17%") && list.indexOf("+17%") < list.indexOf("+9%")
                        && !list.contains("99%") && !list.contains("→") && !list.contains("75%")
                        && countViews(decor, Track.class) == 0, "chronological list without chart");
                View event = (View) find(decor, "+17%").getParent();
                check(event.isClickable() && event.getBackground() != null && event.getPaddingLeft() > 0
                        && event.getPaddingRight() == event.getPaddingLeft(), "padded reset highlight");
                event.performClick();
                readOnlyMode(decor);
                detailHeader(a, "Claude 详情", "返回重置");
                check(text(decor).contains("账号用量"), "detail in reset tab");
                check(find(decor, "Fable") != null && clicks(((MainActivity) a).body) == 2, "unified Claude from reset");
                detailHeader(a, "Claude 详情", "返回重置").performClick();
                check(text(decor).contains("七天重置预测") && !text(decor).contains("账号用量"), "back to list");
            });
            settle();
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                selectMode((MainActivity) a, false);
                check(find(decor, "重置").isSelected() && !find(decor, "设置").isSelected()
                        && !find(decor, "概览").isSelected(), "return to reset tab");
                check(find(decor, "-17%") != null && find(decor, "-9%") != null, "used recovery");
                find(decor, "设置").performClick();
                check(find(decor, "本机显示").isSelected(), "local preferences first");
            });
            settle();
            android.os.SystemClock.sleep(220);
            runOnMainSync(() -> {
                capture(a.findViewById(R.id.screen), "device");
                find(a.getWindow().getDecorView(), "来源").performClick();
            });
            settle();
            android.os.SystemClock.sleep(230);
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                brand(a);
                readOnlyMode(decor);
                checkSelection((MainActivity) a, "设置");
                capture(a.findViewById(R.id.screen), "sources");
                check(text(decor).contains("本机 Magpie"), "loaded server source");
                find(decor, "编辑").performClick();
                check(text(decor).contains("编辑来源") && !text(decor).contains("移除来源"), "local gateway");
                EditText key = (EditText) find(decor, "可选");
                check(key.getTransformationMethod() instanceof PasswordTransformationMethod
                        && !key.isSaveEnabled() && !key.isImportantForAutofill(), "gateway key privacy");
                find(decor, "取消").performClick();
                check(find(decor, "账号") == null && find(decor, "账号与额度") == null, "account editor removed");
                check(!((View) find(decor, "Claude").getParent()).isClickable(), "source has no editor shortcut");
                check(find(decor, "上限") != null, "Gemini cap editor available");
                find(decor, "上限").performClick();
            });
            settle();
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                check(text(decor).contains("Gemini 上限") && !text(decor).contains("账号上限"),
                        "Gemini cap editor has only window caps");
                EditText shortCap = (EditText) find(decor, "80");
                check(shortCap != null && find(decor, "100") instanceof EditText,
                        "Gemini caps show independent 5h and weekly fields");
                shortCap.setText("0");
                find(decor, "保存").performClick();
                check(writes.get() == 0 && text(decor).contains("Gemini 上限"), "invalid cap cannot submit");
                shortCap.setText("60");
                capture(a.findViewById(R.id.screen), "gemini-caps");
                find(decor, "保存").performClick();
            });
            settle();
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                check(writes.get() == 1 && text(decor).contains("已保存到服务器"), "Gemini caps saved");
                View gemini = find(decor, "Gemini CLI");
                ViewGroup source = (ViewGroup) gemini.getParent();
                source.getChildAt(source.getChildCount() - 1).performClick();
            });
            settle();
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                check(writes.get() == 2 && text(decor).contains("已保存到服务器"), "Gemini source saved");
                find(decor, "自动刷新").performClick();
                readOnlyMode(decor);
                check(countViews(decor, EditText.class) == 1 && countViews(decor, android.widget.Switch.class) == 0,
                        "only one refresh input");
                check(!find(decor, "保存").isEnabled(), "untouched interval must not submit");
                check(text(decor).contains("账号状态超过30分钟时刷新"), "refresh threshold");
                EditText age = (EditText) find(decor, "30");
                check(age.getInputType() == android.text.InputType.TYPE_CLASS_NUMBER, "integer input");
                for (String invalid : new String[]{"", "0", "1441"}) {
                    age.setText(invalid);
                    find(decor, "保存").performClick();
                    check(writes.get() == 2 && age.isEnabled(), "invalid age cannot submit");
                }
                age.setText("15");
                find(decor, "概览").performClick();
                AlertDialog draft = ((MainActivity) a).panel.discard;
                check(draft != null && draft.isShowing() && text(draft.getWindow().getDecorView()).contains("继续编辑"),
                        "switch must not silently discard input");
                draft.getButton(AlertDialog.BUTTON_NEGATIVE).performClick();
                check(find(decor, "15") == age && writes.get() == 2, "keep editing after cancel");
                check(find(decor, "保存").isEnabled(), "edited interval save");
                find(decor, "保存").performClick();
            });
            settle();
            runOnMainSync(() -> {
                View decor = a.getWindow().getDecorView();
                capture(a.findViewById(R.id.screen), "refresh");
                check(writes.get() == 3 && text(decor).contains("已保存到服务器")
                        && text(decor).contains("账号状态超过15分钟时刷新"), "server save");
                find(decor, "本机显示").performClick();
                check(find(decor, "本机显示").getMinimumHeight() >= ((MainActivity) a).dp(48), "settings hit area");
                check(!text(decor).contains("同步间隔") && !text(decor).contains("邮箱")
                        && text(decor).contains("显示账号数"), "device preferences");
                check(text(decor).contains("最近同步") && text(decor).contains("删除服务器")
                        && !text(decor).contains("标识") && !text(decor).contains("生成时间")
                        && !text(decor).contains("权限") && !text(decor).contains("test-device")
                        && !text(decor).contains("test-Shared"), "settings");
                find(decor, "剩余").performClick();
                a.finish();
            });
            waitForIdleSync();
            MainActivity reopened = (MainActivity) startActivitySync(new Intent(c, MainActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            settle();
            runOnMainSync(() -> {
                View root = reopened.getWindow().getDecorView();
                check(text(root).contains("剩余28%") && !Prefs.left(c, 124), "mode after reopening");
                find(root, "设置").performClick();
                find(root, "本机显示").performClick();
                checkAbout(reopened);
                check(find(root, "剩余").isSelected(), "saved mode selected after reopening");
                if (android.os.Build.VERSION.SDK_INT >= 29) verifyPicker(reopened);
            });
            settle();
            removeServer(reopened, c);
            result.putString("checks", "window notices/zero/retained values, empty calendar, 401/403, screenshot permissions, sync, offline retry, tabs, unsaved edits, connection, validation, Keystore, 14 widget presets + 5 drag sizes, size picker, Android back key, detail toolbar, pinned header and direct return, deep link, temporary email visibility, wallet swap/expiry/reorder/privacy/scopes, merged Fable forecasts/weights/single action, saved perspective, reset list, sources, Gemini accounts, refresh, cancel and confirm local removal passed");
            finish(Activity.RESULT_OK, result);
        } catch (Throwable ex) {
            result.putString("error", android.util.Log.getStackTraceString(ex));
            finish(Activity.RESULT_CANCELED, result);
        }
    }
}