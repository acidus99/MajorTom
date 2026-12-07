import MajorTomCore
import SwiftUI
import UniformTypeIdentifiers

/// One sheet supplies authoring help, the complete check results, and import errors.
/// Status symbols are read-only; the reader cannot bypass a failed requirement.
struct ContentThemeImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var themes: ContentThemeStore
    let didImport: (ContentTheme) -> Void
    @State private var choosingFile = false
    @State private var showsDetails = false
    @State private var candidate: ContentThemeImport.Candidate?
    @State private var validation: ContentThemeImport.Validation?
    @State private var filename: String?
    @State private var error: String?
    @State private var isBusy = false
    @State private var isImporting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Import CSS Theme").font(.headline)
            Text("Choose a CSS file written for Major Tom. Every required check must pass before it can be imported.")
                .font(.callout).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Requirement.allCases) { requirement in
                    requirementRow(requirement)
                }
            }
            .padding(.vertical, 4)

            if let filename {
                Label(filename, systemImage: "doc")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(filename)
            }
            if let conflictSummary {
                Text(conflictSummary).font(.callout).foregroundStyle(.secondary)
            }
            if !failures.isEmpty {
                DisclosureGroup("Show Details", isExpanded: $showsDetails) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
                                Text(failure).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .font(.callout).textSelection(.enabled).padding(.top, 8)
                    }
                    .frame(maxHeight: 140)
                }
            }
            HStack {
                Button(filename == nil ? "Choose CSS File…" : "Choose Another File…") { choosingFile = true }
                    .disabled(isBusy)
                    .help("Choose one UTF-8 CSS file, no larger than 1 MB.")
                Spacer()
                if isBusy {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(isImporting ? "Importing theme" : "Checking theme")
                }
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(isBusy)
                Button("Import") { importTheme() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy || candidate == nil || validation?.isValid != true)
            }
        }
        .padding(24)
        .frame(width: 480)
        .interactiveDismissDisabled(isBusy)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.css]) { result in
            switch result {
            case .success(let url): checkFile(url)
            case .failure(let error): self.error = error.localizedDescription
            }
        }
    }

    private var failures: [String] {
        (validation?.checks.compactMap(\.failure) ?? []) + (error.map { [$0] } ?? [])
    }

    private var conflictSummary: String? {
        if validation?.checks.contains(where: { $0.id == "uniqueName" && !$0.passed }) == true,
           validation?.checks.first(where: { $0.id == "name" })?.passed == true,
           validation?.checks.first(where: { $0.id == "appearance" })?.passed == true {
            return "This theme’s name and appearance are unavailable."
        }
        if validation?.checks.contains(where: { $0.id == "filename" && !$0.passed }) == true {
            return "A file with this filename already exists."
        }
        if error != nil { return "Couldn’t import this CSS file." }
        return nil
    }

    private func requirementRow(_ requirement: Requirement) -> some View {
        let checks = validation?.checks.filter { requirement.checkIDs.contains($0.id) } ?? []
        let passed: Bool? = requirement == .css && validation == nil && error != nil && filename != nil
            ? false : (checks.isEmpty ? nil : checks.allSatisfy(\.passed))
        let symbol = passed.map { $0 ? "checkmark.circle.fill" : "xmark.octagon.fill" } ?? "square"
        let color: Color = passed.map { $0 ? .green : .red } ?? .secondary
        let status = passed.map { $0 ? "Passed" : "Failed" } ?? "Not checked"
        return Label {
            Text(requirement.rawValue)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .help(requirement.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(requirement.rawValue): \(status)")
    }

    private enum Requirement: String, CaseIterable, Identifiable {
        case css = "Valid CSS file"
        case frontmatter = "Has metadata comment"
        case name = "Has @name attribute"
        case appearance = "Has valid @appearance attribute"
        case description = "Has @description attribute"
        case colors = "Defines 5 required colors"

        var id: String { rawValue }
        var checkIDs: [String] {
            switch self {
            case .css: ["syntax"]
            case .frontmatter: ["comment", "metadata"]
            case .name: ["name"]
            case .appearance: ["appearance"]
            case .description: ["description"]
            case .colors: ContentThemeImport.paletteVariables
            }
        }
        var help: String {
            switch self {
            case .css: "A UTF-8 CSS file, no larger than 1 MB, with matching braces, parentheses, and brackets, and closed comments and strings."
            case .frontmatter: "Start with a /* … */ metadata comment. Metadata keys must not repeat."
            case .name: "Include a nonempty @name in the metadata comment."
            case .appearance: "Use light, dark, or both for @appearance. A name may have one light and one dark theme; both reserves both appearances."
            case .description: "Include a nonempty @description in the metadata comment."
            case .colors: "Declare --background, --text, --secondary-text, --link, and --accent inside :root rules. Values are not checked."
            }
        }
    }

    private func checkFile(_ url: URL) {
        candidate = nil
        validation = nil
        error = nil
        showsDetails = false
        filename = url.lastPathComponent
        isBusy = true
        Task { @MainActor in
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                isBusy = false
            }
            do {
                let result = try await themes.inspectTheme(at: url)
                candidate = result
                validation = result.validation
                showsDetails = false
            } catch { self.error = error.localizedDescription }
        }
    }

    private func importTheme() {
        guard let candidate, validation?.isValid == true else { return }
        isBusy = true
        isImporting = true
        error = nil
        Task { @MainActor in
            defer { isBusy = false; isImporting = false }
            do {
                let theme = try await themes.importTheme(candidate)
                didImport(theme)
                dismiss()
            } catch let validation as ContentThemeImport.Validation {
                self.validation = validation
            } catch {
                self.error = error.localizedDescription
                self.candidate = nil
            }
        }
    }
}
