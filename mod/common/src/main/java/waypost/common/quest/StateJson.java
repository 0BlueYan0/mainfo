package waypost.common.quest;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import java.util.ArrayList;
import java.util.List;

/** How far the team of a player is, in the words of the protocol. */
final class StateJson {
    private StateJson() {}

    /** Only what is visible, in the order of the book, which may not fit the state. */
    static JsonObject of(QuestBook book, QuestState state, String tag) {
        JsonArray done = new JsonArray();
        JsonArray unclaimed = new JsonArray();
        JsonArray open = new JsonArray();
        JsonArray half = new JsonArray();
        for (QuestBook.Chapter chapter : book.chapters()) {
            if (!state.chapters().contains(chapter.id())) {
                continue;
            }
            for (QuestBook.Quest quest : chapter.quests()) {
                QuestState.Entry entry = state.quests().get(quest.id());
                if (entry == null) {
                    continue;
                }
                if (entry.done()) {
                    done.add(quest.id());
                    if (entry.unclaimed()) {
                        unclaimed.add(quest.id());
                    }
                    continue;
                }
                JsonObject progress = entry.hidden() == QuestState.Hidden.ALL
                        ? null : progress(quest, entry);
                if (progress != null) {
                    half.add(progress);
                } else if (entry.ready()) {
                    open.add(quest.id());
                }
            }
        }
        JsonObject json = new JsonObject();
        json.addProperty("book", tag);
        json.add("done", done);
        json.add("unclaimed", unclaimed);
        json.add("open", open);
        json.add("half", half);
        return json;
    }

    /** Null if nothing was done yet. */
    private static JsonObject progress(QuestBook.Quest quest, QuestState.Entry entry) {
        List<Long> tasks = new ArrayList<>();
        boolean started = entry.percent() > 0;
        double sum = 0;
        // A shorter list means that the game does not show the others yet: nothing is said of them.
        for (int i = 0; i < Math.min(quest.tasks().size(), entry.tasks().size()); i++) {
            long max = Math.max(0, quest.tasks().get(i).max());
            long value = entry.tasks().get(i);
            value = Math.min(max, Math.max(0, value));
            tasks.add(value);
            started |= value > 0;
            if (max > 0) {
                sum += Math.min(100, value * 100.0 / max);
            }
        }
        if (!started) {
            return null;
        }
        // The game says 0 while something before the quest is missing.
        int percent = entry.percent() > 0 ? Math.min(100, entry.percent())
                : Math.max(1, (int) (sum / tasks.size()));
        JsonObject json = new JsonObject();
        json.addProperty("id", quest.id());
        json.addProperty("percent", percent);
        JsonArray values = new JsonArray();
        tasks.forEach(values::add);
        json.add("tasks", values);
        if (!entry.ready()) {
            json.addProperty("locked", true);
        }
        return json;
    }
}
