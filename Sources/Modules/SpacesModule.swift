// SpacesModule.swift — macotron.spaces: list, go, moveWindow, replaceSystemShortcuts, space:changed
import AppKit
import CQuickJS
import Foundation
import MacotronEngine

@MainActor
public final class SpacesModule: NativeModule {
    public let name = "spaces"
    public let moduleVersion = 1

    private weak var engine: Engine?
    private var observer: NSObjectProtocol?
    private var quitObserver: NSObjectProtocol?
    private var lastIDs: [UInt64] = []
    private let shortcuts = SpaceShortcuts()

    public init() {}

    public func setUp(in engine: Engine, options: [String: Any]) {
        self.engine = engine
        engine.configStore["__spacesModule"] = self
        guard !engine.dryRun else { return }
        lastIDs = Spaces.list().filter(\.current).map(\.id)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitIfChanged() }
        }
        SpaceShortcuts.giveBack()
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shortcuts.release() }
        }
    }

    public func register(in engine: Engine, options: [String: Any]) {
        let ctx = engine.context!
        let global = JS_GetGlobalObject(ctx)
        let macotron = JSBridge.getProperty(ctx, global, "macotron")
        let spaces = JS_NewObject(ctx)

        JSBridge.fn(ctx, spaces, "list", 0) { ctx, _, _, _ in
            guard let ctx else { return QJS_Undefined() }
            return JSBridge.newArray(ctx, Spaces.list().map(\.js))
        }

        JSBridge.fn(ctx, spaces, "current", 0) { ctx, _, _, _ in
            guard let ctx else { return QJS_Undefined() }
            guard let space = Spaces.current() else { return QJS_Null() }
            return JSBridge.newObject(ctx, space.js)
        }

        JSBridge.fn(ctx, spaces, "go", 2) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 1 else { return JSBridge.newBool(ctx!, false) }
            let spec = JSBridge.jsToSwift(ctx, argv[0])
            let opts = argc >= 2 ? JSBridge.jsToSwift(ctx, argv[1]) as? [String: Any] : nil
            if opts?["instant"] as? Bool == true {
                if Engine.isDryRun(ctx) { return JSBridge.newBool(ctx, true) }
                return JSBridge.newBool(ctx, SpaceSwipe.go(spec))
            }
            return JSBridge.newBool(ctx, Spaces.go(spec))
        }

        JSBridge.fn(ctx, spaces, "moveWindow", 2) { ctx, _, argc, argv in
            guard let ctx, let argv, argc >= 2 else { return JSBridge.newBool(ctx!, false) }
            let windowID = JSBridge.toInt32(ctx, argv[0])
            guard let space = Spaces.resolve(JSBridge.jsToSwift(ctx, argv[1])),
                  let cgID = WindowAX.cgWindowID(windowID) else {
                return JSBridge.newBool(ctx, false)
            }
            return JSBridge.newBool(ctx, Spaces.moveWindow(cgWindowID: cgID, space: space))
        }

        JSBridge.fn(ctx, spaces, "replaceSystemShortcuts", 0) { ctx, _, _, _ in
            guard let ctx else { return QJS_Undefined() }
            guard !Engine.isDryRun(ctx), let module: SpacesModule = Engine.module(ctx, "__spacesModule") else {
                return JS_NewInt32(ctx, 0)
            }
            return JS_NewInt32(ctx, Int32(module.shortcuts.take()))
        }

        JS_SetPropertyStr(ctx, macotron, "spaces", spaces)
        JS_FreeValue(ctx, macotron)
        JS_FreeValue(ctx, global)
    }

    public func cleanup() {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observer = nil
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
        quitObserver = nil
        shortcuts.release()
        engine = nil
    }

    private func emitIfChanged() {
        let current = Spaces.list().filter(\.current)
        let ids = current.map(\.id)
        guard ids != lastIDs else { return }
        lastIDs = ids
        guard let engine, let ctx = engine.context else { return }
        let payload: [String: Any]
        if let space = current.first {
            payload = space.js
        } else {
            payload = [:]
        }
        let data = JSBridge.newObject(ctx, payload)
        engine.eventBus.emit("space:changed", engine: engine, data: data)
        JS_FreeValue(ctx, data)
    }
}
