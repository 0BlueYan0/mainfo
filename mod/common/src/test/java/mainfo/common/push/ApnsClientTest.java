package mainfo.common.push;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotSame;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.io.PrintStream;
import java.net.ServerSocket;
import java.net.URI;
import java.net.http.HttpClient;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Flow;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLServerSocket;
import javax.net.ssl.SSLSocket;
import mainfo.common.push.ApnsClient.Result;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

class ApnsClientTest {
    private static final String TOKEN = "ab".repeat(32);
    private static final byte[] PAYLOAD = "{\"aps\":{}}".getBytes(StandardCharsets.UTF_8);

    private FakeApple apple;
    private final Phones.Time clock = new Phones.Time();
    private final AtomicLong nanos = new AtomicLong(1_000);
    private ApnsClient client;

    @BeforeEach
    void start() throws IOException {
        apple = new FakeApple();
        client = apple.client(clock, nanos::get, Duration.ofSeconds(5));
    }

    @AfterEach
    void stop() {
        apple.close();
    }

    private Result send() {
        return client.send(TOKEN, "11111111-2222-3333-4444-555555555555", 1_800_000_000L, PAYLOAD);
    }

    private void pass(Duration time) {
        clock.advance(time);
        nanos.addAndGet(time.toNanos());
    }

    private String providerToken(int request) {
        return apple.requests.get(request).providerToken();
    }

    @Test
    void sendsWhatAppleAsksFor() {
        assertEquals(Result.SENT, send());
        FakeApple.Request request = apple.requests.get(0);
        assertEquals("POST", request.method());
        assertEquals("/3/device/" + TOKEN, request.path());
        assertEquals("app.ccysoft.mainfo", request.headers().get("apns-topic"));
        assertEquals("alert", request.headers().get("apns-push-type"));
        assertEquals("10", request.headers().get("apns-priority"));
        assertEquals("1800000000", request.headers().get("apns-expiration"));
        assertEquals("11111111-2222-3333-4444-555555555555",
                request.headers().get("apns-collapse-id"));
        assertArrayEquals(PAYLOAD, request.payload());
        assertTrue(request.signed());
        assertEquals(JsonParser.parseString("{\"alg\":\"ES256\",\"kid\":\"ABCDE12345\"}"),
                request.tokenHeader());
        assertEquals("TEAM123456", request.claims().get("iss").getAsString());
        assertEquals(clock.millis() / 1000, request.claims().get("iat").getAsLong());
    }

    @Test
    void asksForHttp2WithoutProxyOrRedirects() {
        HttpClient http = client.http();
        assertEquals(HttpClient.Version.HTTP_2, http.version());
        assertEquals(HttpClient.Redirect.NEVER, http.followRedirects());
        assertTrue(http.proxy().isPresent());
        assertEquals(java.net.Proxy.NO_PROXY,
                http.proxy().get().select(URI.create("https://api.push.apple.com")).get(0));
        assertTrue(http.executor().isPresent());
        CompletableFuture<Boolean> daemon = new CompletableFuture<>();
        http.executor().get().execute(() -> daemon.complete(Thread.currentThread().isDaemon()));
        assertTrue(daemon.join());
        assertSame(http, client.http(), "used again");
    }

    @Test
    void theConnectionIsUsedAgain() {
        send();
        send();
        assertEquals(apple.requests.get(0).port(), apple.requests.get(1).port());
    }

    /** Seen from the other side, since the fake Apple cannot speak it. */
    @Test
    void offersHttp2WhenItConnects() throws Exception {
        SSLContext tls;
        try (FakeBark certificate = new FakeBark()) {
            tls = certificate.tls();
        }
        CompletableFuture<List<String>> offered = new CompletableFuture<>();
        try (SSLServerSocket server =
                (SSLServerSocket) tls.getServerSocketFactory().createServerSocket(0)) {
            Thread accepting = new Thread(() -> {
                try (SSLSocket socket = (SSLSocket) server.accept()) {
                    socket.setHandshakeApplicationProtocolSelector((s, protocols) -> {
                        offered.complete(new ArrayList<>(protocols));
                        return "http/1.1";
                    });
                    socket.startHandshake();
                } catch (IOException e) {
                    offered.completeExceptionally(e);
                }
            });
            accepting.start();
            ApnsClient other = new ApnsClient(new ApnsKey(TestKeys.p256().getPrivate(), "A", "B"),
                    "app.a", "production", clock,
                    URI.create("https://localhost:" + server.getLocalPort()), tls,
                    Duration.ofSeconds(5), nanos::get);
            other.send(TOKEN, "id", 0, PAYLOAD);
            accepting.join(10_000);
        }
        assertTrue(offered.join().contains("h2"), offered.join().toString());
    }

