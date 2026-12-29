package mainfo.common.push;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonObject;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.net.ServerSocket;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.time.Duration;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BooleanSupplier;
import java.util.stream.IntStream;
import javax.net.ssl.SSLContext;
import mainfo.common.Event;
import mainfo.common.EventType;
import mainfo.common.PlayerRef;
import mainfo.common.store.Skins;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Notifications which go through Apple. */
class ApplePusherTest {
    @TempDir
    Path dir;

    private static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    private static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");
    private static final String ONE = "1a".repeat(32);
    private static final String TWO = "2b".repeat(32);
    private static final byte[] KEY = new byte[32];
    private static final UUID SERVER = UUID.randomUUID();
    private static final Duration SHORT = Duration.ofMillis(50);

    private Phones phones;
    private Skins skins;
    private FakeApple apple;
    private Pusher pusher;
    private final List<String> bark = new CopyOnWriteArrayList<>();
    private List<Duration> retries = List.of(SHORT, Duration.ofMillis(300));
    private Duration serverError = Duration.ofMillis(600);
    private Duration pause = Duration.ofMillis(100);
    private static final PlayerRef KIM = new PlayerRef(UUID.randomUUID(), "Kim");

    @BeforeEach
    void start() throws IOException {
        phones = new Phones(dir);
        skins = Skins.open(dir.resolve("skins.json"));
        apple = new FakeApple();
    }

    @AfterEach
    void stop() {
        apple.close();
        if (pusher != null) {
            pusher.close();
        }
        skins.close();
    }

    private Pusher pusher() {
        return pusher(apple.client(phones.clock));
    }

    private Pusher pusher(ApnsClient client) {
        pusher = new Pusher(phones.store, phones.devices, phones.game, skins, SERVER, phones.clock,
                (url, fields) -> {
                    bark.add(url);
                    return BarkClient.Result.SENT;
                }, client, retries, pause, 2, serverError);
        return pusher;
    }

    private static PushTarget.Apple target(String token) {
        return new PushTarget.Apple(token, Base64.getEncoder().encodeToString(KEY));
    }

    private void settings(String device, PlayerRef player, PushTarget target) {
        phones.settings(device, new PushStore.Settings(device, player.uuid(), target, "zh-Hant",
                true, true, true, true, true, true, List.of(ALEX), false));
    }

    private String phone(PlayerRef player, String token) {
        String device = phones.pair(player);
        settings(device, player, target(token));
        return device;
    }

    private Event event(long seq, EventType type, String text) {
        return new Event(seq, phones.clock.millis(), type, ALEX, type == EventType.MSG ? SAM : null,
                text, null, null, "game");
    }

    private Event msg(String text) {
        return event(5, EventType.MSG, text);
    }

    private static JsonObject content(FakeApple.Request request) {
        try {
            return PushCipherTest.open(request.payload(), KEY);
        } catch (GeneralSecurityException e) {
            throw new AssertionError(e);
        }
    }

    private List<String> bodies() {
        return apple.requests.stream().map(r -> content(r).get("body").getAsString()).toList();
    }

    private static void await(BooleanSupplier condition) throws InterruptedException {
        long end = System.nanoTime() + Duration.ofSeconds(10).toNanos();
        while (!condition.getAsBoolean()) {
            assertTrue(System.nanoTime() < end, "timed out");
            Thread.sleep(10);
        }
    }

