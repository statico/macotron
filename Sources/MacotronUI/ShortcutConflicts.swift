import Foundation
import MacotronEngine
import SwiftUI

public enum ShortcutConflicts {
    public static let launcherID = "launcher"

    /// Where a binding is stored, so changing it writes the real source.
    public enum Target: Equatable, Sendable {
        /// `settings.launcher.hotkey`.
        case launcherHotkey
        /// `settings.commandShortcuts`: host commands, plugin commands, apps,
        /// and launcher rows bound with ⌘K.
        case command(String)
        /// `settings.keyboardShortcuts`: overrides for `keyboard.on` defaults.
        case pluginHotkey(String)
        /// A `keybinding` option in `settings.pluginSettings`.
        case option(file: String, key: String)
    }

    public struct Claim: Equatable, Identifiable {
        public let id: String
        /// Normalized, or empty when the binding is cleared.
        public let combo: String
        public let label: String
        public let pluginFile: String?
        /// What the shortcut does, without its source.
        public var name: String = ""
        /// Who registered it: Macotron, Applications, Launcher, or a plugin title.
        public var source: String = ""
        public var target: Target = .launcherHotkey
    }

    public static func normalize(_ combo: String) -> String? {
        let s = combo.lowercased().trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s == CommandShortcuts.unbound { return nil }
        return s
    }

    /// Bound shortcuts only: what can actually collide.
    public static func claims(
        launcher: String,
        apps: [AppShortcutSummary],
        modules: [ModuleSummary],
        commandShortcuts: CommandShortcuts = CommandShortcuts()
    ) -> [Claim] {
        entries(launcher: launcher, apps: apps, modules: modules, commandShortcuts: commandShortcuts)
            .filter { !$0.combo.isEmpty }
    }

    /// Every hotkey Macotron registers, from every store. Plugin hotkeys and
    /// keybinding options stay listed when cleared so they can be bound again;
    /// a cleared command or launcher row has no entry left to show.
    public static func entries(
        launcher: String,
        apps: [AppShortcutSummary],
        modules: [ModuleSummary],
        commandShortcuts: CommandShortcuts = CommandShortcuts()
    ) -> [Claim] {
        var out: [Claim] = []
        func add(_ id: String, _ combo: String, label: String, file: String? = nil,
                 name: String, source: String, target: Target) {
            out.append(Claim(id: id, combo: normalize(combo) ?? "", label: label, pluginFile: file,
                             name: name, source: source, target: target))
        }
        add(launcherID, launcher, label: "Launcher", name: "Open Launcher", source: "Macotron",
            target: .launcherHotkey)
        for app in apps {
            let isHost = HostCommands.definition(for: app.id) != nil
            add(isHost ? app.id : "app:\(app.id)", app.shortcut, label: app.name,
                name: app.name, source: app.source, target: .command(app.id))
        }
        let listed = Set(apps.map(\.id))
        for host in HostCommands.all where !listed.contains(host.id) {
            let combo = commandShortcuts.combo(for: host.id)
            if normalize(combo) != nil {
                add(host.id, combo, label: host.name, name: host.name, source: "Macotron",
                    target: .command(host.id))
            }
        }
        for module in modules where module.isEnabled {
            for hotkey in module.hotkeys {
                add("hotkey:\(hotkey.id)", hotkey.shortcut, label: "\(module.title) · \(hotkey.name)",
                    file: module.filename, name: hotkey.name, source: module.title,
                    target: .pluginHotkey(hotkey.id))
            }
            for command in module.commands where normalize(command.shortcut) != nil {
                add("command:\(command.id)", command.shortcut, label: "\(module.title) · \(command.name)",
                    file: module.filename, name: command.name, source: module.title,
                    target: .command(command.id))
            }
            for option in module.options where option.type == "keybinding" {
                add("option:\(module.filename)/\(option.key)", (option.currentValue as? String) ?? "",
                    label: "\(module.title) · \(option.label)", file: module.filename,
                    name: option.label, source: module.title,
                    target: .option(file: module.filename, key: option.key))
            }
        }
        return out
    }

    /// A plugin that registers a hotkey with one of its own keybinding options
    /// holds one shortcut, not two: the option owns it, so drop the hotkey.
    public static func hotkeys(_ hotkeys: [PluginCommandSummary], notOwnedBy options: [ModuleOption]) -> [PluginCommandSummary] {
        let owned = Set(options.filter { $0.type == "keybinding" }
            .compactMap { normalize(($0.currentValue as? String) ?? "") })
        return hotkeys.filter { normalize($0.shortcut).map { !owned.contains($0) } ?? true }
    }

    /// The Shortcuts tab's filter: what it does, who owns it, or the keys,
    /// typed as either "cmd+k" or "⌘K".
    public static func matches(_ claim: Claim, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        let keys = KeyCombo.glyphs(claim.combo).joined()
        return [claim.name, claim.source, claim.combo, keys].contains { $0.localizedCaseInsensitiveContains(q) }
    }

    public static func warning(for id: String, combo: String, in claims: [Claim]) -> String? {
        guard let normalized = normalize(combo) else { return nil }
        let others = claims.filter { $0.combo == normalized && $0.id != id }.map(\.label)
        guard !others.isEmpty else { return nil }
        return "Also used by " + others.joined(separator: ", ")
    }

    public static func pluginHasConflict(_ filename: String, in claims: [Claim]) -> Bool {
        conflictedPlugins(in: claims).contains(filename)
    }

    /// Every plugin that shares a combo with something else, in one pass. The
    /// plugin list asks per row, and grouping every claim once per row is what
    /// made the tab slow to draw.
    public static func conflictedPlugins(in claims: [Claim]) -> Set<String> {
        var out: Set<String> = []
        for group in Dictionary(grouping: claims, by: \.combo).values where group.count > 1 {
            for claim in group {
                if let file = claim.pluginFile { out.insert(file) }
            }
        }
        return out
    }

    public static func hotkeyRows(from claims: [Claim]) -> [ShowHotkeysRow] {
        claims
            .sorted { lhs, rhs in
                let label = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
                if label != .orderedSame { return label == .orderedAscending }
                let combo = lhs.combo.localizedCaseInsensitiveCompare(rhs.combo)
                if combo != .orderedSame { return combo == .orderedAscending }
                return lhs.id.localizedCaseInsensitiveCompare(rhs.id) == .orderedAscending
            }
            .map { ShowHotkeysRow(id: $0.id, combo: $0.combo, label: $0.label) }
    }
}

extension SettingsState {
    /// Every row of the Shortcuts tab, bound or not.
    var shortcutEntries: [ShortcutConflicts.Claim] {
        ShortcutConflicts.entries(launcher: launcherHotkey, apps: appShortcuts, modules: moduleSummaries)
    }

    var shortcutClaims: [ShortcutConflicts.Claim] {
        if let claimsCache { return claimsCache }
        let claims = StepTimer.measure("shortcut claims") { shortcutEntries.filter { !$0.combo.isEmpty } }
        claimsCache = claims
        return claims
    }

    func shortcutWarning(id: String, combo: String) -> String? {
        ShortcutConflicts.warning(for: id, combo: combo, in: shortcutClaims)
    }

    func pluginHasShortcutConflict(_ filename: String) -> Bool {
        if let conflictCache { return conflictCache.contains(filename) }
        let conflicted = ShortcutConflicts.conflictedPlugins(in: shortcutClaims)
        conflictCache = conflicted
        return conflicted.contains(filename)
    }
}

struct ShortcutConflictNote: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
