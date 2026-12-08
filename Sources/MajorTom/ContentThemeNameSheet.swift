import MajorTomCore
import SwiftUI

struct ThemeCreation: Identifiable {
    let id = UUID()
    let original: ContentTheme?
    let name: String
}

struct ThemeNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var appearance: ContentThemeAppearance
    @State private var isCreating = false
    @State private var error: String?
    @FocusState private var nameIsFocused: Bool
    enum Purpose {
        case create, copy(ContentTheme), family, copyFamily(ContentThemeFamily)
    }
    let purpose: Purpose
    let create: (String, ContentThemeAppearance) async throws -> Void

    init(
        suggestedName: String, appearance: ContentThemeAppearance, purpose: Purpose,
        create: @escaping (String, ContentThemeAppearance) async throws -> Void
    ) {
        _name = State(initialValue: suggestedName)
        _appearance = State(initialValue: appearance)
        self.purpose = purpose
        self.create = create
    }

    private var title: String {
        switch purpose {
        case .create: "Create Theme"
        case .copy: "Copy Theme"
        case .family: "Create Theme Family"
        case .copyFamily: "Copy Theme Family"
        }
    }

    private var nameLabel: String {
        switch purpose {
        case .family, .copyFamily: "Family name"
        default: "Theme name"
        }
    }

    private var actionTitle: String {
        switch purpose {
        case .copy, .copyFamily: "Create Copy"
        default: "Create"
        }
    }

    private var editorDescription: String {
        switch purpose {
        case .family, .copyFamily:
            "The files will open in your default editor. Saving changes will automatically update the preview and tabs using them."
        default:
            "The file will open in your default editor. Saving changes will automatically update the preview and tabs using it."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.headline)
            if case .copy(let original) = purpose {
                Text(original.isCustom
                     ? "Create a custom copy of “\(original.name)” to modify."
                     : "Built-in themes cannot be modified. Create a custom copy of “\(original.name)” to modify.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if case .family = purpose {
                Text("Create matching light and dark themes with this name.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if case .copyFamily(let family) = purpose {
                Text("Create a custom family prefilled with the light and dark themes from “\(family.name)”.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            TextField(nameLabel, text: $name).focused($nameIsFocused)
                .disabled(isCreating)
            if case .create = purpose {
                Picker("Starting colors", selection: $appearance) {
                    Text("Light").tag(ContentThemeAppearance.light)
                    Text("Dark").tag(ContentThemeAppearance.dark)
                }
                .pickerStyle(.menu)
                .help("Choose the light or dark starting palette for the new theme.")
                .disabled(isCreating)
            }
            Text(editorDescription)
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if isCreating { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(isCreating)
                Button(actionTitle) {
                    isCreating = true
                    Task {
                        do { try await create(name, appearance) }
                        catch { self.error = error.localizedDescription }
                        isCreating = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isCreating || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear { nameIsFocused = true }
        .interactiveDismissDisabled(isCreating)
    }
}
