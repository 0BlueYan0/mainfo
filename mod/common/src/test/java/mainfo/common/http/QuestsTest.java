package mainfo.common.http;

import static mainfo.common.http.FakeQuests.CHAPTER;
import static mainfo.common.http.FakeQuests.FIRST;
import static mainfo.common.http.FakeQuests.LOCKED;
import static mainfo.common.http.FakeQuests.NEXT;
import static mainfo.common.http.FakeQuests.SECRET_CHAPTER;
import static mainfo.common.http.Support.ALEX;
import static mainfo.common.http.Support.SAM;
import static mainfo.common.http.Support.auth;
import static mainfo.common.http.Support.await;
import static mainfo.common.http.Support.request;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.stream.Collectors;
import mainfo.common.PlayerRef;
import mainfo.common.http.Support.Fixture;
import mainfo.common.http.Support.Response;
import mainfo.common.quest.GameFiles;
import mainfo.common.quest.QuestBook;
import mainfo.common.quest.QuestState;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

class QuestsTest {
    private static final String BOOK = "/api/v1/quests?lang=en";
    private static final String STATE = "/api/v1/quests/state?lang=en";
    private static final String CHAPTER_PATH = "/api/v1/quests/chapter/" + CHAPTER + "?lang=en";
    private static final String ICONS = "/api/v1/quests/icons";

    @TempDir
    Path dir;

    private Path assets;
    private final FakeQuests quests = new FakeQuests();
    private Fixture fixture;

    @BeforeEach
    void start() throws IOException {
        // One flat picture, made here.
        assets = dir.resolve("mod/assets");
        item("gem", new java.awt.Color(0, 0, 0, 0));
        Path chinese = assets.resolve("a/lang/zh_tw.json");
        Files.createDirectories(chinese.getParent());
        Files.writeString(chinese,
                "{\"t.locked\":\"\u4e0a\u9396\",\"t.locked.task\":\"\u689d\u4ef6\"}");
        fixture = new Fixture(dir.resolve("data"), quests,
                files());
    }

    private GameFiles files() {
        return new GameFiles("1.21.1", dir, List.of(assets));
    }

    /** A server with other limits, in place of the usual one. */
    private void restart(MainfoServer.Tuning tuning) throws IOException {
        fixture.close();
        fixture = new Fixture(dir.resolve("limits"), quests, files(), tuning);
    }

    /** A flat item of the mods with a picture of one color. */
    private void item(String name, java.awt.Color color) throws IOException {
        Path model = assets.resolve("a/models/item/" + name + ".json");
        Files.createDirectories(model.getParent());
        Files.writeString(model,
                "{\"parent\":\"item/generated\",\"textures\":{\"layer0\":\"a:item/" + name
                        + "\"}}");
        Path texture = assets.resolve("a/textures/item/" + name + ".png");
        Files.createDirectories(texture.getParent());
        java.awt.image.BufferedImage image = new java.awt.image.BufferedImage(
                16, 16, java.awt.image.BufferedImage.TYPE_INT_ARGB);
        for (int x = 0; x < 16; x++) {
            for (int y = 0; y < 16; y++) {
                image.setRGB(x, y, color.getRGB());
            }
        }
        javax.imageio.ImageIO.write(image, "png", texture.toFile());
    }

    @AfterEach
    void stop() throws IOException {
        fixture.close();
    }

    private static Response ok(Response response) {
        assertEquals(200, response.status(), response.body());
        return response;
    }

    private static void assertError(int status, String code, Response response) {
        assertEquals(status, response.status(), response.body());
        assertEquals("{\"error\":\"" + code + "\"}", response.body());
    }

    private static List<String> strings(JsonObject json, String name) {
        List<String> values = new ArrayList<>();
        if (json.has(name)) {
            json.getAsJsonArray(name).forEach(value -> values.add(value.getAsString()));
        }
        return values;
    }

    private static JsonObject find(JsonArray array, String id) {
        for (JsonElement element : array) {
            if (element.getAsJsonObject().get("id").getAsString().equals(id)) {
                return element.getAsJsonObject();
            }
        }
        return null;
    }

    private static JsonObject chapter(JsonObject book, String id) {
        return find(book.getAsJsonArray("chapters"), id);
    }

    private JsonObject bookQuest(String token, String id) throws IOException {
        return find(chapter(ok(fixture.get(BOOK, token)).json(), CHAPTER)
                .getAsJsonArray("quests"), id);
    }

