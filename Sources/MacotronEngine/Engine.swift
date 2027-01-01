// Engine.swift — QuickJS runtime lifecycle, timers, module registration
import CQuickJS
import Foundation
import os

private let logger = Logger(subsystem: "io.statico.macotron", category: "engine")
/// Plugin output gets its own category so `log show --predicate
/// 'category == "plugin"'` is a clean feed of just what plugins printed.
private let pluginLogger = Logger(subsystem: "io.statico.macotron", category: "plugin")

/// Copy a C string with js_malloc — QuickJS frees module names with js_free,
/// so plain strdup memory would crash the arena allocator.
private func jsStrdup(_ ctx: OpaquePointer?, _ string: String) -> UnsafeMutablePointer<CChar>? {
    let bytes = Array(string.utf8CString)
    guard let buf = js_malloc(ctx, bytes.count) else { return nil }
    bytes.withUnsafeBufferPointer { _ = memcpy(buf, $0.baseAddress!, bytes.count) }
    return buf.assumingMemoryBound(to: CChar.self)
}

public struct RegisteredCommand {
    public let id: String
    public let name: String
    public let description: String
    public let pluginFile: String
    public let arguments: [CommandArgumentSpec]
    public var callback: JSValue
}

public struct RegisteredHotkey {
    public let id: String
    public let pluginFile: String
    public let key: String
    public let defaultCombo: String

    public init(id: String, pluginFile: String, key: String, defaultCombo: String) {
        self.id = id
        self.pluginFile = pluginFile
        self.key = key
        self.defaultCombo = defaultCombo
    }
}

@MainActor
public final class Engine {
    /// Semver of the plugin-facing JS API (`macotron.version.api`).
    nonisolated public static let apiVersion = "1.10.0"

    /// Heap ceiling for all plugins together. Generous for scripting work, low
    /// enough that a runaway allocation throws instead of swapping the Mac.
    /// ponytail: one shared ceiling; per-plugin limits need per-plugin runtimes.
    public static let memoryLimit = 512 * 1024 * 1024

    /// JS stack ceiling. QuickJS turns an overrun into a catchable exception;
    /// without it, deep recursion in a plugin crashes the process.
    public static let stackLimit = 2 * 1024 * 1024

    public private(set) var runtime: OpaquePointer!

    /// The context native code works in: a plugin's own while it runs, the
    /// host's otherwise.
    public private(set) var context: OpaquePointer!

    /// Tests, the checker, and module glue run here. No plugin does.
    private var hostContext: OpaquePointer!

    /// One context per plugin, all in one runtime, so a plugin cannot see or
    /// patch another's globals, and native code knows who called it from the
    /// `ctx` it is handed.
    private var pluginContexts: [String: OpaquePointer] = [:]
    private var contextFiles: [OpaquePointer: String] = [:]

    /// macotron-runtime.js, evaluated into every plugin context as it is made.
    public var runtimeScript: String?

    /// Each module's merged options from the last `registerAllModules`.
    private var moduleOptions: [String: [String: Any]] = [:]
    public let eventBus = EventBus()

    private var modules: [NativeModule] = []
    /// The callback is held until the timer goes: a live function keeps its
    /// plugin's whole context from being freed.
    private var timers: [UInt32: (timer: Timer, callback: JSValue)] = [:]
    private var nextTimerID: UInt32 = 1
    private var interruptDeadline: Date?

    /// A native async promise in flight: resolve/reject plus any extra values
    /// (e.g. stream callbacks) that must be freed with the owning context.
    public struct PendingCompletion {
        public let resolve: JSValue
        public let reject: JSValue
        public let extras: [JSValue]
        /// Stops the native work behind the promise. Run on cancel and on reset.
        public var onCancel: (() -> Void)?
    }

    private var pendingCompletions: [UInt64: PendingCompletion] = [:]
    private var nextPendingToken: UInt64 = 1

    /// Registered commands keyed by stable id
    public var commandRegistry: [String: RegisteredCommand] = [:]

    /// Plugin hotkeys from `keyboard.on(id, default, callback)`, keyed by `{plugin}/{id}`.
    public var hotkeyRegistry: [String: RegisteredHotkey] = [:]

    /// Config store (populated by macotron.config() calls)
    public var configStore: [String: Any] = [:] {
        didSet {
            // Modules stash themselves here under "__name" at register time.
            // Settings re-reads replace the whole dictionary, which used to
            // evict them and leave every macotron.* binding a silent no-op.
            for (key, value) in oldValue where key.hasPrefix("__") && configStore[key] == nil {
                configStore[key] = value
            }
        }
    }

    /// Permission names declared by plugins via `macotron.plugin({ permissions })`.
    /// Cleared on every reload.
    public var declaredPermissions: Set<String> = []

