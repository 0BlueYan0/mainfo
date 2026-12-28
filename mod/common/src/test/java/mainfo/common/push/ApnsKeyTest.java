package mainfo.common.push;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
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
import java.security.GeneralSecurityException;
import java.security.KeyPair;
import java.security.Signature;
import java.util.Base64;
import java.util.Optional;
import java.util.function.Supplier;
import mainfo.common.MainfoConfig;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ApnsKeyTest {
    @TempDir
    Path dir;

    private KeyPair pair;
    private String log = "";

    @BeforeEach
    void write() throws Exception {
        pair = TestKeys.p256();
        Files.writeString(dir.resolve("key.p8"), TestKeys.pem(pair.getPrivate()));
    }

    private static MainfoConfig.Apns settings(String file, String keyId, String teamId) {
        return new MainfoConfig.Apns(file, keyId, teamId, "app.ccysoft.mainfo", "production");
    }

    private Optional<ApnsKey> load(MainfoConfig.Apns settings) {
        return logged(() -> ApnsKey.load(settings, dir));
    }

    private <T> T logged(Supplier<T> action) {
        PrintStream before = System.err;
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        System.setErr(new PrintStream(bytes, true, StandardCharsets.UTF_8));
        try {
            return action.get();
        } finally {
            System.setErr(before);
            log = bytes.toString(StandardCharsets.UTF_8);
        }
    }

    @Test
    void nothingSetIsBarkOnlyAndSaysNothing() {
        assertTrue(load(MainfoConfig.Apns.NONE).isEmpty());
        assertEquals("", log);
        assertTrue(load(new MainfoConfig.Apns("", "", "", "not a topic!", "moon")).isEmpty());
        assertEquals("", log);
    }

    @Test
    void aGoodKeyIsReadFromTheServerFolder() throws Exception {
        assertTrue(load(settings("key.p8", "ABCDE12345", "TEAM123456")).isPresent());
        assertEquals("", log);
        assertTrue(load(settings(dir.resolve("key.p8").toString(), "ABCDE12345", "TEAM123456"))
                .isPresent());
        Files.writeString(dir.resolve("windows.p8"),
                "\uFEFF" + TestKeys.pem(pair.getPrivate()).replace("\n", "\r\n"));
        assertTrue(load(settings("windows.p8", "ABCDE12345", "TEAM123456")).isPresent());
    }

    @Test
    void theProviderTokenIsSignedWithTheKey() throws GeneralSecurityException {
        ApnsKey key = load(settings("key.p8", "ABCDE12345", "TEAM123456")).orElseThrow();
        String[] parts = key.providerToken(1_800_000_000L).split("\\.");
        assertEquals(3, parts.length);
        assertEquals(JsonParser.parseString("{\"alg\":\"ES256\",\"kid\":\"ABCDE12345\"}"), json(parts[0]));
        assertEquals(JsonParser.parseString("{\"iss\":\"TEAM123456\",\"iat\":1800000000}"), json(parts[1]));
        byte[] signature = Base64.getUrlDecoder().decode(parts[2]);
        assertEquals(64, signature.length);
        Signature check = Signature.getInstance("SHA256withECDSAinP1363Format");
        check.initVerify(pair.getPublic());
        check.update((parts[0] + "." + parts[1]).getBytes(StandardCharsets.US_ASCII));
        assertTrue(check.verify(signature));
    }

    private static JsonObject json(String part) {
        return JsonParser.parseString(
                new String(Base64.getUrlDecoder().decode(part), StandardCharsets.UTF_8))
                .getAsJsonObject();
    }

    private void refused(MainfoConfig.Apns settings, String setting) {
        assertTrue(load(settings).isEmpty(), setting);
        assertTrue(log.contains(setting), log);
        for (String value : new String[] {settings.keyFile(), settings.keyId(), settings.teamId(),
                settings.topic(), settings.environment()}) {
            // A short word such as "moon" must not be there either.
            assertFalse(value.length() > 3 && log.contains(value), log);
        }
    }

    @Test
    void everyThingWrongIsNamedWithoutItsValue() throws Exception {
        refused(settings("", "ABCDE12345", "TEAM123456"), "apns-key-file");
        refused(settings("key.p8", "", "TEAM123456"), "apns-key-id");
        refused(settings("key.p8", "ABCDE12345", ""), "apns-team-id");
        refused(settings("missing-secret.p8", "ABCDE12345", "TEAM123456"), "apns-key-file");
        refused(settings("key.p8", "ABCDE1234", "TEAM123456"), "apns-key-id");
        refused(settings("key.p8", "abcde12345", "TEAM123456"), "apns-key-id");
        refused(settings("key.p8", "ABCDE12345", "TEAM1234567"), "apns-team-id");
        refused(new MainfoConfig.Apns("key.p8", "ABCDE12345", "TEAM123456", "bad topic!", "production"),
                "apns-topic");
        refused(new MainfoConfig.Apns("key.p8", "ABCDE12345", "TEAM123456", "", "production"),
                "apns-topic");
        refused(new MainfoConfig.Apns("key.p8", "ABCDE12345", "TEAM123456", "app.a", "staging"),
                "apns-environment");
        // Someone pastes the key itself into the setting.
        refused(settings("-----BEGIN PRIVATE KEY-----MIGHAgEAMBMGByqGSM49", "ABCDE12345",
                "TEAM123456"), "apns-key-file");
        refused(settings("bad\0path-secret", "ABCDE12345", "TEAM123456"), "apns-key-file");
        Files.createDirectory(dir.resolve("folder.p8"));
        refused(settings("folder.p8", "ABCDE12345", "TEAM123456"), "apns-key-file");
    }

    @Test
    void onlyAP256KeyInPkcs8IsAccepted() throws Exception {
        String good = TestKeys.pem(pair.getPrivate());
        Files.writeString(dir.resolve("large.p8"), good + " ".repeat(16 * 1024));
        Files.writeString(dir.resolve("text.p8"), "not a key at all");
        Files.writeString(dir.resolve("noise.p8"),
                "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n");
        Files.writeString(dir.resolve("sec1.p8"), good.replace("PRIVATE KEY", "EC PRIVATE KEY"));
        Files.writeString(dir.resolve("rsa.p8"), TestKeys.pem(TestKeys.rsa().getPrivate()));
        Files.writeString(dir.resolve("p384.p8"), TestKeys.pem(TestKeys.ec("secp384r1").getPrivate()));
        Files.writeString(dir.resolve("public.p8"), good.replace("-----BEGIN PRIVATE KEY-----", "x"));
        for (String file : new String[] {
                "large.p8", "text.p8", "noise.p8", "sec1.p8", "rsa.p8", "p384.p8", "public.p8"}) {
            refused(settings(file, "ABCDE12345", "TEAM123456"), "apns-key-file");
        }
    }

    @Test
    void thePemIsTheWholeKey() throws Exception {
        String body = TestKeys.pem(pair.getPrivate()).replaceAll("-----[A-Z ]+-----|\\s", "");
        assertArrayEquals(pair.getPrivate().getEncoded(), Base64.getDecoder().decode(body));
    }

    @Test
    void theSettingsDoNotPrintTheirValues() throws IOException {
        String printed = settings("secret-file.p8", "ABCDE12345", "TEAM123456").toString();
        assertFalse(printed.contains("secret") || printed.contains("ABCDE") || printed.contains("TEAM1"),
                printed);
    }
}
