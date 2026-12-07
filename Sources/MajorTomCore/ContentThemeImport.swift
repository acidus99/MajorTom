import Foundation

/// Import checks establish the authoring contract, not CSS validity or appearance.
public enum ContentThemeImport {
    public static let paletteVariables = ["--background", "--text", "--secondary-text", "--link", "--accent"]

    public struct Check: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let failure: String?
        public var passed: Bool { failure == nil }
    }

    public struct Validation: LocalizedError, Equatable, Sendable {
        public let checks: [Check]
        public var isValid: Bool { checks.allSatisfy(\.passed) }
        public var errorDescription: String? {
            checks.compactMap(\.failure).joined(separator: "\n")
        }
    }

    public struct Candidate: Sendable {
        public let filename: String
        public let css: String
        public let validation: Validation
        let data: Data
    }

    public static func validate(css: String, existingThemes: [ContentTheme] = [], filenameIsAvailable: Bool = true) -> Validation {
        let metadata = ContentThemeMetadata(css)
        let name = metadata.fields["name"] ?? ""
        let variables = RootPaletteDeclarations.names(in: css)
        let appearance = metadata.fields["appearance"].flatMap { ContentThemeAppearance(rawValue: $0.lowercased()) } ?? .both
        let duplicateName = existingThemes.contains {
            ContentThemeAuthoring.namesMatch($0.name, name) && ContentThemeAuthoring.appearancesCollide($0.appearance, appearance)
        }
        let availabilityFailure: String?
        if name.isEmpty {
            availabilityFailure = "A nonempty @name is needed to check name and appearance availability."
        } else if !metadata.hasValidAppearance {
            availabilityFailure = "A valid @appearance is needed to check name and appearance availability."
        } else if duplicateName {
            availabilityFailure = "The name “\(name)” conflicts with an installed theme for \(appearance.label.lowercased()) appearance. The same name may have one light and one dark theme; both reserves both appearances. Choose a different @name or a nonconflicting @appearance. Capitalization and surrounding whitespace don’t distinguish names."
        } else {
            availabilityFailure = nil
        }
        var checks = [
            Check(id: "syntax", title: "Valid CSS file", failure: CSSStructure.failure(in: css)),
            Check(id: "comment", title: "Leading CSS metadata comment",
                  failure: metadata.hasLeadingComment ? nil : "Start the file with a closed /* … */ metadata comment. Leading whitespace and a UTF-8 BOM are allowed."),
            Check(id: "name", title: "Nonempty @name",
                  failure: name.isEmpty ? "Add @name followed by a theme name inside the leading comment." : nil),
            Check(id: "appearance", title: "Has valid @appearance attribute",
                  failure: metadata.hasValidAppearance ? nil : "Add @appearance light, dark, or both to the metadata comment. The value is required; case doesn’t matter."),
            Check(id: "description", title: "Has @description attribute",
                  failure: metadata.fields["description"]?.isEmpty == false ? nil : "Add @description followed by a short description to the metadata comment."),
            Check(id: "metadata", title: "No duplicate metadata keys",
                  failure: metadata.duplicates.isEmpty ? nil : "Remove duplicate metadata keys: " + metadata.duplicates.sorted().map { "@" + $0 }.joined(separator: ", ") + "."),
            Check(id: "uniqueName", title: "Theme name and appearance are available", failure: availabilityFailure),
            Check(id: "filename", title: "No existing file will be replaced",
                  failure: filenameIsAvailable ? nil : "A file with this filename already exists in the Themes folder. Rename the incoming file; existing files cannot be replaced.")
        ]
        checks += paletteVariables.map { variable in
            Check(id: variable, title: "\(variable) declared in :root",
                  failure: variables.contains(variable) ? nil : "Declare \(variable): …; inside a :root rule. Its value is not checked.")
        }
        return Validation(checks: checks)
    }

    public static func inspect(_ url: URL, in directory: URL, reservedThemes: [ContentTheme] = []) throws -> Candidate {
        guard url.pathExtension.lowercased() == "css" else {
            throw ContentTheme.ThemeError.invalidMetadata("Choose a CSS (.css) file.")
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ContentTheme.ThemeError.invalidMetadata("Choose a regular CSS file, not a folder or symbolic link.")
        }
        guard let size = values.fileSize, size <= 1_048_576 else {
            throw ContentTheme.ThemeError.invalidMetadata("Theme files must be no larger than 1 MB.")
        }
        // Bound the actual read too, in case the file grows after checking its size.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1_048_577) ?? Data()
        guard data.count <= 1_048_576 else {
            throw ContentTheme.ThemeError.invalidMetadata("Theme files must be no larger than 1 MB.")
        }
        guard let css = String(data: data, encoding: .utf8) else {
            throw ContentTheme.ThemeError.invalidMetadata("Save the CSS file using UTF-8 text encoding.")
        }
        let existing = try ContentThemeAuthoring.existingThemes(in: directory) + reservedThemes
        return Candidate(filename: url.lastPathComponent, css: css,
                         validation: validate(css: css, existingThemes: existing,
                            filenameIsAvailable: !FileManager.default.fileExists(atPath: directory.appendingPathComponent(url.lastPathComponent).path)), data: data)
    }
}

