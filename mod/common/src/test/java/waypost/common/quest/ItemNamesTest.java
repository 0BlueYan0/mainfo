package waypost.common.quest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static waypost.common.quest.FakeAssets.write;
import static waypost.common.quest.FakeAssets.zip;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ItemNamesTest {
    @TempDir
    Path dir;

    private Map<String, String> read(byte[] mojang, Path... roots) throws IOException {
        try (AssetFiles assets = AssetFiles.open(List.of(roots), null)) {
            return ItemNames.read(assets, mojang);
        }
    }

    private static byte[] json(String content) {
        return content.getBytes(StandardCharsets.UTF_8);
    }

    @Test
    void laterModsAndAllModsComeBeforeMojang() throws IOException {
        write(dir.resolve("a/assets/a/lang/zh_tw.json"), "{\"x\":\"a\",\"y\":\"a\"}");
        write(dir.resolve("b/assets/a/lang/zh_tw.json"), "{\"y\":\"b\"}");
        write(dir.resolve("b/assets/a/lang/zh_cn.json"), "{\"z\":\"cn\"}");
        assertEquals(Map.of("x", "a", "y", "b", "m", "mojang"),
                read(json("{\"x\":\"mojang\",\"m\":\"mojang\"}"),
                        dir.resolve("a/assets"), dir.resolve("b/assets")));
    }

    @Test
    void brokenFilesAreLeftOutAndSloppyOnesRead() throws IOException {
        write(dir.resolve("a/assets/bom/lang/zh_tw.json"), "\uFEFF// note\n{'x': 'yes', \"n\": 5}");
        write(dir.resolve("a/assets/broken/lang/zh_tw.json"), "{\"x\":");
        write(dir.resolve("a/assets/array/lang/zh_tw.json"), "[1]");
        write(dir.resolve("a/assets/deep/lang/zh_tw.json"), "[".repeat(100_000));
        write(dir.resolve("a/assets/object/lang/zh_tw.json"), "{\"o\":{},\"y\":\"also\"}");
        assertEquals(Map.of("x", "yes", "y", "also"), read(null, dir.resolve("a/assets")));
        assertEquals(Map.of("x", "yes", "y", "also"),
                read(json("not json"), dir.resolve("a/assets"), dir.resolve("missing/assets")));
    }

    @Test
    void jarsInsideModsAreRead() throws IOException {
        byte[] inner = zip(Map.of("assets/inner/lang/zh_tw.json", json("{\"x\":\"inner\",\"o\":\"inner\"}")));
        write(dir.resolve("mod/META-INF/jarjar/inner.jar"), inner);
        write(dir.resolve("mod/META-INF/jarjar/broken.jar"), "not a zip");
        write(dir.resolve("mod/assets/mod/lang/zh_tw.json"), "{\"o\":\"outer\"}");
        assertEquals(Map.of("x", "inner", "o", "outer"), read(null, dir.resolve("mod/assets")));
    }
}