    @Test
    void sendsTheContentSealed() throws Exception {
        phone(SAM, ONE);
        String textures = new String(
                getClass().getResourceAsStream("/textures-1.txt").readAllBytes()).trim();
        skins.see(Map.of(ALEX.uuid(), textures));
        await(() -> !skins.listing().json().equals("{\"skins\":{}}"));
        pusher().offer(msg("晚上打王？"));
        await(() -> apple.requests.size() == 1);
        FakeApple.Request request = apple.requests.get(0);
        assertEquals("/3/device/" + ONE, request.path());
        JsonObject content = content(request);
        assertEquals("msg", content.get("type").getAsString());
        assertEquals("Alex", content.get("title").getAsString());
        assertEquals("晚上打王？", content.get("body").getAsString());
        assertEquals(SERVER.toString(), content.get("server").getAsString());
        assertEquals(ALEX.uuid().toString(), content.get("player").getAsString());
        assertEquals(Skins.hash(textures).orElseThrow(), content.get("skin").getAsString());
        assertEquals(5, content.get("seq").getAsLong());
        assertEquals(phones.clock.millis() / 1000 + 86_400,
                Long.parseLong(request.headers().get("apns-expiration")));
        assertTrue(bark.isEmpty());

        String outside = new String(request.payload(), StandardCharsets.UTF_8) + request.headers()
                + request.path();
        for (String hidden : new String[] {"Alex", "晚上", "Example Server", SERVER.toString(),
                ALEX.uuid().toString(), content.get("skin").getAsString()}) {
            assertFalse(outside.contains(hidden), hidden);
        }
    }

    @Test
    void namesTheKindOfEachEvent() throws Exception {
        phone(SAM, ONE);
        Pusher pusher = pusher();
        pusher.offer(event(1, EventType.CHAT, "hi sam"));
        pusher.offer(event(2, EventType.JOIN, null));
        pusher.offer(event(3, EventType.DEATH, "Alex died"));
        pusher.offer(event(4, EventType.ADVANCEMENT, "Stone Age"));
        pusher.offer(event(5, EventType.QUEST, "Start"));
        await(() -> apple.requests.size() == 5);
        assertEquals(List.of("mention", "join", "death", "advancement", "quest"), apple.requests
                .stream().map(r -> content(r).get("type").getAsString()).toList());
        long now = phones.clock.millis() / 1000;
        assertEquals(now + 600, Long.parseLong(apple.requests.get(1).headers().get("apns-expiration")));
        assertEquals(5, apple.requests.stream()
                .map(r -> r.headers().get("apns-collapse-id")).distinct().count());
        for (FakeApple.Request request : apple.requests) {
            UUID.fromString(request.headers().get("apns-collapse-id"));
        }
    }

    @Test
    void aGoneDeviceStopsAndIsMarked() throws Exception {
        String device = phone(SAM, ONE);
        apple.always(ONE, 410, "Unregistered");
        Pusher pusher = pusher();
        pusher.offer(msg("one"));
        await(() -> phones.store.get(device).orElseThrow().failed());
        pusher.offer(msg("two"));
        Thread.sleep(300);
        assertEquals(1, apple.requests.size());
    }

    @Test
    void theMistakesOfTheOwnerAndRefusalsAreNotSentAgain() throws Exception {
        String device = phone(SAM, ONE);
        apple.once(ONE, 403, "InvalidProviderToken");
        apple.once(ONE, 400, "PayloadEmpty");
        Pusher pusher = pusher();
        pusher.offer(msg("one"));
        pusher.offer(msg("two"));
        await(() -> apple.requests.size() == 2);
        Thread.sleep(500);
        assertEquals(List.of("one", "two"), bodies());
        assertFalse(phones.store.get(device).orElseThrow().failed());
    }

    @Test
    void tooManyHoldsBackTheNextOnesForAWhile() throws Exception {
        phone(SAM, ONE);
        apple.once(ONE, 429, "TooManyRequests");
        Pusher pusher = pusher();
        long start = System.nanoTime();
        pusher.offer(msg("one"));
        pusher.offer(msg("two"));
        await(() -> apple.requests.size() == 3);
        assertEquals(List.of("one", "one", "two"), bodies());
        // The last of the short waits, not the first.
        assertTrue(System.nanoTime() - start >= Duration.ofMillis(300).toNanos());
        assertEquals(apple.requests.get(0).headers().get("apns-collapse-id"),
                apple.requests.get(1).headers().get("apns-collapse-id"));
        assertNotEquals(new String(apple.requests.get(0).payload(), StandardCharsets.UTF_8),
                new String(apple.requests.get(1).payload(), StandardCharsets.UTF_8),
                "sealed again");
    }

