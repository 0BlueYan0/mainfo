package mainfo.common;

import java.io.IOException;
import java.io.Reader;
import java.net.URI;
import java.net.URISyntaxException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Optional;
import java.util.Properties;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * @param publicUrl     the address phones use, without a trailing slash; empty until the owner sets it
 * @param retentionDays how long events are kept; 0 keeps them forever
 * @param bluemapUrl    where BlueMap serves its web map, without a trailing slash; empty turns the
 *                      map off
 * @param downloadAssets whether the pictures and Chinese names of the game may be downloaded from
 *                      Mojang for the quests
 * @param apns           the key of the owner for the notifications of the iPhone
 * @param afkAfter       how long a player does nothing until that time counts as away
 */
public record MainfoConfig(
        String publicUrl, String bind, int port, int retentionDays, String bluemapUrl,
        boolean downloadAssets, Apns apns, Duration afkAfter) {
    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    private static final int AFK_MINUTES = 5;
    private static final MainfoConfig DEFAULTS = new MainfoConfig("", "127.0.0.1", 8765, 30, "http://127.0.0.1:8100");

    /**
     * As written in the settings. Whether it can be used is checked when the server starts.
     *
     * @param environment {@code production} or {@code sandbox}
     */
    public record Apns(
            String keyFile, String keyId, String teamId, String topic, String environment) {
        /** Nothing set, so only Bark. */
        public static final Apns NONE =
                new Apns("", "", "", "app.ccysoft.mainfo", "production");

        @Override
        public String toString() {
            // Someone may have pasted the key itself into one of them.
            return "Apns";
        }
    }

    /** With the usual time until a player is away. */
    public MainfoConfig(String publicUrl, String bind, int port, int retentionDays,
            String bluemapUrl, boolean downloadAssets, Apns apns) {
        this(publicUrl, bind, port, retentionDays, bluemapUrl, downloadAssets, apns,
                Duration.ofMinutes(AFK_MINUTES));
    }

    /** Without the key for Apple. */
    public MainfoConfig(String publicUrl, String bind, int port, int retentionDays,
            String bluemapUrl, boolean downloadAssets) {
        this(publicUrl, bind, port, retentionDays, bluemapUrl, downloadAssets, Apns.NONE);
    }

    /** Without downloading anything from Mojang. */
    public MainfoConfig(
            String publicUrl, String bind, int port, int retentionDays, String bluemapUrl) {
        this(publicUrl, bind, port, retentionDays, bluemapUrl, false);
    }

    private static final String TEMPLATE = """
            # The https:// address phones use to reach this server, for example https://mainfo.example.com
            # Pairing does not work until this is set.
            public-url=

            # Where Mainfo listens. Keep 127.0.0.1 when a tunnel or reverse proxy runs on this machine.
            bind=127.0.0.1
            port=8765

            # Events and private messages older than this many days are deleted. 0 keeps everything.
            retention-days=30

            # For the list of who has played the longest: a player who has not turned, used an open
            # container, switched the hotbar slot, chatted or run a command for this many minutes
            # counts as away, from 1 to 1440. A change only counts from then on.
            afk-minutes=5

            # The web map of BlueMap on this server, which Mainfo shows in the apps. BlueMap has no
            # login of its own, so it should only listen on 127.0.0.1. Leave empty to turn the map off.
            bluemap-url=http://127.0.0.1:8100

            # The pictures and Chinese names of items of Minecraft itself, for the quests of FTB Quests.
            # A server does not have them. Writing download here means that you agree to the Minecraft
            # EULA (https://aka.ms/MinecraftEULA). Mainfo then downloads the Chinese names and the game
            # file of this version (about 30 MB) from Mojang into mainfo/assets/. A game file BlueMap
            # downloaded is used as it is. Leave off to download nothing.
            minecraft-assets=off

            # Notifications of the iPhone, sent through Apple with a key of your Apple developer
            # account. Without the key file and both ids there are only those of Bark.
            # apns-key-file is the .p8 file, a path from the folder of the server or a full one.
            # Write a path of Windows with / as in C:/keys/AuthKey.p8, since \\ is lost here.
            # Never put the key into a folder or a pack which players get.
            apns-key-file=
            apns-key-id=
            apns-team-id=
            # Change these only for an app you have built yourself.
            apns-topic=app.ccysoft.mainfo
            apns-environment=production
            """;

    /**
     * Reads the settings, creating the file if it is missing. Never throws: a value that cannot be
     * used is logged and replaced, so a typo does not stop the game server. An unusable
     * {@code retention-days} becomes 0, because deleting too much cannot be undone.
     */
    public static MainfoConfig load(Path file) {
        Properties values = new Properties();
        try {
            if (Files.notExists(file)) {
                if (file.getParent() != null) {
                    Files.createDirectories(file.getParent());
                }
                Files.writeString(file, TEMPLATE);
            }
            try (Reader reader = Files.newBufferedReader(file)) {
                reader.mark(1);
                // Windows editors can add a byte order mark, which would become part of the first key.
                if (reader.read() != 0xFEFF) {
                    reader.reset();
                }
                values.load(reader);
            }
        } catch (IOException | IllegalArgumentException e) {
            LOG.error("Cannot read {}, using the default settings and keeping all events", file, e);
            return new MainfoConfig(
                    DEFAULTS.publicUrl, DEFAULTS.bind, DEFAULTS.port, 0, DEFAULTS.bluemapUrl);
        }
        String bind = values.getProperty("bind", DEFAULTS.bind).trim();
        if (bind.isEmpty()) {
            LOG.warn("bind is empty, using {}", DEFAULTS.bind);
            bind = DEFAULTS.bind;
        }
        return new MainfoConfig(
                values.getProperty("public-url", "").trim().replaceAll("/+$", ""),
                bind,
                number(values, "port", 1, 65535, DEFAULTS.port, DEFAULTS.port),
                number(values, "retention-days", 0, 36500, DEFAULTS.retentionDays, 0),
                blueMapAddress(values.getProperty("bluemap-url", DEFAULTS.bluemapUrl).trim()),
                download(values.getProperty("minecraft-assets", "off").trim()),
                new Apns(
                        values.getProperty("apns-key-file", "").trim(),
                        values.getProperty("apns-key-id", "").trim(),
                        values.getProperty("apns-team-id", "").trim(),
                        values.getProperty("apns-topic", Apns.NONE.topic).trim(),
                        values.getProperty("apns-environment", Apns.NONE.environment).trim()),
                Duration.ofMinutes(
                        number(values, "afk-minutes", 1, 1440, AFK_MINUTES, AFK_MINUTES)));
    }

    private static boolean download(String value) {
        if (value.equalsIgnoreCase("download")) {
            return true;
        }
        if (!value.isEmpty() && !value.equalsIgnoreCase("off")) {
            LOG.warn("minecraft-assets must be off or download, using off");
        }
        return false;
    }

    /** The address without trailing slashes, or empty if it cannot be used. */
    private static String blueMapAddress(String url) {
        if (url.isEmpty()) {
            return "";
        }
        try {
            URI uri = new URI(url);
            if (("http".equalsIgnoreCase(uri.getScheme())
                            || "https".equalsIgnoreCase(uri.getScheme()))
                    && uri.getHost() != null
                    && uri.getPort() <= 65535
                    && uri.getRawUserInfo() == null
                    && uri.getRawQuery() == null
                    && uri.getRawFragment() == null) {
                return url.replaceAll("/+$", "");
            }
        } catch (URISyntaxException e) {
            // Reported below.
        }
        // Without the value, which could hold a password.
        LOG.warn("bluemap-url must be an http:// or https:// address, the map is off");
        return "";
    }

    /** Says what the owner has to change before phones can pair, or nothing if they can. */
    public Optional<String> pairingProblem() {
        return isUsableAddress(publicUrl)
                ? Optional.empty()
                : Optional.of("Set public-url in the Mainfo settings to an https:// address");
    }

    private static boolean isUsableAddress(String url) {
        try {
            URI uri = new URI(url);
            return "https".equalsIgnoreCase(uri.getScheme())
                    && uri.getHost() != null
                    && uri.getPort() <= 65535
                    && uri.getRawUserInfo() == null
                    && uri.getRawQuery() == null
                    && uri.getRawFragment() == null;
        } catch (URISyntaxException e) {
            return false;
        }
    }

    private static int number(
            Properties values, String name, int min, int max, int ifMissing, int ifUnusable) {
        String value = values.getProperty(name);
        if (value == null) {
            return ifMissing;
        }
        try {
            int number = Integer.parseInt(value.trim());
            if (number >= min && number <= max) {
                return number;
            }
        } catch (NumberFormatException e) {
            // Reported below together with numbers out of range.
        }
        LOG.warn("{} must be a number from {} to {}, using {}", name, min, max, ifUnusable);
        return ifUnusable;
    }
}
