import XCTest

final class StringsTests: XCTestCase {
    private var ios: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private var app: URL { ios.appending(path: "App") }

    /// The literals SwiftUI looks up: the first argument of the views and modifiers used here,
    /// and everything inside a member that returns a `LocalizedStringKey`.
    private func keysUsed(in source: String) throws -> [String] {
        let literal = #""((?:\\\((?:[^()]|\([^()]*\))*\)|\\.|[^"\\])*)""#
        let calls =
            #"(?:\b(?:Text|Button|Label|TextField|Menu|Picker|Toggle|ContentUnavailableView)\(|\.(?:navigationTitle|accessibilityLabel|accessibilityHint|alert|configurationDisplayName)\(|String\(localized: |\b(?:LocalizedStringResource|TypeDisplayRepresentation) = |\b(?:Parameter|DisplayRepresentation)\(title: )\s*"#
        var found = try captures(calls + literal, in: source)
        // Members are closed by the first brace at their own indentation.
        for block in try captures(#"(?m)^( *)[^\n]*(?:var \w+|func \w+\([^)]*\))(?:: | -> )LocalizedStringKey \{((?s:.*?))\n\1\}"#, in: source, group: 2) {
            found += try captures(literal, in: block)
        }
        return found
    }

    private func captures(_ pattern: String, in text: String, group: Int = 1) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: group), in: text).map { String(text[$0]) }
        }
    }

    private func keysUsed(inFilesOf folder: URL) throws -> Set<String> {
        var used: Set<String> = []
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension == "swift" {
            used.formUnion(try keysUsed(in: String(contentsOf: file, encoding: .utf8)))
        }
        return used
    }

    func testEveryKeyUsedInTheCodeIsInTheCatalog() throws {
        let data = try Data(contentsOf: app.appending(path: "Localizable.xcstrings"))
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let keys = try XCTUnwrap(catalog["strings"] as? [String: Any]).keys
        let used = try keysUsed(inFilesOf: app)
        // A scan that stopped matching would pass without looking at anything.
        XCTAssertGreaterThan(used.count, 45)
        // What the system shows of the widget. A name of a server is all there is to one of them.
        let widget = try keysUsed(inFilesOf: ios.appending(path: "Widget")).subtracting([#"\(name)"#])
        XCTAssertEqual(widget, ["Players online", "Same as the app", "Server"])
        for key in used.union(widget) {
            // An interpolation becomes a format specifier in the catalog.
            let parts = key.split(
                separator: #/\\\((?:[^()]|\([^()]*\))*\)/#, omittingEmptySubsequences: false)
            let pattern = "^" + parts.map { NSRegularExpression.escapedPattern(for: String($0)) }
                .joined(separator: "%(?:@|lld)") + "$"
            XCTAssertTrue(
                keys.contains { $0.range(of: pattern, options: .regularExpression) != nil },
                "\(key) is not in the catalog")
        }
    }

    /// Reads the catalogs from the source folder: a build keeps only one table per language.
    func testEveryStringHasBothLanguages() throws {
        for name in ["Localizable.xcstrings", "InfoPlist.xcstrings"] {
            let data = try Data(contentsOf: app.appending(path: name))
            let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
            XCTAssertFalse(strings.isEmpty, name)
            for (key, entry) in strings {
                let languages = entry["localizations"] as? [String: [String: Any]] ?? [:]
                for language in ["en", "zh-Hant"] {
                    let unit = languages[language]?["stringUnit"] as? [String: String]
                    XCTAssertFalse((unit?["value"] ?? "").isEmpty, "\(name): \(key) has no \(language)")
                }
            }
        }
    }
}
