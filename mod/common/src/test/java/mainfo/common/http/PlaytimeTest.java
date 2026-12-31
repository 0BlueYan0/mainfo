package mainfo.common.http;

import static mainfo.common.http.Support.ALEX;
import static mainfo.common.http.Support.KIM;
import static mainfo.common.http.Support.SAM;
import static mainfo.common.http.Support.await;
import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicInteger;
import mainfo.common.MainfoConfig;
import mainfo.common.MainfoCore;
import mainfo.common.PlayerRef;
import mainfo.common.http.Support.Fixture;
import mainfo.common.http.Support.Response;
import mainfo.common.playtime.Reading;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** The play times on their way from the game to a phone. How they are counted is tested apart. */
class PlaytimeTest {
    private static final String PATH = "/api/v1/playtime";
    private static final List<String> LISTS = List.of("podium", "today", "week", "month", "all");

    @TempDir
    Path dir;

    private final JsonObject saved = new JsonObject();

    /** Puts someone into the file of an earlier run, with what they played today. */
    private void played(PlayerRef player, int activeSeconds, int afkSeconds, int beforeSeconds)
            throws IOException {
        JsonObject today = new JsonObject();
        today.addProperty("active", activeSeconds * 1000L);
        today.addProperty("afk", afkSeconds * 1000L);
        JsonObject days = new JsonObject();
        days.add(LocalDate.now().toString(), today);
        JsonObject person = new JsonObject();
        person.addProperty("name", player.name());
        person.addProperty("ticks", 0);
        person.addProperty("before", beforeSeconds * 1000L);
        person.addProperty("active", 0);
        person.addProperty("afk", 0);
        person.add("days", days);
        saved.add(player.uuid().toString(), person);
        JsonObject root = new JsonObject();
        root.add("players", saved);
        Files.writeString(dir.resolve("playtime.json"), root.toString());
    }

    /** Someone who stands still. */
    private static Reading still(PlayerRef player) {
        return new Reading(player, 1, "minecraft:overworld", 0, 0, 0, false, 0, false, false, 0);
    }

    private static List<String> names(JsonArray rows) {
        List<String> names = new ArrayList<>();
        rows.forEach(row -> names.add(row.getAsJsonObject().getAsJsonObject("player")
                .get("name").getAsString()));
        return names;
    }

    private static List<List<String>> fields(JsonArray rows) {
        List<List<String>> fields = new ArrayList<>();
        rows.forEach(row -> {
            fields.add(List.copyOf(row.getAsJsonObject().keySet()));
            fields.add(List.copyOf(row.getAsJsonObject().getAsJsonObject("player").keySet()));
        });
        return fields;
    }

    private JsonObject savedPerson(PlayerRef player) throws IOException {
        return JsonParser.parseString(Files.readString(dir.resolve("playtime.json")))
                .getAsJsonObject().getAsJsonObject("players")
                .getAsJsonObject(player.uuid().toString());
    }

    private static long sum(JsonObject person, String kind) {
        return person.get(kind).getAsLong() + person.getAsJsonObject("days").entrySet().stream()
                .mapToLong(day -> day.getValue().getAsJsonObject().get(kind).getAsLong()).sum();
    }

    @Test
    void theAnswerHasTheFieldsOfTheSample() throws IOException {
        played(ALEX, 4000, 300, 7200);
        played(SAM, 3000, 200, 0);
        JsonObject sample = JsonParser.parseString(Files.readString(
                Path.of(System.getProperty("mainfo.samples"), "playtime-response.json")))
                .getAsJsonObject();
        try (Fixture f = new Fixture(dir)) {
            Response response = f.get(PATH, f.pair(ALEX));
            assertEquals(200, response.status(), response.body());
            assertEquals("application/json; charset=utf-8", response.headers().get("content-type"));
            JsonObject answer = response.json();
            assertEquals(LISTS, List.copyOf(sample.keySet()));
            assertEquals(LISTS, List.copyOf(answer.keySet()));
            for (String list : List.of("podium", "week", "month", "all")) {
                assertEquals(fields(sample.getAsJsonArray(list)),
                        fields(answer.getAsJsonArray(list)), list);
            }
            JsonObject first = answer.getAsJsonArray("all").get(0).getAsJsonObject();
            assertEquals(1, first.get("rank").getAsInt());
            assertEquals(ALEX.uuid().toString(),
                    first.getAsJsonObject("player").get("uuid").getAsString());
            assertEquals(4000, first.get("active").getAsInt());
            assertEquals(300, first.get("afk").getAsInt());
            assertEquals(7200, first.get("before").getAsInt());
        }
    }

