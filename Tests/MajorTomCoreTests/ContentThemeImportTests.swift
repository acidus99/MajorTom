import Foundation
import XCTest
@testable import MajorTomCore

final class ContentThemeImportTests: XCTestCase {
    private let palette = ":root { --background: ; --text: not-a-color; --secondary-text: var(--missing); --link: 123; --accent: ; }"

    private func css(
        _ name: String = "Synthetic Import", appearance: String? = "both",
        description: String? = "A synthetic reading theme.", metadata: String = ""
    ) -> String {
        let fields = ["@name \(name)", appearance.map { "@appearance " + $0 },
                      description.map { "@description " + $0 }, metadata].compactMap { $0 }
        return "/*\n" + fields.joined(separator: "\n") + "\n*/\n" + palette
    }

    private func directory() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/MajorTom/ThemeImportTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func failures(_ source: String) -> Set<String> {
        Set(ContentThemeImport.validate(css: source).checks.filter { !$0.passed }.map(\.id))
    }

    func testRequiredMetadataAndArbitraryIncludingEmptyPaletteValuesAreAccepted() throws {
        XCTAssertTrue(ContentThemeImport.validate(css: css()).isValid)
        let source = "\u{feff} \n" + css(appearance: "DaRk", description: "Sample", metadata: "@author Example\n@source anything\n@family Example\n@unknown-key anything")
        XCTAssertTrue(ContentThemeImport.validate(css: source).isValid)
        XCTAssertEqual(try ContentTheme(id: "custom/test.css", css: source).appearance, .dark)
        XCTAssertEqual(try ContentTheme(id: "custom/test.css", css: css()).appearance, .both)
        XCTAssertTrue(ContentThemeImport.validate(css: "/* ==UserStyle==\n@name Synthetic\n@appearance both\n@description A synthetic reading theme.\n==/UserStyle== */\n" + palette).isValid)
    }

    func testMetadataFailuresAreAggregatedAndOnlyLeadingCommentCounts() {
        let source = "/*\n@name \n@appearance sunset\n@other\n@other two\n*/\n" + palette + "\n/* @name Too Late */"
        XCTAssertEqual(failures(source), ["name", "appearance", "description", "metadata", "uniqueName"])
        XCTAssertTrue(failures("body {}\n" + css()).contains("comment"))
        XCTAssertTrue(failures("/* @name Unclosed\n" + palette).contains("comment"))
        XCTAssertTrue(failures(css(appearance: "")).contains("appearance"))
        XCTAssertTrue(failures(css(metadata: "@name Again")).contains("metadata"))
        // Strict appearance checking is an import rule; legacy installed files keep loading.
        XCTAssertEqual(try? ContentTheme(id: "custom/test.css", css: css(appearance: "sunset")).appearance, .both)
    }

    func testAppearanceAndDescriptionMustBePresentAndNonemptyForImport() throws {
        for value in [nil, "", "   ", "sunset"] as [String?] {
            XCTAssertTrue(failures(css(appearance: value)).contains("appearance"))
        }
        for value in [nil, "", "   "] as [String?] {
            XCTAssertTrue(failures(css(description: value)).contains("description"))
        }
        // Tightening imports does not make existing installed themes disappear.
        let legacy = try ContentTheme(id: "custom/legacy.css", css: css(appearance: nil, description: nil))
        XCTAssertEqual(legacy.appearance, .both)
        XCTAssertEqual(legacy.name, "Synthetic Import")
    }

    func testPaletteDeclarationsCanBeSplitGroupedAndConditional() {
        let source = "/*\n@name Synthetic\n@appearance both\n@description A synthetic reading theme.\n*/\n"
            + "@media (prefers-color-scheme: dark) { :root { --background: ; --text: ; } }\n"
            + ":root, html { --secondary-text: ; }\n"
            + ":root /* comment */ { @supports (color: red) { --link: ; } --accent: ; }"
        XCTAssertTrue(ContentThemeImport.validate(css: source).isValid)
    }

