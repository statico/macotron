// @macotron needs 1.10.0
// APIs: ai.options, ai.fromOptions, markdown.html, panel, localStorage, settings.open, url.open
const opts = macotron.plugin({
    title: "Quick AI Chat",
    description: "Ask a question in a small panel. Chats are not saved.",
    help: "Turn on each source you want to use. Then pick one above the message box.",
    options: macotron.ai.options(),
});

const sources = macotron.ai.fromOptions(opts);
const PANEL = "quick-ai-chat";
// The source you picked last. Nothing else is saved.
const STORE = "macotron.quick-ai-chat.source";
let ai = sources.find((s) => s.id === localStorage.getItem(STORE)) || sources[0];
const SYSTEM = "You answer quick questions in a small panel. Be brief and direct. Use Markdown when it helps.";

let messages = [];
// The reply on its way: { text, stream, stopped }.
let run = null;
let problem = null;

// Finished messages do not change, so each is rendered once.
const rendered = new WeakMap();
function view(message) {
    if (message.role === "user") return { role: "user", text: message.content };
    if (!rendered.has(message)) rendered.set(message, macotron.markdown.html(message.content));
    return { role: "assistant", html: rendered.get(message) };
}

// `jump` scrolls to the end even if the reader has scrolled up.
function show(jump) {
    macotron.panel.postMessage(PANEL, {
        type: "show", jump: !!jump, messages: messages.map(view), busy: !!run, problem,
        source: ai.id, sources: sources.map((s) => ({ id: s.id, label: s.label })),
    });
}

async function reply() {
    const job = { text: "", stream: null, stopped: false };
    let painting = false;
    run = job;
    problem = null;
    show(true);
    try {
        job.stream = ai.stream(messages, {
            system: SYSTEM,
            onChunk: (chunk) => {
                job.text += chunk;
                if (painting) return;
                painting = true;
                // Every paint renders the whole reply again, so long ones paint less often.
                setTimeout(() => {
                    painting = false;
                    if (run === job) macotron.panel.postMessage(PANEL, { type: "reply", html: macotron.markdown.html(job.text) });
                }, 80 + job.text.length / 50);
            },
        });
        job.text = (await job.stream) || job.text;
        if (!job.text.trim()) throw new Error("No reply came back.");
    } catch (err) {
        // The panel closed, and took this conversation with it.
        if (run !== job) return;
        if (!job.stopped) problem = String((err && err.message) || err);
        else if (!job.text.trim()) problem = "Stopped.";
    }
    if (run !== job) return;
    run = null;
    if (job.text.trim()) messages.push({ role: "assistant", content: job.text.trim() });
    show();
}

function stop() {
    if (!run || !run.stream) return;
    run.stopped = true;
    run.stream.cancel();
}

macotron.on("panel:closed", (event) => {
    if (!event || event.id !== PANEL) return;
    const job = run;
    run = null;
    messages = [];
    problem = null;
    if (job && job.stream) job.stream.cancel();
});

macotron.command("Quick AI Chat", "Ask an AI model a question", () => {
    if (macotron.panel.focus(PANEL)) return;
    macotron.panel.open({
        id: PANEL,
        title: "Quick AI Chat",
        width: 620,
        height: 440,
        glass: "translucent",
        html: PAGE,
    });
    macotron.panel.onMessage(PANEL, (data) => {
        if (!data) return;
        if (data.type === "stop") stop();
        if (data.type === "settings") macotron.settings.open();
        if (data.type === "link" && /^(https?|mailto):/i.test(data.url)) macotron.url.open(data.url);
        // A reply on its way still comes from the source it started with.
        const picked = data.type === "source" && sources.find((s) => s.id === data.id);
        if (picked) {
            ai = picked;
            localStorage.setItem(STORE, ai.id);
        }
        if (run) return;
        const text = String(data.text || "").trim();
        if (data.type === "send" && text) {
            messages.push({ role: "user", content: text });
            reply();
        }
        if (data.type === "retry" && messages.length) {
            if (messages[messages.length - 1].role === "assistant") messages.pop();
            reply();
        }
    });
    show(true);
});

