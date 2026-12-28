package mainfo.common.push;

import com.google.gson.JsonObject;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.security.AlgorithmParameters;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.interfaces.ECPrivateKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECParameterSpec;
import java.security.spec.PKCS8EncodedKeySpec;
import java.util.Base64;
import java.util.Optional;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import mainfo.common.MainfoConfig;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/** The key of the owner, with which the server says to Apple who it is. */
public final class ApnsKey {
    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    private static final int MAX_FILE = 16 * 1024;
    private static final Pattern PEM = Pattern.compile(
            "\\s*-----BEGIN PRIVATE KEY-----([A-Za-z0-9+/=\\s]+)-----END PRIVATE KEY-----\\s*");
    private static final Pattern ID = Pattern.compile("[A-Z0-9]{10}");
    private static final Pattern TOPIC = Pattern.compile("[A-Za-z0-9.-]{1,155}");

    private final PrivateKey key;
    private final String keyId;
    private final String teamId;

    ApnsKey(PrivateKey key, String keyId, String teamId) {
        this.key = key;
        this.keyId = keyId;
        this.teamId = teamId;
    }

    /** Says which setting is wrong. Never with a value: some paste the key into one of them. */
    private static final class Unusable extends Exception {
        private static final long serialVersionUID = 1;

        Unusable(String message) {
            super(message);
        }
    }

    /**
     * Empty without any of the three settings of the key, which says nothing, and if anything is
     * wrong, which is logged. Never throws.
     *
     * @param folder where a relative path of the key starts
     */
    public static Optional<ApnsKey> load(MainfoConfig.Apns settings, Path folder) {
        if (settings.keyFile().isEmpty() && settings.keyId().isEmpty()
                && settings.teamId().isEmpty()) {
            return Optional.empty();
        }
        try {
            require(!settings.keyFile().isEmpty(), "apns-key-file is not set");
            require(!settings.keyId().isEmpty(), "apns-key-id is not set");
            require(!settings.teamId().isEmpty(), "apns-team-id is not set");
            require(ID.matcher(settings.keyId()).matches(),
                    "apns-key-id must be 10 capital letters and digits");
            require(ID.matcher(settings.teamId()).matches(),
                    "apns-team-id must be 10 capital letters and digits");
            require(TOPIC.matcher(settings.topic()).matches(),
                    "apns-topic must be the bundle id of the app");
            require(settings.environment().equals("production")
                            || settings.environment().equals("sandbox"),
                    "apns-environment must be production or sandbox");
            ApnsKey key = new ApnsKey(read(settings.keyFile(), folder),
                    settings.keyId(), settings.teamId());
            // Found now, not with the first notification.
            key.providerToken(0);
            return Optional.of(key);
        } catch (Unusable e) {
            LOG.error("Notifications of the iPhone are off: {}", e.getMessage());
        } catch (RuntimeException e) {
            LOG.error("Notifications of the iPhone are off: apns-key-file cannot be used ({})",
                    e.getClass().getSimpleName());
        }
        return Optional.empty();
    }

    private static void require(boolean right, String problem) throws Unusable {
        if (!right) {
            throw new Unusable(problem);
        }
    }

    private static PrivateKey read(String name, Path folder) throws Unusable {
        byte[] bytes;
        // Without the messages of the exceptions, which quote the path.
        try {
            Path file = folder.resolve(name);
            if (!Files.isRegularFile(file)) {
                throw new Unusable(Files.exists(file)
                        ? "apns-key-file is not a file" : "apns-key-file does not exist");
            }
            try (InputStream in = Files.newInputStream(file)) {
                bytes = in.readNBytes(MAX_FILE + 1);
            }
        } catch (NoSuchFileException e) {
            throw new Unusable("apns-key-file does not exist");
        } catch (IOException | RuntimeException e) {
            throw new Unusable("apns-key-file cannot be read");
        }
        require(bytes.length <= MAX_FILE, "apns-key-file is larger than 16 KB");
        String text = new String(bytes, StandardCharsets.UTF_8);
        // Editors of Windows can add a byte order mark.
        Matcher pem = PEM.matcher(text.startsWith("\uFEFF") ? text.substring(1) : text);
        require(pem.matches(), "apns-key-file is not a .p8 key of Apple");
        try {
            PrivateKey key = KeyFactory.getInstance("EC").generatePrivate(new PKCS8EncodedKeySpec(
                    Base64.getMimeDecoder().decode(pem.group(1).strip())));
            require(key instanceof ECPrivateKey ec && isP256(ec.getParams()),
                    "apns-key-file is not a P-256 key");
            return key;
        } catch (GeneralSecurityException | IllegalArgumentException e) {
            throw new Unusable("apns-key-file is not a P-256 key");
        }
    }

    private static boolean isP256(ECParameterSpec params) throws GeneralSecurityException {
        AlgorithmParameters named = AlgorithmParameters.getInstance("EC");
        named.init(new ECGenParameterSpec("secp256r1"));
        ECParameterSpec p256 = named.getParameterSpec(ECParameterSpec.class);
        return params.getCurve().equals(p256.getCurve())
                && params.getGenerator().equals(p256.getGenerator())
                && params.getOrder().equals(p256.getOrder())
                && params.getCofactor() == p256.getCofactor();
    }

    /** The JWT which Apple asks for, signed with ES256. */
    String providerToken(long issuedAtSeconds) {
        JsonObject header = new JsonObject();
        header.addProperty("alg", "ES256");
        header.addProperty("kid", keyId);
        JsonObject claims = new JsonObject();
        claims.addProperty("iss", teamId);
        claims.addProperty("iat", issuedAtSeconds);
        String signed = base64(header.toString().getBytes(StandardCharsets.UTF_8))
                + "." + base64(claims.toString().getBytes(StandardCharsets.UTF_8));
        try {
            Signature signature = Signature.getInstance("SHA256withECDSAinP1363Format");
            signature.initSign(key);
            signature.update(signed.getBytes(StandardCharsets.US_ASCII));
            return signed + "." + base64(signature.sign());
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException("Cannot sign with the key", e);
        }
    }

    private static String base64(byte[] bytes) {
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
    }

    @Override
    public String toString() {
        return "ApnsKey";
    }
}