    func testCommentsStringsReferencesOtherSelectorsAndWrongCaseDoNotCount() {
        let source = "/*\n@name Synthetic\n@appearance both\n@description A synthetic reading theme.\n*/\n/* " + palette + " */\n"
            + "main { --background: ; --text: ; --secondary-text: ; --link: ; --accent: ; }\n"
            + ":root { content: '\\' :root { --background: red; --accent: red; }';\n"
            + " --TEXT: red; color: var(--text); --other: var(--link);\n"
            + " background-image: url(data:example,:root{--secondary-text:red;});\n"
            + " h1 { --accent: red; } }"
        let missing = failures(source)
        XCTAssertEqual(missing, Set(ContentThemeImport.paletteVariables))
    }

    func testDeclarationLikeValuesDoNotSupplyOtherDeclarations() {
        let source = "/*\n@name Synthetic\n@appearance both\n@description A synthetic reading theme.\n*/\n:root { --background: { --text: ; --link: ; }; --secondary-text: ; --accent: ; }"
        XCTAssertEqual(failures(source), ["--text", "--link"])
    }

    func testBasicCSSStructureRejectsUnclosedCommentsStringsAndMismatchedDelimiters() {
        for broken in [
            "/* Unclosed", ":root {", "body { color: rgb(1, 2, 3; }", "a[href { color: red; }",
            "body { content: 'unclosed; }", "body { content: 'line\nbreak'; }", "}", "([)]",
            "color: red;", "unfinished-rule", "{ color: red; }"
        ] {
            XCTAssertTrue(failures(css() + "\n" + broken).contains("syntax"), broken)
        }
    }

    func testBasicCSSStructureIgnoresCommentAndStringContentsAndAcceptsArbitraryValues() {
        let source = css() + "\n/* } ]) ' \" */\nmain { content: '([}'; --anything: (value [tokens]); }"
        XCTAssertFalse(failures(source).contains("syntax"))
        XCTAssertTrue(ContentThemeImport.validate(css: source).isValid)
    }

    func testDeeplyNestedInputDoesNotUseRecursion() {
        let source = "/*\n@name Synthetic\n@appearance both\n@description A synthetic reading theme.\n*/\n" + String(repeating: "@media screen {", count: 5_000)
            + palette + String(repeating: "}", count: 5_000)
        XCTAssertTrue(ContentThemeImport.validate(css: source).isValid)
    }

    func testNamesCannotCollideWithinAnAppearanceRegardlessOfCaseWhitespaceOrUnicodeNormalization() throws {
        let existing = try ContentTheme(id: "custom/existing.css", css: css())
        for name in ["Synthetic Import", " synthetic import ", "SYNTHETIC IMPORT"] {
            let report = ContentThemeImport.validate(css: css(name, appearance: "dark"), existingThemes: [existing])
            XCTAssertEqual(report.checks.filter { !$0.passed }.map(\.id), ["uniqueName"])
        }
        XCTAssertTrue(ContentThemeAuthoring.namesMatch("Caf\u{e9}", "Cafe\u{301}"))
        let root = try directory()
        _ = try ContentThemeAuthoring.create(in: root, name: "Synthetic Import", appearance: .light)
        _ = try ContentThemeAuthoring.create(in: root, name: " synthetic import ", appearance: .dark)
        XCTAssertThrowsError(try ContentThemeAuthoring.create(in: root, name: "SYNTHETIC IMPORT", appearance: .light))
        XCTAssertThrowsError(try ContentThemeAuthoring.create(in: root, name: "synthetic import", appearance: .dark))
        let builtIn = try XCTUnwrap(ContentTheme.bundled.first)
        XCTAssertThrowsError(try ContentThemeAuthoring.create(in: root, name: builtIn.name, appearance: builtIn.appearance))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
    }

    func testAllAppearanceCombinationsReserveOnlyTheirOwnSlots() throws {
        for installed in [ContentThemeAppearance.light, .dark, .both] {
            let existing = try ContentTheme(id: "custom/existing.css", css: css(appearance: installed.rawValue))
            for incoming in [ContentThemeAppearance.light, .dark, .both] {
                let report = ContentThemeImport.validate(css: css(appearance: incoming.rawValue), existingThemes: [existing])
                let allowed = installed != .both && incoming != .both && installed != incoming
                XCTAssertEqual(report.isValid, allowed, "\(installed) vs \(incoming)")
            }
            XCTAssertFalse(ContentThemeImport.validate(css: css(), existingThemes: [existing]).isValid)
        }
    }

