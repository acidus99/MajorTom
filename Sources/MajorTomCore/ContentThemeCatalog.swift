import Foundation

/// A name can have one light and one dark member; both occupies both appearances.
/// A conflicting external edit keeps its last accepted in-memory theme.
public enum ContentThemeCatalog {
    public static func enforcingUniqueNames(
        in themes: [ContentTheme], previous: [ContentTheme] = []
    ) -> (themes: [ContentTheme], errors: [String]) {
        let builtIn = themes.filter { !$0.isCustom }
        let custom = themes.filter(\.isCustom)
        let previousByID = Dictionary(uniqueKeysWithValues: previous.filter(\.isCustom).map { ($0.id, $0) })
        var rejected: Set<String> = []
        for theme in custom {
            let conflictsWithBuiltIn = builtIn.contains { ContentThemeAuthoring.namesCollide($0, theme) }
            let conflictsWithCustom = custom.contains { $0.id != theme.id && ContentThemeAuthoring.namesCollide($0, theme) }
            let keepsAcceptedName = previousByID[theme.id].map {
                ContentThemeAuthoring.namesMatch($0.name, theme.name) && $0.appearance == theme.appearance
            } ?? false
            if conflictsWithBuiltIn || (conflictsWithCustom && !keepsAcceptedName) {
                rejected.insert(theme.id)
            }
        }
        // A retained old name also stays reserved. Iterate to cover a chain of
        // simultaneous external renames without selecting an arbitrary winner.
        var changed = true
        while changed {
            changed = false
            let retained = rejected.compactMap { previousByID[$0] }
            for theme in custom where !rejected.contains(theme.id) {
                if retained.contains(where: { ContentThemeAuthoring.namesCollide($0, theme) }) {
                    rejected.insert(theme.id)
                    changed = true
                }
            }
        }
        var accepted = builtIn
        var errors: [String] = []
        for theme in custom {
            if rejected.contains(theme.id) {
                let old = previousByID[theme.id]
                if let old { accepted.append(old) }
                errors.append("\((theme.id as NSString).lastPathComponent): The name “\(theme.name)” conflicts with an existing theme for \(theme.appearance.label.lowercased()) appearance. Choose a different @name or a nonconflicting @appearance."
                    + (old == nil ? " This file was not loaded." : " The last accepted version remains in use; the external file was not changed."))
            } else {
                accepted.append(theme)
            }
        }
        return (accepted, errors)
    }
}
