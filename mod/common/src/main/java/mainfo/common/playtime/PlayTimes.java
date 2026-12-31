package mainfo.common.playtime;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.google.gson.JsonPrimitive;
import java.io.Closeable;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.time.Clock;
import java.time.DayOfWeek;
import java.time.Duration;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.temporal.ChronoUnit;
import java.time.temporal.TemporalAdjusters;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.NavigableMap;
import java.util.Set;
import java.util.TreeMap;
import java.util.UUID;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.function.Function;
import java.util.function.LongSupplier;
import java.util.function.Predicate;
import mainfo.common.auth.DeviceStore;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * How long every player has really been playing, and how long they were away from the controls.
 *
 * <p>Readings are judged, added up and saved on a thread of their own, so that the game does not
 * wait. Time which is not decided yet is already counted as played, and moved over to away once
 * nothing has happened for long enough.
 */
public final class PlayTimes implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    /** A longer gap is a server which hangs or a computer which sleeps. */
    private static final long MAX_STEP = Duration.ofMinutes(1).toNanos();
    private static final long BETWEEN_WRITES = Duration.ofMinutes(1).toNanos();
    /** Days kept by themselves, today among them. Older ones are only part of all. */
    private static final int DAYS = 400;
    private static final int PODIUM_DAYS = 30;
    private static final int LISTED = 100;
    private static final long LISTED_FROM = Duration.ofMinutes(1).toNanos();
    /** Less than this much above what was seen is not worth taking for time from before. */
    private static final int MISSED_TICKS = 60 * 20;
    private static final long NANOS_PER_TICK = Duration.ofMillis(50).toNanos();
    private static final long SECOND = Duration.ofSeconds(1).toNanos();
    /** Far more than anyone can play, and little enough that a sum of two still fits. */
    private static final long MOST_SAVED_MILLIS = Duration.ofDays(36_500).toMillis();
    /** Readings that may wait, for a disk that hangs. */
    private static final int MAX_WAITING = 1000;

    private static final class Time {
        long active;
        long afk;

        void add(Time other) {
            active += other.active;
            afk += other.afk;
        }
    }

    private static final class Person {
        /** Null until it is known, and then the person is not listed. */
        String name;
        /** The play time of the game as far as it is accounted for. Never goes down. */
        int seen;
        long before;
        /** The days which are too old to be kept by themselves. */
        final Time old = new Time();
        final NavigableMap<LocalDate, Time> days = new TreeMap<>();
    }

    /** Someone who is online. */
    private static final class Session {
        long last;
        /** For how long nothing has happened. */
        long quiet;
        boolean away;
        /** By day, what is counted as played but may still turn out to be away. */
        final Map<LocalDate, Long> undecided = new HashMap<>();
    }

    private record See(List<Reading> online, long nanos, LocalDate day, PlayTimes times)
            implements Runnable {
        @Override
        public void run() {
            times.takeIn(this);
        }
    }

    private final Path file;
    private final long afkAfter;
    private final Clock clock;
    private final LongSupplier nanos;
    private final ScheduledThreadPoolExecutor worker = new ScheduledThreadPoolExecutor(1, task -> {
        Thread thread = new Thread(task, "mainfo-playtime");
        thread.setDaemon(true);
        return thread;
    });
    /** Not yet done, oldest first. Guarded by itself, like the two fields after it. */
    private final ArrayDeque<Runnable> pending = new ArrayDeque<>();
    private int readingsWaiting;
    private boolean closed;
    /** Guarded by itself. Never held while the disk is waited for. */
    private final Map<UUID, Person> people;
    // The rest is for the worker only.
    private final Watcher watcher = new Watcher();
    private final Map<UUID, Session> sessions = new HashMap<>();
    /** Who has been compared with the play time of the game since this start. */
    private final Set<UUID> checked = new HashSet<>();
    private boolean unsaved;
    private boolean failing;
    private long written;
    /** As of when the file has what was counted: the last write which worked, or the start. */
    private LocalDateTime savedAt;
    /** For tests, to stand in for a slow disk. */
    volatile Runnable beforeWrite = () -> {};

    private PlayTimes(Path file, Duration afkAfter, Clock clock, LongSupplier nanos,
            Map<UUID, Person> people) {
        this.file = file;
        this.afkAfter = afkAfter.toNanos();
        this.clock = clock;
        this.nanos = nanos;
        this.people = people;
        this.written = nanos.getAsLong();
        this.savedAt = now();
        // Also while nobody is online, what is left to write has to get to the disk.
        worker.scheduleWithFixedDelay(this::saveIfDue, 1, 1, TimeUnit.SECONDS);
    }

    /**
     * A file with broken content is set aside and the store starts empty.
     *
     * @throws IOException if the file is there but cannot be read or set aside
     */
    public static PlayTimes open(Path file, Duration afkAfter) throws IOException {
        return open(file, afkAfter, Clock.systemDefaultZone(), System::nanoTime);
    }

    /** With another date, time zone and elapsed time, for tests. */
    static PlayTimes open(Path file, Duration afkAfter, Clock clock, LongSupplier nanos)
            throws IOException {
        Map<UUID, Person> people = new HashMap<>();
        try {
            byte[] bytes = Files.readAllBytes(file);
            try {
                people = parse(new String(bytes, StandardCharsets.UTF_8));
            } catch (RuntimeException | StackOverflowError e) {
                Path kept = DeviceStore.setAside(file);
                LOG.error("{} is broken and was renamed to {}. Play times are counted anew.",
                        file, kept.getFileName(), e);
            }
        } catch (NoSuchFileException e) {
            // The first start.
        }
        return new PlayTimes(file, afkAfter, clock, nanos, people);
    }

    /**
     * Takes what the game has counted while the mod did not. Once at every start.
     *
     * @param names of the players whose name can be looked up
     */
    public void readOld(Path statsFolder, Map<UUID, String> names) {
        try {
            Map<UUID, String> known = new HashMap<>(names);
            add(() -> takeOld(statsFolder, known));
        } catch (RuntimeException e) {
            LOG.error("Cannot read the play time from before", e);
        }
    }

    /**
     * The same, asking for the names that are missing. Lists the folder and asks before it returns,
     * and only reads the files later.
     *
     * @param lookUp the name of a player, or null
     */
    public void readOld(Path statsFolder, Map<UUID, String> names,
            Function<UUID, String> lookUp) {
        Map<UUID, String> known = new HashMap<>(names);
        for (UUID player : OldTimes.players(statsFolder)) {
            known.computeIfAbsent(player, lookUp);
        }
        readOld(statsFolder, known);
    }

    /**
     * Everyone who is in the game now. Safe on the game thread: does not wait for the disk or
     * throw.
     */
    public void see(List<Reading> online) {
        try {
            // Now, not when the worker gets to it, which may be much later.
            add(new See(List.copyOf(online), nanos.getAsLong(), LocalDate.now(clock), this));
        } catch (RuntimeException e) {
            LOG.error("Cannot take in the play times", e);
        }
    }

    /** The player talked or gave a command. Safe on the game thread, like {@link #see}. */
    public void acted(UUID player) {
        add(() -> watcher.acted(player));
    }

    /**
     * The four lists and the first three of the last thirty days, as the JSON which is sent.
     *
     * @param allowed who may be listed
     */
    public String ranking(UUID asker, Predicate<UUID> allowed) {
        LocalDate today = LocalDate.now(clock);
        List<LocalDate> from = List.of(
                today.minusDays(PODIUM_DAYS - 1),
                today,
                today.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY)),
                today.withDayOfMonth(1));
        List<Totals> totals = new ArrayList<>();
        synchronized (people) {
            people.forEach((uuid, person) -> {
                if (person.name != null) {
                    totals.add(totals(uuid, person, from, today));
                }
            });
        }
        // Without the lock, as it asks others.
        totals.removeIf(someone -> !allowed.test(someone.uuid()));
        JsonObject root = new JsonObject();
        List<String> ranges = List.of("podium", "today", "week", "month", "all");
        for (int range = 0; range < ranges.size(); range++) {
            root.add(ranges.get(range), rows(totals, range, asker));
        }
        return root.toString();
    }

    /** Waits until everything seen so far has been taken in, for tests. */
    void settle() {
        if (worker.isShutdown()) {
            return;
        }
        try {
            worker.submit(() -> {}).get(20, TimeUnit.SECONDS);
        } catch (InterruptedException | ExecutionException | TimeoutException e) {
            throw new IllegalStateException(e);
        }
    }

    /** Finishes what is waiting, but gives up after a few seconds so the game server can stop. */
    @Override
    public void close() {
        synchronized (pending) {
            if (closed) {
                return;
            }
            closed = true;
            worker.execute(() -> {
                drain();
                if (unsaved) {
                    save(true);
                }
            });
        }
        worker.shutdown();
        try {
            if (!worker.awaitTermination(5, TimeUnit.SECONDS)) {
                LOG.warn("Stopped waiting for {} to be written", file);
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    /** Also for tests, to keep the worker busy. */
    void add(Runnable task) {
        synchronized (pending) {
            if (closed) {
                return;
            }
            boolean idle = pending.isEmpty();
            if (task instanceof See && ++readingsWaiting > MAX_WAITING) {
                // Only readings can go: what was said and the times from before come only once.
                for (Iterator<Runnable> waiting = pending.iterator(); waiting.hasNext();) {
                    if (waiting.next() instanceof See) {
                        waiting.remove();
                        readingsWaiting--;
                        break;
                    }
                }
            }
            pending.add(task);
            if (idle) {
                worker.execute(this::drain);
            }
        }
    }

    private void drain() {
        List<Runnable> tasks;
        synchronized (pending) {
            tasks = List.copyOf(pending);
            pending.clear();
            readingsWaiting = 0;
        }
        for (Runnable task : tasks) {
            try {
                task.run();
            } catch (Throwable e) {
                LOG.error("Cannot take in the play times", e);
            }
        }
        saveIfDue();
    }

    private void takeIn(See see) {
        Set<UUID> active = watcher.see(see.online());
        Set<UUID> here = new HashSet<>();
        synchronized (people) {
            for (Reading reading : see.online()) {
                UUID uuid = reading.player().uuid();
                here.add(uuid);
                Person person = people.computeIfAbsent(uuid, key -> {
                    unsaved = true;
                    return new Person();
                });
                if (!reading.player().name().equals(person.name)) {
                    person.name = reading.player().name();
                    unsaved = true;
                }
                if (checked.add(uuid)) {
                    takeMissed(person, reading.playTicks());
                } else if (reading.playTicks() > person.seen) {
                    person.seen = reading.playTicks();
                    unsaved = true;
                }
                count(person, uuid, see, active.contains(uuid));
            }
        }
        // Whoever left keeps what was not decided as played.
        sessions.keySet().retainAll(here);
    }

    private void count(Person person, UUID uuid, See see, boolean active) {
        Session session = sessions.get(uuid);
        if (session == null) {
            session = new Session();
            sessions.put(uuid, session);
        } else {
            long step = Math.max(0, Math.min(see.nanos() - session.last, MAX_STEP));
            if (step > 0) {
                unsaved = true;
                session.quiet += step;
                Time day = person.days.computeIfAbsent(see.day(), date -> new Time());
                if (session.away) {
                    day.afk += step;
                } else {
                    day.active += step;
                    session.undecided.merge(see.day(), step, Long::sum);
                    if (session.quiet >= afkAfter) {
                        session.undecided.forEach((date, time) -> {
                            // Gone if the date jumped so far that the day was added up
                            // meanwhile. Never below zero, which would break the file.
                            Time then = person.days.getOrDefault(date, person.old);
                            long moved = Math.min(time, then.active);
                            then.active -= moved;
                            then.afk += moved;
                            // A date which jumped back starts the day anew, and the rest of it
                            // is among the days which were added up.
                            long rest = Math.min(time - moved, person.old.active);
                            person.old.active -= rest;
                            person.old.afk += rest;
                        });
                        session.undecided.clear();
                        session.away = true;
                    }
                }
            }
        }
        session.last = see.nanos();
        // After adding: doing something cannot take back a time which is already long enough.
        if (active) {
            session.quiet = 0;
            session.away = false;
            session.undecided.clear();
        }
    }

    private void takeOld(Path statsFolder, Map<UUID, String> names) {
        Map<UUID, Integer> ticks = OldTimes.read(statsFolder);
        synchronized (people) {
            ticks.forEach((uuid, played) -> {
                Person person = people.get(uuid);
                if (person == null) {
                    if (played < MISSED_TICKS) {
                        return;
                    }
                    person = new Person();
                    people.put(uuid, person);
                }
                takeMissed(person, played);
            });
            // Also for those kept from before whose file is not there or cannot be read now.
            names.forEach((uuid, name) -> {
                Person person = people.get(uuid);
                if (person != null && name != null && !name.equals(person.name)) {
                    person.name = name;
                    unsaved = true;
                }
            });
        }
    }

    /**
     * What the game counted beyond what was seen was played without the mod. What was seen never
     * goes down, or another world or a backup and back would add old time a second time.
     */
    private void takeMissed(Person person, int ticks) {
        long missed = (long) ticks - person.seen;
        if (missed >= MISSED_TICKS) {
            person.before += missed * NANOS_PER_TICK;
            person.seen = ticks;
            unsaved = true;
        }
    }

    /** @param ranges by the index of the list: podium, today, week, month, all */
    private record Totals(UUID uuid, String name, Time[] ranges, long before) {}

    private static Totals totals(UUID uuid, Person person, List<LocalDate> from, LocalDate today) {
        Time[] ranges = new Time[from.size() + 1];
        for (int i = 0; i < from.size(); i++) {
            Time sum = new Time();
            person.days.subMap(from.get(i), true, today, true).values().forEach(sum::add);
            ranges[i] = sum;
        }
        Time all = new Time();
        all.add(person.old);
        person.days.values().forEach(all::add);
        ranges[from.size()] = all;
        return new Totals(uuid, person.name, ranges, person.before);
    }

    private static JsonArray rows(List<Totals> totals, int range, UUID asker) {
        boolean all = range == 4;
        // By the whole seconds which are sent, so that equal times look equal.
        Comparator<Totals> order = Comparator
                .<Totals>comparingLong(someone -> someone.ranges()[range].active / SECOND
                        + (all ? someone.before() / SECOND : 0))
                .reversed()
                .thenComparing(Totals::name, String.CASE_INSENSITIVE_ORDER)
                .thenComparing(someone -> someone.uuid().toString());
        List<Totals> listed = totals.stream()
                .filter(someone -> someone.ranges()[range].active + someone.ranges()[range].afk
                        + (all ? someone.before() : 0) >= LISTED_FROM)
                .sorted(order)
                .toList();
        int most = range == 0 ? 3 : LISTED;
        JsonArray rows = new JsonArray();
        for (int i = 0; i < listed.size(); i++) {
            Totals someone = listed.get(i);
            if (i >= most && (range == 0 || !someone.uuid().equals(asker))) {
                continue;
            }
            JsonObject player = new JsonObject();
            player.addProperty("uuid", someone.uuid().toString());
            player.addProperty("name", someone.name());
            JsonObject row = new JsonObject();
            row.addProperty("rank", i + 1);
            row.add("player", player);
            row.addProperty("active", someone.ranges()[range].active / SECOND);
            row.addProperty("afk", someone.ranges()[range].afk / SECOND);
            if (all && someone.before() >= SECOND) {
                row.addProperty("before", someone.before() / SECOND);
            }
            rows.add(row);
        }
        return rows;
    }

    private void saveIfDue() {
        // Also the periodic task, which an exception would end.
        try {
            if (unsaved && nanos.getAsLong() - written >= BETWEEN_WRITES) {
                save(false);
            }
        } catch (Throwable e) {
            LOG.error("Cannot save the play times", e);
        }
    }

    private LocalDateTime now() {
        return LocalDateTime.now(clock).truncatedTo(ChronoUnit.SECONDS);
    }

    /** @param last whether there is no later attempt, so that a failure is always said */
    private void save(boolean last) {
        written = nanos.getAsLong();
        LocalDateTime asOf = now();
        String content;
        synchronized (people) {
            content = encode(LocalDate.now(clock).minusDays(DAYS));
        }
        unsaved = false;
        try {
            beforeWrite.run();
            write(content);
            failing = false;
            savedAt = asOf;
        } catch (IOException | RuntimeException e) {
            unsaved = true;
            if (last) {
                LOG.warn("Cannot write {} while closing, play times are not saved since {}",
                        file, savedAt, e);
            } else if (!failing) {
                LOG.warn("Cannot write {}, trying again every minute", file, e);
                failing = true;
            }
        }
    }

    /** Also adds up the days up to {@code tooOld}, which changes no list. */
    private String encode(LocalDate tooOld) {
        JsonObject players = new JsonObject();
        people.forEach((uuid, person) -> {
            Map<LocalDate, Time> past = person.days.headMap(tooOld, true);
            past.values().forEach(person.old::add);
            past.clear();
            JsonObject json = new JsonObject();
            if (person.name != null) {
                json.addProperty("name", person.name);
            }
            json.addProperty("ticks", person.seen);
            json.addProperty("before", millis(person.before));
            json.addProperty("active", millis(person.old.active));
            json.addProperty("afk", millis(person.old.afk));
            JsonObject days = new JsonObject();
            person.days.forEach((date, time) -> {
                JsonObject day = new JsonObject();
                day.addProperty("active", millis(time.active));
                day.addProperty("afk", millis(time.afk));
                days.add(date.toString(), day);
            });
            json.add("days", days);
            players.add(uuid.toString(), json);
        });
        JsonObject root = new JsonObject();
        root.add("players", players);
        return root.toString();
    }

    private static long millis(long nanos) {
        return nanos / 1_000_000;
    }

    /** Written beside the file and then moved over it, so a crash leaves the old or the new one. */
    private void write(String content) throws IOException {
        Path target = file.toAbsolutePath();
        Files.createDirectories(target.getParent());
        Path temporary = target.resolveSibling(target.getFileName() + ".tmp");
        try (FileChannel channel = FileChannel.open(temporary, StandardOpenOption.CREATE,
                StandardOpenOption.TRUNCATE_EXISTING, StandardOpenOption.WRITE)) {
            ByteBuffer bytes = StandardCharsets.UTF_8.encode(content);
            while (bytes.hasRemaining()) {
                channel.write(bytes);
            }
            channel.force(true);
        }
        Files.move(temporary, target,
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }

    /** Throws a runtime exception for anything this class would not have written. */
    private static Map<UUID, Person> parse(String content) {
        Map<UUID, Person> read = new LinkedHashMap<>();
        JsonObject players = JsonParser.parseString(content).getAsJsonObject()
                .getAsJsonObject("players");
        for (Map.Entry<String, JsonElement> entry : players.entrySet()) {
            JsonObject json = entry.getValue().getAsJsonObject();
            Person person = new Person();
            if (json.has("name")) {
                JsonPrimitive name = json.getAsJsonPrimitive("name");
                if (!name.isString()) {
                    throw new IllegalArgumentException("not a name");
                }
                person.name = name.getAsString();
            }
            person.seen = Math.toIntExact(number(json, "ticks"));
            person.before = nanos(json, "before");
            person.old.active = nanos(json, "active");
            person.old.afk = nanos(json, "afk");
            for (Map.Entry<String, JsonElement> day : json.getAsJsonObject("days").entrySet()) {
                Time time = new Time();
                time.active = nanos(day.getValue().getAsJsonObject(), "active");
                time.afk = nanos(day.getValue().getAsJsonObject(), "afk");
                person.days.put(LocalDate.parse(day.getKey()), time);
            }
            read.put(OldTimes.uuid(entry.getKey()), person);
        }
        return read;
    }

    private static long number(JsonObject json, String name) {
        JsonPrimitive value = json.getAsJsonPrimitive(name);
        if (!value.isNumber()) {
            throw new IllegalArgumentException("not a number");
        }
        long number = Long.parseLong(value.getAsString());
        if (number < 0) {
            throw new IllegalArgumentException("negative");
        }
        return number;
    }

    private static long nanos(JsonObject json, String name) {
        long millis = number(json, name);
        if (millis > MOST_SAVED_MILLIS) {
            throw new IllegalArgumentException("too long a time");
        }
        return millis * 1_000_000;
    }
}
