package waypost.common.quest;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static waypost.common.quest.FakeAssets.BLUE;
import static waypost.common.quest.FakeAssets.CLEAR;
import static waypost.common.quest.FakeAssets.RED;
import static waypost.common.quest.FakeAssets.flat;
import static waypost.common.quest.FakeAssets.png;
import static waypost.common.quest.FakeAssets.write;

import java.awt.image.BufferedImage;
import java.io.IOException;
import java.nio.file.FileSystem;
import java.nio.file.FileSystems;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.Stream;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ItemPicturesTest {
    @TempDir
    Path dir;
    private Path assets;

    @BeforeEach
    void folders() {
        assets = dir.resolve("mod/assets");
    }

    private ItemPictures open(Path... roots) {
        ItemPictures pictures = new ItemPictures(dir.resolve("quest-icons"),
                new GameFiles("1.21.1", dir, List.of(roots)));
        pictures.start();
        return pictures;
    }

    private static Map<String, String> find(ItemPictures pictures, String... items) {
        pictures.request(Set.of(items));
        pictures.settle();
        return pictures.codes();
    }

    private void model(String name, String json) throws IOException {
        write(assets.resolve("a/models/" + name + ".json"), json);
    }

    private void texture(String name, byte[] content) throws IOException {
        write(assets.resolve("a/textures/" + name + ".png"), content);
    }

    @Test
    void aFlatPictureHasTheHashOfItsContentAsName() throws Exception {
        flat(assets, "a", "gem", png(16, 16, RED));
        try (ItemPictures pictures = open(assets)) {
            String code = find(pictures, "a:gem", "a:nothing").get("a:gem");
            byte[] content = pictures.picture(code);
            assertEquals(code, hash(content));
            assertEquals(RED, FakeAssets.read(content).getRGB(3, 3));
            assertEquals(Set.of("a:gem"), pictures.codes().keySet());
        }
    }

    private static String hash(byte[] content) throws NoSuchAlgorithmException {
        return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(content))
                .substring(0, 32);
    }

    @Test
    void laterFoldersWin() throws IOException {
        flat(assets, "a", "gem", png(16, 16, RED));
        Path kubejs = dir.resolve("kubejs/assets");
        write(kubejs.resolve("a/textures/item/gem.png"), png(16, 16, BLUE));
        try (ItemPictures pictures = open(assets, kubejs)) {
            byte[] content = pictures.picture(find(pictures, "a:gem").get("a:gem"));
            assertEquals(BLUE, FakeAssets.read(content).getRGB(0, 0));
        }
    }

    @Test
    void layersAreLaidOnTopOfEachOther() throws IOException {
        model("item/egg", "{\"parent\":\"item/generated\",\"textures\":"
                + "{\"layer0\":\"a:item/base\",\"layer1\":\"a:item/dot\"}}");
        texture("item/base", png(16, 16, RED));
        BufferedImage dot = new BufferedImage(16, 16, BufferedImage.TYPE_INT_ARGB);
        dot.setRGB(1, 1, BLUE);
        texture("item/dot", png(dot));
        try (ItemPictures pictures = open(assets)) {
            BufferedImage result = FakeAssets.read(
                    pictures.picture(find(pictures, "a:egg").get("a:egg")));
            assertEquals(BLUE, result.getRGB(1, 1));
            assertEquals(RED, result.getRGB(2, 2));
        }
    }

    @Test
    void aBlockNeedsASideWithoutHoles() throws IOException {
        model("block/cube", "{\"textures\":{\"particle\":\"#side\"}}");
        model("item/solid", "{\"parent\":\"a:block/cube\",\"textures\":{\"side\":\"a:block/solid\"}}");
        model("item/holes", "{\"parent\":\"a:block/cube\",\"textures\":{\"side\":\"a:block/holes\"}}");
        model("item/second", "{\"textures\":{\"front\":\"a:block/holes\",\"top\":\"a:block/solid\"}}");
        texture("block/solid", png(16, 16, RED));
        BufferedImage holes = FakeAssets.read(png(16, 16, RED));
        holes.setRGB(0, 0, CLEAR);
        texture("block/holes", png(holes));
        try (ItemPictures pictures = open(assets)) {
            assertEquals(Set.of("a:solid", "a:second"),
                    find(pictures, "a:solid", "a:holes", "a:second").keySet());
        }
    }

    @Test
    void onlyTheFirstFrameOfAnAnimationAndNeverMoreThanSixtyFour() throws IOException {
        BufferedImage frames = new BufferedImage(16, 48, BufferedImage.TYPE_INT_ARGB);
        for (int y = 0; y < 48; y++) {
            for (int x = 0; x < 16; x++) {
                frames.setRGB(x, y, y < 16 ? RED : BLUE);
            }
        }
        flat(assets, "a", "moving", png(frames));
        flat(assets, "a", "large", png(256, 256, BLUE));
        flat(assets, "a", "wide", png(32, 16, RED));
        flat(assets, "a", "huge", png(2048, 2048, RED));
        try (ItemPictures pictures = open(assets)) {
            Map<String, String> codes = find(pictures, "a:moving", "a:large", "a:wide", "a:huge");
            assertEquals(Set.of("a:moving", "a:large"), codes.keySet());
            BufferedImage moving = FakeAssets.read(pictures.picture(codes.get("a:moving")));
            assertEquals(16, moving.getHeight());
            assertEquals(RED, moving.getRGB(8, 15));
            BufferedImage large = FakeAssets.read(pictures.picture(codes.get("a:large")));
            assertEquals(64, large.getWidth());
            assertEquals(BLUE, large.getRGB(63, 63));
        }
    }

    @Test
    void brokenAndCircularModelsEnd() throws IOException {
        model("item/a", "{\"parent\":\"a:item/b\"}");
        model("item/b", "{\"parent\":\"a:item/a\",\"textures\":{\"layer0\":\"#x\",\"x\":\"#layer0\"}}");
        model("item/broken", "{\"textures\":");
        model("item/deep", "[".repeat(100_000));
        model("item/types", "{\"parent\":5,\"textures\":{\"layer0\":{}}}");
        model("item/away", "{\"parent\":\"item/generated\",\"textures\":{\"layer0\":\"a:../../secret\"}}");
        model("item/notpng", "{\"parent\":\"item/generated\",\"textures\":{\"layer0\":\"a:item/notpng\"}}");
        texture("item/notpng", "GIF89a".getBytes());
        flat(assets, "a", "fine", png(16, 16, RED));
        write(dir.resolve("mod/secret.png"), png(16, 16, RED));
        try (ItemPictures pictures = open(assets)) {
            assertEquals(Set.of("a:fine"), find(pictures, "a:a", "a:b", "a:broken", "a:deep",
                    "a:types", "a:away", "a:notpng", "a:fine", "a:../fine", "nonsense", "").keySet());
        }
    }

    @Test
    void onlyNamesThatStandForAPictureFindOne() throws IOException {
        flat(assets, "a", "gem", png(16, 16, RED));
        write(dir.resolve("quest-icons/00000000000000000000000000000000.png"), png(1, 1, RED));
        try (ItemPictures pictures = open(assets)) {
            find(pictures, "a:gem");
            assertNull(pictures.picture("00000000000000000000000000000000"));
            assertNull(pictures.picture("../quest-icons/index"));
            assertNull(pictures.picture("x"));
        }
    }

    @Test
    void theNextStartLooksOnlyAgainIfTheModsChanged() throws IOException {
        flat(assets, "a", "gem", png(16, 16, RED));
        String code;
        try (ItemPictures pictures = open(assets)) {
            code = find(pictures, "a:gem").get("a:gem");
        }
        try (ItemPictures pictures = open(assets)) {
            pictures.settle();
            assertEquals(Map.of("a:gem", code), pictures.codes(), "known before anyone asks");
            assertEquals(0, pictures.searches());
            find(pictures, "a:gem");
            assertEquals(0, pictures.searches());
        }
        flat(assets, "a", "other", png(16, 16, BLUE));
        try (ItemPictures pictures = open(assets)) {
            find(pictures, "a:gem", "a:other");
            assertEquals(2, pictures.searches());
        }
    }

    /** Java gives a folder that has no entry of its own the time at which the jar was opened. */
    @Test
    void aJarWithoutFoldersIsStillTheSameAtTheNextStart() throws Exception {
        Path jar = dir.resolve("mod.jar");
        write(jar, FakeAssets.zip(Map.of(
                "assets/a/textures/item/gem.png", png(16, 16, RED),
                "assets/a/models/item/gem.json",
                "{\"parent\":\"item/generated\",\"textures\":{\"layer0\":\"a:item/gem\"}}".getBytes())));
        for (int searches = 1; searches >= 0; searches--) {
            try (FileSystem zip = FileSystems.newFileSystem(jar);
                    ItemPictures pictures = open(zip.getPath("assets"))) {
                assertEquals(Set.of("a:gem"), find(pictures, "a:gem").keySet());
                assertEquals(searches, pictures.searches());
            }
            Thread.sleep(1100);
        }
        write(jar, FakeAssets.zip(Map.of("assets/a/textures/item/gem.png", png(16, 16, BLUE))));
        try (FileSystem zip = FileSystems.newFileSystem(jar);
                ItemPictures pictures = open(zip.getPath("assets"))) {
            find(pictures, "a:gem");
            assertEquals(1, pictures.searches(), "another jar under the same name");
        }
    }

    /** NeoForge numbers the jars it opens, in another order every time. */
    @Test
    void aJarInsideAJarChangesWithTheOuterOne() throws IOException {
        Path jar = dir.resolve("mod.jar");
        write(jar, "one");
        String outer = "union:" + jar.toUri().getRawPath();
        String inner = "_/META-INF/jarjar/b.jar!/assets";
        String first = inside(outer + "%230" + inner);
        assertEquals(first, inside(outer + "%2317" + inner));
        write(jar, "three");
        assertNotEquals(first, inside(outer + "%230" + inner));
    }

    private static String inside(String uri) {
        return ItemPictures.inJar(uri, "opened " + System.nanoTime());
    }

    @Test
    void aPictureThatCannotBeSavedOnceIsNotForgotten() throws IOException {
        flat(assets, "a", "gem", png(16, 16, RED));
        String code;
        try (ItemPictures pictures = open(assets)) {
            code = find(pictures, "a:gem").get("a:gem");
        }
        Path saved = dir.resolve("quest-icons");
        Files.delete(saved.resolve(code + ".png"));
        Files.delete(saved.resolve("index.json"));
        // Writing to a folder fails, like a full disk or a file a scanner holds.
        Files.createDirectory(saved.resolve(code + ".png.tmp"));
        try (ItemPictures pictures = open(assets)) {
            assertEquals(code, find(pictures, "a:gem").get("a:gem"));
            assertTrue(pictures.picture(code) != null);
        }
        Files.delete(saved.resolve(code + ".png.tmp"));
        try (ItemPictures pictures = open(assets)) {
            assertEquals(code, find(pictures, "a:gem").get("a:gem"));
            assertTrue(pictures.picture(code) != null);
        }
    }

    /** An interrupt closes a jar of a mod for good while it is being read. */
    @Test
    void closingDoesNotInterruptAndDoesNotWaitLong() throws Exception {
        Busy busy = new Busy();
        ItemPictures pictures = open(assets);
        pictures.run(busy);
        busy.closeAndCheck(pictures::close);
        assertEquals(java.time.Duration.ofSeconds(1), ItemPictures.CLOSE_WAIT);
    }

    @Test
    void brokenFilesCountAsMissing() throws IOException {
        flat(assets, "a", "gem", png(16, 16, RED));
        String code;
        try (ItemPictures pictures = open(assets)) {
            code = find(pictures, "a:gem").get("a:gem");
        }
        Path saved = dir.resolve("quest-icons/" + code + ".png");
        byte[] good = Files.readAllBytes(saved);
        Files.writeString(saved, "half");
        try (ItemPictures pictures = open(assets)) {
            find(pictures, "a:gem");
            assertArrayEquals(good, pictures.picture(code));
        }
        Files.writeString(dir.resolve("quest-icons/index.json"), "{\"source\":");
        try (ItemPictures pictures = open(assets)) {
            assertEquals(code, find(pictures, "a:gem").get("a:gem"));
        }
    }

    @Test
    void theGameFileBringsThePicturesOfTheGame() throws IOException {
        Path jar = dir.resolve("client.jar");
        write(jar, FakeAssets.zip(Map.of(
                "assets/minecraft/models/item/stick.json",
                "{\"parent\":\"item/generated\",\"textures\":{\"layer0\":\"item/stick\"}}".getBytes(),
                "assets/minecraft/textures/item/stick.png", png(16, 16, RED))));
        try (ItemPictures pictures = open(assets)) {
            assertTrue(find(pictures, "minecraft:stick").isEmpty());
            pictures.gameJar(jar, "1234");
            pictures.settle();
            assertFalse(pictures.codes().isEmpty());
            assertNotEquals(null, pictures.picture(pictures.codes().get("minecraft:stick")));
        }
        try (Stream<Path> files = Files.list(dir.resolve("quest-icons"))) {
            assertEquals(2, files.count());
        }
    }
}