/// Checks CSS's basic structure without interpreting declaration values or trying
/// to reproduce WebKit's cascade and error recovery.
private enum CSSStructure {
    static func failure(in css: String) -> String? {
        let input = Array(css)
        var index = 0
        var delimiters: [Character] = []
        var ruleHeader = ""
        let whitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}"))
        while index < input.count {
            let character = input[index]
            if character == "/", index + 1 < input.count, input[index + 1] == "*" {
                index += 2
                while index + 1 < input.count, !(input[index] == "*" && input[index + 1] == "/") { index += 1 }
                guard index + 1 < input.count else { return "Close the CSS comment with */." }
                index += 2
                continue
            }
            if character == "\"" || character == "'" {
                if delimiters.isEmpty { ruleHeader.append("?") }
                let quote = character
                index += 1
                var closed = false
                while index < input.count {
                    if input[index] == "\\" { index = min(index + 2, input.count) }
                    else if input[index] == quote { index += 1; closed = true; break }
                    else if input[index].isNewline { return "Close the quoted CSS string before the end of the line." }
                    else { index += 1 }
                }
                guard closed else { return "Close the quoted CSS string with \(quote)." }
                continue
            }
            if character == "\\" {
                if delimiters.isEmpty { ruleHeader.append("?") }
                index = min(index + 2, input.count)
                continue
            }
            switch character {
            case "{", "(", "[":
                if delimiters.isEmpty {
                    if character == "{" {
                        guard !ruleHeader.trimmingCharacters(in: whitespace).isEmpty else {
                            return "Add a selector or at-rule before the CSS block."
                        }
                        ruleHeader = ""
                    } else { ruleHeader.append(character) }
                }
                delimiters.append(character)
            case "}", ")", "]":
                let expected: Character = character == "}" ? "{" : (character == ")" ? "(" : "[")
                guard delimiters.last == expected else { return "The CSS contains an unmatched \(character)." }
                delimiters.removeLast()
            case ";" where delimiters.isEmpty:
                guard ruleHeader.trimmingCharacters(in: whitespace).hasPrefix("@") else {
                    return "Put CSS declarations inside a selector { … } block."
                }
                ruleHeader = ""
            default:
                if delimiters.isEmpty { ruleHeader.append(character) }
            }
            index += 1
        }
        if let opening = delimiters.last {
            let closing: Character = opening == "{" ? "}" : (opening == "(" ? ")" : "]")
            return "Close the CSS \(opening) with \(closing)."
        }
        guard ruleHeader.trimmingCharacters(in: whitespace).isEmpty else {
            return "Complete the CSS rule with a { … } block, or end an at-rule with a semicolon."
        }
        return nil
    }
}

