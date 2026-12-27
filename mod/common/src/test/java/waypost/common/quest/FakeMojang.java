package waypost.common.quest;

import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * The four files Mojang publishes about a version, made up and served from this computer. The code
 * under test still sees the official addresses.
 */
final class FakeMojang implements AutoCloseable {
    static final String MANIFEST = "piston-meta.mojang.com/mc/game/version_manifest_v2.json";
    static final String VERSION = "piston-meta.mojang.com/v1/1.21.1.json";
    static final String INDEX = "piston-meta.mojang.com/v1/17.json";
    static final String CLIENT = "piston-data.mojang.com/v1/client.jar";

    final byte[] language = "{\"item.minecraft.stick\":\"\u6728\u68d2\"}".getBytes(StandardCharsets.UTF_8);
    final byte[] client;
    final Map<String, byte[]> served = new ConcurrentHashMap<>();
    /** Answered with a redirect to this address. */
    final Map<String, String> redirects = new ConcurrentHashMap<>();
    final List<String> requests = new CopyOnWriteArrayList<>();
    /** While set, the client jar stops half way. */
    volatile CountDownLatch hold;
    private final HttpServer server;
    private final ExecutorService threads = Executors.newCachedThreadPool();

    FakeMojang(byte[] client) throws IOException {
        this.client = client;
        publish("https://" + CLIENT);
        server = HttpServer.create(
                new InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0);
        server.setExecutor(threads);
        server.createContext("/", exchange -> {
            String path = exchange.getRequestURI().getPath().substring(1);
            requests.add(path);
            String redirect = redirects.get(path);
            byte[] body = served.get(path);
            try {
                if (redirect != null) {
                    exchange.getResponseHeaders().set("Location", redirect);
                    exchange.sendResponseHeaders(302, -1);
                } else if (body == null) {
                    exchange.sendResponseHeaders(404, -1);
                } else {
                    exchange.sendResponseHeaders(200, body.length);
                    try (OutputStream out = exchange.getResponseBody()) {
                        CountDownLatch wait = path.equals(CLIENT) ? hold : null;
                        out.write(body, 0, body.length / 2);
                        out.flush();
                        if (wait != null) {
                            wait.await();
                        }
                        out.write(body, body.length / 2, body.length - body.length / 2);
                    }
                }
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            } finally {
                exchange.close();
            }
        });
        server.start();
    }

    /** Writes the four files anew, naming this address for the client jar. */
    final void publish(String clientUrl) {
        String languageHash = sha1(language);
        served.put("resources.download.minecraft.net/" + languageHash.substring(0, 2) + "/"
                + languageHash, language);
        served.put(CLIENT, client);
        byte[] index = bytes("{\"objects\":{\"minecraft/lang/zh_tw.json\":{\"hash\":\""
                + languageHash + "\",\"size\":" + language.length + "}}}");
        served.put(INDEX, index);
        byte[] version = bytes("{\"assetIndex\":{\"url\":\"https://" + INDEX + "\",\"sha1\":\""
                + sha1(index) + "\",\"size\":" + index.length + "},\"downloads\":{\"client\":{"
                + "\"url\":\"" + clientUrl + "\",\"sha1\":\"" + sha1(client) + "\",\"size\":"
                + client.length + "}}}");
        served.put(VERSION, version);
        served.put(MANIFEST, bytes("{\"versions\":[{\"id\":\"1.20.1\",\"url\":\"x\",\"sha1\":\"x\"},"
                + "{\"id\":\"1.21.1\",\"url\":\"https://" + VERSION + "\",\"sha1\":\""
                + sha1(version) + "\"}]}"));
    }

    private static byte[] bytes(String text) {
        return text.getBytes(StandardCharsets.UTF_8);
    }

    static String sha1(byte[] content) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-1").digest(content));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    HttpURLConnection open(URI uri) throws IOException {
        return (HttpURLConnection) URI.create("http://127.0.0.1:" + server.getAddress().getPort()
                + "/" + uri.getHost() + uri.getRawPath()).toURL().openConnection();
    }

    @Override
    public void close() {
        CountDownLatch wait = hold;
        if (wait != null) {
            wait.countDown();
        }
        server.stop(0);
        threads.shutdownNow();
    }
}
