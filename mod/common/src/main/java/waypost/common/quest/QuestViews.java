package waypost.common.quest;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * One reading of the book with the pictures and names known at one time, and the answers made from
 * it. Players who see the same get the same bytes, which are made once.
 */
final class QuestViews {
    /** Teams of a server, whose secrets differ. More only means making an answer again. */
    private static final int KEPT_VIEWS = 8;
    private static final int KEPT_TAGS = 1000;
    private static final Set<String> SHAPES = Set.of("circle", "square", "rsquare", "diamond",
            "pentagon", "hexagon", "octagon", "gear", "heart", "none");

    final QuestBook book;
    final Map<String, String> codes;
    final Map<String, String> names;
    private final Map<String, JsonArray> texts = new ConcurrentHashMap<>();
    private final Map<String, View> views = bounded(KEPT_VIEWS);
    private final Map<String, String> tags = bounded(KEPT_TAGS);

    /**
     * @param codes from item ids to the names of their pictures
     * @param names from translation keys, empty for English
     */
    QuestViews(QuestBook book, Map<String, String> codes, Map<String, String> names) {
        this.book = book;
        this.codes = codes;
        this.names = names;
    }

    private static <V> Map<String, V> bounded(int size) {
        return new LinkedHashMap<String, V>(16, 0.75f, true) {
            @Override
            protected boolean removeEldestEntry(Map.Entry<String, V> eldest) {
                return size() > size;
            }
        };
    }

    /** The ids of all items the book shows. */
    Set<String> items() {
        Set<String> items = new HashSet<>();
        for (QuestBook.Chapter chapter : book.chapters()) {
            for (QuestBook.Quest quest : chapter.quests()) {
                items.add(quest.item());
                quest.tasks().forEach(task -> items.add(task.item()));
                quest.rewards().forEach(reward -> items.add(reward.item()));
            }
        }
        items.remove(null);
        return items;
    }

    /** What the player with this state sees of the book. */
    View view(QuestState state) {
        Map<String, QuestState.Entry> visible = new HashMap<>();
        List<QuestBook.Chapter> chapters = new ArrayList<>();
        StringBuilder seen = new StringBuilder();
        for (QuestBook.Chapter chapter : book.chapters()) {
            if (!state.chapters().contains(chapter.id())) {
                continue;
            }
            chapters.add(chapter);
            seen.append('|').append(chapter.id());
            for (QuestBook.Quest quest : chapter.quests()) {
                QuestState.Entry entry = state.quests().get(quest.id());
                if (entry != null) {
                    visible.put(quest.id(), entry);
                    seen.append(',').append(quest.id()).append(entry.hidden().ordinal())
                            .append(':').append(shownTasks(quest, entry));
                }
            }
        }
        String key = HexFormat.of().formatHex(sha256().digest(bytes(seen.toString())));
        synchronized (views) {
            return views.computeIfAbsent(key, k -> {
                Map<String, QuestState.Hidden> hidden = new HashMap<>();
                Map<String, Integer> tasks = new HashMap<>();
                for (QuestBook.Chapter chapter : chapters) {
                    for (QuestBook.Quest quest : chapter.quests()) {
                        QuestState.Entry entry = visible.get(quest.id());
                        if (entry != null) {
                            hidden.put(quest.id(), entry.hidden());
                            tasks.put(quest.id(), shownTasks(quest, entry));
                        }
                    }
                }
                return new View(k, chapters, hidden, tasks);
            });
        }
    }

    /**
     * How many tasks of the quest the player sees: the state has no progress for those the game does
     * not show yet. None if the quest only shows its title.
     */
    private static int shownTasks(QuestBook.Quest quest, QuestState.Entry entry) {
        return entry.hidden() == QuestState.Hidden.ALL
                ? 0 : Math.min(entry.tasks().size(), quest.tasks().size());
    }

    /**
     * The visible parts, which only depend on which quests are there, what is hidden of them and how
     * many of their tasks are shown.
     */
    final class View {
        private final String key;
        private final List<QuestBook.Chapter> chapters;
        private final Map<String, QuestState.Hidden> visible;
        /** How many tasks of each of those quests are shown. */
        private final Map<String, Integer> shown;
        private Reply bookReply;
        private final Map<String, Reply> chapterReplies = new HashMap<>();

