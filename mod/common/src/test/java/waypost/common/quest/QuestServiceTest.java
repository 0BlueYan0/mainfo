package waypost.common.quest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class QuestServiceTest {
    private static final Duration PATIENCE = Duration.ofSeconds(30);

    @TempDir
    Path dir;

    private static final class Time extends Clock {
        volatile Instant now = Instant.EPOCH;

        @Override
        public Instant instant() {
            return now;
        }

        @Override
        public ZoneId getZone() {
            return ZoneOffset.UTC;
        }

        @Override
        public Clock withZone(ZoneId zone) {
            return this;
        }
    }

    /** One quest named like the stick of the game. */
    private static final QuestSource STICK = new QuestSource() {
        @Override
        public CompletableFuture<QuestBook> book(String language) {
            QuestBook.Quest quest = new QuestBook.Quest("1",
                    new QuestBook.Name("Stick", "item.minecraft.stick"), 0, 0, "circle", 1,
                    List.of(), 0, List.of(), null, false, false, List.of(), List.of(), List.of());
            return CompletableFuture.completedFuture(new QuestBook(List.of(), List.of(
                    new QuestBook.Chapter("C", QuestBook.Name.NONE, null, List.of(quest),
                            List.of()))));
        }

        @Override
        public CompletableFuture<QuestState> state(UUID player) {
            return CompletableFuture.completedFuture(new QuestState(Set.of("C"), Map.of("1",
                    new QuestState.Entry(false, true, 0, List.of(), false,
                            QuestState.Hidden.NOTHING))));
        }

        @Override
        public long revision() {
            return 1;
        }
    };

    private GameFiles files() {
        return new GameFiles("1.21.1", dir, List.of());
    }

    /** Without the downloader there is no code left that could reach Mojang. */
    @Test
    void thereIsNoDownloaderUnlessTheOwnerAskedForIt() {
        try (QuestService off = new QuestService(null, files(), dir, false, Clock.systemUTC(), PATIENCE);
                QuestService on = new QuestService(null, files(), dir, true, Clock.systemUTC(), PATIENCE)) {
            assertEquals(false, off.downloads());
            assertEquals(true, on.downloads());
        }
    }

    @Test
    void theChineseNamesOfTheGameReachTheBook() throws Exception {
        try (FakeMojang mojang = new FakeMojang(new byte[100]);
                QuestService service = new QuestService(
                        STICK, files(), dir, mojang::open, Clock.systemUTC(), PATIENCE)) {
            service.start();
            long end = System.nanoTime() + Duration.ofSeconds(20).toNanos();
            while (true) {
                String book = new String(service.ask("zh-Hant", new UUID(0, 1)).book().json(),
                        StandardCharsets.UTF_8);
                if (book.contains("\u6728\u68d2")) {
                    break;
                }
                assertTrue(System.nanoTime() < end, book);
                Thread.sleep(50);
            }
        }
    }

    @Test
    void aTitleIsTheSameOutsideTheBook() throws Exception {
        QuestBook.Name stick = new QuestBook.Name("Stick", "item.minecraft.stick");
        try (FakeMojang mojang = new FakeMojang(new byte[100]);
                QuestService service = new QuestService(
                        STICK, files(), dir, mojang::open, Clock.systemUTC(), PATIENCE)) {
            assertEquals("Stick", service.title(stick, "zh-Hant"), "before the names are read");
            service.start();
            long end = System.nanoTime() + Duration.ofSeconds(20).toNanos();
            while (!"\u6728\u68d2".equals(service.title(stick, "zh-Hant"))) {
                assertTrue(System.nanoTime() < end, service.title(stick, "zh-Hant"));
                Thread.sleep(50);
            }
            assertEquals("Stick", service.title(stick, "en"));
            assertEquals("Red & Blue Souls", service.title(
                    new QuestBook.Name("&bRed & Blue &#27AEB9Souls", null), "en"));
            assertNull(service.title(new QuestBook.Name("&a&l", null), "en"));
            assertNull(service.title(QuestBook.Name.NONE, "zh-Hant"));
            assertNull(service.title(null, "en"));
        }
    }

    @Test
    void oldStatesAreDroppedWhenANewOneComes() {
        Time time = new Time();
        try (QuestService service =
                new QuestService(STICK, files(), dir, false, time, PATIENCE)) {
            for (int i = 0; i < 3; i++) {
                service.ask("en", new UUID(0, i));
            }
            assertEquals(3, service.keptStates());
            time.now = time.now.plusSeconds(11);
            service.ask("en", new UUID(0, 9));
            assertEquals(1, service.keptStates());
        }
    }

    @Test
    void closingDoesNotInterruptTheReadingOfNames() throws Exception {
        Busy busy = new Busy();
        QuestService service =
                new QuestService(STICK, files(), dir, false, Clock.systemUTC(), PATIENCE);
        service.onNamesThread(busy);
        busy.closeAndCheck(service::close);
    }
}