    /// Plugin metadata (populated by macotron.plugin() calls during execution).
    /// Keyed by filename → raw metadata dict from JS.
    public var moduleMetadata: [String: [String: Any]] = [:]

    /// Event names registered via `macotron.on`, keyed by plugin filename.
    public var pluginEvents: [String: [String]] = [:]

    /// Latest `macotron.checks()` rows, keyed by plugin filename.
    public var pluginChecks: [String: [PluginCheck]] = [:]

    /// Fired after `pluginChecks` actually change (not on a no-op replace).
    public var onPluginChecksChanged: (() -> Void)?

    /// Open Settings → Plugins on the calling plugin.
    public var onOpenPluginSettings: ((String) -> Void)?

    /// User overrides for plugin options, loaded from settings.json pluginSettings.
    /// Keyed by filename → option key → value.
    public var moduleSettings: [String: [String: Any]] = [:]

    /// The file currently being evaluated (set by ModuleManager during executeFile).
    public var currentEvaluatingFile: String?

    /// Log output handler
    public var logHandler: ((String) -> Void)?

    /// When true, modules stub side effects (hotkeys, panels, notifications).
    public var dryRun = false

    /// The engine that owns a context. Every module hand-rolls this Unmanaged
    /// dance; it exists once here so new call sites do not have to.
    public static func of(_ ctx: OpaquePointer?) -> Engine? {
        guard let ctx, let opaque = JS_GetContextOpaque(ctx) else { return nil }
        return Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
    }

    public static func isDryRun(_ ctx: OpaquePointer?) -> Bool {
        of(ctx)?.dryRun ?? false
    }

    /// A module the app stashed in `configStore` under `key`, for the bindings
    /// that need to call back into their own module instance. Every module
    /// that needs one writes the same private lookup; this is that lookup.
    public static func module<T>(_ ctx: OpaquePointer?, _ key: String) -> T? {
        of(ctx)?.configStore[key] as? T
    }

    /// The plugin that owns `ctx`, or nil for the host context. Native code
    /// that hands out a plugin's own data keys it by this, never by
    /// `currentEvaluatingFile`, which says only whose callback is on the stack.
    public func pluginFile(_ ctx: OpaquePointer?) -> String? {
        ctx.flatMap { contextFiles[$0] }
    }

    /// The plugin whose secrets `ctx` may have. The host context gets none
    /// once plugins have their own, or code a plugin smuggles into it could
    /// pass as whichever plugin's callback happens to be running.
    public func secretOwner(_ ctx: OpaquePointer?) -> String? {
        pluginFile(ctx) ?? (pluginContexts.isEmpty ? currentEvaluatingFile : nil)
    }

    /// The plugin to file bookkeeping under: the caller's context, else the
    /// file being evaluated in the host (tests and the checker).
    public func callerFile(_ ctx: OpaquePointer?) -> String? {
        pluginFile(ctx) ?? currentEvaluatingFile
    }

    /// Run `body` with `ctx` as `context`. A reset inside `body` frees the
    /// contexts, so this falls back to the new host rather than restore one.
    public func withContext<T>(_ ctx: OpaquePointer, _ body: () -> T) -> T {
        let previous = context
        context = ctx
        defer {
            let live = previous == hostContext || previous.map { contextFiles[$0] != nil } == true
            context = live ? previous : hostContext
        }
        return body()
    }

    /// The context for `file`, made on first use with its own globals, its own
    /// `macotron`, and the runtime script.
    @discardableResult
    public func pluginContext(_ file: String) -> OpaquePointer {
        if let ctx = pluginContexts[file] { return ctx }
        let ctx = JS_NewContext(runtime)!
        pluginContexts[file] = ctx
        contextFiles[ctx] = file
        withContext(ctx) {
            setupTimerGlobals()
            setupCoreGlobals()
            installBindings()
            if let runtimeScript { evaluate(runtimeScript, filename: "macotron-runtime.js") }
        }
        return ctx
    }

    /// Base directory for resolving ES module imports (set by ModuleManager)
    public var moduleBaseDir: URL?

    /// Session-only hot reload also skips the import hash gate (mirrors ModuleManager.hotReload).
    public var bypassImportTrust = false

    public init() {
        runtime = JS_NewRuntime()
        // Unbounded by default. A plugin that allocates in a loop otherwise
        // takes the whole app down with it, and deep recursion segfaults rather
        // than throwing a catchable RangeError.
        JS_SetMemoryLimit(runtime, Self.memoryLimit)
        JS_SetMaxStackSize(runtime, Self.stackLimit)
        hostContext = JS_NewContext(runtime)
        context = hostContext
        setupInterruptHandler()
        setupRejectionTracker()
        setupModuleLoader()
        setupTimerGlobals()
        setupCoreGlobals()
    }

