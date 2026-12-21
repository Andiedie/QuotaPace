package fun.ssoo.quotapace;

import android.content.Context;
import android.content.SharedPreferences;

final class Prefs {
    static SharedPreferences prefs(Context c) { return c.getSharedPreferences("display", 0); }
    static int theme(Context c) { return prefs(c).getInt("theme", 0); }
    static boolean counts(Context c) { return prefs(c).getBoolean("counts", true); }
    static boolean left(Context c) { return prefs(c).getBoolean("left", false); }
    static String mode(boolean left) { return left ? "剩余" : "已用"; }
    static boolean left(Context c, int id) { return prefs(c).getBoolean("left" + id, left(c)); }
    static String fixed(Context c, int id) { return prefs(c).getString("fixed" + id, ""); }
    // Ordered, deduplicated provider ids for one widget; empty means follow service order.
    static java.util.List<String> widgetProviders(Context c, int id) {
        java.util.List<String> out = new java.util.ArrayList<>();
        String raw = prefs(c).getString("providers" + id, "");
        for (String part : raw.split(",")) {
            String key = part.trim();
            if (java.util.Arrays.asList(Quota.IDS).contains(key) && !out.contains(key) && out.size() < 3)
                out.add(key);
        }
        if (out.isEmpty()) {
            String legacy = fixed(c, id);
            if (java.util.Arrays.asList(Quota.IDS).contains(legacy)) out.add(legacy);
        }
        return out;
    }
    static void setWidgetProviders(Context c, int id, java.util.List<String> ids) {
        SharedPreferences.Editor editor = prefs(c).edit().remove("providers" + id).remove("fixed" + id);
        if (!ids.isEmpty()) editor.putString("providers" + id, String.join(",", ids));
        editor.apply();
    }
}