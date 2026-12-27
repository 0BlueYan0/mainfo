package waypost.common.quest;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.TypeAdapter;
import com.google.gson.stream.JsonReader;
import com.google.gson.stream.JsonToken;
import java.io.IOException;
import java.io.StringReader;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Function;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Takes the text of FTB Quests apart, so that the apps need not know the codes of the game. It reads
 * them the way {@code TextComponentParser} of FTB Library does: {@code \n} written out breaks the
 * line, a backslash keeps the next character, and a new color does not end bold.
 */
final class RichText {
    /** A %s, a %2$s or a percent sign in a translation. */
    private static final Pattern PLACEHOLDER = Pattern.compile("%%|%(?:([0-9]{1,3})\\$)?s");
    /** The longest real description has about 9,200 characters. */
    private static final int MAX_CHARS = 20_000;
    private static final int MAX_PARAGRAPHS = 500;
    private static final int MAX_RUNS = 2_000;
    private static final int MAX_DEPTH = 16;
    private static final int MAX_TITLE = 256;
    /** More than could ever be shown, even if almost all of it were codes. */
    private static final int MAX_INPUT = 4 * MAX_CHARS;
    private static final String PAGE_BREAK = "{@pagebreak}";
    private static final String IMAGE = "{image:";
    private static final TypeAdapter<JsonElement> JSON = new Gson().getAdapter(JsonElement.class);

    /** In the order of the codes 0 to f. */
    private static final String[] COLORS = {
        "black", "dark_blue", "dark_green", "dark_aqua", "dark_red", "dark_purple", "gold", "gray",
        "dark_gray", "blue", "green", "aqua", "red", "light_purple", "yellow", "white"};
    private static final int[] RGB = {
        0x000000, 0x0000AA, 0x00AA00, 0x00AAAA, 0xAA0000, 0xAA00AA, 0xFFAA00, 0xAAAAAA,
        0x555555, 0x5555FF, 0x55FF55, 0x55FFFF, 0xFF5555, 0xFF55FF, 0xFFFF55, 0xFFFFFF};

    /** @param c one of the 16 color names of the game, or null */
    record Run(String t, String c, boolean b, boolean i) {}

    record Paragraph(List<Run> runs, boolean divider) {}

    private record Style(String color, boolean bold, boolean italic) {
        static final Style PLAIN = new Style(null, false, false);
    }

    private final Function<String, String> translations;
    private final List<Paragraph> paragraphs = new ArrayList<>();
    private final StringBuilder text = new StringBuilder();
    private List<Run> runs = new ArrayList<>();
    private Style style = Style.PLAIN;
    private int characters;
    private int runCount;

    private RichText(Function<String, String> translations) {
        this.translations = translations;
    }

    /**
     * @param lines        the description of a quest
     * @param translations from a translation key to its text, or null
     */
    static List<Paragraph> parse(List<String> lines, Function<String, String> translations) {
        RichText out = new RichText(translations);
        int input = 0;
        for (String line : lines) {
            if (out.isFull() || input >= MAX_INPUT) {
                break;
            }
            String kept = line.length() > MAX_INPUT - input
                    ? line.substring(0, MAX_INPUT - input) : line;
            input += kept.length() + 1;
            out.line(kept);
            out.endParagraph();
        }
        int last = out.paragraphs.size() - 1;
        if (last >= 0 && out.paragraphs.get(last).divider()) {
            out.paragraphs.remove(last);
        }
        return out.paragraphs;
    }

    /** A title without codes, or null if nothing is left of it. */
    static String plain(String title) {
        if (title == null) {
            return null;
        }
        StringBuilder plain = new StringBuilder();
        for (Paragraph paragraph : parse(List.of(title), key -> null)) {
            if (!plain.isEmpty() && !paragraph.divider()) {
                plain.append(' ');
            }
            paragraph.runs().forEach(run -> plain.append(run.t()));
        }
        String result = cut(plain.toString().strip(), MAX_TITLE);
        return result.isEmpty() ? null : result;
    }

    private static String cut(String text, int length) {
        if (text.length() <= length) {
            return text;
        }
        // Not between the two halves of a character.
        return text.substring(0, Character.isHighSurrogate(text.charAt(length - 1))
                ? length - 1 : length);
    }

    private boolean isFull() {
        return characters >= MAX_CHARS || runCount >= MAX_RUNS || paragraphs.size() >= MAX_PARAGRAPHS;
    }

    private void line(String line) {
        style = Style.PLAIN;
        String trimmed = line.strip();
        if (trimmed.equals(PAGE_BREAK)) {
            divider();
            return;
        }
        JsonElement component = component(trimmed);
        if (component != null) {
            component(component, Style.PLAIN, 0);
        } else {
            legacy(line);
        }
    }

