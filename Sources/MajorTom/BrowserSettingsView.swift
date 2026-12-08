import AppKit
import MajorTomAppKitSupport
import MajorTomCore
import SwiftUI

struct BrowserSettingsView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var store = ApplicationServices.settings
    @ObservedObject private var cloud = ApplicationServices.cloud
    @ObservedObject private var themes = ApplicationServices.themes
    @State private var themeRadioGroup = ContentThemeRadioGroup()
    @State private var isDefaultGeminiBrowser = false
    @State private var defaultBrowserError: String?
    @State private var showsThemeImport = false

    var body: some View {
        TabView {
            general
                .tabItem { Label("General", systemImage: "gear") }
            appearance
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
            networking
                .tabItem { Label("Networking", systemImage: "network") }
            qualityOfLife
                .tabItem { Label("Quality of Life", systemImage: "wand.and.stars") }
            DataManagementSettingsView()
                .tabItem { Label("Data Management", systemImage: "internaldrive") }
            TrustedIdentitiesSettingsView()
                .tabItem { Label("Privacy & Security", systemImage: "lock.shield") }
        }
        .padding(20)
        .frame(width: 760, height: 430)
    }

    private var general: some View {
        Form {
            TextField("Homepage", text: store.binding(\.homepage))
            Picker("Search provider", selection: store.binding(\.searchProvider)) {
                Text("Kennedy").tag(SearchProvider.kennedy)
                Text("TLGS").tag(SearchProvider.tlgs)
                Text("Custom").tag(SearchProvider.custom)
            }
            if store.preferences.searchProvider == .custom {
                TextField("Custom search endpoint", text: store.binding(\.customSearchEndpoint))
            }
            Section("Default Gemini browser") {
                Button("Make Major Tom the Default Gemini Browser") {
                    makeMajorTomDefault()
                }
                .disabled(isDefaultGeminiBrowser)

                if isDefaultGeminiBrowser {
                    Label("Major Tom is the default Gemini browser", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            Section("iCloud Syncing") {
                LabeledContent("CloudKit Data") {
                    Label(cloud.status.label, systemImage: "icloud")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .frame(width: 360, alignment: .trailing)
                        .frame(minHeight: 34)
                }
                HStack {
                    Button("Sync Now") {
                        NativeTabCoordinator.shared.publishCloudTabsIfNeeded()
                        cloud.refresh()
                    }
                    if cloud.status == .removed {
                        Button("Re-upload This Mac’s Data…") {
                            Task { await cloud.reuploadAfterCloudDataRemoval() }
                        }
                    }
                }
                Text("iCloud is used to keep the following data in sync: bookmarks, homepage, search provider, Client certificates and their approved capsules and paths, and All Quality of Life settings. A list of the current open windows and tabs can be viewed from other computers via Major Tom's iCloud Tabs feature.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Restore Default Settings", role: .destructive) {
                        store.restoreDefaultSettings()
                    }
                }
                Text("Restores browser settings only. Trusted capsule identities and client certificates are kept.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { refreshDefaultBrowserStatus() }
        .alert("Couldn’t Set Default Gemini Browser", isPresented: defaultBrowserErrorPresented) {
            Button("OK", role: .cancel) { defaultBrowserError = nil }
        } message: {
            Text(defaultBrowserError ?? "Launch Services could not update the default application.")
        }
    }

    private var defaultBrowserErrorPresented: Binding<Bool> {
        Binding(
            get: { defaultBrowserError != nil },
            set: { if !$0 { defaultBrowserError = nil } }
        )
    }

    private func refreshDefaultBrowserStatus() {
        isDefaultGeminiBrowser = GeminiDefaultApplication.isMajorTomDefault
    }

    private func makeMajorTomDefault() {
        GeminiDefaultApplication.makeMajorTomDefault { error in
            Task { @MainActor in
                if let error {
                    defaultBrowserError = error.localizedDescription
                } else {
                    refreshDefaultBrowserStatus()
                }
            }
        }
    }

    private var appearance: some View {
        Form {
            Section("Application Appearance") {
                Picker(selection: store.binding(\.applicationAppearance)) {
                    Text("Use System").tag(ApplicationAppearance.system)
                    Text("Always Light").tag(ApplicationAppearance.light)
                    Text("Always Dark").tag(ApplicationAppearance.dark)
                } label: {
                    settingLabel("Application appearance", description: "Choose a light or dark appearance for windows and controls, or follow the system setting.")
                }
                .accessibilityHint("Choose a light or dark appearance for windows and controls, or follow the system setting.")
            }
            Section("Content") {
                Picker(selection: store.binding(\.contentAppearance)) {
                    Text("Use System").tag(ContentAppearance.system)
                    Text("Always Light").tag(ContentAppearance.light)
                    Text("Always Dark").tag(ContentAppearance.dark)
                } label: {
                    settingLabel("Content appearance", description: "Use a light or dark theme for page content, or follow the system setting.")
                }
                .accessibilityHint("Use a light or dark theme for page content, or follow the system setting.")
            }
            Section("Content Theme") {
                VStack(alignment: .leading, spacing: 8) {
                    ContentThemeModeButton(mode: .family, title: "Use theme family",
                        explanation: "Choose a matched pair of light and dark themes for page content.",
                        selection: store.binding(\.contentThemeSelection), group: themeRadioGroup)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Choose a matched pair of light and dark themes for page content.")
                            .font(.callout).foregroundStyle(.secondary)
                        familyPicker
                    }
                    .padding(.leading, 22)
                    ContentThemeModeButton(mode: .individual, title: "Choose individual themes",
                        explanation: "Choose light and dark themes separately for page content.",
                        selection: store.binding(\.contentThemeSelection), group: themeRadioGroup)
                        .padding(.top, 8)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Choose light and dark themes separately for page content.")
                            .font(.callout).foregroundStyle(.secondary)
                        VStack(spacing: 8) {
                            contentThemePicker("Light theme", appearance: .light, selection: \.lightContentTheme)
                            contentThemePicker("Dark theme", appearance: .dark, selection: \.darkContentTheme)
                        }
                        .disabled(store.preferences.contentThemeSelection != .individual)
                    }
                    .padding(.leading, 22)
                }
                HStack {
                    Button("Import Theme…") { showsThemeImport = true }
                    Button("Open Themes Folder…") { themes.openCustomThemesInFinder() }
                }
                if let error = themes.error {
                    Text(error)
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).help(error)
                }
            }
            Section {
                Picker("Content width", selection: store.binding(\.contentWidth)) {
                    Text("Narrow").tag(ContentWidth.narrow)
                    Text("Wide").tag(ContentWidth.wide)
                    Text("Full").tag(ContentWidth.full)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsThemeImport) {
            ContentThemeImportSheet(themes: themes) { _ in }
        }
    }

    private func settingLabel(_ title: String, description: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Text(description).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(description)
    }

    private var familyPicker: some View {
        LabeledContent("Theme family") {
            Button {
                ContentThemeFamilyPickerSelection.shared.prepare()
                openWindow(id: "content-theme-families")
            } label: {
                Text(store.preferences.contentThemeFamily?.name ?? "Choose a Family…")
                Image(systemName: "chevron.right")
            }
            .accessibilityLabel("Choose theme family")
            .accessibilityValue(store.preferences.contentThemeFamily?.name ?? "None")
        }
        .disabled(store.preferences.contentThemeSelection != .family || themes.families.isEmpty)
    }

    private func contentThemePicker(
        _ title: String, appearance: ContentThemeAppearance,
        selection: WritableKeyPath<BrowserPreferences, String>
    ) -> some View {
        let selected = store.preferences[keyPath: selection]
        let label = themes.themes.first { $0.id == selected }?.label
            ?? ContentTheme.fallback(in: themes.themes, for: appearance).label
        return LabeledContent(title) {
            Button {
                ContentThemePickerSelection.shared.prepare(for: appearance)
                openWindow(id: "content-themes")
            } label: {
                Text(label)
                Image(systemName: "chevron.right")
            }
            .accessibilityLabel("Choose \(title.lowercased())")
            .accessibilityValue(label)
        }
        .help("Preview and choose any theme for the \(appearance.label.lowercased()) content setting.")
    }

    private var networking: some View {
        Form {
            Toggle("Open web links through a Gemini proxy", isOn: proxyEnabled)
            if let proxy = store.preferences.proxy {
                TextField("Proxy host", text: Binding(
                    get: { proxy.host },
                    set: { updateProxy(host: $0) }
                ))
                TextField("Proxy port", value: Binding(
                    get: { Int(proxy.port) },
                    set: { updateProxy(port: UInt16(clamping: $0)) }
                ), format: .number.grouping(.never))
            }
            Text("A Gemini proxy converts web pages to Gemtext so web links open inside Major Tom.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private var qualityOfLife: some View {
        Form {
            Section("Inline Formatting") {
                Text("Recognize commonly inline formatting conventions in text. Formatting characters remain visible, so none of the original text is altered, only its presentation.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle(isOn: store.binding(\.renderingOptions.recognizesEmphasis)) {
                    inlineFormattingLabel("Italicize text between single asterisks",
                                          marker: "*", example: Text("text").italic())
                }
                Toggle(isOn: store.binding(\.renderingOptions.recognizesUnderscoreEmphasis)) {
                    inlineFormattingLabel("Italicize text between underscore characters",
                                          marker: "_", example: Text("text").italic())
                }
                Toggle(isOn: store.binding(\.renderingOptions.recognizesStrongEmphasis)) {
                    inlineFormattingLabel("Bold text between double asterisks",
                                          marker: "**", example: Text("text").bold())
                }
                Toggle(isOn: store.binding(\.renderingOptions.recognizesInlineCode)) {
                    inlineFormattingLabel("Monospace text between backticks",
                                          marker: "`", example: Text("text").monospaced())
                }
            }
            Section("Images") {
                Picker("Automatically Load Same-Capsule Images", selection: store.binding(\.sameCapsuleImageLoading)) {
                    Text("Off").tag(SameCapsuleImageLoading.off)
                    Text("When Visible").tag(SameCapsuleImageLoading.whenVisible)
                }
                .help("Load a same-capsule image when its link first becomes visible. You can always click an image link to load it.")
                Stepper(value: store.binding(\.imageRequestInterval), in: 1...60, step: 1) {
                    Text("Image Request Interval: \(Duration.seconds(store.preferences.imageRequestInterval).formatted(.units(allowed: [.seconds], width: .wide)))")
                }
                .help("Minimum time between inline image requests to a capsule. Cached images appear immediately.")
                Text("Cached images appear immediately. Other images wait for this interval, including when a page first opens. Capsules that ask Major Tom to slow down are given progressively longer pauses.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle(isOn: store.binding(\.showsFavicons)) {
                    settingLabel("Show capsule favicons", description: "Show a capsule’s emoji beside its address and on its tab.")
                }
                Button("About the Favicon Proposal") {
                    NativeTabCoordinator.shared.openLocation(URL(string: "gemini://mozz.us/files/rfc_gemini_favicon.gmi")!)
                }
                .buttonStyle(.link)
                .font(.callout)
                .help("Read Mozz’s favicon proposal in a new browser tab.")
                Toggle(isOn: store.binding(\.automaticallyLoadsDataImages)) {
                    settingLabel("Display data: URI images", description: "Automatically display embedded data: URI images.")
                }
            }
            Section("Text and Links") {
                Toggle(
                    "Collapse consecutive quote lines",
                    isOn: store.binding(\.renderingOptions.collapsesConsecutiveQuotes)
                )
                Text("Renders a run of quote lines as one continuous quotation instead of separate blocks.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle(
                    "Render ANSI colors in preformatted text",
                    isOn: store.binding(\.renderingOptions.rendersANSIColors)
                )
                Toggle(
                    "Include ANSI background colors",
                    isOn: store.binding(\.renderingOptions.rendersANSIBackgroundColors)
                )
                .disabled(!store.preferences.renderingOptions.rendersANSIColors)
                Text("Some capsules color their ASCII art with terminal escape codes. Major Tom brightens or darkens each color so it stays readable on your content theme. Background colors are applied only where the capsule also sets a text color, because a background on its own can hide the text underneath it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle(
                    "Show link type hints",
                    isOn: store.binding(\.renderingOptions.showsLinkHints)
                )
                Text("Marks each link with where it leads: \u{2192} elsewhere in this capsule, \u{21D2} to another capsule, \u{1F310} out to the web, \u{1F5BC}\u{FE0F} an image, \u{1F4E7} an email address.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func inlineFormattingLabel(_ title: String, marker: String, example: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
            Text("e.g. \(marker)\(example)\(marker)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(Text("Example: \(marker)\(example)\(marker)"))
    }

    private var proxyEnabled: Binding<Bool> {
        Binding(
            get: { store.preferences.proxy != nil },
            set: { enabled in
                var updated = store.preferences
                // 1994 is Stargate's default listening port; 8080 was a leftover from
                // when this setting meant an HTTP CONNECT proxy.
                updated.proxy = enabled ? GeminiProxyConfiguration(host: "localhost", port: 1_994) : nil
                store.preferences = updated
            }
        )
    }

    private func updateProxy(host: String? = nil, port: UInt16? = nil) {
        guard var proxy = store.preferences.proxy else { return }
        if let host { proxy.host = host }
        if let port { proxy.port = port }
        var updated = store.preferences
        updated.proxy = proxy
        store.preferences = updated
    }
}

private struct DataManagementSettingsView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var store = ApplicationServices.settings
    @ObservedObject private var browsingData = ApplicationServices.browsingData
    @State private var browsingRange: BrowsingDataTimeRange = .last24Hours
    @State private var cacheRange: BrowsingDataTimeRange = .last24Hours
    @ObservedObject private var userDataDeletion = ApplicationServices.userDataDeletion

    var body: some View {
        Form {
            Section("History and Cache") {
                Text("Clear navigation information, history, and cached content on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                    clearingRow(.clearBrowsingData, range: $browsingRange)
                    clearingRow(.emptyCaches, range: $cacheRange)
                }
            }
            Section("User Data") {
                Text("Manage bookmarks, certificates, and identities saved on this Mac and in iCloud.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Button("Show Bookmarks") {
                            NativeTabCoordinator.shared.openLocation(InternalPage.bookmarks.url)
                        }
                        .help("Open the bookmarks manager in a new browser tab.")
                        Button("Manage Certificates and Identities") {
                            NativeTabCoordinator.shared.openLocation(InternalPage.clientCertificates.url)
                        }
                        .help("Open the client certificate and identity manager in a new browser tab.")
                    }
                    Divider()
                    HStack {
                        Button("Delete User Data…", role: .destructive) {
                            confirmDeleteUserData()
                        }
                        .help("Permanently delete bookmarks, client identities, and local capsule trust, and reset the homepage.")
                        if userDataDeletion.isDeleting {
                            ProgressView().controlSize(.small)
                            Text("Deleting…").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(browsingData.isClearing || userDataDeletion.isDeleting)
    }

    private func clearingRow(_ action: BrowsingDataAction, range: Binding<BrowsingDataTimeRange>) -> some View {
        GridRow {
            Picker("\(action.title) Time Range", selection: range) {
                ForEach(BrowsingDataTimeRange.allCases) { range in
                    Text(range.title).tag(range)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 160)
            .help("Choose Last 24 Hours or Everything for \(action.title).")
            Button("\(action.title)…", role: .destructive) {
                browsingData.present(action, range: range.wrappedValue)
                openWindow(id: "browsing-data")
            }
            .help(action == .clearBrowsingData
                  ? "Clear history, Back/Forward visits, input drafts, and cached content for the selected period."
                  : "Discard cached pages, images, and favicons while keeping history and navigation destinations.")
        }
    }

    private func confirmDeleteUserData() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete User Data?"
        alert.informativeText = """
            Permanently deletes your bookmarks, resets your homepage, and deletes client certificates, private keys, and capsule assignments. It also clears trusted capsule identities on this Mac.

            Bookmark, homepage, and certificate metadata changes sync through iCloud, deleting or resetting that data on your other devices. Keys stored in iCloud Keychain are also deleted there. Capsule trust is cleared only on this Mac.

            This action can’t be undone.
            """
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        let delete = alert.addButton(withTitle: "Delete User Data")
        delete.hasDestructiveAction = true

        let respond: (NSApplication.ModalResponse) -> Void = { response in
            // NSAlert assigns 1_000 to its first button and increments for each
            // following button. Cancel is deliberately first/default; deletion needs
            // an explicit activation of the second button.
            guard response.rawValue == 1_001 else { return }
            Task { @MainActor in
                await deleteUserData()
            }
        }
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    private func deleteUserData() async {
        do {
            try await userDataDeletion.delete()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Could Not Delete All User Data"
            alert.informativeText = UserDataDeletion.message(for: error)
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}

private struct TrustedIdentitiesSettingsView: View {
    @State private var identities: [TrustedServerIdentity] = []
    private let store = ApplicationServices.storage.trust

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if identities.isEmpty {
                ContentUnavailableView(
                    "No Trusted Capsules",
                    systemImage: "lock.shield",
                    description: Text("Capsule identities appear here after their first connection.")
                )
            } else {
                List(identities, id: \.endpoint) { identity in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(identity.endpoint.host):\(identity.endpoint.port)")
                            Text(identity.publicKeySHA256)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("Remove Trust", role: .destructive) {
                            Task {
                                try? await store?.removeTrust(for: identity.endpoint)
                                await reload()
                            }
                        }
                    }
                }
            }
        }
        .task { await reload() }
    }

    @MainActor
    private func reload() async {
        identities = await store?.allIdentities() ?? []
    }
}
