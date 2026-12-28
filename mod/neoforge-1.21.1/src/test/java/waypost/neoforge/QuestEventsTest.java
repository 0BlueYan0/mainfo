package waypost.neoforge;

import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import java.util.Map;
import java.util.UUID;
import static org.junit.jupiter.api.Assertions.assertSame;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionException;
import org.junit.jupiter.api.Test;
import waypost.common.Event;
import waypost.common.PlayerRef;
import waypost.common.quest.QuestBook.RewardType;
import waypost.common.quest.QuestBook.TaskType;

class QuestEventsTest {
    private static final PlayerRef ALEX = new PlayerRef(new UUID(0, 1), "Alex");
    private static final PlayerRef SAM = new PlayerRef(new UUID(0, 2), "Sam");

    @Test
    void aTeamGetsTenInTenSeconds() {
        QuestEvents.Limit limit = new QuestEvents.Limit();
        UUID team = new UUID(1, 1);
        for (int i = 0; i < 10; i++) {
            assertTrue(limit.allow(team, i));
        }
        assertFalse(limit.allow(team, 9_999));
        assertTrue(limit.allow(new UUID(1, 2), 9_999), "another team has its own count");
        assertTrue(limit.allow(team, 10_000), "the first one is ten seconds old");
        assertFalse(limit.allow(team, 10_000));
    }

    @Test
    void theOneWhoHandedInCountsAndOtherwiseTheOnlyOneOnline() {
        assertEquals(ALEX, QuestEvents.who(ALEX, List.of(ALEX, SAM)));
        assertEquals(SAM, QuestEvents.who(null, List.of(SAM)));
        assertNull(QuestEvents.who(null, List.of(ALEX, SAM)));
        assertNull(QuestEvents.who(null, List.of()));
    }

    private record Node(boolean secret, boolean untilDepsComplete, List<String> needs) {}

    private static boolean hideable(Map<String, Node> quests, String id) {
        return QuestEvents.hideable(id, at -> quests.get(at).secret(),
                at -> quests.get(at).untilDepsComplete(), at -> quests.get(at).needs());
    }

    @Test
    void aQuestTheGameCanHideFromSomebodyIsNotTold() {
        Map<String, Node> quests = Map.of(
                "open", new Node(false, false, List.of()),
                "after", new Node(false, false, List.of("open")),
                "secret", new Node(true, false, List.of()),
                "behindSecret", new Node(false, false, List.of("open", "secret")),
                "waits", new Node(false, true, List.of("open")),
                "behindWaits", new Node(false, false, List.of("waits")),
                "rootThatWaits", new Node(false, true, List.of()),
                "loop", new Node(false, false, List.of("loop")));
        assertFalse(hideable(quests, "open"));
        assertFalse(hideable(quests, "after"));
        assertTrue(hideable(quests, "secret"));
        assertTrue(hideable(quests, "behindSecret"), "not sure is as good as hidden");
        assertTrue(hideable(quests, "waits"));
        assertTrue(hideable(quests, "behindWaits"));
        assertFalse(hideable(quests, "rootThatWaits"), "there is nothing to wait for");
        assertTrue(hideable(quests, "loop"), "not sure is as good as hidden");
    }

    @Test
    void aFinishedQuestHasTheChineseNameOnlyIfThereIsOne() {
        Event both = QuestEvents.finished(null, "Gather stone", "收集石頭", 5);
        assertEquals("Gather stone", both.text());
        assertEquals("收集石頭", both.textZh());
        assertEquals(5, both.time());
        assertNull(QuestEvents.finished(null, "Look around", "Look around", 5).textZh());
        assertNull(QuestEvents.finished(null, "Look around", null, 5).textZh());
        Event chinese = QuestEvents.finished(null, null, "收集石頭", 5);
        assertEquals("收集石頭", chinese.text());
        assertNull(chinese.textZh());
        assertNull(QuestEvents.finished(null, null, null, 5));
    }