    /** Waits until the pictures are found, which changes the answers once. */
    private void settle(String token) throws Exception {
        ok(fixture.get(STATE, token));
        await(() -> {
            try {
                return bookQuest(token, FIRST).has("icon");
            } catch (IOException e) {
                return false;
            }
        });
    }

    @Test
    void everyAddressNeedsATokenOfAPlayerWhoMayPlay() throws Exception {
        String token = fixture.pair(ALEX);
        String revoked = fixture.pair(SAM);
        assertEquals(204, fixture.call("DELETE", "/api/v1/device", revoked, null).status());
        for (String path : List.of(BOOK, STATE, CHAPTER_PATH)) {
            assertError(401, "unauthorized", fixture.get(path, null));
            assertError(401, "unauthorized", fixture.get(path, revoked));
        }
        assertError(401, "unauthorized", fixture.post(ICONS, null, "{\"icons\":[]}"));
        assertError(401, "unauthorized", fixture.post(ICONS, revoked, "{\"icons\":[]}"));
        ok(fixture.get(STATE, token));
        fixture.game.banned.add(ALEX.uuid());
        for (String path : List.of(BOOK, STATE, CHAPTER_PATH)) {
            assertError(403, "not_allowed", fixture.get(path, token));
        }
        assertError(403, "not_allowed", fixture.post(ICONS, token, "{\"icons\":[]}"));
        assertEquals(1, quests.states.get(), "nothing is read for those who may not ask");
    }

    @Test
    void theBookHasWhatThePlayerSees() throws Exception {
        String token = fixture.pair(ALEX);
        JsonObject book = ok(fixture.get(BOOK, token)).json();
        assertEquals(1, book.getAsJsonArray("groups").size());
        assertEquals(1, book.getAsJsonArray("chapters").size());
        JsonObject chapter = chapter(book, CHAPTER);
        assertEquals("Chapter", chapter.get("title").getAsString());
        assertEquals(3, chapter.getAsJsonArray("quests").size());
        JsonObject first = find(chapter.getAsJsonArray("quests"), FIRST);
        assertEquals("First", first.get("title").getAsString());
        assertEquals(List.of(), strings(first, "needs"));
        JsonObject next = find(chapter.getAsJsonArray("quests"), NEXT);
        assertEquals(List.of(FIRST), strings(next, "needs"));
        assertFalse(next.has("lines"));
        assertFalse(next.has("enough"));
        assertEquals("-2", next.get("y").toString());
        assertEquals("1.5", next.get("x").toString());
        assertEquals(1, chapter.getAsJsonArray("links").size());
        assertEquals("circle", chapter.getAsJsonArray("links").get(0)
                .getAsJsonObject().get("shape").getAsString());
    }

    @Test
    void nothingHiddenIsInAnyAnswer() throws Exception {
        String token = fixture.pair(ALEX);
        List<Response> answers = new ArrayList<>();
        for (String path : List.of(BOOK, STATE, CHAPTER_PATH,
                "/api/v1/quests?lang=zh-Hant")) {
            answers.add(ok(fixture.get(path, token)));
        }
        answers.add(ok(fixture.post(ICONS, token,
                "{\"icons\":[\"00000000000000000000000000000000\"]}")));
        answers.add(fixture.get("/api/v1/quests/chapter/" + SECRET_CHAPTER + "?lang=en", token));
        assertError(404, "no_chapter", answers.get(answers.size() - 1));
        for (Response answer : answers) {
            for (String secret : FakeQuests.SECRETS) {
                assertFalse(answer.body().contains(secret), secret + " in " + answer.body());
            }
        }
    }

    /** The source may say that a quest is in a chapter it does not list, or know more quests. */
    @Test
    void aStateThatDoesNotFitTheBookShowsNoMore() throws Exception {
        quests.teams.put(ALEX.uuid(), new QuestState(java.util.Set.of(CHAPTER, "00000000000000CC"),
                Map.of(FIRST, FakeQuests.entry(false, false, 0, List.of(5L, 5L, 5L), false),
                        NEXT, FakeQuests.entry(false, false, 7, List.of(0L), false),
                        FakeQuests.IN_SECRET_CHAPTER,
                        FakeQuests.entry(true, true, 100, List.of(1L), true),
                        "00000000000000EE", FakeQuests.entry(true, true, 100, List.of(), true))));
        String token = fixture.pair(ALEX);
        JsonObject state = ok(fixture.get(STATE, token)).json();
        assertEquals(List.of(), strings(state, "done"));
        JsonArray half = state.getAsJsonArray("half");
        assertEquals(1, find(half, FIRST).getAsJsonArray("tasks").size());
        // The second task is not shown yet.
        assertEquals(1, find(half, NEXT).getAsJsonArray("tasks").size());
        assertEquals(2, half.size());
        for (String secret : FakeQuests.SECRETS) {
            assertFalse(ok(fixture.get(BOOK, token)).body().contains(secret), secret);
        }
    }

