package waypost.neoforge;

import dev.ftb.mods.ftbquests.quest.Chapter;
import dev.ftb.mods.ftbquests.quest.ChapterGroup;
import dev.ftb.mods.ftbquests.quest.DependencyRequirement;
import dev.ftb.mods.ftbquests.quest.Quest;
import dev.ftb.mods.ftbquests.quest.QuestLink;
import dev.ftb.mods.ftbquests.quest.QuestObject;
import dev.ftb.mods.ftbquests.quest.QuestObjectBase;
import dev.ftb.mods.ftbquests.quest.ServerQuestFile;
import dev.ftb.mods.ftbquests.quest.TeamData;
import dev.ftb.mods.ftbquests.quest.loot.RewardTable;
import dev.ftb.mods.ftbquests.quest.reward.ItemReward;
import dev.ftb.mods.ftbquests.quest.reward.RandomReward;
import dev.ftb.mods.ftbquests.quest.reward.Reward;
import dev.ftb.mods.ftbquests.quest.reward.RewardAutoClaim;
import dev.ftb.mods.ftbquests.quest.task.AdvancementTask;
import dev.ftb.mods.ftbquests.quest.task.ItemTask;
import dev.ftb.mods.ftbquests.quest.task.KillTask;
import dev.ftb.mods.ftbquests.quest.task.Task;
import dev.ftb.mods.ftbquests.quest.translation.TranslationKey;
import dev.ftb.mods.ftbquests.quest.translation.TranslationManager;
import dev.ftb.mods.ftbquests.quest.translation.TranslationTable;
import dev.ftb.mods.ftbteams.api.FTBTeamsAPI;
import dev.ftb.mods.ftbteams.api.Team;
import java.lang.reflect.Field;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.ConcurrentModificationException;
import java.util.Deque;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;
import java.util.function.Supplier;
import net.minecraft.core.component.DataComponents;
import net.minecraft.core.registries.BuiltInRegistries;
import net.minecraft.locale.Language;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.network.chat.Component;
import net.minecraft.network.chat.contents.TranslatableContents;
import net.minecraft.resources.ResourceLocation;
import net.minecraft.server.MinecraftServer;
import net.minecraft.world.item.ItemStack;
import waypost.common.quest.QuestBook;
import waypost.common.quest.QuestBook.Name;
import waypost.common.quest.QuestBook.RewardType;
import waypost.common.quest.QuestBook.TaskType;
import waypost.common.quest.QuestState;

/**
 * Turns the objects of FTB Quests into the records of the shared code, one quest in a step. Only for
 * the server thread. What it hands out holds nothing of the game.
 */
final class FtbQuestReader {
    /** One reading, spread over several ticks. */
    abstract static class Read<T> {
        final Deque<Runnable> steps = new ArrayDeque<>();
        /**
         * Builds what was read, on any thread. It may only hold what the steps collected, never
         * anything of the game.
         */
        Supplier<T> result;

        final boolean step() {
            Runnable next = steps.pollFirst();
            if (next != null) {
                next.run();
            }
            return steps.isEmpty();
        }

        /** Whether what was read at the start no longer fits what was read at the end. */
        abstract boolean stale();
    }

    // FTB Quests has these only for its own screens. Looked up at once: another version that
    // renamed one is noticed while the server starts.
    private static final Field USE_TITLE = field(RewardTable.class, "useTitle");
    private static final Field RAW_ICON = field(QuestObjectBase.class, "rawIcon");
    private static final Field INVISIBLE = field(Quest.class, "invisibleUntilCompleted");
    private static final Field UNTIL_COMPLETE = field(Quest.class, "hideUntilDepsComplete");
    private static final Field REQUIREMENT = field(Quest.class, "dependencyRequirement");
    // To notice that progress was reset, which FTB Quests announces to nobody.
    private static final Field PROGRESS = field(TeamData.class, "taskProgress");
    private static final Field COMPLETED = field(TeamData.class, "completed");

    private static final int TEXTS_IN_A_STEP = 200;
    private static final Field TABLES = field(TranslationManager.class, "map");
    private static final Field TABLE = field(TranslationTable.class, "map");