    private void legacy(String line) {
        String s = line.replace("\\n", "\n");
        // Like the game, which leaves a line without any code as it is, backslashes included.
        boolean coded = s.indexOf('&') >= 0 || s.indexOf('\u00a7') >= 0 || s.indexOf('{') >= 0;
        // Found once, or a line full of unfinished pictures would be searched over and over.
        int closing = s.indexOf('}');
        for (int i = 0; i < s.length() && !isFull(); i++) {
            char c = s.charAt(i);
            if (c == '\n') {
                endParagraph();
            } else if (c == '\\' && coded) {
                if (i + 1 < s.length() && s.charAt(i + 1) != '\n') {
                    // An escaped section sign would still be a code for whoever shows the text.
                    if (s.charAt(++i) != '\u00a7') {
                        append(s.charAt(i));
                    }
                }
            } else if (c == '&' || c == '\u00a7') {
                i = code(s, i);
            } else if (c == '{' && (s.startsWith(IMAGE, i) || s.startsWith(PAGE_BREAK, i))) {
                if (closing >= 0 && closing < i) {
                    closing = s.indexOf('}', i);
                }
                if (closing < 0) {
                    append(c);
                } else {
                    if (s.startsWith(PAGE_BREAK, i)) {
                        endParagraph();
                        divider();
                    }
                    i = closing;
                }
            } else {
                append(c);
            }
        }
    }

    /** Takes the code that starts at {@code at} and returns where it ends. */
    private int code(String s, int at) {
        char marker = s.charAt(at);
        if (at + 1 >= s.length()) {
            if (marker == '&') {
                append(marker);
            }
            return at;
        }
        char code = s.charAt(at + 1);
        if (code == '#' && at + 8 <= s.length()) {
            int rgb = hex(s, at + 2);
            if (rgb >= 0) {
                setStyle(new Style(nearest(rgb), style.bold(), style.italic()));
                return at + 7;
            }
        }
        int color = Character.digit(code, 16);
        char format = Character.toLowerCase(code);
        if (color >= 0) {
            setStyle(new Style(COLORS[color], style.bold(), style.italic()));
        } else if (format == 'l') {
            setStyle(new Style(style.color(), true, style.italic()));
        } else if (format == 'o') {
            setStyle(new Style(style.color(), style.bold(), true));
        } else if (format == 'r') {
            setStyle(Style.PLAIN);
        } else if ("kmnz".indexOf(format) < 0 && marker == '&') {
            // Text such as "Tom & Jerry", which the game would report as a mistake.
            append(marker);
            return at;
        }
        return code == '\n' ? at : at + 1;
    }

    private static int hex(String s, int from) {
        int value = 0;
        for (int i = from; i < from + 6; i++) {
            int digit = Character.digit(s.charAt(i), 16);
            if (digit < 0) {
                return -1;
            }
            value = value * 16 + digit;
        }
        return value;
    }

    private static String nearest(int rgb) {
        int best = 0;
        int bestDistance = Integer.MAX_VALUE;
        for (int i = 0; i < RGB.length; i++) {
            int red = (rgb >> 16) - (RGB[i] >> 16);
            int green = (rgb >> 8 & 0xFF) - (RGB[i] >> 8 & 0xFF);
            int blue = (rgb & 0xFF) - (RGB[i] & 0xFF);
            int distance = red * red + green * green + blue * blue;
            if (distance < bestDistance) {
                best = i;
                bestDistance = distance;
            }
        }
        return COLORS[best];
    }

    /** The line as a JSON text component, or null if it is ordinary text. */
    private static JsonElement component(String line) {
        if (!(line.startsWith("{") && line.endsWith("}")
                || line.startsWith("[") && line.endsWith("]")) || tooDeep(line)) {
            return null;
        }
        try {
            JsonReader reader = new JsonReader(new StringReader(line));
            reader.setLenient(false);
            JsonElement value = JSON.read(reader);
            if (reader.peek() != JsonToken.END_DOCUMENT) {
                return null;
            }
            if (value.isJsonObject()) {
                JsonObject object = value.getAsJsonObject();
                return object.has("text") || object.has("translate") || object.has("extra")
                        ? value : null;
            }
            return value;
        } catch (IOException | RuntimeException e) {
            return null;
        }
    }

    /** Gson reads nested values by recursion, so the depth is checked before it gets them. */
    static boolean tooDeep(String json) {
        int depth = 0;
        boolean quoted = false;
        for (int i = 0; i < json.length(); i++) {
            char c = json.charAt(i);
            if (quoted) {
                if (c == '\\') {
                    i++;
                } else if (c == '"') {
                    quoted = false;
                }
            } else if (c == '"') {
                quoted = true;
            } else if (c == '[' || c == '{') {
                if (++depth > MAX_DEPTH) {
                    return true;
                }
            } else if (c == ']' || c == '}') {
                depth--;
            }
        }
        return false;
    }

