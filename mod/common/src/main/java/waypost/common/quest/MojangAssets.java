package waypost.common.quest;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URI;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.util.HexFormat;
import java.util.Set;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import java.util.regex.Pattern;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * The Chinese names and the pictures of the game itself, which a server does not have. Downloaded
 * from Mojang, and only if the owner asked for it, which stands for their agreement to the EULA.
 * Every file is checked against the hash and size Mojang publishes for it.
 */
final class MojangAssets implements Closeable {
    /** The longest that closing waits for work that goes on, so that the server stops at once. */
    static final Duration CLOSE_WAIT = Duration.ofSeconds(1);
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final URI MANIFEST =
            URI.create("https://piston-meta.mojang.com/mc/game/version_manifest_v2.json");
    private static final String RESOURCES = "https://resources.download.minecraft.net/";
    private static final Set<String> HOSTS = Set.of("piston-meta.mojang.com",
            "piston-data.mojang.com", "resources.download.minecraft.net",
            "launchermeta.mojang.com");
    private static final Pattern VERSION = Pattern.compile("[0-9A-Za-z][0-9A-Za-z._-]*");
    private static final Pattern SHA1 = Pattern.compile("[0-9a-f]{40}");
    private static final int MAX_JSON = 8 * 1024 * 1024;
    private static final long MAX_JAR = 64 * 1024 * 1024;
    private static final int CONNECT_TIMEOUT = 10_000;
    private static final int READ_TIMEOUT = 30_000;
    private static final Duration TOTAL = Duration.ofMinutes(10);

    /** How a connection is made, which tests replace. The address has been checked before. */
    interface Fetcher {
        HttpURLConnection open(URI uri) throws IOException;
    }

    static final Fetcher HTTPS = uri -> (HttpURLConnection) uri.toURL().openConnection();

    /** What Mojang publishes about a file. */
    private record Expected(String sha1, long size) {}

    private final Path dir;
    private final GameFiles files;
    private final Fetcher fetcher;
    private final Duration retry;
    private final ScheduledThreadPoolExecutor worker = new ScheduledThreadPoolExecutor(1, task -> {
        Thread thread = new Thread(task, "waypost-mojang");
        thread.setDaemon(true);
        thread.setPriority(Thread.MIN_PRIORITY);
        return thread;
    });
    private volatile boolean closed;
    private volatile HttpURLConnection current;
    private Consumer<byte[]> language;
    private BiConsumer<Path, String> gameJar;
    private boolean languageDone;
    private boolean warned;

    MojangAssets(Path dir, GameFiles files, Fetcher fetcher, Duration retry) {
        this.dir = dir;
        this.files = files;
        this.fetcher = fetcher;
        this.retry = retry;
        worker.setExecuteExistingDelayedTasksAfterShutdownPolicy(false);
    }

    /**
     * Gets what is missing on a thread of its own.
     *
     * @param language takes the file with the Chinese names
     * @param gameJar  takes the jar of the game and its hash
     */
    void start(Consumer<byte[]> language, BiConsumer<Path, String> gameJar) {
        this.language = language;
        this.gameJar = gameJar;
        worker.execute(this::attempt);
    }

    /** Waits for the attempt that is running, for tests. */
    void settle() {
        try {
            worker.submit(() -> {}).get(60, TimeUnit.SECONDS);
        } catch (InterruptedException | ExecutionException | TimeoutException e) {
            throw new IllegalStateException(e);
        }
    }

    private void attempt() {
        if (closed) {
            return;
        }
        try {
            if (!VERSION.matcher(files.gameVersion()).matches()) {
                throw new IOException("unknown version of the game");
            }
            get();
        } catch (IOException | RuntimeException | StackOverflowError e) {
            if (closed) {
                return;
            }
            // Once, so that a server without internet does not fill its log.
            if (!warned) {
                LOG.warn("Cannot get the files of Minecraft from Mojang, trying again later: {}",
                        e.toString());
                warned = true;
            } else {
                LOG.debug("Cannot get the files of Minecraft from Mojang", e);
            }
            try {
                worker.schedule(this::attempt, retry.toNanos(), TimeUnit.NANOSECONDS);
            } catch (RejectedExecutionException closing) {
                // Nothing left to try.
            }
        }
    }