    private final MinecraftServer server;
    /** Kinds of tasks and rewards whose name the server cannot ask for. */
    private final Set<Class<?>> clientOnly = new HashSet<>();

    FtbQuestReader(MinecraftServer server) {
        this.server = server;
    }

    private static Field field(Class<?> type, String name) {
        try {
            Field field = type.getDeclaredField(name);
            field.setAccessible(true);
            return field;
        } catch (ReflectiveOperationException e) {
            throw new IllegalStateException("This version of FTB Quests has no " + name, e);
        }
    }

    private static Object get(Field field, Object from) {
        try {
            return field.get(from);
        } catch (IllegalAccessException e) {
            throw new IllegalAccessError(e.getMessage());
        }
    }

    private static ServerQuestFile file() {
        ServerQuestFile file = ServerQuestFile.INSTANCE;
        if (file == null || !file.isValid() || file.isLoading()) {
            throw new QuestEvents.NotNow("The quests are not loaded");
        }
        return file;
    }

    // The book

    Read<QuestBook> book(String language) {
        ServerQuestFile file = file();
        String locale = locale(language);
        List<QuestBook.Group> groups = new ArrayList<>();
        List<Supplier<QuestBook.Chapter>> chapters = new ArrayList<>();
        int[] layout = {1, 1};
        Read<QuestBook> read = new Read<>() {
            @Override
            boolean stale() {
                return file != ServerQuestFile.INSTANCE || layout[0] != layout[1];
            }
        };
        layoutSteps(read.steps, file, layout, 0);
        read.steps.add(() -> {
            // The chapters without a group come first, wherever the game keeps that group.
            List<Chapter> ordered = new ArrayList<>(file.getDefaultChapterGroup().getChapters());
            for (ChapterGroup group : file.getChapterGroups()) {
                if (group != file.getDefaultChapterGroup()) {
                    groups.add(new QuestBook.Group(group.getCodeString(), title(group, locale)));
                    ordered.addAll(group.getChapters());
                }
            }
            // In front of what is queued already, the last one first, so that the order stays.
            // Their quests are only queued when it is their turn, to keep this step small.
            for (int i = ordered.size() - 1; i >= 0; i--) {
                Chapter chapter = ordered.get(i);
                read.steps.addFirst(() -> chapterSteps(read.steps, chapter, locale, chapters));
            }
        });
        // Looks up what there is only then, to see chapters that were moved in the meantime.
        read.steps.add(() -> {
            // Nothing else is queued any more, so this can go behind.
            layoutSteps(read.steps, file, layout, 1);
            read.steps.add(() -> read.result = () -> new QuestBook(groups,
                    chapters.stream().map(Supplier::get).toList()));
        });
        return read;
    }

    private void chapterSteps(Deque<Runnable> steps, Chapter chapter, String locale,
            List<Supplier<QuestBook.Chapter>> into) {
        List<QuestBook.Quest> quests = new ArrayList<>();
        steps.addFirst(() -> {
            List<QuestBook.Link> links = new ArrayList<>();
            for (QuestLink link : chapter.getQuestLinks()) {
                link.getQuest().ifPresent(quest -> links.add(new QuestBook.Link(
                        link.getCodeString(), quest.getCodeString(), link.getX(), link.getY(),
                        QuestEvents.shape(link.getShape()), size(link.getWidth()))));
            }
            String id = chapter.getCodeString();
            Name title = title(chapter, locale);
            String group = chapter.hasGroup() ? chapter.getGroup().getCodeString() : null;
            into.add(() -> new QuestBook.Chapter(id, title, group, quests, links));
        });
        List<Quest> list = List.copyOf(chapter.getQuests());
        for (int i = list.size() - 1; i >= 0; i--) {
            Quest quest = list.get(i);
            steps.addFirst(() -> quests.add(quest(quest, locale)));
        }
    }

    private static double size(double size) {
        return size > 0 ? size : 1;
    }

    /** Its own title, or what its first task is about. Null if neither has a name. */
    private Name name(Quest quest, String locale) {
        Name title = custom(quest, locale);
        List<Task> tasks = quest.getTasksAsList();
        return title != null || tasks.isEmpty() ? title : taskName(tasks.get(0), locale);
    }

