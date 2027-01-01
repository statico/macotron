// AIModule.swift — macotron.ai: AI provider namespace with chat/stream methods
import AI
import CQuickJS
import Foundation
import MacotronEngine

@MainActor
public final class AIModule: NativeModule {
    public let name = "ai"

    public init() {}

    public func register(in engine: Engine, options: [String: Any]) {
        let ctx = engine.context!
        let global = JS_GetGlobalObject(ctx)
        let macotron = JSBridge.getProperty(ctx, global, "macotron")

        let aiObj = JS_NewObject(ctx)

        // macotron.ai.claude(opts?) → AI client object
        JSBridge.fn(ctx, aiObj, "claude", 1) { ctx, _, argc, argv in
            guard let ctx else { return QJS_Undefined() }
            return AIModule.client(ctx, "claude", argc, argv)
        }
        let claudeFn = JS_GetPropertyStr(ctx, aiObj, "claude")
        JS_SetPropertyStr(ctx, aiObj, "anthropic", JS_DupValue(ctx, claudeFn))
        JS_FreeValue(ctx, claudeFn)

        JSBridge.fn(ctx, aiObj, "openai", 1) { ctx, _, argc, argv in
            guard let ctx else { return QJS_Undefined() }
            return AIModule.client(ctx, "openai", argc, argv)
        }

        JSBridge.fn(ctx, aiObj, "gemini", 1) { ctx, _, argc, argv in
            guard let ctx else { return QJS_Undefined() }
            return AIModule.client(ctx, "gemini", argc, argv)
        }

        // macotron.ai.cli({ tool: "claude" | "codex", model?, web? }): a command-line
        // tool the user has installed and signed in to.
        JSBridge.fn(ctx, aiObj, "cli", 1) { ctx, _, argc, argv in
            guard let ctx else { return QJS_Undefined() }
            var tool = CLIProvider.Tool.claude
            if let argv, argc >= 1, JS_IsObject(argv[0]), let name = JSBridge.string(ctx, argv[0], "tool") {
                guard let named = CLIProvider.Tool(rawValue: name) else {
                    return "ai.cli: tool must be \"claude\" or \"codex\"".withCString { QJS_ThrowTypeError(ctx, $0) }
                }
                tool = named
            }
            return AIModule.client(ctx, "cli-\(tool.rawValue)", argc, argv)
        }

        // local takes no key or model: it is whatever is running on this Mac.
        JSBridge.fn(ctx, aiObj, "local", 0) { ctx, _, _, _ in
            guard let ctx else { return QJS_Undefined() }
            return AIModule.createClientObject(
                ctx: ctx, providerName: "local", apiKey: nil, model: nil, baseURL: nil
            )
        }

        JS_SetPropertyStr(ctx, macotron, "ai", aiObj)
        JS_FreeValue(ctx, macotron)
        JS_FreeValue(ctx, global)
    }

    // MARK: - Client Object Builder

