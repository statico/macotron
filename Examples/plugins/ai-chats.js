// @macotron needs 1.10.0
// APIs: ai.options, ai.fromOptions, markdown.html, panel, localStorage, settings.open, url.open
const opts = macotron.plugin({
    title: "AI Chat",
    description: "Chat with an AI model and keep your chats.",
    help: "Turn on each source you want to use. Then pick one above the message box.",
    options: macotron.ai.options(),
});

const sources = macotron.ai.fromOptions(opts);
const PANEL = "ai-chats";
// The AI Chat Window plugin this one replaced used the same key, so its chats carry over.
const STORE = "macotron.ai-chat.v1";
// ponytail: one JSON value, written whole on each save. Use a file per chat if
// people need more than this.
const MAX_CHATS = 200;

const state = load();
// Replies on their way, by chat id: { text, stream, stopped }.
const runs = new Map();
const problems = new Map();

function load() {
    let saved = null;
    try {
        saved = JSON.parse(localStorage.getItem(STORE) || "null");
    } catch (err) {
        console.error("AI Chat: the saved chats cannot be read, and the next save replaces them.", err);
    }
    const list = saved && Array.isArray(saved.chats) ? saved.chats : [];
    const chats = list.filter((c) => c && c.id && Array.isArray(c.messages) && c.messages.length);
    const activeId = saved && chats.some((c) => c.id === saved.activeId) ? saved.activeId : null;
    return { version: 1, activeId, source: saved && saved.source, chats };
}

function save() {
    state.chats.sort((a, b) => b.updatedAt - a.updatedAt);
    state.chats.length = Math.min(state.chats.length, MAX_CHATS);
    localStorage.setItem(STORE, JSON.stringify(state));
}

const find = (id) => state.chats.find((c) => c.id === id);

// Each chat keeps its own source, so a private chat does not move to a hosted
// service when you pick one in another chat. New chats use the last one picked.
function sourceOf(chat) {
    const on = (id) => sources.find((s) => s.id === id);
    return (chat && on(chat.source)) || on(state.source) || sources[0];
}

// Finished messages do not change, so each is rendered once.
const rendered = new WeakMap();
function view(message) {
    if (message.role === "user") return { role: "user", text: message.content };
    if (!rendered.has(message)) rendered.set(message, macotron.markdown.html(message.content));
    return { role: "assistant", html: rendered.get(message) };
}

// `jump` scrolls to the end even if the reader has scrolled up.
function show(jump) {
    const chat = find(state.activeId);
    const run = chat && runs.get(chat.id);
    let problem = chat && problems.get(chat.id);
    // Macotron quit or reloaded since, so the error itself is gone.
    if (chat && !run && !problem) {
        const end = chat.messages[chat.messages.length - 1];
        if (end.role === "user") problem = "This message has no reply.";
        else if (end.cut) problem = "This reply was cut off.";
    }
    macotron.panel.postMessage(PANEL, {
        type: "show",
        jump: !!jump,
        source: sourceOf(chat).id,
        sources: sources.map((s) => ({ id: s.id, label: s.label })),
        activeId: chat ? chat.id : null,
        chats: state.chats.map((c) => ({ id: c.id, title: c.title, busy: runs.has(c.id) })),
        messages: chat ? chat.messages.map(view) : [],
        busy: !!run,
        partial: run && run.text ? macotron.markdown.html(run.text) : "",
        problem: problem || null,
    });
}

async function reply(chat) {
    const job = { text: "", stream: null, stopped: false };
    let painting = false;
    runs.set(chat.id, job);
    problems.delete(chat.id);
    show(true);
    try {
        job.stream = sourceOf(chat).stream(chat.messages, {
            onChunk: (chunk) => {
                job.text += chunk;
                if (painting) return;
                painting = true;
                // Every paint renders the whole reply again, so long ones paint less often.
                setTimeout(() => {
                    painting = false;
                    if (runs.get(chat.id) !== job || state.activeId !== chat.id) return;
                    macotron.panel.postMessage(PANEL, { type: "reply", html: macotron.markdown.html(job.text) });
                }, 80 + job.text.length / 50);
            },
        });
        job.text = (await job.stream) || job.text;
        if (!job.text.trim()) throw new Error("No reply came back.");
    } catch (err) {
        if (!job.stopped) problems.set(chat.id, String((err && err.message) || err));
        else if (!job.text.trim()) problems.set(chat.id, "Stopped.");
    }
    runs.delete(chat.id);
    // Deleted while the reply was on its way.
    if (!find(chat.id)) return;
    if (job.text.trim()) {
        const message = { role: "assistant", content: job.text.trim() };
        if (problems.has(chat.id)) message.cut = true;
        chat.messages.push(message);
        chat.updatedAt = Date.now();
        save();
    }
    show();
    if (!chat.titled && !problems.has(chat.id) && !job.stopped) nameChat(chat);
}