        private View(String key, List<QuestBook.Chapter> chapters,
                Map<String, QuestState.Hidden> visible, Map<String, Integer> shown) {
            this.key = key;
            this.chapters = chapters;
            this.visible = visible;
            this.shown = shown;
        }

        synchronized Reply book() {
            if (bookReply == null) {
                bookReply = Reply.of(bookJson().toString(), true);
            }
            return bookReply;
        }

        /** Null if the player sees no chapter of this id. */
        synchronized Reply chapter(String id) {
            for (QuestBook.Chapter chapter : chapters) {
                if (chapter.id().equals(id)) {
                    return chapterReplies.computeIfAbsent(
                            id, k -> Reply.of(chapterJson(chapter).toString(), true));
                }
            }
            return null;
        }

        /** Changes with any of the answers above, and says nothing about what is left out. */
        String tag() {
            synchronized (tags) {
                String tag = tags.get(key);
                if (tag != null) {
                    return tag;
                }
            }
            MessageDigest digest = sha256();
            digest.update(bytes(book().etag()));
            chapters.forEach(chapter -> digest.update(bytes(chapter(chapter.id()).etag())));
            String tag = HexFormat.of().formatHex(digest.digest(), 0, 16);
            synchronized (tags) {
                tags.put(key, tag);
            }
            return tag;
        }

        private JsonObject bookJson() {
            JsonArray groups = new JsonArray();
            for (QuestBook.Group group : book.groups()) {
                if (chapters.stream().anyMatch(c -> group.id().equals(c.group()))) {
                    JsonObject json = object(group.id());
                    add(json, "title", title(group.title()));
                    groups.add(json);
                }
            }
            JsonArray list = new JsonArray();
            for (QuestBook.Chapter chapter : chapters) {
                JsonObject json = object(chapter.id());
                add(json, "title", title(chapter.title()));
                if (chapter.group() != null && book.groups().stream()
                        .anyMatch(g -> g.id().equals(chapter.group()))) {
                    json.addProperty("group", chapter.group());
                }
                JsonArray quests = new JsonArray();
                chapter.quests().stream().filter(q -> visible.containsKey(q.id()))
                        .forEach(q -> quests.add(questJson(q)));
                json.add("quests", quests);
                JsonArray links = new JsonArray();
                for (QuestBook.Link link : chapter.links()) {
                    if (visible.containsKey(link.quest())) {
                        JsonObject entry = object(link.id());
                        entry.addProperty("quest", link.quest());
                        place(entry, link.x(), link.y(), link.shape(), link.size());
                        links.add(entry);
                    }
                }
                if (!links.isEmpty()) {
                    json.add("links", links);
                }
                list.add(json);
            }
            JsonObject json = new JsonObject();
            json.add("groups", groups);
            json.add("chapters", list);
            return json;
        }

        private JsonObject questJson(QuestBook.Quest quest) {
            JsonObject json = object(quest.id());
            add(json, "title", title(quest.title()));
            place(json, quest.x(), quest.y(), quest.shape(), quest.size());
            List<String> needs = quest.needs().stream().filter(visible::containsKey).toList();
            json.add("needs", strings(needs));
            // Otherwise the number would tell that there are secret ones.
            if (quest.enough() > 0 && quest.enough() < needs.size()) {
                json.addProperty("enough", quest.enough());
            }
            List<String> lines = quest.lines().stream().filter(needs::contains).toList();
            if (!lines.equals(needs)) {
                json.add("lines", strings(lines));
            }
            if (visible.get(quest.id()) != QuestState.Hidden.ALL) {
                add(json, "icon", icon(quest.item()));
            }
            return json;
        }

        private JsonObject chapterJson(QuestBook.Chapter chapter) {
            JsonArray quests = new JsonArray();
            for (QuestBook.Quest quest : chapter.quests()) {
                QuestState.Hidden hidden = visible.get(quest.id());
                if (hidden != null) {
                    quests.add(contentJson(quest, hidden));
                }
            }
            JsonObject json = object(chapter.id());
            json.add("quests", quests);
            return json;
        }

