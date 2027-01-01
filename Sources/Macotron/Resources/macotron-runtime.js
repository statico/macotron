// macotron-runtime.js
// Loaded into JSContext before any user snippets.
// The native macotron object already exists with host APIs.
// This file adds convenience helpers on top.

// --- Config ---

macotron.config = function(options) {
    $$__config(options);
};

// --- Plugin metadata ---

macotron.plugin = function(metadata) {
    // Settings show in the order the plugin declares them, which the native
    // side loses when it turns the options object into a dictionary.
    if (metadata && metadata.options && typeof metadata.options === "object")
        metadata = Object.assign({}, metadata, { optionOrder: Object.keys(metadata.options) });
    return $$__module(metadata);
};
macotron.module = macotron.plugin;

// --- Permissions (also accepted as plugin({ permissions })) ---

macotron.requirePermissions = function(list) {
    $$__requirePermissions(list);
};

// --- Convenience helpers ---

macotron.on = function(event, callback) {
    $$__on(event, callback);
};

macotron.off = function(event, callback) {
    $$__off(event, callback);
};

macotron.command = function(name, description, handler, opts) {
    $$__registerCommand(name, description, handler, opts || {});
};

macotron.checks = function(rows) {
    $$__checks(Array.isArray(rows) ? rows : []);
};

macotron.settings = {
    open: function() { $$__openSettings(); },
};

// --- AI model picker ---

// One table behind ai.options() and ai.fromOptions(), so every plugin that lets
// the user pick a model offers the same list. `url` marks an OpenAI-compatible
// server, `local` one the user runs, which needs no key and can be asked which
// model it has.
var $$__aiSources = [
    // Apple's other model, on Private Cloud Compute, is only for App Store apps.
    { id: "local", name: "Apple Intelligence (on-device)", short: "Apple Intelligence", model: "On-device" },
    { id: "claudeCode", name: "Claude Code (claude -p)", short: "Claude Code", tool: "claude" },
    { id: "codex", name: "Codex (codex exec)", short: "Codex", tool: "codex" },
    { id: "anthropic", name: "Anthropic", model: "claude-opus-5-6" },
    { id: "openai", name: "OpenAI", model: "gpt-6.2-sol", url: "https://api.openai.com/v1" },
    { id: "gemini", name: "Google Gemini", model: "gemini-3.8-flash" },
    { id: "openrouter", name: "OpenRouter", model: "openrouter/auto", url: "https://openrouter.ai/api/v1" },
    { id: "groq", name: "Groq", model: "openai/gpt-oss-120b", url: "https://api.groq.com/openai/v1" },
    { id: "xai", name: "xAI", model: "grok-4.7", url: "https://api.x.ai/v1" },
    { id: "mistral", name: "Mistral", model: "mistral-large", url: "https://api.mistral.ai/v1" },
    { id: "deepseek", name: "DeepSeek", model: "deepseek-flash", url: "https://api.deepseek.com/v1" },
    { id: "cerebras", name: "Cerebras", model: "gpt-oss-120b", url: "https://api.cerebras.ai/v1" },
    { id: "together", name: "Together AI", model: "moonshotai/Kimi-K3", url: "https://api.together.xyz/v1" },
    { id: "fireworks", name: "Fireworks", model: "accounts/fireworks/models/kimi-k3", url: "https://api.fireworks.ai/inference/v1" },
    { id: "moonshot", name: "Moonshot (Kimi)", model: "kimi-k3", url: "https://api.moonshot.ai/v1" },
    { id: "zai", name: "Z.ai (GLM)", model: "glm-5.4", url: "https://api.z.ai/api/paas/v4" },
    { id: "ollama", name: "Ollama", url: "http://127.0.0.1:11434/v1", local: true },
    { id: "lmstudio", name: "LM Studio", url: "http://127.0.0.1:1234/v1", local: true },
    { id: "custom", name: "Other OpenAI-compatible server", short: "Custom server", url: "", local: true },
];

if (macotron.ai) {
    // One checkbox per source, with the fields of each one that is on below it.
    macotron.ai.options = function() {
        var options = {};
        $$__aiSources.forEach(function(s) {
            var name = s.short || s.name;
            var showIf = {};
            showIf[s.id] = true;
            options[s.id] = { type: "boolean", label: s.name, default: s.id === "local" };
            if (s.local) options[s.id + "URL"] = {
                type: "string", label: name + " base URL", placeholder: s.url || "https://example.com/v1", showIf: showIf,
                help: "The address before /chat/completions.",
            };
            if (s.id !== "local" && !s.tool) options[s.id + "Key"] = {
                type: "password", label: name + " API key" + (s.local ? " (optional)" : ""), showIf: showIf,
            };
            if (s.id !== "local") options[s.id + "Model"] = {
                type: "string", label: name + " model", showIf: showIf,
                placeholder: s.model || (s.tool ? "The tool's own default" : "The first one the server lists"),
            };
            if (s.tool) options[s.id + "Web"] = {
                type: "boolean", label: name + " web access", default: true, showIf: showIf,
                help: "Search the web and read pages to answer.",
            };
        });
        return options;
    };

    // A client for each source that is on. Never empty: with none on, it is the
    // on-device model.
    macotron.ai.fromOptions = function(opts) {
        opts = opts || {};
        var on = $$__aiSources.filter(function(s) { return opts[s.id] === true; });
        return (on.length ? on : [$$__aiSources[0]]).map(function(s) {
            var model = String(opts[s.id + "Model"] || "").trim() || s.model;
            var apiKey = opts[s.id + "Key"];
            var client;
            if (s.id === "local") client = macotron.ai.local();
            else if (s.tool) client = macotron.ai.cli({ tool: s.tool, model: model, web: opts[s.id + "Web"] === true });
            else if (s.id === "anthropic") client = macotron.ai.claude({ apiKey: apiKey, model: model });
            else if (s.id === "gemini") client = macotron.ai.gemini({ apiKey: apiKey, model: model });
            // Without this a hosted service answers with its own, vaguer, 401.
            else if (!s.local && !String(apiKey || "").trim()) client = macotron.ai.openai({});
            else client = macotron.ai.openai({
                apiKey: apiKey, model: model, baseURL: String(opts[s.id + "URL"] || "").trim() || s.url,
            });
            client.id = s.id;
            client.label = (s.short || s.name) + (model ? " · " + model : "");
            return client;
        });
    };
}

function $$__format(args) {
    return Array.prototype.slice.call(args).map(function(a) {
        return typeof a === 'object' ? JSON.stringify(a) : String(a);
    }).join(' ');
}

macotron.log = function() { $$__log($$__format(arguments)); };

macotron.sleep = function(ms) {
    return new Promise(function(resolve) { setTimeout(resolve, ms); });
};

// --- console shim ---

// Levels map onto the system log: error and warn are kept by default, plain
// logs are info and need `log show --info`.
var console = {
    log: function()   { $$__log($$__format(arguments)); },
    info: function()  { $$__log($$__format(arguments)); },
    warn: function()  { $$__log($$__format(arguments), 'warn'); },
    error: function() { $$__log($$__format(arguments), 'error'); },
    debug: function() { $$__log($$__format(arguments)); },
};
