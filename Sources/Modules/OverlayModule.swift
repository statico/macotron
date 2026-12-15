// OverlayModule.swift — macotron.overlay: a click-through web layer over every screen
import AppKit
import CQuickJS
import Darwin
import Foundation
import MacotronEngine
import WebKit

/// A page drawn over everything on every screen. Clicks go through it to the
/// apps underneath unless the plugin makes it interactive. The pointer is
/// sent straight into the page as `macotron:pointer` events: a mouse move
/// happens up to 120 times a second, and a trip through the plugin's own
/// JavaScript for each one would leave whatever follows the pointer behind.
@MainActor
final class OverlayHost {
    let id: String
    private var windows: [(NSPanel, WKWebView)] = []
    private let pointer: Bool
    private(set) var hidesCursor = false

    init(id: String, html: String, pointer: Bool, hideCursor: Bool) {
        self.id = id
        self.pointer = pointer
        // ponytail: one window per screen at open; a display plugged in later
        // gets no overlay until the plugin opens it again.
        for screen in NSScreen.screens {
            let panel = OverlayPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            panel.isReleasedWhenClosed = false

            let web = WKWebView(frame: NSRect(origin: .zero, size: screen.frame.size))
            web.setValue(false, forKey: "drawsBackground")
            web.autoresizingMask = [.width, .height]
            web.loadHTMLString(Self.page(html), baseURL: nil)
            panel.contentView = web
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            windows.append((panel, web))
        }
        if hideCursor { setCursorHidden(true) }
    }