    @Test
    void onlyThoseWhoMayPlayCanAsk() throws IOException {
        try (Fixture f = new Fixture(dir)) {
            String token = f.pair(ALEX);
            assertEquals(200, f.get(PATH, token).status());
            assertEquals(401, f.get(PATH, null).status());
            assertEquals(401, f.get(PATH, "wrong").status());
            assertEquals(405, f.post(PATH, token, "{}").status());
            f.game.banned.add(ALEX.uuid());
            assertEquals(403, f.get(PATH, token).status());
        }
    }

    @Test
    void theBannedAreNotListedAndTakeNoPlace() throws IOException {
        played(SAM, 9000, 0, 0);
        played(ALEX, 4000, 0, 0);
        try (Fixture f = new Fixture(dir)) {
            String token = f.pair(ALEX);
            for (String list : LISTS) {
                assertEquals(List.of("Sam", "Alex"),
                        names(f.get(PATH, token).json().getAsJsonArray(list)), list);
            }
            f.game.banned.add(SAM.uuid());
            JsonObject answer = f.get(PATH, token).json();
            for (String list : LISTS) {
                JsonArray rows = answer.getAsJsonArray(list);
                assertEquals(List.of("Alex"), names(rows), list);
                assertEquals(1, rows.get(0).getAsJsonObject().get("rank").getAsInt());
            }
            f.game.banned.clear();
            assertEquals(List.of("Sam", "Alex"),
                    names(f.get(PATH, token).json().getAsJsonArray("all")), "nothing was lost");
        }
    }

    @Test
    void whoeverAsksFindsThemselvesBehindTheFirstHundred() throws IOException {
        for (int i = 0; i < 100; i++) {
            played(new PlayerRef(UUID.randomUUID(), "Player" + i), 9000 - i, 0, 0);
        }
        played(ALEX, 4000, 0, 0);
        played(SAM, 3000, 0, 0);
        try (Fixture f = new Fixture(dir)) {
            JsonObject answer = f.get(PATH, f.pair(SAM)).json();
            for (String list : List.of("today", "week", "month", "all")) {
                JsonArray rows = answer.getAsJsonArray(list);
                assertEquals(101, rows.size(), list);
                assertEquals("Sam", names(rows).get(100), list);
                assertEquals(102, rows.get(100).getAsJsonObject().get("rank").getAsInt(), list);
            }
            assertEquals(3, answer.getAsJsonArray("podium").size());
        }
    }

    /** It writes only once a minute, so what came after that depends on closing. */
    @Test
    void closingKeepsWhatWasPlayed() throws Exception {
        played(ALEX, 4000, 0, 0);
        try (Fixture f = new Fixture(dir)) {
            f.core.seePlayers(List.of(still(ALEX), still(KIM)));
            Thread.sleep(1100);
            f.core.seePlayers(List.of(still(ALEX), still(KIM)));
        }
        assertTrue(sum(savedPerson(ALEX), "active") >= 4_001_000, savedPerson(ALEX).toString());
        assertTrue(sum(savedPerson(KIM), "active") >= 1000, savedPerson(KIM).toString());
        try (Fixture f = new Fixture(dir)) {
            JsonObject row = f.get(PATH, f.pair(ALEX)).json().getAsJsonArray("today").get(0)
                    .getAsJsonObject();
            assertTrue(row.get("active").getAsInt() >= 4001, row.toString());
        }
    }