const PAGE = `<style>
body { gap: 4px; padding: 12px 16px; }
/* Before the first question the input has the panel to itself. */
body.empty { justify-content: center; }
body.empty #log { display: none; }
body.empty #input { font-size: 17px; }
#log { display: flex; flex-direction: column; gap: 14px; padding: 4px 0 8px; font-size: 14px; line-height: 1.5; }
#log > * { overflow-wrap: anywhere; }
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
#composer {
  display: flex;
  align-items: flex-end;
  gap: 8px;
  padding: 7px 7px 7px 16px;
  border: 1px solid light-dark(rgba(0,0,0,0.12), rgba(255,255,255,0.14));
  border-radius: 20px;
  background: light-dark(rgba(255,255,255,0.7), rgba(44,44,46,0.6));
}
#composer:focus-within { border-color: light-dark(rgba(0,0,0,0.28), rgba(255,255,255,0.34)); }
#input { flex: 1; min-width: 0; max-height: 160px; padding: 4px 0; border: 0; background: none; box-shadow: none; resize: none; font-size: 14px; line-height: 20px; }
#send { flex: none; width: 28px; height: 28px; padding: 0; border-radius: 14px; background: var(--macotron-accent); color: #fff; font-size: 16px; line-height: 28px; }
#send:disabled { opacity: 0.35; cursor: default; }
#source { align-self: flex-start; field-sizing: content; width: auto; max-width: 100%; box-shadow: none; margin-left: 9px; padding: 2px 20px 2px 8px; border: 0; border-radius: 6px; appearance: none; background: no-repeat right 7px center / 7px url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 12' fill='none' stroke='%238e8e93' stroke-width='1.5' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='M1.5 4.5 4 2l2.5 2.5M1.5 7.5 4 10l2.5-2.5'/%3E%3C/svg%3E"); font-size: 11px; text-overflow: ellipsis; }
#source:hover { background-color: light-dark(rgba(0,0,0,0.05), rgba(255,255,255,0.08)); }
button:focus-visible, #source:focus-visible { outline: 2px solid var(--macotron-accent); outline-offset: 2px; }
</style>
<div id="log" class="grow scroll" role="log" aria-label="Conversation"></div>
<select id="source" class="muted" aria-label="Answers come from" title="Where answers come from"></select>
<div id="composer">
  <textarea id="input" autofocus rows="1" placeholder="Message" aria-label="Message"></textarea>
  <button id="send"></button>
</div>
<script>
const $ = (id) => document.getElementById(id);
const post = (message) => window.webkit.messageHandlers.macotron.postMessage(message);
const log = $("log"), input = $("input"), send = $("send");
let busy = false;
let live = null;
let source = null;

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
window.__macotronReceive = (data) => {
  if (!data) return;
  if (data.type === "reply" && live) keepingPlace(false, () => { live.className = "doc"; live.innerHTML = data.html; });
  if (data.type !== "show") return;
  busy = data.busy;
  log.setAttribute("aria-busy", busy);
  source = data.source;
  // Once: the list cannot change while the page is open, but its menu may be.
  if (!$("source").length) {
    $("source").append(...data.sources.map((s) => new Option(s.label, s.id)), document.createElement("hr"), new Option("Set Up Sources…", ""));
  }
  if ($("source").value !== source) $("source").value = source;
  document.body.classList.toggle("empty", !data.messages.length);
  keepingPlace(data.jump, () => {
    const nodes = data.messages.map((m) => {
      if (m.role === "user") return el("user", m.text);
      const node = el("doc");
      node.innerHTML = m.html;
      return node;
    });
    live = null;
    if (busy) {
      live = el("wait");
      nodes.push(live);
    }
    if (data.problem) nodes.push(problemBox(data.problem));
    log.replaceChildren(...nodes);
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
document.onkeydown = (e) => {
  if (e.key !== "Escape" || e.isComposing || e.keyCode === 229) return;
  e.preventDefault();
  // A held Escape that stopped a reply must not go on to close the panel.
  if (busy) post({ type: "stop" }); else if (!e.repeat) window.macotronClose();
};
$("source").onchange = (e) => {
  post(e.target.value ? { type: "source", id: e.target.value } : { type: "settings" });
  // "Set Up Sources…" is not a source, so go back to the one in use.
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
