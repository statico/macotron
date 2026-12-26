import AppKit
import MacotronEngine
import os

private let logger = Logger(subsystem: "io.statico.macotron", category: "menubar")

// HARD-WON RENDERING NOTES — read before changing how status items draw.
//
// NSStatusBarButton silently mangles several things we hand it, all
// diagnosed by snapshotting the live buttons (`cacheDisplay`) rather than
// trusting the APIs:
//
// 1. Multi-line attributed titles are NOT vertically centered. Pixel
//    measurements showed a two-line title block sitting ~4pt above the bar's
//    true center, so one edge always clipped. Paragraph-style tricks
//    (negative lineSpacing, maximumLineHeight caps, baselineOffset) only
//    move the clipping around. Single-line attributed titles have a related
//    flaw: the cell places the text cap-band ~1pt above the leading icon's
//    optical center, so icon+text items read as "text too high". Buttons DO
//    center images reliably, so ALL text (one or two lines) is drawn into a
//    single bar-height image (StatusLineStyle.image) with explicit line
//    layout; only icon-only items hand the button a bare image.
//
// 2. Symbol-backed NSImages (from NSImage(systemSymbolName:)) are re-laid
//    out with the button's own symbol configuration, vertically squashing
//    the glyph: a cup.and.saucer whose natural ink is 22x16pt drew at
//    20x11pt, which reads as "clipped". Mutating `.size` on a symbol image
//    is equally unsafe (it crops/distorts instead of scaling). The fix is
//    to rasterize the configured symbol into a handler-backed NSImage
//    (see loadImage); the button cannot reconfigure those. Handler images
//    still work as templates and redraw per-appearance, since the drawing
//    handler runs at display time — MenuBarIcon uses the same technique.
//
// 3. The composed image should be as tall as the actual bar, which on
//    notched Macs (30pt) is TALLER than NSStatusBar.system.thickness (22pt).
//    But `button.window.frame` is still zero during the FIRST apply — using
//    it directly baked zero-size images, collapsing rarely-repainting items
//    (audio, weather) to empty 16pt stubs while frequently-repainting ones
//    self-healed. apply() therefore falls back to thickness when the window
//    has no frame yet and schedules a short re-apply (scheduleReapply) until
//    layout has happened, so every item eventually composes at full height.
//
// Sizing and spacing decisions (tuned by eye against system items):
// - Menu bar icons live in an 18pt slot (MenuBarIcon); SF symbols at
//   pointSize 15/.medium match the visual scale of system status icons.
//   Larger images (the old 20pt/18pt combo) clip against the button's
//   vertical insets.
// - Two-line stacks use a fixed -1.5pt inter-line overlap (twoLineGap):
//   adjacent line boxes (gap 0) read too airy because each box carries
//   ascent/descent padding, while the -3pt squeeze from a 22pt compose
//   height was visibly cramped. Shorter bars squeeze further as needed.
// - Single-line text is geometrically centered as a line box, which lands
//   its cap-band on the leading icon's optical center — matching how the
//   system pairs icon and text.
//
@MainActor
final class PluginStatusItem: NSObject {
    let id: String
    private let item: NSStatusItem
    private var onClick: (() -> Void)?
    private var onHover: ((Bool) -> Void)?
    private var menuKeep: [PluginMenu.Action] = []
    private var dropdown: NSMenu?
    private var visibility: NSKeyValueObservation?
    private var removed = false

    /// Command-dragging an item out of the menu bar sets `isVisible` false and
    /// macOS remembers it, so the item stays gone across launches. Most plugins
    /// mean their item to be there, so say so; `required: false` opts out.
    var required = true
    var onVisibilityChange: ((String, Bool) -> Void)?

    var isVisible: Bool { item.isVisible }

    /// True when the item is in the bar but macOS is not drawing it: no room
    /// right of the notch. AppKit keeps `isVisible` true, so this is inferred
    /// from geometry the way Ice does it -- the item's window sits left of the
    /// notch's safe area. `window.occlusionState` is deliberately not consulted:
    /// status bar windows report not-visible for tens of seconds after launch
    /// on every display, so it warned about the notch on an ultrawide.
    var isOccluded: Bool {
        guard item.isVisible, let window = item.button?.window else { return false }
        return Self.occluded(frame: window.frame, safeRight: window.screen?.auxiliaryTopRightArea)
    }