    @Test
    void theSettingAndTalkingDecideWhoIsAway() throws Exception {
        MainfoConfig config = new MainfoConfig("", "127.0.0.1", 0, 30, "", false,
                MainfoConfig.Apns.NONE, Duration.ofSeconds(3));
        try (MainfoCore core = MainfoCore.start(dir, config, new Support.FakeGame())) {
            // Far shorter steps than the three seconds, so that a busy machine does not matter.
            long end = System.nanoTime() + Duration.ofMillis(3500).toNanos();
            while (System.nanoTime() < end) {
                core.seePlayers(List.of(still(ALEX), still(SAM)));
                core.acted(ALEX.uuid());
                Thread.sleep(100);
            }
            core.seePlayers(List.of(still(ALEX), still(SAM)));
        }
        JsonObject talking = savedPerson(ALEX);
        JsonObject silent = savedPerson(SAM);
        assertEquals(0, sum(talking, "afk"), talking.toString());
        assertTrue(sum(talking, "active") >= 3400, talking.toString());
        assertEquals(0, sum(silent, "active"), silent.toString());
        assertTrue(sum(silent, "afk") >= 3400, silent.toString());
    }

    @Test
    void whatTheGameCountedBeforeIsListedUnderTheNamesItKnows() throws Exception {
        Path stats = Files.createDirectories(dir.resolve("world/stats"));
        UUID stranger = UUID.randomUUID();
        for (UUID player : List.of(ALEX.uuid(), SAM.uuid(), stranger)) {
            Files.writeString(stats.resolve(player + ".json"),
                    "{\"stats\":{\"minecraft:custom\":{\"minecraft:play_time\":72000}}}");
        }
        List<UUID> asked = new ArrayList<>();
        try (Fixture f = new Fixture(dir.resolve("mainfo"))) {
            String token = f.pair(KIM);
            f.core.readOldTimes(stats, Map.of(ALEX.uuid(), "Alex"), player -> {
                asked.add(player);
                return player.equals(SAM.uuid()) ? "Sam" : null;
            });
            await(() -> {
                try {
                    return !f.get(PATH, token).json().getAsJsonArray("all").isEmpty();
                } catch (IOException e) {
                    return false;
                }
            });
            JsonObject answer = f.get(PATH, token).json();
            assertEquals(List.of("Alex", "Sam"), names(answer.getAsJsonArray("all")));
            JsonObject row = answer.getAsJsonArray("all").get(0).getAsJsonObject();
            assertEquals(3600, row.get("before").getAsInt());
            assertEquals(0, row.get("active").getAsInt());
            assertTrue(answer.getAsJsonArray("podium").isEmpty());
        }
        assertEquals(2, asked.size(), "asks once for each one without a name");
        assertFalse(asked.contains(ALEX.uuid()));
    }

    @Test
    void aFailureStaysHere() throws IOException {
        try (Fixture f = new Fixture(dir)) {
            assertDoesNotThrow(() -> f.core.seePlayers(null));
            Files.createDirectories(dir.resolve("stats"));
            Files.writeString(dir.resolve("stats").resolve(SAM.uuid() + ".json"), "{}");
            assertDoesNotThrow(() -> f.core.readOldTimes(dir.resolve("stats"), Map.of(),
                    player -> {
                        throw new IllegalStateException("no names today");
                    }));
            f.core.seePlayers(List.of(still(SAM)));
        }
        played(SAM, 4000, 0, 0);
        try (Fixture f = new Fixture(dir)) {
            String token = f.pair(ALEX);
            // The first one asks for Alex, who sent the request.
            AtomicInteger calls = new AtomicInteger();
            f.game.beforeAllow = () -> {
                if (calls.incrementAndGet() == 2) {
                    throw new IllegalStateException("the list of the banned is broken");
                }
            };
            assertEquals(500, f.get(PATH, token).status());
            assertEquals(200, f.get("/api/v1/status", token).status());
            assertEquals(List.of("Sam"),
                    names(f.get(PATH, token).json().getAsJsonArray("all")), "and it recovers");
        }
    }

    @Test
    void afterClosingTheGameCanStillCall() throws IOException {
        Fixture f = new Fixture(dir);
        f.close();
        assertDoesNotThrow(() -> f.core.seePlayers(List.of(still(ALEX))));
        assertDoesNotThrow(() -> f.core.acted(ALEX.uuid()));
    }
}
