package mainfo.common.push;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.net.ServerSocket;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BooleanSupplier;
import java.util.function.LongSupplier;
import javax.net.ssl.SSLContext;
import mainfo.common.Event;
import mainfo.common.EventType;
import mainfo.common.PlayerRef;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.EnumSource;

/** Waking the widgets. Time is turned by hand, so that nothing waits five minutes. */
class WidgetPusherTest {
    private static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    private static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");
    private static final String ONE = "1a".repeat(32);
    private static final String TWO = "2b".repeat(32);
    private static final Duration FIVE = Duration.ofMinutes(5);

    @TempDir
    Path dir;

    private Phones phones;
    private LongSupplier nanos;
    private FakeApple apple;
    private WidgetStore store;
    private WidgetPusher pusher;

    @BeforeEach
    void start() throws IOException {
        phones = new Phones(dir);
        nanos = () -> phones.clock.millis() * 1_000_000;
        apple = new FakeApple();
    }

    @AfterEach
    void stop() {
        apple.close();
        if (pusher != null) {
            pusher.close();
        }
    }

    private WidgetPusher pusher() throws IOException {
        return pusher(apple.client(phones.clock));
    }

    /** As at a start of the server. */
    private WidgetPusher pusher(ApnsClient client) throws IOException {
        store = WidgetStore.open(dir.resolve("widgets.json"), nanos);
        pusher = new WidgetPusher(store, phones.devices, phones.game, client, nanos);
        return pusher;
    }

    private String phone(PlayerRef player, String token) {
        String device = phones.pair(player);
        store.put(device, player.uuid(), token);
        return device;
    }

    private void event(EventType type) {
        pusher.offer(new Event(1, phones.clock.millis(), type, ALEX,
                type == EventType.MSG ? SAM : null, "secret words", null, null, "game"));
    }

    private void join() {
        event(EventType.JOIN);
    }

    /** Lets time pass and waits until there is nothing more to do. */
    private void pass(Duration time) {
        phones.clock.advance(time);
        pusher.settle();
    }

    private void settle() {
        pass(Duration.ZERO);
    }

    private long sent(String token) {
        return apple.requests.stream().filter(r -> r.token().equals(token)).count();
    }

    private static void await(BooleanSupplier condition) throws InterruptedException {
        long end = System.nanoTime() + Duration.ofSeconds(10).toNanos();
        while (!condition.getAsBoolean()) {
            assertTrue(System.nanoTime() < end, "waited too long");
            Thread.sleep(5);
        }
    }

    @Test
    void appleGetsNothingButTheWakeUp() throws Exception {
        pusher();
        phone(SAM, ONE);
        join();
        settle();
        FakeApple.Request request = apple.requests.get(0);
        assertEquals("/3/device/" + ONE, request.path());
        assertEquals("widgets", request.headers().get("apns-push-type"));
        assertEquals("app.ccysoft.mainfo.push-type.widgets", request.headers().get("apns-topic"));
        assertEquals("0", request.headers().get("apns-expiration"));
        assertEquals("10", request.headers().get("apns-priority"));
        assertNull(request.headers().get("apns-collapse-id"));
        assertArrayEquals("{\"aps\":{\"content-changed\":true}}".getBytes(StandardCharsets.UTF_8),
                request.payload());
        assertTrue(request.signed());
        String everything = request.path() + request.headers()
                + new String(request.payload(), StandardCharsets.UTF_8) + request.claims();
        for (String hidden : new String[] {"Alex", "Sam", "Example Server", "secret",
                ALEX.uuid().toString(), SAM.uuid().toString()}) {
            assertFalse(everything.contains(hidden), everything);
        }
    }

