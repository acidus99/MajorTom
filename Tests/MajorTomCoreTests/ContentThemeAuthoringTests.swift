import Foundation
import XCTest
@testable import MajorTomCore

final class ContentThemeAuthoringTests: XCTestCase {
    private func directory() throws -> URL {
        let directory = URL(fileURLWithPath: "/tmp/MajorTom/ThemeAuthoringTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testCreateFamilyProducesACompletePairWithSharedNameAndDistinctStarters() throws {
        // Family creation must produce real selectable members, not only a catalog entry.
        let directory = try directory()
        let urls = try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic Family")
        XCTAssertEqual(urls.count, 2)
        XCTAssertNotEqual(urls[0], urls[1])
        let loaded = try ContentTheme.loadCustomThemes(in: directory)
        XCTAssertTrue(loaded.errors.isEmpty)
        XCTAssertEqual(loaded.themes.count, 2)
        XCTAssertEqual(Set(loaded.themes.map(\.name)), ["Synthetic Family"])
        XCTAssertEqual(Set(loaded.themes.compactMap(\.family)), ["Synthetic Family"])
        XCTAssertEqual(Set(loaded.themes.map(\.appearance)), [.light, .dark])
        XCTAssertNotEqual(loaded.themes[0].css, loaded.themes[1].css)
        for theme in loaded.themes { XCTAssertTrue(ContentThemeImport.validate(css: theme.css).isValid) }
        let families = ContentThemeFamily.catalog(in: loaded.themes)
        XCTAssertTrue(families.errors.isEmpty)
        let family = try XCTUnwrap(families.families.first)
        XCTAssertTrue(family.isCustom)
        XCTAssertEqual(family.name, "Synthetic Family")
        XCTAssertEqual(Set([family.lightTheme, family.darkTheme]), Set(urls.map { "custom/" + $0.lastPathComponent }))
    }

    func testExistingFamilyOrThemeNameCannotBeReplaced() throws {
        let directory = try directory()
        let urls = try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic Family")
        let original = try urls.map { try Data(contentsOf: $0) }
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: " synthetic FAMILY "))
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, original)
        let builtInFamily = try XCTUnwrap(ContentTheme.bundled.compactMap(\.family).first)
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: builtInFamily))
        _ = try ContentThemeAuthoring.create(in: directory, name: "Synthetic Standalone", appearance: .dark)
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic Standalone"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 3)
    }

    func testIncompleteAndRememberedFamilyNamesRemainUnavailable() throws {
        let directory = try directory()
        let member = try ContentTheme(id: "custom/member.css", css: "/*\n@name Different Member Name\n@family Incomplete Family\n@appearance light\n*/")
        try member.css.write(to: directory.appendingPathComponent("member.css"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Incomplete Family"))
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Incomplete Family", reservedThemes: [member]))
        try FileManager.default.removeItem(at: directory.appendingPathComponent("member.css"))
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Incomplete Family", reservedThemes: [member]))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testFamilyNamesCannotInjectMetadataOrEscapeTheThemesDirectory() throws {
        let directory = try directory()
        for name in ["", "New\n@family Other", "Comment */", String(repeating: "a", count: 181)] {
            XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: name))
        }
        let urls = try ContentThemeAuthoring.createFamily(in: directory, name: "../Synthetic:Family")
        XCTAssertTrue(urls.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL })
        XCTAssertEqual(try ContentTheme.loadCustomThemes(in: directory).themes.count, 2)
    }

    func testSecondMemberFailureRollsBackTheFirstWithoutTouchingExistingFiles() throws {
        // A failed family creation must not leave a lone Light theme behind.
        let directory = try directory()
        let data = Data("Existing unrelated file".utf8)
        for number in 1...1_000 {
            let suffix = number == 1 ? "" : " \(number)"
            try data.write(to: directory.appendingPathComponent("Synthetic Family Dark\(suffix).css"))
        }
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic Family"))
        let remaining = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(remaining.count, 1_000)
        XCTAssertFalse(remaining.contains { $0.lastPathComponent.contains("Light") })
        XCTAssertTrue(try remaining.allSatisfy { try Data(contentsOf: $0) == data })
    }

    func testNewThemeAndBothFamilyMembersUseTheSuppliedAuthor() throws {
        let directory = try directory()
        let author = "Example Author (example)"
        let url = try ContentThemeAuthoring.create(in: directory, name: "Synthetic Authored Theme", appearance: .light, author: author)
        let theme = try ContentTheme(id: "custom/theme.css", css: String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(theme.metadata["author"], author)
        let urls = try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic Authored Family", author: author)
        for url in urls {
            let member = try ContentTheme(id: "custom/" + url.lastPathComponent, css: String(contentsOf: url, encoding: .utf8))
            XCTAssertEqual(member.metadata["author"], author)
            XCTAssertEqual(member.family, "Synthetic Authored Family")
        }
    }

    func testEmptyAuthorOmitsTheMetadataField() throws {
        let directory = try directory()
        let url = try ContentThemeAuthoring.create(in: directory, name: "Synthetic Anonymous Theme", appearance: .dark, author: "   ")
        let theme = try ContentTheme(id: "custom/theme.css", css: String(contentsOf: url, encoding: .utf8))
        XCTAssertNil(theme.metadata["author"])
    }

    func testAuthorCannotInjectMetadataOrCSSAndCopiesKeepOriginalCredit() throws {
        let directory = try directory()
        for author in ["Example\n@name Injected", "Example\r@appearance dark", "Example\u{2028}@family Other", "Example */ body {}"] {
            XCTAssertThrowsError(try ContentThemeAuthoring.create(in: directory, name: "Synthetic Theme", appearance: .light, author: author))
            XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic Family", author: author))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        let original = try ContentTheme(id: "system/original.css", css: "/*\n@name Original\n@author Original Creator\n@appearance dark\n*/\n:root { --text: #abcdef; }")
        let url = try ContentThemeAuthoring.create(in: directory, name: "Synthetic Copy", appearance: .light, author: "Different Author (example)", copying: original)
        let copy = try ContentTheme(id: "custom/copy.css", css: String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(copy.metadata["author"], "Original Creator")
    }

    func testCopyFamilyRenamesBothMembersAndPreservesEachStylesheetAndCredit() throws {
        // Family copying must preserve custom CSS rather than substitute starter colors.
        let directory = try directory()
        let light = try ContentTheme(id: "system/source-light.css", css: "\u{feff} /*\r\n@name Original Light\r\n@family: Original Family\r\n@appearance light\r\n@author Light Creator\r\n@description Light description\r\n*/\r\n:root { --background: #abcdef; }\r\nmain h1::after { content: '@family Original Family'; }\r\n")
        let dark = try ContentTheme(id: "system/source-dark.css", css: "/*\n@name Original Dark\n@family Original Family\n@appearance dark\n@author Dark Creator\n@description Dark description\n*/\n:root { --background: #123456; }\nmain { pre { letter-spacing: 2px; } }\n")
        let originals = [light, dark]
        let urls = try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic $1 / Copy", author: "Different Author", copying: originals)
        let loaded = try ContentTheme.loadCustomThemes(in: directory)
        XCTAssertTrue(loaded.errors.isEmpty)
        XCTAssertEqual(loaded.themes.count, 2)
        for original in originals {
            let copy = try XCTUnwrap(loaded.themes.first { $0.appearance == original.appearance })
            XCTAssertEqual(copy.name, "Synthetic $1 / Copy")
            XCTAssertEqual(copy.family, "Synthetic $1 / Copy")
            XCTAssertEqual(copy.metadata["author"], original.metadata["author"])
            XCTAssertEqual(copy.metadata["description"], original.metadata["description"])
            let originalEnd = try XCTUnwrap(original.css.range(of: "*/")).upperBound
            let copyEnd = try XCTUnwrap(copy.css.range(of: "*/")).upperBound
            XCTAssertEqual(Data(copy.css[copyEnd...].utf8), Data(original.css[originalEnd...].utf8))
        }
        let family = try XCTUnwrap(ContentThemeFamily.catalog(in: loaded.themes).families.first)
        XCTAssertEqual(family.name, "Synthetic $1 / Copy")
        XCTAssertEqual(Set([family.lightTheme, family.darkTheme]), Set(urls.map { "custom/" + $0.lastPathComponent }))
        let before = try urls.map { try Data(contentsOf: $0) }
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic $1 / Copy", copying: originals))
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, before)
    }

    func testCopyFamilyRequiresOneLightAndOneDarkMember() throws {
        let directory = try directory()
        let light = try ContentTheme(id: "system/light.css", css: "/*\n@name Source\n@appearance light\n*/")
        let both = try ContentTheme(id: "system/both.css", css: "/*\n@name Source\n@appearance both\n*/")
        for members in [[], [light], [light, light], [light, both]] {
            XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic Copy", copying: members))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testFailedFamilyCopyRemovesTheNewFirstMember() throws {
        let directory = try directory()
        let light = try ContentTheme(id: "system/light.css", css: "/*\n@name Light Source\n@appearance light\n*/\nbody {}")
        let dark = try ContentTheme(id: "system/dark.css", css: "/*\n@name Dark Source\n@appearance dark\n*/\n" + String(repeating: " ", count: 1_048_577))
        XCTAssertThrowsError(try ContentThemeAuthoring.createFamily(in: directory, name: "Synthetic Copy", copying: [light, dark]))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}
