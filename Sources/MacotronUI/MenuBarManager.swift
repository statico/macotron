// MenuBarManager.swift — NSStatusItem + dynamic NSMenu for menubar dropdown
import AppKit
import MacotronEngine
import os

private let logger = Logger(subsystem: "io.statico.macotron", category: "menubar")

/// Small circle drawn over the status item glyph.
private final class BadgeDotView: NSView {
    var fill = NSColor.systemRed

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

/// What the status item badges, when more than one thing wants to be seen.
/// Warnings outrank the hot reload mode, which outranks plugin updates: a
/// missing permission is the one that stops the app working.
public enum MenuBarBadge: Equatable {
    case none
    case permissions
    case review
    case hotReload
    case updates

    public static func state(
        missingPermissions: Bool,
        pendingReviewCount: Int,
        hotReload: Bool,
        pluginUpdateCount: Int
    ) -> MenuBarBadge {
        if missingPermissions { return .permissions }
        if pendingReviewCount > 0 { return .review }
        if hotReload { return .hotReload }
        if pluginUpdateCount > 0 { return .updates }
        return .none
    }
}

@MainActor
public final class MenuBarManager: NSObject {
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    /// For tests: must stay false outside a click. See `NSStatusItem.openMenu(_:)`.
    var ownsMenu: Bool { statusItem.menu != nil }

    public struct MenuItemConfig {
        public let title: String
        public let icon: String?
        public let section: String?
        public let callback: (() -> Void)?
        public let menu: [MenuBarEntry]

        public init(title: String, icon: String? = nil, section: String? = nil, callback: (() -> Void)? = nil, menu: [MenuBarEntry] = []) {
            self.title = title
            self.icon = icon
            self.section = section
            self.callback = callback
            self.menu = menu
        }
    }

    /// Extra NSStatusItems registered by plugins, next to the Macotron icon.
    private var extraStatusItems: [String: PluginStatusItem] = [:]
    private var statusRegistered: Set<String>?
    private var pluginMenuBoxes: [PluginMenu.Action] = []

    /// Items registered by JS plugins, keyed by ID
    private var dynamicItems: [(id: String, config: MenuItemConfig)] = []

    /// Current launcher shortcut combo string (e.g. "opt+space"), used for menu display
    private var launcherShortcut: String = "opt+space"

    /// SF Symbol set by a JS plugin, or nil to use the Macotron glyph.
    /// Redrawn when the permission warning changes.
    private var symbolName: String?
    private var iconColor: NSColor?
    private var iconColorThisReload = false

    /// Required permissions the user has not granted yet.
    private var missingPermissions: [Permission] = []
    private var hotReload = false
    private var pendingReviewCount = 0

    /// Installed plugins with a newer version waiting, built-in and community
    /// together -- the same count the Plugins tab badges its rows with.
    private var pluginUpdateCount = 0

    /// Opens the Plugins tab, where Update All lives.
    public var onOpenPluginUpdates: (() -> Void)?

    /// Update version the menu was last built with, so it is rebuilt once.
    private var shownUpdateVersion: String?

    /// Dot overlay on the status button.
    private var badgeView: NSView?

    public var onReload: (() -> Void)?
    public var onOpenConfig: (() -> Void)?
    public var onToggleLauncher: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onCheckForUpdates: (() -> Void)?
    public var onOpenPermissions: (() -> Void)?
    public var onToggleHotReload: ((Bool) -> Void)?
    public var onReviewPending: (() -> Void)?

    /// Called before the menu opens, so permission state is never stale.
    public var onMenuWillOpen: (() -> Void)?

    /// The bar switched between light and dark text (theme or wallpaper change).
    public var onAppearanceChange: (() -> Void)?
    private var appearanceObservation: NSKeyValueObservation?

    /// Whether the bar draws light text. Reads the status button, which follows
    /// the wallpaper-derived menu bar appearance rather than the app's theme.
    public var isDark: Bool {
        let appearance = statusItem.button?.effectiveAppearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// systemOrange washes out against a light bar; keep it, but deeper there.
    static let badgeOrange = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange
            : NSColor(srgbRed: 0.80, green: 0.42, blue: 0.0, alpha: 1)
    }

