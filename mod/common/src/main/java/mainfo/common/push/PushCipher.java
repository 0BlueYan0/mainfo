package mainfo.common.push;

import com.google.gson.JsonObject;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Base64;
import java.util.HexFormat;
import java.util.List;
import java.util.UUID;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * Makes what is sent to Apple: an alert which says nothing, and the content sealed with AES-256-GCM
 * under the key of the phone.
 */
final class PushCipher {
    /** What Apple takes at most. */
    private static final int MAX_BYTES = 4096;
    private static final int NONCE = 12;
    private static final int TAG = 16;
    /** In code points. With it everything but the body always fits. */
    private static final int MAX_TITLE = 100;
    /** A character as it is seen, which can be many code points. */
    private static final Pattern CHARACTER = Pattern.compile("\\X");

    /**
     * @param player null for a test
     * @param skin   null if it is not known
     * @param seq    of the event, null for a test
     */
    record Content(String type, String title, String body, UUID server, UUID player, String skin,
            Long seq) {
        private String json(String cutTitle, String cutBody) {
            JsonObject json = new JsonObject();
            json.addProperty("type", type);
            json.addProperty("title", cutTitle);
            json.addProperty("body", cutBody);
            json.addProperty("server", server.toString());
            if (player != null) {
                json.addProperty("player", player.toString());
            }
            if (skin != null) {
                json.addProperty("skin", skin);
            }
            if (seq != null) {
                json.addProperty("seq", seq);
            }
            return json.toString();
        }

        @Override
        public String toString() {
            // Title and body can be a private message.
            return "Content[type=" + type + "]";
        }
    }

    private final SecureRandom random;

    PushCipher(SecureRandom random) {
        this.random = random;
    }

    /** With new random bytes every time, so that a key never seals two messages with the same. */
    byte[] payload(PushTarget.Apple target, String language, Content content) {
        byte[] key = target.keyBytes();
        String keyId = keyId(key);
        String alert = language.equals("zh-Hant") ? "有新的通知" : "New notification";
        // Base64 makes 4 bytes of 3.
        int room = (MAX_BYTES - outside(alert, keyId, "").length) / 4 * 3 - NONCE - TAG;
        byte[] nonce = new byte[NONCE];
        random.nextBytes(nonce);
        try {
            Cipher aes = Cipher.getInstance("AES/GCM/NoPadding");
            aes.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"),
                    new GCMParameterSpec(TAG * 8, nonce));
            aes.updateAAD(keyId.getBytes(StandardCharsets.US_ASCII));
            byte[] sealed = aes.doFinal(fitted(content, room));
            byte[] combined = new byte[NONCE + sealed.length];
            System.arraycopy(nonce, 0, combined, 0, NONCE);
            System.arraycopy(sealed, 0, combined, NONCE, sealed.length);
            return outside(alert, keyId, Base64.getEncoder().encodeToString(combined));
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException("Cannot seal a notification", e);
        }
    }

    /** The phone works it out from its key, so it does not have to be told. */
    static String keyId(byte[] key) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(key), 0, 8);
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }

    private static byte[] outside(String alert, String keyId, String sealed) {
        JsonObject text = new JsonObject();
        text.addProperty("title", "Mainfo");
        text.addProperty("body", alert);
        JsonObject aps = new JsonObject();
        aps.add("alert", text);
        aps.addProperty("sound", "default");
        aps.addProperty("mutable-content", 1);
        JsonObject json = new JsonObject();
        json.add("aps", aps);
        json.addProperty("k", keyId);
        json.addProperty("c", sealed);
        return json.toString().getBytes(StandardCharsets.UTF_8);
    }

    /** The content as JSON in at most so many bytes, with the body cut between two characters. */
    private static byte[] fitted(Content content, int room) {
        String title = content.title();
        if (title.codePointCount(0, title.length()) > MAX_TITLE) {
            title = title.substring(0, title.offsetByCodePoints(0, MAX_TITLE)) + "…";
        }
        String body = content.body();
        byte[] json = content.json(title, body).getBytes(StandardCharsets.UTF_8);
        if (json.length <= room) {
            return json;
        }
        List<Integer> ends = new ArrayList<>();
        ends.add(0);
        Matcher character = CHARACTER.matcher(body);
        while (character.find()) {
            ends.add(character.end());
        }
        // The longest beginning that fits.
        int low = 0;
        int high = ends.size() - 1;
        while (low < high) {
            int middle = (low + high + 1) / 2;
            String cut = body.substring(0, ends.get(middle)) + "…";
            if (content.json(title, cut).getBytes(StandardCharsets.UTF_8).length <= room) {
                low = middle;
            } else {
                high = middle - 1;
            }
        }
        String cut = body.isEmpty() ? "" : body.substring(0, ends.get(low)) + "…";
        return content.json(title, cut).getBytes(StandardCharsets.UTF_8);
    }
}