    /// Most recent unhandled promise rejection, so tests can assert the
    /// tracker is actually wired through the C calling convention.
    public var lastUnhandledRejection: String?

    /// Rejections seen without a handler, held until the job queue drains:
    /// a handler attached later in the same tick un-reports its rejection,
    /// so judging at rejection time would flag ordinary reject-then-catch.
    private var pendingRejections: [String] = []

    /// An async plugin callback that throws after its first `await` never
    /// surfaces through `callJS` — the call already returned a promise by
    /// then. Without this hook the plugin just stops painting with no trace.
    private func setupRejectionTracker() {
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        JS_SetHostPromiseRejectionTracker(runtime, { ctx, _, reason, isHandled, opaque in
            guard let ctx, let opaque else { return }
            let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
            var message = JSBridge.toString(ctx, reason) ?? "unknown"
            let stack = JSBridge.getProperty(ctx, reason, "stack")
            if !JS_IsUndefined(stack), let text = JSBridge.toString(ctx, stack),
               !text.isEmpty {
                message += "\n" + text
            }
            JS_FreeValue(ctx, stack)
            if isHandled {
                // ponytail: matched by message, not promise identity; two
                // simultaneous identical rejections could un-report both.
                if let idx = engine.pendingRejections.firstIndex(of: message) {
                    engine.pendingRejections.remove(at: idx)
                }
            } else {
                engine.pendingRejections.append(message)
            }
        }, opaque)
    }

    /// Report rejections still unhandled once the microtask queue is empty.
    private func flushPendingRejections() {
        for message in pendingRejections {
            lastUnhandledRejection = message
            logger.error("unhandled promise rejection: \(message, privacy: .public)")
        }
        pendingRejections.removeAll()
    }

    // MARK: - ES Module Loader

    private func setupModuleLoader() {
        let opaque = Unmanaged.passUnretained(self).toOpaque()

        JS_SetModuleLoaderFunc(
            runtime,
            // Normalize: resolve module name relative to base
            { ctx, baseName, moduleName, opaque -> UnsafeMutablePointer<CChar>? in
                guard let moduleName else { return nil }
                let name = String(cString: moduleName)

                // Absolute paths pass through
                if name.hasPrefix("/") {
                    return jsStrdup(ctx, name)
                }

                // Resolve relative paths against the importing module's directory
                if name.hasPrefix("."), let baseName {
                    let base = String(cString: baseName)
                    let baseURL = URL(fileURLWithPath: base).deletingLastPathComponent()
                    var resolved = baseURL.appending(path: name).path()
                    if !resolved.hasSuffix(".js") { resolved += ".js" }
                    return jsStrdup(ctx, resolved)
                }

                // Non-relative names: resolve against moduleBaseDir
                if let opaque {
                    let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                    if let baseDir = engine.moduleBaseDir {
                        var resolved = baseDir.appending(path: name).path()
                        if !resolved.hasSuffix(".js") { resolved += ".js" }
                        return jsStrdup(ctx, resolved)
                    }
                }

                return jsStrdup(ctx, name)
            },
            // Loader: read file and compile as ES module
            { ctx, moduleName, opaque -> OpaquePointer? in
                guard let ctx, let moduleName, let opaque else { return nil }
                let filePath = String(cString: moduleName)
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()

                guard let source = try? String(contentsOfFile: filePath, encoding: .utf8) else {
                    logger.error("ES module not found: \(filePath)")
                    return nil
                }

                // Files under the workdir must match the trust ledger; bundle
                // files (macotron-runtime.js) live outside it and stay ungated.
                if let baseDir = engine.moduleBaseDir,
                   let key = PluginTrust.workdirKey(path: filePath, baseDir: baseDir),
                   !engine.bypassImportTrust,
                   !PluginTrust.matches(filename: key, source: source) {
                    logger.error("ES module not approved: \(key)")
                    return nil
                }

                return source.withCString { cStr in
                    QJS_CompileModule(ctx, cStr, source.utf8.count, filePath)
                }
            },
            opaque
        )
    }

    // MARK: - Time Budgets

    /// Plugin load and hot reload. Generous: a plugin may legitimately do real
    /// setup work once.
    public static let loadBudget: TimeInterval = 5

    /// Anything a plugin runs in response to something happening — a command,
    /// a timer, an event, a menu click, a promise handler.
    public static let callbackBudget: TimeInterval = 5

    /// CGEvent tap listeners. macOS disables a tap that does not answer fast
    /// enough, and until it does the whole system's input is stalled, so this
    /// one is deliberately far tighter than the rest.
    public static let inputBudget: TimeInterval = 0.25