    static func occluded(frame: NSRect, safeRight: NSRect?) -> Bool {
        guard let safeRight, frame.width > 0 else { return false }
        return frame.minX < safeRight.minX
    }

    var onOcclusionChange: ((String, Bool) -> Void)?
    private var occlusionObservers: [any NSObjectProtocol] = []
    private var occlusionWork: DispatchWorkItem?
    private var lastOccluded = false

    var autosaveName: String? { item.autosaveName }

    // Read-only windows onto what apply() actually painted, so tests can check
    // that each argument lands somewhere instead of trusting the plumbing.
    var renderedImage: Data? { item.button?.image?.tiffRepresentation }
    var renderedLength: CGFloat { item.length }
    var renderedToolTip: String? { item.button?.toolTip }
    var ownsMenu: Bool { item.menu != nil }

    func restore() {
        item.isVisible = true
    }

    init(id: String) {
        self.id = id
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Unnamed items are saved under their creation index -- "Item-3" --
        // and plugins paint in whatever order they finish loading, so every
        // launch handed an item somebody else's remembered slot. Two items
        // claiming one slot leaves one of them undrawn while AppKit still
        // reports it visible, which reads as "my menu bar item vanished".
        item.autosaveName = "macotron-\(id)"
        super.init()
        visibility = item.observe(\.isVisible, options: [.new]) { [weak self] item, _ in
            let visible = item.isVisible
            DispatchQueue.main.async {
                guard let self else { return }
                self.onVisibilityChange?(self.id, visible)
            }
        }
        guard let button = item.button else { return }
        button.title = ""
        button.image = nil
        button.imagePosition = .noImage
        button.target = self
        button.action = #selector(clicked)
        // Menu bar buttons act on the press, not the release: waiting for
        // mouse-up is the "slight delay" every other item does not have.
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        button.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil
        ))
        // Lid and display changes fire a burst of spurious states, hence the
        // settle delay before reporting.
        let center = NotificationCenter.default
        occlusionObservers = [
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleOcclusionCheck() }
            },
        ]
    }

    private func scheduleOcclusionCheck() {
        occlusionWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.removed else { return }
            let now = self.isOccluded
            guard now != self.lastOccluded else { return }
            self.lastOccluded = now
            self.onOcclusionChange?(self.id, now)
        }
        occlusionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// The dozen values one repaint carries. Boxed because apply(), its
    /// change check, and the deferred re-apply all pass the same set along.
    struct Spec {
        var title: String
        var subtitle: String?
        var color: String?
        var subtitleColor: String?
        var bold: Bool
        var italic: Bool
        var secondary: Bool
        var minWidth: Double?
        var sfSymbol: String?
        var imagePath: String?
        var onClick: (() -> Void)?
        var onHover: ((Bool) -> Void)?
        var menu: [MenuBarEntry] = []
    }

    func apply(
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
        menu: [MenuBarEntry] = []
    ) {
        apply(Spec(
            title: title, subtitle: subtitle, color: color, subtitleColor: subtitleColor,
            bold: bold, italic: italic, secondary: secondary, minWidth: minWidth,
            sfSymbol: sfSymbol, imagePath: imagePath, onClick: onClick, onHover: onHover, menu: menu
        ))
    }

    func apply(_ spec: Spec) {
        reapplyWork?.cancel()
        self.onClick = spec.onClick
        self.onHover = spec.onHover
        if spec.menu.isEmpty {
            menuKeep.removeAll()
            dropdown = nil
        } else {
            let bar = dropdown ?? NSMenu()
            dropdown = bar
            PluginMenu.sync(bar, to: spec.menu, retaining: &menuKeep)
        }
        // clicked() lends the menu for each click; see NSStatusItem.openMenu(_:).
        item.menu = nil
        let button = item.button
        button?.target = self
        button?.action = #selector(clicked)
        // Plugins repaint on a timer whether or not anything moved, and the
        // work below -- rasterize, compose, re-measure the item -- is the
        // expensive half of a tick. Skip it when nothing would change.
        var signature = [
            spec.title, spec.subtitle ?? "", spec.color ?? "", spec.subtitleColor ?? "",
            "\(spec.bold)\(spec.italic)\(spec.secondary)", "\(spec.minWidth ?? -1)",
            spec.sfSymbol ?? "", spec.imagePath ?? "",
        ].joined(separator: "|")
        if let imagePath = spec.imagePath,
           let attrs = try? FileManager.default.attributesOfItem(atPath: imagePath) {
            let stamp = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            signature += "|\(attrs[.size] as? Int ?? 0)@\(stamp)"
        }
        if signature == lastSignature { return }

        let nsColor = Self.parseColor(spec.color)
        let nsSubtitleColor = Self.parseColor(spec.subtitleColor)
        let iconOnly = spec.title.isEmpty && (spec.subtitle ?? "").isEmpty
        let image = Self.loadImage(
            sfSymbol: spec.sfSymbol,
            path: spec.imagePath,
            color: iconOnly ? nsColor : nil
        )
        button?.contentTintColor = nil
        let lines = StatusLineStyle.lines(
            title: spec.title,
            subtitle: spec.subtitle,
            color: nsColor,
            subtitleColor: nsSubtitleColor,
            bold: spec.bold,
            italic: spec.italic,
            secondary: spec.secondary
        )
        reapplyPending = false
        if iconOnly {
            button?.image = image
            button?.imagePosition = .imageOnly
        } else {
            // All text goes through the composed image (see rendering notes).
            // The bar can be taller than NSStatusBar.thickness (30pt vs 22pt
            // on notched Macs), but the window frame is still zero on the
            // first apply. Fall back to thickness then, and re-apply shortly
            // after so rarely-repainting items get the full-height layout.
            let windowHeight = button?.window?.frame.height ?? 0
            let height = windowHeight > 0 ? windowHeight : NSStatusBar.system.thickness
            if windowHeight <= 0 {
                reapplyPending = true
                scheduleReapply(spec)
            }
            button?.image = StatusLineStyle.image(icon: image, lines: lines, height: height)
            button?.imagePosition = .imageOnly
        }
        button?.attributedTitle = NSAttributedString()
        let natural = ceil(button?.image?.size.width ?? 0)
        if natural > 0 || spec.minWidth != nil {
            item.length = StatusLineStyle.length(naturalWidth: natural, minWidth: spec.minWidth)
        } else {
            item.length = NSStatusItem.variableLength
        }
        button?.toolTip = spec.subtitle.map { "\(spec.title) — \($0)" } ?? spec.title
        scheduleOcclusionCheck()
        // A layout measured against a zero-height window is provisional, so
        // leave the door open for the reapply to redo it.
        lastSignature = reapplyPending ? nil : signature
    }

    private var lastSignature: String?
    private var reapplyPending = false
    private var reapplyWork: DispatchWorkItem?
    private var reapplyAttempts = 0

    private func scheduleReapply(_ spec: Spec) {
        guard reapplyAttempts < 20, item.isVisible else { return }
        reapplyAttempts += 1
        reapplyWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.apply(spec)
        }
        reapplyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    func remove() {
        reapplyWork?.cancel()
        occlusionWork?.cancel()
        occlusionObservers.forEach { NotificationCenter.default.removeObserver($0) }
        occlusionObservers = []
        visibility?.invalidate()
        visibility = nil
        onVisibilityChange = nil
        onOcclusionChange = nil
        // Removing an item twice raises, and a reload can race a removal.
        guard !removed else { return }
        removed = true
        NSStatusBar.system.removeStatusItem(item)
    }

    @objc func mouseEntered(with event: NSEvent) { onHover?(true) }
    @objc func mouseExited(with event: NSEvent) { onHover?(false) }

    @objc private func clicked() {
        let event = item.button?.window?.currentEvent ?? NSApp.currentEvent
        let menuClick = event?.type == .rightMouseDown
            || event?.modifierFlags.contains(.control) == true
        logger.info("status click \(self.id, privacy: .public): event=\(event?.type.rawValue ?? 0) menuClick=\(menuClick) onClick=\(self.onClick != nil) dropdown=\(self.dropdown != nil)")
        if (menuClick || onClick == nil), let dropdown {
            item.openMenu(dropdown)
            return
        }
        onClick?()
    }

    // Match the menu bar's standard 18pt icon slot (see MenuBarIcon);
    // larger images clip against the status button's vertical insets.
    fileprivate static let iconSize: CGFloat = 18
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)

    private static func loadImage(sfSymbol: String?, path: String?, color: NSColor?) -> NSImage? {
        if let path, !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            if let img = NSImage(contentsOfFile: expanded) {
                // Same rule AppKit applies to bundled images: a file named
                // ...Template is a mask, and the bar tints it to suit itself.
                img.isTemplate = (expanded as NSString).deletingPathExtension.hasSuffix("Template")
                return Self.thumbnail(img, length: iconSize)
            }
        }
        guard let sfSymbol, !sfSymbol.isEmpty,
              let img = NSImage(systemSymbolName: sfSymbol, accessibilityDescription: nil) else {
            return nil
        }
        var config = symbolConfig.applying(.preferringMonochrome())
        if let color {
            config = config.applying(.init(paletteColors: [color]))
        }
        let configured = img.withSymbolConfiguration(config) ?? img
        // Rasterize: NSStatusBarButton re-applies its own symbol layout to
        // symbol-backed images, squashing the glyph into a shorter band.
        // A handler-backed image keeps our metrics and still tints as a
        // template, like MenuBarIcon.
        let out = NSImage(size: configured.size, flipped: false) { rect in
            configured.draw(in: rect)
            return true
        }
        out.isTemplate = color == nil
        return out
    }

    private static func thumbnail(_ source: NSImage, length: CGFloat) -> NSImage {
        let src = source.size
        let aspect = src.height > 0 ? src.width / src.height : 1
        let size = NSSize(width: max(length * aspect, length), height: length)
        let out = NSImage(size: size, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
            return true
        }
        out.isTemplate = source.isTemplate
        return out
    }

    static func parseColor(_ raw: String?) -> NSColor? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { return HexColor.parse(s) }
        switch s.lowercased() {
        case "red": return .systemRed
        case "orange": return .systemOrange
        case "yellow": return .systemYellow
        case "green": return .systemGreen
        case "blue": return .systemBlue
        case "purple": return .systemPurple
        case "pink": return .systemPink
        case "gray", "grey": return .systemGray
        case "white": return .white
        case "black": return .labelColor
        default: return nil
        }
    }
}

