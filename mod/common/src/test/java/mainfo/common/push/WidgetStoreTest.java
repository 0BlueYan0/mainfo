package mainfo.common.push;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import java.util.function.LongSupplier;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** The tokens of the widgets, and how long the server has been open since each was registered. */
class WidgetStoreTest {
    private static final UUID ALEX = UUID.randomUUID();
    private static final UUID SAM = UUID.randomUUID();
    private static final String ONE = "1a".repeat(32);
    private static final String TWO = "2b".repeat(32);

    @TempDir
    Path dir;

    private final Phones.Time time = new Phones.Time();
    private final LongSupplier nanos = () -> time.millis() * 1_000_000;

    private Path file() {
        return dir.resolve("widgets.json");
    }

    private WidgetStore open() throws IOException {
        return WidgetStore.open(file(), nanos);
    }

    private static List<String> devices(WidgetStore store) {
        return store.all().stream().map(WidgetStore.Registration::device).toList();
    }

    @Test
    void aRegistrationComesBackAfterARestart() throws IOException {
        WidgetStore store = open();
        store.put("phone", ALEX, ONE);
        assertEquals(Optional.of(new WidgetStore.Registration("phone", ALEX, ONE)),
                open().get("phone"));
    }

    @Test
    void aDeviceHasOneTokenAndATokenOneDevice() throws IOException {
        WidgetStore store = open();
        store.put("phone", ALEX, ONE);
        store.put("phone", ALEX, TWO);
        assertEquals(TWO, store.get("phone").orElseThrow().token());
        store.put("tablet", SAM, TWO);
        assertEquals(List.of("tablet"), devices(store));
        assertEquals(List.of("tablet"), devices(open()));
    }

    @Test
    void anOldTokenDoesNotRemoveANewOne() throws IOException {
        WidgetStore store = open();
        store.put("phone", ALEX, TWO);
        store.remove("phone", ONE);
        assertEquals(List.of("phone"), devices(store));
        store.remove("phone", TWO);
        assertEquals(List.of(), devices(store));
        assertEquals(List.of(), devices(open()));
    }

    @Test
    void onlyOpenTimeCounts() throws IOException {
        WidgetStore store = open();
        store.put("phone", ALEX, ONE);
        time.advance(Duration.ofHours(23));
        store.expire(true);
        // Closed for longer than the whole lifetime.
        time.advance(Duration.ofHours(30));
        WidgetStore later = open();
        later.expire(false);
        assertEquals(List.of("phone"), devices(later));
        time.advance(Duration.ofMinutes(59));
        later.expire(false);
        assertEquals(List.of("phone"), devices(later));
        time.advance(Duration.ofMinutes(1));
        later.expire(false);
        assertEquals(List.of(), devices(later));
        assertEquals(List.of(), devices(open()));
    }

    @Test
    void registeringAgainStartsAgain() throws IOException {
        WidgetStore store = open();
        store.put("phone", ALEX, ONE);
        time.advance(Duration.ofHours(23));
        store.put("phone", ALEX, ONE);
        time.advance(Duration.ofHours(23));
        store.expire(false);
        assertEquals(List.of("phone"), devices(store));
    }

    @Test
    void anEmptyStoreIsNotWritten() throws IOException {
        WidgetStore store = open();
        store.expire(true);
        assertFalse(Files.exists(file()));
    }

    @Test
    void abrokenFileIsSetAside() throws IOException {
        for (String broken : new String[] {"not json " + ONE, "{\"devices\":[{\"token\":\"x\"}]}"}) {
            Files.writeString(file(), broken);
            assertEquals(List.of(), devices(open()));
            assertFalse(Files.exists(file()));
        }
    }

    @Test
    void anUnreadableFileStopsTheStart() throws IOException {
        Files.createDirectory(file());
        assertThrows(IOException.class, this::open);
    }

    @Test
    void aFailureToSaveChangesNothingButARemovalStays() throws IOException {
        WidgetStore store = open();
        store.put("phone", ALEX, ONE);
        Files.createDirectory(dir.resolve("widgets.json.tmp"));
        assertThrows(UncheckedIOException.class, () -> store.put("tablet", SAM, TWO));
        assertEquals(List.of("phone"), devices(store));
        store.remove("phone");
        assertEquals(List.of(), devices(store));
    }

    @Test
    void nothingPrintsTheToken() throws IOException {
        WidgetStore store = open();
        store.put("phone", ALEX, ONE);
        String printed = store + " " + store.get("phone").orElseThrow() + store.all();
        assertTrue(printed.contains("phone"), printed);
        assertFalse(printed.contains(ONE), printed);
    }
}