    @Test
    void theRealHostsAreTheTwoOfApple() throws GeneralSecurityException {
        ApnsKey key = new ApnsKey(TestKeys.p256().getPrivate(), "A", "B");
        assertEquals(URI.create("https://api.push.apple.com"),
                new ApnsClient(key, "app.a", "production", clock).server());
        assertEquals(URI.create("https://api.sandbox.push.apple.com"),
                new ApnsClient(key, "app.a", "sandbox", clock).server());
    }

    @ParameterizedTest
    @CsvSource({
        "200,,SENT",
        "410,Unregistered,DEVICE_GONE",
        "410,ExpiredToken,DEVICE_GONE",
        "410,,DEVICE_GONE",
        "400,BadDeviceToken,DEVICE_GONE",
        "400,DeviceTokenNotForTopic,DEVICE_GONE",
        "403,InvalidProviderToken,OWNER",
        "403,BadEnvironmentKeyIdInToken,OWNER",
        "403,,OWNER",
        "400,BadTopic,OWNER",
        "400,MissingTopic,OWNER",
        "400,TopicDisallowed,OWNER",
        "400,BadExpirationDate,REFUSED",
        "404,BadPath,REFUSED",
        "405,MethodNotAllowed,REFUSED",
        "413,PayloadTooLarge,REFUSED",
        "429,TooManyRequests,BUSY",
        "500,InternalServerError,SERVER_ERROR",
        "503,ServiceUnavailable,SERVER_ERROR",
        "307,,REFUSED",
    })
    void readsTheAnswers(int status, String reason, Result expected) {
        apple.once(TOKEN, status, reason);
        assertEquals(expected, send());
        assertEquals(1, apple.requests.size());
    }

