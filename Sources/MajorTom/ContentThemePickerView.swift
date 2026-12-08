import AppKit
import MajorTomAppKitSupport
import MajorTomCore
import SwiftUI
import WebKit

/// Both Settings entries target the same window, with independent saved slots.
@MainActor
final class ContentThemePickerSelection: ObservableObject {
    static let shared = ContentThemePickerSelection()
    @Published var slot = ContentThemeAppearance.light
    @Published var themeID: String?

    func prepare(for slot: ContentThemeAppearance) {
        self.slot = slot
        let preferences = ApplicationServices.settings.preferences
        let id = slot == .light ? preferences.lightContentTheme : preferences.darkContentTheme
        let themes = ApplicationServices.themes.themes
        let selected = themes.first { $0.id == id } ?? ContentTheme.fallback(in: themes, for: slot)
        themeID = selected.id.isEmpty ? nil : selected.id
    }
}

struct ContentThemePickerView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @ObservedObject private var selection = ContentThemePickerSelection.shared
    @ObservedObject private var themes = ApplicationServices.themes
    @ObservedObject private var settings = ApplicationServices.settings
    @State private var creation: ThemeCreation?
    @State private var showsImport = false
    @State private var actionError: String?
    @State private var themeToTrash: ContentTheme?
    @State private var previewHTML: String?
    @State private var previewError: String?
    @State private var previewAppearance = ContentThemeAppearance.light
    @State private var previewedIdentity: String?
    @State private var expandedFolders: Set<String> = []

    private var selectedTheme: ContentTheme? {
        themes.themes.first { $0.id == selection.themeID }
    }

    private var previewIdentity: String {
        "\(selection.slot.rawValue)\n\(selectedTheme?.css ?? "")"
    }

    var body: some View {
        ContentThemePickerLayout {
            List(selection: $selection.themeID) {
                Section("Built-in") {
                    themeSection(isCustom: false)
                }
                Section("Custom") {
                    themeSection(isCustom: true)
                }
            }
            .listStyle(.sidebar)
            .accessibilityLabel("Content themes")

        } detail: {
            ContentThemePreviewPane(theme: selectedTheme, html: previewHTML, error: previewError, appearance: previewAppearance,
                copyTheme: { theme in creation = ThemeCreation(original: theme, name: ContentThemeAuthoring.suggestedCopyName(for: theme)) },
                editTheme: { theme in
                    do { try themes.openInEditor(theme) }
                    catch { actionError = error.localizedDescription }
                })
        } footer: {
            if let error = themes.error {
                Text(error)
                    .font(.callout).foregroundStyle(.secondary)
                    .textSelection(.enabled).lineLimit(2).help(error)
                    .padding([.top, .horizontal])
            }
            HStack {
                Button("Import Theme…") { showsImport = true }
                    .help("Import a Major Tom CSS theme and check its requirements.")
                Button("Create Theme…") {
                    creation = ThemeCreation(original: nil, name: "Untitled Theme")
                }
                Spacer()
                Button("Cancel") { dismissWindow(id: "content-themes") }
                    .keyboardShortcut(.cancelAction)
                Button("Use Theme") { useSelectedTheme() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedTheme == nil || previewedIdentity != previewIdentity || previewError != nil)
            }
            .padding()
        }
        .navigationTitle("Choose \(selection.slot.label) Content Theme")
        .preferredColorScheme(applicationColorScheme)
        .onAppear { revealSelectedTheme() }
        .onChange(of: selection.themeID) { _, _ in revealSelectedTheme() }
        .onChange(of: selectedTheme?.appearance) { _, _ in revealSelectedTheme() }
        .onChange(of: themes.themes) { previous, current in
            guard let id = selection.themeID,
                  previous.contains(where: { $0.id == id }),
                  !current.contains(where: { $0.id == id }) else { return }
            selection.prepare(for: selection.slot)
        }
        .task(id: previewIdentity) { await refreshPreview() }
        .sheet(isPresented: $showsImport) {
            ContentThemeImportSheet(themes: themes) { selection.themeID = $0.id }
        }
        .sheet(item: $creation) { request in
            ThemeNameSheet(
                suggestedName: request.name, appearance: selection.slot, purpose: request.original.map { .copy($0) } ?? .create
            ) { name, appearance in
                let theme = try await themes.createTheme(name: name, appearance: appearance, copying: request.original)
                selection.themeID = theme.id
                creation = nil
                do { try themes.openInEditor(theme) }
                catch { actionError = "The theme was created, but couldn’t be opened: \(error.localizedDescription)" }
            }
        }
        .alert("Couldn’t Complete Theme Action", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .alert("Move “\(themeToTrash?.label ?? "")” to the Trash?", isPresented: Binding(
            get: { themeToTrash != nil }, set: { if !$0 { themeToTrash = nil } }
        ), presenting: themeToTrash) { theme in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Move to Trash", role: .destructive) {
                Task {
                    do { try await themes.moveToTrash(theme) }
                    catch { actionError = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("The theme’s CSS file will be moved to the Trash. If it’s in use, a replacement theme will be selected.")
        }
    }

    private func themeSection(isCustom: Bool) -> some View {
        let sectionThemes = themes.themes.filter { $0.isCustom == isCustom }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return Group {
            themeFolder(.light, themes: sectionThemes, isCustom: isCustom)
            themeFolder(.dark, themes: sectionThemes, isCustom: isCustom)
            ForEach(sectionThemes.filter { $0.appearance == .both }) { theme in
                themeRow(theme)
            }
        }
    }

    private func themeFolder(_ appearance: ContentThemeAppearance, themes: [ContentTheme], isCustom: Bool) -> some View {
        let children = themes.filter { $0.appearance == appearance }
        let id = folderID(for: appearance, isCustom: isCustom)
        return Group {
            if !children.isEmpty {
                DisclosureGroup(isExpanded: Binding(
                    get: { expandedFolders.contains(id) },
                    set: { expanded in
                        if expanded { expandedFolders.insert(id) }
                        else { expandedFolders.remove(id) }
                    }
                )) {
                    ForEach(children) { theme in themeRow(theme) }
                } label: {
                    Label(appearance.label, systemImage: "folder")
                }
                .tag(id)
            }
        }
    }

    private func folderID(for appearance: ContentThemeAppearance, isCustom: Bool) -> String {
        "folder:\(isCustom ? "custom" : "built-in"):\(appearance.rawValue)"
    }

    private func revealSelectedTheme() {
        guard let theme = selectedTheme, theme.appearance != .both else { return }
        expandedFolders.insert(folderID(for: theme.appearance, isCustom: theme.isCustom))
    }

    private func themeRow(_ theme: ContentTheme) -> some View {
        Text(theme.name)
            .tag(theme.id)
            .contextMenu {
                if theme.isCustom {
                    Button("Reveal in Finder") {
                        do { try themes.revealInFinder(theme) }
                        catch { actionError = error.localizedDescription }
                    }
                    Button("Edit") {
                        do { try themes.openInEditor(theme) }
                        catch { actionError = error.localizedDescription }
                    }
                }
                Button("Copy…") {
                    creation = ThemeCreation(original: theme, name: ContentThemeAuthoring.suggestedCopyName(for: theme))
                }
                if theme.isCustom {
                    Divider()
                    Button("Move to Trash…", role: .destructive) { themeToTrash = theme }
                }
            }
    }

    private var applicationColorScheme: ColorScheme? {
        switch settings.preferences.applicationAppearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private func refreshPreview() async {
        previewHTML = nil
        previewError = nil
        previewedIdentity = nil
        guard let theme = selectedTheme else { return }
        let appearance = theme.renderingAppearance(for: selection.slot)
        do {
            let resolved = try await ContentThemeResolver().resolve(theme, appearance: appearance)
            try Task.checkCancellation()
            previewAppearance = appearance
            previewHTML = ContentThemePreviewDocument.render(theme: theme, appearance: appearance, palette: resolved.palette)
            previewedIdentity = previewIdentity
        } catch {
            if !Task.isCancelled { previewError = error.localizedDescription }
        }
    }

    private func useSelectedTheme() {
        guard let theme = selectedTheme else { return }
        var preferences = settings.preferences
        preferences.contentThemeSelection = .individual
        if selection.slot == .light { preferences.lightContentTheme = theme.id }
        else { preferences.darkContentTheme = theme.id }
        settings.preferences = preferences
        dismissWindow(id: "content-themes")
    }
}
