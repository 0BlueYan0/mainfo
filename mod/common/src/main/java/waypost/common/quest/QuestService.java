package waypost.common.quest;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import java.io.Closeable;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionException;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * The quests as the HTTP server answers them. {@link #ask} only asks the game and returns at once;
 * everything that waits or takes time is in {@link Pending}, which is for threads of its own.
 */
public final class QuestService implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    /** A read that takes longer is taken as lost, and started again. */
    private static final Duration STUCK = Duration.ofMinutes(1);
    private static final Duration STATE_AGE = Duration.ofSeconds(10);
    private static final int KEPT_STATES = 512;
    private static final Duration MOJANG_RETRY = Duration.ofMinutes(10);

    /** There is no answer. */
    public static final class Unavailable extends Exception {
        private final boolean later;

        private Unavailable(boolean later) {
            super(null, null, false, false);
            this.later = later;
        }

        /** Whether the same request can work in a moment. */
        public boolean later() {
            return later;
        }
    }

    /** A call of the source that may be shared. */
    private static final class Read<T> {
        private final long revision;
        private final long asked;
        private volatile long arrived;
        private final CompletableFuture<T> result;

        Read(long revision, Clock clock, CompletableFuture<T> call) {
            this.revision = revision;
            this.asked = clock.millis();
            // Noting the time is all that is done on the thread of the game.
            this.result = call.whenComplete((value, failure) -> arrived = clock.millis());
        }

        /**
         * @param age counted from the arrival, or a state that waited long for the game would be
         *            asked for again as soon as it is there
         */
        boolean usable(long now, long currentRevision, Duration age) {
            if (revision != currentRevision || result.isCompletedExceptionally()) {
                return false;
            }
            return result.isDone() ? now - arrived < age.toMillis() : now - asked < STUCK.toMillis();
        }
    }

    private final QuestSource source;
    private final GameFiles files;
    private final Clock clock;
    private final ItemPictures pictures;
    private final MojangAssets mojang;
    private final ExecutorService namesThread = Executors.newSingleThreadExecutor(task -> {
        Thread thread = new Thread(task, "waypost-names");
        thread.setDaemon(true);
        thread.setPriority(Thread.MIN_PRIORITY);
        return thread;
    });
    private final CompletableFuture<Map<String, String>> firstNames = new CompletableFuture<>();
    private volatile Map<String, String> names;
    private volatile boolean closed;
    private final Duration patience;

    private final Map<String, Read<QuestBook>> books = new ConcurrentHashMap<>();
    private final Map<UUID, Read<QuestState>> states = new LinkedHashMap<>(16, 0.75f, true) {
        @Override
        protected boolean removeEldestEntry(Map.Entry<UUID, Read<QuestState>> eldest) {
            return size() > KEPT_STATES;
        }
    };
    private final Map<String, QuestViews> views = new LinkedHashMap<>();
    /** Kinds of failures that were already logged. */
    private final Map<String, Boolean> logged = new ConcurrentHashMap<>();

    /**
     * @param dataDir  the folder of Waypost
     * @param download whether files of the game may be downloaded from Mojang
     * @param patience how long an answer waits for the game
     */
    public QuestService(QuestSource source, GameFiles files, Path dataDir, boolean download,
            Clock clock, Duration patience) {
        this(source, files, dataDir, download ? MojangAssets.HTTPS : null, clock, patience);
    }

    /** With another way to reach Mojang, for tests. Null downloads nothing. */
    QuestService(QuestSource source, GameFiles files, Path dataDir, MojangAssets.Fetcher mojang,
            Clock clock, Duration patience) {
        this.patience = patience;
        this.source = source;
        this.files = files;
        this.clock = clock;
        this.pictures = new ItemPictures(dataDir.resolve("quest-icons"), files);
        this.mojang = mojang != null ? new MojangAssets(
                dataDir.resolve("assets"), files, mojang, MOJANG_RETRY) : null;
    }

    /** Whether files of the game are downloaded, for tests. */
    boolean downloads() {
        return mojang != null;
    }

    /** How many states are held, for tests. */
    int keptStates() {
        synchronized (states) {
            return states.size();
        }
    }

    /** For tests of closing. */
    void onNamesThread(Runnable task) {
        namesThread.execute(task);
    }

    public void start() {
        pictures.start();
        namesThread.execute(() -> readNames(null));
        if (mojang != null) {
            mojang.start(game -> {
                try {
                    namesThread.execute(() -> readNames(game));
                } catch (RejectedExecutionException closing) {
                    // Nobody asks for names any more.
                }
            }, pictures::gameJar);
        }
    }

    private void readNames(byte[] game) {
        if (closed) {
            return;
        }
        Map<String, String> read = Map.of();
        try (AssetFiles assets = AssetFiles.open(files.assets(), null)) {
            read = Map.copyOf(ItemNames.read(assets, game));
        } catch (Throwable e) {
            LOG.warn("Cannot read the names of items: {}", e.toString());
        }
        names = read;
        firstNames.complete(read);
    }

    /**
     * Asks the game for what an answer needs, unless that was just done. Returns at once.
     *
     * @param language {@code zh-Hant} or {@code en}
     */
    public Pending ask(String language, UUID player) {
        long end = System.nanoTime() + patience.toNanos();
        long revision = source.revision();
        long now = clock.millis();
        Read<QuestBook> book = books.compute(language, (key, old) ->
                old != null && old.usable(now, revision, Duration.ofDays(36_500)) ? old
                        : new Read<>(revision, clock, call(() -> source.book(language))));
        Read<QuestState> state;
        synchronized (states) {
            state = states.get(player);
            if (state == null || !state.usable(now, revision, STATE_AGE)) {
                state = new Read<>(revision, clock, call(() -> source.state(player)));
                // Old ones are large and of no use any more.
                states.values().removeIf(other -> other.result.isDone()
                        && !other.usable(now, revision, STATE_AGE));
                states.put(player, state);
            }
        }
        return new Pending(language, end, book.result, state.result);
    }

    private static <T> CompletableFuture<T> call(
            java.util.function.Supplier<CompletableFuture<T>> read) {
        try {
            return read.get();
        } catch (RuntimeException | LinkageError e) {
            return CompletableFuture.failedFuture(e);
        }
    }

    /** What one request waits for. Its methods block and are not for the threads of requests. */
    public final class Pending {
        private final String language;
        private final long end;
        private final CompletableFuture<QuestBook> book;
        private final CompletableFuture<QuestState> state;

        private Pending(String language, long end, CompletableFuture<QuestBook> book,
                CompletableFuture<QuestState> state) {
            this.language = language;
            this.end = end;
            this.book = book;
            this.state = state;
        }

        public Reply book() throws Unavailable, InterruptedException {
            return views().view(await(state)).book();
        }

        /** Null if the player sees no chapter of this id. */
        public Reply chapter(String id) throws Unavailable, InterruptedException {
            return views().view(await(state)).chapter(id);
        }

        public Reply state() throws Unavailable, InterruptedException {
            QuestViews current = views();
            QuestState progress = await(state);
            return Reply.of(StateJson.of(
                    current.book, progress, current.view(progress).tag()).toString(), true);
        }

        private QuestViews views() throws Unavailable, InterruptedException {
            QuestBook read = await(book);
            boolean chinese = language.equals("zh-Hant");
            if (chinese) {
                await(firstNames);
            }
            Map<String, String> translations = chinese ? names : Map.of();
            Map<String, String> codes = pictures.codes();
            synchronized (views) {
                QuestViews current = views.get(language);
                if (current == null || current.book != read || current.codes != codes
                        || current.names != translations) {
                    current = new QuestViews(read, codes, translations);
                    views.put(language, current);
                    pictures.request(current.items());
                }
                return current;
            }
        }

        private <T> T await(Future<T> future) throws Unavailable, InterruptedException {
            try {
                return future.get(Math.max(0, end - System.nanoTime()), TimeUnit.NANOSECONDS);
            } catch (TimeoutException e) {
                throw new Unavailable(true);
            } catch (ExecutionException e) {
                throw failure(e.getCause());
            } catch (java.util.concurrent.CancellationException e) {
                throw new Unavailable(true);
            }
        }
    }

    private Unavailable failure(Throwable cause) {
        while (cause instanceof CompletionException && cause.getCause() != null) {
            cause = cause.getCause();
        }
        if (cause instanceof IllegalStateException) {
            return new Unavailable(true);
        }
        String kind = cause == null ? "?" : cause.getClass().getName();
        if (logged.putIfAbsent(kind, true) == null) {
            LOG.warn("Cannot read the quests", cause);
        }
        return new Unavailable(false);
    }

    /**
     * A name as the answers in this language have it, or null if it has none. Does not wait, so
     * right after the start the names of items can still be in English.
     */
    public String title(QuestBook.Name name, String language) {
        Map<String, String> known = names;
        return name == null ? null : QuestViews.title(
                name, language.equals("zh-Hant") && known != null ? known : Map.of());
    }

    /** The pictures of these names as Base64. Unknown names are left out. */
    public Reply pictures(List<String> codes) {
        JsonObject icons = new JsonObject();
        for (String code : new ArrayList<>(codes)) {
            byte[] png = ItemPictures.CODE.matcher(code).matches() ? pictures.picture(code) : null;
            if (png != null) {
                icons.addProperty(code, Base64.getEncoder().encodeToString(png));
            }
        }
        JsonObject json = new JsonObject();
        json.add("icons", icons);
        return Reply.of(json.toString(), false);
    }

    @Override
    public void close() {
        closed = true;
        if (mojang != null) {
            mojang.close();
        }
        pictures.close();
        namesThread.shutdown();
    }
}