    /** As Apple answered on 2026-12-28. */
    @Test
    void readsARealAnswer() throws IOException {
        apple.answer(TOKEN, 403, FakeBark.textOf("/apns/invalid-provider-token.json"), java.util.Map.of());
        String log = logged(() -> assertEquals(Result.OWNER, send()));
        assertTrue(log.contains("InvalidProviderToken"), log);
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

    @Test
    void aWrongSetupOfTheOwnerIsSaidOnceAnHour() {
        apple.always(TOKEN, 403, "InvalidProviderToken");
        assertTrue(logged(this::send).contains("InvalidProviderToken"));
        pass(Duration.ofMinutes(59));
        assertEquals("", logged(this::send));
        pass(Duration.ofMinutes(2));
        String log = logged(this::send);
        assertTrue(log.contains("InvalidProviderToken"), log);
        assertFalse(log.contains(TOKEN) || log.contains(providerToken(0)), log);
    }

    /** Nobody notices a widget which is not woken, so every refusal of these is said. */
    @Test
    void aWidgetWhichAppleDoesNotWakeIsSaidOnItsOwn() {
        apple.always(TOKEN, 400, "BadExpirationDate");
        assertEquals("", logged(this::send));
        String log = logged(() -> assertEquals(Result.REFUSED, client.wakeWidgets(TOKEN)));
        assertTrue(log.contains("wake the widgets of the iPhone with 400 BadExpirationDate."), log);
        // It is nothing the owner has set.
        assertFalse(log.contains("apns-"), log);
        assertFalse(log.contains(TOKEN), log);
        assertEquals("", logged(() -> client.wakeWidgets(TOKEN)));

        apple.always(TOKEN, 403, "TopicDisallowed");
        log = logged(this::send);
        assertTrue(log.contains("the notifications of the iPhone with 403 TopicDisallowed."), log);
        assertEquals("", logged(() -> client.wakeWidgets(TOKEN)));
        pass(Duration.ofHours(1));
        log = logged(() -> client.wakeWidgets(TOKEN));
        assertTrue(log.contains("the widgets of the iPhone with 403 TopicDisallowed. Check"), log);
        assertFalse(log.contains("notifications"), log);

        // It is no refusal if the widget is gone or Apple has trouble.
        for (String answer : new String[] {
            "410 Unregistered", "429 TooManyRequests", "503 ServiceUnavailable"
        }) {
            pass(Duration.ofHours(1));
            apple.always(TOKEN, Integer.parseInt(answer.substring(0, 3)), answer.substring(4));
            assertEquals("", logged(() -> client.wakeWidgets(TOKEN)), answer);
        }
    }

    @Test
    void onlyAPlainReasonIsLogged() {
        for (String reason : new String[] {"Bad\\nThing " + TOKEN, "x".repeat(65), ""}) {
            ApnsClient fresh = apple.client(clock, nanos::get, Duration.ofSeconds(5));
            apple.answer(TOKEN, 403, "{\"reason\":\"" + reason + "\"}", java.util.Map.of());
            String log = logged(() -> fresh.send(TOKEN, "id", 0, PAYLOAD));
            assertTrue(log.contains("unknown"), log);
            assertFalse(log.contains(TOKEN) || log.contains("xxx"), log);
        }
    }

    @Test
    void theProviderTokenIsUsedForFiftyMinutes() {
        send();
        pass(Duration.ofMinutes(49));
        send();
        assertEquals(providerToken(0), providerToken(1));
        pass(Duration.ofMinutes(1));
        send();
        assertNotEquals(providerToken(0), providerToken(2));
        assertEquals(clock.millis() / 1000, apple.requests.get(2).claims().get("iat").getAsLong());
    }

    @Test
    void eitherClockEndsTheProviderToken() {
        send();
        clock.advance(Duration.ofMinutes(50));
        send();
        assertNotEquals(providerToken(0), providerToken(1), "the time of the system");
        nanos.addAndGet(Duration.ofMinutes(50).toNanos());
        send();
        assertNotEquals(providerToken(1), providerToken(2), "the monotonic time");
    }

    @Test
    void aClockSetBackDoesNotLeaveATokenFromTheFuture() {
        send();
        clock.advance(Duration.ofMinutes(-10));
        send();
        assertNotEquals(providerToken(0), providerToken(1));
        assertEquals(clock.millis() / 1000, apple.requests.get(1).claims().get("iat").getAsLong());
    }

    @Test
    void anExpiredTokenIsMadeAgainAndSentOnceMore() {
        send();
        pass(Duration.ofMinutes(21));
        apple.once(TOKEN, 403, "ExpiredProviderToken");
        assertEquals(Result.SENT, send());
        assertEquals(3, apple.requests.size());
        assertNotEquals(providerToken(1), providerToken(2));

        pass(Duration.ofMinutes(21));
        apple.always(TOKEN, 403, "ExpiredProviderToken");
        assertEquals(Result.OWNER, send());
        assertEquals(5, apple.requests.size(), "only once");
    }

    /** Apple refuses tokens which are made more often than every 20 minutes. */
    @Test
    void ayoungTokenIsNotMadeAgain() {
        send();
        pass(Duration.ofMinutes(19));
        apple.once(TOKEN, 403, "ExpiredProviderToken");
        assertEquals(Result.OWNER, send());
        assertEquals(2, apple.requests.size());
        send();
        assertEquals(providerToken(0), providerToken(2));
    }

    @Test
    void threadsMakeOneTokenTogether() throws InterruptedException {
        CountDownLatch go = new CountDownLatch(1);
        List<Thread> threads = new ArrayList<>();
        for (int i = 0; i < 8; i++) {
            Thread thread = new Thread(() -> {
                try {
                    go.await();
                } catch (InterruptedException e) {
                    return;
                }
                send();
            });
            thread.start();
            threads.add(thread);
        }
        go.countDown();
        for (Thread thread : threads) {
            thread.join(10_000);
        }
        assertEquals(8, apple.requests.size());
        assertEquals(1, apple.requests.stream().map(FakeApple.Request::providerToken).distinct().count());
    }

    @Test
    void noConnectionIsUnreachable() throws Exception {
        int port;
        try (ServerSocket free = new ServerSocket(0)) {
            port = free.getLocalPort();
        }
        ApnsClient nobody = new ApnsClient(new ApnsKey(TestKeys.p256().getPrivate(), "A", "B"),
                "app.a", "production", clock, URI.create("https://localhost:" + port),
                SSLContext.getDefault(), Duration.ofSeconds(5), nanos::get);
        assertEquals(Result.UNREACHABLE, nobody.send(TOKEN, "id", 0, PAYLOAD));
    }

    /** A router may drop a connection without a word, and the client would go on using it. */
    @Test
    void aTimeoutStartsWithANewClient() {
        ApnsClient hasty = apple.client(clock, nanos::get, Duration.ofMillis(500));
        assertEquals(Result.SENT, hasty.send(TOKEN, "id", 0, PAYLOAD));
        HttpClient before = hasty.http();
        CountDownLatch hold = new CountDownLatch(1);
        apple.hold = hold;
        assertEquals(Result.TIMED_OUT, hasty.send(TOKEN, "id", 0, PAYLOAD));
        apple.hold = null;
        hold.countDown();
        assertNotSame(before, hasty.http());
        assertEquals(Result.SENT, hasty.send(TOKEN, "id", 0, PAYLOAD));
    }

    @Test
    void aLongAnswerStillHasItsStatus() {
        apple.answer(TOKEN, 400,
                "{\"reason\":\"BadDeviceToken\",\"more\":\"" + "x".repeat(5_000_000) + "\"}",
                java.util.Map.of());
        // Cut off, so it is not JSON any more and no reason can be read from it.
        assertEquals(Result.REFUSED, send());
    }

    /**
     * Over HTTP/2 the cancel of a stream fails the answer, which the fake server of HTTP/1.1 does
     * not show, so what takes the answer is tried by itself.
     */
    @Test
    void aLongAnswerIsNotReadToTheEnd() {
        ApnsClient.Beginning beginning = new ApnsClient.Beginning();
        AtomicInteger asked = new AtomicInteger();
        AtomicBoolean cancelled = new AtomicBoolean();
        beginning.onSubscribe(new Flow.Subscription() {
            @Override
            public void request(long count) {
                asked.incrementAndGet();
            }

            @Override
            public void cancel() {
                cancelled.set(true);
                beginning.onError(new IOException("Stream cancelled"));
            }
        });
        int given = 0;
        while (given < asked.get() && given < 100) {
            given++;
            beginning.onNext(List.of(ByteBuffer.wrap(new byte[1024])));
        }
        assertEquals(4, given);
        CompletableFuture<String> body = beginning.getBody().toCompletableFuture();
        assertTrue(body.isDone() && !body.isCompletedExceptionally(), body.toString());
        assertEquals(4096, body.join().length());
        // A cancel from in here would still lose the status now and then over HTTP/2.
        assertFalse(cancelled.get());
        beginning.cancel();
        assertTrue(cancelled.get());
    }

    @Test
    void aSubscriptionWhichComesAfterTheCancelIsCancelledToo() {
        ApnsClient.Beginning beginning = new ApnsClient.Beginning();
        beginning.cancel();
        AtomicInteger asked = new AtomicInteger();
        AtomicBoolean cancelled = new AtomicBoolean();
        beginning.onSubscribe(new Flow.Subscription() {
            @Override
            public void request(long count) {
                asked.incrementAndGet();
            }

            @Override
            public void cancel() {
                cancelled.set(true);
            }
        });
        assertTrue(cancelled.get());
        assertEquals(0, asked.get());
    }

    /** The server writes until the connection is closed, which only the cancel does. */
    @Test
    void theRestOfALongAnswerIsRefusedOnceTheStatusIsKnown() throws Exception {
        SSLContext tls;
        try (FakeBark certificate = new FakeBark()) {
            tls = certificate.tls();
        }
        CompletableFuture<Void> closed = new CompletableFuture<>();
        try (SSLServerSocket server =
                (SSLServerSocket) tls.getServerSocketFactory().createServerSocket(0)) {
            Thread writing = new Thread(() -> {
                try (SSLSocket socket = (SSLSocket) server.accept()) {
                    socket.getInputStream().read(new byte[8192]);
                    OutputStream out = socket.getOutputStream();
                    out.write("HTTP/1.1 400 Bad Request\r\nContent-Length: 1000000000\r\n\r\n"
                            .getBytes(StandardCharsets.US_ASCII));
                    byte[] part = new byte[16_384];
                    while (!closed.isDone()) {
                        out.write(part);
                    }
                } catch (IOException e) {
                    closed.complete(null);
                }
            });
            writing.setDaemon(true);
            writing.start();
            ApnsClient other = new ApnsClient(new ApnsKey(TestKeys.p256().getPrivate(), "A", "B"),
                    "app.a", "production", clock,
                    URI.create("https://localhost:" + server.getLocalPort()), tls,
                    Duration.ofSeconds(5), nanos::get);
            assertEquals(Result.REFUSED, other.send(TOKEN, "id", 0, PAYLOAD));
            closed.get(10, TimeUnit.SECONDS);
        }
    }

    @Test
    void whatIsNotADeviceTokenIsNotSent() {
        assertEquals(Result.REFUSED, client.send("../x", "id", 0, PAYLOAD));
        assertEquals(0, apple.requests.size());
    }

    @Test
    void anInterruptEndsTheWait() throws InterruptedException {
        apple.hold = new CountDownLatch(1);
        List<Result> result = new ArrayList<>();
        Thread sending = new Thread(() -> result.add(send()));
        sending.start();
        while (apple.requests.isEmpty()) {
            Thread.sleep(10);
        }
        sending.interrupt();
        sending.join(2000);
        assertFalse(sending.isAlive());
        assertEquals(List.of(Result.UNREACHABLE), result);
    }
}
