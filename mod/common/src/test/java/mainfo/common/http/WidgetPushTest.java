package mainfo.common.http;

import static mainfo.common.http.Support.ALEX;
import static mainfo.common.http.Support.SAM;
import static mainfo.common.http.Support.await;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.io.PrintStream;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import mainfo.common.Event;
import mainfo.common.EventType;
import mainfo.common.MainfoConfig;
import mainfo.common.MainfoCore;
import mainfo.common.PlayerRef;
import mainfo.common.push.BarkClient;
import mainfo.common.push.FakeApple;
import mainfo.common.push.FakeBark;
import mainfo.common.store.EventStore;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

/** Registering a widget, and waking it through a running server. */
class WidgetPushTest {
    private static final Path SAMPLES = Path.of(System.getProperty("mainfo.samples"));
    private static final String PATH = "/api/v1/push/widget";

    @TempDir
    Path dir;

    private FakeBark bark;
    private FakeApple apple;
    private Support.Fixture server;

    @BeforeEach
    void start() throws IOException {
        bark = new FakeBark();
        apple = new FakeApple();
        server = fixture();
    }

    @AfterEach
    void stop() throws IOException {
        server.close();
        apple.close();
        bark.close();
    }

    private Support.Fixture fixture() throws IOException {
        return new Support.Fixture(dir, bark.client(), apple.client(Clock.systemUTC()));
    }

    private static JsonObject request() throws IOException {
        return JsonParser.parseString(
                Files.readString(SAMPLES.resolve("push-widget-request.json"))).getAsJsonObject();
    }

    private static String device() {
        try {
            return request().get("token").getAsString();
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
    }

    private Support.Response put(String token, JsonObject body) throws IOException {
        return server.call("PUT", PATH, token, body.toString());
    }

    private String register(PlayerRef player, String deviceToken) throws IOException {
        String token = server.pair(player);
        JsonObject body = request();
        body.addProperty("token", deviceToken);
        assertEquals(204, put(token, body).status());
        return token;
    }

    private String stored() throws IOException {
        return Files.readString(dir.resolve("widgets.json"));
    }

    private long sent(String deviceToken) {
        return apple.requests.stream().filter(r -> r.token().equals(deviceToken)).count();
    }

    private void record(EventType type) {
        server.core.record(new Event(
                0, System.currentTimeMillis(), type, SAM, null, null, null, null, "game"));
    }

    @Test
    void theSampleIsAccepted() throws IOException {
        String token = server.pair(ALEX);
        Support.Response response = put(token, request());
        assertEquals(204, response.status(), response.body());
        assertEquals("", response.body());
        assertTrue(stored().contains(device()));
        assertFalse(Files.exists(dir.resolve("push.json")));
    }

    @Test
    void theTokenIsKeptInLowercase() throws IOException {
        register(ALEX, "AB".repeat(100));
        assertTrue(stored().contains("ab".repeat(100)));
    }

    @ParameterizedTest
    @CsvSource({
        "topic, \"app.ccysoft.other\"", "topic, 1", "topic,",
        "environment, \"sandbox\"", "environment, true", "environment,",
        "token, 1", "token,", "token, \"\"", "token, \"abab\"",
        "token, \"ababababababababababababababababababababababababababababababababa\"",
        "token, \"ghghghghghghghghghghghghghghghghghghghghghghghghghghghghghghghgh\"",
        "token, [\"abababababababababababababababababababababababababababababababab\"]",
    })
    void whatDoesNotFitIsRefused(String field, String value) throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request();
        body.remove(field);
        if (value != null) {
            body.add(field, JsonParser.parseString(value));
        }
        Support.Response response = put(token, body);
        assertEquals(400, response.status());
        assertEquals("{\"error\":\"bad_request\"}", response.body());
        assertFalse(Files.exists(dir.resolve("widgets.json")));
    }

