package fun.ssoo.quotapace;

import org.junit.Test;
import static org.junit.Assert.*;

public class WidgetTest {
    @Test public void launcherOffersEachGridSizeWithoutReplacingTheExistingWidget() throws Exception {
        var parser = javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder();
        var manifest = parser.parse(new java.io.File("src/main/AndroidManifest.xml"));
        var components = manifest.getElementsByTagName("receiver");
        var found = new java.util.HashMap<String, String>();
        for (int i = 0; i < components.getLength(); i++) {
            var receiver = (org.w3c.dom.Element) components.item(i);
            var metadata = receiver.getElementsByTagName("meta-data");
            for (int j = 0; j < metadata.getLength(); j++) {
                var meta = (org.w3c.dom.Element) metadata.item(j);
                if (!"android.appwidget.provider".equals(meta.getAttribute("android:name"))) continue;
                String xml = meta.getAttribute("android:resource").substring(1);
                var provider = parser.parse(new java.io.File("src/main/res/" + xml + ".xml")).getDocumentElement();
                String size = provider.getAttribute("android:targetCellWidth") + "×"
                        + provider.getAttribute("android:targetCellHeight");
                assertNull("duplicate " + size, found.put(size, receiver.getAttribute("android:name")));
                assertEquals("horizontal|vertical", provider.getAttribute("android:resizeMode"));
                assertEquals("fun.ssoo.quotapace.WidgetSettings", provider.getAttribute("android:configure"));
                // Before API 31 the launcher derives the grid from the minimum dp dimensions.
                int x = Integer.parseInt(provider.getAttribute("android:targetCellWidth"));
                int y = Integer.parseInt(provider.getAttribute("android:targetCellHeight"));
                assertEquals((70 * x - 30) + "dp", provider.getAttribute("android:minWidth"));
                assertEquals((70 * y - 30) + "dp", provider.getAttribute("android:minHeight"));
                String description = y == 1 ? (x >= 4 ? "strip" : "small") :
                        y == 2 ? (x == 2 ? "single" : "description") : y == 3 ? "resets" : "full";
                assertEquals("picker description " + size, "@string/widget_" + description,
                        provider.getAttribute("android:description"));
                String preview = provider.getAttribute("android:previewImage");
                assertEquals("preview for " + size, "@drawable/preview_" + size.replace('×', 'x'), preview);
                assertTrue("missing preview " + size, new java.io.File("src/main/res/drawable-nodpi/"
                        + preview.substring("@drawable/".length()) + ".png").isFile());
                assertEquals("false", receiver.getAttribute("android:exported"));
                assertEquals("1 update action for " + size, 1, countUpdates(receiver));
            }
        }
        assertEquals(".QuotaWidget", found.get("4×2"));
        assertTrue("missing native 5×2 preset", found.containsKey("5×2"));
        for (int y = 1; y <= 4; y++) for (int x = y; x <= 5; x++)
            assertTrue("missing " + x + "×" + y, found.containsKey(x + "×" + y));
    }

    private int countUpdates(org.w3c.dom.Element receiver) {
        var actions = receiver.getElementsByTagName("action");
        int n = 0;
        for (int i = 0; i < actions.getLength(); i++) {
            var action = (org.w3c.dom.Element) actions.item(i);
            if ("android.appwidget.action.APPWIDGET_UPDATE".equals(action.getAttribute("android:name"))) n++;
        }
        return n;
    }

    @Test public void sizesAdaptToActualBoundsAndPinnedPool() {
        assertEquals(1, WidgetPlan.rows(145, 170, 1f, ""));
        assertEquals(3, WidgetPlan.rows(300, 150, 1f, ""));
        assertEquals(3, WidgetPlan.rows(355, 285, 1f, ""));
        assertEquals(1, WidgetPlan.rows(355, 285, 1f, "codex"));
        assertEquals(1, WidgetPlan.rows(250, 140, 1.8f, ""));
        assertTrue(WidgetPlan.large(300, 1f));
        assertFalse(WidgetPlan.large(165, 1f));
    }

    @Test public void twoRowsOfGridSpaceStillShowAllThreeProviders() {
        for (int w : new int[]{180, 250, 320, 365}) {
            assertEquals("width " + w, 3, WidgetPlan.rows(w, 110, 1f, ""));
            assertEquals(1, WidgetPlan.rows(w, 110, 1f, "claude"));
        }
        assertEquals(3, WidgetPlan.rows(250, 110, 1.35f, ""));
        assertEquals(3, WidgetPlan.rows(220, 145, 1.35f, ""));
        assertEquals(3, WidgetPlan.rows(250, 40, 1f, ""));
        assertEquals(3, WidgetPlan.rows(320, 68, 1.2f, ""));
        assertEquals(1, WidgetPlan.rows(110, 40, 1f, ""));
        assertEquals(1, WidgetPlan.rows(40, 40, 1f, ""));
        assertEquals(2, WidgetPlan.rows(250, 110, 1f, java.util.List.of("claude", "opencode-go")));
        assertEquals(1, WidgetPlan.rows(110, 110, 1f, java.util.List.of("claude", "opencode-go")));
        assertEquals(2, WidgetPlan.rows(250, 40, 1f, java.util.List.of("claude", "gemini")));
        assertEquals(3, WidgetPlan.rows(250, 110, 1f, java.util.List.of("claude", "codex", "opencode-go")));
        assertEquals("OpenCode Go", Quota.label("opencode-go"));
        assertEquals(4, Quota.IDS.length);
    }

    @Test public void compactWidgetReservesTheAmountLineForModeAndValue() throws Exception {
        var xml = javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder()
                .parse(new java.io.File("src/main/res/layout/single.xml"));
        var labels = xml.getElementsByTagName("TextView");
        java.util.Map<String, org.w3c.dom.Node> rows = new java.util.HashMap<>();
        for (int i = 0; i < labels.getLength(); i++) {
            var label = (org.w3c.dom.Element) labels.item(i);
            rows.put(label.getAttribute("android:id"), label.getParentNode());
        }
        assertNotNull(rows.get("@+id/amount"));
        assertSame(rows.get("@+id/mode"), rows.get("@+id/amount"));
        assertNotSame(rows.get("@+id/pace"), rows.get("@+id/amount"));
        assertSame(rows.get("@+id/name"), rows.get("@+id/pace"));
    }

    @Test public void selectsResetBeforeRegularRefresh() {
        Quota.Summary s = Quota.summary("""
            {"schemaVersion":1,"revision":"v","generatedAt":"2026-01-01T00:00:00Z","pools":[
             {"id":"gemini","period":"7d","nextResetAt":"2026-01-01T00:09:00Z"}]}
            """);
        long now = Quota.time(s.generatedAt);
        assertEquals(now + 540000L, WidgetPlan.next(s, now));
        assertEquals(now + 2400000L, WidgetPlan.next(s, now + 600000L));
    }
}