/// Shared with normal theme loading so metadata means the same thing after import.
struct ContentThemeMetadata {
    var hasLeadingComment = false
    var fields: [String: String] = [:]
    var duplicates: Set<String> = []

    var hasValidAppearance: Bool {
        fields["appearance"].flatMap { ContentThemeAppearance(rawValue: $0.lowercased()) } != nil
    }

    init(_ css: String) {
        let source = css.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
        guard source.hasPrefix("/*"), let end = source.range(of: "*/") else { return }
        hasLeadingComment = true
        for line in source[source.index(source.startIndex, offsetBy: 2)..<end.lowerBound].split(whereSeparator: \.isNewline) {
            var field = line.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("@family:") { field = "@family " + field.dropFirst("@family:".count) }
            guard field.hasPrefix("@") else { continue }
            let parts = field.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let key = parts.first else { continue }
            let name = String(key)
            if fields[name] != nil { duplicates.insert(name) }
            else { fields[name] = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespaces) : "" }
        }
    }
}

/// A structural scan only: comments, strings, functions and nested selectors must
/// not masquerade as declarations. Values are intentionally never interpreted.
private enum RootPaletteDeclarations {
    static func names(in css: String) -> Set<String> {
        let input = Array(css.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}"))))
        var cleaned: [Character] = []
        var index = 0
        while index < input.count {
            let character = input[index]
            if character == "/", index + 1 < input.count, input[index + 1] == "*" {
                index += 2
                while index + 1 < input.count, !(input[index] == "*" && input[index + 1] == "/") { index += 1 }
                index = min(index + 2, input.count)
                cleaned.append(" ")
            } else if character == "\"" || character == "'" {
                let quote = character
                cleaned.append("?")
                index += 1
                while index < input.count {
                    if input[index] == "\\" { index = min(index + 2, input.count) }
                    else if input[index] == quote { index += 1; break }
                    else { index += 1 }
                }
            } else if character == "\\", index + 1 < input.count {
                cleaned.append(contentsOf: ["?", "?"])
                index += 2
            } else {
                cleaned.append(character)
                index += 1
            }
        }
        // An explicit stack keeps hostile deeply nested CSS off the call stack.
        var rootContexts = [false]
        var statement = ""
        var parentheses = 0
        var brackets = 0
        var valueBraces = 0
        var names: Set<String> = []
        func declaration(_ text: String) -> String? {
            guard let colon = text.firstIndex(of: ":") else { return nil }
            let property = text[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            return property.hasPrefix("--") ? property : nil
        }
        func record() {
            if rootContexts.last == true, let property = declaration(statement) { names.insert(property) }
            statement = ""
        }
        for character in cleaned {
            if character == "(" { parentheses += 1 }
            if character == ")" { parentheses = max(0, parentheses - 1) }
            if character == "[" { brackets += 1 }
            if character == "]" { brackets = max(0, brackets - 1) }
            guard parentheses == 0, brackets == 0 else { statement.append(character); continue }
            if valueBraces > 0 {
                if character == "{" { valueBraces += 1 }
                if character == "}" { valueBraces -= 1 }
                continue
            }
            switch character {
            case "{":
                if declaration(statement) != nil {
                    valueBraces = 1
                    continue
                }
                let header = statement.trimmingCharacters(in: .whitespacesAndNewlines)
                let isRoot = header.split(separator: ",").contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines) == ":root"
                }
                let conditional = ["@media", "@supports", "@container", "@layer", "@starting-style"].contains {
                    header == $0 || header.hasPrefix($0 + " ") || header.hasPrefix($0 + "(")
                }
                rootContexts.append(isRoot || (rootContexts.last == true && conditional))
                statement = ""
            case "}":
                record()
                if rootContexts.count > 1 { rootContexts.removeLast() }
            case ";": record()
            default: statement.append(character)
            }
        }
        return names
    }
}