    @Test
    void theStateSaysHowFarTheTeamIs() throws Exception {
        String alex = fixture.pair(ALEX);
        JsonObject state = ok(fixture.get(STATE, alex)).json();
        assertEquals(List.of(FIRST), strings(state, "done"));
        assertEquals(List.of(FIRST), strings(state, "unclaimed"));
        assertEquals(List.of(), strings(state, "open"));
        assertEquals(32, state.get("book").getAsString().length());
        JsonArray half = state.getAsJsonArray("half");
        assertEquals("{\"id\":\"" + NEXT + "\",\"percent\":34,\"tasks\":[3,0]}",
                find(half, NEXT).toString());
        // The game says 0 while something before it is missing. 1 of 10 is 10.
        assertEquals("{\"id\":\"" + LOCKED + "\",\"percent\":10,\"tasks\":[1],\"locked\":true}",
                find(half, LOCKED).toString());

        JsonObject other = ok(fixture.get(STATE, fixture.pair(SAM))).json();
        assertEquals(List.of(), strings(other, "done"));
        assertEquals(List.of(FIRST), strings(other, "open"));
        assertEquals(0, other.getAsJsonArray("half").size());
    }

    @Test
    void theChapterSaysWhatTheQuestsSay() throws Exception {
        String token = fixture.pair(ALEX);
        JsonObject chapter = ok(fixture.get(CHAPTER_PATH, token)).json();
        assertEquals(CHAPTER, chapter.get("id").getAsString());
        assertEquals(3, chapter.getAsJsonArray("quests").size());
        assertEquals("{\"id\":\"" + FIRST + "\",\"tasks\":[{\"type\":\"item\",\"title\":\"Task 0\","
                        + "\"max\":10}],\"rewards\":[{\"type\":\"xp\",\"count\":50}],\"text\":"
                        + "[{\"runs\":[{\"t\":\"Hello\",\"c\":\"gold\"}]}]}",
                find(chapter.getAsJsonArray("quests"), FIRST).toString()
                        .replaceAll(",\"icon\":\"[0-9a-f]{32}\"", ""));
    }

    @Test
    void whatTheGameKeepsBackIsNotSent() throws Exception {
        quests.teams.put(ALEX.uuid(), FakeQuests.state(Map.of(
                FIRST, new QuestState.Entry(false, false, 5, List.of(1L), false,
                        QuestState.Hidden.ALL),
                NEXT, new QuestState.Entry(false, true, 0, List.of(0L, 0L), false,
                        QuestState.Hidden.TEXT),
                LOCKED, new QuestState.Entry(false, true, 50, List.of(5L), false,
                        QuestState.Hidden.ALL))));
        String token = fixture.pair(ALEX);
        JsonArray chapter = ok(fixture.get(CHAPTER_PATH, token)).json().getAsJsonArray("quests");
        assertEquals("{\"id\":\"" + FIRST + "\",\"hidden\":\"all\"}",
                find(chapter, FIRST).toString());
        assertEquals("text", find(chapter, NEXT).get("hidden").getAsString());
        assertFalse(find(chapter, NEXT).has("text"));
        assertTrue(find(chapter, NEXT).has("tasks"));
        assertFalse(bookQuest(token, FIRST).has("icon"));
        JsonObject state = ok(fixture.get(STATE, token)).json();
        assertEquals(0, state.getAsJsonArray("half").size());
        // Nothing of the progress, but it can be started. FIRST is missing something.
        assertEquals(List.of(NEXT, LOCKED), strings(state, "open"));
    }

    @Test
    void namesAreChineseFromTheModsOrAsTheGameSaysThem() throws Exception {
        String token = fixture.pair(ALEX);
        for (String[] expected : new String[][] {{"zh-Hant", "\u4e0a\u9396", "\u689d\u4ef6"},
            {"en", "Locked", "Task 0"}}) {
            String lang = "?lang=" + expected[0];
            JsonObject book = ok(fixture.get("/api/v1/quests" + lang, token)).json();
            JsonArray quests = chapter(book, CHAPTER).getAsJsonArray("quests");
            assertEquals(expected[1], find(quests, LOCKED).get("title").getAsString());
            assertEquals("Next", find(quests, NEXT).get("title").getAsString());
            JsonObject content = ok(fixture.get(
                    "/api/v1/quests/chapter/" + CHAPTER + lang, token)).json();
            assertEquals(expected[2], find(content.getAsJsonArray("quests"), LOCKED)
                    .getAsJsonArray("tasks").get(0).getAsJsonObject().get("title").getAsString());
        }
    }