    /// Run `body` with an interrupt deadline in force. Nested entries keep the
    /// tighter of the two: a tap listener that fires a command must not be able
    /// to buy itself a fresh five seconds.
    public func withDeadline<T>(_ seconds: TimeInterval, _ body: () -> T) -> T {
        let previous = interruptDeadline
        let deadline = Date().addingTimeInterval(seconds)
        interruptDeadline = previous.map { min($0, deadline) } ?? deadline
        defer { interruptDeadline = previous }
        return body()
    }

    /// Call a plugin function under a time budget, log any exception, and drain
    /// the microtask queue behind it. Every native -> JS callback goes through
    /// here: the deadline is useless if one entry point can skip it, and a
    /// silently swallowed exception is how a plugin stops working with no trace.
    ///
    /// Returns the call's result, which the caller owns and must free, or nil if
    /// the call threw (including when the deadline interrupted it).
    @discardableResult
    public func callJS(
        _ fn: JSValue,
        _ args: [JSValue] = [],
        budget: TimeInterval? = nil,
        label: @autoclosure () -> String = "callback",
        drain: Bool = true
    ) -> JSValue? {
        let result = withDeadline(budget ?? Self.callbackBudget) { () -> JSValue in
            var argv = args
            return argv.withUnsafeMutableBufferPointer { buf in
                JS_Call(context, fn, QJS_Undefined(), Int32(buf.count), buf.baseAddress)
            }
        }
        if drain { drainJobQueue(budget: budget) }
        guard !JS_IsException(result) else {
            let text = label()
            let err = JSBridge.getExceptionString(context)
            logger.error("\(text, privacy: .public): \(err, privacy: .public)")
            return nil
        }
        return result
    }

    // MARK: - Interrupt Handler

    private func setupInterruptHandler() {
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        JS_SetInterruptHandler(runtime, { _, opaque -> Int32 in
            guard let opaque else { return 0 }
            let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
            if let deadline = engine.interruptDeadline, Date() > deadline {
                return 1
            }
            return 0
        }, opaque)
    }

    // MARK: - Timer Globals

