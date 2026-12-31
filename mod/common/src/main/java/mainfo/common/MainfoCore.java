package mainfo.common;

import java.io.Closeable;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.SecureRandom;
import java.time.Clock;
import java.time.Duration;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import mainfo.common.auth.DeviceStore;
import mainfo.common.auth.PairingService;
import mainfo.common.http.MainfoServer;
import mainfo.common.playtime.PlayTimes;
import mainfo.common.playtime.Reading;
import mainfo.common.push.ApnsClient;
import mainfo.common.push.ApnsKey;
import mainfo.common.push.BarkClient;
import mainfo.common.push.PushStore;
import mainfo.common.push.Pusher;
import mainfo.common.push.WidgetPusher;
import mainfo.common.push.WidgetStore;
import mainfo.common.quest.GameFiles;
import mainfo.common.quest.QuestService;
import mainfo.common.quest.QuestSource;
import mainfo.common.store.EventPipeline;
import mainfo.common.store.EventStore;
import mainfo.common.store.Skins;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/** Everything Mainfo does without the game: storage, pairing and the HTTP server. */
public final class MainfoCore implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    private static final int QUEUE_CAPACITY = 1000;

    private final MainfoConfig config;
    private final Clock clock;
    private final DeviceStore devices;
    private final PairingService pairing;
    private final EventStore events;
    private final Skins skins;
    private final PushStore pushStore;
    private final WidgetStore widgetStore;
    private final PlayTimes playTimes;
    private Pusher pusher;
    private WidgetPusher widgets;
    /** Whether the server has answered requests, or could have. */
    private boolean serving;
    private QuestService quests;
    /** Who each pairing link is for, which the page shows. At most one per player. */
    private final Map<String, PlayerRef> links = new HashMap<>();
    private MainfoServer server;
    private EventPipeline pipeline;
    private ScheduledExecutorService cleanup;
    private boolean closed;

    private MainfoCore(MainfoConfig config, Clock clock, DeviceStore devices, EventStore events,
            Skins skins, PushStore pushStore, WidgetStore widgetStore, PlayTimes playTimes) {
        this.playTimes = playTimes;
        this.widgetStore = widgetStore;
        this.pushStore = pushStore;
        this.config = config;
        this.clock = clock;
        this.devices = devices;
        this.events = events;
        this.skins = skins;
        this.pairing = new PairingService(devices, clock, new SecureRandom());
    }

    /**
     * @throws IOException if the address cannot be used or a file cannot be opened. Nothing is left
     *     running or open then.
     */
    public static MainfoCore start(Path dataDir, MainfoConfig config, GameBridge game)
            throws IOException {
        return start(dataDir, config, game, MainfoServer.Tuning.DEFAULT);
    }

    /**
     * @param quests null if the server has none
     * @param files  null if there are no quests
     */
    public static MainfoCore start(Path dataDir, MainfoConfig config, GameBridge game,
            QuestSource quests, GameFiles files) throws IOException {
        return start(dataDir, config, game, MainfoServer.Tuning.DEFAULT, new BarkClient(),
                quests, files);
    }

    /** With other intervals and limits, for tests. */
    public static MainfoCore start(Path dataDir, MainfoConfig config, GameBridge game,
            MainfoServer.Tuning tuning) throws IOException {
        return start(dataDir, config, game, tuning, new BarkClient());
    }

    /** With another way to reach Bark, for tests. */
    public static MainfoCore start(Path dataDir, MainfoConfig config, GameBridge game,
            MainfoServer.Tuning tuning, BarkClient bark) throws IOException {
        return start(dataDir, config, game, tuning, bark, null, null);
    }

    /** With another way to reach Apple, for tests. It is used whatever the settings say. */
    public static MainfoCore start(Path dataDir, MainfoConfig config, GameBridge game,
            MainfoServer.Tuning tuning, BarkClient bark, ApnsClient apns) throws IOException {
        return start(dataDir, config, game, tuning, bark, apns, null, null);
    }

    /** With everything that can be replaced, for tests. */
    public static MainfoCore start(Path dataDir, MainfoConfig config, GameBridge game,
            MainfoServer.Tuning tuning, BarkClient bark, QuestSource quests, GameFiles files)
            throws IOException {
        return start(dataDir, config, game, tuning, bark, null, quests, files);
    }

    private static MainfoCore start(Path dataDir, MainfoConfig config, GameBridge game,
            MainfoServer.Tuning tuning, BarkClient bark, ApnsClient apns, QuestSource quests,
            GameFiles files) throws IOException {
        MainfoCore core = null;
        EventStore events = null;
        boolean started = false;
        try {
            Files.createDirectories(dataDir);
            events = EventStore.open(
                    dataDir.resolve("events"), config.retentionDays(), tuning.clock());
            DeviceStore devices = DeviceStore.open(dataDir.resolve("devices.json"));
            UUID id = serverId(dataDir.resolve("server-id"));
            Skins skins = Skins.open(dataDir.resolve("skins.json"));
            PushStore pushStore = PushStore.open(dataDir.resolve("push.json"));
            WidgetStore widgetStore = WidgetStore.open(dataDir.resolve("widgets.json"));
            // Last, as it has a thread at once. A day is one of the time zone of the server.
            PlayTimes playTimes =
                    PlayTimes.open(dataDir.resolve("playtime.json"), config.afkAfter());
            core = new MainfoCore(config, tuning.clock(), devices, events, skins, pushStore,
                    widgetStore, playTimes);
            if (quests != null) {
                core.quests = new QuestService(
                        quests, files, dataDir, config.downloadAssets(), tuning.clock(),
                        tuning.questPatience());
            }
            core.run(game, id, tuning, bark, apns != null ? apns
                    : apns(dataDir, config.apns(), tuning.clock()));
            started = true;
            return core;
        } catch (RuntimeException e) {
            // The game server catches IOException to start without Mainfo.
            throw new IOException("Cannot start Mainfo", e);
        } finally {
            if (!started) {
                if (core != null) {
                    core.close();
                } else if (events != null) {
                    events.close();
                }
            }
        }
    }

    /** Null without a usable key, which leaves only Bark. */
    private static ApnsClient apns(Path dataDir, MainfoConfig.Apns settings, Clock clock) {
        // The data folder is in the folder of the server, where the owner starts a relative path.
        return ApnsKey.load(settings, dataDir.toAbsolutePath().getParent())
                .map(key -> new ApnsClient(key, settings.topic(), settings.environment(), clock))
                .orElse(null);
    }

    private void run(GameBridge game, UUID id, MainfoServer.Tuning tuning, BarkClient bark,
            ApnsClient apns) throws IOException {
        // Binds first, which is what most likely fails, before there is any thread to stop.
        server = new MainfoServer(
                this, config, game, id, events, pairing, this::pairView, quests, tuning);
        pusher = new Pusher(pushStore, devices, game, skins, id, clock, bark, apns);
        widgets = new WidgetPusher(widgetStore, devices, game, apns);
        pipeline = new EventPipeline(events, QUEUE_CAPACITY, event -> {
            server.publish(event);
            try {
                pusher.offer(event);
            } finally {
                // A failure of the notifications must not keep a change from the widgets.
                widgets.offer(event);
            }
        });
        cleanup = Executors.newSingleThreadScheduledExecutor(task -> {
            Thread thread = new Thread(task, "mainfo-cleanup");
            thread.setDaemon(true);
            return thread;
        });
        cleanup.scheduleAtFixedRate(() -> {
            try {
                tuning.beforeCleanup().run();
                events.deleteExpired();
            } catch (Throwable e) {
                // A task that throws is never run again.
                LOG.error("Cannot delete expired events", e);
            }
        }, 0, tuning.cleanupPeriod().toMillis(), TimeUnit.MILLISECONDS);
        if (quests != null) {
            quests.start();
        }
        server.start();
        serving = true;
    }

    private static UUID serverId(Path file) throws IOException {
        try {
            // Not readString: bytes that are not UTF-8 are broken content, not a read failure.
            String text = new String(Files.readAllBytes(file), StandardCharsets.UTF_8).trim();
            try {
                UUID id = UUID.fromString(text);
                // fromString also accepts shortened forms.
                if (id.toString().equalsIgnoreCase(text)) {
                    return id;
                }
            } catch (IllegalArgumentException e) {
                // Replaced below.
            }
            LOG.error("{} is broken, using a new server id. Apps will see a new server.",
                    file.getFileName());
        } catch (NoSuchFileException e) {
            // The first start.
        }
        UUID id = UUID.randomUUID();
        Path temporary = file.resolveSibling(file.getFileName() + ".tmp");
        Files.writeString(temporary, id.toString());
        Files.move(temporary, file,
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        return id;
    }

    /** The port in use, which differs from the setting when that is 0. */
    public int port() {
        return server.port();
    }

    /** Stores a public event. Safe on the game thread: does not wait for the disk or throw. */
    public void record(Event withoutSeq) {
        try {
            pipeline.offer(withoutSeq);
        } catch (RuntimeException e) {
            LOG.error("Cannot record an event", e);
        }
    }

    /**
     * Stores a private message if its sender or receiver has paired. Safe on the game thread: does
     * not wait for the disk or throw.
     */
    public void recordMsg(PlayerRef from, PlayerRef to, String text, String source) {
        try {
            if (from.uuid().equals(to.uuid())
                    || !(devices.isPaired(from.uuid()) || devices.isPaired(to.uuid()))) {
                return;
            }
            pipeline.offer(new Event(
                    0, clock.millis(), EventType.MSG, from, to, text, null, null, source));
        } catch (RuntimeException e) {
            // Without the exception message, which could quote the private message.
            LOG.error("Cannot record a private message: {}", e.getClass().getName());
        }
    }

    /** The quests, or null if the server has none. */
    public QuestService quests() {
        return quests;
    }

    /** Safe on the game thread: does not wait for the disk or throw. */
    public Optional<PlayerRef> findPaired(String name) {
        return devices.findPaired(name);
    }

    /**
     * Takes the {@code textures} values of players who are in the game. Safe on the game thread:
     * does not parse, wait for the disk or throw.
     */
    public void seeSkins(Map<UUID, String> textures) {
        try {
            skins.see(textures);
        } catch (RuntimeException e) {
            LOG.error("Cannot record the skins of players", e);
        }
    }

    /**
     * Takes what the game counted while the mod did not. Once at every start, before anybody can
     * join, on the game thread: it lists the folder but reads the files on another thread. Does not
     * throw.
     *
     * @param names  of the players whose name is known
     * @param lookUp the name of somebody who is not in {@code names}, or null
     */
    public void readOldTimes(Path statsFolder, Map<UUID, String> names,
            Function<UUID, String> lookUp) {
        try {
            playTimes.readOld(statsFolder, names, lookUp);
        } catch (RuntimeException e) {
            LOG.error("Cannot read the play time from before", e);
        }
    }

    /**
     * Takes everybody who is in the game now, about once a second, also when it is nobody. Safe on
     * the game thread: does not wait for the disk or throw.
     */
    public void seePlayers(List<Reading> online) {
        playTimes.see(online);
    }

    /** The player talked or gave a command. Safe on the game thread, like {@link #seePlayers}. */
    public void acted(UUID player) {
        playTimes.acted(player);
    }

    /** How long everybody has played. */
    public PlayTimes playTimes() {
        return playTimes;
    }

    public Skins skins() {
        return skins;
    }

    /** Notifications, and their settings for each device. */
    public Pusher pusher() {
        return pusher;
    }

    /** Waking the widgets, and their tokens. */
    public WidgetPusher widgets() {
        return widgets;
    }

    /**
     * A one-time link to a page that adds a phone for the player. The player's earlier link stops
     * working. May write a file, so it must not be called on the game's main thread.
     *
     * @throws IllegalStateException if the settings do not allow pairing; the message says why
     */
    public String createPairLink(PlayerRef player) {
        config.pairingProblem().ifPresent(problem -> {
            throw new IllegalStateException(problem);
        });
        synchronized (links) {
            String link = pairing.create(player).link();
            links.values().removeIf(other -> other.uuid().equals(player.uuid()));
            links.put(link, player);
            return config.publicUrl() + "/pair/" + link;
        }
    }

    private Optional<MainfoServer.PairView> pairView(String link) {
        synchronized (links) {
            PlayerRef player = links.get(link);
            if (player == null) {
                return Optional.empty();
            }
            Optional<PairingService.Offer> offer = pairing.byLink(link);
            if (offer.isEmpty()) {
                links.remove(link);
            }
            return offer.map(o -> new MainfoServer.PairView(player.name(), o.code()));
        }
    }

    /**
     * The paired devices. Methods that change them write a file and must not be called on the game's
     * main thread.
     */
    public DeviceStore devices() {
        return devices;
    }

    /** Stops the server, after storing and sending the events that are still waiting. */
    @Override
    public synchronized void close() {
        if (closed) {
            return;
        }
        closed = true;
        // Before anything changes, or a widget would be woken while the server still answers.
        if (widgets != null) {
            widgets.hold();
        }
        // Before the server, which would wait for the requests that wait for them.
        if (pusher != null) {
            pusher.stopTests();
        }
        if (server != null) {
            server.stopAccepting();
        }
        // Early, so that waiting for it overlaps with the rest.
        if (widgets != null && serving) {
            widgets.farewell(() -> server.awaitRefusing(Duration.ofSeconds(1)));
        }
        if (pipeline != null) {
            pipeline.close();
        }
        // Before what waits for phones, as nothing of it is needed and it has times to write.
        playTimes.close();
        if (server != null) {
            server.close();
        }
        if (quests != null) {
            quests.close();
        }
        if (pusher != null) {
            pusher.close();
        }
        if (widgets != null) {
            widgets.close();
        }
        if (cleanup != null) {
            cleanup.shutdown();
        }
        skins.close();
        try {
            events.close();
        } catch (UncheckedIOException e) {
            LOG.warn("Cannot close the event store", e);
        }
    }
}