    /** Both would tell that there are secret quests before this one. */
    @Test
    void howManyNeedsItTakesAndItsLinesNeverCountSecretOnes() throws Exception {
        String fewer = "0000000000000011";
        String some = "0000000000000012";
        quests.extra = List.of(
                needing(fewer, List.of(FIRST, NEXT, FakeQuests.SECRET), 2,
                        List.of(FIRST, FakeQuests.SECRET)),
                needing(some, List.of(FIRST, NEXT, LOCKED), 2, List.of()));
        Map<String, QuestState.Entry> entries =
                new LinkedHashMap<>(quests.teams.get(ALEX.uuid()).quests());
        entries.put(fewer, FakeQuests.entry(false, false, 0, List.of(), false));
        entries.put(some, FakeQuests.entry(false, false, 0, List.of(), false));
        quests.teams.put(ALEX.uuid(), FakeQuests.state(entries));
        String token = fixture.pair(ALEX);

        // Two of the three, of which only two can be seen: all of those.
        JsonObject first = bookQuest(token, fewer);
        assertEquals(List.of(FIRST, NEXT), strings(first, "needs"));
        assertFalse(first.has("enough"));
        assertTrue(first.has("lines"));
        assertEquals(List.of(FIRST), strings(first, "lines"));

        JsonObject second = bookQuest(token, some);
        assertEquals(2, second.get("enough").getAsInt());
        assertTrue(second.has("lines"));
        assertEquals(List.of(), strings(second, "lines"));
    }

    private static QuestBook.Quest needing(
            String id, List<String> needs, int enough, List<String> lines) {
        return new QuestBook.Quest(id, QuestBook.Name.NONE, 0, 0, "circle", 1, needs, enough,
                lines, null, false, false, List.of(), List.of(), List.of());
    }

    private static final String STEPS = "00000000000000B1";

    private static QuestBook.Quest steps() {
        List<QuestBook.Task> tasks = new ArrayList<>();
        String[][] written = {{"Stepone", "11", "a:gem"}, {"Steptwo", "2000003", "a:gem"},
            {"Stepthree", "3000017", "a:late"}};
        for (String[] task : written) {
            tasks.add(new QuestBook.Task(QuestBook.TaskType.ITEM,
                    new QuestBook.Name(task[0], null), task[2], Long.parseLong(task[1])));
        }
        return new QuestBook.Quest(STEPS, QuestBook.Name.NONE, 0, 0, "circle", 1, List.of(), 0,
                List.of(), "a:gem", false, false, tasks, List.of(), List.of());
    }

    private void progress(PlayerRef player, int percent, List<Long> tasks) {
        Map<String, QuestState.Entry> entries =
                new LinkedHashMap<>(quests.teams.get(player.uuid()).quests());
        entries.put(STEPS, FakeQuests.entry(false, true, percent, tasks, false));
        quests.teams.put(player.uuid(), FakeQuests.state(entries));
    }

    /** Everything a phone can read about the quests, as it is sent. */
    private String everything(String token) throws IOException {
        StringBuilder all = new StringBuilder();
        for (String lang : List.of("zh-Hant", "en")) {
            String query = "?lang=" + lang;
            all.append(ok(fixture.get("/api/v1/quests" + query, token)).body());
            all.append(ok(fixture.get("/api/v1/quests/state" + query, token)).body());
            all.append(ok(fixture.get(
                    "/api/v1/quests/chapter/" + CHAPTER + query, token)).body());
        }
        return all.toString();
    }

    /** The titles of the tasks of the quest, and that the progress is told of as many. */
    private List<String> shown(String token, int percent) throws IOException {
        JsonObject content = ok(fixture.get(CHAPTER_PATH, token)).json();
        List<String> titles = new ArrayList<>();
        find(content.getAsJsonArray("quests"), STEPS).getAsJsonArray("tasks")
                .forEach(task -> titles.add(task.getAsJsonObject().get("title").getAsString()));
        JsonObject half = find(ok(fixture.get(STATE, token)).json().getAsJsonArray("half"), STEPS);
        assertEquals(titles.size(), half.getAsJsonArray("tasks").size());
        assertEquals(percent, half.get("percent").getAsInt());
        return titles;
    }

    private String bookTag(String token) throws IOException {
        return ok(fixture.get(STATE, token)).json().get("book").getAsString();
    }

