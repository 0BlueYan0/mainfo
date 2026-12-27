package waypost.common.quest;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.Map;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/** The Traditional Chinese of the mods and of the game, by translation key. */
final class ItemNames {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final String FILE = "lang/zh_tw.json";
    private static final int MAX_FILE = 8 * 1024 * 1024;
    /** Longer ones are not names. */
    private static final int MAX_VALUE = 2_000;

    private ItemNames() {}

    /** @param game the file of Mojang, or null. What a mod says counts more. */
    static Map<String, String> read(AssetFiles assets, byte[] game) {
        Map<String, String> names = new HashMap<>();
        add(names, game, "the game");
        for (String namespace : assets.namespaces()) {
            for (Path file : assets.all(namespace, FILE)) {
                add(names, AssetFiles.content(file, MAX_FILE), namespace);
            }
        }
        return names;
    }

    private static void add(Map<String, String> names, byte[] content, String from) {
        if (content == null) {
            return;
        }
        try {
            String json = new String(content, StandardCharsets.UTF_8);
            if (json.startsWith("\uFEFF")) {
                json = json.substring(1);
            }
            if (RichText.tooDeep(json)) {
                throw new IllegalArgumentException("nested too deeply");
            }
            // Lenient, as the game is: some mods have comments or single quotes.
            JsonObject object = JsonParser.parseString(json).getAsJsonObject();
            for (Map.Entry<String, JsonElement> entry : object.entrySet()) {
                JsonElement value = entry.getValue();
                if (value.isJsonPrimitive() && value.getAsJsonPrimitive().isString()
                        && value.getAsString().length() <= MAX_VALUE) {
                    names.put(entry.getKey(), value.getAsString());
                }
            }
        } catch (RuntimeException | StackOverflowError e) {
            LOG.debug("Cannot read the translations of {}", from, e);
        }
    }
}