@MainActor
extension NSStatusItem {
    /// Lends the menu to the item for the length of one click, so AppKit places
    /// it. Never leave a menu on a status item: on macOS 27 a right-click on an
    /// item that owns its menu sends AppKit into a button-tracking loop that
    /// never ends, and the whole app freezes. Taking it back also lets the next
    /// click reach the button's action. performClick blocks until the menu closes.
    func openMenu(_ menu: NSMenu) {
        let press = NSApp.currentEvent
        self.menu = menu
        button?.performClick(nil)
        self.menu = nil
        if let release = Self.swallowedMouseUp(for: press) {
            NSApp.postEvent(release, atStart: true)
        }
    }

    /// The menu swallows the mouse-up of the right-click that opened it, and the
    /// button keeps tracking until it sees one: plugins still run, but no global
    /// hotkey is delivered until the next click. Left clicks end on their own.
    static func swallowedMouseUp(for press: NSEvent?) -> NSEvent? {
        guard let press, press.type == .rightMouseDown else { return nil }
        return NSEvent.mouseEvent(
            with: .rightMouseUp, location: press.locationInWindow, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: press.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        )
    }
}

enum StatusLineStyle {
    static func fontSize(twoLine: Bool, secondary: Bool, subtitle: Bool) -> CGFloat {
        if !twoLine { return 13 }
        if secondary && subtitle { return 9 }
        return 10
    }