    private String chapterTag(String token) throws IOException {
        return ok(fixture.get(CHAPTER_PATH, token)).headers().get("etag");
    }

    /** The game shows a task only once those before it are done, for each team in its own time. */
    @Test
    void tasksTheGameDoesNotShowYetAreInNoAnswer() throws Exception {
        item("late", java.awt.Color.BLUE);
        quests.extra = List.of(steps());
        progress(ALEX, 10, List.of(3L));
        // The game says 0 while something is missing: half of what is shown is done.
        progress(SAM, 0, List.of(11L, 0L));
        fixture.clock.freeze();
        String alex = fixture.pair(ALEX);
        String sam = fixture.pair(SAM);
        settle(alex);
        settle(sam);

        assertEquals(List.of("Stepone"), shown(alex, 10));
        assertEquals(List.of("Stepone", "Steptwo"), shown(sam, 50));
        String seenByAlex = everything(alex);
        String seenBySam = everything(sam);
        for (String later : List.of("Steptwo", "2000003", "Stepthree", "3000017")) {
            assertFalse(seenByAlex.contains(later), later);
        }
        assertTrue(seenBySam.contains("Steptwo"));
        assertFalse(seenBySam.contains("Stepthree"));
        assertFalse(seenBySam.contains("3000017"));
        assertNotEquals(chapterTag(alex), chapterTag(sam));
        assertNotEquals(bookTag(alex), bookTag(sam));

        String book = bookTag(alex);
        String chapter = chapterTag(alex);
        progress(ALEX, 40, List.of(11L, 5L));
        fixture.clock.advance(Duration.ofSeconds(11));
        assertEquals(List.of("Stepone", "Steptwo"), shown(alex, 40));
        assertNotEquals(book, bookTag(alex));
        assertNotEquals(chapter, chapterTag(alex));

        // The picture of the last task is that of no other, so it must not have been named before.
        progress(SAM, 70, List.of(11L, 2000003L, 0L));
        fixture.clock.advance(Duration.ofSeconds(11));
        assertEquals(List.of("Stepone", "Steptwo", "Stepthree"), shown(sam, 70));
        JsonObject content = ok(fixture.get(CHAPTER_PATH, sam)).json();
        String late = find(content.getAsJsonArray("quests"), STEPS).getAsJsonArray("tasks")
                .get(2).getAsJsonObject().get("icon").getAsString();
        assertFalse(seenByAlex.contains(late));
        assertFalse(seenBySam.contains(late));
    }

    @Test
    void theTenSecondsOfAStateStartWhenItHasBeenRead() throws Exception {
        String token = fixture.pair(ALEX);
        fixture.clock.freeze();
        CompletableFuture<QuestState> slow = new CompletableFuture<>();
        quests.stateAnswer = slow;
        ExecutorService pool = Executors.newSingleThreadExecutor();
        try {
            Future<Response> first = pool.submit(() -> fixture.get(STATE, token));
            await(() -> quests.states.get() == 1);
            fixture.clock.advance(Duration.ofSeconds(30));
            slow.complete(quests.teams.get(ALEX.uuid()));
            ok(first.get());
        } finally {
            pool.shutdownNow();
        }
        quests.stateAnswer = null;
        ok(fixture.get(STATE, token));
        assertEquals(1, quests.states.get());
        fixture.clock.advance(Duration.ofSeconds(11));
        ok(fixture.get(STATE, token));
        assertEquals(2, quests.states.get());
    }

    @Test
    void whenTooManyWaitTheOthersAreToldToComeBackAtOnce() throws Exception {
        List<String> tokens = new ArrayList<>();
        // Room for eight that are waiting for the game and two more.
        restart(Support.questTuning(fixture.clock, 2, Duration.ofMinutes(10)));
        for (int i = 0; i < 5; i++) {
            tokens.add(fixture.pair(ALEX));
        }
        CompletableFuture<QuestBook> never = new CompletableFuture<>();
        quests.bookAnswer = never;
        ExecutorService pool = Executors.newFixedThreadPool(14);
        try {
            List<Future<Response>> answers = new ArrayList<>();
            for (int i = 0; i < 14; i++) {
                String token = tokens.get(i % 5);
                answers.add(pool.submit(() -> fixture.get(BOOK, token)));
            }
            // The book never comes, so only those without a place get an answer.
            await(() -> answers.stream().filter(Future::isDone).count() == 4);
            List<Future<Response>> held = new ArrayList<>();
            for (Future<Response> answer : answers) {
                if (!answer.isDone()) {
                    held.add(answer);
                    continue;
                }
                Response response = answer.get();
                assertEquals(503, response.status());
                assertEquals("2", response.headers().get("retry-after"));
                assertEquals("", response.body());
            }
            assertEquals(10, held.size());
            never.complete(quests.makeBook());
            for (Future<Response> answer : held) {
                ok(answer.get());
            }
            assertEquals(256, MainfoServer.Tuning.DEFAULT.waitingQuests());
        } finally {
            never.complete(quests.makeBook());
            pool.shutdownNow();
        }
    }

