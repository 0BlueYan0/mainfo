package mainfo.common.push;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.sun.net.httpserver.HttpsConfigurator;
import com.sun.net.httpserver.HttpsServer;
import java.io.Closeable;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyPair;
import java.security.Signature;
import java.time.Clock;
import java.time.Duration;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.Queue;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.function.LongSupplier;
import javax.net.ssl.SSLContext;

/**
 * Apple's notification service on this machine. It only speaks HTTP/1.1, as the server of the JDK
 * does, and checks the token of the provider as Apple would.
 */
public final class FakeApple implements Closeable {
    public static final String KEY_ID = "ABCDE12345";
    public static final String TEAM_ID = "TEAM123456";

    /**
     * @param port   of the connection on the side of the client
     * @param signed whether the provider token is signed with the key
     */
    public record Request(String method, String path, Map<String, String> headers, byte[] payload,
            boolean signed, JsonObject tokenHeader, JsonObject claims, int port) {
        public String token() {
            return path.substring(path.lastIndexOf('/') + 1);
        }

        String providerToken() {
            return headers.get("authorization").substring("bearer ".length());
        }
    }

    private record Reply(int status, String body, Map<String, String> headers) {}

    public final List<Request> requests = new CopyOnWriteArrayList<>();
    private final Map<String, Queue<Reply>> once = new ConcurrentHashMap<>();
    private final Map<String, Reply> always = new ConcurrentHashMap<>();
    private final HttpsServer server;
    private final ExecutorService threads = Executors.newCachedThreadPool();
    private final SSLContext tls;
    private final KeyPair pair;
    /** Holds every answer until it is counted down. */
    public volatile CountDownLatch hold;
    /** Holds the answers for one device only, until its latch is counted down. */
    public final Map<String, CountDownLatch> holds = new ConcurrentHashMap<>();
    /** How many of the next requests for a device get the connection closed without an answer. */
    public final Map<String, java.util.concurrent.atomic.AtomicInteger> drops =
            new ConcurrentHashMap<>();
    /** Runs as a request arrives, before it is listed and answered. */
    public volatile java.util.function.Consumer<Request> arriving = request -> {};

    public FakeApple() throws IOException {
        try (FakeBark certificate = new FakeBark()) {
            tls = certificate.tls();
        }
        try {
            pair = TestKeys.p256();
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
        server = HttpsServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.setHttpsConfigurator(new HttpsConfigurator(tls));
        server.setExecutor(threads);
        server.createContext("/", exchange -> {
            String path = exchange.getRequestURI().getRawPath();
            byte[] payload = exchange.getRequestBody().readAllBytes();
            Map<String, String> headers = new ConcurrentHashMap<>();
            exchange.getRequestHeaders().forEach((name, values) ->
                    headers.put(name.toLowerCase(java.util.Locale.ROOT), values.get(0)));
            Request request = check(exchange.getRequestMethod(), path, headers, payload,
                    exchange.getRemoteAddress().getPort());
            arriving.accept(request);
            // Before it is listed, so that a test which saw the request may release it.
            CountDownLatch mine = holds.get(request.token());
            requests.add(request);
            CountDownLatch wait = mine != null ? mine : hold;
            if (wait != null) {
                try {
                    wait.await(30, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            }
            java.util.concurrent.atomic.AtomicInteger drop = drops.get(request.token());
            if (drop != null && drop.getAndDecrement() > 0) {
                exchange.close();
                return;
            }
            Queue<Reply> queued = once.get(request.token());
            Reply reply = queued == null ? null : queued.poll();
            if (reply == null) {
                reply = always.getOrDefault(request.token(), new Reply(200, "", Map.of()));
            }
            reply.headers().forEach(exchange.getResponseHeaders()::set);
            byte[] answer = reply.body().getBytes(StandardCharsets.UTF_8);
            exchange.sendResponseHeaders(reply.status(), answer.length == 0 ? -1 : answer.length);
            try {
                exchange.getResponseBody().write(answer);
            } finally {
                exchange.close();
            }
        });
        server.start();
    }

    private Request check(String method, String path, Map<String, String> headers, byte[] payload,
            int port) {
        boolean signed = false;
        JsonObject header = null;
        JsonObject claims = null;
        try {
            String[] parts = headers.get("authorization").substring("bearer ".length()).split("\\.");
            Signature signature = Signature.getInstance("SHA256withECDSAinP1363Format");
            signature.initVerify(pair.getPublic());
            signature.update((parts[0] + "." + parts[1]).getBytes(StandardCharsets.US_ASCII));
            signed = signature.verify(Base64.getUrlDecoder().decode(parts[2]));
            header = decode(parts[0]);
            claims = decode(parts[1]);
        } catch (RuntimeException | GeneralSecurityException e) {
            // Left unsigned, which the tests see.
        }
        return new Request(method, path, headers, payload, signed, header, claims, port);
    }

    private static JsonObject decode(String part) {
        return JsonParser.parseString(
                new String(Base64.getUrlDecoder().decode(part), StandardCharsets.UTF_8))
                .getAsJsonObject();
    }

    private static Reply reply(int status, String reason) {
        return new Reply(status, reason == null ? "" : "{\"reason\":\"" + reason + "\"}", Map.of());
    }

    /** For the next request for this device only, one after the other. */
    public void once(String token, int status, String reason) {
        once.computeIfAbsent(token, t -> new ConcurrentLinkedQueue<>()).add(reply(status, reason));
    }

    public void always(String token, int status, String reason) {
        always.put(token, reply(status, reason));
    }

    void answer(String token, int status, String body, Map<String, String> headers) {
        always.put(token, new Reply(status, body, headers));
    }

    void forget(String token) {
        always.remove(token);
    }

    public URI address() {
        return URI.create("https://localhost:" + server.getAddress().getPort());
    }

    ApnsKey key() {
        return new ApnsKey(pair.getPrivate(), KEY_ID, TEAM_ID);
    }

    /** A client of the mod which talks to this server. */
    public ApnsClient client(Clock clock) {
        return client(clock, System::nanoTime, Duration.ofSeconds(5));
    }

    ApnsClient client(Clock clock, LongSupplier nanos, Duration timeout) {
        return new ApnsClient(
                key(), "app.ccysoft.mainfo", "production", clock, address(), tls, timeout, nanos);
    }

    @Override
    public void close() {
        CountDownLatch wait = hold;
        if (wait != null) {
            wait.countDown();
        }
        holds.values().forEach(CountDownLatch::countDown);
        server.stop(0);
        threads.shutdownNow();
    }
}
