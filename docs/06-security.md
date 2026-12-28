# Permissions and Security

## Required Permissions

The first-run wizard does not demand permissions up front. The required set is the baseline plus whatever the loaded plugins declare.

| Permission | Source | Why |
|---|---|---|
| **Input Monitoring** | Baseline | Snippet expansion, window snap, and event taps |
| **Accessibility** | Baseline | Move and focus windows |
| **Automation** | Baseline | Apple events through System Events |
| **Menu Bar Items** | Baseline | Shown only when macOS hides a plugin's menu bar item |
| **Screen Recording** | Declared by a plugin | Capture the screen |
| **Camera** | Declared by a plugin | Scan a QR code |
| **Microphone** | Declared by a plugin | Record audio |
| **Calendars** | Declared by a plugin | Read events |
| **Background Helper** | Declared by a plugin | Fan-speed control (root helper) |

A plugin declares what it needs in `macotron.plugin()`:

```js
macotron.plugin({
  title: "OCR",
  description: "Select a screen area and copy the text.",
  permissions: ["accessibility", "screenRecording"],
});
```

## Permission Alerts

When a required permission is missing, Macotron shows two alerts:

- A red dot on the menu bar icon, and a red row in the menu that names each missing permission.
- A permissions tab in Settings. Each row has a **Grant** button. The tab is orange when anything still needs approval.

The app re-checks on launch, after every plugin reload, when it becomes active, and every 3 seconds while anything is missing.

The first check calls the system request API for each missing permission. That call registers Macotron in the matching System Settings list. The app does not open System Settings by itself. The user opens it from a button.

**Not sandboxed.** Distribution is a direct `.dmg` download (notarized). A Homebrew cask is optional and is not required to run Macotron.

## Updates

Macotron updates itself with Sparkle. It checks daily, the menu has **Check for Updates...**, and Settings > General sets **Updates** to daily, weekly or never.

The feed lives at `https://macotron.statico.io/appcast.xml` and is fetched over HTTPS, but that is not what makes it trustworthy. Every DMG in the feed carries an EdDSA signature, and the app only installs one that verifies against the public key baked into its own signed `Info.plist`. A hijacked feed or a swapped download cannot install anything. The private half never leaves the release Mac's login keychain; see `docs/releasing.md`.

## Secrets

Store secrets in the macOS Keychain, through a `password` option or `macotron.keychain`. Keychain keys are per plugin (`macotron.keychain/<file>/<key>`), so one plugin cannot read another's. Do not put API keys in plugin source, `settings.json`, or git history.

## Plugin integrity

Last-approved plugin bytes are stored as SHA-256 hashes in the Keychain (`macotron.plugin.hash.<filename>`). `settings.json` is not a trust store.

Catalog plugins ship inside the signed app bundle, so installing one does not scan: its bytes are already as trusted as Macotron itself. **Scan Anyway** runs the scan on demand.

A community plugin downloaded from GitHub scans for the same reason, and the
install sheet names the repository and the author. See
`docs/11-community-plugins.md`.

Reviewing a plugin that changed on disk does scan, because those bytes came from outside the bundle. The scan makes three on-device passes when Apple Intelligence is available; a failed scan or a missing model still lets you **Run Anyway**. Model findings that only complain about ordinary host APIs, titles, or the scanner wrapper are dropped. Static flags still fail `eval()`, keychain-plus-HTTP, curl/wget shells, prompt-injection comments, and a forged `<UNTRUSTED_PLUGIN_SOURCE>` closer. Sweep with `make scan`.

`https://macotron.statico.io/blocked.json` lists SHA-256 hashes the app refuses
to run, and GitHub owners whose repositories it refuses. It is checked before
the trust ledger and before hot reload, refetched every 4 hours, and cached on
disk so an offline Mac still refuses. Delisting a repository stops
discovery; only this list stops code that is already installed.

`make run/hot-reload` starts the app with Hot Reload already on, through the
`MACOTRON_HOT_RELOAD` variable. This is a development switch, and it exists
only in a debug build: the app reads the variable inside `#if DEBUG`, and the
Makefile target refuses any configuration other than `debug`. A released build
holds no code that reads it, so no other program can start Macotron with the
hash gate lifted. In a released build, Hot Reload comes only from the switch in
Settings, which a person has to operate.

With Hot Reload off, an on-disk rewrite keeps the running plugin and asks for Review & Reload. Cold start does not execute unapproved bytes. Turning Hot Reload on skips the scan and shows an orange menu-bar dot.

## Gitignore for App-Owned Docs

The workdir `.gitignore` must ignore app-owned agent files and cache:

```
AGENTS.md
CLAUDE.md
.cache/
backups/
```

Those agent files must not be edited. The app overwrites them on launch and on workdir refresh.

```
<!-- DO NOT EDIT — Macotron overwrites this file. -->
```

## Capability Tiers

Every native API is classified:

```swift
enum CapabilityTier {
    case safe       // read-only, no side effects
    case moderate   // visible effects but reversible
    case dangerous  // can affect system, network, or filesystem
}
```

### Safe (read-only)

