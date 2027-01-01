import Foundation
import Network
import Testing
@testable import AI
@testable import MacotronEngine
@testable import Modules

@Suite("AI errors and endpoints")
struct AIErrorTests {
    @Test("finds the sentence in every provider's error shape", arguments: [
        (#"{"error":{"message":"bad key","type":"x"}}"#, "bad key"),
        (#"[{"error":{"message":"bad key"}}]"#, "bad key"),
        (#"{"code":"c","error":"bad key"}"#, "bad key"),
        (#"{"detail":"bad key"}"#, "bad key"),
        (#"{"message":"bad key"}"#, "bad key"),
        ("bad key", "bad key"),
        ("", "The server gave no reason."),
    ])
    func shapes(body: String, expected: String) {
        #expect(AIErrorBody.message(from: Data(body.utf8)) == expected)
    }

    @Test("typed-in base URLs fail with a reason instead of crashing")
    func urls() throws {
        #expect(try endpoint("http://127.0.0.1:11434/v1/ ", "/models").absoluteString == "http://127.0.0.1:11434/v1/models")
        for bad in ["", "localhost", "file:///etc", "https://", "not a url"] {
            #expect(throws: AIProviderError.self) { try endpoint(bad, "/models") }
        }
    }
}

@Suite("AI command-line tools")
struct CLIProviderTests {
    private func event(_ tool: CLIProvider.Tool, _ line: String) -> CLIProvider.Event? {
        CLIProvider.event(tool, Data(line.utf8))
    }

    @Test("reads Claude Code's stream-json")
    func claude() {
        #expect(event(.claude, #"{"type":"system","subtype":"init"}"#) == nil)
        #expect(event(.claude, #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}}"#) == .text("Hi"))
        #expect(event(.claude, #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hm"}}}"#) == nil)
        #expect(event(.claude, #"{"type":"stream_event","event":{"type":"message_start","message":{}}}"#) == .message)
        #expect(event(.claude, #"{"type":"result","is_error":false,"result":"Hi"}"#) == .done("Hi"))
        #expect(event(.claude, #"{"type":"result","is_error":true,"result":"Not logged in"}"#) == .failed("Not logged in"))
        #expect(event(.claude, "not json") == nil)
    }

    @Test("reads Codex's JSONL")
    func codex() {
        #expect(event(.codex, #"{"type":"item.completed","item":{"id":"1","type":"reasoning","text":"hm"}}"#) == nil)
        #expect(event(.codex, #"{"type":"item.completed","item":{"id":"2","type":"agent_message","text":"Hi"}}"#) == .text("Hi\n\n"))
        #expect(event(.codex, #"{"type":"turn.completed","usage":{}}"#) == .done(nil))
        #expect(event(.codex, #"{"type":"turn.failed","error":{"message":"no quota"}}"#) == .failed("no quota"))
    }

    @Test("sends earlier turns as a transcript, and a lone question as itself")
    func prompt() {
        #expect(CLIProvider.prompt(.claude, [.user("Hi")], system: "S") == "Hi")
        let chat = [AIChatMessage.user("A"), AIChatMessage(role: "assistant", content: "B"), .user("C")]
        let text = CLIProvider.prompt(.codex, chat, system: "S")
        #expect(text.hasPrefix("S\n\n"))
        #expect(text.contains("<user>\nA\n</user>\n\n<assistant>\nB\n</assistant>"))
        #expect(text.hasSuffix("\n\nC"))
    }
}

@Suite("Markdown HTML")
struct MarkdownHTMLTests {
    @Test("nothing in the text becomes markup or a request")
    func safe() {
        let html = MarkdownHTML.render("""
        Hi <script>x()</script> [a](javascript:x) ![i](https://e.com/i.png) [q](https://e.com/?"onclick=x)

        <img src=x onerror=x>
        """)
        #expect(!html.contains("<script") && !html.contains("<img") && !html.contains("javascript:"))
        #expect(!html.contains("\"onclick"))
        #expect(html.contains(#"<a href="https://e.com/i.png">i</a>"#))
    }

    @Test("blocks nest and table rows keep their empty cells")
    func blocks() {
        #expect(MarkdownHTML.render("- a\n  1. b\n- c") == """
        <ul><li value="1"><p>a</p><ol><li value="1"><p>b</p></li></ol></li><li value="2"><p>c</p></li></ul>
        """)
        #expect(MarkdownHTML.render("|A|B|C|\n|-|-|-|\n|1||3|\n||2||") == "<table>"
            + "<tr><th>A</th><th>B</th><th>C</th></tr><tr><td>1</td><td></td><td>3</td></tr>"
            + "<tr><td></td><td>2</td><td></td></tr></table>")
        // Half a reply, as it streams in.
        #expect(MarkdownHTML.render("```js\na < b") == "<pre><code>a &lt; b\n</code></pre>")
    }
}

/// The real runtime script and module against a model server on this Mac.
@MainActor
@Suite("AI sources", .serialized)
struct AISourcesTests {
    private func engine() throws -> Engine {
        let engine = Engine()
        engine.addModule(AIModule())
        engine.registerAllModules()
        let runtime = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/Macotron/Resources/macotron-runtime.js")
        engine.evaluate(try String(contentsOf: runtime, encoding: .utf8), filename: "macotron-runtime.js")
        return engine
    }

    private func read(_ engine: Engine, _ js: String) -> String {
        let (value, error) = engine.evaluate(js)
        #expect(error == nil, "\(error ?? "")")
        return value ?? ""
    }

    private func settled(_ engine: Engine) async throws -> String {
        for _ in 0..<200 where read(engine, "globalThis.out") == "" {
            try await Task.sleep(for: .milliseconds(20))
        }
        return read(engine, "globalThis.out")
    }

    @Test("each source shows only its own fields, and builds its own client")
    func options() throws {
        let engine = try engine()
        #expect(read(engine, """
            const o = macotron.ai.options();
            Object.keys(o).filter(k => o[k].showIf && o[k].showIf.groq === true).join()
            """) == "groqKey,groqModel")
        #expect(read(engine, """
            const pick = (o) => macotron.ai.fromOptions(o).map(c => [c.id, c.label, c._apiKey, c._model, c._baseURL].join("|")).join("\\n");
            [pick({}),
             pick({ groq: true, groqKey: " g\\n", openaiKey: "o", anthropic: true, anthropicKey: "a", anthropicModel: "m" }).split("\\n").reverse().join("\\n"),
             pick({ groq: true, openaiKey: "o" }),
             pick({ custom: true, customKey: "c" })].join("\\n")
            """) == """
            local|Apple Intelligence · On-device|||
            groq|Groq · openai/gpt-oss-120b|g|openai/gpt-oss-120b|https://api.groq.com/openai/v1
            anthropic|Anthropic · m|a|m|
            groq|Groq · openai/gpt-oss-120b|||
            custom|Custom server|c||
            """)
    }

    @Test("a custom source with no address fails instead of sending its key to OpenAI")
    func customWithoutURL() async throws {
        let engine = try engine()
        _ = read(engine, """
            globalThis.out = "";
            macotron.ai.fromOptions({ custom: true, customKey: "secret" })[0].chat("hi")
                .then(t => { out = "ok:" + t; }, e => { out = String(e); });
            """)
        #expect(try await settled(engine).hasPrefix("No base URL is set."))
    }

    @Test("streams from a compatible server, finding its model first")
    func streams() async throws {
        let server = try await FakeModelServer.start(reply: [
            #"data: {"choices":[{"delta":{"role":"assistant","content":""}}]}"#,
            #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#,
            #"data:{"choices":[{"delta":{"content":"lo"}}]}"#,
            #"data: {"choices":[],"usage":{}}"#,
            "data: [DONE]",
        ])
        defer { server.stop() }
        let engine = try engine()
        _ = read(engine, """
            globalThis.out = ""; globalThis.chunks = [];
            macotron.ai.fromOptions({ custom: true, customURL: "http://127.0.0.1:\(server.port)/v1/" })[0]
                .stream("hi", { onChunk: c => chunks.push(c) })
                .then(t => { out = t + "|" + chunks.join(); }, e => { out = "failed:" + e; });
            """)
        #expect(try await settled(engine) == "Hello|Hel,lo")
        #expect(server.requests.contains { $0.contains(#""model":"chat-1""#) })
    }

    @Test("line separators inside a reply survive, and so does a last line with no end")
    func unicodeLineSeparators() async throws {
        let server = try await FakeModelServer.start(reply: [
            "data: {\"choices\":[{\"delta\":{\"content\":\"a\u{2028}b\"}}]}\r",
            "data: {\"choices\":[{\"delta\":{\"content\":\"\u{85}c\"}}]}",
        ], ending: "")
        defer { server.stop() }
        let engine = try engine()
        _ = read(engine, """
            globalThis.out = "";
            macotron.ai.openai({ baseURL: "http://127.0.0.1:\(server.port)/v1", model: "m" })
                .stream("hi", { temperature: NaN })
                .then(t => { out = t; }, e => { out = "failed:" + e; });
            """)
        #expect(try await settled(engine) == "a\u{2028}b\u{85}c")
    }

    @Test("a stream with no text in it rejects")
    func emptyStream() async throws {
        let server = try await FakeModelServer.start(reply: ["data: [DONE]"])
        defer { server.stop() }
        let engine = try engine()
        _ = read(engine, """
            globalThis.out = "";
            macotron.ai.openai({ baseURL: "http://127.0.0.1:\(server.port)/v1", model: "m" }).stream("hi")
                .then(t => { out = "ok:" + t; }, e => { out = "failed"; });
            """)
        #expect(try await settled(engine) == "failed")
    }

    @Test("a message cannot make Claude Code read a file")
    func claudeReadsNothing() throws {
        for web in [false, true] {
            let arguments = CLIProvider.arguments(.claude, model: nil, system: nil, web: web)
            let settings = try #require(arguments.firstIndex(of: "--settings"))
            #expect(arguments[settings + 1] == #"{"permissions":{"deny":["Read"]}}"#)
            let tools = try #require(arguments.firstIndex(of: "--tools"))
            #expect(arguments[tools + 1] == (web ? "WebSearch,WebFetch" : ""))
        }
    }

    @Test("web access is on by default in Settings, and off for a plugin that does not ask")
    func webAccess() throws {
        let engine = try engine()
        #expect(read(engine, """
            const d = macotron.ai.options();
            const web = (o) => macotron.ai.fromOptions(o).map(c => c.id + ":" + !!c._web).join();
            [d.claudeCodeWeb.default, d.codexWeb.default, "groqWeb" in d,
             web({ claudeCode: true, claudeCodeWeb: true, codex: true, codexWeb: false }),
             !!macotron.ai.cli()._web].join("|")
            """) == "true|true|false|claudeCode:true,codex:false|false")
        #expect(CLIProvider.arguments(.codex, model: nil, system: nil, web: false).contains(#"web_search="disabled""#))
    }

    @Test("an error inside the stream rejects with its message")
    func streamError() async throws {
        let server = try await FakeModelServer.start(reply: [
            #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#,
            #"data: {"error":{"message":"overloaded"}}"#,
        ])
        defer { server.stop() }
        let engine = try engine()
        _ = read(engine, """
            globalThis.out = "";
            macotron.ai.openai({ baseURL: "http://127.0.0.1:\(server.port)/v1", model: "m" }).stream("hi")
                .then(t => { out = "ok:" + t; }, e => { out = String(e); });
            """)
        #expect(try await settled(engine) == "overloaded")
    }

    @Test("cancel rejects at once and no later chunk arrives")
    func cancel() async throws {
        let server = try await FakeModelServer.start(reply: nil)
        defer { server.stop() }
        let engine = try engine()
        _ = read(engine, """
            globalThis.out = ""; globalThis.chunks = 0;
            const run = macotron.ai.openai({ baseURL: "http://127.0.0.1:\(server.port)/v1", model: "m" })
                .stream("hi", { onChunk: () => { chunks++; } });
            run.then(t => { out = "ok:" + t; }, e => { out = String(e); });
            const { cancel } = run;
            cancel(); run.cancel();
            """)
        #expect(read(engine, "out + '|' + chunks") == "Cancelled|0")
    }
}

@Suite("Plugin option visibility")
struct PluginOptionsTests {
    @Test func showIf() {
        let defs: [String: [String: Any]] = [
            "source": ["default": "local"],
            "key": ["showIf": ["source": "openai"]],
            "url": ["showIf": ["source": ["ollama", "custom"]]],
            "groq": ["default": false],
            "groqKey": ["showIf": ["groq": true]],
        ]
        func visible(_ settings: [String: Any]) -> [String] {
            defs.keys.sorted().filter { PluginOptions.isVisible(defs[$0]!, in: defs, settings: settings) }
        }
        #expect(visible([:]) == ["groq", "source"])
        #expect(visible(["source": "openai"]) == ["groq", "key", "source"])
        #expect(visible(["source": "custom"]) == ["groq", "source", "url"])
        #expect(visible(["groq": true]) == ["groq", "groqKey", "source"])
    }
}

/// Just enough HTTP to answer `/models` and `/chat/completions`. A nil reply
/// accepts the request and never answers.
private final class FakeModelServer: @unchecked Sendable {
    let port: UInt16
    private let listener: NWListener
    private let lock = NSLock()
    private var seen: [String] = []
    var requests: [String] { lock.withLock { seen } }

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    static func start(reply: [String]?, ending: String = "\n\n") async throws -> FakeModelServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let handler = Responder()
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            handler.serve(connection, reply: reply.map { $0.joined(separator: "\n\n") + ending })
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    done.resume(returning: listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        let server = FakeModelServer(listener: listener, port: port)
        handler.record = { [weak server] text in server?.lock.withLock { server?.seen.append(text) } }
        return server
    }

    func stop() { listener.cancel() }

    private final class Responder: @unchecked Sendable {
        var record: ((String) -> Void)?

        func serve(_ connection: NWConnection, reply: String?, so far: Data = Data()) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, ended, _ in
                let all = far + (data ?? Data())
                let text = String(decoding: all, as: UTF8.self)
                let complete = text.hasPrefix("GET") ? text.contains("\r\n\r\n") : text.hasSuffix("}")
                guard complete else {
                    if !ended { self.serve(connection, reply: reply, so: all) }
                    return
                }
                self.record?(text)
                let body: String
                if text.hasPrefix("GET") {
                    body = #"{"data":[{"id":"text-embedding-1"},{"id":"chat-1"}]}"#
                } else if let reply {
                    body = reply
                } else { return }
                let head = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }
}