    @Test
    void unchangedAnswersHaveNoBody() throws Exception {
        String token = fixture.pair(ALEX);
        settle(token);
        for (String path : List.of(BOOK, STATE, CHAPTER_PATH)) {
            Response first = ok(fixture.get(path, token));
            String etag = first.headers().get("etag");
            assertTrue(etag.matches("\"[0-9a-f]{64}\""), etag);
            assertEquals("Accept-Encoding", first.headers().get("vary"));
            for (String tag : List.of(etag, "W/" + etag)) {
                Map<String, String> headers = new LinkedHashMap<>(auth(token));
                headers.put("If-None-Match", tag);
                Response again = request(fixture.port, "GET", path, headers, null);
                assertEquals(304, again.status());
                assertEquals("", again.body());
                assertEquals(etag, again.headers().get("etag"));
            }
        }
    }

    @Test
    void longAnswersAreCompressedForThoseWhoTakeIt() throws Exception {
        String token = fixture.pair(ALEX);
        settle(token);
        Map<String, String> headers = new LinkedHashMap<>(auth(token));
        headers.put("Accept-Encoding", "br, gzip");
        Response chapter = ok(request(fixture.port, "GET", CHAPTER_PATH, headers, null));
        assertEquals("gzip", chapter.headers().get("content-encoding"));
        assertEquals(ok(fixture.get(CHAPTER_PATH, token)).body(), chapter.body());
        assertTrue(Integer.parseInt(chapter.headers().get("content-length")) < 1000);
        headers.put("Accept-Encoding", "gzip;q=0");
        assertFalse(ok(request(fixture.port, "GET", CHAPTER_PATH, headers, null))
                .headers().containsKey("content-encoding"));
        headers.put("Accept-Encoding", "gzip");
        assertFalse(ok(request(fixture.port, "GET", STATE, headers, null))
                .headers().containsKey("content-encoding"), "short answers stay as they are");
    }

    @Test
    void theLanguageAndTheChapterAreChecked() throws Exception {
        String token = fixture.pair(ALEX);
        for (String path : List.of("/api/v1/quests", "/api/v1/quests?lang=zh_tw",
                "/api/v1/quests/state", "/api/v1/quests/chapter/" + CHAPTER + "?lang=",
                "/api/v1/quests/state?language=en")) {
            assertError(400, "bad_request", fixture.get(path, token));
        }
        for (String id : List.of("00000000000000CC", SECRET_CHAPTER, "nope", "..", "")) {
            assertError(404, "no_chapter",
                    fixture.get("/api/v1/quests/chapter/" + id + "?lang=en", token));
        }
        assertError(405, "method_not_allowed", fixture.post(BOOK, token, "{}"));
        assertError(405, "method_not_allowed", fixture.get(ICONS, token));
    }

    @Test
    void theTagOfTheBookChangesWithWhatWouldBeAnswered() throws Exception {
        String token = fixture.pair(ALEX);
        settle(token);
        fixture.clock.freeze();
        String tag = ok(fixture.get(STATE, token)).json().get("book").getAsString();
        String etag = ok(fixture.get(BOOK, token)).headers().get("etag");
        assertFalse(etag.contains(tag));

        // Progress alone changes nothing about the book.
        Map<String, QuestState.Entry> progressed =
                new LinkedHashMap<>(quests.teams.get(ALEX.uuid()).quests());
        progressed.put(NEXT, FakeQuests.entry(true, true, 100, List.of(10L, 10L), false));
        quests.teams.put(ALEX.uuid(), FakeQuests.state(progressed));
        fixture.clock.advance(Duration.ofSeconds(11));
        assertEquals(tag, ok(fixture.get(STATE, token)).json().get("book").getAsString());

        // Only something hidden.
        progressed.put(NEXT, new QuestState.Entry(true, true, 100, List.of(10L, 10L), false,
                QuestState.Hidden.TEXT));
        quests.teams.put(ALEX.uuid(), FakeQuests.state(progressed));
        fixture.clock.advance(Duration.ofSeconds(11));
        String hidden = ok(fixture.get(STATE, token)).json().get("book").getAsString();
        assertNotEquals(tag, hidden);

        quests.firstTitle = "Renamed";
        quests.revision++;
        assertNotEquals(hidden, ok(fixture.get(STATE, token)).json().get("book").getAsString());
        assertEquals("Renamed", bookQuest(token, FIRST).get("title").getAsString());
    }