    private void get() throws IOException {
        String version = files.gameVersion();
        Path record = dir.resolve("minecraft-" + version + ".json");
        Path languageFile = dir.resolve("zh_tw-" + version + ".json");
        Path ownJar = dir.resolve("minecraft-client-" + version + ".jar");
        Path blueMapJar =
                files.gameDir().resolve("bluemap").resolve("minecraft-client-" + version + ".jar");
        // What was published last time, so that a later start needs no network.
        Expected[] saved = load(record);
        if (saved != null && use(saved, languageFile, blueMapJar, ownJar)) {
            return;
        }

        JsonObject manifest = json(download(MANIFEST, null, MAX_JSON));
        JsonObject listed = null;
        for (JsonElement element : manifest.getAsJsonArray("versions")) {
            if (element.getAsJsonObject().get("id").getAsString().equals(version)) {
                listed = element.getAsJsonObject();
                break;
            }
        }
        if (listed == null) {
            throw new IOException("Mojang does not list version " + version);
        }
        JsonObject about = json(download(address(listed),
                new Expected(listed.get("sha1").getAsString(), -1), MAX_JSON));
        JsonObject assetIndex = about.getAsJsonObject("assetIndex");
        JsonObject index = json(download(address(assetIndex), expected(assetIndex, "sha1"),
                MAX_JSON));
        Expected names = expected(index.getAsJsonObject("objects")
                .getAsJsonObject("minecraft/lang/zh_tw.json"), "hash");
        JsonObject client = about.getAsJsonObject("downloads").getAsJsonObject("client");
        Expected jar = expected(client, "sha1");

        if (!matches(languageFile, names)) {
            URI address = URI.create(RESOURCES + names.sha1().substring(0, 2) + "/" + names.sha1());
            write(languageFile, download(address, names, MAX_JSON));
        }
        save(record, names, jar);
        deliverLanguage(languageFile);
        if (!matches(blueMapJar, jar) && !matches(ownJar, jar)) {
            downloadTo(address(client), jar, ownJar);
        }
        use(new Expected[] {names, jar}, languageFile, blueMapJar, ownJar);
    }

    /** Hands on what is there and right. True if nothing is missing. */
    private boolean use(Expected[] expected, Path languageFile, Path blueMapJar, Path ownJar)
            throws IOException {
        boolean names = matches(languageFile, expected[0]);
        if (names) {
            deliverLanguage(languageFile);
        }
        Path jar = matches(blueMapJar, expected[1]) ? blueMapJar
                : matches(ownJar, expected[1]) ? ownJar : null;
        if (jar != null && !closed) {
            gameJar.accept(jar, expected[1].sha1());
        }
        return names && jar != null;
    }

    private void deliverLanguage(Path file) throws IOException {
        if (!languageDone && !closed) {
            language.accept(Files.readAllBytes(file));
            languageDone = true;
        }
    }

    private static JsonObject json(byte[] content) {
        String text = new String(content, StandardCharsets.UTF_8);
        if (RichText.tooDeep(text)) {
            throw new IllegalArgumentException("nested too deeply");
        }
        return JsonParser.parseString(text).getAsJsonObject();
    }

    private static URI address(JsonObject object) throws IOException {
        try {
            return new URI(object.get("url").getAsString());
        } catch (URISyntaxException e) {
            throw new IOException("not an address");
        }
    }

    private static Expected expected(JsonObject object, String hash) throws IOException {
        Expected expected =
                new Expected(object.get(hash).getAsString(), object.get("size").getAsLong());
        if (!SHA1.matcher(expected.sha1()).matches() || expected.size() < 0) {
            throw new IOException("not a hash and a size");
        }
        return expected;
    }

    private Expected[] load(Path record) {
        try {
            JsonObject saved = json(Files.readAllBytes(record));
            return new Expected[] {expected(saved.getAsJsonObject("language"), "sha1"),
                expected(saved.getAsJsonObject("client"), "sha1")};
        } catch (NoSuchFileException e) {
            return null;
        } catch (IOException | RuntimeException e) {
            LOG.debug("Cannot read {}", record.getFileName(), e);
            return null;
        }
    }

    private void save(Path record, Expected names, Expected jar) throws IOException {
        JsonObject saved = new JsonObject();
        saved.add("language", json(names));
        saved.add("client", json(jar));
        write(record, saved.toString().getBytes(StandardCharsets.UTF_8));
    }

    private static JsonObject json(Expected expected) {
        JsonObject object = new JsonObject();
        object.addProperty("sha1", expected.sha1());
        object.addProperty("size", expected.size());
        return object;
    }

