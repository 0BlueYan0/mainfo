package mainfo.common.playtime;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Predicate;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Time counted as played or away, what is kept of it, and the lists made from it. */
class PlayTimesTest {
    private static final UUID ALEX = UUID.fromString("36532b5e-c442-3dbb-a24c-c7e55d0f979a");
    private static final UUID SAM = UUID.fromString("f532bcd7-7c7f-3a67-b540-4530d9614222");
    private static final Duration AFK = Duration.ofMinutes(5);

    /** A wall clock which the test turns, apart from the time which only runs forward. */
    private static final class Wall extends Clock {
        Instant now;
        ZoneId zone = ZoneOffset.UTC;

        @Override
        public ZoneId getZone() {
            return zone;
        }

        @Override
        public Clock withZone(ZoneId other) {
            throw new UnsupportedOperationException();
        }

        @Override
        public Instant instant() {
            return now;
        }
    }

    @TempDir
    Path dir;

    private final Wall wall = new Wall();
    private final AtomicLong nanos = new AtomicLong(-1_000_000_000_000L);
    private final List<PlayTimes> opened = new ArrayList<>();
    private PlayTimes times;

    /** A Wednesday. */
    {
        at("2026-12-16T12:00:00");
    }

    @AfterEach
    void closeAll() {
        opened.forEach(PlayTimes::close);
    }

    private void at(String local) {
        wall.now = LocalDateTime.parse(local).atZone(wall.zone).toInstant();
    }

    private Path file() {
        return dir.resolve("playtime.json");
    }

