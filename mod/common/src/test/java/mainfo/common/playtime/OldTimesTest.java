package mainfo.common.playtime;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.io.PrintStream;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** The play time the game itself has counted, read from its files of statistics. */
class OldTimesTest {
    private static final UUID ALEX = UUID.fromString("36532b5e-c442-3dbb-a24c-c7e55d0f979a");
    private static final UUID SAM = UUID.fromString("f532bcd7-7c7f-3a67-b540-4530d9614222");

    @TempDir
    Path dir;

    private void file(String name, String content) throws IOException {
        Files.writeString(dir.resolve(name), content);
    }

    private static String ticks(String number) {
        return "{\"stats\":{\"minecraft:custom\":{\"minecraft:play_time\":" + number + "}}}";
    }

    @Test
    void theFilesOfTheGameAreRead() throws URISyntaxException {
        Path real = Path.of(OldTimesTest.class.getResource("/stats").toURI());
        assertEquals(Map.of(ALEX, 902352, SAM, 820), OldTimes.read(real));
    }

    @Test
    void aFolderThatIsNotThereHasNobody() {
        assertEquals(Map.of(), OldTimes.read(dir.resolve("stats")));
    }

    /** A file which would be read, but for the spaces which bring it to this length. */
    private void padded(UUID player, int length) throws IOException {
        byte[] spaces = new byte[64 * 1024];
        Arrays.fill(spaces, (byte) ' ');
        byte[] content = ticks("5").getBytes(StandardCharsets.UTF_8);
        try (OutputStream out = Files.newOutputStream(dir.resolve(player + ".json"))) {
            out.write(content);
            for (int left = length - content.length; left > 0; left -= spaces.length) {
                out.write(spaces, 0, Math.min(left, spaces.length));
            }
        }
    }

    @Test
    void aFileOverSixteenMegabytesIsSkippedAndTheOthersAreRead() throws IOException {
        padded(ALEX, 16 * 1024 * 1024 + 1);
        padded(SAM, 16 * 1024 * 1024);
        PrintStream original = System.err;
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        System.setErr(new PrintStream(bytes, true, StandardCharsets.UTF_8));
        Map<UUID, Integer> read;
        try {
            read = OldTimes.read(dir);
        } finally {
            System.setErr(original);
        }
        assertEquals(Map.of(SAM, 5), read);
        String log = bytes.toString(StandardCharsets.UTF_8);
        assertEquals(true, log.contains("1 files"), log);
    }

    @Test
    void whoHasAFileIsKnownWithoutReadingIt() throws IOException {
        file(ALEX + ".json", "not json");
        file(SAM + ".json", ticks("5"));
        file("notes.json", ticks("5"));
        file("1-2-3-4-5.json", ticks("5"));
        file(new UUID(3, 0) + ".dat", ticks("5"));
        assertEquals(Set.of(ALEX, SAM), OldTimes.players(dir));
        assertEquals(Set.of(), OldTimes.players(dir.resolve("stats")));
        assertEquals(Set.of(), OldTimes.players(dir.resolve(SAM + ".json")), "not a folder");
    }

    @Test
    void whatCannotBeReadIsSkippedAndCounted() throws IOException {
        List<String> broken = List.of("", "{\"stats\":{\"minecraft:cus", "not json", "[1]",
                "{\"stats\":5}", ticks("-1"), ticks("2147483648"), ticks("1.5"), ticks("\"5\""),
                ticks("null"), ticks("{}"), "[".repeat(100_000));
        for (int i = 0; i < broken.size(); i++) {
            file(new UUID(0, i) + ".json", broken.get(i));
        }
        file("notes.json", ticks("5"));
        file("1-2-3-4-5.json", ticks("5"));
        Files.createDirectory(dir.resolve(new UUID(1, 0) + ".json"));
        file("readme.txt", "not counted");
        file(ALEX.toString().toUpperCase() + ".json", ticks("2147483647"));
        file(SAM + ".json", "{\"stats\":{\"minecraft:custom\":{\"minecraft:jump\":3}}}");
        file(new UUID(2, 0) + ".json", "{\"stats\":{},\"DataVersion\":3955}");

        PrintStream original = System.err;
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        System.setErr(new PrintStream(bytes, true, StandardCharsets.UTF_8));
        Map<UUID, Integer> read;
        try {
            read = OldTimes.read(dir);
        } finally {
            System.setErr(original);
        }
        assertEquals(Map.of(ALEX, Integer.MAX_VALUE, SAM, 0, new UUID(2, 0), 0), read);
        String log = bytes.toString(StandardCharsets.UTF_8);
        assertEquals(1, log.lines().count(), log);
        assertEquals(true, log.contains((broken.size() + 3) + " files"), log);
    }
}