    static func page(_ html: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <style>html,body{margin:0;width:100%;height:100%;background:transparent;overflow:hidden;
        font:13px -apple-system,system-ui;-webkit-user-select:none;cursor:none}</style>
        \(html)
        """
    }

    var wantsPointer: Bool { pointer }

    func setInteractive(_ on: Bool) {
        for (panel, _) in windows { panel.ignoresMouseEvents = !on }
    }

    /// `point` is in Cocoa screen coordinates. Each screen's page gets it in
    /// its own CSS pixels, top-left origin, even when the pointer is on
    /// another screen, so a stroke can leave one screen and enter the next.
    func sendPointer(type: String, point: NSPoint, button: Int, flags: [String]) {
        for (panel, web) in windows {
            let f = panel.frame
            let x = point.x - f.minX, y = f.maxY - point.y
            let on = f.contains(point)
            let flagList = flags.map { "\"\($0)\"" }.joined(separator: ",")
            web.evaluateJavaScript(
                "window.dispatchEvent(new CustomEvent('macotron:pointer',{detail:{type:'\(type)',x:\(x),y:\(y),button:\(button),onScreen:\(on),flags:[\(flagList)]}}))"
            )
        }
    }

    func post(_ data: Any) {
        let json: String
        if JSONSerialization.isValidJSONObject([data]),
           let raw = try? JSONSerialization.data(withJSONObject: data, options: .fragmentsAllowed),
           let s = String(data: raw, encoding: .utf8) {
            json = s
        } else {
            json = "null"
        }
        for (_, web) in windows {
            web.evaluateJavaScript("window.dispatchEvent(new MessageEvent('message',{data:\(json)}))")
        }
    }

    func setCursorHidden(_ hide: Bool) {
        guard hide != hidesCursor else { return }
        hidesCursor = hide
        if hide {
            Cursor.allowHidingInBackground()
            CGDisplayHideCursor(CGMainDisplayID())
        } else {
            CGDisplayShowCursor(CGMainDisplayID())
        }
    }

    func close() {
        setCursorHidden(false)
        for (panel, web) in windows {
            web.stopLoading()
            panel.orderOut(nil)
            panel.close()
        }
        windows.removeAll()
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A background app may only hide the cursor after it sets this
/// window-server property. It is not public API: if a macOS update drops it,
/// the call does nothing and the real cursor stays on screen.
private enum Cursor {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    static func allowHidingInBackground() {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let conn = dlsym(handle, "_CGSDefaultConnection"),
              let set = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let cid = unsafeBitCast(conn, to: DefaultConnection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}

/// Watches the mouse while any overlay wants it. Moves and drags are
/// coalesced to one per run-loop turn; presses and releases go out at once,
/// after the move before them.
@MainActor
final class OverlayPointer {
    static let shared = OverlayPointer()
    var hosts: () -> [OverlayHost] = { [] }
    private var monitors: [Any] = []
    private var pendingMove: (String, NSPoint, [String])?
    private var flushScheduled = false

    func update() {
        let wanted = hosts().contains { $0.wantsPointer }
        if wanted, monitors.isEmpty { start() }
        if !wanted, !monitors.isEmpty { stop() }
    }

    private func start() {
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        ]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(global) }
        // Global monitors miss events sent to Macotron's own windows, which is
        // every event while an overlay is interactive.
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) { monitors.append(local) }
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        pendingMove = nil
    }

    private func handle(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        let flags = Self.flags(event.modifierFlags)
        switch event.type {
        case .mouseMoved:
            queueMove("move", point, flags)
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            queueMove("drag", point, flags)
        case .leftMouseDown, .rightMouseDown:
            flush()
            send("down", point, event.type == .rightMouseDown ? 2 : 0, flags)
        case .leftMouseUp, .rightMouseUp:
            flush()
            send("up", point, event.type == .rightMouseUp ? 2 : 0, flags)
        default:
            break
        }
    }

    private func queueMove(_ type: String, _ point: NSPoint, _ flags: [String]) {
        pendingMove = (type, point, flags)
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }

    private func flush() {
        flushScheduled = false
        guard let (type, point, flags) = pendingMove else { return }
        pendingMove = nil
        send(type, point, 0, flags)
    }

    private func send(_ type: String, _ point: NSPoint, _ button: Int, _ flags: [String]) {
        for host in hosts() where host.wantsPointer {
            host.sendPointer(type: type, point: point, button: button, flags: flags)
        }
    }

    static func flags(_ f: NSEvent.ModifierFlags) -> [String] {
        var out: [String] = []
        if f.contains(.command) { out.append("cmd") }
        if f.contains(.shift) { out.append("shift") }
        if f.contains(.control) { out.append("ctrl") }
        if f.contains(.option) { out.append("opt") }
        if f.contains(.function) { out.append("fn") }
        return out
    }
}

private final class OverlayModuleState: @unchecked Sendable {
    static let shared = OverlayModuleState()
    weak var module: OverlayModule?
}

@MainActor
public final class OverlayModule: NativeModule {
    public let name = "overlay"
    private var overlays: [String: OverlayHost] = [:]
    private var counter = 0

    public init() {}

    public func setUp(in engine: Engine, options: [String: Any]) {
        OverlayModuleState.shared.module = self
        OverlayPointer.shared.hosts = { [weak self] in self.map { Array($0.overlays.values) } ?? [] }
    }

    public func register(in engine: Engine, options: [String: Any]) {
        let ctx = engine.context!
        let global = JS_GetGlobalObject(ctx)
        let macotron = JSBridge.getProperty(ctx, global, "macotron")
        let obj = JS_NewObject(ctx)

        JSBridge.fn(ctx, obj, "open", 1) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 1, JS_IsObject(argv[0]) else {
                return QJS_ThrowTypeError(ctx, "overlay.open requires an options object")
            }
            guard let module = OverlayModuleState.shared.module else {
                return QJS_ThrowTypeError(ctx, "overlay not available")
            }
            let opts = argv[0]
            let html = JSBridge.string(ctx, opts, "html") ?? ""
            let pointer = JSBridge.bool(ctx, opts, "pointer") ?? true
            let hideCursor = JSBridge.bool(ctx, opts, "hideCursor") ?? false
            let id: String
            if let requested = JSBridge.string(ctx, opts, "id"), !requested.isEmpty {
                id = requested
            } else {
                module.counter += 1
                id = "overlay-\(module.counter)"
            }
            if Engine.isDryRun(ctx) { return JSBridge.newString(ctx, id) }
            module.overlays.removeValue(forKey: id)?.close()
            module.overlays[id] = OverlayHost(id: id, html: html, pointer: pointer, hideCursor: hideCursor)
            OverlayPointer.shared.update()
            return JSBridge.newString(ctx, id)
        }

        JSBridge.fn(ctx, obj, "close", 1) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 1, let id = JSBridge.toString(ctx, argv[0]),
                  let module = OverlayModuleState.shared.module else { return QJS_Undefined() }
            module.overlays.removeValue(forKey: id)?.close()
            OverlayPointer.shared.update()
            return QJS_Undefined()
        }

        JSBridge.fn(ctx, obj, "setInteractive", 2) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 2, let id = JSBridge.toString(ctx, argv[0]),
                  let host = OverlayModuleState.shared.module?.overlays[id] else { return JSBridge.newBool(ctx!, false) }
            host.setInteractive(JS_ToBool(ctx, argv[1]) != 0)
            return JSBridge.newBool(ctx, true)
        }

        JSBridge.fn(ctx, obj, "setCursorHidden", 2) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 2, let id = JSBridge.toString(ctx, argv[0]),
                  let host = OverlayModuleState.shared.module?.overlays[id] else { return JSBridge.newBool(ctx!, false) }
            host.setCursorHidden(JS_ToBool(ctx, argv[1]) != 0)
            return JSBridge.newBool(ctx, true)
        }

        JSBridge.fn(ctx, obj, "postMessage", 2) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 2, let id = JSBridge.toString(ctx, argv[0]),
                  let host = OverlayModuleState.shared.module?.overlays[id] else { return QJS_Undefined() }
            host.post(JSBridge.jsToSwift(ctx, argv[1]))
            return QJS_Undefined()
        }

        JSBridge.fn(ctx, obj, "isOpen", 1) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 1, let id = JSBridge.toString(ctx, argv[0]) else { return JSBridge.newBool(ctx!, false) }
            return JSBridge.newBool(ctx, OverlayModuleState.shared.module?.overlays[id] != nil)
        }

        JS_SetPropertyStr(ctx, macotron, "overlay", obj)
        JS_FreeValue(ctx, macotron)
        JS_FreeValue(ctx, global)
    }

    public func cleanup() {
        for host in overlays.values { host.close() }
        overlays.removeAll()
        OverlayPointer.shared.update()
    }
}
