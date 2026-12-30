package mainfo.common.push;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.net.http.HttpTimeoutException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Flow;
import java.util.concurrent.SynchronousQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.function.Consumer;
import java.util.function.LongSupplier;
import java.util.regex.Pattern;
import javax.net.ssl.SSLContext;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/** Sends notifications to Apple's notification service with the key of the owner. */
public final class ApnsClient {
    enum Result {
        SENT,
        /** Apple no longer knows the phone, or the token is not of this app. */
        DEVICE_GONE,
        /** The key or the settings of the owner are wrong, which says nothing about the phone. */
        OWNER,
        /** Sending the same again would not help. */
        REFUSED,
        /** Too many for this phone. */
        BUSY,
        /** A failure of Apple's. */
        SERVER_ERROR,
        /** No connection. */
        UNREACHABLE,
        /** No answer in time, which held up a thread all along. */
        TIMED_OUT
    }

    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    private static final Duration TIMEOUT = Duration.ofSeconds(8);
    private static final int MAX_ANSWER = 4096;
    /** Apple refuses a token older than an hour, and one made again within 20 minutes. */
    private static final Duration RENEW = Duration.ofMinutes(50);
    private static final Duration YOUNG = Duration.ofMinutes(20);
    private static final Duration SAY_AGAIN = Duration.ofHours(1);
    private static final Pattern DEVICE_TOKEN = Pattern.compile("[0-9a-f]{64,200}");
    private static final Pattern REASON = Pattern.compile("[A-Za-z]{1,64}");
    /** Says only that there is something new, so that Apple learns nothing else. */
    private static final byte[] WIDGET =
            "{\"aps\":{\"content-changed\":true}}".getBytes(StandardCharsets.UTF_8);

    private record Token(String text, long issuedMillis, long issuedNanos) {}

    private final ApnsKey key;
    private final String topic;
    private final String environment;
    private final Clock clock;
    private final URI server;
    /** Null for the one of Java. */
    private final SSLContext tls;
    private final Duration timeout;
    private final LongSupplier nanos;
    /** Ends its threads soon, so that none is left long after the server has stopped. */
    private final ExecutorService threads = new ThreadPoolExecutor(0, Integer.MAX_VALUE, 1,
            TimeUnit.SECONDS, new SynchronousQueue<>(), task -> {
                Thread thread = new Thread(task, "mainfo-apns");
                thread.setDaemon(true);
                return thread;
            });
    /** Guarded by this, as are the three below. */
    private HttpClient http;
    private Token token;
    private Long said;
    private Long saidOfWidgets;