    /** @param language {@code zh-Hant} or {@code en} */
    Name questTitle(Quest quest, String language) {
        return name(quest, locale(language));
    }

    private static String locale(String language) {
        return "zh-Hant".equals(language) ? "zh_tw" : "en_us";
    }

    private QuestBook.Quest quest(Quest quest, String locale) {
        List<Task> tasks = quest.getTasksAsList();
        Name title = name(quest, locale);
        ItemStack icon = rawIcon(quest);
        if (icon.isEmpty() && !tasks.isEmpty()) {
            icon = icon(tasks.get(0));
        }

        Set<String> needs = new LinkedHashSet<>();
        Set<String> lines = new LinkedHashSet<>();
        boolean linesHidden = quest.shouldHideDependencyLines();
        quest.streamDependencies().forEach(before -> {
            Quest other = before instanceof Quest q ? q
                    : before instanceof Task task ? task.getQuest() : null;
            if (other != null) {
                needs.add(other.getCodeString());
                if (!linesHidden && !other.shouldHideDependentLines()) {
                    lines.add(other.getCodeString());
                }
            }
        });
        int enough = quest.getMinRequiredDependencies();
        if (enough <= 0 && ((DependencyRequirement) get(REQUIREMENT, quest)).needOnlyOne()) {
            enough = 1;
        }
        if (enough >= needs.size() || enough < 0) {
            enough = 0;
        }

        List<QuestBook.Task> readTasks = new ArrayList<>(tasks.size());
        for (Task task : tasks) {
            TaskType type = QuestEvents.taskType(task.getType().getTypeId().toString());
            Name name = taskName(task, locale);
            if (name == null) {
                name = type == TaskType.OTHER ? described(task) : Name.NONE;
            }
            readTasks.add(new QuestBook.Task(type, name, id(icon(task)), task.getMaxProgress()));
        }
        List<QuestBook.Reward> rewards = new ArrayList<>();
        for (Reward reward : quest.getRewards()) {
            // The game shows these to nobody but who edits the quests.
            if (reward.getAutoClaimType() != RewardAutoClaim.INVISIBLE) {
                rewards.add(reward(reward, locale));
            }
        }

        List<String> description = new ArrayList<>();
        translation(quest, locale, TranslationKey.QUEST_SUBTITLE)
                .filter(text -> !text.isBlank())
                .ifPresent(description::add);
        quest.getQuestFile().getTranslationManager()
                .getStringListTranslation(quest, locale, TranslationKey.QUEST_DESC)
                .ifPresent(description::addAll);

        return new QuestBook.Quest(quest.getCodeString(), title != null ? title : Name.NONE,
                quest.getX(), quest.getY(), QuestEvents.shape(quest.getShape()),
                size(quest.getSize()), List.copyOf(needs), enough, List.copyOf(lines), id(icon),
                quest.canBeRepeated(), quest.isOptional(), readTasks, rewards, description);
    }

    private QuestBook.Reward reward(Reward reward, String locale) {
        RewardType type = QuestEvents.rewardType(reward.getType().getTypeId().toString());
        Name name = custom(reward, locale);
        ItemStack icon = rawIcon(reward);
        long count = 0;
        if (reward instanceof ItemReward item) {
            if (icon.isEmpty()) {
                icon = item.getItem();
            }
            if (name == null) {
                name = itemName(item.getItem());
            }
            count = item.getCount();
        } else if (type == RewardType.XP || type == RewardType.LEVELS) {
            CompoundTag data = new CompoundTag();
            reward.writeData(data, server.registryAccess());
            count = data.getInt(type == RewardType.XP ? "xp" : "xp_levels");
        } else if (reward instanceof RandomReward random && random.getTable() != null) {
            RewardTable table = random.getTable();
            if (icon.isEmpty()) {
                icon = rawIcon(table);
            }
            // getTitleOrElse would ask for the title, which only the client has.
            if (name == null && (boolean) get(USE_TITLE, table)) {
                name = custom(table, locale);
            }
        }
        if (name == null) {
            name = type == RewardType.OTHER ? described(reward) : Name.NONE;
        }
        return new QuestBook.Reward(type, name, id(icon), count);
    }

    // Names and items

