import Foundation

/// Writes ordinary CSS, never an app-owned format that needs to be regenerated
/// after editing. Copying changes only the leading name and family metadata.
public enum ContentThemeAuthoring {
    private static let writeLock = NSLock()

    public static func namesMatch(_ first: String, _ second: String) -> Bool {
        first.trimmingCharacters(in: .whitespacesAndNewlines).compare(
            second.trimmingCharacters(in: .whitespacesAndNewlines), options: .caseInsensitive,
            locale: Locale(identifier: "en_US_POSIX")
        ) == .orderedSame
    }

    static func namesCollide(_ first: ContentTheme, _ second: ContentTheme) -> Bool {
        namesMatch(first.name, second.name) && appearancesCollide(first.appearance, second.appearance)
    }

    static func appearancesCollide(_ first: ContentThemeAppearance, _ second: ContentThemeAppearance) -> Bool {
        first == .both || second == .both || first == second
    }

    static func existingThemes(in directory: URL) throws -> [ContentTheme] {
        let bundled = try ContentTheme.loadBundledThemes(in: ContentTheme.bundledDirectory).themes
        let custom = FileManager.default.fileExists(atPath: directory.path)
            ? try ContentTheme.loadCustomThemes(in: directory).themes : []
        return bundled + custom
    }

    public static func create(
        in directory: URL, name: String, appearance: ContentThemeAppearance,
        author: String? = nil, copying original: ContentTheme? = nil, reservedThemes: [ContentTheme] = []
    ) throws -> URL {
        writeLock.lock()
        defer { writeLock.unlock() }
        let name = try validatedName(name)
        let author = try (original == nil ? validatedAuthor(author) : nil)
        let original = try original ?? starter(for: appearance)
        let existing = try existingThemes(in: directory) + reservedThemes
        if let conflict = existing.first(where: { namesMatch($0.name, name) && appearancesCollide($0.appearance, original.appearance) }) {
            throw AuthoringError.duplicateName(name, conflict.appearance)
        }
        return try writeTheme(in: directory, name: name, original: original, author: author)
    }

    public static func createFamily(
        in directory: URL, name: String, author: String? = nil,
        copying originals: [ContentTheme]? = nil, reservedThemes: [ContentTheme] = []
    ) throws -> [URL] {
        writeLock.lock()
        defer { writeLock.unlock() }
        let name = try validatedName(name)
        let author = try (originals == nil ? validatedAuthor(author) : nil)
        let existing = try existingThemes(in: directory) + reservedThemes
        guard !existing.contains(where: { $0.family.map { namesMatch($0, name) } == true }) else {
            throw AuthoringError.duplicateFamily(name)
        }
        if let conflict = existing.first(where: { namesMatch($0.name, name) }) {
            throw AuthoringError.duplicateName(name, conflict.appearance)
        }
        // Resolve both source members before publishing either copy.
        let light: ContentTheme
        let dark: ContentTheme
        if let originals {
            guard originals.count == 2,
                  let lightMember = originals.first(where: { $0.appearance == .light }),
                  let darkMember = originals.first(where: { $0.appearance == .dark }) else {
                throw AuthoringError.incompleteFamily
            }
            light = lightMember
            dark = darkMember
        } else {
            light = try starter(for: .light)
            dark = try starter(for: .dark)
        }
        let lightURL = try writeTheme(in: directory, name: name, original: light, family: name, author: author)
        do {
            let darkURL = try writeTheme(in: directory, name: name, original: dark, family: name, author: author)
            return [lightURL, darkURL]
        } catch {
            try FileManager.default.removeItem(at: lightURL)
            throw error
        }
    }

