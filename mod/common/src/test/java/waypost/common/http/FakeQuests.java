package waypost.common.http;

import static waypost.common.http.Support.ALEX;
import static waypost.common.http.Support.SAM;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import waypost.common.quest.QuestBook;
import waypost.common.quest.QuestBook.Name;
import waypost.common.quest.QuestSource;
import waypost.common.quest.QuestState;

/**
 * A made up book of quests with two teams. Alex has done the first quest. Sam has done nothing, and
 * the second chapter, the quest {@link #SECRET} and everything about them are hidden from both.
 */
final class FakeQuests implements QuestSource {
    static final String FIRST = "0000000000000001";
    static final String NEXT = "0000000000000002";
    static final String LOCKED = "0000000000000003";
    static final String SECRET = "5EC0000000000001";
    static final String SECRET_CHAPTER = "5EC0000000000002";
    static final String IN_SECRET_CHAPTER = "5EC0000000000003";
    static final String SECRET_GROUP = "5EC0000000000004";
    static final String CHAPTER = "00000000000000C1";
    /** In none of the answers, whatever is asked. */
    static final List<String> SECRETS = List.of(SECRET, SECRET_CHAPTER, IN_SECRET_CHAPTER,
            SECRET_GROUP, "Secretquest", "Secretchapter", "Secretgroup", "Secrettext",
            "Secretdescription");

    final AtomicInteger books = new AtomicInteger();
    final AtomicInteger states = new AtomicInteger();
    /** Requests that the server has taken in: each asks for the revision once. */
    final AtomicInteger asked = new AtomicInteger();
    final Map<UUID, QuestState> teams = new ConcurrentHashMap<>();
    volatile long revision = 1;
    volatile String firstTitle = "&6First";
    /** More quests at the end of the first chapter. */
    volatile List<QuestBook.Quest> extra = List.of();
    /** Answers instead of a book or state while set. */
    volatile CompletableFuture<QuestBook> bookAnswer;
    volatile CompletableFuture<QuestState> stateAnswer;

    FakeQuests() {
        teams.put(ALEX.uuid(), state(Map.of(
                FIRST, entry(true, true, 100, List.of(1L), true),
                NEXT, entry(false, true, 34, List.of(3L, 0L), false),
                LOCKED, entry(false, false, 0, List.of(1L), false))));
        teams.put(SAM.uuid(), state(Map.of(
                FIRST, entry(false, true, 0, List.of(0L), false),
                NEXT, entry(false, false, 0, List.of(0L, 0L), false),
                LOCKED, entry(false, false, 0, List.of(0L), false))));
    }

    static QuestState.Entry entry(boolean done, boolean ready, int percent, List<Long> tasks,
            boolean unclaimed) {
        return new QuestState.Entry(done, ready, percent, tasks, unclaimed,
                QuestState.Hidden.NOTHING);
    }

    static QuestState state(Map<String, QuestState.Entry> quests) {
        return new QuestState(Set.of(CHAPTER), quests);
    }

    static QuestBook.Quest quest(String id, String title, List<String> needs, int tasks,
            String item, List<String> description) {
        return quest(id, title, null, needs, tasks, item, description);
    }

    static QuestBook.Quest quest(String id, String title, String key, List<String> needs,
            int tasks, String item, List<String> description) {
        List<QuestBook.Task> all = new ArrayList<>();
        for (int i = 0; i < tasks; i++) {
            all.add(new QuestBook.Task(QuestBook.TaskType.ITEM, 
                    new Name("Task " + i, key == null ? null : key + ".task"), item, 10));
        }
        return new QuestBook.Quest(id, new Name(title, key), 1.5, -2, "gear", 1, needs, 0, needs,
                item, false, false, all,
                List.of(new QuestBook.Reward(QuestBook.RewardType.XP, Name.NONE, null, 50)),
                description);
    }

    QuestBook makeBook() {
        QuestBook.Quest first = quest(FIRST, firstTitle, List.of(SECRET, IN_SECRET_CHAPTER), 1,
                "a:gem", List.of("&6Hello"));
        // The mods have no translation for this one.
        QuestBook.Quest next = quest(NEXT, "Next", "t.missing", List.of(FIRST, SECRET), 2, null,
                List.of("Words ".repeat(400)));
        QuestBook.Quest locked = quest(LOCKED, "Locked", "t.locked", List.of(NEXT), 1, null, List.of());
        QuestBook.Quest secret = quest(SECRET, "Secretquest", List.of(FIRST), 1, null,
                List.of("Secrettext"));
        QuestBook.Quest away = quest(IN_SECRET_CHAPTER, "Secretquest", List.of(), 1, null,
                List.of("Secretdescription"));
        List<QuestBook.Quest> chapter = new ArrayList<>(List.of(first, next, locked, secret));
        chapter.addAll(extra);
        return new QuestBook(
                List.of(new QuestBook.Group("00000000000000A1", new Name("Group", null)),
                        new QuestBook.Group(SECRET_GROUP, new Name("Secretgroup", null))),
                List.of(new QuestBook.Chapter(CHAPTER, new Name("Chapter", null),
                                "00000000000000A1", chapter,
                                List.of(new QuestBook.Link("00000000000000F1", IN_SECRET_CHAPTER,
                                                0, 0, "circle", 1),
                                        new QuestBook.Link("00000000000000F2", NEXT, 0, 1,
                                                "odd", 1))),
                        new QuestBook.Chapter(SECRET_CHAPTER, new Name("Secretchapter", null),
                                SECRET_GROUP, List.of(away), List.of())));
    }

    @Override
    public CompletableFuture<QuestBook> book(String language) {
        books.incrementAndGet();
        CompletableFuture<QuestBook> answer = bookAnswer;
        return answer != null ? answer : CompletableFuture.completedFuture(makeBook());
    }

    @Override
    public CompletableFuture<QuestState> state(UUID player) {
        states.incrementAndGet();
        CompletableFuture<QuestState> answer = stateAnswer;
        return answer != null ? answer : CompletableFuture.completedFuture(
                teams.getOrDefault(player, state(new LinkedHashMap<>())));
    }

    @Override
    public long revision() {
        asked.incrementAndGet();
        return revision;
    }
}
