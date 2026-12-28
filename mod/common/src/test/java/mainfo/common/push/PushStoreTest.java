package mainfo.common.push;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.UUID;
import mainfo.common.PlayerRef;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class PushStoreTest {
    @TempDir
    Path dir;

    private static final UUID ALEX = UUID.randomUUID();

    private static PushStore.Settings settings(String device, UUID player, String url) {
        return new PushStore.Settings(device, player, new PushTarget.Bark(url), "en", true, false, true, false, true,
                true, List.of(new PlayerRef(UUID.randomUUID(), "Sam")), false);
    }

    @Test
    void settingsSurviveARestart() throws IOException {
        Path file = dir.resolve("push.json");
        PushStore.Settings mine = settings("a", ALEX, "https://bark.example/key001");
        PushStore.open(file).put(mine);
        PushStore.open(file).markFailed("a", mine.target());
        assertEquals(mine.failed(true), PushStore.open(file).get("a").orElseThrow());
        assertTrue(PushStore.open(file).get("a").orElseThrow().quest());
    }

    @Test
    void aFileFromBeforeQuestsIsRead() throws IOException {
        Path file = dir.resolve("push.json");
        PushStore.open(file).put(settings("a", ALEX, "https://bark.example/key001"));
        String written = Files.readString(file);
        assertTrue(written.contains("\"quest\":true"));
        Files.writeString(file, written.replace(",\"quest\":true", ""));
        assertFalse(PushStore.open(file).get("a").orElseThrow().quest());
    }

    @Test
    void onePlayerHasAnAddressOnOneDevice() throws IOException {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        store.put(settings("a", ALEX, "https://bark.example/key001"));
        store.put(settings("b", UUID.randomUUID(), "https://bark.example/key001"));
        store.put(settings("c", ALEX, "https://bark.example/key001"));
        assertTrue(store.get("a").isEmpty());
        assertTrue(store.get("b").isPresent(), "another player's");
        assertTrue(store.get("c").isPresent());
    }

    @Test
    void anOldFailureDoesNotStopANewAddress() throws IOException {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        store.put(settings("a", ALEX, "https://bark.example/key002"));
        store.markFailed("a", new PushTarget.Bark("https://bark.example/key001"));
        assertFalse(store.get("a").orElseThrow().failed());
    }

    /** A change that reads and saves must not lose a failure that is found in between. */
    @Test
    void aFailureFoundDuringAChangeIsNotForgotten() throws Exception {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        String url = "https://bark.example/key001";
        store.put(settings("a", ALEX, url));
        Thread failing = new Thread(() -> store.markFailed("a", new PushTarget.Bark(url)));
        store.update("a", stored -> {
            failing.start();
            // Either it waits for this change, or it is over before the change is saved.
            while (failing.getState() != Thread.State.BLOCKED
                    && failing.getState() != Thread.State.TERMINATED) {
                Thread.onSpinWait();
            }
            return stored.orElseThrow();
        });
        failing.join(5000);
        assertTrue(store.get("a").orElseThrow().failed());
    }

    private static PushStore.Settings apple(String device, UUID player, String token) {
        return new PushStore.Settings(device, player, new PushTarget.Apple(token, KEY), "en",
                true, false, true, false, true, true, List.of(), false);
    }

    private static final String KEY = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=";
    private static final String TOKEN = "0a".repeat(32);

    @Test
    void settingsForAppleSurviveARestart() throws IOException {
        Path file = dir.resolve("push.json");
        PushStore.Settings mine = apple("a", ALEX, TOKEN);
        PushStore.open(file).put(mine);
        assertEquals(mine, PushStore.open(file).get("a").orElseThrow());
        PushStore.open(file).markFailed("a", mine.target());
        assertEquals(mine.failed(true), PushStore.open(file).get("a").orElseThrow());
        assertFalse(mine.toString().contains(TOKEN) || mine.toString().contains(KEY));
        assertFalse(mine.target().toString().contains(TOKEN)
                || mine.target().toString().contains(KEY));
    }

    @Test
    void theAnswerToTheAppHasNeitherTokenNorKey() {
        String answer = apple("a", ALEX, TOKEN).toResponse().toString();
        assertFalse(answer.contains(TOKEN) || answer.contains(KEY), answer);
        assertTrue(answer.contains("\"tokenHash\""), answer);
    }

    /** It is the same app on the same phone, whoever paired it. */
    @Test
    void aTokenOfAppleIsOnOneDeviceOnly() throws IOException {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        store.put(apple("a", ALEX, TOKEN));
        store.put(apple("b", UUID.randomUUID(), TOKEN));
        assertTrue(store.get("a").isEmpty());
        assertTrue(store.get("b").isPresent());
        store.put(apple("c", ALEX, "0b".repeat(32)));
        assertTrue(store.get("b").isPresent());
    }

    /** The app was deleted and installed again, which makes a new key. */
    @Test
    void aTokenOfAppleWithANewKeyReplacesTheOldOne() throws IOException {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        store.put(apple("a", ALEX, TOKEN));
        store.put(new PushStore.Settings("b", ALEX,
                new PushTarget.Apple(TOKEN, "B" + KEY.substring(1)), "en",
                true, false, true, false, true, true, List.of(), false));
        assertEquals(List.of("b"), store.all().stream().map(PushStore.Settings::device).toList());
    }

    @Test
    void anOldTokenOrKeyDoesNotFailTheNewOne() throws IOException {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        store.put(apple("a", ALEX, TOKEN));
        store.markFailed("a", new PushTarget.Apple(TOKEN, "B" + KEY.substring(1)));
        assertFalse(store.get("a").orElseThrow().failed());
    }

    /** A way of a newer version is left out, not read as broken. */
    @Test
    void anUnknownWayIsSkipped() throws IOException {
        Path file = dir.resolve("push.json");
        PushStore.open(file).put(settings("a", ALEX, "https://bark.example/key001"));
        Files.writeString(file, Files.readString(file)
                .replace("\"method\":\"bark\"", "\"method\":\"pigeon\""));
        assertTrue(PushStore.open(file).all().isEmpty());
        assertTrue(Files.exists(file));
    }

    @Test
    void aBrokenFileIsSetAside() throws IOException {
        Path file = dir.resolve("push.json");
        Files.writeString(file, "{\"devices\":[{");
        assertTrue(PushStore.open(file).all().isEmpty());
        assertTrue(Files.exists(dir.resolve("push.json.broken-1")));
        assertFalse(Files.exists(file));
    }
}
