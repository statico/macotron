# Project Structure

This layout matches the host-shell redesign.

## Repo Layout

```
macotron/
├── Makefile                         # build, run, bundle
├── Package.swift                    # Swift Package Manager manifest
├── Indexer/                         # Rust file indexer (macotron-index), see 12-file-index.md
├── Vendor/
│   └── quickjs-ng/                  # QuickJS source
├── Examples/plugins/                # built-in plugins, copied into the bundle's Catalog
├── Resources/
│   ├── Catalog/catalog.json         # built-in catalog metadata
│   ├── Info.plist
│   ├── io.statico.macotron.helper.plist  # launchd plist for the privileged helper
│   ├── Macotron.entitlements        # Entitlements (no sandbox)
│   ├── Macotron.icon/               # Icon Composer source, compiled by actool
│   └── banner.png
├── Sources/
│   ├── Macotron/                    # App entry point + AppDelegate
│   ├── MacotronUI/                  # Wizard, settings, menu bar, launcher
│   ├── MacotronEngine/              # QuickJS engine, EventBus, plugin loader
│   ├── Modules/                     # Native → JS bridge modules
│   ├── AI/                          # Providers for macotron.ai (plugin API)
│   ├── MacotronHelper/              # Privileged helper (fan control via SMC)
│   ├── SMCKit/                      # SMC reads and writes
│   └── PluginScanCLI/               # Plugin scanner CLI behind `make scan`
├── site/                            # macotron.statico.io; site/docs/src is the doc source
├── docs/
└── Tests/
```

The redesign removes in-app agent UI and agent loop types. Do not keep `AgentSession`, `ChatSession`, `SnippetAutoFix`, or agent progress panels as product surfaces.

## User Workdir

The user picks one directory. That directory is the plugins workdir. It is a git repo when Apple developer tools are installed.

```
<user-chosen>/
├── .git/
├── .gitignore               # ignores AGENTS.md, CLAUDE.md, .cache/, backups/
├── settings.json            # launcher hotkey, UI prefs, plugin options
├── README.md                # human (seeded once if missing)
├── AGENTS.md                # app-owned — do not edit
├── CLAUDE.md                # app-owned — do not edit
├── plugins/
│   └── *.js
├── data/                    # localStorage.json for plugins
├── .cache/                  # bytecode, macotron.d.ts (gitignored)
└── backups/                 # plugins deleted from Settings (gitignored)
```

Only `pluginsDirectory` can live in UserDefaults. All other settings live in `settings.json`.

See [10-plugins-workdir.md](10-plugins-workdir.md).

