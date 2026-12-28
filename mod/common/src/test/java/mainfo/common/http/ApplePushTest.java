package mainfo.common.http;

import static mainfo.common.http.Support.ALEX;
import static mainfo.common.http.Support.SAM;
import static mainfo.common.http.Support.await;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.spec.ECGenParameterSpec;
import java.util.Base64;
import java.util.HexFormat;
import mainfo.common.MainfoConfig;
import mainfo.common.MainfoCore;
import mainfo.common.push.BarkClient;
import mainfo.common.push.FakeApple;
import mainfo.common.http.Support.FakeGame;
import mainfo.common.push.FakeBark;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

/** The settings of notifications on a server which has a key for Apple. */
class ApplePushTest {
    private static final Path SAMPLES = Path.of(System.getProperty("mainfo.samples"));

    @TempDir
    Path dir;

    private FakeBark bark;
    private FakeApple apple;
    private Support.Fixture server;

    @BeforeEach
    void start() throws IOException {
        bark = new FakeBark();
        apple = new FakeApple();
        server = new Support.Fixture(
                dir, bark.client(), apple.client(java.time.Clock.systemUTC()));
    }

    @AfterEach
    void stop() throws IOException {
        server.close();
        apple.close();
        bark.close();
    }

    private static JsonObject sample(String name) throws IOException {
        return JsonParser.parseString(Files.readString(SAMPLES.resolve(name))).getAsJsonObject();
    }

    private static JsonObject request() throws IOException {
        return sample("push-apns-request.json");
    }

    private static String token(JsonObject request) {
        return request.get("token").getAsString();
    }

    private Support.Response put(String token, JsonObject body) throws IOException {
        return server.call("PUT", "/api/v1/push", token, body.toString());
    }

    private Support.Response test(String token, JsonObject body) throws IOException {
        return server.post("/api/v1/push/test", token, body.toString());
    }

    private JsonObject state(String token) throws IOException {
        Support.Response response = server.get("/api/v1/push", token);
        assertEquals(200, response.status(), response.body());
        return response.json();
    }

    private String stored() throws IOException {
        return Files.readString(dir.resolve("push.json"));
    }