        private JsonObject contentJson(QuestBook.Quest quest, QuestState.Hidden hidden) {
            JsonObject json = object(quest.id());
            if (hidden != QuestState.Hidden.NOTHING) {
                json.addProperty("hidden", hidden.name().toLowerCase(Locale.ROOT));
            }
            if (hidden == QuestState.Hidden.ALL) {
                return json;
            }
            if (quest.optional()) {
                json.addProperty("optional", true);
            }
            if (quest.repeat()) {
                json.addProperty("repeat", true);
            }
            JsonArray tasks = new JsonArray();
            for (QuestBook.Task task : quest.tasks().subList(0, shown.get(quest.id()))) {
                JsonObject entry = typed(task.type().name(), task.title(), task.item());
                entry.addProperty("max", task.max());
                tasks.add(entry);
            }
            if (!tasks.isEmpty()) {
                json.add("tasks", tasks);
            }
            JsonArray rewards = new JsonArray();
            for (QuestBook.Reward reward : quest.rewards()) {
                JsonObject entry = typed(reward.type().name(), reward.title(), reward.item());
                if (reward.count() > 0) {
                    entry.addProperty("count", reward.count());
                }
                rewards.add(entry);
            }
            if (!rewards.isEmpty()) {
                json.add("rewards", rewards);
            }
            if (hidden == QuestState.Hidden.NOTHING) {
                JsonArray text = texts.computeIfAbsent(quest.id(), k -> text(quest.description()));
                if (!text.isEmpty()) {
                    json.add("text", text);
                }
            }
            return json;
        }
    }

    private JsonObject typed(String type, QuestBook.Name name, String item) {
        JsonObject json = new JsonObject();
        json.addProperty("type", type.toLowerCase(Locale.ROOT));
        add(json, "title", title(name));
        add(json, "icon", icon(item));
        return json;
    }

    private JsonArray text(List<String> description) {
        JsonArray paragraphs = new JsonArray();
        for (RichText.Paragraph paragraph : RichText.parse(description, names::get)) {
            JsonObject json = new JsonObject();
            if (paragraph.divider()) {
                json.addProperty("divider", true);
            } else {
                JsonArray runs = new JsonArray();
                for (RichText.Run run : paragraph.runs()) {
                    JsonObject part = new JsonObject();
                    part.addProperty("t", run.t());
                    add(part, "c", run.c());
                    if (run.b()) {
                        part.addProperty("b", true);
                    }
                    if (run.i()) {
                        part.addProperty("i", true);
                    }
                    runs.add(part);
                }
                json.add("runs", runs);
            }
            paragraphs.add(json);
        }
        return paragraphs;
    }

    /** The translation if there is one, else the text of the game, without color codes. */
    private String title(QuestBook.Name name) {
        return title(name, names);
    }

    static String title(QuestBook.Name name, Map<String, String> names) {
        String translated = name.key() == null ? null : names.get(name.key());
        String title = translated == null ? null : RichText.plain(translated);
        return title != null ? title : name.text() == null ? null : RichText.plain(name.text());
    }

    private String icon(String item) {
        return item == null ? null : codes.get(item);
    }

    private static JsonObject object(String id) {
        JsonObject json = new JsonObject();
        json.addProperty("id", id);
        return json;
    }

    private static void add(JsonObject json, String name, String value) {
        if (value != null) {
            json.addProperty(name, value);
        }
    }

    private static JsonArray strings(List<String> values) {
        JsonArray array = new JsonArray(values.size());
        values.forEach(array::add);
        return array;
    }

    private static void place(JsonObject json, double x, double y, String shape, double size) {
        json.addProperty("x", number(x));
        json.addProperty("y", number(y));
        json.addProperty("shape", shape != null && SHAPES.contains(shape) ? shape : "circle");
        json.addProperty("size", number(size));
    }

    /** Without {@code .0}, and never one JSON cannot say. */
    private static Number number(double value) {
        if (!Double.isFinite(value)) {
            return 0;
        }
        if (value == (long) value) {
            return (long) value;
        }
        return value;
    }

    private static byte[] bytes(String text) {
        return text.getBytes(StandardCharsets.UTF_8);
    }

    private static MessageDigest sha256() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e); // every Java has SHA-256
        }
    }
}