    public override init() {
        super.init()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu = NSMenu()
        menu.delegate = self
        // Not statusItem.menu = menu: see NSStatusItem.openMenu(_:).
        statusItem.button?.target = self
        statusItem.button?.action = #selector(iconClicked)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        refreshStatusImage()
        rebuildMenu()
        appearanceObservation = statusItem.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.onAppearanceChange?() }
        }
    }

    // MARK: - Permission warning

    /// Show or clear the red warning dot and the red menu row.
    public func setMissingPermissions(_ permissions: [Permission]) {
        guard permissions != missingPermissions else { return }
        missingPermissions = permissions
        refreshStatusImage()
        rebuildMenu()
    }

    public func setIntegrityState(hotReload: Bool, pendingCount: Int) {
        guard hotReload != self.hotReload || pendingCount != pendingReviewCount else { return }
        self.hotReload = hotReload
        pendingReviewCount = pendingCount
        refreshStatusImage()
        rebuildMenu()
    }

    public func setPluginUpdateCount(_ count: Int) {
        guard count != pluginUpdateCount else { return }
        pluginUpdateCount = count
        refreshStatusImage()
        rebuildMenu()
    }

    // MARK: - Public API (called from JS)

    public func addItem(id: String, config: MenuItemConfig) {
        if let idx = dynamicItems.firstIndex(where: { $0.id == id }) {
            let old = dynamicItems[idx].config
            dynamicItems[idx] = (id: id, config: config)
            if old.section == config.section, old.menu.isEmpty, config.menu.isEmpty,
               let item = menuItem(id: id) {
                PluginMenu.apply(title: config.title, icon: config.icon, to: item)
                return
            }
            rebuildMenu()
            return
        }
        dynamicItems.append((id: id, config: config))
        rebuildMenu()
    }

    public func updateItem(id: String, title: String? = nil, icon: String? = nil) {
        guard let idx = dynamicItems.firstIndex(where: { $0.id == id }) else { return }
        let old = dynamicItems[idx].config
        let updated = MenuItemConfig(
            title: title ?? old.title,
            icon: icon ?? old.icon,
            section: old.section,
            callback: old.callback,
            menu: old.menu
        )
        dynamicItems[idx] = (id: id, config: updated)
        if let item = menuItem(id: id) {
            PluginMenu.apply(title: updated.title, icon: updated.icon, to: item)
            return
        }
        rebuildMenu()
    }

    public func removeItem(id: String) {
        dynamicItems.removeAll { $0.id == id }
        rebuildMenu()
    }

    public func setIcon(_ sfSymbolName: String) {
        guard symbolName != sfSymbolName else { return }
        symbolName = sfSymbolName
        refreshStatusImage()
    }

    public func setIconColor(_ raw: String?) {
        iconColorThisReload = true
        iconColor = PluginStatusItem.parseColor(raw)
        logger.info("setIconColor \(raw ?? "nil", privacy: .public) parsed=\(self.iconColor != nil, privacy: .public)")
        refreshStatusImage()
    }

    /// Extra status items bake color into the image because `contentTintColor`
    /// on `NSStatusBarButton` does not tint a custom glyph on Tahoe. Same here:
    /// a colored icon is an original image; the default glyph stays a template.
    private func refreshStatusImage() {
        guard let button = statusItem.button else { return }
        if let symbolName {
            let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Macotron")
            if let iconColor, let configured = base?.withSymbolConfiguration(
                .init(paletteColors: [iconColor])
            ) {
                // Rasterize, as PluginStatusItem does: the status bar button
                // re-applies its own symbol configuration to a symbol-backed
                // image, which drops the palette color. A handler-backed image
                // keeps the color we baked in.
                let flat = NSImage(size: configured.size, flipped: false) { rect in
                    configured.draw(in: rect)
                    return true
                }
                flat.isTemplate = false
                button.image = flat
            } else {
                base?.isTemplate = true
                button.image = base
            }
        } else {
            button.image = MenuBarIcon.makeImage(tint: iconColor)
        }
        button.contentTintColor = nil
        // A new image of the same size does not always mark the button dirty,
        // which leaves an animated icon frozen on its first frame.
        button.needsDisplay = true

        // Permission dot is a sibling; badging the image would force a
        // non-template icon and a fixed color.
        badgeView?.removeFromSuperview()
        badgeView = nil

        let state = MenuBarBadge.state(
            missingPermissions: !missingPermissions.isEmpty,
            pendingReviewCount: pendingReviewCount,
            hotReload: hotReload,
            pluginUpdateCount: pluginUpdateCount
        )
        guard state != .none else {
            button.toolTip = nil
            return
        }

        // Hot reload is a mode, not a warning: give it a reload glyph so it
        // does not read as the same "something is wrong" dot. Updates get the
        // blue arrow the Plugins tab already draws, for the same reason.
        let badge: NSView
        let side: CGFloat
        if let glyph = Self.badgeGlyph(state) {
            let view = NSImageView(image: glyph)
            view.imageScaling = .scaleProportionallyUpOrDown
            badge = view
            side = 9
        } else {
            let dot = BadgeDotView()
            dot.fill = state == .permissions ? .systemRed : Self.badgeOrange
            badge = dot
            side = 6
        }
        badge.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: side),
            badge.heightAnchor.constraint(equalToConstant: side),
            badge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -1),
            badge.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
        badgeView = badge
        switch state {
        case .permissions: button.toolTip = "Macotron needs permissions"
        case .review: button.toolTip = "Plugin files changed and need review"
        case .hotReload: button.toolTip = "Hot Reload is on"
        case .updates: button.toolTip = Self.updateLabel(pluginUpdateCount) + " available"
        case .none: button.toolTip = nil
        }
    }

    /// Orange for the mode, blue for updates; everything else is a plain dot.
    private static func badgeGlyph(_ state: MenuBarBadge) -> NSImage? {
        let name: String
        let color: NSColor
        switch state {
        case .hotReload:
            name = "arrow.triangle.2.circlepath"
            color = badgeOrange
        case .updates:
            name = "arrow.down.circle.fill"
            color = .systemBlue
        default:
            return nil
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
                    .applying(.init(paletteColors: [color]))
            )
    }

    static func updateLabel(_ count: Int) -> String {
        count == 1 ? "1 plugin update" : "\(count) plugin updates"
    }

    public func setTitle(_ text: String) {
        statusItem.button?.title = text
    }

    public func setStatus(
        id: String,
        title: String,
        subtitle: String?,
        color: String?,
        subtitleColor: String?,
        bold: Bool,
        italic: Bool,
        secondary: Bool,
        minWidth: Double?,
        sfSymbol: String?,
        imagePath: String?,
        onClick: (() -> Void)?,
        onHover: ((Bool) -> Void)? = nil,
        menu: [MenuBarEntry] = [],
        required: Bool = true
    ) {
        let extra = extraStatusItems[id] ?? PluginStatusItem(id: id)
        extraStatusItems[id] = extra
        extra.required = required
        extra.onVisibilityChange = { [weak self] id, visible in
            self?.statusVisibilityChanged(id: id, visible: visible)
        }
        extra.onOcclusionChange = { [weak self] id, occluded in
            self?.statusOcclusionChanged(id: id, occluded: occluded)
        }
        statusRegistered?.insert(id)
        // An item dragged out stays out across launches, so it can come up
        // hidden; the observer above only fires on a change and would never
        // mention it.
        statusVisibilityChanged(id: id, visible: extra.isVisible)
        extra.apply(
            title: title,
            subtitle: subtitle,
            color: color,
            subtitleColor: subtitleColor,
            bold: bold,
            italic: italic,
            secondary: secondary,
            minWidth: minWidth,
            sfSymbol: sfSymbol,
            imagePath: imagePath,
            onClick: onClick,
            onHover: onHover,
            menu: menu
        )
    }

    public func removeStatus(id: String) {
        extraStatusItems.removeValue(forKey: id)?.remove()
        if hiddenStatusIDs.remove(id) != nil { onHiddenStatusChange?(hiddenStatusIDs) }
        if occludedStatusIDs.remove(id) != nil { onOccludedStatusChange?(occludedStatusIDs) }
    }

    /// Ids of items in the bar that macOS is not drawing -- out of room right
    /// of the notch. Nothing here can fix that; the user has to make space.
    public private(set) var occludedStatusIDs: Set<String> = []
    public var onOccludedStatusChange: ((Set<String>) -> Void)?

    /// What a plugin means by "is my item showing": in the bar and drawn.
    public func isStatusShowing(id: String) -> Bool {
        guard let item = extraStatusItems[id] else { return false }
        return item.isVisible && !item.isOccluded
    }

    private func statusOcclusionChanged(id: String, occluded: Bool) {
        guard extraStatusItems[id] != nil else { return }
        let changed = occluded ? occludedStatusIDs.insert(id).inserted : occludedStatusIDs.remove(id) != nil
        guard changed else { return }
        logger.info("status \(id, privacy: .public) occluded=\(occluded, privacy: .public)")
        onOccludedStatusChange?(occludedStatusIDs)
    }

    /// Ids of items the user dragged out of the menu bar that their plugin
    /// expects to be there.
    public private(set) var hiddenStatusIDs: Set<String> = []
    public var onHiddenStatusChange: ((Set<String>) -> Void)?

    public func restoreStatus(id: String) {
        extraStatusItems[id]?.restore()
    }

    /// How many items plugins asked for, and how many of those are not showing.
    public func statusItemCounts() -> (total: Int, hidden: Int) {
        let required = extraStatusItems.values.filter(\.required)
        return (required.count, required.filter { !$0.isVisible }.count)
    }

    public func restoreAllStatus() {
        extraStatusItems.values.filter(\.required).forEach { $0.restore() }
    }

    private func statusVisibilityChanged(id: String, visible: Bool) {
        guard let item = extraStatusItems[id], item.required else { return }
        let changed = visible ? hiddenStatusIDs.remove(id) != nil : hiddenStatusIDs.insert(id).inserted
        guard changed else { return }
        logger.info("status \(id, privacy: .public) visible=\(visible, privacy: .public)")
        onHiddenStatusChange?(hiddenStatusIDs)
    }

    public func removeAllStatus() {
        extraStatusItems.values.forEach { $0.remove() }
        extraStatusItems.removeAll()
        if !occludedStatusIDs.isEmpty {
            occludedStatusIDs.removeAll()
            onOccludedStatusChange?(occludedStatusIDs)
        }
        guard !hiddenStatusIDs.isEmpty else { return }
        hiddenStatusIDs.removeAll()
        onHiddenStatusChange?(hiddenStatusIDs)
    }

    public func beginStatusReload() {
        statusRegistered = []
        iconColorThisReload = false
    }

    public func finishStatusReload() {
        guard let registered = statusRegistered else { return }
        statusRegistered = nil
        for id in extraStatusItems.keys where !registered.contains(id) {
            removeStatus(id: id)
        }
        if !iconColorThisReload, iconColor != nil {
            iconColor = nil
            refreshStatusImage()
        }
    }

    public func setVisible(_ visible: Bool) {
        statusItem.isVisible = visible
    }

    public func updateLauncherShortcut(_ combo: String) {
        launcherShortcut = combo
        rebuildMenu()
    }

    // MARK: - Menu Building

    private func menuItem(id: String) -> NSMenuItem? {
        menu.items.first { $0.representedObject as? String == id }
    }

    private func parseHotkey(_ combo: String) -> (key: String, modifiers: NSEvent.ModifierFlags) {
        KeyCombo.parse(combo)?.menuEquivalent ?? ("", [])
    }

    private func rebuildMenu() {
        StepTimer.measure("rebuildMenu") { rebuildMenuBody() }
    }

    private func rebuildMenuBody() {
        menu.removeAllItems()

        pluginMenuBoxes.removeAll()

        addPermissionWarningIfNeeded()
        addIntegrityWarningIfNeeded()
        addPluginUpdatesRowIfNeeded()

        // Group dynamic items by section
        let sections = Dictionary(grouping: dynamicItems, by: { $0.config.section ?? "" })
        let sectionOrder = sections.keys.sorted()

        for section in sectionOrder {
            if !section.isEmpty {
                addSeparator()
                menu.addItem(.sectionHeader(title: section))
            }
            for item in sections[section]! {
                let menuItem = PluginMenu.item(title: item.config.title, icon: item.config.icon)
                if !item.config.menu.isEmpty {
                    menuItem.submenu = PluginMenu.make(item.config.menu, retaining: &pluginMenuBoxes)
                } else {
                    menuItem.action = #selector(menuItemClicked(_:))
                    menuItem.target = self
                    menuItem.representedObject = item.id
                }
                menu.addItem(menuItem)
            }
        }

        // Standard items at bottom, grouped: launcher / plugin development / app.
        addSeparator()
        let (launcherKey, launcherMods) = parseHotkey(launcherShortcut)
        addRow("Open Launcher", symbol: "magnifyingglass", key: launcherKey) { [weak self] in
            self?.onToggleLauncher?()
        }.keyEquivalentModifierMask = launcherMods

        addSeparator()
        addRow("Reload Plugins", symbol: "arrow.clockwise", key: "r") { [weak self] in self?.onReload?() }

        addRow(
            hotReload ? "Disable Hot Reloading" : "Enable Hot Reloading",
            symbol: hotReload ? "bolt.slash" : "bolt"
        ) { [weak self] in self.map { $0.onToggleHotReload?(!$0.hotReload) } }

        if pendingReviewCount > 0 {
            addRow("Review & Reload (\(pendingReviewCount))", symbol: "exclamationmark.triangle") { [weak self] in
                self?.onReviewPending?()
            }
        }

        addRow("Open Config Folder", symbol: "folder", key: ",") { [weak self] in self?.onOpenConfig?() }

        addSeparator()
        let pending = Updater.pendingVersion
        addRow(
            Updater.replacedOnDisk ? "Relaunch to Update..."
                : pending.map { "Update to \($0)..." } ?? "Check for Updates...",
            symbol: pending == nil ? "arrow.down.circle" : "sparkles"
        ) { [weak self] in self?.onCheckForUpdates?() }

        addRow("Settings...", symbol: "gearshape") { [weak self] in self?.onOpenSettings?() }

        addSeparator()
        let quit = NSMenuItem(title: "Quit Macotron", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = Self.menuSymbol("xmark.circle")
        menu.addItem(quit)
    }

    /// Separator that never leads the menu or doubles up.
    private func addSeparator() {
        guard let last = menu.items.last, !last.isSeparatorItem else { return }
        menu.addItem(.separator())
    }

    /// One static menu row. The closure is boxed in a `PluginMenu.Action` kept
    /// alive by `pluginMenuBoxes` — NSMenuItem only holds its target weakly, so
    /// dropping the box would silently stop the row from firing.
    @discardableResult
    private func addRow(
        _ title: String,
        symbol: String? = nil,
        key: String = "",
        _ run: @escaping () -> Void
    ) -> NSMenuItem {
        let box = PluginMenu.Action(run)
        pluginMenuBoxes.append(box)
        let item = NSMenuItem(title: title, action: #selector(PluginMenu.Action.invoke(_:)), keyEquivalent: key)
        item.target = box
        if let symbol {
            item.image = Self.menuSymbol(symbol)
            item.keepImageVisible()
        }
        menu.addItem(item)
        return item
    }

    /// Template by default, so a row follows the menu's own color; a color
    /// bakes in instead, which a template image would throw away.
    private static func menuSymbol(_ name: String, color: NSColor? = nil) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        guard let color else {
            image?.isTemplate = true
            return image
        }
        let tinted = image?.withSymbolConfiguration(.init(paletteColors: [color]))
        tinted?.isTemplate = false
        return tinted
    }

    /// Red row at the top of the menu naming every missing permission.
    private func addPermissionWarningIfNeeded() {
        guard !missingPermissions.isEmpty else { return }

        let names = missingPermissions.map(\.title).joined(separator: ", ")
        let item = addRow("Permissions needed") { [weak self] in self?.onOpenPermissions?() }
        item.attributedTitle = NSAttributedString(
            string: "Permissions needed: \(names)",
            attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.menuFont(ofSize: 0),
            ]
        )
        item.image = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
        item.keepImageVisible()

        let hint = addRow("Open Settings to grant…") { [weak self] in self?.onOpenPermissions?() }
        hint.attributedTitle = NSAttributedString(
            string: "Open Settings to grant…",
            attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            ]
        )
        addSeparator()
    }

    private func addIntegrityWarningIfNeeded() {
        guard missingPermissions.isEmpty else { return }
        if pendingReviewCount > 0 {
            let item = addRow("Plugin files changed") { [weak self] in self?.onReviewPending?() }
            item.attributedTitle = NSAttributedString(
                string: "\(pendingReviewCount) plugin file(s) changed — Review & Reload",
                attributes: [
                    .foregroundColor: NSColor.systemOrange,
                    .font: NSFont.menuFont(ofSize: 0),
                ]
            )
            addSeparator()
        } else if hotReload {
            let item = addRow("Hot Reload is on") { [weak self] in self.map { $0.onToggleHotReload?(!$0.hotReload) } }
            item.attributedTitle = NSAttributedString(
                string: "Hot Reload is on — plugins load without a scan",
                attributes: [
                    .foregroundColor: NSColor.systemOrange,
                    .font: NSFont.menuFont(ofSize: 0),
                ]
            )
            addSeparator()
        }
    }

    /// Blue row matching the blue arrow the Plugins tab badges a row with.
    /// Permissions outrank it: that menu is already telling a louder story.
    private func addPluginUpdatesRowIfNeeded() {
        guard missingPermissions.isEmpty, pluginUpdateCount > 0 else { return }
        let text = Self.updateLabel(pluginUpdateCount) + " available"
        let item = addRow(text) { [weak self] in self?.onOpenPluginUpdates?() }
        item.image = Self.menuSymbol("arrow.down.circle.fill", color: .systemBlue)
        item.keepImageVisible()
        item.attributedTitle = NSAttributedString(
            string: text,
            attributes: [
                .foregroundColor: NSColor.systemBlue,
                .font: NSFont.menuFont(ofSize: 0),
            ]
        )
        addSeparator()
    }

    @objc private func iconClicked() {
        statusItem.openMenu(menu)
    }

    @objc private func menuItemClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let item = dynamicItems.first(where: { $0.id == id }) else { return }
        item.config.callback?()
    }
}

extension MenuBarManager: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        StepTimer.measure("menuNeedsUpdate") { onMenuWillOpen?() }
        // A scheduled check can find an update at any time, and nothing else
        // rebuilds the menu when it does.
        if shownUpdateVersion != Updater.pendingVersion {
            shownUpdateVersion = Updater.pendingVersion
            rebuildMenu()
        }
    }
}

extension NSMenuItem {
    /// macOS 27 hides menu item images by default, for every app built
    /// against the macOS 26 SDK or newer. Icons that carry meaning (ours, and
    /// any a plugin asks for) opt back in one item at a time, as Apple says to.
    func keepImageVisible() {
        // Set by name, not by symbol. The property arrived in the macOS 27
        // SDK, and the release runner still builds against an older one, where
        // the symbol does not exist to compile against. responds(to:) makes
        // this a no-op on macOS 26 and earlier. 1 is .visible.
        guard responds(to: Selector(("setPreferredImageVisibility:"))) else { return }
        setValue(1, forKey: "preferredImageVisibility")
    }
}