    @Test
    void answersLikeTheSamples() throws Exception {
        String token = server.pair(ALEX);
        assertEquals(sample("push-apns-off-response.json"), state(token));
        assertEquals(204, put(token, request()).status());
        assertEquals(sample("push-apns-response.json"), state(token));
        String hash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                .digest(token(request()).getBytes(StandardCharsets.US_ASCII)));
        assertEquals(hash, state(token).get("tokenHash").getAsString());
        String answer = server.get("/api/v1/push", token).body();
        assertFalse(answer.contains(token(request()))
                || answer.contains(request().get("key").getAsString()), answer);
        assertTrue(stored().contains(token(request())));
    }

    @Test
    void theTokenIsStoredInLowercase() throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request();
        body.addProperty("token", "AB".repeat(32));
        assertEquals(204, put(token, body).status());
        assertTrue(stored().contains("ab".repeat(32)));
        body.addProperty("token", "cd".repeat(100));
        assertEquals(204, put(token, body).status());
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "", "abcd", "../../../../../../../../../../../../../../../../../../../../../..",
        "abababababababababababababababababababababababababababababababab/a",
        "abababababababababababababababababababababababababababababababab\n",
        "ababababababababababababababababababababababababababababababab..",
        "ghghghghghghghghghghghghghghghghghghghghghghghghghghghghghghghgh",
        "abababababababababababababababababababababababababababababababa",
    })
    void whatIsNotADeviceTokenIsRefused(String value) throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request();
        body.addProperty("token", value);
        assertEquals("{\"error\":\"bad_request\"}", put(token, body).body());
        assertEquals("{\"error\":\"bad_request\"}", test(token, body).body());
        assertTrue(apple.requests.isEmpty());
    }

    @Test
    void aTokenOfMoreThan200CharactersIsRefused() throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request();
        body.addProperty("token", "ab".repeat(101));
        assertEquals(400, put(token, body).status());
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "", "AAAA", "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
        "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gIQ==", "not base64 at all!",
        "--ECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=",
    })
    void whatIsNotAKeyOf32BytesIsRefused(String value) throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request();
        body.addProperty("key", value);
        assertEquals("{\"error\":\"bad_request\"}", put(token, body).body());
    }

    @Test
    void tokenAndKeyComeTogetherOrNotAtAll() throws IOException {
        String token = server.pair(ALEX);
        for (String field : new String[] {"token", "key"}) {
            JsonObject body = request();
            body.remove(field);
            assertEquals(400, put(token, body).status(), field);
            assertEquals(400, test(token, body).status(), field);
        }
        JsonObject neither = request();
        neither.remove("token");
        neither.remove("key");
        assertEquals(400, put(token, neither).status(), "nothing stored yet");
        assertEquals(204, put(token, request()).status());
        neither.addProperty("death", true);
        assertEquals(204, put(token, neither).status());
        assertTrue(state(token).get("death").getAsBoolean());
        assertEquals(204, test(token, neither).status());
        for (String field : new String[] {"token", "key"}) {
            JsonObject body = request();
            body.remove(field);
            assertEquals(400, put(token, body).status(), field);
        }
    }

    @Test
    void changingTheWayNeedsItsAddress() throws IOException {
        String token = server.pair(ALEX);
        JsonObject barkRequest = sample("push-request.json");
        barkRequest.addProperty("url", bark.url("AbCdEf123456"));
        JsonObject appleRequest = request();
        appleRequest.remove("token");
        appleRequest.remove("key");

        assertEquals(204, put(token, barkRequest).status());
        assertEquals(400, put(token, appleRequest).status());
        assertEquals(400, test(token, appleRequest).status());
        assertEquals(204, put(token, request()).status());
        assertEquals("apns", state(token).get("method").getAsString());
        assertFalse(stored().contains("AbCdEf123456"));

        JsonObject withoutUrl = barkRequest.deepCopy();
        withoutUrl.remove("url");
        assertEquals("{\"error\":\"bad_request\"}", put(token, withoutUrl).body());
        assertEquals(204, put(token, barkRequest).status());
        assertFalse(stored().contains(token(request())));
    }

    @Test
    void theAddressOfTheOtherWayIsRefused() throws IOException {
        String token = server.pair(ALEX);
        JsonObject withUrl = request();
        withUrl.addProperty("url", bark.url("AbCdEf123456"));
        assertEquals("{\"error\":\"bad_request\"}", put(token, withUrl).body());
        assertEquals(400, test(token, withUrl).status());
        for (String field : new String[] {"token", "key"}) {
            JsonObject body = sample("push-request.json");
            body.addProperty("url", bark.url("AbCdEf123456"));
            body.add(field, request().get(field));
            assertEquals("{\"error\":\"bad_request\"}", put(token, body).body(), field);
            assertEquals(400, test(token, body).status(), field);
        }
        assertTrue(apple.requests.isEmpty());
        assertTrue(bark.requests.isEmpty());
    }

    @Test
    void aTestSendsAndChangesNothing() throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = sample("push-apns-test-request.json");
        assertEquals(204, test(token, body).status());
        assertEquals("/3/device/" + token(body), apple.requests.get(0).path());
        assertEquals("off", state(token).get("state").getAsString());
        apple.always(token(body), 403, "InvalidProviderToken");
        Support.Response failed = test(token, body);
        assertEquals(502, failed.status());
        assertEquals("{\"error\":\"push_failed\"}", failed.body());
    }

    @Test
    void aGoneDeviceStaysFailedUntilATokenIsSetAgain() throws Exception {
        String token = server.pair(ALEX);
        put(token, request());
        apple.once(token(request()), 410, "Unregistered");
        server.core.recordMsg(SAM, ALEX, "psst", "game");
        await(() -> {
            try {
                return state(token).get("state").getAsString().equals("failed");
            } catch (IOException e) {
                return false;
            }
        });
        JsonObject switches = request();
        switches.remove("token");
        switches.remove("key");
        assertEquals(204, put(token, switches).status());
        assertEquals("failed", state(token).get("state").getAsString());
        assertEquals(204, put(token, request()).status());
        assertEquals("on", state(token).get("state").getAsString());
    }

    @Test
    void theSamePhonePairedAgainIsKeptOnce() throws IOException {
        String old = server.pair(ALEX);
        put(old, request());
        String now = server.pair(ALEX);
        put(now, request());
        assertEquals("off", state(old).get("state").getAsString());
        assertEquals("on", state(now).get("state").getAsString());
    }

    @Test
    void withoutTheKeyTheSettingsStayAndNothingIsSent() throws Exception {
        String token = server.pair(ALEX);
        put(token, request());
        server.close();
        server = new Support.Fixture(dir, bark.client());
        JsonObject state = state(token);
        assertEquals("failed", state.get("state").getAsString());
        assertEquals("apns", state.get("method").getAsString());
        assertEquals("[\"bark\"]", state.get("methods").toString());
        assertFalse(state.has("apns"));
        assertEquals("{\"error\":\"bad_request\"}", put(token, request()).body());
        assertEquals("{\"error\":\"bad_request\"}", test(token, request()).body());
        server.core.recordMsg(SAM, ALEX, "psst", "game");
        Thread.sleep(300);
        assertTrue(apple.requests.isEmpty());
        assertTrue(stored().contains("\"failed\":false"), "not written into the file");

        server.close();
        server = new Support.Fixture(dir, bark.client(), apple.client(java.time.Clock.systemUTC()));
        assertEquals("on", state(token).get("state").getAsString());
    }

    /** The key is read from the settings when the server starts. */
    @Test
    void aKeyInTheSettingsTurnsOnTheWayOfApple() throws Exception {
        KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
        generator.initialize(new ECGenParameterSpec("secp256r1"));
        String pem = "-----BEGIN PRIVATE KEY-----\n" + Base64.getMimeEncoder()
                .encodeToString(generator.generateKeyPair().getPrivate().getEncoded())
                + "\n-----END PRIVATE KEY-----\n";
        // A relative path starts in the folder of the server, which holds that of Mainfo.
        Path folder = dir.resolve("game");
        Files.createDirectories(folder);
        Files.writeString(folder.resolve("key.p8"), pem);

        assertEquals("[\"bark\",\"apns\"]", methodsWith(folder, "key.p8", "ABCDE12345"));
        for (String[] wrong : new String[][] {{"missing.p8", "ABCDE12345"}, {"key.p8", "ABCDE1234"}}) {
            assertEquals("[\"bark\"]", methodsWith(folder, wrong[0], wrong[1]));
        }
        Files.writeString(folder.resolve("key.p8"), "not a key");
        assertEquals("[\"bark\"]", methodsWith(folder, "key.p8", "ABCDE12345"));
    }

    /** Starts a server with these settings, which must work whatever they are. */
    private String methodsWith(Path folder, String file, String keyId) throws IOException {
        MainfoConfig config = new MainfoConfig(Support.PUBLIC_URL, "127.0.0.1", 0, 30, "", false,
                new MainfoConfig.Apns(
                        file, keyId, "TEAM123456", "app.ccysoft.mainfo", "sandbox"));
        try (MainfoCore core = MainfoCore.start(folder.resolve("mainfo"), config,
                new FakeGame(), Support.tuning(java.time.Clock.systemUTC()), new BarkClient())) {
            String link = core.createPairLink(ALEX);
            Support.Response page = Support.request(core.port(), "GET",
                    link.substring(link.indexOf("/pair/")), java.util.Map.of(), null);
            JsonObject claim = new JsonObject();
            claim.addProperty("code", Support.codeOn(page.body()));
            claim.addProperty("deviceName", "Phone");
            Support.Response paired = Support.request(core.port(), "POST", "/api/v1/pair",
                    java.util.Map.of(), claim.toString().getBytes(StandardCharsets.UTF_8));
            Support.Response state = Support.request(core.port(), "GET", "/api/v1/push",
                    Support.auth(paired.json().get("token").getAsString()), null);
            return state.json().get("methods").toString();
        }
    }

    @Test
    void theLogHasNeitherTokenNorKeyNorMessage() throws Exception {
        String token = server.pair(ALEX);
        PrintStream before = System.err;
        ByteArrayOutputStream log = new ByteArrayOutputStream();
        System.setErr(new PrintStream(log, true, StandardCharsets.UTF_8));
        try {
            put(token, request());
            apple.once(token(request()), 403, "InvalidProviderToken");
            server.core.recordMsg(SAM, ALEX, "whisper", "game");
            await(() -> apple.requests.size() == 1);
            apple.once(token(request()), 410, "Unregistered");
            server.core.recordMsg(SAM, ALEX, "whisper", "game");
            await(() -> apple.requests.size() == 2);
            Thread.sleep(200);
            server.close();
        } finally {
            System.setErr(before);
        }
        String written = log.toString(StandardCharsets.UTF_8);
        for (String hidden : new String[] {
                token(request()), request().get("key").getAsString(), "whisper"}) {
            assertFalse(written.contains(hidden), written);
        }
    }
}
