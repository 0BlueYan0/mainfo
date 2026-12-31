package mainfo.common.playtime;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.google.gson.JsonPrimitive;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryIteratorException;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/** The total play time which the game itself keeps for every player, in ticks. */
final class OldTimes {
    private static final Logger LOG = LoggerFactory.getLogger("Mainfo");
    private static final String SUFFIX = ".json";
    /** A file of the game is far smaller, and reading a huge one could take all the memory. */
    private static final long LARGEST = 16 * 1024 * 1024;

    private OldTimes() {}

    /** Every file that can be read. The game may be writing one of them just now. */
    static Map<UUID, Integer> read(Path statsFolder) {
        Map<UUID, Integer> ticks = new LinkedHashMap<>();
        int skipped = 0;
        try (DirectoryStream<Path> files = Files.newDirectoryStream(statsFolder)) {
            for (Path file : files) {
                String name = file.getFileName().toString();
                if (!name.endsWith(SUFFIX)) {
                    continue;
                }
                try {
                    UUID player = uuid(name.substring(0, name.length() - SUFFIX.length()));
                    if (Files.size(file) > LARGEST) {
                        skipped++;
                        continue;
                    }
                    ticks.put(player, ticks(Files.readAllBytes(file)));
                } catch (IOException | RuntimeException | StackOverflowError e) {
                    skipped++;
                }
            }
        } catch (NoSuchFileException e) {
            return ticks; // nobody has played yet
        } catch (IOException | DirectoryIteratorException e) {
            LOG.warn("Cannot list {}, the play time from before is not complete", statsFolder, e);
        }
        if (skipped > 0) {
            LOG.warn("Cannot read {} files in {}, their play time from before is left out for now",
                    skipped, statsFolder);
        }
        return ticks;
    }

    /** Whose files are there, whether or not they can be read. */
    static Set<UUID> players(Path statsFolder) {
        Set<UUID> players = new LinkedHashSet<>();
        try (DirectoryStream<Path> files = Files.newDirectoryStream(statsFolder, "*" + SUFFIX)) {
            for (Path file : files) {
                String name = file.getFileName().toString();
                try {
                    players.add(uuid(name.substring(0, name.length() - SUFFIX.length())));
                } catch (IllegalArgumentException e) {
                    // Not of the game.
                }
            }
        } catch (IOException | DirectoryIteratorException e) {
            // Reported when the files are read, unless nobody has played yet.
        }
        return players;
    }

    /** {@link UUID#fromString} also accepts shortened forms. */
    static UUID uuid(String text) {
        UUID uuid = UUID.fromString(text);
        if (!uuid.toString().equalsIgnoreCase(text)) {
            throw new IllegalArgumentException("not a uuid");
        }
        return uuid;
    }

    /** A player without the statistic has not played a tick. */
    private static int ticks(byte[] content) {
        JsonElement value = JsonParser.parseString(new String(content, StandardCharsets.UTF_8));
        for (String key : new String[] {"stats", "minecraft:custom", "minecraft:play_time"}) {
            JsonObject object = value.getAsJsonObject();
            value = object.get(key);
            if (value == null) {
                return 0;
            }
        }
        JsonPrimitive number = value.getAsJsonPrimitive();
        if (!number.isNumber()) {
            throw new IllegalArgumentException("not a number");
        }
        // Not getAsInt, which cuts fractions and wraps numbers that do not fit.
        int ticks = Integer.parseInt(number.getAsString());
        if (ticks < 0) {
            throw new IllegalArgumentException("negative");
        }
        return ticks;
    }
}