    static func length(naturalWidth: CGFloat, minWidth: Double?) -> CGFloat {
        max(naturalWidth, CGFloat(minWidth ?? 0))
    }

    static func lines(
        title: String,
        subtitle: String?,
        color: NSColor?,
        subtitleColor: NSColor?,
        bold: Bool,
        italic: Bool,
        secondary: Bool
    ) -> [NSAttributedString] {
        let subtitle = subtitle ?? ""
        let twoLine = !subtitle.isEmpty
        var result: [NSAttributedString] = []
        if !title.isEmpty {
            result.append(NSAttributedString(
                string: title,
                attributes: [
                    .font: font(
                        size: fontSize(twoLine: twoLine, secondary: secondary, subtitle: false),
                        bold: bold,
                        italic: italic
                    ),
                    .foregroundColor: color ?? NSColor.labelColor,
                ]
            ))
        }
        if twoLine {
            result.append(NSAttributedString(
                string: subtitle,
                attributes: [
                    .font: font(
                        size: fontSize(twoLine: true, secondary: secondary, subtitle: true),
                        bold: secondary ? false : bold,
                        italic: italic
                    ),
                    .foregroundColor: subtitleColor
                        ?? (secondary ? color?.withAlphaComponent(0.75) ?? .secondaryLabelColor : color ?? .labelColor),
                ]
            ))
        }
        return result
    }