    private static func validatedName(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 180,
              !name.contains("*/"), name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw AuthoringError.invalidName
        }
        return name
    }

    private static func writeTheme(
        in directory: URL, name: String, original: ContentTheme, family: String? = nil, author: String? = nil
    ) throws -> URL {
        var css = original.css
        guard let opening = css.range(of: "/*"),
              let closing = css.range(of: "*/", range: opening.upperBound..<css.endIndex),
              let field = css.range(of: #"(?m)^[\t ]*@name[\t ]+[^\r\n]*"#,
                options: .regularExpression, range: opening.upperBound..<closing.lowerBound) else {
            throw AuthoringError.invalidName
        }
        // Keep changes within the leading metadata comment; preserve the CSS body.
        css.replaceSubrange(field, with: "@name \(name)")
        for (key, value) in [("family", family), ("author", author)] {
            guard let value, let end = css.range(of: "*/", range: opening.upperBound..<css.endIndex) else { continue }
            let pattern = "(?m)^[\\t ]*@\(key)(?::[\\t ]*|[\\t ]+|$)[^\\r\\n]*"
            if let field = css.range(of: pattern, options: .regularExpression, range: opening.upperBound..<end.lowerBound) {
                css.replaceSubrange(field, with: "@\(key) \(value)")
            } else {
                let newline = css[opening.upperBound..<end.lowerBound].contains("\r\n") ? "\r\n" : "\n"
                let separator = css[..<end.lowerBound].last?.isNewline == true ? "" : newline
                css.insert(contentsOf: "\(separator)@\(key) \(value)\(newline)", at: end.lowerBound)
            }
        }
        // Validate before creating a file, including metadata introduced by a name.
        _ = try ContentTheme(id: "custom/new.css", css: css)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = name.map { "/:\\".contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let base = safeName.isEmpty ? "Theme" : safeName
        let stem = family == nil ? base : "\(base) \(original.appearance.label)"
        let data = Data(css.utf8)
        guard data.count <= 1_048_576 else {
            throw ContentTheme.ThemeError.invalidMetadata("Theme files must be no larger than 1 MB.")
        }
        for number in 1...1_000 {
            let suffix = number == 1 ? "" : " \(number)"
            let url = directory.appendingPathComponent("\(stem)\(suffix).css")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw AuthoringError.tooManyCopies
    }

    public static func importTheme(
        _ candidate: ContentThemeImport.Candidate, in directory: URL, reservedThemes: [ContentTheme] = []
    ) throws -> URL {
        writeLock.lock()
        defer { writeLock.unlock() }
        let url = directory.appendingPathComponent(candidate.filename)
        // Recheck current disk state at the write boundary, not just in the sheet.
        let validation = ContentThemeImport.validate(
            css: candidate.css, existingThemes: try existingThemes(in: directory) + reservedThemes,
            filenameIsAvailable: !FileManager.default.fileExists(atPath: url.path)
        )
        guard validation.isValid else { throw validation }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try candidate.data.write(to: url, options: .withoutOverwriting)
        return url
    }

    public static func suggestedCopyName(for theme: ContentTheme) -> String {
        "\(theme.name) Copy"
    }

    private static func validatedAuthor(_ value: String?) throws -> String? {
        guard let author = value?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty else { return nil }
        guard !author.contains("*/"), author.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw AuthoringError.invalidAuthor
        }
        return author
    }

    private static func starter(for appearance: ContentThemeAppearance) throws -> ContentTheme {
        let name = appearance == .light ? "Light" : "Dark"
        guard let url = Bundle.module.url(forResource: name, withExtension: "css", subdirectory: "ThemeTemplates") else {
            throw AuthoringError.missingTemplate
        }
        return try ContentTheme(id: "template:" + name, css: String(contentsOf: url, encoding: .utf8))
    }

    public enum AuthoringError: LocalizedError {
        case invalidName, invalidAuthor, tooManyCopies, missingTemplate, incompleteFamily
        case duplicateName(String, ContentThemeAppearance)
        case duplicateFamily(String)

        public var errorDescription: String? {
            switch self {
            case .invalidName: "Choose a short theme name without line breaks or CSS comment endings (*/)."
            case .invalidAuthor: "Enter an author on one line, without CSS comment endings (*/)."
            case .tooManyCopies: "There are too many themes with this filename. Choose another name."
            case .missingTemplate: "The custom theme template is missing from the app."
            case .incompleteFamily: "Choose a family with one light theme and one dark theme."
            case .duplicateName(let name, let appearance):
                appearance == .both
                    ? "A theme named “\(name)” already exists. Choose another name."
                    : "A \(appearance.label.lowercased()) theme named “\(name)” already exists. Choose another name."
            case .duplicateFamily(let name): "A theme family named “\(name)” already exists. Choose another name."
            }
        }
    }
}
