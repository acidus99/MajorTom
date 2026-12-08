import AppKit
import Combine
import Foundation
import MajorTomAppKitSupport
import MajorTomCore

@MainActor
final class ContentThemeStore: ObservableObject {
    @Published private(set) var themes: [ContentTheme] = []
    @Published private(set) var families: [ContentThemeFamily] = []
    @Published private(set) var resolved: ResolvedContentTheme?
    @Published private(set) var error: String?
    let themeDidChange = PassthroughSubject<Void, Never>()

    private let directory: URL?
    private let settings: BrowserSettingsStore
    private var watchers: [any DispatchSourceFileSystemObject] = []
    private var cancellables = Set<AnyCancellable>()
    private var appearanceObservation: NSKeyValueObservation?
    private var catalogGeneration = 0
    private var catalogTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var resolutionTask: Task<Void, Never>?
    private var generation = 0
    private var pendingSelection: (theme: ContentTheme, appearance: ContentThemeAppearance)?
    private var hasLoadedCatalog = false
    private var catalogError: String?
    private var customFilesToWatch: [URL] = []

    init(settings: BrowserSettingsStore, directory: URL?) {
        self.settings = settings
        self.directory = directory
        reloadThemes()
        settings.preferencesDidChange
            .sink { [weak self] _ in self?.resolveSelection() }
            .store(in: &cancellables)
        // Application appearance is applied to individual windows; the application's
        // effectiveAppearance continues to represent macOS, independently of that setting.
        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.resolveSelection() }
        }
    }

    func openCustomThemesInFinder() {
        do {
            guard let directory else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard NSWorkspace.shared.open(directory) else { throw CocoaError(.fileReadUnknown) }
            reloadThemes()
        } catch { self.error = error.localizedDescription }
    }

    func createTheme(name: String, appearance: ContentThemeAppearance, copying original: ContentTheme?) async throws -> ContentTheme {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let reservedThemes = themes
        let author = original == nil ? newThemeAuthor : nil
        let url = try await Task.detached(priority: .utility) {
            try ContentThemeAuthoring.create(in: directory, name: name, appearance: appearance, author: author, copying: original, reservedThemes: reservedThemes)
        }.value
        reloadThemes()
        await waitForCatalog()
        guard let theme = themes.first(where: { $0.id == "custom/" + url.lastPathComponent }) else {
            throw CocoaError(.fileReadUnknown)
        }
        return theme
    }

    private var newThemeAuthor: String {
        let user = ProcessInfo.processInfo
        return "\(user.fullUserName) (\(user.userName))"
    }

    func inspectTheme(at url: URL) async throws -> ContentThemeImport.Candidate {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let reservedThemes = themes
        return try await Task.detached(priority: .userInitiated) {
            try ContentThemeImport.inspect(url, in: directory, reservedThemes: reservedThemes)
        }.value
    }

    func createThemeFamily(name: String, copying original: ContentThemeFamily? = nil) async throws -> (family: ContentThemeFamily, members: [ContentTheme]) {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let reservedThemes = themes
        let author = original == nil ? newThemeAuthor : nil
        let originals: [ContentTheme]?
        if let original {
            guard let light = themes.first(where: { $0.id == original.lightTheme }),
                  let dark = themes.first(where: { $0.id == original.darkTheme }) else {
                throw ContentThemeAuthoring.AuthoringError.incompleteFamily
            }
            originals = [light, dark]
        } else {
            originals = nil
        }
        let urls = try await Task.detached(priority: .utility) {
            try ContentThemeAuthoring.createFamily(in: directory, name: name, author: author, copying: originals, reservedThemes: reservedThemes)
        }.value
        reloadThemes()
        await waitForCatalog()
        let ids = urls.map { "custom/" + $0.lastPathComponent }
        guard let family = families.first(where: { ids.contains($0.lightTheme) && ids.contains($0.darkTheme) }) else {
            throw CocoaError(.fileReadUnknown)
        }
        return (family, ids.compactMap { id in themes.first { $0.id == id } })
    }

    func importTheme(_ candidate: ContentThemeImport.Candidate) async throws -> ContentTheme {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let reservedThemes = themes
        let url = try await Task.detached(priority: .utility) {
            try ContentThemeAuthoring.importTheme(candidate, in: directory, reservedThemes: reservedThemes)
        }.value
        reloadThemes()
        await waitForCatalog()
        guard let theme = themes.first(where: { $0.id == "custom/" + url.lastPathComponent }) else {
            throw CocoaError(.fileReadUnknown)
        }
        return theme
    }

    func openInEditor(_ theme: ContentTheme) throws {
        try openInEditor(customFileURLs(for: [theme]))
    }

    func openInEditor(_ family: ContentThemeFamily) throws {
        try openInEditor(customFileURLs(for: members(of: family)))
    }

    func revealInFinder(_ theme: ContentTheme) throws {
        NSWorkspace.shared.activateFileViewerSelecting(try customFileURLs(for: [theme]))
    }

    func revealInFinder(_ family: ContentThemeFamily) throws {
        NSWorkspace.shared.activateFileViewerSelecting(try customFileURLs(for: members(of: family)))
    }

    func moveToTrash(_ theme: ContentTheme) async throws {
        try await moveToTrash(customFileURLs(for: [theme]))
    }

    func moveToTrash(_ family: ContentThemeFamily) async throws {
        try await moveToTrash(customFileURLs(for: members(of: family)))
    }

    private func members(of family: ContentThemeFamily) throws -> [ContentTheme] {
        guard family.isCustom, families.contains(family),
              let light = themes.first(where: { $0.id == family.lightTheme }),
              let dark = themes.first(where: { $0.id == family.darkTheme }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return [light, dark]
    }

    private func customFileURLs(for requested: [ContentTheme]) throws -> [URL] {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        return try requested.map { theme in
            guard theme.isCustom, themes.contains(where: { $0.id == theme.id }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let filename = String(theme.id.dropFirst("custom/".count))
            guard !filename.isEmpty, (filename as NSString).lastPathComponent == filename else {
                throw CocoaError(.fileNoSuchFile)
            }
            let url = directory.appendingPathComponent(filename)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileReadNoPermission)
            }
            return url
        }
    }

    private func openInEditor(_ urls: [URL]) throws {
        var failed = false
        for url in urls {
            if !NSWorkspace.shared.open(url) { failed = true }
        }
        if failed { throw CocoaError(.fileReadUnknown) }
    }

    private func moveToTrash(_ urls: [URL]) async throws {
        // Finder may move only some files before reporting an error. Always reload
        // the actual files so incomplete families and saved selections are repaired.
        let result = await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(urls) { moved, error in
                continuation.resume(returning: (moved.count, error))
            }
        }
        reloadThemes()
        await waitForCatalog()
        if let error = result.1 { throw error }
        guard result.0 == urls.count else { throw CocoaError(.fileWriteUnknown) }
    }

    func waitUntilReady() async {
        await waitForCatalog()
        while resolved == nil, let task = resolutionTask {
            let requestedGeneration = generation
            await task.value
            if generation == requestedGeneration { break }
        }
    }

    private func waitForCatalog() async {
        while let task = catalogTask {
            let requestedGeneration = catalogGeneration
            await task.value
            if requestedGeneration == catalogGeneration { return }
        }
    }

    private func reloadThemes() {
        catalogGeneration += 1
        catalogTask?.cancel()
        let directory = directory
        let previous = themes
        catalogTask = Task { @MainActor [weak self] in
            let catalog = await Task.detached(priority: .utility) {
                var themes: [ContentTheme] = []
                var errors: [String] = []
                var customFiles: [URL] = []
                do {
                    let bundled = try ContentTheme.loadBundledThemes(in: ContentTheme.bundledDirectory)
                    themes += bundled.themes
                    errors += bundled.errors
                } catch { errors.append(error.localizedDescription) }
                do {
                    guard let directory else { throw CocoaError(.fileNoSuchFile) }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let custom = try ContentTheme.loadCustomThemes(in: directory)
                    themes += custom.themes
                    errors += custom.errors
                    customFiles = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                        .filter { $0.pathExtension.lowercased() == "css" }
                } catch { errors.append(error.localizedDescription) }
                let unique = ContentThemeCatalog.enforcingUniqueNames(in: themes, previous: previous)
                themes = unique.themes
                errors += unique.errors
                let familyCatalog = ContentThemeFamily.catalog(in: themes)
                errors += familyCatalog.errors
                return (themes: themes, families: familyCatalog.families, errors: errors, customFiles: customFiles)
            }.value
            guard let self, !Task.isCancelled else { return }
            hasLoadedCatalog = true
            themes = catalog.themes
            families = catalog.families
            customFilesToWatch = catalog.customFiles
            catalogError = catalog.errors.isEmpty ? nil : catalog.errors.joined(separator: "\n")
            error = catalogError
            watchThemes()
            resolveSelection()
        }
    }

    private func watchThemes() {
        watchers.forEach { $0.cancel() }
        watchers.removeAll()
        // Watch files for in-place writes and their directories for replacement/deletion.
        // The custom folder's parent also observes recreation after the folder is removed.
        var urls = [ContentTheme.bundledDirectory]
        if let directory { urls += [directory, directory.deletingLastPathComponent()] }
        for theme in themes {
            let root = theme.isCustom ? directory : ContentTheme.bundledDirectory
            if let root { urls.append(root.appendingPathComponent((theme.id as NSString).lastPathComponent)) }
        }
        // Rejected files need watching too, so fixing an in-place save reloads them.
        urls += customFilesToWatch
        for url in Set(urls) {
            let descriptor = open(url.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .attrib], queue: .main
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor in self?.scheduleRefresh() }
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            watchers.append(source)
        }
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.reloadThemes()
        }
    }

    private func resolveSelection() {
        // Do not reconcile against an initial empty catalog while its files are loading.
        guard hasLoadedCatalog else { return }
        settings.reconcileContentThemes(in: themes)
        let systemIsDark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let selection = ContentTheme.selected(
            in: themes, preferences: settings.preferences, systemIsDark: systemIsDark
        )
        if pendingSelection?.theme == selection.theme, pendingSelection?.appearance == selection.appearance { return }
        generation += 1
        let requestedGeneration = generation
        resolutionTask?.cancel()
        pendingSelection = nil
        guard resolved?.theme != selection.theme || resolved?.appearance != selection.appearance else { return }
        pendingSelection = selection
        resolutionTask = Task { @MainActor [weak self] in
            do {
                let result = try await ContentThemeResolver().resolve(selection.theme, appearance: selection.appearance)
                guard let self, !Task.isCancelled, generation == requestedGeneration else { return }
                pendingSelection = nil
                resolved = result
                self.error = catalogError
                themeDidChange.send()
            } catch {
                guard let self, !Task.isCancelled, generation == requestedGeneration else { return }
                pendingSelection = nil
                self.error = "Couldn’t load \(selection.theme.name): \(error.localizedDescription)"
            }
        }
    }
}