    @Test
    void kindsOfTasksAndRewards() {
        assertEquals(TaskType.ITEM, QuestEvents.taskType("ftbquests:item"));
        assertEquals(TaskType.KILL, QuestEvents.taskType("ftbquests:kill"));
        for (String go : List.of("location", "dimension", "biome", "structure")) {
            assertEquals(TaskType.GO, QuestEvents.taskType("ftbquests:" + go), go);
        }
        assertEquals(TaskType.GOAL, QuestEvents.taskType("ftbquests:advancement"));
        assertEquals(TaskType.CHECK, QuestEvents.taskType("ftbquests:checkmark"));
        assertEquals(TaskType.OTHER, QuestEvents.taskType("questsadditions:anything"));
        assertEquals(RewardType.ITEM, QuestEvents.rewardType("ftbquests:item"));
        assertEquals(RewardType.XP, QuestEvents.rewardType("ftbquests:xp"));
        assertEquals(RewardType.LEVELS, QuestEvents.rewardType("ftbquests:xp_levels"));
        assertEquals(RewardType.RANDOM, QuestEvents.rewardType("ftbquests:random"));
        assertEquals(RewardType.RANDOM, QuestEvents.rewardType("ftbquests:loot"));
        assertEquals(RewardType.CHOICE, QuestEvents.rewardType("ftbquests:choice"));
        assertEquals(RewardType.OTHER, QuestEvents.rewardType("ftbquests:command"));
    }

    @Test
    void shapesOfTheProtocol() {
        assertEquals("gear", QuestEvents.shape("gear"));
        assertEquals("none", QuestEvents.shape("none"));
        assertEquals("circle", QuestEvents.shape(""));
        assertEquals("circle", QuestEvents.shape("star_of_another_mod"));
    }

    @Test
    void anEntityTagHasTheTranslationKeyOfTags() {
        assertEquals("tag.entity_type.minecraft.raiders",
                QuestEvents.tagKey("minecraft:raiders"));
        assertEquals("tag.entity_type.c.bosses.big", QuestEvents.tagKey("#c:bosses/big"));
        assertNull(QuestEvents.tagKey(""));
    }

    @Test
    void onlyWhatCanWorkLaterStaysAnIllegalState() {
        Throwable busy = new QuestEvents.NotNow("busy");
        assertSame(busy, QuestEvents.failure(busy));
        Throwable other = QuestEvents.failure(new IllegalStateException("from the game"));
        assertFalse(other instanceof IllegalStateException);
        Throwable missing = new NoSuchMethodError("gone");
        assertSame(missing, QuestEvents.failure(missing));
    }

    @Test
    void tasksDoneInOrderAreSeenUpToTheFirstThatIsNotDone() {
        List<Integer> tasks = List.of(1, 2, 3);
        assertEquals(3, QuestEvents.seen(tasks, false, task -> false));
        assertEquals(1, QuestEvents.seen(tasks, true, task -> false));
        assertEquals(2, QuestEvents.seen(tasks, true, task -> task == 1));
        // The game stops at the gap, also when a later one is done.
        assertEquals(1, QuestEvents.seen(tasks, true, task -> task == 3));
        assertEquals(3, QuestEvents.seen(tasks, true, task -> true));
        assertEquals(0, QuestEvents.seen(List.<Integer>of(), true, task -> true));
    }

    @Test
    void whoWaitsIsAnsweredAlsoWhenBuildingThrowsAnError() {
        CompletableFuture<String> built = new CompletableFuture<>();
        QuestEvents.finish(built, () -> "book");
        assertEquals("book", built.join());

        CompletableFuture<String> broken = new CompletableFuture<>();
        Error error = new OutOfMemoryError("no room");
        QuestEvents.finish(broken, () -> {
            throw error;
        });
        assertTrue(broken.isCompletedExceptionally());
        assertSame(error, assertThrows(CompletionException.class, broken::join).getCause());
    }

    @Test
    void theSumOfTextsTellsWhichKeyHasWhichText() {
        assertNotEquals(sum("a", "x", "b", "y"), sum("a", "y", "b", "x"));
        assertNotEquals(sum("a", "x", "b", ""), sum("a", "", "b", "x"));
        assertEquals(sum("a", "x", "b", "y"), sum("b", "y", "a", "x"));
    }

    private static int sum(String a, String b, String c, String d) {
        return QuestEvents.addText(QuestEvents.addText(0, 1, Map.entry(a, b)), 1, Map.entry(c, d));
    }
}
