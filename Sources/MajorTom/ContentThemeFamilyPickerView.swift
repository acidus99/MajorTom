import MajorTomAppKitSupport
import MajorTomCore
import SwiftUI

@MainActor
final class ContentThemeFamilyPickerSelection: ObservableObject {
    static let shared = ContentThemeFamilyPickerSelection()
    @Published var familyID: String?

    func prepare() {
        let families = ApplicationServices.themes.families
        let saved = ApplicationServices.settings.preferences.contentThemeFamily?.id
        familyID = families.first { $0.id == saved }?.id ?? ContentThemeFamily.fallback(in: families)?.id
    }
}

struct ContentThemeFamilyPickerView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @ObservedObject private var selection = ContentThemeFamilyPickerSelection.shared
    @ObservedObject private var themes = ApplicationServices.themes
    @ObservedObject private var settings = ApplicationServices.settings
    @State private var previewAppearance = ContentThemeAppearance.light
    @State private var lightHTML: String?
    @State private var darkHTML: String?
    @State private var previewError: String?
    @State private var previewedIdentity: String?
    @State private var showsFamilyCreation = false
    @State private var copiedFamily: ContentThemeFamily?
    @State private var actionError: String?
    @State private var familyToTrash: ContentThemeFamily?

    private var selectedFamily: ContentThemeFamily? {
        themes.families.first { $0.id == selection.familyID }
    }
    private var lightTheme: ContentTheme? { themes.themes.first { $0.id == selectedFamily?.lightTheme } }
    private var darkTheme: ContentTheme? { themes.themes.first { $0.id == selectedFamily?.darkTheme } }
    private var previewIdentity: String {
        "\(selection.familyID ?? "")\n\(lightTheme?.css ?? "")\n\(darkTheme?.css ?? "")"
    }

    var body: some View {
        ContentThemePickerLayout {
            List(selection: $selection.familyID) {
                familySection(isCustom: false)
                familySection(isCustom: true)
            }
            .listStyle(.sidebar)
            .accessibilityLabel("Theme families")
        } detail: {
            if let family = selectedFamily {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(family.name).font(.title2)
                        Spacer()
                        Button("Copy Family…") { copiedFamily = family }
                            .help("Create a custom copy of both the light and dark themes.")
                    }
                    .padding([.top, .horizontal])
                    TabView(selection: $previewAppearance) {
                        ContentThemePreviewPane(theme: lightTheme, html: lightHTML, error: previewError, appearance: .light, editTheme: editTheme)
                            .tabItem { Text("Light") }.tag(ContentThemeAppearance.light)
                        ContentThemePreviewPane(theme: darkTheme, html: darkHTML, error: previewError, appearance: .dark, editTheme: editTheme)
                            .tabItem { Text("Dark") }.tag(ContentThemeAppearance.dark)
                    }
                    .padding([.horizontal, .bottom])
                    .accessibilityLabel("Family appearance preview")
                }
            } else {
                ContentUnavailableView("Select a Theme Family", systemImage: "paintpalette",
                    description: Text("A family contains one light theme and one dark theme."))
            }
        } footer: {
            VStack(spacing: 0) {
                if let error = themes.error {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled).lineLimit(2).help(error)
                        .padding([.top, .horizontal])
                }
                HStack {
                    Button("Create Theme Family…") { showsFamilyCreation = true }
                    Spacer()
                    Button("Cancel") { dismissWindow(id: "content-theme-families") }
                        .keyboardShortcut(.cancelAction)
                    Button("Use Family") { useSelectedFamily() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(selectedFamily == nil || previewedIdentity != previewIdentity || previewError != nil)
                }
                .padding()
            }
        }
        .navigationTitle("Choose Theme Family")
        .preferredColorScheme(applicationColorScheme)
        .task(id: previewIdentity) { await refreshPreviews() }
        .sheet(isPresented: $showsFamilyCreation) {
            ThemeNameSheet(suggestedName: "Untitled Family", appearance: .light, purpose: .family) { name, _ in
                let result = try await themes.createThemeFamily(name: name)
                selection.familyID = result.family.id
                showsFamilyCreation = false
                do {
                    for member in result.members { try themes.openInEditor(member) }
                } catch {
                    actionError = "The theme family was created, but its files couldn’t be opened: \(error.localizedDescription)"
                }
            }
        }
        .sheet(item: $copiedFamily) { original in
            ThemeNameSheet(suggestedName: "\(original.name) Copy", appearance: .light, purpose: .copyFamily(original)) { name, _ in
                let result = try await themes.createThemeFamily(name: name, copying: original)
                selection.familyID = result.family.id
                copiedFamily = nil
                do {
                    for member in result.members { try themes.openInEditor(member) }
                } catch {
                    actionError = "The theme family was copied, but its files couldn’t be opened: \(error.localizedDescription)"
                }
            }
        }
        .alert("Couldn’t Complete Theme Action", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .alert("Move “\(familyToTrash?.name ?? "")” to the Trash?", isPresented: Binding(
            get: { familyToTrash != nil }, set: { if !$0 { familyToTrash = nil } }
        ), presenting: familyToTrash) { family in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Move to Trash", role: .destructive) {
                Task {
                    do { try await themes.moveToTrash(family) }
                    catch { actionError = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("Both the Light and Dark CSS files will be moved to the Trash. If the family is in use, a replacement will be selected.")
        }
        .onChange(of: themes.families) { _, current in
            if !current.contains(where: { $0.id == selection.familyID }) { selection.prepare() }
        }
    }

    private func editTheme(_ theme: ContentTheme) {
        do { try themes.openInEditor(theme) }
        catch { actionError = error.localizedDescription }
    }

    private func familySection(isCustom: Bool) -> some View {
        let families = themes.families.filter { $0.isCustom == isCustom }
        return Group {
            if !families.isEmpty {
                Section(isCustom ? "Custom" : "Built-in") {
                    ForEach(families) { family in
                        Text(family.name)
                            .tag(family.id)
                            .contextMenu {
                                if family.isCustom {
                                    Button("Reveal in Finder") {
                                        do { try themes.revealInFinder(family) }
                                        catch { actionError = error.localizedDescription }
                                    }
                                    Button("Edit") {
                                        do { try themes.openInEditor(family) }
                                        catch { actionError = error.localizedDescription }
                                    }
                                }
                                Button("Copy…") { copiedFamily = family }
                                if family.isCustom {
                                    Divider()
                                    Button("Move to Trash…", role: .destructive) { familyToTrash = family }
                                }
                            }
                    }
                }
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

    private func refreshPreviews() async {
        lightHTML = nil
        darkHTML = nil
        previewError = nil
        previewedIdentity = nil
        guard let lightTheme, let darkTheme else { return }
        let identity = previewIdentity
        do {
            let light = try await ContentThemeResolver().resolve(lightTheme, appearance: .light)
            try Task.checkCancellation()
            let dark = try await ContentThemeResolver().resolve(darkTheme, appearance: .dark)
            try Task.checkCancellation()
            lightHTML = ContentThemePreviewDocument.render(theme: lightTheme, appearance: .light, palette: light.palette)
            darkHTML = ContentThemePreviewDocument.render(theme: darkTheme, appearance: .dark, palette: dark.palette)
            previewedIdentity = identity
        } catch {
            if !Task.isCancelled { previewError = error.localizedDescription }
        }
    }

    private func useSelectedFamily() {
        guard let family = selectedFamily else { return }
        var preferences = settings.preferences
        preferences.contentThemeSelection = .family
        preferences.contentThemeFamily = family
        settings.preferences = preferences
        dismissWindow(id: "content-theme-families")
    }
}