    private PlayTimes open() {
        try {
            times = PlayTimes.open(file(), AFK, wall, nanos::get);
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
        opened.add(times);
        return times;
    }

    private PlayTimes restart() {
        times.close();
        return open();
    }

    private void pass(Duration time) {
        nanos.addAndGet(time.toNanos());
        wall.now = wall.now.plus(time);
    }

    private static Readings alex() {
        return Readings.of(ALEX, "Alex");
    }

    private static Readings sam() {
        return Readings.of(SAM, "Sam");
    }

    private void see(Readings... online) {
        times.see(java.util.Arrays.stream(online).map(Readings::get).toList());
        // In step with the worker, so that it saves at the same moments in every run.
        times.settle();
    }

    /** Reads the same players once a second. */
    private void still(int seconds, Readings... online) {
        for (int i = 0; i < seconds; i++) {
            pass(Duration.ofSeconds(1));
            see(online);
        }
    }

    /** Joins, stays for so many seconds without doing anything, and leaves. */
    private void session(int seconds, Readings who) {
        see(who);
        still(seconds, who);
        see();
    }

    private JsonObject list(UUID asker, Predicate<UUID> allowed) {
        times.settle();
        return JsonParser.parseString(times.ranking(asker, allowed)).getAsJsonObject();
    }

    private JsonObject list() {
        return list(ALEX, player -> true);
    }

    private static JsonObject row(JsonObject lists, String range, UUID player) {
        for (JsonElement element : lists.getAsJsonArray(range)) {
            JsonObject row = element.getAsJsonObject();
            if (row.getAsJsonObject("player").get("uuid").getAsString().equals(player.toString())) {
                return row;
            }
        }
        return null;
    }

    private static long number(JsonObject row, String field) {
        return row.has(field) ? row.get(field).getAsLong() : 0;
    }

    /** As "active/afk", or "-" when not listed. */
    private String time(String range, UUID player) {
        JsonObject row = row(list(), range, player);
        return row == null ? "-" : number(row, "active") + "/" + number(row, "afk");
    }

    private long before(UUID player) {
        JsonObject row = row(list(), "all", player);
        return row == null ? 0 : number(row, "before");
    }

    private static String names(JsonObject lists, String range) {
        List<String> names = new ArrayList<>();
        lists.getAsJsonArray(range).forEach(row -> names.add(row.getAsJsonObject()
                .get("rank").getAsInt() + " "
                + row.getAsJsonObject().getAsJsonObject("player").get("name").getAsString()));
        return String.join(", ", names);
    }

    @Test
    void standingStillForLessThanFiveMinutesIsPlaying() {
        open();
        see(alex());
        still(298, alex());
        pass(Duration.ofSeconds(1));
        see(alex().slot(1));
        assertEquals("299/0", time("today", ALEX));
    }

    @Test
    void fiveMinutesExactlyIsAwayFromTheMomentOfStopping() {
        open();
        see(alex());
        still(60, alex());
        pass(Duration.ofSeconds(1));
        see(alex().slot(1));
        still(299, alex().slot(1));
        assertEquals("360/0", time("today", ALEX));
        pass(Duration.ofSeconds(1));
        // Doing something just now is too late for the five minutes before.
        see(alex().slot(2));
        assertEquals("61/300", time("today", ALEX));
    }

    @Test
    void awayLastsUntilSomethingIsDoneAndThenStartsAgain() {
        open();
        see(alex());
        still(600, alex());
        assertEquals("0/600", time("today", ALEX));
        pass(Duration.ofSeconds(1));
        see(alex().slot(1));
        assertEquals("0/601", time("today", ALEX));
        still(100, alex().slot(1));
        assertEquals("100/601", time("today", ALEX));
    }

    @Test
    void talkingEndsBeingAway() {
        open();
        see(alex());
        still(200, alex());
        times.acted(ALEX);
        still(200, alex());
        assertEquals("400/0", time("today", ALEX));
    }

    @Test
    void leavingKeepsAShortStillEndAsPlayingAndALongOneAsAway() {
        open();
        session(180, alex());
        assertEquals("180/0", time("today", ALEX));
        session(400, alex());
        assertEquals("180/400", time("today", ALEX));
    }

    @Test
    void theTimeBetweenLeavingAndJoiningIsNotCounted() {
        open();
        session(100, alex());
        pass(Duration.ofSeconds(30));
        session(100, alex());
        assertEquals("200/0", time("today", ALEX));
    }

    @Test
    void readingsFarApartCountOneMinute() {
        open();
        see(alex());
        pass(Duration.ofMinutes(10));
        see(alex().slot(1));
        assertEquals("60/0", time("today", ALEX));
    }

    @Test
    void stoppingBeforeMidnightSplitsTheTimeAwayOverTwoDays() {
        at("2026-12-15T23:57:59.500");
        open();
        see(alex());
        still(419, alex());
        pass(Duration.ofSeconds(1));
        see(alex().slot(1));
        // Asked after midnight, so "today" is the second day and the week has both.
        assertEquals("0/300", time("today", ALEX));
        assertEquals("0/420", time("week", ALEX));
    }

    @Test
    void daylightSavingDoesNotChangeTheSum() {
        wall.zone = ZoneId.of("America/New_York");
        // The clock jumps from 2 to 3 in the night of the 8th of March 2026.
        at("2026-03-08T01:59:00");
        open();
        session(120, alex());
        assertEquals("120/0", time("today", ALEX));
        // And back from 2 to 1 in the night of the 1st of November.
        at("2026-11-01T00:59:00");
        session(3700, alex());
        assertEquals("120/3700", time("all", ALEX));
        assertEquals("0/3700", time("today", ALEX));
    }

    @Test
    void midnightOfTheZoneStartsTheDay() {
        wall.zone = ZoneId.of("America/New_York");
        at("2026-12-15T23:58:59.500");
        open();
        session(120, alex());
        assertEquals("60/0", time("today", ALEX));
        assertEquals("120/0", time("week", ALEX));
    }

    @Test
    void turningTheWallClockBackDoesNotChangeTheSum() {
        open();
        see(alex());
        still(100, alex());
        wall.now = wall.now.minus(Duration.ofHours(1));
        still(100, alex());
        assertEquals("200/0", time("today", ALEX));
    }

    @Test
    void aDayOfReadingsSlightlyOverASecondApartAddsUp() {
        open();
        Duration step = Duration.ofNanos(1_000_400_000);
        int readings = (int) (Duration.ofHours(24).toNanos() / step.toNanos());
        see(alex());
        for (int i = 0; i < readings; i++) {
            pass(step);
            see(alex().slot(i % 2 + 1));
        }
        times.settle();
        long expected = step.multipliedBy(readings).toSeconds();
        long all = number(row(list(), "all", ALEX), "active");
        assertTrue(Math.abs(all - expected) < 1, all + " instead of " + expected);
    }

    /** Keeps the worker from doing anything until the latch is opened. */
    private CountDownLatch occupy() throws InterruptedException {
        CountDownLatch busy = new CountDownLatch(1);
        CountDownLatch release = new CountDownLatch(1);
        times.add(() -> {
            busy.countDown();
            try {
                release.await(30, TimeUnit.SECONDS);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        });
        assertTrue(busy.await(20, TimeUnit.SECONDS));
        return release;
    }

    @Test
    void theDayIsThatOfTheCallAndNotThatOfTheWork() throws InterruptedException {
        at("2026-12-15T23:58:00");
        open();
        see(alex());
        CountDownLatch release = occupy();
        pass(Duration.ofSeconds(60));
        times.see(List.of(alex().get()));
        at("2026-12-16T12:00:00");
        release.countDown();
        assertEquals("-", time("today", ALEX));
        assertEquals("60/0", time("week", ALEX));
    }

    @Test
    void theWeekStartsOnMondayAndTheMonthOnTheFirst() {
        open();
        at("2026-12-13T12:00:00"); // Sunday
        session(100, alex());
        at("2026-12-14T12:00:00"); // Monday
        session(200, alex());
        at("2026-12-16T12:00:00");
        assertEquals("200/0", time("week", ALEX));
        assertEquals("300/0", time("month", ALEX));
        assertEquals("-", time("today", ALEX));
    }

    @Test
    void aWeekCanBeLongerThanTheMonth() {
        open();
        at("2026-11-30T12:00:00"); // Monday
        session(100, alex());
        at("2026-12-01T12:00:00");
        session(200, alex());
        assertEquals("300/0", time("week", ALEX));
        assertEquals("200/0", time("month", ALEX));
    }

    @Test
    void thePodiumHasTodayAndTheTwentyNineDaysBefore() {
        open();
        at("2026-02-08T12:00:00"); // 30 days before the 10th of March
        session(100, alex());
        at("2026-02-09T12:00:00"); // 29 days before
        session(200, alex());
        at("2026-03-10T12:00:00");
        session(400, sam().playTicks(0));
        see(alex());
        still(70, alex());
        JsonObject lists = list();
        assertEquals(270, number(row(lists, "podium", ALEX), "active"));
        assertEquals(400, number(row(lists, "podium", SAM), "afk"));
        assertEquals(370, number(row(lists, "all", ALEX), "active"));
    }

    @Test
    void theNumbersStayOverARestart() {
        open();
        at("2026-12-01T12:00:00");
        session(400, alex());
        at("2026-12-14T12:00:00");
        session(100, alex());
        at("2026-12-16T12:00:00");
        session(100, alex());
        see(sam());
        still(90, sam());
        String saved = list().toString();
        restart();
        assertEquals(saved, list().toString());
    }

    @Test
    void whatIsNotDecidedYetIsSavedAsPlaying() {
        open();
        see(alex());
        still(200, alex());
        restart();
        assertEquals("200/0", time("today", ALEX));
    }

    @Test
    void daysAfterFourHundredAreAddedUpAndAllStaysTheSame() throws IOException {
        open();
        at("2025-11-11T12:00:00");
        session(100, alex());
        at("2025-11-12T12:00:00");
        session(400, alex());
        at("2026-12-16T12:00:00"); // 400 days after the first, 399 after the second
        session(70, alex());
        restart();
        JsonObject saved = saved().getAsJsonObject("players").getAsJsonObject(ALEX.toString());
        assertEquals(100_000, saved.get("active").getAsLong());
        assertEquals(List.of("2025-11-12", "2026-12-16"),
                new ArrayList<>(saved.getAsJsonObject("days").keySet()));
        assertEquals("170/400", time("all", ALEX));
    }

    private JsonObject saved() throws IOException {
        return JsonParser.parseString(Files.readString(file())).getAsJsonObject();
    }

    private void minute() {
        pass(Duration.ofMinutes(1));
        see();
        times.settle();
    }

    @Test
    void itIsWrittenOnceAMinuteAndOnlyWhenSomethingChanged() throws IOException {
        open();
        AtomicLong writes = new AtomicLong();
        times.beforeWrite = writes::incrementAndGet;
        see(alex());
        still(59, alex());
        times.settle();
        assertEquals(0, writes.get());
        still(1, alex());
        times.settle();
        assertEquals(1, writes.get());
        still(59, alex());
        times.settle();
        assertEquals(1, writes.get());
        see();
        minute();
        assertEquals(2, writes.get());
        minute();
        minute();
        times.close();
        assertEquals(2, writes.get());
    }

    @Test
    void closingWritesWhatIsNewAndCanBeDoneTwice() {
        open();
        AtomicLong writes = new AtomicLong();
        times.beforeWrite = writes::incrementAndGet;
        session(100, alex());
        // The write of the first minute. The 40 seconds after it are not due yet.
        assertEquals(1, writes.get());
        times.close();
        times.close();
        assertEquals(2, writes.get());
        assertEquals("100/0", restartedTime());
    }

    private String restartedTime() {
        open();
        return time("today", ALEX);
    }

    @Test
    void afterClosingNothingIsTakenAndNothingIsThrown() {
        open();
        session(100, alex());
        times.close();
        assertDoesNotThrow(() -> {
            times.see(List.of(alex().get()));
            times.acted(ALEX);
            times.readOld(dir.resolve("stats"), Map.of());
        });
        assertEquals("100/0", time("today", ALEX));
    }

    private static String logged(Runnable run) {
        PrintStream original = System.err;
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        System.setErr(new PrintStream(bytes, true, StandardCharsets.UTF_8));
        try {
            run.run();
        } finally {
            System.setErr(original);
        }
        return bytes.toString(StandardCharsets.UTF_8);
    }

    private static int count(String text, String part) {
        return text.split(java.util.regex.Pattern.quote(part), -1).length - 1;
    }

    @Test
    void aFailureToWriteIsTriedAgainAndLoggedOnce() throws IOException {
        open();
        // Nothing can be written beside the file while a folder has the name of the temporary one.
        Path blocker = dir.resolve("playtime.json.tmp");
        Files.createDirectory(blocker);
        String log = logged(() -> {
            session(100, alex());
            minute();
            minute();
            minute();
        });
        assertEquals(1, count(log, "Cannot write"), log);
        Files.delete(blocker);
        minute();
        assertTrue(Files.exists(file()));
        Files.createDirectory(blocker);
        assertEquals(1, count(logged(() -> {
            session(100, alex());
            minute();
        }), "Cannot write"));
        Files.delete(blocker);
        restart();
        assertEquals("200/0", time("today", ALEX));
    }

    @Test
    void aBrokenFileIsSetAsideAndTheStoreStartsEmpty() throws IOException {
        List<String> broken = List.of("", "{", "[]", "{\"players\":[]}",
                player(ALEX.toString(), "\"ticks\":-1"),
                player(ALEX.toString(), "\"ticks\":1.5"),
                player(ALEX.toString(), "\"ticks\":\"5\""),
                player(ALEX.toString(), "\"before\":-5"),
                player(ALEX.toString(), "\"name\":7"),
                player(ALEX.toString(), "\"days\":{\"2026-13-01\":{\"active\":1,\"afk\":0}}"),
                player(ALEX.toString(), "\"days\":{\"2026-12-01\":{\"active\":-1,\"afk\":0}}"),
                player(ALEX.toString(), "\"active\":9223372036854775807"),
                player("1-2-3-4-5", "\"ticks\":1"));
        int number = 0;
        for (String content : broken) {
            Files.writeString(file(), content);
            String log = logged(this::open);
            number++;
            assertTrue(log.contains("ERROR"), content + " " + log);
            assertTrue(log.contains("playtime.json.broken-" + number), content + " " + log);
            assertEquals(content, Files.readString(dir.resolve("playtime.json.broken-" + number)));
            assertEquals("", names(list(), "all"), content);
            times.close();
            assertFalse(Files.exists(file()), content);
        }
    }

    /** A saved player with one field given and the others as they are written. */
    private static String player(String uuid, String field) {
        JsonObject player = JsonParser.parseString(
                "{\"ticks\":0,\"before\":0,\"active\":0,\"afk\":0,\"days\":{}}").getAsJsonObject();
        JsonParser.parseString("{" + field + "}").getAsJsonObject().entrySet()
                .forEach(entry -> player.add(entry.getKey(), entry.getValue()));
        return "{\"players\":{\"" + uuid + "\":" + player + "}}";
    }

    @Test
    void anUnreadableFileStopsTheStart() throws IOException {
        Files.createDirectory(file());
        assertThrows(IOException.class, () -> PlayTimes.open(file(), AFK, wall, nanos::get));
    }

    @Test
    void aDiskThatHangsHoldsNobodyUp() throws Exception {
        open();
        // Before the disk hangs, so that Alex has a time to be listed with.
        session(100, alex());
        CountDownLatch writing = new CountDownLatch(1);
        CountDownLatch release = new CountDownLatch(1);
        times.beforeWrite = () -> {
            writing.countDown();
            try {
                release.await(30, TimeUnit.SECONDS);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        };
        see(alex());
        pass(Duration.ofMinutes(1));
        times.see(List.of(alex().get()));
        assertTrue(writing.await(20, TimeUnit.SECONDS));
        try {
            assertTimeoutPreemptively(Duration.ofSeconds(10), () -> {
                for (int i = 0; i < 5000; i++) {
                    times.see(List.of(alex().get()));
                    times.acted(ALEX);
                }
                assertTrue(times.ranking(ALEX, player -> true).contains("\"Alex\""));
            });
        } finally {
            release.countDown();
        }
    }

    @Test
    void whenTooManyReadingsWaitTheOldestGoAndWhatWasSaidStays() throws Exception {
        open();
        see(alex());
        pass(Duration.ofMinutes(1));
        see(alex().slot(1));
        CountDownLatch release = occupy();
        // The oldest of what waits, but not a reading.
        times.acted(ALEX);
        for (int i = 0; i < 2000; i++) {
            pass(Duration.ofSeconds(1));
            times.see(List.of(alex().slot(1).get()));
        }
        release.countDown();
        // 1000 readings are left. The first of them counts 60 seconds for all that were dropped
        // and has what was said, and nothing happens in the 999 after it.
        assertEquals("120/999", time("today", ALEX));
    }

    @Test
    void theListsAreOrderedByPlayingAndAllCountsTheTimeFromBefore() throws IOException {
        Path stats = Files.createDirectory(dir.resolve("stats"));
        stats(stats, SAM, 20 * 1000);
        open();
        times.readOld(stats, Map.of(SAM, "Sam"));
        session(200, alex());
        see(sam().playTicks(20 * 1000));
        still(90, sam().playTicks(20 * 1000));
        JsonObject lists = list();
        assertEquals("1 Alex, 2 Sam", names(lists, "today"));
        assertEquals("1 Sam, 2 Alex", names(lists, "all"));
        assertEquals(1000, number(row(lists, "all", SAM), "before"));
        assertFalse(row(lists, "all", ALEX).has("before"));
        assertFalse(row(lists, "today", SAM).has("before"));
        assertEquals(List.of("podium", "today", "week", "month", "all"),
                new ArrayList<>(lists.keySet()));
    }

    @Test
    void equalTimesGoByNameAndThenByUuidAndShareNoRank() {
        open();
        UUID low = UUID.fromString("10000000-0000-0000-0000-000000000000");
        UUID high = UUID.fromString("f0000000-0000-0000-0000-000000000000");
        Readings[] everyone = {Readings.of(high, "bo"), Readings.of(low, "Bo"), alex()};
        see(everyone);
        still(100, everyone);
        JsonObject lists = list();
        assertEquals("1 Alex, 2 Bo, 3 bo", names(lists, "today"));
        assertEquals(low.toString(), row(lists, "today", low).getAsJsonObject("player")
                .get("uuid").getAsString());
    }

    @Test
    void lessThanAMinuteIsNotListed() {
        open();
        session(59, alex());
        session(60, sam());
        assertEquals("1 Sam", names(list(), "today"));
    }

    @Test
    void whoIsNotAllowedIsNotListedAndTakesNoRank() {
        open();
        session(200, alex());
        session(100, sam());
        assertEquals("1 Sam", names(list(ALEX, player -> !player.equals(ALEX)), "today"));
        // It asks others, so it must not be called while the worker is kept waiting.
        assertEquals("1 Alex, 2 Sam", names(list(ALEX, player -> {
            see(sam());
            return true;
        }), "today"));
    }

    @Test
    void afterAHundredOnlyTheAskerIsAddedWithTheTrueRank() {
        open();
        List<Readings> everyone = new ArrayList<>();
        for (int i = 1; i <= 102; i++) {
            everyone.add(Readings.of(new UUID(0, i), String.format("p%03d", i)));
        }
        Readings[] online = everyone.toArray(Readings[]::new);
        see(online);
        still(60, online);
        JsonObject asked = list(new UUID(0, 102), player -> true);
        assertEquals(101, asked.getAsJsonArray("today").size());
        assertEquals(102, asked.getAsJsonArray("today").get(100).getAsJsonObject()
                .get("rank").getAsInt());
        assertEquals(3, asked.getAsJsonArray("podium").size());
        assertEquals(100, list(new UUID(0, 100), player -> true).getAsJsonArray("all").size());
        assertEquals(100, list(ALEX, player -> true).getAsJsonArray("all").size());
    }

    private static void stats(Path folder, UUID player, int ticks) throws IOException {
        Files.writeString(folder.resolve(player + ".json"),
                "{\"stats\":{\"minecraft:custom\":{\"minecraft:play_time\":" + ticks + "}}}");
    }

    private static Path realStats() {
        try {
            return Path.of(PlayTimesTest.class.getResource("/stats").toURI());
        } catch (java.net.URISyntaxException e) {
            throw new IllegalStateException(e);
        }
    }

    @Test
    void theFirstStartTakesTheTimeFromBefore() {
        open();
        times.readOld(realStats(), Map.of(ALEX, "Alex", SAM, "Sam"));
        assertEquals(45117, before(ALEX));
        // 41 seconds are less than the minute it takes.
        assertEquals("-", time("all", SAM));
        restart();
        times.readOld(realStats(), Map.of(ALEX, "Alex", SAM, "Sam"));
        assertEquals(45117, before(ALEX));
    }

    @Test
    void onlyAMinuteOrMoreOfNewTicksIsAdded() throws IOException {
        Path stats = Files.createDirectory(dir.resolve("stats"));
        open();
        stats(stats, ALEX, 2000);
        times.readOld(stats, Map.of(ALEX, "Alex"));
        assertEquals(100, before(ALEX));
        stats(stats, ALEX, 2000 + 59 * 20);
        times.readOld(stats, Map.of());
        assertEquals(100, before(ALEX));
        // Still counted from 2000, as the 59 seconds were not taken as seen.
        stats(stats, ALEX, 2000 + 61 * 20);
        times.readOld(stats, Map.of());
        assertEquals(161, before(ALEX));
    }

    @Test
    void exactlyAMinuteOfNewTicksIsAdded() throws IOException {
        Path stats = Files.createDirectory(dir.resolve("stats"));
        open();
        stats(stats, ALEX, 1199);
        times.readOld(stats, Map.of(ALEX, "Alex"));
        times.settle();
        stats(stats, SAM, 1200);
        times.readOld(stats, Map.of(SAM, "Sam"));
        assertEquals(0, before(ALEX));
        assertEquals(60, before(SAM));
    }

    @Test
    void anotherWorldAndBackAddsNothingTwice() throws IOException {
        Path stats = Files.createDirectory(dir.resolve("stats"));
        open();
        int hundredHours = 100 * 3600 * 20;
        for (int ticks : new int[] {hundredHours, 2 * 3600 * 20, hundredHours}) {
            stats(stats, ALEX, ticks);
            restart();
            times.readOld(stats, Map.of(ALEX, "Alex"));
            see(alex().playTicks(ticks));
            see(alex().playTicks(ticks));
            see();
            times.settle();
        }
        assertEquals(360_000, before(ALEX));
    }

    @Test
    void timeCountedByTheModIsNotAlsoTimeFromBefore() throws IOException {
        Path stats = Files.createDirectory(dir.resolve("stats"));
        open();
        times.readOld(stats, Map.of());
        times.settle();
        see(alex().playTicks(0));
        for (int second = 1; second <= 200; second++) {
            pass(Duration.ofSeconds(1));
            see(alex().playTicks(second * 20));
        }
        stats(stats, ALEX, 200 * 20);
        restart();
        times.readOld(stats, Map.of(ALEX, "Alex"));
        see(alex().playTicks(200 * 20));
        assertEquals("200/0", time("all", ALEX));
        assertEquals(0, before(ALEX));
    }

    @Test
    void aFileThatCouldNotBeReadIsMadeUpAtTheFirstReadingOnce() {
        open();
        session(1, alex().playTicks(2000));
        session(1, alex().playTicks(2000));
        assertEquals(100, before(ALEX));
        restart();
        see(alex().playTicks(2000));
        // Later readings of this start only raise what was seen.
        session(1, alex().playTicks(900_000));
        session(1, alex().playTicks(900_000));
        assertEquals(100, before(ALEX));
    }

    @Test
    void someoneWithoutANameIsKeptButNotListedUntilSeen() {
        open();
        times.readOld(realStats(), Map.of());
        assertEquals("", names(list(), "all"));
        restart();
        see(alex().playTicks(902352));
        assertEquals(45117, before(ALEX));
        see();
        see(alex().name("Alexandra").playTicks(902352));
        assertEquals("1 Alexandra", names(list(), "all"));
    }

    @Test
    void theNameOfAReadingReplacesTheOneLookedUp() {
        open();
        times.readOld(realStats(), Map.of(ALEX, "Old"));
        see(alex().playTicks(902352));
        assertEquals("1 Alex", names(list(), "all"));
    }

    @Test
    void aReadingThatFailsDoesNotStopTheThread() {
        open();
        assertDoesNotThrow(() -> times.see(null));
        times.see(java.util.Arrays.asList((Reading) null));
        session(100, alex());
        assertEquals("100/0", time("today", ALEX));
    }

    @Test
    void workThatFailsDoesNotTakeTheWorkAfterItWithIt() throws InterruptedException {
        open();
        see(alex());
        CountDownLatch release = occupy();
        times.add(() -> {
            throw new IllegalStateException("on purpose");
        });
        pass(Duration.ofSeconds(60));
        times.see(List.of(alex().get()));
        String log = logged(() -> {
            release.countDown();
            times.settle();
        });
        assertEquals("60/0", time("today", ALEX));
        assertEquals(1, count(log, "ERROR"), log);
    }

    @Test
    void aNameLookedUpLaterIsGivenToSomeoneKeptWithoutOne() throws IOException {
        Path empty = Files.createDirectory(dir.resolve("stats"));
        open();
        times.readOld(realStats(), Map.of());
        restart();
        times.readOld(empty, Map.of(ALEX, "Alex", SAM, "Sam"));
        assertEquals("1 Alex", names(list(), "all"));
        restart();
        assertEquals("1 Alex", names(list(), "all"));
        // Nothing is made for someone of whom only the name is known.
        assertFalse(saved().getAsJsonObject("players").has(SAM.toString()));
    }

    /** Stands still for 100 seconds, and then the date is set 800 days ahead for another 100. */
    private void stillOverAJumpOfTheDate() {
        open();
        see(alex());
        still(100, alex());
        wall.now = wall.now.plus(Duration.ofDays(800));
        still(100, alex());
    }

    @Test
    void timeAwayIsAllTakenBackWhenTheDateJumpedAheadAndBack() {
        stillOverAJumpOfTheDate();
        wall.now = wall.now.minus(Duration.ofDays(800));
        still(200, alex());
        assertEquals("0/400", time("all", ALEX));
    }

    @Test
    void timeAwayIsAllTakenBackWhenTheDateJumpedAheadAndStayed() {
        stillOverAJumpOfTheDate();
        still(200, alex());
        assertEquals("0/400", time("all", ALEX));
    }

    @Test
    void aSavedTimeOfAHundredYearsIsTakenAndNoMore() throws IOException {
        long most = Duration.ofDays(36_500).toMillis();
        Files.writeString(file(), player(ALEX.toString(),
                "\"name\":\"Alex\",\"before\":" + most));
        open();
        assertEquals(most / 1000, before(ALEX));
        times.close();
        for (String field : List.of("\"before\":" + (most + 1), "\"active\":" + (most + 1),
                "\"afk\":" + (most + 1),
                "\"days\":{\"2026-12-01\":{\"active\":" + (most + 1) + ",\"afk\":0}}",
                "\"days\":{\"2026-12-01\":{\"active\":0,\"afk\":" + (most + 1) + "}}")) {
            Files.writeString(file(), player(ALEX.toString(), field));
            String log = logged(this::open);
            assertTrue(log.contains("is broken"), field + " " + log);
            times.close();
            assertFalse(Files.exists(file()), field);
        }
    }

    @Test
    void theLastWriteSaysSinceWhenNothingIsSaved() throws IOException {
        open();
        see(alex());
        // Written once, at 12:01.
        still(60, alex());
        Files.createDirectory(dir.resolve("playtime.json.tmp"));
        // The first failure is logged here.
        logged(() -> still(120, alex()));
        String log = logged(times::close);
        assertEquals(1, count(log, "not saved since 2026-12-16T12:01"), log);
    }

    @Test
    void theLastWriteSaysSoEvenWhenNoneWorked() throws IOException {
        open();
        Files.createDirectory(dir.resolve("playtime.json.tmp"));
        logged(() -> session(100, alex()));
        String log = logged(times::close);
        assertEquals(1, count(log, "not saved since 2026-12-16T12:00"), log);
    }
}
