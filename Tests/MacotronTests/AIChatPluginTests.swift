import Foundation
import Testing
@testable import MacotronEngine

/// The two chat plugins against a fake model that the test feeds by hand.
@MainActor
@Suite("AI chat plugins")
struct AIChatPluginTests {
    /// `page(m)` is what the panel would send, `last()` the newest full paint,
    /// `model.say/end/fail` drive the newest reply.
    private static let mock = """
    globalThis.store = globalThis.store || {};
    globalThis.localStorage = { getItem: k => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
    globalThis.console = { warn() {}, error() {} };
    globalThis.setTimeout = f => { f(); };
    globalThis.posts = []; globalThis.calls = []; globalThis.titles = []; globalThis.opened = [];
    let open = null, page = null, closed = null;
    const last = () => posts.filter(p => p.type === "show").pop();
    const model = {};
    const close = () => { const id = open; open = null; if (closed) closed({ id }); };
    globalThis.macotron = {
      plugin: () => ({}),
      on: (name, f) => { closed = f; },
      command: (name, about, f) => { globalThis.openPanel = f; },
      settings: { open() { opened.push("settings"); } },
      url: { open(u) { opened.push(u); } },
      markdown: { html: t => "<p>" + t + "</p>" },
      panel: {
        focus: id => open === id,
        open: o => { open = o.id; globalThis.pageHTML = o.html; },
        close: id => { if (open === id) { opened.push("closed"); close(); } },
        onMessage: (id, f) => { page = f; },
        postMessage: (id, m) => { posts.push(JSON.parse(JSON.stringify(m))); },
      },
      ai: {
        options: () => ({}),
        fromOptions: () => ["one", "two"].map(id => ({
          id, label: "Fake " + id,
          chat: text => new Promise((ok, no) => { titles.push({ text, ok, no, id }); }),
          stream: (messages, o) => {
            calls.push(messages.map(m => m.role[0] + ":" + m.content).join());
            model.id = id;
            let no;
            const promise = new Promise((ok, fail) => { model.end = ok; no = model.fail = fail; });
            promise.cancel = () => { model.cancelled = true; no("Cancelled"); };
            model.say = o.onChunk;
            return promise;
          },
        })),
      },
    };
    """

    private func load(_ plugin: String, store: String = "{}") throws -> Engine {
        try PluginHarness.load(
            plugin: plugin, mock: "globalThis.store = \(store);\n" + Self.mock, extra: "openPanel();"
        )
    }

    @discardableResult
    private func js(_ engine: Engine, _ code: String) -> String { PluginHarness.run(engine, code) }

    private let thread = "last().messages.map(m => m.text || m.html).join() + '|' + last().busy + '|' + last().problem"

    @Test("streams, then sends the whole conversation with a follow-up", arguments: ["quick-ai-chat.js", "ai-chats.js"])
    func followUp(plugin: String) throws {
        let engine = try load(plugin)
        js(engine, "page({ type: 'send', text: ' one ' }); page({ type: 'send', text: 'ignored while busy' });")
        #expect(js(engine, thread) == "one|true|null")
        js(engine, "model.say('A');")
        #expect(js(engine, "posts[posts.length - 1].html") == "<p>A</p>")
        js(engine, "model.end('AB');")
        #expect(js(engine, thread) == "one,<p>AB</p>|false|null")
        js(engine, "page({ type: 'send', text: 'two' });")
        #expect(js(engine, "calls.join(' / ')") == "u:one / u:one,a:AB,u:two")
    }

    @Test("a failure keeps what arrived, and Try Again replaces it", arguments: ["quick-ai-chat.js", "ai-chats.js"])
    func failure(plugin: String) throws {
        let engine = try load(plugin)
        js(engine, "page({ type: 'send', text: 'one' }); model.say('half');")
        js(engine, "model.fail('No internet');")
        #expect(js(engine, thread) == "one,<p>half</p>|false|No internet")
        js(engine, "page({ type: 'retry' });")
        #expect(js(engine, "calls.join(' / ')") == "u:one / u:one")
        js(engine, "model.end('  ');")
        #expect(js(engine, thread) == "one|false|No reply came back.")
    }

    @Test("stop keeps the partial reply and is not an error", arguments: ["quick-ai-chat.js", "ai-chats.js"])
    func stop(plugin: String) throws {
        let engine = try load(plugin)
        js(engine, "page({ type: 'send', text: 'one' }); model.say('half'); page({ type: 'stop' });")
        #expect(js(engine, thread) == "one,<p>half</p>|false|null")
    }

    @Test("only web and mail links open", arguments: ["quick-ai-chat.js", "ai-chats.js"])
    func links(plugin: String) throws {
        let engine = try load(plugin)
        js(engine, "['https://a.b', 'file:///etc/passwd', 'macotron://x', undefined].forEach(url => page({ type: 'link', url }));")
        #expect(js(engine, "opened.join()") == "https://a.b")
    }

    @Test("a follow-up goes to the source picked in the chat", arguments: ["quick-ai-chat.js", "ai-chats.js"])
    func pickSource(plugin: String) throws {
        let engine = try load(plugin)
        js(engine, "page({ type: 'send', text: 'one' });")
        // Picked during a reply, a source is for the next message.
        js(engine, "page({ type: 'source', id: 'two' }); page({ type: 'source', id: 'gone' });")
        #expect(js(engine, "model.id + last().source") == (plugin == "ai-chats.js" ? "onetwo" : "oneone"))
        js(engine, "model.end('1');")
        js(engine, "page({ type: 'send', text: 'two' });")
        #expect(js(engine, "model.id + last().source + calls.length") == "twotwo2")
        // The pick is still there after a restart.
        let restarted = try load(plugin, store: js(engine, "JSON.stringify(store)"))
        #expect(js(restarted, "last().source") == "two")
    }