    @Test
    void aTooLongTokenIsRefused() throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request();
        body.addProperty("token", "ab".repeat(101));
        assertEquals(400, put(token, body).status());
    }

    @Test
    void onlyPutAndOnlyForAPairedAllowedPlayer() throws IOException {
        String token = server.pair(ALEX);
        for (String method : new String[] {"GET", "DELETE", "POST"}) {
            Support.Response response = server.call(method, PATH, token, request().toString());
            assertEquals(405, response.status(), method);
            assertFalse(response.body().contains(device()));
        }
        assertEquals(401, put(null, request()).status());
        assertEquals(401, put("wrong", request()).status());
        server.game.banned.add(ALEX.uuid());
        assertEquals(403, put(token, request()).status());
        assertFalse(Files.exists(dir.resolve("widgets.json")));
    }

    @Test
    void withoutAKeyItIsRefusedAndTheRegistrationsWait() throws Exception {
        String token = register(ALEX, device());
        server.close();
        assertEquals(1, sent(device()), "the last one");
        server = new Support.Fixture(dir, bark.client());
        assertEquals("{\"error\":\"bad_request\"}", put(token, request()).body());
        record(EventType.JOIN);
        server.awaitEvents(token, 1);
        server.close();
        assertEquals(1, sent(device()));
        server = fixture();
        record(EventType.JOIN);
        await(() -> sent(device()) == 2);
    }

    @Test
    void anEventOfTheGameWakesTheWidget() throws Exception {
        register(ALEX, device());
        record(EventType.JOIN);
        await(() -> sent(device()) == 1);
    }

    @Test
    void revokingTheDeviceForgetsTheWidget() throws Exception {
        String token = register(ALEX, device());
        assertEquals(204, server.call("DELETE", "/api/v1/device", token, null).status());
        assertFalse(stored().contains(device()));
    }

    @Test
    void aDeviceRevokedWhileItRegistersLeavesNothing() throws IOException {
        String token = server.pair(ALEX);
        String id = server.core.devices().list(ALEX.uuid()).get(0).id();
        server.game.beforeAllow = () -> server.core.devices().revoke(ALEX.uuid(), id);
        put(token, request());
        server.game.beforeAllow = () -> {};
        assertTrue(!Files.exists(dir.resolve("widgets.json")) || !stored().contains(device()));
    }

    @Test
    void aFailureOfTheNotificationsDoesNotStopTheWidgets() throws Exception {
        String token = register(ALEX, device());
        JsonObject alerts = JsonParser.parseString(
                Files.readString(SAMPLES.resolve("push-apns-request.json"))).getAsJsonObject();
        assertEquals(204, server.call("PUT", "/api/v1/push", token, alerts.toString()).status());
        server.game.beforeAllow = () -> {
            if (Thread.currentThread().getName().equals("mainfo-events")) {
                throw new IllegalStateException("broken");
            }
        };
        record(EventType.JOIN);
        await(() -> sent(device()) == 1);
    }

    @Test
    void anAppleWhichDoesNotAnswerHoldsUpNoNotification() throws Exception {
        register(SAM, device());
        apple.holds.put(device(), new CountDownLatch(1));
        String token = server.pair(ALEX);
        JsonObject toBark = JsonParser.parseString(
                Files.readString(SAMPLES.resolve("push-request.json"))).getAsJsonObject();
        toBark.addProperty("url", bark.url("AbCdEf123456"));
        assertEquals(204, server.call("PUT", "/api/v1/push", token, toBark.toString()).status());
        JsonObject toApple = JsonParser.parseString(
                Files.readString(SAMPLES.resolve("push-apns-request.json"))).getAsJsonObject();
        String second = server.pair(ALEX);
        assertEquals(204, server.call("PUT", "/api/v1/push", second, toApple.toString()).status());
        record(EventType.JOIN);
        await(() -> sent(device()) == 1);
        server.core.recordMsg(SAM, ALEX, "psst", "game");
        await(() -> !bark.requests.isEmpty() && sent(toApple.get("token").getAsString()) > 0);
    }

    @Test
    void closingSendsOnceMoreAfterTheServerRefusesConnections() throws Exception {
        register(ALEX, device());
        int port = server.port;
        List<Boolean> reachable = new CopyOnWriteArrayList<>();
        apple.arriving = request -> {
            try (Socket socket = new Socket()) {
                socket.connect(new InetSocketAddress("127.0.0.1", port), 300);
                reachable.add(true);
            } catch (IOException e) {
                reachable.add(false);
            }
        };
        record(EventType.LEAVE);
        await(() -> reachable.size() == 1);
        record(EventType.SERVER_STOP);
        server.close();
        server.close();
        assertEquals(List.of(true, false), reachable);
    }

    @Test
    void aPhoneWithoutAnAnswerDelaysTheStopBy2SecondsAtMost() throws Exception {
        register(ALEX, device());
        register(SAM, "2b".repeat(32));
        apple.holds.put(device(), new CountDownLatch(1));
        long started = System.nanoTime();
        server.close();
        Duration took = Duration.ofNanos(System.nanoTime() - started);
        assertEquals(1, sent("2b".repeat(32)));
        assertTrue(took.compareTo(Duration.ofMillis(3500)) < 0, took.toString());
    }

    @Test
    void aStartWhichFailsSendsNothing() throws Exception {
        register(ALEX, device());
        server.close();
        long before = apple.requests.size();
        try (ServerSocket taken = new ServerSocket(0, 50,
                java.net.InetAddress.getByName("127.0.0.1"))) {
            MainfoConfig config = new MainfoConfig(Support.PUBLIC_URL, "127.0.0.1",
                    taken.getLocalPort(), 30, "");
            assertThrows(IOException.class, () -> MainfoCore.start(dir, config,
                    new Support.FakeGame(), Support.tuning(Clock.systemUTC()), new BarkClient(),
                    apple.client(Clock.systemUTC())));
        }
        assertEquals(before, apple.requests.size());
    }

    private static MainfoServer.Tuning stoppingThrough(Executor stopping) {
        MainfoServer.Tuning usual = Support.tuning(Clock.systemUTC());
        return new MainfoServer.Tuning(usual.clock(), usual.ping(), usual.requestTimeout(),
                usual.streamDrain(), usual.cleanupPeriod(), usual.beforeCleanup(),
                usual.streamQueue(), usual.waitingQuests(), usual.questPatience(), stopping);
    }

    /** Closes the listening socket only after half a second. */
    private static final Executor SLOWLY = task -> {
        Thread thread = new Thread(() -> {
            sleep(500);
            task.run();
        });
        thread.setDaemon(true);
        thread.start();
    };

    private static void sleep(long millis) {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException e) {
            throw new IllegalStateException(e);
        }
    }

    private static boolean reachable(int port) {
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress("127.0.0.1", port), 300);
            return true;
        } catch (IOException e) {
            return false;
        }
    }

    private MainfoServer bareServer(Executor stopping) throws IOException {
        MainfoServer bare = new MainfoServer(server.core, Support.config(Support.PUBLIC_URL),
                server.game, UUID.randomUUID(), EventStore.open(
                        dir.resolve("bare"), 30, Clock.systemUTC()),
                null, link -> Optional.empty(), null, stoppingThrough(stopping));
        bare.start();
        return bare;
    }

    @Test
    void waitingForTheSocketLastsAsLongAsItIsOpen() throws IOException {
        MainfoServer bare = bareServer(SLOWLY);
        try {
            long started = System.nanoTime();
            bare.awaitRefusing(Duration.ofMillis(300));
            assertTrue(System.nanoTime() - started >= Duration.ofMillis(300).toNanos());
            assertTrue(reachable(bare.port()));
        } finally {
            bare.close();
        }
    }

    @Test
    void waitingForTheSocketEndsOnceItIsClosed() throws IOException {
        MainfoServer bare = bareServer(SLOWLY);
        try {
            int port = bare.port();
            bare.stopAccepting();
            bare.awaitRefusing(Duration.ofSeconds(5));
            assertFalse(reachable(port));
        } finally {
            bare.close();
        }
    }

    /** Stops the thread which stores events while it looks whether Alex may be notified. */
    private CountDownLatch holdEvents(CountDownLatch release) {
        CountDownLatch held = new CountDownLatch(1);
        server.game.beforeAllow = () -> {
            if (Thread.currentThread().getName().equals("mainfo-events")) {
                held.countDown();
                try {
                    release.await(800, TimeUnit.MILLISECONDS);
                } catch (InterruptedException e) {
                    throw new IllegalStateException(e);
                }
            }
        };
        return held;
    }

    private void restartStoppingThrough(Executor stopping) throws IOException {
        server.close();
        server = new Support.Fixture(dir, bark.client(), apple.client(Clock.systemUTC()),
                stoppingThrough(stopping));
    }

    private String registerWithAlerts() throws IOException {
        String token = register(ALEX, device());
        JsonObject alerts = JsonParser.parseString(
                Files.readString(SAMPLES.resolve("push-request.json"))).getAsJsonObject();
        alerts.addProperty("url", bark.url("AbCdEf123456"));
        assertEquals(204, server.call("PUT", "/api/v1/push", token, alerts.toString()).status());
        return token;
    }

    /** The server is closed later than the last wake-up, as it first stores what is waiting. */
    @Test
    void theLastWakeUpWaitsForASocketWhichClosesSlowly() throws Exception {
        restartStoppingThrough(SLOWLY);
        registerWithAlerts();
        CountDownLatch never = new CountDownLatch(1);
        CountDownLatch held = holdEvents(never);
        server.game.online.clear();
        record(EventType.CHAT);
        assertTrue(held.await(5, TimeUnit.SECONDS));
        int port = server.port;
        List<Boolean> found = new CopyOnWriteArrayList<>();
        apple.arriving = request -> found.add(reachable(port));
        server.close();
        assertEquals(List.of(false), found);
    }

    @Test
    void whatIsStillStoredWhileClosingWakesNoWidgetEarly() throws Exception {
        CountDownLatch release = new CountDownLatch(1);
        restartStoppingThrough(task -> {
            // Between the start of closing and the last wake-up.
            release.countDown();
            sleep(500);
            task.run();
        });
        registerWithAlerts();
        CountDownLatch held = holdEvents(release);
        record(EventType.JOIN);
        assertTrue(held.await(5, TimeUnit.SECONDS));
        server.close();
        assertEquals(1, sent(device()));
    }

    /** The cleanup cannot be scheduled, which is after the widgets are there. */
    @Test
    void aStartWhichFailsLateSendsNothing() throws Exception {
        register(ALEX, device());
        server.close();
        long before = apple.requests.size();
        MainfoServer.Tuning usual = Support.tuning(Clock.systemUTC());
        MainfoServer.Tuning broken = new MainfoServer.Tuning(usual.clock(), usual.ping(),
                usual.requestTimeout(), usual.streamDrain(), Duration.ZERO,
                usual.beforeCleanup(), usual.streamQueue());
        assertThrows(IOException.class, () -> MainfoCore.start(dir,
                Support.config(Support.PUBLIC_URL), new Support.FakeGame(), broken,
                new BarkClient(), apple.client(Clock.systemUTC())));
        assertEquals(before, apple.requests.size());
    }

    @Test
    void theLogHasNoTokenOfAWidget() throws Exception {
        PrintStream before = System.err;
        ByteArrayOutputStream log = new ByteArrayOutputStream();
        System.setErr(new PrintStream(log, true, StandardCharsets.UTF_8));
        try {
            String token = register(ALEX, device());
            apple.once(device(), 410, "Unregistered");
            record(EventType.JOIN);
            await(() -> {
                try {
                    return !stored().contains(device());
                } catch (IOException e) {
                    return false;
                }
            });
            assertEquals(204, put(token, request()).status());
            apple.always(device(), 403, "InvalidProviderToken");
            server.close();
        } finally {
            System.setErr(before);
        }
        assertFalse(log.toString(StandardCharsets.UTF_8).contains(device()), log.toString());
    }
}