    @Test
    void aFailureOfAppleIsTriedOnceMoreWithoutHoldingUpTheNext() throws Exception {
        phone(SAM, ONE);
        apple.once(ONE, 503, "ServiceUnavailable");
        Pusher pusher = pusher();
        long start = System.nanoTime();
        pusher.offer(msg("one"));
        pusher.offer(msg("two"));
        await(() -> apple.requests.size() == 2);
        assertEquals(List.of("one", "two"), bodies());
        assertTrue(System.nanoTime() - start < serverError.toNanos());
        await(() -> apple.requests.size() == 3);
        assertTrue(System.nanoTime() - start >= serverError.toNanos());
        assertEquals("one", bodies().get(2));
    }

    @Test
    void aSecondFailureOfAppleGivesUp() throws Exception {
        phone(SAM, ONE);
        apple.always(ONE, 500, "InternalServerError");
        serverError = SHORT;
        pusher().offer(msg("one"));
        await(() -> apple.requests.size() == 2);
        Thread.sleep(500);
        assertEquals(2, apple.requests.size());
    }

    /** A server which hangs up on every connection, so that they can be counted. */
    @Test
    void noConnectionIsTriedTwiceMore() throws Exception {
        phone(SAM, ONE);
        AtomicInteger connections = new AtomicInteger();
        try (ServerSocket hangsUp = new ServerSocket(0)) {
            Thread accepting = new Thread(() -> {
                try {
                    while (true) {
                        hangsUp.accept().close();
                        connections.incrementAndGet();
                    }
                } catch (IOException e) {
                    // Closed at the end of the test.
                }
            });
            accepting.setDaemon(true);
            accepting.start();
            ApnsClient client = new ApnsClient(
                    new ApnsKey(TestKeys.p256().getPrivate(), "A", "B"), "app.a", "production",
                    phones.clock, URI.create("https://localhost:" + hangsUp.getLocalPort()),
                    SSLContext.getDefault(), Duration.ofSeconds(5), System::nanoTime);
            pusher(client).offer(msg("one"));
            await(() -> connections.get() == 3);
            Thread.sleep(700);
            assertEquals(3, connections.get());
        }
    }

    @Test
    void whatExpiredWhileItWaitedIsDropped() throws Exception {
        phone(SAM, ONE);
        apple.once(ONE, 429, "TooManyRequests");
        Pusher pusher = pusher();
        pusher.offer(event(1, EventType.JOIN, null));
        await(() -> apple.requests.size() == 1);
        phones.clock.advance(Duration.ofMinutes(10));
        Thread.sleep(600);
        assertEquals(1, apple.requests.size());

        // An event from long ago is not sent at all.
        pusher.offer(new Event(9, phones.clock.millis() - 86_400_000, EventType.MSG, ALEX, SAM,
                "old", null, null, "game"));
        Thread.sleep(300);
        assertEquals(1, apple.requests.size());
    }

    @Test
    void nothingGoesToAppleWithoutAKey() throws Exception {
        String device = phone(SAM, ONE);
        Pusher pusher = pusher((ApnsClient) null);
        pusher.offer(msg("one"));
        Thread.sleep(300);
        assertTrue(apple.requests.isEmpty());
        assertTrue(bark.isEmpty());
        assertFalse(phones.store.get(device).orElseThrow().failed());
    }

    @Test
    void aPhoneWhichTurnedToAppleHearsNothingFromBark() throws Exception {
        String device = phones.pair(SAM);
        settings(device, SAM, new PushTarget.Bark("https://bark.example/key001"));
        Pusher pusher = pusher();
        settings(device, SAM, target(ONE));
        pusher.offer(msg("one"));
        await(() -> apple.requests.size() == 1);
        Thread.sleep(200);
        assertTrue(bark.isEmpty());
    }

