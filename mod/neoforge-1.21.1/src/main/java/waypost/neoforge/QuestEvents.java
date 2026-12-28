package waypost.neoforge;

import java.util.ArrayDeque;
import java.util.Collection;
import java.util.Deque;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.SplittableRandom;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.function.Function;
import java.util.function.Predicate;
import java.util.function.Supplier;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.PlayerRef;
import waypost.common.quest.QuestBook.RewardType;
import waypost.common.quest.QuestBook.TaskType;

/**
 * The rules for telling about quests, and how the kinds of FTB Quests are called in the protocol.
 * Nothing here needs FTB Quests or Minecraft, so that it can be tested without them.
 */
final class QuestEvents {
    private static final Set<String> SHAPES = Set.of("circle", "square", "rsquare", "diamond",
            "pentagon", "hexagon", "octagon", "gear", "heart", "none");

    private QuestEvents() {}

    /** How many finished quests of one team are told: a command can finish thousands at once. */
    static final class Limit {
        private static final int MOST = 10;
        private static final long WINDOW_MILLIS = 10_000;

        private final Map<UUID, Deque<Long>> told = new HashMap<>();

        boolean allow(UUID team, long now) {
            Deque<Long> times = told.computeIfAbsent(team, unused -> new ArrayDeque<>());
            while (!times.isEmpty() && now - times.peekFirst() >= WINDOW_MILLIS) {
                times.pollFirst();
            }
            if (times.size() >= MOST) {
                return false;
            }
            times.add(now);
            return true;
        }
    }

    /**
     * @param handedIn who the game is handling right now, or null
     * @param online   the members of the team who are in the game
     */
    static PlayerRef who(PlayerRef handedIn, List<PlayerRef> online) {
        if (handedIn != null) {
            return handedIn;
        }
        return online.size() == 1 ? online.get(0) : null;
    }

    /**
     * Whether the game can keep this quest from somebody, whose team is less far. It errs on the
     * side of hiding: a title that was told cannot be taken back.
     *
     * @param secret            hidden for a reason of its own
     * @param untilNeedsAreDone hidden while something before it is missing
     * @param needs             what comes before it
     */
    static <T> boolean hideable(T quest, Predicate<T> secret, Predicate<T> untilNeedsAreDone,
            Function<T, ? extends Collection<T>> needs) {
        Deque<T> open = new ArrayDeque<>();
        Set<T> seen = new HashSet<>();
        open.add(quest);
        while (!open.isEmpty()) {
            T next = open.pop();
            if (!seen.add(next)) {
                continue;
            }
            Collection<T> before = needs.apply(next);
            if (secret.test(next) || !before.isEmpty() && untilNeedsAreDone.test(next)
                    || before.contains(quest)) {
                return true;
            }
            open.addAll(before);
        }
        return false;
    }

    /**
     * A finished quest for the timeline, or null if it has no name. The Chinese one is only added
     * if it is another: a quest without a translation has the English one in both languages.
     */
    static Event finished(PlayerRef who, String english, String chinese, long now) {
        // A pack can have its texts in Chinese only.
        String text = english != null ? english : chinese;
        return text == null ? null : new Event(0, now, EventType.QUEST, who, null, text, null, null,
                null, text.equals(chinese) ? null : chinese);
    }

    static TaskType taskType(String id) {
        return switch (id) {
            case "ftbquests:item" -> TaskType.ITEM;
            case "ftbquests:kill" -> TaskType.KILL;
            case "ftbquests:location", "ftbquests:dimension", "ftbquests:biome",
                    "ftbquests:structure" -> TaskType.GO;
            case "ftbquests:advancement" -> TaskType.GOAL;
            case "ftbquests:checkmark" -> TaskType.CHECK;
            default -> TaskType.OTHER;
        };
    }

    static RewardType rewardType(String id) {
        return switch (id) {
            case "ftbquests:item" -> RewardType.ITEM;
            case "ftbquests:xp" -> RewardType.XP;
            case "ftbquests:xp_levels" -> RewardType.LEVELS;
            case "ftbquests:random", "ftbquests:loot" -> RewardType.RANDOM;
            case "ftbquests:choice" -> RewardType.CHOICE;
            default -> RewardType.OTHER;
        };
    }

    static String shape(String shape) {
        return SHAPES.contains(shape) ? shape : "circle";
    }

    /** Something that can work a moment later, which the shared code is told this way. */
    static final class NotNow extends IllegalStateException {
        private static final long serialVersionUID = 1;

        NotNow(String message) {
            super(message);
        }
    }

    /**
     * What a reading is failed with. An illegal state means "ask again", so one that came out of
     * the game by surprise must not look like it.
     */
    static Throwable failure(Throwable why) {
        return why instanceof IllegalStateException && !(why instanceof NotNow)
                ? new UnsupportedOperationException(why) : why;
    }

    /**
     * How many of the tasks of a quest the game shows: of those that must be done in order, none
     * after the first that is not done.
     */
    static <T> int seen(List<T> tasks, boolean sequential, Predicate<T> completed) {
        for (int i = 0; sequential && i < tasks.size(); i++) {
            if (!completed.test(tasks.get(i))) {
                return i + 1;
            }
        }
        return tasks.size();
    }

    /** Mixed before it is added: else two swapped texts give the same sum. */
    static int addText(int sum, int locale, Map.Entry<?, ?> text) {
        long seed = 31L * (31 * locale + text.getKey().hashCode()) + text.getValue().hashCode();
        return sum + new SplittableRandom(seed).nextInt();
    }

    /** Also an error must reach whoever waits, or they wait for ever. */
    static <T> void finish(CompletableFuture<T> future, Supplier<T> result) {
        try {
            future.complete(result.get());
        } catch (Throwable e) {
            future.completeExceptionally(failure(e));
        }
    }

    /** The translation key of a tag of entities, or null without a tag. */
    static String tagKey(String tag) {
        String id = tag.startsWith("#") ? tag.substring(1) : tag;
        return id.isEmpty() ? null
                : "tag.entity_type." + id.replace(':', '.').replace('/', '.');
    }
}
