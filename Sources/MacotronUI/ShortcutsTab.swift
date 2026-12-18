import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum AppShortcutDraft {
    static func canSubmit(appID: String?, combo: String, existing: Set<String>) -> Bool {
        guard let appID, !appID.isEmpty, !combo.isEmpty else { return false }
        return !existing.contains(appID)
    }

    static func summary(from url: URL) -> AppShortcutSummary? {
        let resolved = url.resolvingSymlinksInPath()
        guard let bundle = Bundle(url: resolved),
              let bundleID = bundle.bundleIdentifier else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? resolved.deletingPathExtension().lastPathComponent
        let icon = NSWorkspace.shared.icon(forFile: resolved.path(percentEncoded: false))
        return AppShortcutSummary(id: bundleID, name: name, icon: icon)
    }
}

/// Every hotkey Macotron registers, from every store, in one searchable list.
/// Each change writes back to the store that owns the binding.
struct ShortcutsTab: View {
    let state: SettingsState
    @State private var selection: ShortcutConflicts.Claim.ID?
    @State private var query = ""
    @State private var adding = false

    private var rows: [ShortcutConflicts.Claim] {
        state.shortcutEntries
            .filter { ShortcutConflicts.matches($0, query: query) }
            .sorted {
                ($0.source == "Macotron" ? 0 : 1, $0.source.lowercased(), $0.name.lowercased())
                    < ($1.source == "Macotron" ? 0 : 1, $1.source.lowercased(), $1.name.lowercased())
            }
    }

    var body: some View {
        let icons = Dictionary(state.appShortcuts.map { ($0.id, $0.icon) }, uniquingKeysWith: { first, _ in first })
        VStack(spacing: 0) {
            PluginSearchField(text: $query, placeholder: "Search shortcuts")
                .padding(8)

            Table(rows, selection: $selection) {
                TableColumn("Action") { entry in
                    HStack(spacing: 8) {
                        rowIcon(entry, icons: icons)
                        Text(entry.name)
                            .lineLimit(1)
                    }
                }
                TableColumn("Source") { entry in
                    Text(entry.source)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .width(ideal: 110, max: 160)
                TableColumn("Shortcut") { entry in
                    ShortcutField(
                        shortcut: entry.combo,
                        conflict: state.shortcutWarning(id: entry.id, combo: entry.combo)
                    ) { combo in
                        save(entry, combo)
                    }
                    .frame(minWidth: 180)
                }
                .width(ideal: 220, max: 280)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .overlay {
                if rows.isEmpty {
                    Text(query.isEmpty ? "No Shortcuts" : "No Results")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }
            .onDeleteCommand(perform: clearSelected)

            Divider()

            HStack(spacing: 10) {
                plusMinus
                Spacer(minLength: 8)
                Text("Add (+) binds an app; the same shortcut hides it when it is frontmost. Press ⌘K in the launcher to bind any result.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear { state.refreshAppShortcuts() }
        .sheet(isPresented: $adding) {
            AddAppShortcutSheet(state: state) { app, combo in
                state.saveCommandShortcut?(app.id, combo)
                state.refreshAppShortcuts()
                selection = "app:\(app.id)"
                adding = false
            }
        }
    }

    /// Writes the store that owns the binding; each save path re-registers
    /// the hotkey live.
    private func save(_ entry: ShortcutConflicts.Claim, _ combo: String) {
        switch entry.target {
        case .launcherHotkey:
            state.launcherHotkey = combo
            state.saveHotkey()
        case .command(let id):
            state.saveCommandShortcut?(id, combo)
            state.refreshAppShortcuts()
        case .pluginHotkey(let id):
            state.saveKeyboardShortcut?(id, combo)
        case .option(let file, let key):
            state.saveModuleOption?(file, key, combo)
        }
    }

    @ViewBuilder
    private func rowIcon(_ entry: ShortcutConflicts.Claim, icons: [String: NSImage?]) -> some View {
        if case .command(let id) = entry.target, let icon = icons[id] ?? nil {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: entry.source == "Macotron" ? "command" : "puzzlepiece.extension")
                .frame(width: 20, height: 20)
                .foregroundStyle(.secondary)
        }
    }

    private var plusMinus: some View {
        HStack(spacing: 0) {
            Button(action: { adding = true }) {
                Image(systemName: "plus")
                    .frame(width: 28, height: 22)
            }
            .help("Add App Shortcut")
            .accessibilityLabel("Add App Shortcut")

            Divider()
                .frame(height: 14)

            Button(action: clearSelected) {
                Image(systemName: "minus")
                    .frame(width: 28, height: 22)
            }
            .disabled(selection == nil || selection == ShortcutConflicts.launcherID)
            .help("Clear Shortcut")
            .accessibilityLabel("Clear Shortcut")
        }
        .buttonStyle(.borderless)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                }
        }
    }

    private func clearSelected() {
        // The launcher keeps its hotkey: clearing it would leave no key to open it.
        guard let entry = state.shortcutEntries.first(where: { $0.id == selection }),
              entry.target != .launcherHotkey else { return }
        save(entry, "")
        selection = nil
    }
}

private struct AddAppShortcutSheet: View {
    let state: SettingsState
    var onAdd: (AppShortcutSummary, String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var selectedID: String?
    @State private var picked: AppShortcutSummary?
    @State private var combo = ""

    private var existing: Set<String> {
        Set(state.appShortcuts.map(\.id))
    }

    private var results: [AppShortcutSummary] {
        var hits = state.searchInstalledApps?(query) ?? []
        if let picked, !hits.contains(where: { $0.id == picked.id }) {
            hits.insert(picked, at: 0)
        }
        return hits
    }

    private var selected: AppShortcutSummary? {
        results.first(where: { $0.id == selectedID }) ?? picked
    }

    private var canAdd: Bool {
        AppShortcutDraft.canSubmit(appID: selected?.id, combo: combo, existing: existing)
    }

    private var duplicateSelected: Bool {
        guard let id = selected?.id else { return false }
        return existing.contains(id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add App Shortcut")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Application")
                    .foregroundStyle(.secondary)
                TextField("Search", text: $query)
                    .textFieldStyle(.roundedBorder)
                List(results, selection: $selectedID) { app in
                    HStack(spacing: 8) {
                        appIcon(app, size: 24)
                        Text(app.name)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if existing.contains(app.id) {
                            Text("Added")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .tag(app.id)
                    .contentShape(Rectangle())
                }
                .listStyle(.inset)
                .frame(minHeight: 180)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                }

                HStack {
                    Button("Other…", action: pickFromPanel)
                    if duplicateSelected {
                        Text("This application already has a shortcut.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Keyboard Shortcut")
                    .foregroundStyle(.secondary)
                HotkeyRecorderView(combo: $combo, onSave: {})
                ShortcutConflictNote(message: state.shortcutWarning(id: "app-draft", combo: combo))
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    guard let selected, canAdd else { return }
                    onAdd(selected, combo)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canAdd)
            }
        }
        .padding(20)
        .frame(width: 440, height: 460)
    }

    private func pickFromPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "Choose"
        panel.message = "Choose an application"
        guard panel.runModal() == .OK, let url = panel.url,
              let app = AppShortcutDraft.summary(from: url) else { return }
        picked = app
        selectedID = app.id
        query = app.name
    }
}

private func appIcon(_ app: AppShortcutSummary, size: CGFloat) -> some View {
    Group {
        if let icon = app.icon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "app")
                .frame(width: size, height: size)
                .foregroundStyle(.secondary)
        }
    }
}