    @Test
    void picturesAppearOnceTheyAreFound() throws Exception {
        String token = fixture.pair(ALEX);
        String tag = ok(fixture.get(STATE, token)).json().get("book").getAsString();
        await(() -> {
            try {
                return bookQuest(token, FIRST).has("icon");
            } catch (IOException e) {
                return false;
            }
        });
        String icon = bookQuest(token, FIRST).get("icon").getAsString();
        assertNotEquals(tag, ok(fixture.get(STATE, token)).json().get("book").getAsString(),
                "the pictures were found after the first state");
        JsonObject answer = ok(fixture.post(ICONS, token, "{\"icons\":[\"" + icon + "\",\"" + icon
                + "\",\"00000000000000000000000000000000\",\"../x\",\"\"]}")).json();
        assertEquals(List.of(icon), List.copyOf(answer.getAsJsonObject("icons").keySet()));
        byte[] png = java.util.Base64.getDecoder().decode(
                answer.getAsJsonObject("icons").get(icon).getAsString());
        assertEquals('P', png[1]);
    }

    @Test
    void onlySensibleRequestsForPicturesAreAnswered() throws Exception {
        String token = fixture.pair(ALEX);
        String code = "\"00000000000000000000000000000000\"";
        ok(fixture.post(ICONS, token,
                "{\"icons\":[" + String.join(",", java.util.Collections.nCopies(64, code)) + "]}"));
        for (String body : List.of(
                "{\"icons\":[" + String.join(",", java.util.Collections.nCopies(65, code)) + "]}",
                "{}", "{\"icons\":\"x\"}", "{\"icons\":[5]}", "{\"icons\":[null]}", "[]", "")) {
            assertError(400, "bad_request", fixture.post(ICONS, token, body));
        }
    }

    @Test
    void aServerWithoutQuestsSaysSo() throws Exception {
        try (Fixture without = new Fixture(dir.resolve("without"))) {
            String token = without.pair(ALEX);
            for (String path : List.of(BOOK, STATE, CHAPTER_PATH)) {
                assertError(404, "no_quests", without.get(path, token));
            }
            assertError(404, "no_quests", without.post(ICONS, token, "{\"icons\":[]}"));
        }
    }

    @Test
    void aFailureIsNotRememberedForever() throws Exception {
        String token = fixture.pair(ALEX);
        quests.bookAnswer = CompletableFuture.failedFuture(new IllegalArgumentException("x"));
        assertError(404, "no_quests", fixture.get(BOOK, token));
        quests.bookAnswer = null;
        ok(fixture.get(BOOK, token));
    }

    @Test
    void aPassingFailureAsksToComeBack() throws Exception {
        String token = fixture.pair(ALEX);
        quests.stateAnswer = CompletableFuture.supplyAsync(() -> {
            throw new IllegalStateException("loading");
        });
        Response response = fixture.get(BOOK, token);
        assertEquals(503, response.status());
        assertEquals("2", response.headers().get("retry-after"));
        assertEquals("", response.body());
        quests.stateAnswer = null;
        ok(fixture.get(BOOK, token));
    }

    @Test
    void aSlowGameAnswers503AndTheReadIsNotStartedAgain() throws Exception {
        restart(Support.questTuning(fixture.clock, 256, Duration.ofMillis(100)));
        String token = fixture.pair(ALEX);
        CompletableFuture<QuestBook> slow = new CompletableFuture<>();
        quests.bookAnswer = slow;
        assertEquals(503, fixture.get(BOOK, token).status());
        slow.complete(quests.makeBook());
        // The names of items may still be on their way, which is not the game's fault.
        await(() -> {
            try {
                return fixture.get(BOOK, token).status() == 200;
            } catch (IOException e) {
                return false;
            }
        });
        assertEquals(1, quests.books.get());
        // A phone gives up soon after that.
        assertEquals(Duration.ofSeconds(3), MainfoServer.Tuning.DEFAULT.questPatience());
    }

