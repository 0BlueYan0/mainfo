package mainfo.common.push;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.function.LongSupplier;
import java.util.regex.Pattern;
import mainfo.common.auth.DeviceStore;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * The token with which the widgets of each device are woken, kept in a file of its own so that the
 * settings of the notifications do not touch it. A token lets anyone with the key of the owner wake
 * the phone, so it is never logged.
 *
 * <p>A token is forgotten once the server has been open for {@link #LIFETIME} since it was
 * registered. Nothing says that a widget was removed, but one that is there registers again. Time in
 * which the server is closed does not count, or a server open only in the evening could never say
 * that it has started.
 */
public final class WidgetStore {
    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    static final Duration LIFETIME = Duration.ofHours(24);
    private static final Pattern TOKEN = Pattern.compile("(?:[0-9a-f]{2}){32,100}");

    public record Registration(String device, UUID player, String token) {
        @Override
        public String toString() {
            return "Registration[device=" + device + "]";
        }
    }

    /**
     * @param before the open time in milliseconds which the file had
     * @param since  the {@link System#nanoTime} from which more is counted
     */
    private record Entry(Registration registration, long before, long since) {}

    private final Path file;
    private final LongSupplier nanos;
    /** By device. Never changed once published, so that reading does not wait for the disk. */
    private volatile Map<String, Entry> entries;

    private WidgetStore(Path file, LongSupplier nanos, Map<String, Entry> entries) {
        this.file = file;
        this.nanos = nanos;
        this.entries = entries;
    }

    /**
     * A file with broken content is set aside and the store starts empty.
     *
     * @throws IOException if the file is there but cannot be read or set aside
     */
    public static WidgetStore open(Path file) throws IOException {
        return open(file, System::nanoTime);
    }

    static WidgetStore open(Path file, LongSupplier nanos) throws IOException {
        byte[] bytes;
        try {
            bytes = Files.readAllBytes(file);
        } catch (NoSuchFileException e) {
            return new WidgetStore(file, nanos, Map.of());
        }
        try {
            return new WidgetStore(file, nanos,
                    parse(new String(bytes, StandardCharsets.UTF_8), nanos.getAsLong()));
        } catch (RuntimeException | StackOverflowError e) {
            // Not the parser's message: it can quote the file, which holds the tokens.
            Path kept = DeviceStore.setAside(file);
            LOG.error("{} is broken and was renamed to {}. Widgets register again by themselves.",
                    file, kept.getFileName());
            return new WidgetStore(file, nanos, Map.of());
        }
    }

    /** The token in lowercase, if it can be one. */
    public static Optional<String> token(String token) {
        String lower = token.toLowerCase(Locale.ROOT);
        return TOKEN.matcher(lower).matches() ? Optional.of(lower) : Optional.empty();
    }

    public Optional<Registration> get(String device) {
        return Optional.ofNullable(entries.get(device)).map(Entry::registration);
    }

    public List<Registration> all() {
        return entries.values().stream().map(Entry::registration).toList();
    }

    /**
     * Starts the lifetime again. The token is taken from any other device, as it names one app on
     * one phone.
     *
     * @throws UncheckedIOException if it cannot be saved. Nothing changes then.
     */
    public synchronized void put(String device, UUID player, String token) {
        Map<String, Entry> next = new LinkedHashMap<>(entries);
        next.values().removeIf(other -> other.registration().token().equals(token));
        next.put(device, new Entry(new Registration(device, player, token), 0, nanos.getAsLong()));
        try {
            write(next);
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
        entries = next;
    }

    /** At once, even if it cannot be saved. */
    public synchronized void remove(String device) {
        if (entries.containsKey(device)) {
            Map<String, Entry> next = new LinkedHashMap<>(entries);
            next.remove(device);
            replace(next);
        }
    }

    /** Unless the device has another token by now. */
    synchronized void remove(String device, String token) {
        if (get(device).map(r -> r.token().equals(token)).orElse(false)) {
            remove(device);
        }
    }

    /** Whether the device is registered and its lifetime is not over. */
    boolean isCurrent(String device) {
        Entry entry = entries.get(device);
        return entry != null && open(entry, nanos.getAsLong()) < LIFETIME.toMillis();
    }

    /**
     * Forgets the tokens whose lifetime is over.
     *
     * @param save also writes the open time of the others, of which a crash loses what is not
     *             written
     */
    synchronized void expire(boolean save) {
        Map<String, Entry> next = new LinkedHashMap<>(entries);
        next.keySet().removeIf(device -> !isCurrent(device));
        if (next.size() < entries.size() || save && !next.isEmpty()) {
            replace(next);
        }
    }

    private static long open(Entry entry, long now) {
        return entry.before() + Duration.ofNanos(now - entry.since()).toMillis();
    }

    private void replace(Map<String, Entry> next) {
        entries = next;
        try {
            write(next);
        } catch (IOException e) {
            LOG.warn("Cannot write {}, a change of the widgets is lost at a restart", file, e);
        }
    }

    /** Written beside the file and then moved over it, so a crash leaves the old or the new one. */
    private void write(Map<String, Entry> next) throws IOException {
        long now = nanos.getAsLong();
        JsonArray devices = new JsonArray();
        for (Entry entry : next.values()) {
            JsonObject json = new JsonObject();
            json.addProperty("device", entry.registration().device());
            json.addProperty("player", entry.registration().player().toString());
            json.addProperty("token", entry.registration().token());
            json.addProperty("open", open(entry, now));
            devices.add(json);
        }
        JsonObject root = new JsonObject();
        root.add("devices", devices);

        Path target = file.toAbsolutePath();
        Files.createDirectories(target.getParent());
        Path temporary = target.resolveSibling(target.getFileName() + ".tmp");
        try (FileChannel channel = FileChannel.open(temporary, StandardOpenOption.CREATE,
                StandardOpenOption.TRUNCATE_EXISTING, StandardOpenOption.WRITE)) {
            ByteBuffer bytes = StandardCharsets.UTF_8.encode(root.toString());
            while (bytes.hasRemaining()) {
                channel.write(bytes);
            }
            channel.force(true);
        }
        Files.move(temporary, target,
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }

    /** Throws a runtime exception for anything this class would not have written. */
    private static Map<String, Entry> parse(String content, long now) {
        Map<String, Entry> read = new LinkedHashMap<>();
        for (JsonElement element
                : JsonParser.parseString(content).getAsJsonObject().getAsJsonArray("devices")) {
            JsonObject json = element.getAsJsonObject();
            Registration registration = new Registration(
                    json.get("device").getAsString(),
                    UUID.fromString(json.get("player").getAsString()),
                    token(json.get("token").getAsString()).orElseThrow());
            read.put(registration.device(),
                    new Entry(registration, json.get("open").getAsLong(), now));
        }
        return read;
    }
}
