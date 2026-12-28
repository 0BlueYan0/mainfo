package mainfo.common.push;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Base64;
import java.util.HexFormat;
import java.util.UUID;
import javax.crypto.AEADBadTagException;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class PushCipherTest {
    private static final Path SAMPLE =
            Path.of(System.getProperty("mainfo.samples"), "apns-notification.json");
    private static final String TOKEN = "0123456789abcdef".repeat(4);

    private final PushCipher cipher = new PushCipher(new SecureRandom());

    private static PushTarget.Apple target(byte[] key) {
        return new PushTarget.Apple(TOKEN, Base64.getEncoder().encodeToString(key));
    }

    private static byte[] key() {
        byte[] key = new byte[32];
        for (int i = 0; i < key.length; i++) {
            key[i] = (byte) i;
        }
        return key;
    }

    /** What an app does with a payload. */
    static JsonObject open(byte[] payload, byte[] key) throws GeneralSecurityException {
        JsonObject json = JsonParser.parseString(new String(payload, StandardCharsets.UTF_8))
                .getAsJsonObject();
        byte[] sealed = Base64.getDecoder().decode(json.get("c").getAsString());
        Cipher aes = Cipher.getInstance("AES/GCM/NoPadding");
        aes.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"),
                new GCMParameterSpec(128, Arrays.copyOf(sealed, 12)));
        aes.updateAAD(json.get("k").getAsString().getBytes(StandardCharsets.US_ASCII));
        byte[] plain = aes.doFinal(sealed, 12, sealed.length - 12);
        return JsonParser.parseString(new String(plain, StandardCharsets.UTF_8)).getAsJsonObject();
    }

    private static PushCipher.Content content(String body) {
        return new PushCipher.Content("msg", "Alex", body, new UUID(1, 2), new UUID(3, 4),
                "a".repeat(64), 7L);
    }

    /** The one which both sides read, made with a fixed key and fixed random bytes. */
    @Test
    void makesTheSampleAgain() throws Exception {
        JsonObject sample = JsonParser.parseString(Files.readString(SAMPLE)).getAsJsonObject();
        byte[] key = Base64.getDecoder().decode(sample.get("key").getAsString());
        assertArrayEquals(key(), key);
        SecureRandom fixed = new SecureRandom() {
            @Override
            public void nextBytes(byte[] bytes) {
                for (int i = 0; i < bytes.length; i++) {
                    bytes[i] = (byte) (0xa0 + i);
                }
            }
        };
        byte[] payload = new PushCipher(fixed).payload(target(key), "zh-Hant",
                new PushCipher.Content("msg", "Alex", "晚上一起打王嗎？🐉👨‍👩‍👧",
                        UUID.fromString("3f2b8c1e-9a4d-4e7f-b0c2-5d6e7f8a9b0c"),
                        UUID.fromString("b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405"),
                        "8f1c5b0e2a7d9c4e6b3a1f0d5e8c2b7a9d4f6e1c3b5a7d9e0f2c4b6a8d1e3f5a", 42L));
        assertEquals(sample.get("payload"),
                JsonParser.parseString(new String(payload, StandardCharsets.UTF_8)));
        assertEquals(sample.get("content"), open(payload, key));
    }

    @Test
    void onlyTheAlertAndTheSealedContentAreOutside() throws Exception {
        byte[] payload = cipher.payload(target(key()), "zh-Hant", content("秘密 secret"));
        JsonObject json = JsonParser.parseString(new String(payload, StandardCharsets.UTF_8))
                .getAsJsonObject();
        assertEquals(java.util.Set.of("aps", "k", "c"), json.keySet());
        assertEquals(JsonParser.parseString("{\"alert\":{\"title\":\"Mainfo\",\"body\":\"有新的通知\"},"
                + "\"sound\":\"default\",\"mutable-content\":1}"), json.get("aps"));
        String keyId = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(key()))
                .substring(0, 16);
        assertEquals(keyId, json.get("k").getAsString());
        String text = new String(payload, StandardCharsets.UTF_8);
        assertFalse(text.contains("Alex") || text.contains("secret") || text.contains("秘密"), text);
        String english = new String(cipher.payload(target(key()), "en", content("x")),
                StandardCharsets.UTF_8);
        assertTrue(english.contains("\"body\":\"New notification\""), english);
    }

    @Test
    void everyPayloadHasRandomBytesOfItsOwn() {
        String first = new String(cipher.payload(target(key()), "en", content("x")),
                StandardCharsets.UTF_8);
        String second = new String(cipher.payload(target(key()), "en", content("x")),
                StandardCharsets.UTF_8);
        assertNotEquals(first, second);
    }

    @Test
    void anotherKeyIdDoesNotOpenIt() throws Exception {
        String payload = new String(cipher.payload(target(key()), "en", content("x")),
                StandardCharsets.UTF_8);
        String id = JsonParser.parseString(payload).getAsJsonObject().get("k").getAsString();
        byte[] changed = payload.replace(id, "0".repeat(16)).getBytes(StandardCharsets.UTF_8);
        assertThrows(AEADBadTagException.class, () -> open(changed, key()));
    }

    @Test
    void whatIsNotKnownIsLeftOut() throws Exception {
        JsonObject opened = open(cipher.payload(target(key()), "en", new PushCipher.Content(
                "test", "Example Server", "Notifications work", new UUID(1, 2), null, null, null)),
                key());
        assertEquals(java.util.Set.of("type", "title", "body", "server"), opened.keySet());
    }

    /** With a part which shows where a character would have been cut. */
    @ParameterizedTest
    @ValueSource(strings = {"字", "👨‍👩‍👧‍👦", "é", "🇹🇼", "\u0001", "\""})
    void aLongBodyIsCutBetweenCharacters(String part) throws Exception {
        for (String body : new String[] {part.repeat(256), part.repeat(3000), "a" + part.repeat(3000)}) {
            byte[] payload = cipher.payload(target(key()), "zh-Hant", content(body));
            assertTrue(payload.length <= 4096, "" + payload.length);
            String cut = open(payload, key()).get("body").getAsString();
            if (cut.equals(body)) {
                continue;
            }
            assertTrue(cut.endsWith("…"), cut);
            String kept = cut.substring(0, cut.length() - 1);
            assertTrue(body.startsWith(kept));
            String whole = kept.startsWith("a") ? kept.substring(1) : kept;
            assertEquals(part.repeat(whole.length() / part.length()), whole);
            // No more was cut than needed: one more character would not have fit.
            assertTrue(payload.length > 4096 - 100, "" + payload.length);
        }
    }

    @Test
    void theLongestAdvancementFits() throws Exception {
        String body = "達成成就：" + "超級無敵長的成就名稱".repeat(200);
        byte[] payload = cipher.payload(target(key()), "zh-Hant", content(body));
        assertTrue(payload.length <= 4096, "" + payload.length);
    }

    /** Or cutting the body could not help. */
    @Test
    void everythingButTheBodyFitsAtItsLongest() throws Exception {
        for (String title : new String[] {"\u0001".repeat(5000), "字".repeat(5000), "🐉".repeat(5000)}) {
            byte[] payload = cipher.payload(target(key()), "zh-Hant", new PushCipher.Content(
                    "advancement", title, "", new UUID(-1, -1), new UUID(-1, -1), "f".repeat(64),
                    Long.MIN_VALUE));
            assertTrue(payload.length <= 4096, "" + payload.length);
            JsonObject opened = open(payload, key());
            assertEquals("", opened.get("body").getAsString());
            assertFalse(opened.get("title").getAsString().isEmpty());
        }
    }
}
