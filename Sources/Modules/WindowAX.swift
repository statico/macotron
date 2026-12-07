// WindowAX.swift — AX helpers shared by window, spaces, and watchers
import ApplicationServices
import AppKit
import CoreGraphics
import Darwin
import Foundation

enum WindowAX {
    static func windowID(pid: pid_t, index: Int) -> Int32 {
        Int32(pid) * 1000 + Int32(index)
    }

    /// Every AX window of every regular app, with its per-app index. The one
    /// walk: window.getAll, the restore snapshot, and anything else that needs
    /// "all the windows" share it rather than each keeping its own copy.
    static func enumerate(_ body: (NSRunningApplication, Int, AXUIElement) -> Void) {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                AXUIElementCreateApplication(app.processIdentifier),
                kAXWindowsAttribute as CFString,
                &windowsRef
            ) == .success, let windows = windowsRef as? [AXUIElement] else { continue }
            for (i, win) in windows.enumerated() { body(app, i, win) }
        }
    }

    static func resolve(id: Int32) -> AXUIElement? {
        let pid = pid_t(id / 1000)
        let index = Int(id % 1000)
        let appRef = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &windowsRef)
        guard err == .success, let windows = windowsRef as? [AXUIElement] else { return nil }
        guard index >= 0, index < windows.count else { return nil }
        return windows[index]
    }

    static func frame(_ win: AXUIElement) -> CGRect {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        var origin = CGPoint.zero
        var size = CGSize.zero
        if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef) == .success,
           let posRef {
            AXValueGetValue(posRef as! AXValue, .cgPoint, &origin)
        }
        if AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let sizeRef {
            AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        }
        return CGRect(origin: origin, size: size)
    }

    static func title(_ win: AXUIElement) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &ref) == .success,
              let title = ref as? String else {
            return ""
        }
        return title
    }

    /// What kind of window it is: AXStandardWindow, AXDialog, AXFloatingWindow,
    /// AXSystemDialog, and so on. Empty when the app does not say.
    static func subrole(_ win: AXUIElement) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &ref) == .success,
              let subrole = ref as? String else { return "" }
        return subrole
    }

    /// The window server layer of every window, by window number: 0 is a
    /// normal window, 3 is floating (picture-in-picture, utility panels).
    /// One window-server call covers a whole getAll.
    static func levels() -> [CGWindowID: Int] {
        guard let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        var out: [CGWindowID: Int] = [:]
        for w in info {
            if let n = w[kCGWindowNumber as String] as? Int, let l = w[kCGWindowLayer as String] as? Int {
                out[CGWindowID(n)] = l
            }
        }
        return out
    }

    static func index(of win: AXUIElement, pid: pid_t) -> Int {
        let appRef = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            return 0
        }
        // CFEqual compares the elements without an AX round trip per window,
        // and tells apart two windows that share a title.
        return windows.firstIndex { CFEqual($0, win) } ?? 0
    }

    static func setBool(_ win: AXUIElement, _ attr: String, _ value: Bool) -> Bool {
        AXUIElementSetAttributeValue(
            win,
            attr as CFString,
            value ? kCFBooleanTrue : kCFBooleanFalse
        ) == .success
    }

    /// Whether the window is in the Dock. `enumerate` yields minimized windows
    /// like any other, so anything that lays windows out has to ask.
    static func isMinimized(_ win: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &ref) == .success else { return false }
        return (ref as? Bool) ?? false
    }

    static func minimize(_ id: Int32, _ on: Bool) -> Bool {
        guard let win = resolve(id: id) else { return false }
        return setBool(win, kAXMinimizedAttribute as String, on)
    }

    static func setFullscreen(_ id: Int32, _ on: Bool) -> Bool {
        guard let win = resolve(id: id) else { return false }
        return setBool(win, "AXFullScreen", on)
    }

    static func close(_ id: Int32) -> Bool {
        guard let win = resolve(id: id) else { return false }
        var buttonRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXCloseButtonAttribute as CFString, &buttonRef) == .success,
              let button = buttonRef else {
            return false
        }
        return AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success
    }

    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    /// Looked up once. windowNumber runs for every window of every app on each
    /// getAll, and dlopen/dlsym per window is a lot of work for one symbol.
    private static let getWindowFn: GetWindowFn? = {
        guard let handle = dlopen(
            "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
            RTLD_LAZY
        ), let sym = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: GetWindowFn.self)
    }()

    /// The window server's own number for a window. Unlike the ids this module
    /// builds from a pid and an AX index, it does not change when the window is
    /// raised, retitled, or moved behind another window.
    static func windowNumber(_ win: AXUIElement) -> CGWindowID? {
        guard let fn = getWindowFn else { return nil }
        var cgID: CGWindowID = 0
        return fn(win, &cgID) == .success ? cgID : nil
    }

    static func cgWindowID(_ id: Int32) -> CGWindowID? {
        guard let win = resolve(id: id) else { return nil }
        return windowNumber(win)
    }
}

extension CGRect {
    /// The {x, y, width, height} shape every window/frame bridge hands to JS.
    var js: [String: Any] {
        ["x": Double(origin.x), "y": Double(origin.y),
         "width": Double(size.width), "height": Double(size.height)]
    }
}