    private static java.util.Optional<String> translation(QuestObjectBase object, String locale,
            TranslationKey key) {
        return object.getQuestFile().getTranslationManager()
                .getStringTranslation(object, locale, key);
    }

    /** The title somebody gave it, or null. */
    private Name custom(QuestObjectBase object, String locale) {
        String raw = translation(object, locale, TranslationKey.TITLE).orElse("");
        String trimmed = raw.trim();
        if (trimmed.isEmpty()) {
            return null;
        }
        boolean braces = trimmed.startsWith("{") && trimmed.endsWith("}");
        if (braces && trimmed.indexOf('"') < 0) {
            String key = trimmed.substring(1, trimmed.length() - 1);
            return new Name(Component.translatable(key).getString(), key);
        }
        if (braces || trimmed.startsWith("[") && trimmed.endsWith("]")) {
            try {
                Component json = Component.Serializer.fromJson(trimmed, server.registryAccess());
                if (json != null) {
                    return of(json);
                }
            } catch (RuntimeException e) {
                // Not JSON after all, so it is shown as written.
            }
        }
        return new Name(raw, null);
    }

    private Name title(QuestObjectBase object, String locale) {
        Name name = custom(object, locale);
        return name != null ? name : Name.NONE;
    }

    private static Name of(Component component) {
        String key = component.getContents() instanceof TranslatableContents translatable
                && translatable.getArgs().length == 0 && component.getSiblings().isEmpty()
                        ? translatable.getKey() : null;
        return new Name(component.getString(), key);
    }

    private static Name itemName(ItemStack stack) {
        if (stack.isEmpty()) {
            return null;
        }
        Name name = of(stack.getHoverName());
        return stack.has(DataComponents.CUSTOM_NAME) ? new Name(name.text(), null) : name;
    }

    /** What a task is about: its title, item, mob or advancement. Null for other kinds. */
    Name taskName(Task task, String locale) {
        Name custom = custom(task, locale);
        if (custom != null) {
            return custom;
        }
        if (task instanceof ItemTask item) {
            return itemName(shown(item));
        }
        if (task instanceof KillTask) {
            CompoundTag data = new CompoundTag();
            task.writeData(data, server.registryAccess());
            if (data.contains("entityTypeTag")) {
                String key = QuestEvents.tagKey(data.getString("entityTypeTag"));
                return key != null && Language.getInstance().has(key)
                        ? of(Component.translatable(key)) : Name.NONE;
            }
            ResourceLocation entity = ResourceLocation.tryParse(data.getString("entity"));
            return entity == null ? null
                    : of(Component.translatable("entity." + entity.toLanguageKey()));
        }
        if (task instanceof AdvancementTask) {
            CompoundTag data = new CompoundTag();
            task.writeData(data, server.registryAccess());
            ResourceLocation id = ResourceLocation.tryParse(data.getString("advancement"));
            var advancement = id == null ? null : server.getAdvancements().get(id);
            return advancement == null ? null : advancement.value().display()
                    .map(display -> of(display.getTitle())).orElse(null);
        }
        return null;
    }

    /** What the game calls a task or reward of a kind that the apps do not know. */
    private Name described(QuestObjectBase object) {
        if (!clientOnly.contains(object.getClass())) {
            try {
                return of(object.getAltTitle());
            } catch (LinkageError e) {
                // Most kinds have this only on the client, and throwing for each is slow.
                clientOnly.add(object.getClass());
            } catch (RuntimeException e) {
                // Only this one, so the next of its kind is still asked.
                Safe.LOG.debug("No name of {}", object.getCodeString(), e);
            }
        }
        // The name of the kind then.
        ResourceLocation type = object instanceof Task task ? task.getType().getTypeId()
                : ((Reward) object).getType().getTypeId();
        return of(Component.translatable("ftbquests."
                + (object instanceof Task ? "task." : "reward.") + type.toLanguageKey()));
    }

    /** The first item the game would show for the task, also when it takes a tag or a filter. */
    private static ItemStack shown(ItemTask task) {
        for (ItemStack stack : task.getValidDisplayItems()) {
            if (!stack.isEmpty()) {
                return stack;
            }
        }
        return task.getItemStack();
    }

