package waypost.common.quest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import org.junit.jupiter.api.Assertions;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;

/**
 * Every description of real modpacks through {@link RichText}. Their texts are not ours to publish,
 * so this only runs where {@code WAYPOST_QUEST_DIRS} names their {@code config/ftbquests} folders,
 * separated by semicolons.
 */
@EnabledIfEnvironmentVariable(named = "WAYPOST_QUEST_DIRS", matches = ".+")
class RealDescriptionsTest {
    private static final Pattern FIELD =
            Pattern.compile("(quest_desc|description|quest_subtitle|subtitle)\\s*:\\s*(?=[\\[\"])");
    private static final Pattern CODE = Pattern.compile("§|&[0-9a-fk-or]");

    @Test
    void nothingBreaksAndNoCodeIsLeft() throws IOException {
        for (String dir : System.getenv("WAYPOST_QUEST_DIRS").split(";")) {
            List<List<String>> texts = new ArrayList<>();
            try (Stream<Path> files = Files.walk(Path.of(dir))) {
                for (Path file : files.filter(f -> f.toString().endsWith(".snbt")).toList()) {
                    read(Files.readString(file, StandardCharsets.UTF_8), texts);
                }
            }
            int paragraphs = 0;
            List<String> left = new ArrayList<>();
            long start = System.nanoTime();
            for (List<String> text : texts) {
                List<RichText.Paragraph> parsed = Assertions.assertTimeoutPreemptively(
                        Duration.ofSeconds(60), () -> RichText.parse(text, key -> null));
                paragraphs += parsed.size();
                boolean escaped = text.stream().anyMatch(line -> line.contains("\\&"));
                for (RichText.Paragraph paragraph : parsed) {
                    for (RichText.Run run : paragraph.runs()) {
                        if (!escaped && CODE.matcher(run.t()).find()) {
                            left.add(run.t());
                        }
                    }
                }
            }
            System.out.printf("%s: %d texts, %d paragraphs, %d runs with codes, %d ms%n", dir,
                    texts.size(), paragraphs, left.size(), (System.nanoTime() - start) / 1_000_000);
            assertFalse(texts.isEmpty(), dir);
            assertEquals(List.of(), left.stream().limit(20).toList(), dir);
        }
    }

    /** Takes the strings of the fields with text, each field as one text. */
    private static void read(String snbt, List<List<String>> texts) {
        Matcher field = FIELD.matcher(snbt);
        while (field.find()) {
            List<String> lines = new ArrayList<>();
            boolean list = snbt.charAt(field.end()) == '[';
            for (int i = field.end() + (list ? 1 : 0); i < snbt.length(); i++) {
                char c = snbt.charAt(i);
                if (c == ']' && list) {
                    break;
                }
                if (c != '"') {
                    continue;
                }
                StringBuilder line = new StringBuilder();
                for (i++; i < snbt.length() && snbt.charAt(i) != '"'; i++) {
                    if (snbt.charAt(i) == '\\' && i + 1 < snbt.length()
                            && "\\\"'".indexOf(snbt.charAt(i + 1)) >= 0) {
                        i++;
                    }
                    line.append(snbt.charAt(i));
                }
                lines.add(line.toString());
                if (!list) {
                    break;
                }
            }
            texts.add(lines);
        }
    }
}