    private static MessageDigest sha1() {
        try {
            return MessageDigest.getInstance("SHA-1");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e); // every Java has SHA-1
        }
    }

    private boolean matches(Path file, Expected expected) {
        try {
            if (!Files.isRegularFile(file) || Files.size(file) != expected.size()) {
                return false;
            }
            MessageDigest digest = sha1();
            try (InputStream in = Files.newInputStream(file)) {
                byte[] buffer = new byte[64 * 1024];
                for (int count = in.read(buffer); count >= 0 && !closed; count = in.read(buffer)) {
                    digest.update(buffer, 0, count);
                }
            }
            return HexFormat.of().formatHex(digest.digest()).equals(expected.sha1());
        } catch (IOException e) {
            return false;
        }
    }

    private byte[] download(URI uri, Expected expected, int limit) throws IOException {
        java.io.ByteArrayOutputStream bytes = new java.io.ByteArrayOutputStream();
        receive(uri, expected, limit, bytes);
        return bytes.toByteArray();
    }

    /** Written beside the file and moved over it once it is complete and right. */
    private void downloadTo(URI uri, Expected expected, Path file) throws IOException {
        Files.createDirectories(dir);
        Path part = file.resolveSibling(file.getFileName() + ".part");
        try {
            try (OutputStream out = Files.newOutputStream(part)) {
                receive(uri, expected, MAX_JAR, out);
            }
            Files.move(part, file,
                    StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(part);
        }
    }

    /**
     * @param expected of the file, or null for the list of versions, which has no published hash.
     *                 A size below 0 is not known.
     */
    private void receive(URI uri, Expected expected, long limit, OutputStream out)
            throws IOException {
        // Also addresses that came out of a file of Mojang, so that nothing else is ever asked.
        if (!"https".equals(uri.getScheme()) || uri.getHost() == null
                || !HOSTS.contains(uri.getHost()) || uri.getRawUserInfo() != null
                || uri.getPort() != -1) {
            throw new IOException("not an address of Mojang");
        }
        long most = expected != null && expected.size() >= 0
                ? Math.min(limit, expected.size()) : limit;
        long end = System.nanoTime() + TOTAL.toNanos();
        HttpURLConnection connection = fetcher.open(uri);
        current = connection;
        boolean complete = false;
        try {
            connection.setInstanceFollowRedirects(false);
            connection.setConnectTimeout(CONNECT_TIMEOUT);
            connection.setReadTimeout(READ_TIMEOUT);
            if (closed) {
                throw new IOException("closing");
            }
            if (connection.getResponseCode() != 200) {
                throw new IOException(uri.getHost() + " answered " + connection.getResponseCode());
            }
            MessageDigest digest = sha1();
            long size = 0;
            try (InputStream in = connection.getInputStream()) {
                byte[] buffer = new byte[64 * 1024];
                for (int count = in.read(buffer); count >= 0; count = in.read(buffer)) {
                    size += count;
                    if (size > most || closed || System.nanoTime() > end) {
                        throw new IOException("the file is too large or took too long");
                    }
                    digest.update(buffer, 0, count);
                    out.write(buffer, 0, count);
                }
            }
            if (expected != null && (expected.size() >= 0 && size != expected.size()
                    || !HexFormat.of().formatHex(digest.digest()).equals(expected.sha1()))) {
                throw new IOException("the file does not match what Mojang published");
            }
            complete = true;
        } finally {
            current = null;
            if (!complete) {
                connection.disconnect();
            }
        }
    }

    private static void write(Path file, byte[] content) throws IOException {
        Files.createDirectories(file.getParent());
        Path part = file.resolveSibling(file.getFileName() + ".part");
        Files.write(part, content);
        Files.move(part, file,
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }

    /** Stops at once, also a download. */
    @Override
    public void close() {
        closed = true;
        worker.shutdown();
        HttpURLConnection connection = current;
        if (connection != null) {
            // On a thread of its own: it can wait for the one that is reading.
            Thread stop = new Thread(connection::disconnect, "waypost-mojang-stop");
            stop.setDaemon(true);
            stop.start();
        }
        try {
            // A connection that is not there yet cannot be stopped. Nothing is handed on any more.
            if (!worker.awaitTermination(CLOSE_WAIT.toMillis(), TimeUnit.MILLISECONDS)) {
                LOG.debug("Stopped waiting for a download");
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