    private func setupTimerGlobals() {
        let global = JS_GetGlobalObject(context)
        let opaque = Unmanaged.passUnretained(self).toOpaque()

        // Store engine pointer on the context for C callbacks to retrieve
        JS_SetContextOpaque(context, opaque)

        // setTimeout
        JS_SetPropertyStr(context, global, "setTimeout",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
                let opaque = JS_GetContextOpaque(ctx)
                guard let opaque else { return QJS_Undefined() }
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                let callback = argv[0]
                var ms: Int32 = 0
                if argc > 1 { JS_ToInt32(ctx, &ms, argv[1]) }
                let id = engine.scheduleTimer(callback: callback, ms: ms, repeats: false, file: engine.callerFile(ctx))
                return JS_NewInt32(ctx, Int32(id))
            }, "setTimeout", 2))

        // setInterval
        JS_SetPropertyStr(context, global, "setInterval",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 2 else { return QJS_Undefined() }
                let opaque = JS_GetContextOpaque(ctx)
                guard let opaque else { return QJS_Undefined() }
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                let callback = argv[0]
                var ms: Int32 = 0
                JS_ToInt32(ctx, &ms, argv[1])
                let id = engine.scheduleTimer(callback: callback, ms: ms, repeats: true, file: engine.callerFile(ctx))
                return JS_NewInt32(ctx, Int32(id))
            }, "setInterval", 2))

        // clearTimeout / clearInterval (same function)
        let clearTimerFn = JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
            guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
            let opaque = JS_GetContextOpaque(ctx)
            guard let opaque else { return QJS_Undefined() }
            let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
            var id: Int32 = 0
            JS_ToInt32(ctx, &id, argv[0])
            engine.cancelTimer(UInt32(id))
            return QJS_Undefined()
        }, "clearTimeout", 1)
        JS_SetPropertyStr(context, global, "clearTimeout", clearTimerFn)
        JS_SetPropertyStr(context, global, "clearInterval", JS_DupValue(context, clearTimerFn))

        JS_FreeValue(context, global)
    }

    // MARK: - Core Globals

    private func setupCoreGlobals() {
        let global = JS_GetGlobalObject(context)

        // $$__log — called by macotron.log / console.log
        JS_SetPropertyStr(context, global, "$$__log",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
                let msg = JSBridge.toString(ctx, argv[0]) ?? ""
                let level = argc >= 2 ? (JSBridge.toString(ctx, argv[1]) ?? "") : ""
                let opaque = JS_GetContextOpaque(ctx)
                var plugin = ""
                if let opaque {
                    let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                    engine.logHandler?(msg)
                    plugin = engine.callerFile(ctx) ?? ""
                }
                // Name the plugin, or `log show` gives a wall of anonymous lines.
                // Errors and warnings go out at levels the log keeps by default;
                // plain logs stay at info, which needs `log show --info`.
                let line = plugin.isEmpty ? msg : "\(plugin): \(msg)"
                switch level {
                case "error": pluginLogger.error("\(line, privacy: .public)")
                case "warn": pluginLogger.notice("\(line, privacy: .public)")
                default: pluginLogger.info("\(line, privacy: .public)")
                }
                return QJS_Undefined()
            }, "$$__log", 1))

        // $$__on — event bus subscribe
        JS_SetPropertyStr(context, global, "$$__on",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 2 else { return QJS_Undefined() }
                let event = JSBridge.toString(ctx, argv[0]) ?? ""
                let opaque = JS_GetContextOpaque(ctx)
                if let opaque {
                    let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                    engine.eventBus.on(event, callback: argv[1], ctx: ctx)
                    engine.recordPluginEvent(event, file: engine.callerFile(ctx))
                }
                return QJS_Undefined()
            }, "$$__on", 2))

        // $$__off — event bus unsubscribe
        JS_SetPropertyStr(context, global, "$$__off",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 2 else { return QJS_Undefined() }
                let event = JSBridge.toString(ctx, argv[0]) ?? ""
                let opaque = JS_GetContextOpaque(ctx)
                if let opaque {
                    let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                    engine.eventBus.off(event, callback: argv[1], ctx: ctx)
                }
                return QJS_Undefined()
            }, "$$__off", 2))

        // $$__registerCommand — command registration
        JS_SetPropertyStr(context, global, "$$__registerCommand",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 3 else { return QJS_Undefined() }
                let name = JSBridge.toString(ctx, argv[0]) ?? ""
                let desc = JSBridge.toString(ctx, argv[1]) ?? ""
                let opaque = JS_GetContextOpaque(ctx)
                guard let opaque else { return QJS_Undefined() }
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                let callback = JS_DupValue(ctx, argv[2])

                var opts: [String: Any] = [:]
                if argc >= 4, !JSBridge.isUndefined(argv[3]), !JSBridge.isNull(argv[3]) {
                    opts = JSBridge.jsToSwift(ctx, argv[3]) as? [String: Any] ?? [:]
                }

                let pluginFile = engine.callerFile(ctx) ?? ""
                var commandID = pluginFile.isEmpty ? name : "\(pluginFile)/\(name)"
                if let explicit = opts["id"] as? String, !explicit.isEmpty {
                    commandID = explicit
                }
                let arguments = CommandArgumentSpec.parseList(opts["arguments"])

                if engine.commandRegistry[commandID] != nil {
                    NSLog("[Macotron] command id '%@' overwritten", commandID)
                }

                engine.commandRegistry[commandID] = RegisteredCommand(
                    id: commandID,
                    name: name,
                    description: desc,
                    pluginFile: pluginFile,
                    arguments: arguments,
                    callback: callback
                )
                return QJS_Undefined()
            }, "$$__registerCommand", 4))

        // $$__requirePermissions — called by macotron.requirePermissions()
        JS_SetPropertyStr(context, global, "$$__requirePermissions",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
                let opaque = JS_GetContextOpaque(ctx)
                guard let opaque else { return QJS_Undefined() }
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()

                engine.addDeclaredPermissions(JSBridge.jsToSwift(ctx, argv[0]))
                return QJS_Undefined()
            }, "$$__requirePermissions", 1))

        // $$__config — called by macotron.config() to store user options
        JS_SetPropertyStr(context, global, "$$__config",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
                let opaque = JS_GetContextOpaque(ctx)
                guard let opaque else { return QJS_Undefined() }
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()

                // Parse the JS object into configStore
                let opts = argv[0]
                engine.configStore = JSBridge.jsToSwift(ctx, opts) as? [String: Any] ?? [:]
                return QJS_Undefined()
            }, "$$__config", 1))

        // $$__module — called by macotron.plugin() to declare metadata & options.
        // Stores metadata, returns resolved options (defaults merged with user overrides).
        JS_SetPropertyStr(context, global, "$$__module",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
                let opaque = JS_GetContextOpaque(ctx)
                guard let opaque else { return QJS_Undefined() }
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()

                let metadata = JSBridge.jsToSwift(ctx, argv[0]) as? [String: Any] ?? [:]
                let filename = engine.callerFile(ctx) ?? "<unknown>"
                let owner = engine.secretOwner(ctx)

                engine.moduleMetadata[filename] = metadata
                engine.addDeclaredPermissions(metadata["permissions"])

                // Build resolved options: defaults merged with user overrides.
                // Password options store a Keychain account ref in settings.json;
                // the plugin always sees the resolved secret (or ""), never the ref.
                let optionDefs = metadata["options"] as? [String: [String: Any]] ?? [:]
                let userOverrides = engine.moduleSettings[filename] ?? [:]
                var resolved: [String: Any] = [:]
                for (key, def) in optionDefs {
                    let type = def["type"] as? String ?? "string"
                    if type == "password" {
                        if owner == filename, let ref = userOverrides[key] as? String, !ref.isEmpty,
                           let secret = KeychainStore.read(account: ref), !secret.isEmpty {
                            resolved[key] = secret
                        } else {
                            resolved[key] = ""
                        }
                    } else if let userVal = userOverrides[key] {
                        resolved[key] = userVal
                    } else if let defaultVal = def["default"] {
                        resolved[key] = defaultVal
                    }
                }

                return JSBridge.anyToJS(ctx, resolved)
            }, "$$__module", 1))

        JS_SetPropertyStr(context, global, "$$__checks",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
                let opaque = JS_GetContextOpaque(ctx)
                guard let opaque else { return QJS_Undefined() }
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                engine.replaceChecks(JSBridge.jsToSwift(ctx, argv[0]), file: engine.callerFile(ctx))
                return QJS_Undefined()
            }, "$$__checks", 1))

        JS_SetPropertyStr(context, global, "$$__openSettings",
            JS_NewCFunction(context, { ctx, thisVal, argc, argv -> JSValue in
                guard let ctx else { return QJS_Undefined() }
                let opaque = JS_GetContextOpaque(ctx)
                guard let opaque else { return QJS_Undefined() }
                let engine = Unmanaged<Engine>.fromOpaque(opaque).takeUnretainedValue()
                engine.openPluginSettings(engine.callerFile(ctx))
                return QJS_Undefined()
            }, "$$__openSettings", 0))

        JS_FreeValue(context, global)
    }

    func openPluginSettings(_ file: String?) {
        guard let file, !file.isEmpty else { return }
        let open = onOpenPluginSettings
        DispatchQueue.main.async { open?(file) }
    }

    public func recordPluginEvent(_ event: String, file: String?) {
        guard let file, !file.isEmpty, !event.isEmpty else { return }
        var events = pluginEvents[file] ?? []
        if !events.contains(event) {
            events.append(event)
            pluginEvents[file] = events
        }
    }

    func replaceChecks(_ value: Any?, file: String?) {
        guard let file, !file.isEmpty else { return }
        let rows = PluginCheck.parseList(value)
        let next: [PluginCheck]? = rows.isEmpty ? nil : rows
        if pluginChecks[file] == next { return }
        pluginChecks[file] = next
        onPluginChecksChanged?()
    }

    func addDeclaredPermissions(_ value: Any?) {
        if let list = value as? [Any] {
            for item in list {
                if let name = item as? String { declaredPermissions.insert(name) }
            }
        } else if let name = value as? String {
            declaredPermissions.insert(name)
        }
    }

    // MARK: - Timer Management

    private func scheduleTimer(callback: JSValue, ms: Int32, repeats: Bool, file pluginFile: String?) -> UInt32 {
        let id = nextTimerID
        nextTimerID += 1
        let protectedCallback = JS_DupValue(context, callback)

        let interval = TimeInterval(max(ms, 1)) / 1000
        let timer = Timer(timeInterval: interval, repeats: repeats) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Held for the call: a callback that clears its own timer
                // releases the timer's reference while it is still running.
                let callback = JS_DupValue(self.context, protectedCallback)
                defer { JS_FreeValue(self.context, callback) }
                self.withEvaluatingFile(pluginFile) {
                    let label = repeats ? "setInterval" : "setTimeout"
                    if let result = self.callJS(
                        callback, label: "\(pluginFile ?? "timer"): \(label)"
                    ) {
                        JS_FreeValue(self.context, result)
                    }
                }
                if !repeats { self.cancelTimer(id) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        timers[id] = (timer, protectedCallback)
        return id
    }

    /// Run `body` as `file`: its name, and its context if it has one, so the
    /// values native code makes for it land in its own context.
    public func withEvaluatingFile(_ file: String?, _ body: () -> Void) {
        let previous = currentEvaluatingFile
        if let file, !file.isEmpty {
            currentEvaluatingFile = file
        }
        defer { currentEvaluatingFile = previous }
        if let file, let ctx = pluginContexts[file] {
            withContext(ctx, body)
        } else {
            body()
        }
    }

    public func cancelTimer(_ id: UInt32) {
        guard let entry = timers.removeValue(forKey: id) else { return }
        entry.timer.invalidate()
        JS_FreeValue(context, entry.callback)
    }

    public func cancelAllTimers() {
        for entry in timers.values {
            entry.timer.invalidate()
            JS_FreeValue(context, entry.callback)
        }
        timers.removeAll()
    }

    // MARK: - Pending Completions

    /// Track an in-flight native promise so `reset()` can reject it before
    /// freeing the context. Takes ownership of the passed (dup'd) values.
    public func registerPending(resolve: JSValue, reject: JSValue, extras: [JSValue] = []) -> UInt64 {
        let token = nextPendingToken
        nextPendingToken += 1
        pendingCompletions[token] = PendingCompletion(resolve: resolve, reject: reject, extras: extras)
        return token
    }

    /// Claim a completion when native work finishes. Returns nil if `reset()`
    /// already rejected it — drop the stale result without touching the context.
    public func claimPending(_ token: UInt64) -> PendingCompletion? {
        pendingCompletions.removeValue(forKey: token)
    }

    /// Say how to stop an in-flight operation, once there is something to stop.
    public func onCancelPending(_ token: UInt64, _ stop: @escaping () -> Void) {
        pendingCompletions[token]?.onCancel = stop
    }

    /// True while the operation is still in flight (for progress callbacks).
    public func isPending(_ token: UInt64) -> Bool {
        pendingCompletions[token] != nil
    }

    /// Reject and free every in-flight promise. Must run while the old context
    /// is alive. Rejection handlers may re-enter async bridges and register new
    /// pendings, so repeat until stably empty — nothing may survive JS_FreeContext.
    private func rejectAllPending(_ reason: String) {
        var rounds = 0
        while !pendingCompletions.isEmpty {
            rounds += 1
            let batch = pendingCompletions
            pendingCompletions.removeAll()
            for pending in batch.values {
                pending.onCancel?()
                // ponytail: after 64 re-arm rounds, free without running the
                // rejection (a handler is spawning work in a loop); JS never
                // observes the settle but the context stays safe to free.
                if rounds <= 64 {
                    var err = JSBridge.newString(context, reason)
                    _ = JS_Call(context, pending.reject, QJS_Undefined(), 1, &err)
                    JS_FreeValue(context, err)
                }
                JS_FreeValue(context, pending.resolve)
                JS_FreeValue(context, pending.reject)
                for extra in pending.extras {
                    JS_FreeValue(context, extra)
                }
            }
            if rounds <= 64 {
                drainJobQueue()
            }
        }
    }

    // MARK: - Job Queue

    /// Drain the QuickJS microtask/Promise queue.
    ///
    /// This is where `.then` handlers actually run — `JS_Call(resolve, ...)`
    /// only queues them — so the budget has to cover this loop or every one of
    /// the ~20 native promise bridges would be an unpoliced way back into JS.
    public func drainJobQueue(budget: TimeInterval? = nil) {
        withDeadline(budget ?? Self.callbackBudget) {
            var ctx: OpaquePointer?
            while true {
                let ret = JS_ExecutePendingJob(runtime, &ctx)
                if ret <= 0 { break }
                // A promise chain that re-arms itself never returns <= 0, so the
                // interrupt deadline alone would not stop it: check it here too.
                if let deadline = interruptDeadline, Date() > deadline {
                    logger.error("job queue interrupted: still draining past its budget")
                    break
                }
            }
        }
        flushPendingRejections()
    }

    // MARK: - Evaluate

    /// Wrap a plugin in a function, so it may `return` early at the top level
    /// and two files checked in one context do not collide on `const opts`.
    public static func isolatedPlugin(_ source: String) -> String {
        "(function(){\n\(source)\n})();"
    }

    /// Evaluate JS code, auto-detecting ES modules. Returns (result, error).
    @discardableResult
    public func evaluate(_ js: String, filename: String = "<eval>") -> (String?, String?) {
        let result = withDeadline(Self.loadBudget) {
            js.withCString { cStr in
                QJS_EvalAutoDetect(context, cStr, js.utf8.count, filename)
            }
        }
        drainJobQueue()

        if JS_IsException(result) {
            let errStr = JSBridge.getExceptionString(context)
            logger.error("JS error in \(filename): \(errStr)")
            return (nil, errStr)
        }

        let str = JS_ToCString(context, result)
        let output = str != nil ? String(cString: str!) : nil
        if let str { JS_FreeCString(context, str) }
        JS_FreeValue(context, result)
        return (output, nil)
    }

    @discardableResult
    public func invokeCommand(_ id: String, args: [String: Any] = [:]) -> Bool {
        guard let cmd = commandRegistry[id] else { return false }
        withEvaluatingFile(cmd.pluginFile) {
            let arg = JSBridge.newObject(context, args)
            if let result = callJS(cmd.callback, [arg], label: "command \(id)") {
                JS_FreeValue(context, result)
            }
            JS_FreeValue(context, arg)
        }
        return true
    }

    /// Compile JS source to bytecode for caching.
    public func compileToBytecode(_ js: String, filename: String) -> Data? {
        var outLen: Int = 0
        let buf = js.withCString { cStr in
            QJS_CompileToBytecode(context, cStr, js.utf8.count, filename, &outLen)
        }
        guard let buf, outLen > 0 else { return nil }
        let data = Data(bytes: buf, count: outLen)
        js_free(context, buf)
        return data
    }

    /// Evaluate cached bytecode. Returns (result, error).
    @discardableResult
    public func evaluateBytecode(_ data: Data, filename: String = "<bytecode>") -> (String?, String?) {
        let result = withDeadline(Self.loadBudget) {
            data.withUnsafeBytes { rawBuf in
                QJS_EvalBytecode(context, rawBuf.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count)
            }
        }
        drainJobQueue()

        if JS_IsException(result) {
            let errStr = JSBridge.getExceptionString(context)
            logger.error("Bytecode error in \(filename): \(errStr)")
            return (nil, errStr)
        }

        let str = JS_ToCString(context, result)
        let output = str != nil ? String(cString: str!) : nil
        if let str { JS_FreeCString(context, str) }
        JS_FreeValue(context, result)
        return (output, nil)
    }

    // MARK: - Module Registration

    /// Register a native module
    public func addModule(_ module: NativeModule) {
        modules.append(module)
    }

    /// Set up every module once with current options from configStore, then
    /// bind them in the current context. Plugin contexts made after this get
    /// the same bindings.
    public func registerAllModules() {
        let userOptions = configStore["modules"] as? [String: [String: Any]] ?? [:]
        moduleOptions = [:]
        for module in modules {
            moduleOptions[module.name] = module.defaultOptions.merging(
                userOptions[module.name] ?? [:],
                uniquingKeysWith: { _, user in user }
            )
        }
        for module in modules {
            module.setUp(in: self, options: moduleOptions[module.name] ?? [:])
        }
        installBindings()
    }

    /// A fresh `macotron` global in the current context, with every module bound.
    private func installBindings() {
        let global = JS_GetGlobalObject(context)
        let macotronObj = JS_NewObject(context)

        // Version info
        let versionObj = JS_NewObject(context)
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        JS_SetPropertyStr(context, versionObj, "app", JSBridge.newString(context, appVersion))
        JS_SetPropertyStr(context, versionObj, "api", JSBridge.newString(context, Self.apiVersion))

        let modulesVersion = JS_NewObject(context)
        for module in modules {
            JS_SetPropertyStr(context, modulesVersion, module.name,
                              JSBridge.newInt32(context, Int32(module.moduleVersion)))
        }
        JS_SetPropertyStr(context, versionObj, "modules", modulesVersion)
        JS_SetPropertyStr(context, macotronObj, "version", versionObj)

        JS_SetPropertyStr(context, global, "macotron", macotronObj)
        JS_FreeValue(context, global)

        for module in modules {
            module.register(in: self, options: moduleOptions[module.name] ?? [:])
        }
    }

    /// Called after plugins have been evaluated following a reset.
    public func notifyModulesDidReload() {
        for module in modules {
            module.didReload()
        }
    }

    // MARK: - Reset

    /// Full reset for reload
    public func reset() {
        // Settle in-flight native promises while their context still exists;
        // late completions find their token claimed and drop silently.
        StepTimer.measure("reset rejectAllPending") {
            rejectAllPending("Engine reset: operation cancelled")
        }

        // Cleanup modules
        for module in modules {
            StepTimer.measure("reset \(module.name).cleanup") { module.cleanup() }
        }

        // Clear state
        cancelAllTimers()
        eventBus.removeAllListeners()
        moduleMetadata.removeAll()
        declaredPermissions.removeAll()
        pluginChecks.removeAll()
        pluginEvents.removeAll()

        // Free old command callbacks
        for (_, cmd) in commandRegistry {
            JS_FreeValue(context, cmd.callback)
        }
        commandRegistry.removeAll()
        hotkeyRegistry.removeAll()

        StepTimer.measure("reset JS_FreeContext") {
            for ctx in pluginContexts.values { JS_FreeContext(ctx) }
            JS_FreeContext(hostContext)
        }
        pluginContexts.removeAll()
        contextFiles.removeAll()
        hostContext = JS_NewContext(runtime)
        context = hostContext
        setupTimerGlobals()
        setupCoreGlobals()
    }

    // No deinit needed — Engine lives for the app's entire lifetime.
    // The OS reclaims all resources on process exit.
}