    // Bottom-based y origin for each line, top line first. Lines stack from
    // the vertical center with a slight overlap (line boxes include ascent
    // and descent padding, so adjacent boxes read too airy); when the stack
    // is taller than the bar, the gap goes further negative, letting
    // descender and ascender boxes overlap instead of clipping at the edges.
    static let twoLineGap: CGFloat = -1.5

    static func lineOrigins(barHeight: CGFloat, heights: [CGFloat]) -> [CGFloat] {
        let sum = heights.reduce(0, +)
        let gap = heights.count > 1 ? min(twoLineGap, barHeight - 1 - sum) : 0
        let total = sum + gap * CGFloat(heights.count - 1)
        var y = barHeight - (barHeight - total) / 2
        return heights.map { h in
            y -= h
            defer { y -= gap }
            return y
        }
    }

    static let iconTextSpacing: CGFloat = 5

    // SF Symbols ship on a padded canvas; layout from opaque ink so the
    // glyph sits closer to the pill edge and the title.
    static func inkFrame(_ image: NSImage) -> NSRect {
        let size = image.size
        guard size.width > 0, size.height > 0 else {
            return NSRect(origin: .zero, size: size)
        }
        let scale: CGFloat = 2
        let pixels = NSSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(pixels.width),
            pixelsHigh: Int(pixels.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSRect(origin: .zero, size: size)
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return NSRect(origin: .zero, size: size) }
        let spp = rep.samplesPerPixel
        let rowBytes = rep.bytesPerRow
        let alphaSlot = spp - 1
        var minX = Int(pixels.width), minY = Int(pixels.height), maxX = 0, maxY = 0
        var found = false
        for y in 0..<Int(pixels.height) {
            let row = data + y * rowBytes
            for x in 0..<Int(pixels.width) {
                guard row[x * spp + alphaSlot] > 20 else { continue }
                found = true
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard found else { return NSRect(origin: .zero, size: size) }
        // bitmapData rows run top-down; the frame is bottom-up like the
        // drawing that consumes it. Mixing the two pushed any glyph with more
        // canvas below its ink than above (moon discs, most circles) down by
        // the difference.
        return NSRect(
            x: CGFloat(minX) / scale,
            y: CGFloat(Int(pixels.height) - 1 - maxY) / scale,
            width: CGFloat(maxX - minX + 1) / scale,
            height: CGFloat(maxY - minY + 1) / scale
        )
    }

    // Where the text reads as centred: the cap-to-baseline band, not the line
    // box. Boxes carry unused ascent above the caps and unused descent below
    // the baseline, and those two are not equal, so an icon centred on the bar
    // sits a point above the text it labels and reads as "not centred".
    static func textCenter(lines: [NSAttributedString], origins: [CGFloat], height: CGFloat) -> CGFloat {
        guard let first = lines.first, let last = lines.last,
              let topFont = first.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
              let bottomFont = last.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
              let topOrigin = origins.first, let bottomOrigin = origins.last else {
            return height / 2
        }
        let capTop = topOrigin - topFont.descender + topFont.capHeight
        let baseline = bottomOrigin - bottomFont.descender
        return (capTop + baseline) / 2
    }

    @MainActor
    static func image(icon: NSImage?, lines: [NSAttributedString], height: CGFloat) -> NSImage {
        let textWidth = ceil(lines.map { $0.size().width }.max() ?? 0)
        let ink = icon.map(inkFrame)
        let textX = ink.map { $0.width + iconTextSpacing } ?? 0
        let size = NSSize(width: textX + textWidth, height: height)
        let heights = lines.map { $0.size().height }
        let origins = lineOrigins(barHeight: height, heights: heights)
        let center = textCenter(lines: lines, origins: origins, height: height)
        // The cap-to-baseline band sits ~0.7pt below the middle of the line
        // boxes, so centring on it leaves the whole block low in the bar. Lift
        // icon and text together by that gap -- keeping their relationship,
        // since an icon centred on the bar alone reads high against its text --
        // but never past an edge: a full-height two-line stack has only a
        // fraction of a point of headroom and would clip.
        let topRoom = height - ((origins.first ?? 0) + (heights.first ?? 0))
        let bottomRoom = origins.last ?? 0
        let shift = min(max(height / 2 - center, -bottomRoom), topRoom)
        return NSImage(size: size, flipped: false) { _ in
            if let icon, let ink {
                let iconRect = NSRect(
                    x: -ink.origin.x,
                    y: center + shift - ink.height / 2 - ink.origin.y,
                    width: icon.size.width,
                    height: icon.size.height
                )
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1)
                if icon.isTemplate {
                    NSColor.labelColor.set()
                    iconRect.fill(using: .sourceAtop)
                }
            }
            for (line, y) in zip(lines, origins) {
                line.draw(at: NSPoint(x: textX, y: y + shift))
            }
            return true
        }
    }

    private static func font(size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        var font = NSFont.menuBarFont(ofSize: size)
        var traits: NSFontTraitMask = []
        if bold { traits.insert(.boldFontMask) }
        if italic { traits.insert(.italicFontMask) }
        if !traits.isEmpty {
            font = NSFontManager.shared.convert(font, toHaveTrait: traits)
        }
        return font
    }
}

@MainActor
enum PluginMenu {
    final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func invoke(_ sender: Any?) { run() }
    }

