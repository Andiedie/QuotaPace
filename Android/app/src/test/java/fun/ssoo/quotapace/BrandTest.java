package fun.ssoo.quotapace;

import java.io.File;
import javax.xml.parsers.DocumentBuilderFactory;
import org.junit.Test;
import org.w3c.dom.Element;
import org.w3c.dom.Node;
import static org.junit.Assert.*;

public class BrandTest {
    private Element first(Element parent) {
        Node node = parent.getFirstChild();
        while (!(node instanceof Element)) node = node.getNextSibling();
        return (Element) node;
    }

    @Test public void appShellAndWidgetStartWithAppIconThenName() throws Exception {
        for (String layout : new String[]{"screen", "widget"}) {
            File file = new File("src/main/res/layout/" + layout + ".xml");
            assertTrue("Missing shared layout " + layout, file.isFile());
            Element root = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).getDocumentElement();
            Element header = first(root);
            assertEquals("horizontal", header.getAttribute("android:orientation"));
            Element logo = first(header);
            assertEquals("@drawable/brand", logo.getAttribute("android:src"));
            Element title = (Element) header.getElementsByTagName("TextView").item(0);
            assertEquals("@string/app_name", title.getAttribute("android:text"));
        }
    }

    @Test public void narrowHeaderReservesSpaceForToolbarActions() throws Exception {
        var parser = DocumentBuilderFactory.newInstance().newDocumentBuilder();
        Element header = first(parser.parse(new File("src/main/res/layout/screen.xml")).getDocumentElement());
        Element title = (Element) header.getElementsByTagName("TextView").item(0);
        Element actions = (Element) header.getElementsByTagName("LinearLayout").item(0);
        assertEquals("wrap_content", actions.getAttribute("android:layout_width"));
        assertEquals("1", title.getAttribute("android:layout_weight"));
        assertEquals("uniform", title.getAttribute("android:autoSizeTextType"));
    }

    @Test public void emailActionsHaveDistinctIconsSizedLikeSync() throws Exception {
        var parser = DocumentBuilderFactory.newInstance().newDocumentBuilder();
        File dir = new File("src/main/res/drawable");
        Element sync = parser.parse(new File(dir, "ic_sync.xml")).getDocumentElement();
        var paths = new java.util.HashSet<String>();
        for (String icon : new String[]{"ic_eye", "ic_eye_off"}) {
            File file = new File(dir, icon + ".xml");
            assertTrue("Missing toolbar icon " + icon, file.isFile());
            Element vector = parser.parse(file).getDocumentElement();
            for (String dimension : new String[]{"android:width", "android:height"})
                assertEquals(sync.getAttribute(dimension), vector.getAttribute(dimension));
            String path = first(vector).getAttribute("android:pathData");
            assertTrue("Distinct eye icons", !path.isEmpty() && paths.add(path));
        }
    }

    @Test public void monitorShipsProviderArtworkAndContrastingDayNightTracks() throws Exception {
        for (String icon : new String[]{"brand", "claude", "codex", "gemini", "opencode"}) {
            File file = new File("src/main/res/drawable-nodpi/" + icon + ".png");
            assertTrue(icon, file.isFile());
            try (java.io.DataInputStream png = new java.io.DataInputStream(new java.io.FileInputStream(file))) {
                assertEquals(0x89504e470d0a1a0aL, png.readLong());
                assertEquals(13, png.readInt());
                assertEquals(0x49484452, png.readInt());
                assertTrue(png.readInt() >= 64);
                assertTrue(png.readInt() >= 64);
            }
        }
        for (String variant : new String[]{"values", "values-night"}) {
            File file = new File("src/main/res/" + variant + "/colors.xml");
            Element root = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).getDocumentElement();
            java.util.Map<String, String> palette = new java.util.HashMap<>();
            var colors = root.getElementsByTagName("color");
            for (int i = 0; i < colors.getLength(); i++) {
                Element color = (Element) colors.item(i);
                palette.put(color.getAttribute("name"), color.getTextContent());
            }
            assertEquals(variant.equals("values") ? "#FFFFFF" : "#1C1D20", palette.get("paper"));
            assertNotEquals(palette.get("fill"), palette.get("track"));
            assertNotEquals(palette.get("tick"), palette.get("limit"));
        }
    }
}