    @Test
    void thirtyJoinsInAMinuteWakeTwice() throws IOException {
        pusher();
        phone(SAM, ONE);
        for (int i = 0; i < 30; i++) {
            join();
            // Before the time is turned, or the first might be sent only after it.
            settle();
            pass(Duration.ofSeconds(2));
        }
        assertEquals(1, sent(ONE));
        pass(Duration.ofMinutes(4).minusSeconds(1));
        assertEquals(1, sent(ONE));
        pass(Duration.ofSeconds(1));
        assertEquals(2, sent(ONE));
        pass(Duration.ofHours(1));
        assertEquals(2, sent(ONE));
    }

    @Test
    void aChangeWhileSendingBelongsToTheNext() throws Exception {
        pusher();
        phone(SAM, ONE);
        CountDownLatch answer = new CountDownLatch(1);
        apple.holds.put(ONE, answer);
        join();
        await(() -> sent(ONE) == 1);
        join();
        apple.holds.remove(ONE);
        answer.countDown();
        settle();
        assertEquals(1, sent(ONE));
        pass(FIVE);
        assertEquals(2, sent(ONE));
    }

    @ParameterizedTest
    @EnumSource(value = EventType.class,
            names = {"JOIN", "LEAVE", "DEATH", "ADVANCEMENT", "QUEST", "SERVER_START"})
    void theseAreChanges(EventType type) throws IOException {
        pusher();
        phone(SAM, ONE);
        phone(ALEX, TWO);
        event(type);
        settle();
        assertEquals(1, sent(ONE));
        assertEquals(1, sent(TWO));
    }

    @ParameterizedTest
    @EnumSource(value = EventType.class, names = {"CHAT", "MSG", "SERVER_STOP"})
    void theseAreNot(EventType type) throws IOException {
        pusher();
        phone(SAM, ONE);
        event(type);
        pass(FIVE);
        assertTrue(apple.requests.isEmpty());
    }

    @Test
    void ownJoinInGameAndAlertsDoNotMatter() throws IOException {
        pusher();
        String device = phone(ALEX, ONE);
        phones.game.online.add(ALEX);
        phones.settings(device, new PushStore.Settings(device, ALEX.uuid(),
                new PushTarget.Apple(TWO, Base64.getEncoder().encodeToString(new byte[32])), "en",
                false, false, false, false, false, false, List.of(), true));
        join();
        settle();
        assertEquals(1, sent(ONE));
    }

    @Test
    void aBannedPlayerIsNotWokenUntilTheNextChangeAfterwards() throws IOException {
        pusher();
        phone(SAM, ONE);
        phones.game.banned.add(SAM.uuid());
        join();
        settle();
        phones.game.banned.clear();
        pass(FIVE);
        assertTrue(apple.requests.isEmpty());
        join();
        settle();
        assertEquals(1, sent(ONE));
    }

    @ParameterizedTest
    @CsvSource({"429, TooManyRequests", "500, InternalServerError", "503, ServiceUnavailable"})
    void afterAFailureOfAppleItIsSentAgain(int status, String reason) throws IOException {
        pusher();
        phone(SAM, ONE);
        apple.once(ONE, status, reason);
        join();
        settle();
        pass(FIVE.minusSeconds(1));
        assertEquals(1, sent(ONE));
        pass(Duration.ofSeconds(1));
        assertEquals(2, sent(ONE));
        pass(FIVE);
        assertEquals(2, sent(ONE));
    }

    @Test
    void afterThreeFailuresItWaitsForANewChange() throws IOException {
        pusher();
        phone(SAM, ONE);
        apple.always(ONE, 500, "InternalServerError");
        join();
        settle();
        for (int i = 0; i < 5; i++) {
            pass(FIVE);
        }
        assertEquals(3, sent(ONE));
        join();
        settle();
        assertEquals(4, sent(ONE));
        pass(FIVE);
        pass(FIVE);
        pass(FIVE);
        assertEquals(6, sent(ONE));
    }

    @Test
    void afterNoAnswerItIsSentAgain() throws IOException {
        pusher(apple.client(phones.clock, System::nanoTime, Duration.ofMillis(500)));
        phone(SAM, ONE);
        CountDownLatch never = new CountDownLatch(1);
        apple.holds.put(ONE, never);
        join();
        settle();
        assertEquals(1, sent(ONE));
        apple.holds.remove(ONE);
        pass(FIVE);
        assertEquals(2, sent(ONE));
        never.countDown();
    }

