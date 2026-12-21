package fun.ssoo.quotapace;

import android.app.Activity;
import android.content.Context;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.os.Build;
import android.os.Bundle;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.util.function.IntConsumer;

abstract class Screen extends Activity {
    static final int MATCH = ViewGroup.LayoutParams.MATCH_PARENT, WRAP = ViewGroup.LayoutParams.WRAP_CONTENT;
    int BG, CARD, TEXT, MUTED, GREEN, RED, PURPLE, LINE, BLUE, INSET;
    LinearLayout root, body, actions;
    ScrollView scroll;

    @Override protected void attachBaseContext(Context context) {
        int theme = Prefs.theme(context);
        if (theme != 0) {
            Configuration config = new Configuration();
            config.uiMode = theme == 2 ? Configuration.UI_MODE_NIGHT_YES : Configuration.UI_MODE_NIGHT_NO;
            context = context.createConfigurationContext(config);
        }
        super.attachBaseContext(context);
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        BG = getColor(R.color.paper);
        CARD = getColor(R.color.surface);
        TEXT = getColor(R.color.ink);
        MUTED = getColor(R.color.secondary);
        GREEN = getColor(R.color.good);
        RED = getColor(R.color.bad);
        PURPLE = getColor(R.color.limit);
        LINE = getColor(R.color.rule);
        BLUE = getColor(R.color.blue);
        INSET = getColor(R.color.inset);
        setContentView(R.layout.screen);
        LinearLayout screen = findViewById(R.id.screen);
        root = findViewById(R.id.page);
        actions = findViewById(R.id.actions);
        ((TextView) findViewById(R.id.brandName)).setTextColor(TEXT);
        findViewById(R.id.rule).setBackgroundColor(LINE);
        screen.setBackgroundColor(BG);
        if (Build.VERSION.SDK_INT >= 35) screen.setOnApplyWindowInsetsListener((view, insets) -> {
            android.graphics.Insets padding = insets.getInsets(WindowInsets.Type.systemBars()
                    | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
            view.setPadding(padding.left, padding.top, padding.right, padding.bottom);
            return insets;
        });
    }

    int dp(int n) { return Math.round(n * getResources().getDisplayMetrics().density); }
    boolean narrow() {
        Configuration c = getResources().getConfiguration();
        return c.screenWidthDp < 370 * c.fontScale;
    }
    LinearLayout box(LinearLayout parent, boolean horizontal) {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(horizontal ? LinearLayout.HORIZONTAL : LinearLayout.VERTICAL);
        if (horizontal) l.setGravity(Gravity.CENTER_VERTICAL);
        if (parent != null) parent.addView(l, MATCH, WRAP);
        return l;
    }
    void content() {
        scroll = new ScrollView(this);
        scroll.setVerticalScrollBarEnabled(false);
        root.addView(scroll, new LinearLayout.LayoutParams(MATCH, 0, 1));
        body = box(null, false);
        pad(body, narrow() ? 18 : 24, 8);
        body.setClipToPadding(false);
        scroll.addView(body, MATCH, WRAP);
    }
    void pad(View v, int x, int y) { v.setPadding(dp(x), dp(y), dp(x), dp(y)); }
    void gap(LinearLayout p, int size) { p.addView(new View(this), dp(size), dp(size)); }
    // The selected state belongs to the icon and label. A system list selector can
    // paint the whole tab indefinitely on some devices, even after the press ends.
    void feedback(View view, int fill, int radius) {
        int ink = fill == BLUE ? BG : TEXT;
        int tint = (ink & 0x00ffffff) | 0x24000000;
        view.setBackgroundTintList(null);
        view.setStateListAnimator(null);
        view.setElevation(0);
        view.setBackground(new RippleDrawable(ColorStateList.valueOf(tint),
                fill == 0 ? null : round(fill, radius), round(0xff000000, radius)));
        view.setFocusable(true);
    }
    void reveal(View view, int dx) {
        if (view == null) return;
        view.animate().cancel();
        view.setAlpha(1);
        view.setTranslationX(0);
        view.setTranslationY(0);
        if (!android.animation.ValueAnimator.areAnimatorsEnabled()) return;
        view.setTranslationX(dp(dx));
        view.setTranslationY(dx == 0 ? dp(4) : 0);
        view.setAlpha(dx == 0 ? .82f : .7f);
        view.animate().translationX(0).translationY(0).alpha(1).setDuration(dx == 0 ? 130 : 190)
                .setInterpolator(new android.view.animation.DecelerateInterpolator()).start();
    }

    void clearBody() {
        body.removeAllViews();
        scroll.setFillViewport(false);
        body.setGravity(Gravity.TOP);
    }

    void pagePlaceholder(int rows, String label) {
        scroll.setFillViewport(true);
        body.setGravity(Gravity.CENTER_VERTICAL);
        placeholder(body, rows, label);
    }

    // No synthetic numbers. Fast reads finish before the placeholder is shown.
    void placeholder(LinearLayout parent, int rows, String label) {
        LinearLayout loading = box(parent, false);
        loading.setAlpha(0f);
        loading.setContentDescription(label);
        loading.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        for (int i = 0; i < rows; i++) {
            gap(loading, 18);
            LinearLayout line = box(loading, true);
            View title = new View(this);
            title.setBackground(round(INSET, 6));
            line.addView(title, dp(92), dp(15));
            line.addView(new View(this), new LinearLayout.LayoutParams(0, 1, 1));
            View value = new View(this);
            value.setBackground(round(INSET, 6));
            line.addView(value, dp(52), dp(20));
            gap(loading, 13);
            View track = new View(this);
            track.setBackground(round(INSET, 5));
            loading.addView(track, MATCH, dp(7));
            gap(loading, 24);
        }
        loading.postDelayed(() -> {
            if (!loading.isAttachedToWindow()) return;
            if (!android.animation.ValueAnimator.areAnimatorsEnabled()) loading.setAlpha(1);
            else loading.animate().alpha(1).setDuration(145).start();
        }, 160);
    }

    void rowAction(LinearLayout row, int vertical, Runnable action) {
        // Extend the pressed area into the gutter, keeping text aligned with the heading.
        int gutter = 12;
        LinearLayout.LayoutParams params = (LinearLayout.LayoutParams) row.getLayoutParams();
        params.leftMargin = params.rightMargin = -dp(gutter);
        feedback(row, 0, 12);
        row.setMinimumHeight(dp(48));
        pad(row, gutter, vertical);
        row.setOnClickListener(v -> action.run());
    }
    void rule(LinearLayout p) {
        View line = new View(this);
        line.setBackgroundColor(LINE);
        p.addView(line, MATCH, Math.max(1, dp(1) / 2));
    }
    GradientDrawable round(int color, int r) {
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(color);
        bg.setCornerRadius(dp(r));
        return bg;
    }
    LinearLayout card() {
        LinearLayout l = box(body, false);
        GradientDrawable border = round(BG, 13);
        border.setStroke(Math.max(1, dp(1) / 2), LINE);
        l.setBackground(border);
        pad(l, 13, 7);
        ((LinearLayout.LayoutParams) l.getLayoutParams()).bottomMargin = dp(12);
        return l;
    }
    void stretch(View v) { v.setLayoutParams(new LinearLayout.LayoutParams(0, WRAP, 1)); }
    TextView text(LinearLayout parent, String label, int size, int color) {
        TextView t = new TextView(this);
        t.setText(label);
        t.setTextColor(color);
        t.setTextSize(size);
        t.setGravity(Gravity.CENTER_VERTICAL);
        t.setIncludeFontPadding(false);
        t.setFontFeatureSettings("tnum");
        if (size >= 16) t.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        pad(t, 0, 4);
        parent.addView(t, WRAP, WRAP);
        return t;
    }
    TextView strong(LinearLayout parent, String label, int size, int color) {
        TextView t = text(parent, label, size, color);
        t.setTypeface(Typeface.DEFAULT_BOLD);
        return t;
    }
    void note(LinearLayout p, String s) { text(p, s, 13, MUTED); }
    void heading(String s) { pad(strong(body, s, 17, TEXT), 0, 12); }
    Button button(LinearLayout l, String label, Runnable action) {
        Button b = new Button(this);
        b.setText(label);
        b.setAllCaps(false);
        tint(b, BLUE);
        b.setTextSize(15);
        b.setMinWidth(dp(48));
        b.setMinimumWidth(dp(48));
        b.setMinHeight(dp(48));
        b.setMinimumHeight(dp(48));
        feedback(b, 0, 10);
        pad(b, 8, 4);
        b.setOnClickListener(v -> action.run());
        l.addView(b, WRAP, WRAP);
        return b;
    }
    void tint(Button b, int color) {
        b.setTextColor(new ColorStateList(new int[][]{{-android.R.attr.state_enabled}, {}},
                new int[]{(color & 0x00ffffff) | 0x88000000, color}));
    }
    void hideKeyboard() {
        getSystemService(android.view.inputmethod.InputMethodManager.class)
                .hideSoftInputFromWindow(root.getWindowToken(), 0);
    }
    void chevron(LinearLayout row, boolean expandable, boolean open) {
        gap(row, 5);
        ImageView mark = new ImageView(this);
        mark.setImageDrawable(icon(R.drawable.ic_next, MUTED));
        mark.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        if (expandable) mark.setRotation(open ? -90 : 90);
        row.addView(mark, dp(15), dp(15));
    }
    void primary(Button b) {
        feedback(b, BLUE, 12);
        tint(b, BG);
        b.setLayoutParams(new LinearLayout.LayoutParams(MATCH, WRAP));
        b.setTypeface(Typeface.DEFAULT_BOLD);
    }
    Drawable icon(int resource, int color) {
        Drawable icon = getDrawable(resource).mutate();
        icon.setTint(color);
        return icon;
    }
    static int artwork(String id) {
        return switch (id) {
            case "claude" -> R.drawable.claude;
            case "codex" -> R.drawable.codex;
            case "gemini" -> R.drawable.gemini;
            case "opencode-go" -> R.drawable.opencode;
            default -> R.drawable.brand;
        };
    }
    void logo(LinearLayout row, String id, int size) {
        ImageView image = new ImageView(this);
        image.setImageResource(artwork(id));
        if ("codex".equals(id)) image.setColorFilter(TEXT);
        row.addView(image, dp(size), dp(size));
        gap(row, size > 18 ? 8 : 5);
    }
    LinearLayout segments(LinearLayout p, String[] labels, int selected, IntConsumer choose) {
        LinearLayout group = box(p, true);
        group.setBackground(round(INSET, 10));
        pad(group, 3, 3);
        for (int i = 0; i < labels.length; i++) {
            int index = i;
            Button item = button(group, labels[i], () -> { if (index != selected) choose.accept(index); });
            item.setTextColor(i == selected ? TEXT : MUTED);
            item.setSelected(i == selected);
            item.setTextSize(14);
            item.setTypeface(i == selected ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
            pad(item, 3, 4);
            feedback(item, i == selected ? BG : 0, 8);
            stretch(item);
        }
        return group;
    }
    EditText input(LinearLayout parent, String hint, int type) {
        EditText field = new EditText(this);
        field.setSingleLine();
        field.setHint(hint);
        field.setTextColor(TEXT);
        field.setHintTextColor(MUTED);
        field.setTextSize(15);
        field.setInputType(InputType.TYPE_CLASS_TEXT | type | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        field.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        field.setSaveEnabled(false);
        field.setImeOptions(EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING | EditorInfo.IME_ACTION_DONE);
        if (Build.VERSION.SDK_INT >= 30) field.setImportantForContentCapture(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO);
        field.setMinHeight(dp(48));
        GradientDrawable focused = round(CARD, 10);
        focused.setStroke(Math.max(1, dp(1)), BLUE);
        android.graphics.drawable.StateListDrawable frame = new android.graphics.drawable.StateListDrawable();
        frame.addState(new int[]{android.R.attr.state_focused}, focused);
        frame.addState(new int[]{}, round(CARD, 10));
        field.setBackgroundTintList(null);
        field.setBackground(frame);
        pad(field, 10, 6);
        parent.addView(field, MATCH, WRAP);
        return field;
    }
}