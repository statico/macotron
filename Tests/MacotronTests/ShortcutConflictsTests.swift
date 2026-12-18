import Testing
@testable import MacotronUI

@Suite("ShortcutConflicts")
struct ShortcutConflictsTests {
    @Test("empty and unbound combos are ignored")
    func normalize() {
        #expect(ShortcutConflicts.normalize("") == nil)
        #expect(ShortcutConflicts.normalize("  ") == nil)
        #expect(ShortcutConflicts.normalize("none") == nil)
        #expect(ShortcutConflicts.normalize("Cmd+Space") == "cmd+space")
    }

    @Test("launcher vs plugin hotkey is a conflict")
    func launcherVsPlugin() {
        let plugin = ModuleSummary(
            filename: "demo.js",
            title: "Windows",
            description: "",
            hotkeys: [PluginCommandSummary(id: "demo.js/Left", name: "Left Half", shortcut: "cmd+space")]
        )
        let claims = ShortcutConflicts.claims(launcher: "cmd+space", apps: [], modules: [plugin])
        #expect(ShortcutConflicts.pluginHasConflict("demo.js", in: claims))
        #expect(ShortcutConflicts.warning(for: ShortcutConflicts.launcherID, combo: "cmd+space", in: claims) == "Also used by Windows · Left Half")
    }

    @Test("disabled plugins do not count")
    func disabledIgnored() {
        let plugin = ModuleSummary(
            filename: "demo.js",
            title: "Windows",
            description: "",
            hotkeys: [PluginCommandSummary(id: "demo.js/Left", name: "Left Half", shortcut: "cmd+space")],
            isEnabled: false
        )
        let claims = ShortcutConflicts.claims(launcher: "cmd+space", apps: [], modules: [plugin])
        #expect(!ShortcutConflicts.pluginHasConflict("demo.js", in: claims))
        #expect(ShortcutConflicts.warning(for: ShortcutConflicts.launcherID, combo: "cmd+space", in: claims) == nil)
    }

    @Test("app shortcut vs command is a conflict")
    func appVsCommand() {
        let plugin = ModuleSummary(
            filename: "demo.js",
            title: "Notes",
            description: "",
            commands: [PluginCommandSummary(id: "cmd-1", name: "New Note", shortcut: "ctrl+opt+n")]
        )
        let app = AppShortcutSummary(id: "com.apple.Notes", name: "Notes", shortcut: "ctrl+opt+n")
        let claims = ShortcutConflicts.claims(launcher: "cmd+space", apps: [app], modules: [plugin])
        #expect(ShortcutConflicts.warning(for: "command:cmd-1", combo: "ctrl+opt+n", in: claims) == "Also used by Notes")
        #expect(ShortcutConflicts.pluginHasConflict("demo.js", in: claims))
    }

    @Test("two plugins sharing a combo both conflict")
    func twoPlugins() {
        let a = ModuleSummary(
            filename: "a.js",
            title: "Windows",
            description: "",
            hotkeys: [PluginCommandSummary(id: "a/left", name: "Left", shortcut: "ctrl+opt+left")]
        )
        let b = ModuleSummary(
            filename: "b.js",
            title: "Grid",
            description: "",
            hotkeys: [PluginCommandSummary(id: "b/left", name: "Left", shortcut: "ctrl+opt+left")]
        )
        let claims = ShortcutConflicts.claims(launcher: "cmd+space", apps: [], modules: [a, b])
        #expect(ShortcutConflicts.pluginHasConflict("a.js", in: claims))
        #expect(ShortcutConflicts.pluginHasConflict("b.js", in: claims))
        #expect(ShortcutConflicts.warning(for: "hotkey:a/left", combo: "ctrl+opt+left", in: claims) == "Also used by Grid · Left")
    }

    @Test("cleared plugin shortcuts are ignored")
    func unboundIgnored() {
        let plugin = ModuleSummary(
            filename: "demo.js",
            title: "Windows",
            description: "",
            hotkeys: [PluginCommandSummary(id: "demo.js/Left", name: "Left Half", shortcut: "none")]
        )
        let claims = ShortcutConflicts.claims(launcher: "cmd+space", apps: [], modules: [plugin])
        #expect(!ShortcutConflicts.pluginHasConflict("demo.js", in: claims))
    }

    @Test("entries list every source with the store it writes, cleared plugin hotkeys included")
    func entriesCoverEverySource() {
        let plugin = ModuleSummary(
            filename: "w.js",
            title: "Windows",
            description: "",
            options: [ModuleOption(key: "grid", label: "Grid", type: "keybinding", currentValue: "")],
            hotkeys: [PluginCommandSummary(id: "w.js/Left", name: "Left Half", shortcut: "none")],
            commands: [PluginCommandSummary(id: "w.js/Zoom", name: "Zoom", shortcut: "cmd+shift+z")]
        )
        let rows = [
            AppShortcutSummary(id: "com.apple.Safari", name: "Safari", shortcut: "cmd+1"),
            AppShortcutSummary(id: "launcher:files//tmp/a.pdf", name: "a.pdf", shortcut: "cmd+2", source: "Launcher"),
            AppShortcutSummary(id: HostCommands.quitID, name: "Quit Macotron", shortcut: "cmd+3", source: "Macotron"),
        ]
        let entries = ShortcutConflicts.entries(launcher: "opt+space", apps: rows, modules: [plugin])
        #expect(entries.map(\.target) == [
            .launcherHotkey,
            .command("com.apple.Safari"),
            .command("launcher:files//tmp/a.pdf"),
            .command(HostCommands.quitID),
            .pluginHotkey("w.js/Left"),
            .command("w.js/Zoom"),
            .option(file: "w.js", key: "grid"),
        ])
        #expect(entries.map(\.source) == ["Macotron", "Applications", "Launcher", "Macotron", "Windows", "Windows", "Windows"])
        // Cleared rows stay listed but never conflict.
        #expect(ShortcutConflicts.claims(launcher: "opt+space", apps: rows, modules: [plugin]).count == 5)
        #expect(entries.filter { ShortcutConflicts.matches($0, query: "pdf") }.map(\.name) == ["a.pdf"])
        #expect(entries.filter { ShortcutConflicts.matches($0, query: "windows") }.count == 3)
    }

    @Test("a hotkey bound from the plugin's own keybinding option is one row, not a conflict")
    func optionDrivenHotkey() {
        let options = [ModuleOption(key: "toggle", label: "Turn on or off", type: "keybinding", currentValue: "ctrl+opt+h")]
        let hotkeys = ShortcutConflicts.hotkeys([
            PluginCommandSummary(id: "pointer.js/Pointer", name: "Pointer", shortcut: "ctrl+opt+h"),
            PluginCommandSummary(id: "pointer.js/Other", name: "Other", shortcut: "none"),
        ], notOwnedBy: options)
        #expect(hotkeys.map(\.name) == ["Other"])
        let plugin = ModuleSummary(filename: "pointer.js", title: "Pointer", description: "",
                                   options: options, hotkeys: hotkeys)
        let claims = ShortcutConflicts.claims(launcher: "opt+space", apps: [], modules: [plugin])
        #expect(claims.map(\.target) == [.launcherHotkey, .option(file: "pointer.js", key: "toggle")])
        #expect(!ShortcutConflicts.pluginHasConflict("pointer.js", in: claims))
    }
}