// The first words stand in as the title until the model gives a better one.
async function nameChat(chat) {
    chat.titled = true;
    const start = chat.messages.slice(0, 2).map((m) => m.content.slice(0, 600)).join("\n\n");
    let title = "";
    try {
        title = await sourceOf(chat).chat("Give this conversation a title of two to six words. Reply with the title only.\n\n<conversation>\n" + start + "\n</conversation>");
    } catch (err) {
        // The first words will do. The chat itself worked.
        console.warn("AI Chat: no title:", err);
    }
    title = (title.trim().split("\n")[0] || "").replace(/^(title:|[#*"'“\s])+|["'”*.\s]+$/gi, "").slice(0, 60);
    if (title && !chat.renamed) chat.title = title;
    save();
    show();
}

function send(text) {
    let chat = find(state.activeId);
    if (chat && runs.has(chat.id)) return;
    if (!chat) {
        chat = {
            id: Date.now() + "-" + Math.random().toString(16).slice(2),
            title: text.replace(/\s+/g, " ").slice(0, 40),
            messages: [],
        };
        state.chats.push(chat);
        state.activeId = chat.id;
    }
    chat.source = sourceOf(chat).id;
    chat.messages.push({ role: "user", content: text });
    chat.updatedAt = Date.now();
    save();
    reply(chat);
}

function stop(id) {
    const run = runs.get(id);
    if (!run || !run.stream) return;
    run.stopped = true;
    run.stream.cancel();
}

const actions = {
    send: (data) => {
        const text = String(data.text || "").trim();
        if (text) send(text);
    },
    stop: () => stop(state.activeId),
    retry: () => {
        const chat = find(state.activeId);
        if (!chat || runs.has(chat.id)) return;
        if (chat.messages[chat.messages.length - 1].role === "assistant") chat.messages.pop();
        reply(chat);
    },
    source: (data) => {
        if (!sources.some((s) => s.id === data.id)) return;
        const chat = find(state.activeId);
        if (chat) chat.source = data.id;
        state.source = data.id;
        save();
        show();
    },
    // No id is a new chat. It joins the list with its first message.
    open: (data) => {
        state.activeId = find(data.id) ? data.id : null;
        save();
        show(true);
    },
    rename: (data) => {
        const chat = find(data.id);
        const title = String(data.title || "").trim().slice(0, 100);
        if (chat && title) {
            chat.title = title;
            chat.renamed = true;
            save();
        }
        show();
    },
    delete: (data) => {
        stop(data.id);
        problems.delete(data.id);
        state.chats = state.chats.filter((c) => c.id !== data.id);
        if (state.activeId === data.id) state.activeId = null;
        save();
        show(!state.activeId);
    },
    // The panel would cover the Settings window.
    settings: () => {
        macotron.panel.close(PANEL);
        macotron.settings.open();
    },
    link: (data) => {
        if (/^(https?|mailto):/i.test(data.url)) macotron.url.open(data.url);
    },
};

let isOpen = false;
macotron.on("panel:closed", (event) => {
    if (event && event.id === PANEL) isOpen = false;
});

macotron.command("AI Chat", "Start or continue a chat with an AI model", () => {
    // The panel floats above other windows, so an open one is always in view.
    if (isOpen) return macotron.panel.close(PANEL);
    isOpen = true;
    macotron.panel.open({ id: PANEL, title: "AI Chat", width: 860, height: 620, html: PAGE });
    // Replies go on while the panel is closed, and are there when it opens again.
    macotron.panel.onMessage(PANEL, (data) => {
        if (data && Object.hasOwn(actions, data.type)) actions[data.type](data);
    });
    show(true);
});

const PAGE = `<style>
body { flex-direction: row; gap: 0; padding: 0; }
#side {
  flex: none;
  display: flex;
  flex-direction: column;
  gap: 8px;
  box-sizing: border-box;
  width: 230px;
  padding: 12px 8px;
  border-right: 1px solid light-dark(rgba(0,0,0,0.1), rgba(255,255,255,0.1));
  background: light-dark(rgba(0,0,0,0.03), rgba(0,0,0,0.18));
}
#new { flex: none; margin: 0 4px; }
#list { display: flex; flex-direction: column; gap: 1px; }
.chat { position: relative; flex: none; }
.chat > button:first-child {
  display: block;
  width: 100%;
  padding: 6px 10px;
  border-radius: 7px;
  background: none;
  text-align: left;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.chat:hover > button:first-child { background: light-dark(rgba(0,0,0,0.05), rgba(255,255,255,0.07)); }
.chat > button[aria-current] , .chat:hover > button[aria-current] { background: light-dark(rgba(0,0,0,0.09), rgba(255,255,255,0.13)); }
.chat.busy > button:first-child { font-style: italic; }
.chat .delete { position: absolute; top: 4px; right: 4px; padding: 0 7px; border-radius: 5px; line-height: 22px; background: light-dark(#e3e3e6, #3a3a3d); opacity: 0; }
.chat:hover .delete, .chat .delete:focus-visible, .chat .delete.sure { opacity: 1; }
.chat .delete.sure { background: light-dark(#d70015, #c9302c); color: #fff; }
.chat input { padding: 5px 9px; }
#main { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 8px; padding: 0 0 10px; }
#log { font-size: 14px; line-height: 1.55; }
#thread { display: flex; flex-direction: column; gap: 16px; box-sizing: border-box; max-width: 760px; min-height: 100%; margin: 0 auto; padding: 20px 24px 12px; }
#thread > * { overflow-wrap: anywhere; }
.user {
  align-self: flex-end;
  max-width: 82%;
  padding: 8px 14px;
  border-radius: 18px;
  background: var(--macotron-accent);
  color: #fff;
  white-space: pre-wrap;
}
.doc > * { margin: 0 0 10px; }
.doc > :last-child { margin-bottom: 0; }
.doc h1, .doc h2, .doc h3 { margin-top: 16px; }
.doc > :first-child { margin-top: 0; }
.doc ul, .doc ol { padding-left: 22px; }
.doc li { margin: 3px 0; }
.doc li > pre { margin: 6px 0; }
.doc code { font-size: 12px; padding: 1px 4px; border-radius: 4px; background: light-dark(rgba(0,0,0,0.07), rgba(255,255,255,0.12)); }
.doc pre { padding: 10px 12px; border-radius: 10px; background: light-dark(rgba(0,0,0,0.05), rgba(255,255,255,0.08)); white-space: pre; overflow-x: auto; }
.doc pre code { padding: 0; background: none; }
.doc blockquote { padding-left: 12px; border-left: 3px solid light-dark(rgba(0,0,0,0.15), rgba(255,255,255,0.2)); }
.doc table { display: block; overflow-x: auto; border-collapse: collapse; }
.doc th, .doc td { padding: 5px 10px; border: 1px solid light-dark(rgba(0,0,0,0.12), rgba(255,255,255,0.16)); text-align: left; overflow-wrap: normal; }
.doc hr { width: 100%; border: 0; border-top: 1px solid light-dark(rgba(0,0,0,0.12), rgba(255,255,255,0.16)); }
.wait { width: 8px; height: 8px; margin: 6px 2px; border-radius: 50%; background: currentColor; opacity: 0.5; animation: wait 1s ease-in-out infinite alternate; }
@keyframes wait { to { opacity: 0.15; } }
@media (prefers-reduced-motion: reduce) { .wait { animation: none; } }
.problem { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; padding: 10px 12px; border-radius: 12px; background: light-dark(rgba(0,0,0,0.05), rgba(255,255,255,0.08)); }
.problem span { flex: 1 1 260px; white-space: pre-wrap; }
.problem button { padding: 4px 10px; }
#dock { display: flex; flex-direction: column; gap: 4px; width: calc(100% - 32px); max-width: 728px; margin: 0 auto; }
#composer {
  display: flex;
  align-items: flex-end;
  gap: 8px;
  padding: 7px 7px 7px 16px;
  border: 1px solid light-dark(rgba(0,0,0,0.12), rgba(255,255,255,0.14));
  border-radius: 20px;
  background: light-dark(#ffffff, #2c2c2e);
}
#composer:focus-within { border-color: light-dark(rgba(0,0,0,0.28), rgba(255,255,255,0.34)); }
#input { flex: 1; min-width: 0; max-height: 160px; padding: 4px 0; border: 0; background: none; box-shadow: none; resize: none; font-size: 14px; line-height: 20px; }
#send { flex: none; width: 28px; height: 28px; padding: 0; border-radius: 14px; background: var(--macotron-accent); color: #fff; font-size: 16px; line-height: 28px; }
#send:disabled { opacity: 0.35; cursor: default; }
#source { align-self: flex-start; field-sizing: content; width: auto; max-width: 100%; box-shadow: none; margin-left: 9px; padding: 2px 20px 2px 8px; border: 0; border-radius: 6px; appearance: none; background: no-repeat right 7px center / 7px url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 12' fill='none' stroke='%238e8e93' stroke-width='1.5' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='M1.5 4.5 4 2l2.5 2.5M1.5 7.5 4 10l2.5-2.5'/%3E%3C/svg%3E"); font-size: 11px; text-overflow: ellipsis; }
#source:hover { background-color: light-dark(rgba(0,0,0,0.05), rgba(255,255,255,0.08)); }
button:focus-visible, #source:focus-visible { outline: 2px solid var(--macotron-accent); outline-offset: 2px; }
</style>
<nav id="side" aria-label="Chats">
  <button id="new" title="New chat (⌘N)">New Chat</button>
  <div id="list" class="grow scroll"></div>
</nav>
<main id="main">
  <div id="log" class="grow scroll" role="log" aria-label="Conversation"><div id="thread"></div></div>
  <div id="dock">
    <select id="source" class="muted" aria-label="Answers come from" title="Where answers come from"></select>
    <div id="composer">
      <textarea id="input" autofocus rows="1" placeholder="Message" aria-label="Message"></textarea>
      <button id="send"></button>
    </div>
  </div>
</main>
<script>
const $ = (id) => document.getElementById(id);
const post = (message) => window.webkit.messageHandlers.macotron.postMessage(message);
const log = $("log"), input = $("input"), send = $("send");
// What you have typed and not sent, by chat.
const drafts = {};
let busy = false;
let live = null;
let source = null;
let activeId = null;
let chats = [];
let renaming = null;

function el(className, text) {
  const node = document.createElement("div");
  node.className = className;
  if (text) node.textContent = text;
  return node;
}
function grow() {
  input.style.height = "auto";
  input.style.height = input.scrollHeight + "px";
  send.textContent = busy ? "■" : "↑";
  send.title = busy ? "Stop" : "Send";
  send.setAttribute("aria-label", send.title);
  send.disabled = !busy && !input.value.trim();
}
// Follow the reply down, unless the reader has scrolled up to read.
function keepingPlace(jump, change) {
  const atEnd = jump || log.scrollHeight - log.scrollTop - log.clientHeight < 40;
  change();
  if (atEnd) log.scrollTop = log.scrollHeight;
}
function problemBox(text) {
  const box = el("problem");
  box.setAttribute("role", "alert");
  const words = document.createElement("span");
  words.textContent = text;
  box.append(words);
  for (const [label, type] of [["Try Again", "retry"], ["Open Settings", "settings"]]) {
    const button = document.createElement("button");
    button.textContent = label;
    button.onclick = () => { post({ type }); input.focus(); };
    box.append(button);
  }
  return box;
}
function chatRow(chat) {
  const row = el("chat" + (chat.busy ? " busy" : ""));
  if (renaming === chat.id) {
    const field = document.createElement("input");
    field.value = chat.title;
    field.setAttribute("aria-label", "Chat title");
    const finish = (title) => {
      if (renaming !== chat.id) return;
      renaming = null;
      paintList();
      post({ type: "rename", id: chat.id, title });
      input.focus();
    };
    // A click on another chat ends the rename. Let it land before the list repaints.
    field.onblur = () => setTimeout(() => { if (field.isConnected) finish(field.value); }, 200);
    field.onkeydown = (e) => {
      if (e.isComposing || e.keyCode === 229) return;
      // Focus moves to the message box, which must not get this Return.
      if (e.key === "Enter") { e.preventDefault(); finish(field.value); }
      if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); finish(""); }
    };
    row.append(field);
    return row;
  }
  const title = document.createElement("button");
  title.textContent = chat.title;
  title.title = chat.title + " (double-click to rename)";
  if (chat.id === activeId) title.setAttribute("aria-current", "true");
  title.onclick = () => { if (chat.id !== activeId) post({ type: "open", id: chat.id }); input.focus(); };
  row.ondblclick = () => { renaming = chat.id; paintList(); };
  const remove = document.createElement("button");
  remove.className = "delete";
  remove.textContent = "✕";
  remove.setAttribute("aria-label", "Delete " + chat.title);
  // There is no undo, so the first click only asks, and a double-click is one click.
  // Timed, because e.detail keeps counting up until the mouse moves or rests.
  let asked = 0;
  remove.onclick = (e) => {
    if (remove.classList.contains("sure")) {
      if (e.timeStamp - asked < 300) return;
      post({ type: "delete", id: chat.id });
      return input.focus();
    }
    asked = e.timeStamp;
    remove.classList.add("sure");
    remove.textContent = "Delete";
  };
  remove.ondblclick = (e) => e.stopPropagation();
  row.onmouseleave = () => { remove.classList.remove("sure"); remove.textContent = "✕"; };
  row.append(title, remove);
  return row;
}
function paintList() {
  $("list").replaceChildren(...chats.map(chatRow));
  const field = $("list").querySelector("input");
  if (field) { field.focus(); field.select(); }
}
window.__macotronReceive = (data) => {
  if (!data) return;
  if (data.type === "reply" && live) keepingPlace(false, () => { live.className = "doc"; live.innerHTML = data.html; });
  if (data.type !== "show") return;
  busy = data.busy;
  log.setAttribute("aria-busy", busy);
  if (data.activeId !== activeId) {
    drafts[activeId] = input.value;
    activeId = data.activeId;
    input.value = drafts[activeId] || "";
  }
  source = data.source;
  // Once: the list cannot change while the page is open, but its menu may be.
  if (!$("source").length) {
    $("source").append(...data.sources.map((s) => new Option(s.label, s.id)), document.createElement("hr"), new Option("Settings…", ""));
  }
  if ($("source").value !== source) $("source").value = source;
  // A reply that ends elsewhere must not wipe a title being typed.
  const list = JSON.stringify([data.chats, activeId]);
  if (list !== paintList.last) {
    paintList.last = list;
    chats = data.chats;
    if (!renaming) paintList();
  }
  // News about another chat must not wipe text selected in this one.
  const thread = JSON.stringify([activeId, data.messages, busy, data.partial, data.problem]);
  keepingPlace(data.jump, () => {
    if (thread === $("thread").last) return;
    $("thread").last = thread;
    const nodes = data.messages.map((m) => {
      if (m.role === "user") return el("user", m.text);
      const node = el("doc");
      node.innerHTML = m.html;
      return node;
    });
    live = null;
    if (busy) {
      live = el(data.partial ? "doc" : "wait");
      live.innerHTML = data.partial;
      nodes.push(live);
    }
    if (data.problem) nodes.push(problemBox(data.problem));
    $("thread").replaceChildren(...nodes);
  });
  grow();
};
function submit() {
  const text = input.value.trim();
  if (busy || !text) return;
  input.value = "";
  post({ type: "send", text });
}
send.onclick = () => { if (busy) post({ type: "stop" }); else submit(); input.focus(); };
input.oninput = () => keepingPlace(false, grow);
input.onkeydown = (e) => {
  // 229: Return is choosing a word in an input method.
  if (e.key !== "Enter" || e.shiftKey || e.isComposing || e.keyCode === 229) return;
  e.preventDefault();
  submit();
};
const newChat = () => { post({ type: "open", id: null }); input.focus(); };
$("new").onclick = newChat;
document.onkeydown = (e) => {
  if (e.metaKey && e.key === "n") { e.preventDefault(); newChat(); }
  if (e.key === "Escape" && busy && !e.isComposing && e.keyCode !== 229) { e.preventDefault(); post({ type: "stop" }); }
};
$("source").onchange = (e) => {
  post(e.target.value ? { type: "source", id: e.target.value } : { type: "settings" });
  // "Settings…" is not a source, so go back to the one in use.
  if (!e.target.value) e.target.value = source;
  input.focus();
};
// A followed link would replace this page.
log.onclick = (e) => {
  const link = e.target.closest("a");
  if (!link) return;
  e.preventDefault();
  post({ type: "link", url: link.href });
};
grow();
</script>`;
