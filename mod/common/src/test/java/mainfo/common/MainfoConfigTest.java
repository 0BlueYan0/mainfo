package mainfo.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class MainfoConfigTest {
    private static final MainfoConfig DEFAULTS = new MainfoConfig("", "127.0.0.1", 8765, 30, "http://127.0.0.1:8100");

    @TempDir
    Path dir;

    private MainfoConfig load(String content) throws IOException {
        Path file = dir.resolve("mainfo.properties");
        Files.writeString(file, content);
        return MainfoConfig.load(file);
    }

    @Test
    void missingFileIsCreatedWithDefaults() {
        Path file = dir.resolve("config/mainfo.properties");
        assertEquals(DEFAULTS, MainfoConfig.load(file));
        assertTrue(Files.exists(file));
        assertEquals(DEFAULTS, MainfoConfig.load(file), "the written file must read back the same");
    }

    @Test
    void readsEveryValue() throws IOException {
        assertEquals(new MainfoConfig("https://map.example", "0.0.0.0", 9000, 7, "https://10.0.0.2/map"), load("""
                public-url = https://map.example/
                bind = 0.0.0.0
                port = 9000
                retention-days = 7
                bluemap-url = https://10.0.0.2/map/
                """));
    }

    @Test
    void theSettingsForAppleAreRead() throws IOException {
        assertEquals(MainfoConfig.Apns.NONE, load("port=9000").apns());
        assertEquals(new MainfoConfig.Apns(
                "C:/keys/AuthKey.p8", "ABCDE12345", "TEAM123456", "app.other", "sandbox"), load("""
                apns-key-file = C:/keys/AuthKey.p8
                apns-key-id = ABCDE12345
                apns-team-id = TEAM123456
                apns-topic = app.other
                apns-environment = sandbox
                """).apns());
    }

    /** The notes which the owner reads before filling them in. */
    @Test
    void theNewFileExplainsTheKeyForApple() throws IOException {
        Path file = dir.resolve("new/mainfo.properties");
        assertEquals(MainfoConfig.Apns.NONE, MainfoConfig.load(file).apns());
        String written = Files.readString(file);
        for (String setting : new String[] {"apns-key-file=", "apns-key-id=", "apns-team-id=",
                "apns-topic=app.ccysoft.mainfo", "apns-environment=production"}) {
            assertTrue(written.contains("\n" + setting), setting);
        }
        assertTrue(written.contains("Write a path of Windows with /"), written);
        assertTrue(written.contains("Never put the key"), written);
    }

    @Test
    void existingFileIsNotRewritten() throws IOException {
        String content = "# mine\nport=9000\n";
        load(content);
        assertEquals(content, Files.readString(dir.resolve("mainfo.properties")));
    }

    @ParameterizedTest
    @ValueSource(strings = {"", "minecraft-assets=off", "minecraft-assets=", "minecraft-assets=yes",
        "minecraft-assets=true"})
    void nothingOfMojangIsDownloadedWithoutTheWord(String line) throws IOException {
        assertEquals(false, load(line).downloadAssets());
    }

    @ParameterizedTest
    @ValueSource(strings = {"minecraft-assets=download", "minecraft-assets =  Download "})
    void downloadTurnsItOn(String line) throws IOException {
        assertEquals(true, load(line).downloadAssets());
    }

    @Test
    void theTemplateSaysWhatDownloadingMeans() throws IOException {
        Path file = dir.resolve("new.properties");
        MainfoConfig.load(file);
        String template = Files.readString(file);
        assertTrue(template.contains("minecraft-assets=off"));
        assertTrue(template.contains("https://aka.ms/MinecraftEULA"));
        assertTrue(template.contains("mainfo/assets"));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "", "port=abc", "port=0", "port=70000", "bind=",
    })
    void badValuesFallBackToDefaults(String line) throws IOException {
        assertEquals(DEFAULTS, load(line));
    }

    @ParameterizedTest
    @ValueSource(strings = {"1", "5", "30", "1440", " 7 "})
    void theMinutesUntilAPlayerIsAwayAreRead(String minutes) throws IOException {
        assertEquals(Duration.ofMinutes(Integer.parseInt(minutes.trim())),
                load("afk-minutes =" + minutes).afkAfter());
    }

    @ParameterizedTest
    @ValueSource(strings = {"0", "-5", "1441", "2.5", "five", "", "5 minutes"})
    void unusableMinutesAreFiveAndTheLogSaysSo(String minutes) throws IOException {
        PrintStream original = System.err;
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        System.setErr(new PrintStream(bytes, true, StandardCharsets.UTF_8));
        try {
            assertEquals(Duration.ofMinutes(5), load("afk-minutes=" + minutes).afkAfter());
        } finally {
            System.setErr(original);
        }
        String log = bytes.toString(StandardCharsets.UTF_8);
        assertTrue(log.contains("afk-minutes must be a number from 1 to 1440, using 5"), log);
    }

    @Test
    void withoutTheSettingItIsFiveMinutes() throws IOException {
        assertEquals(Duration.ofMinutes(5), load("port=9000").afkAfter());
        assertEquals(Duration.ofMinutes(5), load("bind=\\u12").afkAfter(), "an unreadable file");
        Path file = dir.resolve("new/mainfo.properties");
        assertEquals(Duration.ofMinutes(5), MainfoConfig.load(file).afkAfter());
        assertTrue(Files.readString(file).contains("\nafk-minutes=5\n"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"bluemap-url=", "bluemap-url =   "})
    void anEmptyBlueMapAddressTurnsTheMapOff(String line) throws IOException {
        assertEquals("", load(line).bluemapUrl());
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "127.0.0.1:8100", "ftp://127.0.0.1", "file:///etc", "http://", "not a url",
        "http://user@127.0.0.1", "http://127.0.0.1?x=1", "http://127.0.0.1#x",
        "http://127.0.0.1:99999",
    })
    void anUnusableBlueMapAddressTurnsTheMapOff(String url) throws IOException {
        assertEquals("", load("bluemap-url=" + url).bluemapUrl());
    }

    @ParameterizedTest
    @ValueSource(strings = {"0", "-1", "x", "", "365 days", "99999999999"})
    void unusableRetentionKeepsEverything(String value) throws IOException {
        assertEquals(0, load("retention-days=" + value).retentionDays());
    }

    @ParameterizedTest
    @ValueSource(strings = {"public-url=\\uZZZZ", "retention-days=365\nbind=\\u12"})
    void unreadableContentKeepsEverything(String content) throws IOException {
        assertEquals(new MainfoConfig("", "127.0.0.1", 8765, 0, "http://127.0.0.1:8100"), load(content));
    }

    @Test
    void contentInAnotherEncodingKeepsEverything() throws IOException {
        Path file = dir.resolve("mainfo.properties");
        Files.write(file, "# \u4e2d\u6587\nretention-days=365\n".getBytes("Big5"));
        assertEquals(0, MainfoConfig.load(file).retentionDays());
    }

    @Test
    void unreadableFileKeepsEverything() throws IOException {
        Path directory = Files.createDirectory(dir.resolve("mainfo.properties"));
        assertEquals(new MainfoConfig("", "127.0.0.1", 8765, 0, "http://127.0.0.1:8100"), MainfoConfig.load(directory));
    }

    @Test
    void byteOrderMarkDoesNotHideTheFirstLine() throws IOException {
        assertEquals(365, load("\uFEFFretention-days=365\n").retentionDays());
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "", "http://a.example", "a.example", "https://", "https:///x", "not a url",
        "https://user@a.example", "https://a.example?x=1", "https://a.example#x",
        "https://a.example:99999",
    })
    void pairingNeedsAnHttpsAddress(String url) {
        Optional<String> problem = new MainfoConfig(url, "127.0.0.1", 8765, 30, "").pairingProblem();
        assertTrue(problem.orElseThrow().contains("public-url"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"https://a.example", "https://a.example:8443", "HTTPS://a.example"})
    void pairingWorksWithAnHttpsAddress(String url) {
        assertEquals(Optional.empty(), new MainfoConfig(url, "127.0.0.1", 8765, 30, "").pairingProblem());
    }
}