    /** Counts the connections, as nothing answers them. */
    @Test
    void afterNoConnectionItIsSentAgain() throws Exception {
        AtomicInteger connections = new AtomicInteger();
        try (ServerSocket refusing = new ServerSocket(0)) {
            Thread thread = new Thread(() -> {
                try {
                    while (true) {
                        refusing.accept().close();
                        connections.incrementAndGet();
                    }
                } catch (IOException closed) {
                    // The test is over.
                }
            });
            thread.setDaemon(true);
            thread.start();
            pusher(new ApnsClient(apple.key(), "app.ccysoft.mainfo",
                    "production", phones.clock,
                    URI.create("https://localhost:" + refusing.getLocalPort()),
                    SSLContext.getDefault(), Duration.ofSeconds(5), System::nanoTime));
            phone(SAM, ONE);
            join();
            settle();
            int first = connections.get();
            assertTrue(first > 0);
            pass(FIVE);
            assertTrue(connections.get() > first);
        }
    }

    @ParameterizedTest
    @CsvSource({"403, InvalidProviderToken", "400, BadPriority"})
    void whatCannotHelpIsNotSentAgain(int status, String reason) throws IOException {
        pusher();
        phone(SAM, ONE);
        apple.always(ONE, status, reason);
        join();
        settle();
        pass(FIVE);
        pass(FIVE);
        assertEquals(1, sent(ONE));
        join();
        settle();
        assertEquals(2, sent(ONE));
    }

    @Test
    void aTokenWhichAppleForgotIsRemovedAndTheAlertsStay() throws IOException {
        pusher();
        String device = phone(SAM, ONE);
        phones.settings(device, new PushStore.Settings(device, SAM.uuid(),
                new PushTarget.Apple(ONE, Base64.getEncoder().encodeToString(new byte[32])), "en",
                true, true, true, true, true, true, List.of(), false));
        byte[] alerts = Files.readAllBytes(dir.resolve("push.json"));
        apple.once(ONE, 410, "Unregistered");
        join();
        settle();
        assertTrue(store.all().isEmpty());
        assertArrayEquals(alerts, Files.readAllBytes(dir.resolve("push.json")));
    }

    @Test
    void aGoneOldTokenKeepsTheNewOne() throws Exception {
        pusher();
        String device = phone(SAM, ONE);
        CountDownLatch answer = new CountDownLatch(1);
        apple.holds.put(ONE, answer);
        apple.once(ONE, 410, "Unregistered");
        join();
        await(() -> sent(ONE) == 1);
        store.put(device, SAM.uuid(), TWO);
        answer.countDown();
        settle();
        assertEquals(TWO, store.get(device).orElseThrow().token());
    }

    @Test
    void registeringAgainDoesNotShortenTheFiveMinutes() throws IOException {
        pusher();
        String device = phone(SAM, ONE);
        join();
        settle();
        // The same device with another token.
        store.put(device, SAM.uuid(), TWO);
        join();
        settle();
        assertEquals(0, sent(TWO));
        pass(FIVE);
        assertEquals(1, sent(TWO));
        // The same token on a device paired anew.
        phone(SAM, TWO);
        join();
        settle();
        assertEquals(1, sent(TWO));
        pass(FIVE);
        assertEquals(2, sent(TWO));
    }

    @Test
    void aRevokedDeviceIsForgotten() throws IOException {
        pusher();
        String device = phone(SAM, ONE);
        phones.devices.revoke(SAM.uuid(), device);
        join();
        settle();
        assertTrue(store.all().isEmpty());
        assertTrue(apple.requests.isEmpty());
    }

    @Test
    void devicesWhichWentMeanwhileAreForgottenAtAStart() throws IOException {
        WidgetStore.open(dir.resolve("widgets.json"), nanos).put("gone", SAM.uuid(), ONE);
        pusher();
        assertTrue(store.all().isEmpty());
    }