    @Test
    void theSamePhonePairedAgainHearsOnce() throws Exception {
        phone(SAM, ONE);
        phone(SAM, ONE);
        phone(SAM, TWO);
        pusher().offer(msg("one"));
        await(() -> apple.requests.size() == 2);
        Thread.sleep(300);
        assertEquals(List.of(ONE, TWO),
                apple.requests.stream().map(FakeApple.Request::token).sorted().toList());
    }

    @Test
    void aNewKeyAloneEndsTheWaitForAnotherTry() throws Exception {
        String device = phone(SAM, ONE);
        retries = List.of(Duration.ofSeconds(60));
        apple.once(ONE, 429, "TooManyRequests");
        Pusher pusher = pusher();
        pusher.offer(msg("one"));
        await(() -> apple.requests.size() == 1);
        byte[] other = new byte[32];
        other[0] = 1;
        settings(device, SAM, new PushTarget.Apple(ONE, Base64.getEncoder().encodeToString(other)));
        await(() -> apple.requests.size() == 2);
    }

    @Test
    void aTestAnswersAndChangesNothing() {
        String device = phone(SAM, ONE);
        Pusher pusher = pusher();
        assertEquals(Pusher.TestResult.SENT, pusher.test(target(TWO), "en"));
        JsonObject content = content(apple.requests.get(0));
        assertEquals(java.util.Set.of("type", "title", "body", "server"), content.keySet());
        assertEquals("test", content.get("type").getAsString());
        assertEquals("Example Server", content.get("title").getAsString());
        assertEquals("Notifications work", content.get("body").getAsString());
        apple.always(ONE, 410, "Unregistered");
        assertEquals(Pusher.TestResult.FAILED, pusher.test(target(ONE), "zh-Hant"));
        assertFalse(phones.store.get(device).orElseThrow().failed());
    }

    @Test
    void closingDoesNotWaitLongForApple() throws Exception {
        phone(SAM, ONE);
        apple.hold = new CountDownLatch(1);
        Pusher pusher = pusher();
        pusher.offer(msg("one"));
        await(() -> apple.requests.size() == 1);
        long start = System.nanoTime();
        pusher.close();
        assertTrue(System.nanoTime() - start < Duration.ofMillis(2500).toNanos());
    }

    @Test
    void theLogHasNeitherTokenNorKeyNorMessage() throws Exception {
        phone(SAM, ONE);
        phone(SAM, TWO);
        String log = logged(() -> {
            apple.always(ONE, 410, "Unregistered");
            apple.always(TWO, 403, "InvalidProviderToken");
            Pusher pusher = pusher();
            pusher.offer(msg("whisper"));
            try {
                await(() -> apple.requests.size() == 2);
                Thread.sleep(200);
            } catch (InterruptedException e) {
                throw new AssertionError(e);
            }
            pusher.close();
        });
        assertTrue(log.contains("InvalidProviderToken"), log);
        for (String hidden : new String[] {ONE, TWO, Base64.getEncoder().encodeToString(KEY),
                "whisper", "eyJ"}) {
            assertFalse(log.contains(hidden), log);
        }
    }

    /** Texts "m1", "m2" and so on, and waits until Apple has had that many requests in all. */
    private void privateMessages(int from, int to, int requests) throws InterruptedException {
        for (int i = from; i <= to; i++) {
            pusher.offer(msg("m" + i));
        }
        await(() -> apple.requests.size() == requests);
        // The last one is put aside after its answer.
        Thread.sleep(200);
    }

    private static List<String> numbered(int from, int to) {
        return IntStream.rangeClosed(from, to).mapToObj(i -> "m" + i).toList();
    }

