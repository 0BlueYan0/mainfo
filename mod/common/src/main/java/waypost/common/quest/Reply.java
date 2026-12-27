package waypost.common.quest;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.zip.GZIPOutputStream;

/**
 * The body of an answer, which many requests may send at once and nobody may change.
 *
 * @param gzip the same compressed, or null if it is too short to be worth it
 * @param etag of {@code json}, or null if the answer is not asked for again
 */
public record Reply(byte[] json, byte[] gzip, String etag) {
    private static final int WORTH_COMPRESSING = 1024;

    static Reply of(String content, boolean tagged) {
        byte[] json = content.getBytes(StandardCharsets.UTF_8);
        byte[] gzip = null;
        if (json.length > WORTH_COMPRESSING) {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream(json.length / 4);
            try (GZIPOutputStream out = new GZIPOutputStream(bytes)) {
                out.write(json);
            } catch (IOException e) {
                throw new UncheckedIOException(e); // nothing is written but memory
            }
            gzip = bytes.toByteArray();
        }
        String etag = null;
        if (tagged) {
            try {
                etag = "\"" + HexFormat.of()
                        .formatHex(MessageDigest.getInstance("SHA-256").digest(json)) + "\"";
            } catch (NoSuchAlgorithmException e) {
                throw new IllegalStateException(e); // every Java has SHA-256
            }
        }
        return new Reply(json, gzip, etag);
    }
}