    @Test
    void after24OpenHoursNothingIsSentUntilItRegistersAgain() throws IOException {
        pusher();
        String device = phone(SAM, ONE);
        pass(Duration.ofHours(24));
        join();
        settle();
        pusher.farewell(() -> {});
        pusher.close();
        assertTrue(apple.requests.isEmpty());

        pusher();
        phone(SAM, ONE);
        join();
        settle();
        assertEquals(1, sent(ONE));
        assertTrue(store.get(device).isEmpty());
    }

    @Test
    void aServerRestartedEveryDayForgetsAfter24OpenHours() throws IOException {
        pusher();
        phone(SAM, ONE);
        for (int day = 0; day < 4; day++) {
            pass(Duration.ofHours(6));
            pusher.close();
            phones.clock.advance(Duration.ofHours(18));
            pusher();
        }
        assertTrue(store.all().isEmpty());
    }

    @Test
    void afterALongStopTheStartIsStillSent() throws IOException {
        pusher();
        phone(SAM, ONE);
        pusher.close();
        phones.clock.advance(Duration.ofHours(30));
        pusher();
        event(EventType.SERVER_START);
        settle();
        assertEquals(1, sent(ONE));
    }

    /** So that a crash loses at most an hour of the open time. */
    @Test
    void theOpenTimeIsWrittenEveryHour() throws IOException {
        pusher();
        phone(SAM, ONE);
        for (int hour = 0; hour < 23; hour++) {
            pass(Duration.ofHours(1));
        }
        WidgetStore afterACrash = WidgetStore.open(dir.resolve("widgets.json"), nanos);
        phones.clock.advance(Duration.ofHours(1));
        afterACrash.expire(false);
        assertTrue(afterACrash.all().isEmpty());
    }

    @Test
    void theLastWakeUpGoesToEveryPhoneOnceAndThenNothing() throws Exception {
        pusher();
        phone(SAM, ONE);
        phone(ALEX, TWO);
        phone(ALEX, "3c".repeat(32));
        phones.game.banned.add(SAM.uuid());
        join();
        settle();
        phones.game.banned.clear();
        assertEquals(2, apple.requests.size());
        List<Long> before = new ArrayList<>();
        pusher.farewell(() -> before.add((long) apple.requests.size()));
        pusher.close();
        pusher.farewell(() -> {});
        pusher.close();
        assertEquals(List.of(2L), before, "only after the server refuses requests");
        assertEquals(1, sent(ONE));
        assertEquals(2, sent(TWO));
        join();
        pass(FIVE);
        assertEquals(5, apple.requests.size());
    }

    @Test
    void aPhoneWithoutAnAnswerHoldsUpNeitherTheOthersNorTheStop() throws Exception {
        pusher();
        phone(SAM, ONE);
        apple.holds.put(ONE, new CountDownLatch(1));
        join();
        await(() -> sent(ONE) == 1);
        phone(ALEX, TWO);
        long started = System.nanoTime();
        pusher.farewell(() -> {});
        pusher.close();
        Duration took = Duration.ofNanos(System.nanoTime() - started);
        assertEquals(1, sent(TWO));
        assertEquals(2, sent(ONE), "the one on the way and the last one");
        assertTrue(took.compareTo(Duration.ofMillis(2500)) < 0, took.toString());
    }

    @Test
    void theLastWakeUpLeavesOutABannedPlayer() throws IOException {
        pusher();
        phone(SAM, ONE);
        phone(ALEX, TWO);
        phones.game.banned.add(SAM.uuid());
        pusher.farewell(() -> {});
        pusher.close();
        assertEquals(0, sent(ONE));
        assertEquals(1, sent(TWO));
    }