    private static ItemStack rawIcon(QuestObjectBase object) {
        return (ItemStack) get(RAW_ICON, object);
    }

    private static ItemStack icon(Task task) {
        ItemStack raw = rawIcon(task);
        return raw.isEmpty() && task instanceof ItemTask item ? shown(item) : raw;
    }

    private static String id(ItemStack stack) {
        if (stack.isEmpty()) {
            return null;
        }
        String id = BuiltInRegistries.ITEM.getKey(stack.getItem()).toString();
        // A picture from a file, which only the client has.
        return id.equals("ftbquests:custom_icon") ? null : id;
    }

    // Where everything is and what it says. Moving things and changing a description in the editor
    // announce nothing, so both are compared. The book only checks the places while it is read:
    // the texts are compared afterwards anyway.

    Read<Integer> layout() {
        int[] layout = {1};
        ServerQuestFile file = file();
        Read<Integer> read = new Read<>() {
            @Override
            boolean stale() {
                return file != ServerQuestFile.INSTANCE;
            }
        };
        layoutSteps(read.steps, file, layout, 0);
        read.steps.add(() -> {
            // In front, so that the result is still made last.
            read.steps.addFirst(() -> {
                Integer hash = layout[0];
                read.result = () -> hash;
            });
            Map<?, ?> tables = (Map<?, ?>) get(TABLES, file.getTranslationManager());
            tables.forEach((locale, table) -> textSteps(read.steps,
                    locale.hashCode(), ((Map<?, ?>) get(TABLE, table)).entrySet().iterator(),
                    layout));
        });
        return read;
    }

    /**
     * Adds up all texts of one language, some in a step. In any order, so the sum does not depend
     * on how the game keeps them.
     */
    private static void textSteps(Deque<Runnable> steps, int locale,
            Iterator<? extends Map.Entry<?, ?>> texts, int[] into) {
        steps.addFirst(() -> {
            try {
                for (int i = 0; i < TEXTS_IN_A_STEP && texts.hasNext(); i++) {
                    into[0] = QuestEvents.addText(into[0], locale, texts.next());
                }
            } catch (ConcurrentModificationException e) {
                // A text was added or removed meanwhile. The sum differs, which is right.
                return;
            }
            if (texts.hasNext()) {
                textSteps(steps, locale, texts, into);
            }
        });
    }

    private static void layoutSteps(Deque<Runnable> steps, ServerQuestFile file, int[] into,
            int at) {
        for (ChapterGroup group : file.getChapterGroups()) {
            steps.add(() -> into[at] = 31 * into[at] + Long.hashCode(group.id));
            for (Chapter chapter : group.getChapters()) {
                steps.add(() -> {
                    int hash = 31 * into[at] + Long.hashCode(chapter.id);
                    for (Quest quest : chapter.getQuests()) {
                        hash = 31 * hash + Objects.hash(quest.id, quest.getX(), quest.getY());
                        for (Task task : quest.getTasksAsList()) {
                            hash = 31 * hash + Long.hashCode(task.id);
                        }
                        for (Reward reward : quest.getRewards()) {
                            hash = 31 * hash + Long.hashCode(reward.id);
                        }
                    }
                    for (QuestLink link : chapter.getQuestLinks()) {
                        hash = 31 * hash + Objects.hash(link.id, link.getX(), link.getY());
                    }
                    into[at] = hash;
                });
            }
        }
    }

    // What one player sees

    private static UUID teamOf(UUID player) {
        return FTBTeamsAPI.api().getManager().getTeamForPlayerID(player)
                .map(Team::getTeamId).orElse(player);
    }