    private void component(JsonElement element, Style parent, int depth) {
        if (depth > MAX_DEPTH || isFull()) {
            return;
        }
        if (element.isJsonPrimitive()) {
            styled(element.getAsString(), parent);
        } else if (element.isJsonArray()) {
            // As in the game, the first one is the parent of the others.
            Style inherited = parent;
            JsonArray array = element.getAsJsonArray();
            for (int i = 0; i < array.size() && !isFull(); i++) {
                component(array.get(i), inherited, depth + 1);
                if (i == 0 && array.get(0).isJsonObject()) {
                    inherited = style(array.get(0).getAsJsonObject(), parent);
                }
            }
        } else if (element.isJsonObject()) {
            JsonObject object = element.getAsJsonObject();
            Style own = style(object, parent);
            String content = string(object, "text");
            String key = string(object, "translate");
            if (content == null && key != null) {
                content = translated(key, object);
            }
            if (content != null) {
                styled(content, own);
            }
            JsonElement extra = object.get("extra");
            if (extra != null && extra.isJsonArray()) {
                extra.getAsJsonArray().forEach(child -> component(child, own, depth + 1));
            }
        }
    }

    /** A string of a component can carry codes of its own. */
    private void styled(String content, Style inherited) {
        setStyle(inherited);
        legacy(cut(content, MAX_INPUT));
    }

    private String translated(String key, JsonObject object) {
        String template = translations.apply(key);
        if (template == null) {
            template = string(object, "fallback");
        }
        if (template == null) {
            return key;
        }
        JsonElement with = object.get("with");
        if (with == null || !with.isJsonArray()) {
            return template;
        }
        StringBuilder result = new StringBuilder();
        int next = 0;
        Matcher placeholder = PLACEHOLDER.matcher(template);
        int end = 0;
        while (result.length() < MAX_CHARS && placeholder.find()) {
            result.append(template, end, placeholder.start());
            end = placeholder.end();
            if (placeholder.group().equals("%%")) {
                result.append('%');
                continue;
            }
            // %s takes the next one, %2$s the one it names.
            int index = placeholder.group(1) == null
                    ? next++ : Integer.parseInt(placeholder.group(1)) - 1;
            if (index < 0 || index >= with.getAsJsonArray().size()) {
                result.append(placeholder.group());
                continue;
            }
            JsonElement argument = with.getAsJsonArray().get(index);
            if (argument.isJsonPrimitive()) {
                result.append(cut(argument.getAsString(), MAX_TITLE));
            }
        }
        if (result.length() < MAX_CHARS) {
            result.append(template, end, template.length());
        }
        return result.toString();
    }

    private static Style style(JsonObject object, Style parent) {
        String color = parent.color();
        String named = string(object, "color");
        if (named != null) {
            if (named.length() == 7 && named.charAt(0) == '#') {
                int rgb = hex(named, 1);
                color = rgb >= 0 ? nearest(rgb) : color;
            } else if (List.of(COLORS).contains(named)) {
                color = named;
            }
        }
        String bold = string(object, "bold");
        String italic = string(object, "italic");
        return new Style(color, bold == null ? parent.bold() : Boolean.parseBoolean(bold),
                italic == null ? parent.italic() : Boolean.parseBoolean(italic));
    }

    private static String string(JsonObject object, String name) {
        JsonElement value = object.get(name);
        return value != null && value.isJsonPrimitive() ? value.getAsString() : null;
    }

    private void append(char c) {
        if (c == '\t') {
            c = ' ';
        }
        if (Character.isISOControl(c) || characters >= MAX_CHARS) {
            return;
        }
        text.append(c);
        characters++;
    }

    private void setStyle(Style next) {
        if (!next.equals(style)) {
            endRun();
            style = next;
        }
    }

    private void endRun() {
        if (text.isEmpty() || runCount >= MAX_RUNS) {
            text.setLength(0);
            return;
        }
        String content = text.toString();
        text.setLength(0);
        Run last = runs.isEmpty() ? null : runs.get(runs.size() - 1);
        if (last != null && new Style(last.c(), last.b(), last.i()).equals(style)) {
            runs.set(runs.size() - 1,
                    new Run(last.t() + content, style.color(), style.bold(), style.italic()));
        } else {
            runs.add(new Run(content, style.color(), style.bold(), style.italic()));
            runCount++;
        }
    }

    private void endParagraph() {
        endRun();
        // Blank lines are dropped: the apps already leave room between paragraphs.
        if (runs.stream().anyMatch(run -> !run.t().isBlank()) && paragraphs.size() < MAX_PARAGRAPHS) {
            paragraphs.add(new Paragraph(runs, false));
        }
        runs = new ArrayList<>();
    }

    private void divider() {
        int size = paragraphs.size();
        if (size > 0 && size < MAX_PARAGRAPHS && !paragraphs.get(size - 1).divider()) {
            paragraphs.add(new Paragraph(List.of(), true));
        }
    }
}