    static func item(title: String, icon: String?, dimmed: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        apply(title: title, icon: icon, dimmed: dimmed, to: item)
        return item
    }

    static func make(_ entries: [MenuBarEntry], retaining boxes: inout [Action]) -> NSMenu {
        let menu = NSMenu()
        append(entries, to: menu, retaining: &boxes)
        return menu
    }

    static func sync(_ menu: NSMenu, to entries: [MenuBarEntry], retaining boxes: inout [Action]) {
        boxes.removeAll()
        reconcile(menu, to: entries, retaining: &boxes)
    }

    /// Rebuilds only the level whose shape changed. Swapping in a new NSMenu
    /// for a submenu that is open leaves the old one on screen beside the new
    /// one, so each submenu keeps its NSMenu and has its items replaced instead.
    private static func reconcile(_ menu: NSMenu, to entries: [MenuBarEntry], retaining boxes: inout [Action]) {
        if sameShape(menu, entries) {
            write(entries, onto: menu, retaining: &boxes)
        } else {
            menu.removeAllItems()
            append(entries, to: menu, retaining: &boxes)
        }
    }

    /// Name stamped on the image so a repaint can tell whether the icon really
    /// changed. Prefixed so it cannot shadow a real named image.
    static func imageStamp(_ symbol: String) -> String { "macotron.menu.\(symbol)" }

    /// Symbol name for an icon, or nil when the icon is an emoji that belongs
    /// in the title instead.
    static func symbolName(_ icon: String?) -> String? {
        guard let icon, icon.count > 2 else { return nil }
        return icon
    }