    /** @param changes counts what the team of the player finished */
    Read<QuestState> state(UUID player, java.util.function.ToLongFunction<UUID> changes) {
        ServerQuestFile file = file();
        UUID team = teamOf(player);
        TeamData saved = file.getNullableTeamData(team);
        // One that is not in the file, so that looking creates nothing.
        TeamData data = saved != null ? saved : new TeamData(team, file);
        long before = changes.applyAsLong(team);
        int had = entries(data);
        Set<String> chapters = new HashSet<>();
        // Big enough for a large pack, so that no step has to make it grow.
        Map<String, QuestState.Entry> quests = new HashMap<>(1 << 14);
        Read<QuestState> read = new Read<>() {
            @Override
            boolean stale() {
                return file != ServerQuestFile.INSTANCE || !teamOf(player).equals(team)
                        || file.getNullableTeamData(team) != saved
                        || changes.applyAsLong(team) != before || entries(data) < had;
            }
        };
        for (Chapter chapter : file.getAllChapters()) {
            read.steps.add(() -> {
                // As the list of chapters of the game, which leaves out those with nothing in it.
                if (!chapter.hasAnyVisibleChildren() || !chapter.isVisible(data)) {
                    return;
                }
                chapters.add(chapter.getCodeString());
                List<Quest> list = List.copyOf(chapter.getQuests());
                for (int i = list.size() - 1; i >= 0; i--) {
                    Quest quest = list.get(i);
                    read.steps.addFirst(() -> {
                        if (quest.isVisible(data)) {
                            quests.put(quest.getCodeString(), entry(quest, data, player));
                        }
                    });
                }
            });
        }
        // The last step so far; the quests are put in front of it.
        read.steps.add(() -> read.result = () -> new QuestState(chapters, quests));
        return read;
    }

    private static QuestState.Entry entry(Quest quest, TeamData data, UUID player) {
        boolean done = data.isCompleted(quest);
        // Not canStartTasks: a pack that lets players skip ahead would have nothing locked.
        boolean ready = data.areDependenciesComplete(quest)
                && !data.isExcludedByOtherQuestline(quest)
                && data.getMilliSecondsUntilRepeatable(quest) == 0;
        List<Long> tasks = new ArrayList<>();
        List<Task> all = quest.getTasksAsList();
        int seen = QuestEvents.seen(all, quest.getRequireSequentialTasks(), data::isCompleted);
        for (Task task : all.subList(0, seen)) {
            tasks.add(data.getProgress(task));
        }
        boolean unclaimed = done && data.hasUnclaimedRewards(player, quest)
                && quest.getRewards().stream().anyMatch(reward ->
                        reward.getAutoClaimType() != RewardAutoClaim.INVISIBLE
                                && !data.isRewardBlocked(reward)
                                && !data.isRewardClaimed(player, reward));
        // As the screens of the game decide: one does not open the quest, the other hides its text.
        QuestState.Hidden hidden = QuestState.Hidden.NOTHING;
        if (quest.hideDetailsUntilStartable() && !data.canStartTasks(quest)) {
            hidden = QuestState.Hidden.ALL;
        } else if (!done && quest.getHideTextUntilComplete()
                .get(quest.getChapter().isHideTextUntilComplete())) {
            hidden = QuestState.Hidden.TEXT;
        }
        return new QuestState.Entry(done, ready,
                Math.max(0, Math.min(100, data.getRelativeProgress(quest))), tasks, unclaimed,
                hidden);
    }

    private static int entries(TeamData data) {
        return ((Map<?, ?>) get(PROGRESS, data)).size() + ((Map<?, ?>) get(COMPLETED, data)).size();
    }

    // What may be told to everybody

    /** Whether the game can keep the quest from somebody. */
    static boolean hideable(Quest quest) {
        return QuestEvents.<QuestObject>hideable(quest, object -> {
            if (object instanceof Chapter chapter) {
                return chapter.isAlwaysInvisible();
            }
            return object instanceof Quest q && (q.getChapter().isAlwaysInvisible()
                    || (boolean) get(INVISIBLE, q)
                    || q.getQuestFile().isHideExcludedQuests() && q.isExclusiveQuest());
        }, object -> object instanceof Quest q && ((dev.ftb.mods.ftblibrary.config.Tristate)
                get(UNTIL_COMPLETE, q)).get(q.getChapter().hideQuestUntilDepsComplete()),
                object -> {
                    if (object instanceof Quest q) {
                        return q.streamDependencies().toList();
                    }
                    if (object instanceof Chapter chapter) {
                        return List.<QuestObject>copyOf(chapter.getQuests());
                    }
                    return object instanceof Task task
                            ? List.<QuestObject>of(task.getQuest()) : List.<QuestObject>of();
                });
    }
}
