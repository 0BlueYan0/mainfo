package waypost.neoforge;

import dev.architectury.event.EventResult;
import dev.ftb.mods.ftbquests.events.ClearFileCacheEvent;
import dev.ftb.mods.ftbquests.events.ObjectCompletedEvent;
import dev.ftb.mods.ftbquests.quest.Quest;
import dev.ftb.mods.ftbquests.quest.ServerQuestFile;
import dev.ftb.mods.ftbquests.quest.TeamData;
import java.util.Date;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Supplier;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerPlayer;
import net.neoforged.neoforge.common.util.FakePlayer;
import waypost.common.Event;
import waypost.common.PlayerRef;
import waypost.common.quest.QuestBook;
import waypost.common.quest.QuestSource;
import waypost.common.quest.QuestState;

/**
 * FTB Quests, read a little in every tick. This class and {@link FtbQuestReader} are only loaded
 * when FTB Quests and FTB Teams are there.
 */
final class FtbQuests implements QuestSource, AutoCloseable {
    /** Of the 2 ms a tick may lose. */
    private static final long BUDGET_NANOS = 1_800_000;
    private static final int QUEUE = 64;
    private static final int LOOK_FOR_CHANGES_TICKS = 200;
    private static final int ATTEMPTS = 3;

    // The events of FTB Quests cannot be taken back, so they are listened to once.
    private static boolean listening;
    private static volatile FtbQuests current;

    private final FtbQuestReader reader;
    private final TickWork work =
            new TickWork(BUDGET_NANOS, QUEUE, System::nanoTime, nanos -> {});
    /** So that whoever waits for an answer does not go on with it on the server thread. */
    private final ExecutorService answers = Executors.newSingleThreadExecutor(task -> {
        Thread thread = new Thread(task, "waypost-quests");
        thread.setDaemon(true);
        return thread;
    });
    private final QuestEvents.Limit limit = new QuestEvents.Limit();
    /** When each quest of each team was last recorded as finished. */
    private final Map<String, Long> told = new HashMap<>();
    /** How much each team has finished, to notice while its state is being read. */
    private final Map<UUID, Long> finished = new HashMap<>();
    private volatile long revision = 1;
    private volatile boolean asked;
    private Integer layout;
    private boolean looking;
    private boolean complained;
    private int ticks;
    private Consumer<Event> timeline = event -> {};
    private BiFunction<QuestBook.Name, String, String> titles = (name, language) -> null;

    private FtbQuests(MinecraftServer server) {
        reader = new FtbQuestReader(server);
    }

    static FtbQuests create(MinecraftServer server) {
        FtbQuests quests = new FtbQuests(server);
        current = quests;
        listen();
        quests.warmUp();
        return quests;
    }

    private static synchronized void listen() {
        if (listening) {
            return;
        }
        listening = true;
        ClearFileCacheEvent.EVENT.register(file -> {
            FtbQuests quests = current;
            if (quests != null && file.isServerSide()) {
                quests.revision++;
            }
        });
        ObjectCompletedEvent.GENERIC.register(event -> {
            FtbQuests quests = current;
            if (quests != null) {
                Safe.run("note a finished quest", () -> quests.finished.merge(
                        event.getData().getTeamId(), 1L, Long::sum));
            }
            return EventResult.pass();
        });
        ObjectCompletedEvent.QUEST.register(event -> {
            FtbQuests quests = current;
            if (quests != null) {
                Safe.run("record a finished quest", () -> quests.completed(
                        event.getQuest(), event.getData()));
            }
            return EventResult.pass();
        });
        // A command that completes a quest marks it first and its tasks after, and then FTB
        // Quests sends no event for the quest itself. Only those of the tasks tell.
        ObjectCompletedEvent.TASK.register(event -> {
            FtbQuests quests = current;
            if (quests != null) {
                Safe.run("record a finished quest", () -> quests.completedByCommand(
                        event.getTask().getQuest(), event.getData()));
            }
            return EventResult.pass();
        });
    }

    private void completedByCommand(Quest quest, TeamData team) {
        // Marked a moment ago, and not when an optional task is finished long after the quest.
        boolean justMarked = team.getCompletedTime(quest.id)
                .filter(time -> System.currentTimeMillis() - time.getTime() < 2_000)
                .isPresent();
        if (justMarked && quest.isCompletedRaw(team)) {
            completed(quest, team);
        }
    }

    /**
     * Reads everything once while the server starts. The first time loads classes and fills the
     * caches of the game, which made single steps take far more than a tick may lose.
     */
    private void warmUp() {
        long start = System.nanoTime();
        try {
            run(reader.book("en"));
            run(reader.state(new UUID(0, 0), team -> 0L));
            // What later comparisons start from: something can change before the first of them.
            layout = run(reader.layout());
            Safe.LOG.info("Read the quests once in {} ms",
                    (System.nanoTime() - start) / 1_000_000);
        } catch (RuntimeException | LinkageError e) {
            // Whoever asks for the quests is told, and it is logged then.
            Safe.LOG.warn("Could not read the quests while starting", e);
        }
    }