    func testCreatingACopyChecksItsPreservedAppearanceRatherThanTheStartingPalette() throws {
        let root = try directory()
        let original = try ContentTheme(id: "custom/original.css", css: css("Source", appearance: "dark"))
        _ = try ContentThemeAuthoring.create(in: root, name: "Copied Pair", appearance: .light)
        let copy = try ContentThemeAuthoring.create(in: root, name: "Copied Pair", appearance: .light, copying: original)
        XCTAssertEqual(try ContentTheme(id: "custom/copy.css", css: String(contentsOf: copy, encoding: .utf8)).appearance, .dark)
        XCTAssertThrowsError(try ContentThemeAuthoring.create(in: root, name: "Copied Pair", appearance: .light, copying: original))
    }

    func testImportingSameNameLightAndDarkMembersPreservesFamilyPairing() throws {
        let root = try directory()
        let source = try directory()
        for appearance in [ContentThemeAppearance.light, .dark] {
            let file = source.appendingPathComponent("\(appearance.rawValue).css")
            try css("Synthetic Pair", appearance: appearance.rawValue, metadata: "@family Synthetic Pair")
                .write(to: file, atomically: true, encoding: .utf8)
            let candidate = try ContentThemeImport.inspect(file, in: root)
            XCTAssertTrue(candidate.validation.isValid)
            _ = try ContentThemeAuthoring.importTheme(candidate, in: root)
        }
        let loaded = try ContentTheme.loadCustomThemes(in: root).themes
        XCTAssertEqual(loaded.count, 2)
        let catalog = ContentThemeCatalog.enforcingUniqueNames(in: loaded)
        XCTAssertTrue(catalog.errors.isEmpty)
        XCTAssertEqual(catalog.themes.count, 2)
        XCTAssertEqual(ContentThemeFamily.catalog(in: catalog.themes).families.count, 1)
    }

    func testChangingAppearanceCannotTakeTheOtherMembersSlot() throws {
        let light = try ContentTheme(id: "custom/light.css", css: css(appearance: "light"))
        let dark = try ContentTheme(id: "custom/dark.css", css: css(appearance: "dark"))
        let changed = try ContentTheme(id: dark.id, css: css(appearance: "both"))
        let catalog = ContentThemeCatalog.enforcingUniqueNames(in: [light, changed], previous: [light, dark])
        XCTAssertEqual(catalog.themes, [light, dark])
        XCTAssertEqual(catalog.errors.count, 1)
    }

    func testImportCopiesReviewedBytesAndLeavesSourceUntouched() throws {
        let source = try directory().appendingPathComponent("Synthetic.CSS")
        let bytes = Data(("\u{feff} \r\n" + css(metadata: "@author Synthetic Author").replacingOccurrences(of: "\n", with: "\r\n")).utf8)
        try bytes.write(to: source)
        let destination = try directory().appendingPathComponent("Themes")
        let candidate = try ContentThemeImport.inspect(source, in: destination)
        XCTAssertTrue(candidate.validation.isValid)
        // Import the exact reviewed snapshot even if the external source changes.
        try Data("Changed after inspection".utf8).write(to: source)
        let imported = try ContentThemeAuthoring.importTheme(candidate, in: destination)
        XCTAssertEqual(try Data(contentsOf: imported), bytes)
        XCTAssertEqual(try Data(contentsOf: source), Data("Changed after inspection".utf8))
        XCTAssertEqual(imported.lastPathComponent, "Synthetic.CSS")
    }

    func testImportRechecksNamesAndFilenamesAndNeverReplacesExistingBytes() throws {
        let root = try directory()
        let source = try directory().appendingPathComponent("incoming.css")
        try css().write(to: source, atomically: true, encoding: .utf8)
        let candidate = try ContentThemeImport.inspect(source, in: root)
        XCTAssertTrue(candidate.validation.isValid)
        let existing = root.appendingPathComponent("existing.css")
        let existingBytes = Data(css("SYNTHETIC IMPORT").utf8)
        try existingBytes.write(to: existing)
        XCTAssertThrowsError(try ContentThemeAuthoring.importTheme(candidate, in: root)) { error in
            let report = error as? ContentThemeImport.Validation
            XCTAssertEqual(report?.checks.filter { !$0.passed }.map(\.id), ["uniqueName"])
        }
        XCTAssertEqual(try Data(contentsOf: existing), existingBytes)
        try FileManager.default.removeItem(at: existing)
        let collision = root.appendingPathComponent("incoming.css")
        let collisionBytes = Data("Unrelated existing file".utf8)
        try collisionBytes.write(to: collision)
        XCTAssertThrowsError(try ContentThemeAuthoring.importTheme(candidate, in: root))
        XCTAssertEqual(try Data(contentsOf: collision), collisionBytes)
        XCTAssertFalse(try ContentThemeImport.inspect(source, in: root).validation.isValid)
    }

