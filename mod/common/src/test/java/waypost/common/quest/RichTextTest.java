package waypost.common.quest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import waypost.common.quest.RichText.Paragraph;
import waypost.common.quest.RichText.Run;

class RichTextTest {
    @Test
    void anEscapedSectionSignIsNotShown() {
        assertEquals("a x", RichText.parse(List.of("\\\u00a7a x"), key -> null)
                .get(0).runs().get(0).t());
    }

    @Test
    void translationsCanSayWhichArgumentTheyMean() {
        List<RichText.Paragraph> parsed = RichText.parse(
                List.of("{\"translate\":\"k\",\"with\":[\"A\",\"B\"]}"),
                key -> "%2$s %1$s %s 100%% %9$s %");
        assertEquals("B A A 100% %9$s %", parsed.get(0).runs().get(0).t());
    }

    private static List<Paragraph> parse(String... lines) {
        return RichText.parse(List.of(lines), Map.of("a.key", "Iron %s")::get);
    }

    private static Run run(String text) {
        return new Run(text, null, false, false);
    }

    private static Paragraph paragraph(Run... runs) {
        return new Paragraph(List.of(runs), false);
    }

    private static String flat(List<Paragraph> paragraphs) {
        return paragraphs.stream().map(p -> p.divider() ? "---"
                : p.runs().stream().map(Run::t).collect(Collectors.joining()))
                .collect(Collectors.joining("|"));
    }

    @Test
    void colorsBoldItalicAndReset() {
        assertEquals(List.of(paragraph(new Run("Hi ", "gold", false, false),
                        new Run("there", "gold", true, false), new Run(" you", "red", true, true),
                        run(" end"))),
                parse("&6Hi &lthere&c&o you&r end"));
        assertEquals(List.of(paragraph(new Run("a", "black", false, false),
                        new Run("b", "white", false, false))),
                parse("\u00a70a\u00a7Fb"));
    }

    @Test
    void underlineStrikeObfuscatedAndRainbowAreOnlyRemoved() {
        assertEquals(List.of(paragraph(run("abcde"))), parse("&na&mb&kc&zd\u00a7qe"));
    }

    @Test
    void aBackslashKeepsTheCharacterAfterIt() {
        assertEquals("R&6D {x} a\\b", flat(parse("R\\&6D \\{x} a\\\\b")));
        assertEquals("C:\\dir", flat(parse("C:\\dir")), "a line without codes is as written");
    }

    @Test
    void anAmpersandThatStartsNoCodeStays() {
        assertEquals("Tom & Jerry &! &#12 &", flat(parse("Tom & Jerry &! &#12 &")));
    }

    @Test
    void hexColorsBecomeTheNearestOfTheSixteen() {
        assertEquals(List.of(paragraph(new Run("a", "gold", false, false),
                        new Run("b", "dark_blue", false, false))),
                parse("&#FFA500a&#0000A0b"));
    }

    @Test
    void lineBreaksSplitAndEmptyLinesAreDropped() {
        assertEquals(List.of(paragraph(new Run("a", "red", false, false)),
                        paragraph(new Run("b", "red", false, false)), paragraph(run("c"))),
                parse("&ca\\n\\nb", "", "   ", "&r", "c"));
    }

    @Test
    void pageBreaksBecomeDividersBetweenText() {
        assertEquals("a|---|b", flat(parse("{@pagebreak}", "a", "{@pagebreak}", "", "{@pagebreak}",
                "b", "{@pagebreak}")));
    }

    @Test
    void picturesAreRemoved() {
        assertEquals("a|b c", flat(parse("{image:atm:textures/x.png width:100 height:100}", "a",
                "b {image:a:b.png}c")));
    }

    @Test
    void textComponents() {
        assertEquals(List.of(paragraph(new Run("A", "gold", true, false),
                        new Run("B", "red", true, false), new Run("Iron ingot", "gold", true, true),
                        new Run("C", "green", true, false))),
                parse("{\"text\":\"A\",\"color\":\"gold\",\"bold\":\"true\",\"underlined\":true,"
                        + "\"clickEvent\":{\"action\":\"open_url\",\"value\":\"https://a.example\"},"
                        + "\"extra\":[{\"text\":\"B\",\"color\":\"#FF5050\"},"
                        + "{\"translate\":\"a.key\",\"with\":[\"ingot\"],\"italic\":true},"
                        + "\"&aC\"]}"));
        assertEquals("one two", flat(parse("[\"\",{\"text\":\"one \"},\"two\"]")));
        assertEquals("missing.key", flat(parse("{\"translate\":\"missing.key\"}")));
    }

    @Test
    void bracketsThatAreNoJsonAreText() {
        assertEquals("[Click to read]|[WIP]|{a}",
                flat(parse("&7[Click to read]", "[WIP]", "{a}")));
    }

    @Test
    void titlesLoseTheirCodes() {
        assertEquals("Iron Age", RichText.plain("&6Iron &lAge&r"));
        assertEquals("a b", RichText.plain("{\"text\":\"a \",\"extra\":[\"b\"]}"));
        assertNull(RichText.plain("&6&l "));
        assertNull(RichText.plain(null));
        assertEquals(256, RichText.plain("x".repeat(10_000)).length());
    }

    @ParameterizedTest
    @ValueSource(strings = {"&", "\u00a7", "\\", "&#", "&#FFFFF", "{", "{image:", "{@", "[", "{\"text\":",
        "{\"extra\":1}", "{\"text\":{}}", "{\"translate\":\"a.key\",\"with\":5}", "[[[[", "\u0000\u0007"})
    void brokenInputIsNoProblem(String line) {
        parse(line);
        RichText.plain(line);
    }

    @Test
    void theOutputOfAQuestHasALimit() {
        assertTimeoutPreemptively(Duration.ofSeconds(60), () -> {
            List<List<String>> inputs = new ArrayList<>();
            inputs.add(List.of("x".repeat(5_000_000)));
            inputs.add(java.util.Collections.nCopies(200_000, "line"));
            inputs.add(List.of("&a1&b2".repeat(100_000)));
            inputs.add(List.of("{image:".repeat(100_000)));
            inputs.add(List.of("[".repeat(100_000) + "]".repeat(100_000)));
            inputs.add(List.of("{\"translate\":\"" + "%s".repeat(5_000) + "\",\"with\":[\""
                    + "%s".repeat(5_000) + "\"]}"));
            for (List<String> input : inputs) {
                List<Paragraph> out = RichText.parse(input, key -> null);
                int characters = out.stream().flatMap(p -> p.runs().stream())
                        .mapToInt(r -> r.t().length()).sum();
                assertTrue(characters <= 20_000, "" + characters);
                assertTrue(out.size() <= 500, "" + out.size());
                assertTrue(out.stream().mapToInt(p -> p.runs().size()).sum() <= 2_000);
            }
        });
    }
}