    /// Create a JS object with .chat and .stream methods.
    @MainActor
    fileprivate static func createClientObject(
        ctx: OpaquePointer,
        providerName: String,
        apiKey: String?,
        model: String?,
        baseURL: String?,
        web: Bool = false
    ) -> JSValue {
        let clientObj = JS_NewObject(ctx)

        JS_SetPropertyStr(ctx, clientObj, "_provider", JSBridge.newString(ctx, providerName))
        if let apiKey {
            JS_SetPropertyStr(ctx, clientObj, "_apiKey", JSBridge.newString(ctx, apiKey))
        }
        if let model {
            JS_SetPropertyStr(ctx, clientObj, "_model", JSBridge.newString(ctx, model))
        }
        if let baseURL {
            JS_SetPropertyStr(ctx, clientObj, "_baseURL", JSBridge.newString(ctx, baseURL))
        }
        if web { JS_SetPropertyStr(ctx, clientObj, "_web", JSBridge.newBool(ctx, true)) }

        JSBridge.fn(ctx, clientObj, "chat", 2) { ctx, thisVal, argc, argv -> JSValue in
            guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
            let messages: [AIChatMessage]
            do {
                messages = try AIModule.parseMessages(ctx: ctx, value: argv[0])
            } catch {
                return error.localizedDescription.withCString { QJS_ThrowTypeError(ctx, $0) }
            }
            guard let call = AIModule.request(ctx, thisVal, argc, argv) else {
                return "Unknown AI provider".withCString { QJS_ThrowTypeError(ctx, $0) }
            }

            var task: Task<Void, Never>?
            let (promise, settle) = JSBridge.deferred(ctx, dryRun: "", onCancel: { task?.cancel() })
            // deferred has already resolved the stub; do not go to the network.
            if Engine.isDryRun(ctx) { return promise }
            task = Task.detached {
                do {
                    let text = try await call.provider.chat(messages: messages, options: call.options)
                    await MainActor.run { settle(.value(text)) }
                } catch {
                    await MainActor.run { settle(.failure(error.localizedDescription)) }
                }
            }
            return promise
        }

        JSBridge.fn(ctx, clientObj, "stream", 2) { ctx, thisVal, argc, argv -> JSValue in
            guard let ctx, let argv, argc >= 1 else { return QJS_Undefined() }
            let messages: [AIChatMessage]
            do {
                messages = try AIModule.parseMessages(ctx: ctx, value: argv[0])
            } catch {
                return error.localizedDescription.withCString { QJS_ThrowTypeError(ctx, $0) }
            }
            guard let call = AIModule.request(ctx, thisVal, argc, argv) else {
                return "Unknown AI provider".withCString { QJS_ThrowTypeError(ctx, $0) }
            }

            var jsOnChunk: JSValue?
            if argc >= 2 {
                let onChunkVal = JSBridge.getProperty(ctx, argv[1], "onChunk")
                if JS_IsFunction(ctx, onChunkVal) {
                    jsOnChunk = JS_DupValue(ctx, onChunkVal)
                }
                JS_FreeValue(ctx, onChunkVal)
            }

            if Engine.isDryRun(ctx) {
                if let jsOnChunk { JS_FreeValue(ctx, jsOnChunk) }
                return JSBridge.deferred(ctx, dryRun: "").promise
            }
            // Not JSBridge.deferred: the chunk callback has to be freed if the
            // engine resets mid-stream, and only registerPending's `extras`
            // carries something to free alongside the promise pair.
            var resolving = [JSValue](repeating: QJS_Undefined(), count: 2)
            let promise = JS_NewPromiseCapability(ctx, &resolving)
            let resolve = JS_DupValue(ctx, resolving[0])
            let reject = JS_DupValue(ctx, resolving[1])
            JS_FreeValue(ctx, resolving[0])
            JS_FreeValue(ctx, resolving[1])
            guard let engine = Engine.of(ctx) else {
                JS_FreeValue(ctx, resolve)
                JS_FreeValue(ctx, reject)
                if let jsOnChunk { JS_FreeValue(ctx, jsOnChunk) }
                return promise
            }
            let token = engine.registerPending(
                resolve: resolve,
                reject: reject,
                extras: jsOnChunk.map { [$0] } ?? []
            )
            // promise.cancel() stops the model. The token is bound to the
            // function, out of reach of JS: every module's promises share them.
            var bound = JSBridge.newFloat64(ctx, Double(token))
            let cancel = JS_NewCFunctionData(ctx, { ctx, _, _, _, _, data in
                guard let ctx, let data, let engine = Engine.of(ctx) else { return QJS_Undefined() }
                let token = UInt64(JSBridge.toDouble(ctx, data[0]))
                // JS is still on the stack, so whoever called in drains the queue.
                MainActor.assumeIsolated {
                    AIModule.settleStream(engine, ctx, nil, token, ok: false, "Cancelled", drain: false)
                }
                return QJS_Undefined()
            }, 0, 0, 1, &bound)
            JS_SetPropertyStr(ctx, promise, "cancel", cancel)

            nonisolated(unsafe) let capturedCtx = ctx
            let capturedOnChunk = jsOnChunk
            // Whose code this is, so `settings.open` and the like still know
            // after the await.
            let file = engine.callerFile(ctx)

            let task = Task.detached {
                do {
                    let text = try await call.provider.stream(
                        messages: messages,
                        options: call.options,
                        onChunk: { chunk in
                            DispatchQueue.main.async {
                                MainActor.assumeIsolated {
                                    guard engine.isPending(token), let capturedOnChunk else { return }
                                    engine.withEvaluatingFile(file) {
                                        let arg = JSBridge.newString(capturedCtx, chunk)
                                        // The callback may cancel, which frees it.
                                        let callback = JS_DupValue(capturedCtx, capturedOnChunk)
                                        if let result = engine.callJS(callback, [arg], label: "ai onChunk") {
                                            JS_FreeValue(capturedCtx, result)
                                        }
                                        JS_FreeValue(capturedCtx, callback)
                                        JS_FreeValue(capturedCtx, arg)
                                    }
                                }
                            }
                        }
                    )
                    // Through the same queue as the chunks, so the last one
                    // cannot arrive after the promise has settled.
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            AIModule.settleStream(engine, capturedCtx, file, token, ok: true, text)
                        }
                    }
                } catch {
                    let message = error.localizedDescription
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            AIModule.settleStream(engine, capturedCtx, file, token, ok: false, message)
                        }
                    }
                }
            }
            engine.onCancelPending(token) { task.cancel() }
            return promise
        }

        return clientObj
    }

    /// Settle one stream promise, stop whatever still runs behind it, and free
    /// everything it held: the capability pair and the chunk callback
    /// registered alongside it.
    @MainActor
    fileprivate static func settleStream(
        _ engine: Engine, _ ctx: OpaquePointer, _ file: String?, _ token: UInt64, ok: Bool, _ text: String,
        drain: Bool = true
    ) {
        guard let pending = engine.claimPending(token) else { return }
        pending.onCancel?()
        engine.withEvaluatingFile(file) {
            let value = JSBridge.newString(ctx, text)
            if let result = engine.callJS(ok ? pending.resolve : pending.reject, [value], label: "ai stream", drain: drain) {
                JS_FreeValue(ctx, result)
            }
            JS_FreeValue(ctx, value)
            JS_FreeValue(ctx, pending.resolve)
            JS_FreeValue(ctx, pending.reject)
            for extra in pending.extras { JS_FreeValue(ctx, extra) }
        }
    }

    /// A client object from an optional `{ apiKey, model, baseURL, web }` argument.
    /// These come straight from Settings fields: trim what a paste drags in, and
    /// read a blank key or model as not set. A blank base URL stays blank, so
    /// that it fails rather than sends someone else's key to OpenAI.
    private static func client(
        _ ctx: OpaquePointer, _ name: String, _ argc: Int32, _ argv: UnsafePointer<JSValue>?
    ) -> JSValue {
        var apiKey: String?
        var model: String?
        var baseURL: String?
        var web = false
        if let argv, argc >= 1, JS_IsObject(argv[0]) {
            func field(_ key: String) -> String? {
                JSBridge.string(ctx, argv[0], key)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            apiKey = field("apiKey").flatMap { $0.isEmpty ? nil : $0 }
            model = field("model").flatMap { $0.isEmpty ? nil : $0 }
            baseURL = field("baseURL")
            web = JSBridge.bool(ctx, argv[0], "web") ?? false
        }
        return createClientObject(ctx: ctx, providerName: name, apiKey: apiKey, model: model, baseURL: baseURL, web: web)
    }

    /// The provider stamped on the client object plus the per-request options
    /// from `argv[1]`. chat and stream read exactly the same seven fields.
    /// nil means the client names a provider that does not exist.
    private static func request(
        _ ctx: OpaquePointer, _ thisVal: JSValue, _ argc: Int32, _ argv: UnsafePointer<JSValue>?
    ) -> (provider: AIProvider, options: AIRequestOptions)? {
        let name = JSBridge.string(ctx, thisVal, "_provider") ?? "unknown"
        let apiKey = JSBridge.string(ctx, thisVal, "_apiKey")
        let storedModel = JSBridge.string(ctx, thisVal, "_model")
        let baseURL = JSBridge.string(ctx, thisVal, "_baseURL")
        let web = JSBridge.bool(ctx, thisVal, "_web") ?? false
        guard let provider = provider(name, apiKey: apiKey, model: storedModel, baseURL: baseURL, web: web) else { return nil }

        var model = storedModel
        var maxTokens: Int?
        var temperature: Double?
        var systemPrompt: String?
        if let argv, argc >= 2, JS_IsObject(argv[1]) {
            let opts = argv[1]
            model = JSBridge.string(ctx, opts, "model") ?? storedModel
            maxTokens = JSBridge.int(ctx, opts, "maxTokens")
            // JSONSerialization raises on NaN, which Swift cannot catch.
            temperature = JSBridge.double(ctx, opts, "temperature").flatMap { $0.isFinite ? $0 : nil }
            systemPrompt = JSBridge.string(ctx, opts, "system")
        }
        return (provider, AIRequestOptions(
            model: model,
            maxTokens: maxTokens,
            temperature: temperature,
            systemPrompt: systemPrompt
        ))
    }

    private static func parseMessages(ctx: OpaquePointer, value: JSValue) throws -> [AIChatMessage] {
        if JS_IsString(value) {
            let text = JSBridge.toString(ctx, value) ?? ""
            return try AIChatMessages.normalize([.user(text)])
        }
        let lengthVal = JSBridge.getProperty(ctx, value, "length")
        defer { JS_FreeValue(ctx, lengthVal) }
        guard !JSBridge.isUndefined(lengthVal) else {
            throw AIChatMessageError.emptyMessages
        }
        let length = Int(JSBridge.toInt32(ctx, lengthVal))
        var messages: [AIChatMessage] = []
        for i in 0..<max(0, length) {
            let elem = JS_GetPropertyUint32(ctx, value, UInt32(i))
            defer { JS_FreeValue(ctx, elem) }
            let roleVal = JSBridge.getProperty(ctx, elem, "role")
            let contentVal = JSBridge.getProperty(ctx, elem, "content")
            defer {
                JS_FreeValue(ctx, roleVal)
                JS_FreeValue(ctx, contentVal)
            }
            let role = JSBridge.toString(ctx, roleVal) ?? ""
            let content = JSBridge.toString(ctx, contentVal) ?? ""
            messages.append(AIChatMessage(role: role, content: content))
        }
        return try AIChatMessages.normalize(messages)
    }

    private static func provider(_ name: String, apiKey: String?, model: String?, baseURL: String?, web: Bool) -> AIProvider? {
        switch name {
        case "claude": return ClaudeProvider(apiKey: apiKey, model: model)
        case "openai": return OpenAIProvider(apiKey: apiKey, model: model, baseURL: baseURL)
        case "gemini": return GeminiProvider(apiKey: apiKey, model: model)
        case "local": return LocalProvider()
        case "cli-claude": return CLIProvider(tool: .claude, model: model, web: web)
        case "cli-codex": return CLIProvider(tool: .codex, model: model, web: web)
        default: return nil
        }
    }
}