    /** As when Apple allows fewer streams on the connection than there are phones. */
    @Test
    void theLastWakeUpIsSentAgainWithoutAConnection() throws IOException {
        pusher();
        phone(SAM, ONE);
        apple.drops.put(ONE, new AtomicInteger(1));
        pusher.farewell(() -> {});
        pusher.close();
        assertEquals(2, sent(ONE));
    }

    @Test
    void withoutAConnectionTheLastWakeUpEndsAfterTwoSeconds() throws Exception {
        pusher();
        phone(SAM, ONE);
        apple.drops.put(ONE, new AtomicInteger(Integer.MAX_VALUE));
        long started = System.nanoTime();
        pusher.farewell(() -> {});
        pusher.close();
        Duration took = Duration.ofNanos(System.nanoTime() - started);
        assertTrue(took.compareTo(Duration.ofMillis(2500)) < 0, took.toString());
        // One which began just in time may still be on its way.
        Thread.sleep(300);
        long tried = sent(ONE);
        assertTrue(tried > 2 && tried <= 21, "tried " + tried);
        Thread.sleep(600);
        assertEquals(tried, sent(ONE));
    }

    @ParameterizedTest
    @CsvSource({"429, TooManyRequests", "500, InternalServerError", "403, InvalidProviderToken"})
    void theLastWakeUpIsNotSentAgainAfterAnAnswer(int status, String reason) throws Exception {
        pusher();
        phone(SAM, ONE);
        apple.always(ONE, status, reason);
        pusher.farewell(() -> {});
        pusher.close();
        assertEquals(1, sent(ONE));
    }

    @Test
    void nothingToSendTakesNoTime() throws IOException {
        pusher();
        long started = System.nanoTime();
        pusher.farewell(() -> {
            throw new AssertionError("nothing to wait for");
        });
        pusher.close();
        assertTrue(System.nanoTime() - started < Duration.ofMillis(500).toNanos());
    }

    @Test
    void withoutAKeyTheRegistrationsStay() throws IOException {
        pusher(null);
        phone(SAM, ONE);
        join();
        settle();
        pusher.farewell(() -> {});
        pusher.close();
        pusher();
        join();
        settle();
        assertEquals(1, sent(ONE));
    }

    @Test
    void anUnexpectedFailureDoesNotEndTheThread() throws IOException {
        pusher();
        phone(SAM, ONE);
        phones.game.failure = new IllegalStateException("broken game " + ONE);
        join();
        settle();
        phones.game.failure = null;
        pass(FIVE);
        assertEquals(1, sent(ONE));
    }

    @Test
    void theLogNeverHasAToken() throws Exception {
        PrintStream before = System.err;
        ByteArrayOutputStream log = new ByteArrayOutputStream();
        System.setErr(new PrintStream(log, true, StandardCharsets.UTF_8));
        try {
            pusher(apple.client(phones.clock, System::nanoTime, Duration.ofMillis(500)));
            String device = phone(SAM, ONE);
            for (String[] answer : new String[][] {{"200", null}, {"429", "TooManyRequests"},
                    {"500", "InternalServerError"}, {"403", "InvalidProviderToken"},
                    {"400", "BadPriority"}}) {
                apple.once(ONE, Integer.parseInt(answer[0]), answer[1]);
                join();
                pass(FIVE);
            }
            apple.holds.put(ONE, new CountDownLatch(1));
            join();
            pass(FIVE);
            apple.holds.remove(ONE);
            phones.game.failure = new IllegalStateException(ONE);
            join();
            pass(FIVE);
            phones.game.failure = null;
            apple.once(ONE, 410, "Unregistered");
            join();
            pass(FIVE);
            store.put(device, SAM.uuid(), ONE);
            apple.always(ONE, 500, "InternalServerError");
            pusher.farewell(() -> {});
            pusher.close();
            Files.writeString(dir.resolve("widgets.json"), "broken " + ONE);
            pusher().close();
        } finally {
            System.setErr(before);
        }
        String written = log.toString(StandardCharsets.UTF_8);
        assertTrue(written.contains("widgets.json"), written);
        assertFalse(written.contains(ONE), written);
    }
}