    static func menuTitle(title: String, icon: String?) -> String {
        guard let icon, icon.count <= 2 else { return title }
        return "\(icon) \(title)"
    }

    static func apply(title: String, icon: String?, dimmed: Bool = false, to item: NSMenuItem) {
        let text = menuTitle(title: title, icon: icon)
        if item.title != text { item.title = text }
        // A disabled item would grey out too, but would stop taking clicks.
        if dimmed {
            let styled = NSAttributedString(string: text, attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
            if item.attributedTitle != styled { item.attributedTitle = styled }
        } else if item.attributedTitle != nil {
            item.attributedTitle = nil
        }
        // Re-assigning the image of an item in an OPEN menu makes AppKit
        // re-measure the image column and nudge the text right, so a plugin
        // repainting every couple of seconds walks its row across the menu.
        // Only touch the image when the icon actually changed.
        let stamp = Self.symbolName(icon).map(imageStamp)
        guard item.image?.name() != stamp else { return }
        item.image = Self.symbolName(icon).flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)
        }
        if let stamp { item.image?.setName(stamp) }
        item.keepImageVisible()
    }

    private static func sameShape(_ menu: NSMenu, _ entries: [MenuBarEntry]) -> Bool {
        guard menu.items.count == entries.count else { return false }
        return zip(menu.items, entries).allSatisfy { item, entry in
            if entry.isSeparator { return item.isSeparatorItem }
            if item.isSeparatorItem { return false }
            if (entry.html != nil) != (item.view is MenuWebView) { return false }
            if entry.inline != (item.view is MenuButtonRow) { return false }
            if entry.html != nil || entry.inline { return true }
            return entry.children.isEmpty == (item.submenu == nil)
        }
    }

    private static func write(_ entries: [MenuBarEntry], onto menu: NSMenu, retaining boxes: inout [Action]) {
        for (item, entry) in zip(menu.items, entries) {
            if entry.isSeparator { continue }
            if let html = entry.html, let view = item.view as? MenuWebView {
                view.update(html: html, size: size(entry))
                continue
            }
            if let view = item.view as? MenuButtonRow {
                view.update(
                    titles: entry.children.map(\.title),
                    actions: entry.children.map { $0.onClick ?? {} },
                    width: size(entry).width
                )
                continue
            }
            apply(title: entry.title, icon: entry.icon, dimmed: entry.dimmed, to: item)
            if !entry.children.isEmpty, let submenu = item.submenu {
                reconcile(submenu, to: entry.children, retaining: &boxes)
            } else {
                bind(entry, to: item, retaining: &boxes)
            }
        }
    }

    private static func append(_ entries: [MenuBarEntry], to menu: NSMenu, retaining boxes: inout [Action]) {
        for entry in entries {
            if entry.isSeparator {
                menu.addItem(.separator())
                continue
            }
            if let html = entry.html {
                let row = NSMenuItem()
                row.view = MenuWebView(html: html, size: size(entry))
                menu.addItem(row)
                continue
            }
            if entry.inline {
                let row = NSMenuItem()
                row.view = MenuButtonRow(
                    titles: entry.children.map(\.title),
                    actions: entry.children.map { $0.onClick ?? {} },
                    width: size(entry).width
                )
                menu.addItem(row)
                continue
            }
            let row = item(title: entry.title, icon: entry.icon, dimmed: entry.dimmed)
            if !entry.children.isEmpty {
                row.submenu = make(entry.children, retaining: &boxes)
            } else {
                bind(entry, to: row, retaining: &boxes)
            }
            menu.addItem(row)
        }
    }

    static func size(_ entry: MenuBarEntry) -> NSSize {
        NSSize(
            width: max(60, min(entry.size.width, 800)),
            height: max(24, min(entry.size.height, 600))
        )
    }

    private static func bind(_ entry: MenuBarEntry, to item: NSMenuItem, retaining boxes: inout [Action]) {
        // A label row keeps a no-op action so autoenable leaves it
        // readable instead of greying out text the user is meant to read.
        let box = Action(entry.onClick ?? {})
        boxes.append(box)
        item.representedObject = box
        item.target = box
        item.action = #selector(Action.invoke)
    }
}