    @Test
    void whatWaitsOutAFailureOfAppleTakesNoRoomFromTheNext() throws Exception {
        phone(SAM, ONE);
        apple.always(ONE, 503, "ServiceUnavailable");
        serverError = Duration.ofSeconds(60);
        pusher();
        privateMessages(1, 20, 20);
        apple.forget(ONE);
        pusher.offer(event(21, EventType.ADVANCEMENT, "Stone Age"));
        await(() -> apple.requests.size() == 21);
        assertEquals("advancement", content(apple.requests.get(20)).get("type").getAsString());
    }

    @Test
    void whatWaitsOutAFailureOfAppleTakesNoRoomFromOtherPhones() throws Exception {
        for (int i = 0; i < 10; i++) {
            String token = String.format("%064x", i + 1);
            phone(SAM, token);
            apple.always(token, 503, "ServiceUnavailable");
        }
        serverError = Duration.ofSeconds(60);
        pusher();
        privateMessages(1, 20, 200);
        settings(phones.pair(KIM), KIM, new PushTarget.Bark("https://bark.example/kim001"));
        pusher.offer(event(21, EventType.ADVANCEMENT, "Stone Age"));
        await(() -> !bark.isEmpty());
    }

    @Test
    void theOldestOfTooManyWaitingOutAFailureIsDropped() throws Exception {
        phone(SAM, ONE);
        apple.always(ONE, 503, "ServiceUnavailable");
        serverError = Duration.ofSeconds(3);
        pusher();
        privateMessages(1, 20, 20);
        privateMessages(21, 25, 25);
        await(() -> apple.requests.size() == 45);
        Thread.sleep(500);
        assertEquals(numbered(6, 25), bodies().subList(25, apple.requests.size()));
    }

    @Test
    void privateMessagesWaitingOutAFailureAreNotPushedOutByLaterNews() throws Exception {
        phone(SAM, ONE);
        apple.always(ONE, 503, "ServiceUnavailable");
        serverError = Duration.ofSeconds(3);
        pusher();
        privateMessages(1, 20, 20);
        for (int i = 21; i <= 23; i++) {
            pusher.offer(event(i, EventType.ADVANCEMENT, "Stone Age"));
        }
        await(() -> apple.requests.size() == 43);
        Thread.sleep(500);
        assertEquals(numbered(1, 20), bodies().subList(23, apple.requests.size()));
    }

    /** The other tests shorten the wait, so this looks at the one of a real server. */
    @Test
    void aRealServerWaitsFifteenMinutesAfterAFailureOfApple() {
        pusher = new Pusher(phones.store, phones.devices, phones.game, skins, SERVER, phones.clock,
                new BarkClient(), null);
        assertEquals(Duration.ofMinutes(15), pusher.serverErrorWait());
    }

    @Test
    void aPhoneWhoseSendingKeepsTimingOutRests() throws Exception {
        phone(SAM, ONE);
        // The first connection of a JVM can take longer than the limit below.
        pusher();
        pusher.offer(msg("zero"));
        await(() -> apple.requests.size() == 1);
        pusher.close();
        apple.requests.clear();
        apple.hold = new CountDownLatch(1);
        pause = Duration.ofSeconds(2);
        pusher(apple.client(phones.clock, System::nanoTime, Duration.ofMillis(200)));
        pusher.offer(msg("one"));
        await(() -> apple.requests.size() == 3);
        // Time for the third to time out.
        Thread.sleep(600);
        apple.hold.countDown();
        apple.hold = null;
        pusher.offer(msg("two"));
        Thread.sleep(700);
        assertEquals(3, apple.requests.size());
        await(() -> apple.requests.size() == 4);
    }

    private static String logged(Runnable action) {
        PrintStream before = System.err;
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        System.setErr(new PrintStream(bytes, true, StandardCharsets.UTF_8));
        try {
            action.run();
        } finally {
            System.setErr(before);
        }
        return bytes.toString(StandardCharsets.UTF_8);
    }
}