    @Test("each saved chat keeps its source, and a new one starts with the last pick")
    func chatsKeepTheirSource() throws {
        let engine = try load("ai-chats.js")
        js(engine, "page({ type: 'send', text: 'private' }); model.end('ok'); var first = last().activeId;")
        js(engine, "page({ type: 'open', id: null }); page({ type: 'source', id: 'two' }); page({ type: 'send', text: 'b' });")
        #expect(js(engine, "model.id + last().source") == "twotwo")
        js(engine, "page({ type: 'open', id: first });")
        #expect(js(engine, "last().source") == "one")
        js(engine, "page({ type: 'open', id: null });")
        #expect(js(engine, "last().source") == "two")
    }

    @Test("quick chat forgets everything when its panel closes, and saves nothing")
    func quickForgets() throws {
        let engine = try load("quick-ai-chat.js")
        js(engine, "page({ type: 'send', text: 'one' }); close();")
        js(engine, "openPanel();")
        #expect(js(engine, "model.cancelled + '|' + JSON.stringify(store)") == "true|{}")
        #expect(js(engine, thread) == "|false|null")
    }

    @Test("chats are saved with their question at once, and named after the first reply")
    func chatsSaveAndName() throws {
        let engine = try load("ai-chats.js")
        let saved = "JSON.parse(store['macotron.ai-chat.v1']).chats.map(c => c.title + ':' + c.messages.length).join()"
        js(engine, "page({ type: 'send', text: 'how do I boil an egg' });")
        #expect(js(engine, saved) == "how do I boil an egg:1")
        // The reply arrives with the panel closed.
        js(engine, "close(); model.end('Seven minutes.');")
        js(engine, #"titles[0].ok('**"Boiling an Egg."**\nhope that helps');"#)
        #expect(js(engine, saved) == "Boiling an Egg:2")
        js(engine, "openPanel();")
        #expect(js(engine, thread) == "how do I boil an egg,<p>Seven minutes.</p>|false|null")
        // A name the user typed stays, and a failed title changes nothing.
        js(engine, "page({ type: 'open', id: null }); page({ type: 'send', text: 'two' });")
        js(engine, "page({ type: 'rename', id: last().activeId, title: 'Mine' }); model.end('ok');")
        js(engine, "titles[1].ok('Theirs');")
        #expect(js(engine, "last().chats.find(c => c.id === last().activeId).title + titles.length") == "Mine2")
    }

    @Test("Settings… closes the panel first, and the reply goes on")
    func settingsClosesPanel() throws {
        let engine = try load("ai-chats.js")
        js(engine, "page({ type: 'send', text: 'one' }); page({ type: 'settings' });")
        #expect(js(engine, "opened.join()") == "closed,settings")
        js(engine, "model.end('1'); openPanel();")
        #expect(js(engine, thread) == "one,<p>1</p>|false|null")
    }

    @Test("the command closes the panel when it is open")
    func commandToggles() throws {
        let engine = try load("ai-chats.js")
        js(engine, "openPanel();")
        #expect(js(engine, "opened.join() + '|' + open") == "closed|null")
        js(engine, "openPanel();")
        #expect(js(engine, "open") == "ai-chats")
    }

    @Test("a reply lands in its own chat, and not in a deleted one")
    func chatsKeepRepliesApart() throws {
        let engine = try load("ai-chats.js")
        js(engine, """
            page({ type: 'send', text: 'one' }); var first = last().activeId, endFirst = model.end;
            page({ type: 'open', id: null }); page({ type: 'send', text: 'two' }); var second = last().activeId;
            """)
        js(engine, "endFirst('1');")
        #expect(js(engine, thread) == "two|true|null")
        js(engine, "page({ type: 'delete', id: second });")
        js(engine, "page({ type: 'open', id: first });")
        #expect(js(engine, thread + " + '|' + model.cancelled + '|' + last().chats.length") == "one,<p>1</p>|false|null|true|1")
    }

    @Test("a reply cut off by an error still offers a retry after a restart")
    func chatsRememberCutReplies() throws {
        let engine = try load("ai-chats.js")
        js(engine, "page({ type: 'send', text: 'one' }); model.say('half'); model.fail('Engine reset');")
        let restarted = try load("ai-chats.js", store: js(engine, "JSON.stringify(store)"))
        #expect(js(restarted, thread) == "one,<p>half</p>|false|This reply was cut off.")
    }

    @Test("the old plugin's chats carry over, and an unanswered one offers a retry")
    func chatsReadOldStore() throws {
        let old = #"{"version":1,"activeId":"b","chats":[{"id":"a","title":"Untitled","updatedAt":2,"messages":[]},{"id":"b","title":"Hi","updatedAt":1,"messages":[{"role":"user","content":"Hi"}]}]}"#
        let engine = try load("ai-chats.js", store: "{ 'macotron.ai-chat.v1': '\(old)' }")
        #expect(js(engine, thread + " + '|' + last().chats.length") == "Hi|false|This message has no reply.|1")
        _ = try load("ai-chats.js", store: "{ 'macotron.ai-chat.v1': 'not json' }")
    }
}