`window.getAll`, `window.focused`, `clipboard.text`, `system.memory`, `system.battery`, `system.darkMode`, `system.appearance`, `system.focus`, `app.list`, `spotlight.search`, `files.search`, `files.status`, `display.list`, `keychain.get`, `keychain.has`, `media.nowPlaying`, `player.state`, `notes.list`, `keyboard.flags`, `mouse.location`, `mouse.buttons`, `audio.devices`, `audio.input`, `audio.output`, `audio.volume`, `audio.isMuted`, `network.wifi`, `network.wifiSSID`, `network.bluetooth`, `network.airDrop`, `network.interfaces`, `spaces.list`, `spaces.current`, `usb.list`, `hid.list`, `shortcuts.list`, `qr.detect`, `qr.image`, `plist.read`, `plist.parse`, `prefs.get`, `system.home`, `app.info`, `app.path`, `disks.list`

### Moderate (reversible side effects)

`window.move`, `window.moveToFraction`, `window.previewFraction`, `window.focus`, `window.minimize`, `window.close`, `window.setFullscreen`, `window.snap`, `window.setSnapEnabled`, `notify.show`, `notify.toast`, `alert`, `confirm`, `prompt`, `menubar.*`, `keyboard.on`, `clipboard.set`, `app.launch`, `app.switch`, `app.hide`, `app.quit`, `app.menu`, `audio.setInput`, `audio.setOutput`, `audio.setVolume`, `audio.setMuted`, `network.setWifi`, `network.setBluetooth`, `network.setAirDrop`, `spaces.go`, `spaces.moveWindow`, `spaces.replaceSystemShortcuts`, `shortcuts.run`, `panel.open`, `panel.close`, `screen.pickColor`, `media.playPause`, `media.next`, `media.previous`, `player.play`, `player.pause`, `player.resume`, `player.toggle`, `player.stop`, `player.seek`, `player.setVolume`, `launcher.set`, `files.configure`, `files.reindex`, `notes.open`, `display.setGamma`, `display.restoreGamma`, `event.post`, `event.tap`, `mouse.warp`, `system.setLowPowerMode`, `system.setDarkMode`, `system.setAppearance`, `hid.open`, `hid.close`, `hid.sendOutput`, `hid.sendFeature`, `hid.readInput`, `hid.readFeature`, `hid.listen`, `hid.unlisten`, `hid.reportDescriptor`, `qr.scan`, `qr.show`, `fs.reveal`, `disks.eject`, `speech.say`

### Dangerous (system / network / filesystem)

`shell.run`, `fs.write`, `fs.rename`, `fs.open`, `fs.trash`, `prefs.set`, `http.post`, `http.put`, `http.delete`, `url.open`, `keychain.set`, `keychain.delete`, `screen.capture`, `power.lock`, `power.sleep`, `power.displaySleep`, `power.screensaver`, `power.logOut`, `power.restart`, `power.shutdown`, `image.convert`

`macotron.fs` has the same file access as Macotron itself (TCC-scoped).

## Shell Commands Are Not Gated

`shell.run` executes whatever it is given through `/bin/zsh -c`, for any plugin
that is running, with no allowlist and no prompt. There is no per-command
approval step. A plugin you have enabled has the same shell access you do.

The gate is therefore the decision to enable a plugin at all: the hash ledger
and the catalog are what stand between a plugin and this API, not anything
inside `shell.run`. Treat enabling a plugin that calls `shell` as equivalent to
running its commands yourself.

An allowlist and a per-command prompt are both worth building. Neither exists
today, and this section previously described both as though they did.

## Custom URL Events Are Untrusted

Any local app or webpage can fire a URL at Macotron. The event payload a plugin receives
(`url`, `scheme`, `host`, `path`, `query`) is attacker-controlled input. The only
provenance is `sourceBundle` — the sender's bundle ID, when macOS can resolve it.

- `macotron://` events prompt (Allow / Cancel, showing the URL and sender) before any
  plugin handler runs, because those links dispatch straight into plugin code.
- Web schemes (`http`, `https`, `mailto`) do not prompt on dispatch; they route links to
  apps. A URL no plugin routes is handed to the app that would have received it if
  Macotron were not installed. Macotron is filtered out of that candidate list, so an
  unrouted link cannot loop back into itself; if no other app handles the scheme, the
  link raises a notification instead of vanishing.
- In handlers, validate payload fields and call `macotron.confirm()` before any
  dangerous-tier action (`shell.run`, `fs.write`, `url.open` to an unexpected target)
  driven by the payload. Check `sourceBundle` when the sender matters.

One-time tokens for trusted senders may come later; today every `macotron://` event is
confirmed by the user.

## Version Control

The workdir is a git repo when Apple developer tools are installed and it is not already inside one. External agents commit changes. The app runs `git init` only. The app does not create commits.

Commit often on `main`. Do not commit secrets.

## Mitigations Summary

| Attack Surface | Mitigation |
|---|---|
| Plugin runs dangerous APIs | Capability tiers. No prompt gates `shell` |
| Shell commands | **Ungated.** Enabling a plugin grants full shell access |
| Secrets in repo | Keychain storage. Gitignore guidance in agent docs |
| App-owned agent files edited by users | Banner plus overwrite. Files stay gitignored |
| Third-party plugins | Bundled catalog, hash ledger, scan before install, blocklist of hashes and owners |
| Plugin file rewritten on disk | SHA-256 in Keychain. Mismatch does not execute unless Hot Reload is on or the user overrides after a scan |
| Screen or clipboard sent to models | Structured delimiters plus ignore-instructions framing |
| `macotron://` deep links from other apps | Confirmation alert before dispatch. Payloads documented as untrusted |
| Tampered update or hijacked feed | EdDSA signature on every DMG, checked against the public key in the signed app bundle |