    private static <T> T run(FtbQuestReader.Read<T> read) {
        while (!read.step()) {
            // One step after another, without waiting for ticks.
        }
        return read.result.get();
    }

    /**
     * Where finished quests are told.
     *
     * @param titles makes the title in a language, as the book has it, or null
     */
    void tell(Consumer<Event> events, BiFunction<QuestBook.Name, String, String> titles) {
        this.titles = titles;
        timeline = events;
    }

    void tick() {
        if (++ticks % LOOK_FOR_CHANGES_TICKS == 0 && asked && !looking) {
            looking = read(reader::layout, result -> {
                Integer hash = result.get();
                if (layout != null && !layout.equals(hash)) {
                    revision++;
                }
                layout = hash;
                looking = false;
            }, () -> looking = false);
        }
        work.tick();
    }

    @Override
    public CompletableFuture<QuestBook> book(String language) {
        asked = true;
        return answer(() -> reader.book(language));
    }

    @Override
    public CompletableFuture<QuestState> state(UUID player) {
        return answer(() -> reader.state(player, team -> finished.getOrDefault(team, 0L)));
    }

    @Override
    public long revision() {
        return revision;
    }

    @Override
    public void close() {
        if (current == this) {
            current = null;
        }
        timeline = event -> {};
        work.close();
        answers.shutdown();
    }

    private <T> CompletableFuture<T> answer(Supplier<FtbQuestReader.Read<T>> start) {
        CompletableFuture<T> future = new CompletableFuture<>();
        Consumer<Throwable> fail = why -> complete(() -> future.completeExceptionally(why));
        // The records copy all they are given, thousands of entries, so they are built off the
        // server thread.
        Consumer<Supplier<T>> done = result -> complete(() -> QuestEvents.finish(future, result));
        if (!work.submit(job(start, done, fail))) {
            future.completeExceptionally(
                    new QuestEvents.NotNow("Too many are waiting for the quests"));
        }
        return future;
    }

    private void complete(Runnable completion) {
        if (!answers.isShutdown()) {
            answers.execute(completion);
        }
    }

    private <T> boolean read(Supplier<FtbQuestReader.Read<T>> start, Consumer<Supplier<T>> done,
            Runnable failed) {
        return work.submit(job(start, done, why -> failed.run()));
    }

    /** Starts over when what is being read changes under it. */
    private <T> TickWork.Job job(Supplier<FtbQuestReader.Read<T>> start, Consumer<Supplier<T>> done,
            Consumer<Throwable> failed) {
        return new TickWork.Job() {
            private FtbQuestReader.Read<T> read;
            private long at;
            private int attempts;

            @Override
            public boolean step() {
                if (read == null) {
                    at = revision;
                    read = start.get();
                    attempts++;
                    return false;
                }
                // Nothing more is read of a book that changed: what is left of the old one can
                // throw, and that would look as if this version could not be read.
                boolean last = at == revision && read.step();
                if (at == revision && !last) {
                    return false;
                }
                if (at == revision && !read.stale()) {
                    done.accept(read.result);
                    // Whoever got it builds from it on another thread, so it is let go here.
                    read = null;
                    return true;
                }
                if (attempts >= ATTEMPTS) {
                    throw new QuestEvents.NotNow("The quests keep changing");
                }
                read = null;
                return false;
            }

            @Override
            public void fail(Throwable thrown) {
                Throwable why = QuestEvents.failure(thrown);
                // Another version of FTB Quests would fail every time, so it is said once.
                if (!complained && !(why instanceof IllegalStateException)) {
                    complained = true;
                    Safe.LOG.error("Cannot read the quests of FTB Quests", why);
                }
                failed.accept(why);
            }
        };
    }

    private void completed(Quest quest, TeamData team) {
        if (!(quest.getQuestFile() instanceof ServerQuestFile file) || file.isLoading()) {
            return;
        }
        // Once for each team while the server runs, also after its progress was reset. A quest
        // that can be repeated counts again when it was finished at another time.
        String key = team.getTeamId() + "/" + quest.getCodeString();
        long when = team.getCompletedTime(quest.id).map(Date::getTime).orElse(0L);
        Long before = told.get(key);
        if (before != null && (!quest.canBeRepeated() || before == when)) {
            return;
        }
        if (FtbQuestReader.hideable(quest)) {
            return;
        }
        String english = titles.apply(reader.questTitle(quest, "en"), "en");
        String chinese = titles.apply(reader.questTitle(quest, "zh-Hant"), "zh-Hant");
        long now = System.currentTimeMillis();
        if (english == null && chinese == null || !limit.allow(team.getTeamId(), now)) {
            return;
        }
        told.put(key, when);
        ServerPlayer current = file.getCurrentPlayer();
        PlayerRef handedIn = current == null || current instanceof FakePlayer
                ? null : GameText.ref(current);
        List<PlayerRef> online = team.getOnlineMembers().stream()
                .filter(player -> !(player instanceof FakePlayer))
                .map(GameText::ref)
                .toList();
        timeline.accept(QuestEvents.finished(
                QuestEvents.who(handedIn, online), english, chinese, now));
    }
}