    @Test
    void aBookReadWhileItChangedIsReadAgain() throws Exception {
        String token = fixture.pair(ALEX);
        CompletableFuture<QuestBook> slow = new CompletableFuture<>();
        quests.bookAnswer = slow;
        ExecutorService pool = Executors.newSingleThreadExecutor();
        try {
            Future<Response> first = pool.submit(() -> fixture.get(BOOK, token));
            await(() -> quests.books.get() == 1);
            quests.revision++;
            slow.complete(quests.makeBook());
            ok(first.get());
        } finally {
            pool.shutdownNow();
        }
        quests.bookAnswer = null;
        ok(fixture.get(BOOK, token));
        assertEquals(2, quests.books.get());
    }

    @Test
    void theStateIsReadOnceInTenSeconds() throws Exception {
        String token = fixture.pair(ALEX);
        fixture.clock.freeze();
        ok(fixture.get(STATE, token));
        ok(fixture.get(BOOK, token));
        fixture.clock.advance(Duration.ofSeconds(9));
        ok(fixture.get(STATE, token));
        assertEquals(1, quests.states.get());
        fixture.clock.advance(Duration.ofSeconds(2));
        ok(fixture.get(STATE, token));
        assertEquals(2, quests.states.get());
    }

    @Test
    void aHundredPhonesMakeTheBookOnceAndDoNotHoldUpChat() throws Exception {
        List<String> tokens = new ArrayList<>();
        for (int i = 0; i < 5; i++) {
            tokens.add(fixture.pair(ALEX));
        }
        CompletableFuture<QuestBook> slow = new CompletableFuture<>();
        quests.bookAnswer = slow;
        ExecutorService pool = Executors.newFixedThreadPool(100);
        try {
            List<Future<Response>> answers = new ArrayList<>();
            for (int i = 0; i < 100; i++) {
                String token = tokens.get(i % 5);
                answers.add(pool.submit(() -> fixture.get(BOOK, token)));
                // All at once is more than the server takes in at all.
                if (i % 25 == 24) {
                    int sent = i + 1;
                    await(() -> quests.asked.get() >= sent);
                }
            }
            assertEquals(202, fixture.chat(tokens.get(0), "hello").status());
            // Chat was answered while every one of them was still waiting for the game.
            assertTrue(answers.stream().noneMatch(Future::isDone));
            slow.complete(quests.makeBook());
            for (Future<Response> answer : answers) {
                ok(answer.get());
            }
        } finally {
            pool.shutdownNow();
        }
        assertEquals(1, quests.books.get());
        assertEquals(1, quests.states.get());
    }

    @Test
    @Timeout(value = 60, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
    void closingDoesNotWaitForTheGame() throws Exception {
        // Waiting for the game would take longer than the test is given.
        restart(Support.questTuning(fixture.clock, 256, Duration.ofMinutes(10)));
        String token = fixture.pair(ALEX);
        quests.bookAnswer = new CompletableFuture<>();
        // Servers of other tests have threads of the same name, so only new ones are this one's.
        Set<Thread> before = questThreads();
        ExecutorService pool = Executors.newSingleThreadExecutor();
        try {
            Future<Response> answer = pool.submit(() -> fixture.get(BOOK, token));
            // The game is asked before the thread which waits for it is made.
            Set<Thread> waiting = new HashSet<>();
            await(() -> {
                waiting.addAll(questThreads());
                waiting.removeAll(before);
                return !waiting.isEmpty();
            });
            fixture.core.close();
            // Closing does not wait for them either way: they have to be told to stop.
            await(() -> waiting.stream().noneMatch(Thread::isAlive));
            try {
                assertNotEquals(200, answer.get().status());
            } catch (java.util.concurrent.ExecutionException closed) {
                // Without an answer.
            }
        } finally {
            quests.bookAnswer.complete(quests.makeBook());
            pool.shutdownNow();
        }
    }

    /** The threads on which requests for quests wait, of every server that is still alive. */
    private static Set<Thread> questThreads() {
        return Thread.getAllStackTraces().keySet().stream()
                .filter(thread -> thread.getName().equals("mainfo-quests"))
                .collect(Collectors.toSet());
    }

    /** The sample is what the apps are tested with, so the answers have to look like it. */
    @Test
    void theAnswersHaveTheShapeOfTheSamples() throws Exception {
        String token = fixture.pair(ALEX);
        for (String[] pair : new String[][] {{"quests-response.json", BOOK},
            {"quest-state-response.json", STATE}, {"quest-chapter-response.json", CHAPTER_PATH}}) {
            JsonObject sample = JsonParser.parseString(Files.readString(
                    Path.of(System.getProperty("mainfo.samples"), pair[0]))).getAsJsonObject();
            JsonObject answer = ok(fixture.get(pair[1], token)).json();
            assertEquals(sample.keySet(), answer.keySet(), pair[0]);
        }
    }
}
