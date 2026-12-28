package mainfo.common.push;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Base64;
import java.util.HexFormat;
import java.util.Locale;
import java.util.Optional;
import java.util.regex.Pattern;

/**
 * Where the notifications of a device go. All of it lets somebody send to the phone or read what is
 * sent there, so none of it is printed. Two are equal only if every part is.
 */
public sealed interface PushTarget {
    String BARK = "bark";
    String APNS = "apns";

    /** The name of the way of sending in the protocol. */
    String method();

    /** @param url as {@link BarkClient#address} makes it */
    record Bark(String url) implements PushTarget {
        @Override
        public String method() {
            return BARK;
        }

        @Override
        public String toString() {
            return "Bark";
        }
    }

    /**
     * @param token the device token of Apple, in lowercase hex
     * @param key   32 bytes in Base64, with which the app opens what is sent to it
     */
    record Apple(String token, String key) implements PushTarget {
        private static final Pattern TOKEN = Pattern.compile("(?:[0-9a-fA-F]{2}){32,100}");

        /** Empty if either of them cannot be used. */
        public static Optional<Apple> of(String token, String key) {
            if (!TOKEN.matcher(token).matches()) {
                return Optional.empty();
            }
            try {
                byte[] bytes = Base64.getDecoder().decode(key);
                // The decoder also takes forms without padding, which are not standard.
                if (bytes.length != 32 || !Base64.getEncoder().encodeToString(bytes).equals(key)) {
                    return Optional.empty();
                }
            } catch (IllegalArgumentException e) {
                return Optional.empty();
            }
            return Optional.of(new Apple(token.toLowerCase(Locale.ROOT), key));
        }

        /** By which the app sees whether the server has its current token. */
        public String tokenHash() {
            try {
                return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                        .digest(token.getBytes(StandardCharsets.US_ASCII)));
            } catch (NoSuchAlgorithmException e) {
                throw new IllegalStateException(e);
            }
        }

        byte[] keyBytes() {
            return Base64.getDecoder().decode(key);
        }

        @Override
        public String method() {
            return APNS;
        }

        @Override
        public String toString() {
            return "Apple";
        }
    }
}