    /** @param environment {@code production} or {@code sandbox} */
    public ApnsClient(ApnsKey key, String topic, String environment, Clock clock) {
        // No setting of the mod can name another host.
        this(key, topic, environment, clock, URI.create(environment.equals("sandbox")
                        ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com"),
                null, TIMEOUT, System::nanoTime);
    }

    /** For tests, which connect to this machine. Nothing in the mod can reach this. */
    ApnsClient(ApnsKey key, String topic, String environment, Clock clock, URI server,
            SSLContext tls, Duration timeout, LongSupplier nanos) {
        this.key = key;
        this.topic = topic;
        this.environment = environment;
        this.clock = clock;
        this.server = server;
        this.tls = tls;
        this.timeout = timeout;
        this.nanos = nanos;
    }

    public String topic() {
        return topic;
    }

    public String environment() {
        return environment;
    }

    URI server() {
        return server;
    }

    /** Made when first needed, and used again. */
    synchronized HttpClient http() {
        if (http == null) {
            HttpClient.Builder builder = HttpClient.newBuilder()
                    .version(HttpClient.Version.HTTP_2)
                    .followRedirects(HttpClient.Redirect.NEVER)
                    .proxy(HttpClient.Builder.NO_PROXY)
                    .connectTimeout(timeout)
                    .executor(threads);
            if (tls != null) {
                builder.sslContext(tls);
            }
            http = builder.build();
        }
        return http;
    }

    /**
     * A router can drop an idle connection without a word, and the client would use it until every
     * request timed out. It cannot be closed on Java 17, so it is only let go.
     */
    private synchronized void forget(HttpClient used) {
        if (http == used) {
            http = null;
        }
    }

    /**
     * Sends one notification and waits for the answer.
     *
     * @param collapseId of which Apple keeps one, the same for another try
     * @param expiration in seconds since 1970, after which Apple drops it
     */
    Result send(String device, String collapseId, long expiration, byte[] payload) {
        return post(device, payload, false, request -> request
                .header("apns-topic", topic)
                .header("apns-push-type", "alert")
                .header("apns-priority", "10")
                .header("apns-expiration", Long.toString(expiration))
                .header("apns-collapse-id", collapseId));
    }

    /**
     * Wakes the widgets of a phone and waits for the answer. Apple is not to keep it, as the widget
     * also asks by itself.
     */
    Result wakeWidgets(String device) {
        return post(device, WIDGET, true, request -> request
                .header("apns-topic", topic + ".push-type.widgets")
                .header("apns-push-type", "widgets")
                .header("apns-priority", "10")
                .header("apns-expiration", "0"));
    }

    private Result post(
            String device, byte[] payload, boolean widgets, Consumer<HttpRequest.Builder> headers) {
        if (!DEVICE_TOKEN.matcher(device).matches()) {
            return Result.REFUSED;
        }
        Token used = token();
        for (boolean again = false; ; again = true) {
            HttpClient client = http();
            HttpRequest.Builder builder =
                    HttpRequest.newBuilder(server.resolve("/3/device/" + device))
                            .header("authorization", "bearer " + used.text())
                            .POST(HttpRequest.BodyPublishers.ofByteArray(payload));
            headers.accept(builder);
            HttpRequest request = builder.build();
            Beginning beginning = new Beginning();
            CompletableFuture<HttpResponse<String>> sent =
                    client.sendAsync(request, info -> beginning);
            HttpResponse<String> response;
            try {
                // The time limit of a request would end with the headers of the answer.
                response = sent.get(timeout.toNanos(), TimeUnit.NANOSECONDS);
            } catch (TimeoutException e) {
                sent.cancel(true);
                forget(client);
                return Result.TIMED_OUT;
            } catch (InterruptedException e) {
                sent.cancel(true);
                Thread.currentThread().interrupt();
                return Result.UNREACHABLE;
            } catch (ExecutionException e) {
                if (e.getCause() instanceof HttpTimeoutException) {
                    forget(client);
                    return Result.TIMED_OUT;
                }
                return Result.UNREACHABLE;
            } finally {
                // Whatever happened, the rest of an answer is not wanted.
                beginning.cancel();
            }
            int status = response.statusCode();
            String reason = reason(response.body());
            if (!again && status == 403 && reason.equals("ExpiredProviderToken")) {
                Token renewed = renewedAfter(used);
                if (renewed != null) {
                    used = renewed;
                    continue;
                }
            }
            Result result = result(status, reason);
            // Nobody notices a widget which is not woken, so every refusal of that is said.
            if (result == Result.OWNER || widgets && result == Result.REFUSED) {
                say(widgets, result, status, reason);
            }
            return result;
        }
    }

    private static Result result(int status, String reason) {
        if (status == 200) {
            return Result.SENT;
        }
        if (status == 410 || status == 400 && (reason.equals("BadDeviceToken")
                || reason.equals("DeviceTokenNotForTopic"))) {
            return Result.DEVICE_GONE;
        }
        if (status == 403 || status == 400 && (reason.equals("BadTopic")
                || reason.equals("MissingTopic") || reason.equals("TopicDisallowed"))) {
            return Result.OWNER;
        }
        if (status == 429) {
            return Result.BUSY;
        }
        return status >= 500 ? Result.SERVER_ERROR : Result.REFUSED;
    }

    /** The reason Apple gives, only if it is a plain word, as it goes into the log. */
    private static String reason(String answer) {
        try {
            String reason = JsonParser.parseString(answer)
                    .getAsJsonObject().get("reason").getAsString();
            return REASON.matcher(reason).matches() ? reason : "unknown";
        } catch (RuntimeException | StackOverflowError e) {
            return "unknown";
        }
    }

    /** Each on its own, as one can be refused while the other is taken. */
    private synchronized void say(boolean widgets, Result result, int status, String reason) {
        long now = nanos.getAsLong();
        Long last = widgets ? saidOfWidgets : said;
        if (last != null && now - last < SAY_AGAIN.toNanos()) {
            return;
        }
        if (widgets) {
            saidOfWidgets = now;
        } else {
            said = now;
        }
        LOG.warn("Apple refuses {} of the iPhone with {} {}.{}",
                widgets ? "to wake the widgets" : "the notifications", status, reason,
                result == Result.OWNER ? " Check the settings that start with apns-." : "");
    }

    /** The current provider token, made anew after 50 minutes by either clock. */
    private synchronized Token token() {
        if (token == null) {
            return renew();
        }
        long now = clock.millis();
        if (nanos.getAsLong() - token.issuedNanos() >= RENEW.toNanos()
                || now - token.issuedMillis() >= RENEW.toMillis()
                // Set back to before the token was made, which Apple would see in the future.
                || now / 1000 < token.issuedMillis() / 1000) {
            return renew();
        }
        return token;
    }

    /**
     * The token with which to send again after Apple found one expired, or null if there is none to
     * be had yet. Another thread may have made it already.
     */
    private synchronized Token renewedAfter(Token refused) {
        if (token != refused) {
            return token;
        }
        return nanos.getAsLong() - token.issuedNanos() > YOUNG.toNanos() ? renew() : null;
    }

    private synchronized Token renew() {
        long now = clock.millis();
        token = new Token(key.providerToken(now / 1000), now, nanos.getAsLong());
        return token;
    }

    /** The beginning of an answer, whatever its size. */
    static final class Beginning implements HttpResponse.BodySubscriber<String> {
        private final CompletableFuture<String> body = new CompletableFuture<>();
        private final ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        private volatile Flow.Subscription subscription;
        private volatile boolean over;

        void cancel() {
            over = true;
            Flow.Subscription current = subscription;
            if (current != null) {
                current.cancel();
            }
        }

        @Override
        public CompletionStage<String> getBody() {
            return body;
        }

        @Override
        public void onSubscribe(Flow.Subscription subscription) {
            this.subscription = subscription;
            // The subscription may come only after the sending has given up.
            if (over) {
                subscription.cancel();
            } else {
                subscription.request(1);
            }
        }

        @Override
        public void onNext(List<ByteBuffer> buffers) {
            for (ByteBuffer buffer : buffers) {
                byte[] part = new byte[Math.min(buffer.remaining(), MAX_ANSWER - bytes.size())];
                buffer.get(part);
                bytes.writeBytes(part);
            }
            if (bytes.size() >= MAX_ANSWER) {
                // Nothing more is asked for. A cancel from here can reach the stream of HTTP/2
                // before the client listens for the answer, which would lose its status.
                onComplete();
            } else {
                subscription.request(1);
            }
        }

        @Override
        public void onError(Throwable failure) {
            body.completeExceptionally(new IOException(failure));
        }

        @Override
        public void onComplete() {
            body.complete(bytes.toString(StandardCharsets.UTF_8));
        }
    }

    @Override
    public String toString() {
        return "ApnsClient[" + environment + "]";
    }
}