    func testImportRejectsInvalidFileTypesEncodingSizeAndSymlinks() throws {
        let root = try directory()
        let source = try directory().appendingPathComponent("sample.css")
        try Data([0xff, 0xfe, 0xff]).write(to: source)
        XCTAssertThrowsError(try ContentThemeImport.inspect(source, in: root))
        try Data(repeating: 32, count: 1_048_577).write(to: source)
        XCTAssertThrowsError(try ContentThemeImport.inspect(source, in: root))
        try css().write(to: source, atomically: true, encoding: .utf8)
        let link = source.deletingLastPathComponent().appendingPathComponent("link.css")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try ContentThemeImport.inspect(link, in: root))
        XCTAssertThrowsError(try ContentThemeImport.inspect(source.deletingLastPathComponent(), in: root))
        let wrongExtension = source.deletingPathExtension().appendingPathExtension("txt")
        try Data(css().utf8).write(to: wrongExtension)
        XCTAssertThrowsError(try ContentThemeImport.inspect(wrongExtension, in: root))
    }

    func testInvalidCandidateCannotBeImportedByBypassingTheSheet() throws {
        let root = try directory()
        let source = try directory().appendingPathComponent("invalid.css")
        try "/* @name Missing Palette */".write(to: source, atomically: true, encoding: .utf8)
        let candidate = try ContentThemeImport.inspect(source, in: root)
        XCTAssertFalse(candidate.validation.isValid)
        XCTAssertThrowsError(try ContentThemeAuthoring.importTheme(candidate, in: root))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testDuplicateSavedNamesKeepPreviousThemesAndBuiltInFamilyPairs() throws {
        let first = try ContentTheme(id: "custom/first.css", css: css("First"))
        let second = try ContentTheme(id: "custom/second.css", css: css("Second"))
        let edit = try ContentTheme(id: second.id, css: css(" FIRST "))
        let catalog = ContentThemeCatalog.enforcingUniqueNames(in: ContentTheme.bundled + [first, edit], previous: [first, second])
        XCTAssertEqual(catalog.themes.filter(\.isCustom), [first, second])
        XCTAssertEqual(catalog.errors.count, 1)
        XCTAssertEqual(catalog.themes.filter { !$0.isCustom }, ContentTheme.bundled)
        let cold = ContentThemeCatalog.enforcingUniqueNames(in: [first, edit])
        XCTAssertTrue(cold.themes.isEmpty)
        XCTAssertEqual(cold.errors.count, 2)
        let builtInCollision = try ContentTheme(id: first.id, css: css(ContentTheme.bundled[0].name))
        let rejected = ContentThemeCatalog.enforcingUniqueNames(in: ContentTheme.bundled + [builtInCollision])
        XCTAssertFalse(rejected.themes.contains(where: \.isCustom))
    }

    func testRetainedNameCannotBeTakenByAnotherSimultaneousEdit() throws {
        let first = try ContentTheme(id: "custom/first.css", css: css("First"))
        let second = try ContentTheme(id: "custom/second.css", css: css("Second"))
        let third = try ContentTheme(id: "custom/third.css", css: css("Third"))
        let changedFirst = try ContentTheme(id: first.id, css: css("Second"))
        let changedThird = try ContentTheme(id: third.id, css: css("First"))
        let report = ContentThemeCatalog.enforcingUniqueNames(in: [changedFirst, second, changedThird], previous: [first, second, third])
        XCTAssertEqual(report.themes, [first, second, third])
        XCTAssertEqual(report.errors.count, 2)
    }
}
