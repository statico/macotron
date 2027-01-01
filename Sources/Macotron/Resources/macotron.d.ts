// Type definitions for Macotron JS API
// These are provided to AI models for code generation

interface MenuBarMenuItem {
    title: string;
    icon?: string;
    onClick?: () => void;
    menu?: MenuBarMenuItem[];
    /**
     * Show a web page as the row itself instead of a title. The page keeps
     * running while the menu is open, but menu tracking eats mouse events
     * before the page sees them, so keep buttons in ordinary rows.
     * Reloaded only when this markup changes.
     */
    html?: string;
    /** Grey the title but keep the row clickable, e.g. for past events. */
    dimmed?: boolean;
    /** Size of the `html` row in points. Defaults to 260 x 160. */
    width?: number;
    height?: number;
    /**
     * Draw these as buttons across one row. Unlike an ordinary row, clicking
     * one runs its `onClick` and leaves the menu open, so a menu can be paged
     * or stepped without closing.
     */
    buttons?: MenuBarMenuItem[];
}

interface LauncherItem {
    id: string;
    title: string;
    subtitle?: string;
    /** Bundle ID, e.g. `com.apple.Notes`. */
    app?: string;
    /** File path; the row shows that file's Finder icon. */
    path?: string;
    sfSymbol?: string;
    kind?: string;
    onClick?: () => void;
}

interface HIDFilter {
    vendorID?: number;
    productID?: number;
    usagePage?: number;
    usage?: number;
    serial?: string;
    path?: string;
    /** Hex vid/pid like hidapitester: `"27b8/1ed"`. */
    vidpid?: string;
}

interface HIDDeviceInfo {
    name: string;
    vendor: string;
    vendorID: number;
    productID: number;
    usagePage: number;
    usage: number;
    serial: string;
    path: string;
    maxInput: number;
    maxOutput: number;
    maxFeature: number;
    /**
     * Charge 0-100, when the device publishes one. Most do not, so
     * treat it as absent by default. Bluetooth peripherals report
     * through `network.bluetooth()` instead.
     */
    battery?: number;
}

declare function alert(message?: any): void;
declare function confirm(message?: any): boolean;
declare function prompt(message?: any, defaultValue?: string): string | null;

declare const macotron: {
    version: {
        app: string;
        api: string;
        /** Host API versions keyed by native namespace (`window`, `panel`, …), not user plugins. */
        modules: Record<string, number>;
    };

    /**
     * Subscribe to a host event. The events the host emits are
     * `app:activated`, `app:launched`, `app:terminated`, `audio:changed`,
     * `clipboard:changed`, `display:changed`, `hid:input`, `media:changed`,
     * `menubar:appearance`, `panel:closed`, `player:changed`,
     * `space:changed`, `system:active`,
     * `system:idle`, `system:lock`, `system:sleep`, `system:unlock`,
     * `system:wake`, `udp:message`, `usb:changed`, `wifi:changed`,
     * `window:created` and `window:focused`, plus the dynamic
     * `keyboard:<binding>` and `url:<scheme>:<host>`.
     *
     * A `system:sleep` handler runs while the Mac is already on its way down,
     * so it has to be quick and cannot count on a promise settling first.
     * `system:active` means idle ended, not that the Mac woke.
     *
     * Not a closed set: the name is a string so a plugin can listen for
     * events this host does not yet emit.
     */
    on(event: string, callback: (...args: any[]) => void): void;
    off(event: string, callback: (...args: any[]) => void): void;
    command(
        name: string,
        description: string,
        handler: (args: Record<string, any>) => void | Promise<void>,
        opts?: {
            id?: string;
            arguments?: Array<
                | { name: string; type: "text"; placeholder?: string; required?: boolean; default?: string }
                | { name: string; type: "number"; placeholder?: string; required?: boolean; default?: number }
                | {
                      name: string;
                      type: "dropdown";
                      placeholder?: string;
                      required?: boolean;
                      default?: string;
                      choices: Array<{ title?: string; label?: string; value: string }>;
                  }
            >;
        }
    ): void;
    /** Blocking OK sheet. Same as global `alert`. */
    alert(message?: any): void;
    /** Blocking OK/Cancel sheet. Same as global `confirm`. */
    confirm(message?: any): boolean;
    /** Blocking text sheet. Cancel returns `null`. Same as global `prompt`. */
    prompt(message?: any, defaultValue?: string): string | null;
    log(...args: any[]): void;
    sleep(ms: number): Promise<void>;
    every(msOrDuration: number | string, callback: () => void | Promise<void>): () => void;
    at(
        time: string,
        callbackOrOpts: (() => void | Promise<void>) | { weekdays?: number[] },
        callback?: () => void | Promise<void>
    ): () => void;
    /**
     * Replace this plugin's Checks list in Settings → Plugins.
     * A row with `ok: false` shows an orange warning on the plugin.
     * Pass `[]` to clear. Call again whenever the status changes.
     */
    checks(rows: Array<{ title: string; ok: boolean; message?: string }>): void;
    settings: {
        /** Open Settings → Plugins on this plugin. */
        open(): void;
    };

    window: {
        getAll(): Array<{
            id: number;
            title: string;
            app: string;
            bundleID?: string;
            display?: number;
            /** True while the window is minimized to the Dock. Minimized windows are still listed. */
            minimized: boolean;
            /** The window server's own number. Unlike `id`, it survives a retitle, a raise, and another window closing. Host API 1.5 and newer. */
            number?: number;
            /** The Accessibility subrole: "AXStandardWindow" for an ordinary window, or "AXDialog", "AXFloatingWindow", "AXSystemDialog", and so on. Empty when the app does not say. Host API 1.7 and newer. */
            subrole: string;
            /** The window server layer: 0 for a normal window, 3 for a floating one (picture-in-picture, utility panels). Absent when unknown. Host API 1.7 and newer. */
            level?: number;
            /** Screen points, origin at the top-left of the main display, +y down. Same space as `move`. */
            frame: { x: number; y: number; width: number; height: number };
        }>;
        focused(): {
            id: number;
            title: string;
            app: string;
            bundleID?: string;
            display?: number;
            /** True while the window is minimized to the Dock. Minimized windows are still listed. */
            minimized: boolean;
            /** The window server's own number. Unlike `id`, it survives a retitle, a raise, and another window closing. Host API 1.5 and newer. */
            number?: number;
            /** The Accessibility subrole: "AXStandardWindow" for an ordinary window, or "AXDialog", "AXFloatingWindow", "AXSystemDialog", and so on. Empty when the app does not say. Host API 1.7 and newer. */
            subrole: string;
            /** The window server layer: 0 for a normal window, 3 for a floating one (picture-in-picture, utility panels). Absent when unknown. Host API 1.7 and newer. */
            level?: number;
            /** Screen points, origin at the top-left of the main display, +y down. Same space as `move`. */
            frame: { x: number; y: number; width: number; height: number };
        } | null;
        /** Raise, unminimize, and activate the window's app. */
        focus(id: number): boolean;
        minimize(id: number, on?: boolean): boolean;
        close(id: number): boolean;
        setFullscreen(id: number, on: boolean): boolean;
        move(id: number, frame: { x?: number; y?: number; width?: number; height?: number }): boolean;
        /** Fractions of the window's current display. Pass `display` from `macotron.display.list()` to send it to another screen. `gap` keeps that many points between the window and the screen edges (and tiled neighbors); default 0. */
        moveToFraction(id: number, frac: { x?: number; y?: number; w?: number; h?: number; display?: number; gap?: number }): boolean;
        /** Put a tiled window back where it was before its first `moveToFraction` or snap. False when it was never tiled or has moved since. Host API 1.6 and newer. */
        unsnap(id: number): boolean;
        /** Show or hide the snap destination overlay. Pass `null` to hide. */
        previewFraction(frac: { x?: number; y?: number; w?: number; h?: number; display?: number; gap?: number } | null): boolean;
        /** Flash an outline around a window, to show where the focus went. With no id, the focused window. */
        flash(id?: number): boolean;
        setSnapEnabled(enabled: boolean): boolean;
        isSnapEnabled(): boolean;
        /** Drag-to-edge tiling. Zones are fractions of the visible frame (same as moveToFraction). Omit a slot to disable it. `modifiers` swaps the map while those keys are held (`shift`, `cmd+shift`). */
        snap(opts: boolean | {
            enabled?: boolean;
            threshold?: number;
            corner?: number;
            gap?: number;
            /** Dragging a tiled window out of its tile gives back the size it had before. Needs snapping enabled. Default true. Host API 1.6 and newer. */
            restoreOnDrag?: boolean;
            zones?: {
                left?: { x: number; y: number; w: number; h: number };
                right?: { x: number; y: number; w: number; h: number };
                top?: { x: number; y: number; w: number; h: number };
                bottom?: { x: number; y: number; w: number; h: number };
                tl?: { x: number; y: number; w: number; h: number };
                tr?: { x: number; y: number; w: number; h: number };
                bl?: { x: number; y: number; w: number; h: number };
                br?: { x: number; y: number; w: number; h: number };
                [slot: string]: { x: number; y: number; w: number; h: number } | undefined;
            };
            modifiers?: Record<string, {
                left?: { x: number; y: number; w: number; h: number };
                right?: { x: number; y: number; w: number; h: number };
                top?: { x: number; y: number; w: number; h: number };
                bottom?: { x: number; y: number; w: number; h: number };
                tl?: { x: number; y: number; w: number; h: number };
                tr?: { x: number; y: number; w: number; h: number };
                bl?: { x: number; y: number; w: number; h: number };
                br?: { x: number; y: number; w: number; h: number };
                [slot: string]: { x: number; y: number; w: number; h: number } | undefined;
            }>;
        }): boolean;
        /** Match by app name (or bundleID) and title, then move. IDs change after a restart. */
        restore(
            entries: Array<{
                app: string;
                bundleID?: string;
                title?: string;
                frame: { x?: number; y?: number; width?: number; height?: number };
                display?: number;
            }>
        ): { restored: number; missing: number };
    };

    keyboard: {
        /** `id` is the Settings label, unique per plugin. */
        on(id: string, defaultCombo: string, callback: () => void): void;
        /** Current modifier state from the HID system. */
        flags(): { cmd: boolean; shift: boolean; ctrl: boolean; opt: boolean; caps: boolean; fn: boolean };
        /** Caps Lock or Fn becomes Command+Shift+Control+Option while held. Pass `null` to clear. */
        setHyperKey(key: "caps" | "fn" | null): boolean;
        hyperKey(): "caps" | "fn" | null;
    };

    event: {
        post(
            event:
                | { type: "click"; button?: "left" | "right" | "middle"; x?: number; y?: number }
                | { type: "key"; key: string; flags?: Array<"cmd" | "shift" | "ctrl" | "opt" | "fn" | "caps"> }
                | { type: "unicode"; string: string }
                | { type: "scroll"; dx?: number; dy?: number; pixel?: boolean }
        ): boolean;
        /**
         * HID tap. Return `false` to swallow the event. Host-posted events are ignored
         * so a tap cannot loop on `event.post`.
         */
        tap(
            types: string | string[],
            callback: (e: {
                type: string;
                flags: string[];
                x: number;
                y: number;
                keyCode?: number;
                dx?: number;
                dy?: number;
                button?: string;
                down?: boolean;
                fingers?: number;
                direction?: string;
                delta?: number;
            }) => boolean | void
        ): void;
    };

    mouse: {
        /** Cocoa screen points (origin bottom-left of the main display). */
        location(): { x: number; y: number };
        warp(x: number, y: number): boolean;
        warp(point: { x: number; y: number }): boolean;
        buttons(): { left: boolean; right: boolean; center: boolean };
    };

    screen: {
        capture(opts?: { selection?: boolean }): Promise<string>;
        /** System magnifier eyedropper. Resolves null if cancelled. Coords are Cocoa screen points. */
        pickColor(): Promise<{
            hex: string;
            r: number;
            g: number;
            b: number;
            x: number;
            y: number;
        } | null>;
    };

    shell: {
        run(command: string, args?: string[]): Promise<{ stdout: string; stderr: string; exitCode: number }>;
    };

    notify: {
        /** `url` opens when the banner is clicked. */
        show(title: string, body: string, opts?: { sound?: boolean; subtitle?: string; id?: string; url?: string }): void;
        /** One-line HUD centered on the screen under the cursor. Default duration 3000ms. */
        toast(
            title: string,
            body?: string,
            opts?: {
                position?: "top" | "bottom";
                duration?: number;
                sfSymbol?: string;
                color?: "info" | "success" | "error" | "failure" | "warning" | string;
            }
        ): void;
        toast(title: string, opts: { position?: "top" | "bottom"; duration?: number; sfSymbol?: string; color?: "info" | "success" | "error" | "failure" | "warning" | string }): void;
    };

    url: {
        on(scheme: string, host: string | RegExp, callback: (event: { url: string; scheme: string; host: string; path: string; query: string; sourceBundle?: string }) => void): void;
        /** `profile` is a Chromium profile folder such as `Default` or `Profile 1`, passed as `--profile-directory`. Chromium browsers only. */
        open(url: string, bundleID?: string, profile?: string): boolean;
        setDefaultHandler(scheme: string): boolean;
        onFallback(callback: (event: { url: string; scheme: string; host: string; path: string; query: string; sourceBundle?: string }) => void): void;
    };

    fs: {
        read(path: string): string;
        /** File contents as a base64 string. */
        readBytes(path: string): string;
        write(path: string, content: string): void;
        exists(path: string): boolean;
        /** Fails if `to` already exists. Both paths expand `~`. */
        rename(from: string, to: string): void;
        list(path: string): string[];
        watch(path: string, callback: (event: { path: string; type: string }) => void): () => void;
        /** Open in the default app, or the app with bundle ID `app`. False when the path or app is missing. */
        open(path: string, options?: { app?: string }): boolean;
        /** Select the existing paths in Finder. False when none exist. */
        reveal(path: string | string[]): boolean;
        /** Move to the Trash. Paths come back as given. */
        trash(path: string | string[]): { trashed: string[]; failed: Array<{ path: string; error: string }> };
    };

    /** Dates are epoch ms; Data is base64, which `parse({ base64 })` accepts. */
    plist: {
        /** Binary, XML, or OpenStep. Null when missing or not a plist. */
        read(path: string): any;
        /** XML or OpenStep text, or `{ base64 }` bytes in any format. Null when not a plist. */
        parse(input: string | { base64: string }): any;
    };

    /** CFPreferences for the current user. `"-g"` / `"NSGlobalDomain"` is the global domain. */
    prefs: {
        /** The value, or null when unset; without `key`, the whole domain. */
        get(domain: string, key?: string): any;
        /** `null` deletes the key. False when the value is not a plist or the write failed. */
        set(domain: string, key: string, value: any): boolean;
    };

    clipboard: {
        text(): string;
        set(text: string): void;
        setImage(base64: string): boolean;
        history(): Array<{ id: string; text: string; kind: "text" | "image"; ts: number }>;
        paste(id: string): boolean;
        remove(id: string): boolean;
        clearHistory(): void;
        clear(): void;
        types(): string[];
        /** Pasteboard bytes for a UTI, base64, or null. */
        data(uti: string): string | null;
        /** Command-V pastes `public.utf8-plain-text` only. */
        setPastePlain(on: boolean): boolean;
        isPastePlain(): boolean;
    };

    snippets: {
        list(): Array<{ abbr: string; body: string }>;
        set(abbr: string, body: string): void;
        remove(abbr: string): void;
        insert(abbr: string): void;
        setExpansionEnabled(enabled: boolean): boolean;
        isExpansionEnabled(): boolean;
    };

    power: {
        preventSleep(opts?: { display?: boolean; reason?: string }): boolean;
        allowSleep(): void;
        isPreventing(): boolean;
        lock(): boolean;
        sleep(): boolean;
        displaySleep(): boolean;
        screensaver(): boolean;
        logOut(): boolean;
        restart(): boolean;
        shutdown(): boolean;
    };

    network: {
        /** Current SSID, or null when Wi-Fi is off or disconnected. */
        wifiSSID(): Promise<string | null>;
        wifi(): Promise<{ available: boolean; on: boolean; ssid?: string }>;
        setWifi(on: boolean): Promise<{ ok: boolean; available: boolean; on: boolean; ssid?: string; error?: string }>;
        bluetooth(): Promise<{
            on: boolean;
            devices: Array<{ name: string; address: string; connected: boolean; battery: number | null }>;
        }>;
        setBluetooth(on: boolean): { ok: boolean; on: boolean; error?: string };
        /** AirDrop discovery. `contacts` is Contacts Only. */
        airDrop(): { mode: "off" | "contacts" | "everyone" };
        setAirDrop(mode: "off" | "contacts" | "everyone"): Promise<{
            ok: boolean;
            mode: "off" | "contacts" | "everyone";
            error?: string;
        }>;
        interfaces(): Array<{ name: string; ip: string }>;
        counters(): Array<{ name: string; ip?: string; bytesIn: number; bytesOut: number }>;
        ping(host?: string): Promise<{ ms: number | null; host: string; error?: string }>;
    };

    /** `timeout` is seconds (default 1.5). Types may omit `local.` */
    bonjour: {
        browse(type: string, opts?: { timeout?: number }): Promise<Array<{
            name: string;
            type: string;
            host: string;
            port: number;
            txt: Record<string, string>;
        }>>;
    };

    udp: {
        send(host: string, port: number, data: string | number[]): { ok: boolean; error?: string };
        listen(port: number): { ok: boolean; error?: string };
        unlisten(port: number): void;
    };

    appletv: {
        list(): Promise<Array<{ id: string; name: string; host: string; port: number; type: string }>>;
        send(
            id: string,
            command: "up" | "down" | "left" | "right" | "select" | "menu" | "home" | "play" | "pause" | "playpause"
        ): Promise<{ ok: boolean; error?: string }>;
        /** Without a PIN the TV shows one; call again with it to finish pairing. */
        pair(id: string, pin?: string): Promise<{ ok: boolean; error?: string }>;
        paired(id: string): boolean;
        /** Forgets the pairing on this Mac only. */
        unpair(id: string): void;
    };

    idle: {
        seconds(): number;
        setThreshold(seconds: number): void;
    };

    media: {
        nowPlaying(): {
            playing: boolean;
            title: string;
            artist: string;
            album: string;
            app: string;
            bundle: string;
            artwork?: string;
        };
        playPause(): void;
        next(): void;
        previous(): void;
    };

    /**
     * Macotron's own audio player, for radio streams and podcasts. It
     * outlives plugin reloads; re-sync from `state()` after one.
     * `player:changed` fires with `state()` when the status, item,
     * `streamTitle` or `error` changes, not as the position moves.
     */
    player: {
        /**
         * Replace whatever is playing. `http`, `https` and `file` URLs only;
         * anything else returns false. `position` is seconds to start at,
         * `artwork` an image URL or file path shown in Control Center.
         */
        play(
            url: string,
            opts?: { title?: string; artist?: string; artwork?: string; position?: number }
        ): boolean;
        pause(): void;
        resume(): void;
        toggle(): void;
        stop(): void;
        /** Absolute seconds. Ignored on live streams. */
        seek(seconds: number): void;
        /** 0…1, the player's own volume, not the system's. */
        setVolume(volume: number): void;
        state(): PlayerState;
    };

    ai: {
        claude(opts?: { model?: string; apiKey?: string }): AIClient;
        anthropic(opts?: { model?: string; apiKey?: string }): AIClient;
        /**
         * OpenAI, or any server that speaks its Chat Completions API when
         * `baseURL` is set. `baseURL` includes the version path, such as
         * `https://api.groq.com/openai/v1` or `http://127.0.0.1:11434/v1`. With
         * a `baseURL` the key is optional, and a missing `model` means the
         * first one the server lists.
         */
        openai(opts?: { model?: string; apiKey?: string; baseURL?: string }): AIClient;
        gemini(opts?: { model?: string; apiKey?: string }): AIClient;
        /**
         * Claude Code or Codex, as the user installed it and signed in to it.
         * Runs as a plain chat model: no project rules, no saved session, and
         * Claude Code gets no tools. Codex has no switch for that, so it runs in
         * its read-only sandbox, where it can still read files. It sends its
         * reply in one piece.
         *
         * `web: true` lets the tool search the web and read pages to answer.
         * Claude Code reads live pages, Codex reads stored copies. Off unless set.
         */
        cli(opts?: { tool?: "claude" | "codex"; model?: string; web?: boolean }): AIClient;
        local(): AIClient;
        /**
         * Plugin options that let the user turn on the sources answers can come
         * from: on device, command-line tools, hosted services, local servers.
         * Spread them into `options`, then pass the result of
         * `macotron.plugin()` to `fromOptions()`.
         *
         * @example
         * const opts = macotron.plugin({ title: "Ask", options: macotron.ai.options() });
         * const [ai] = macotron.ai.fromOptions(opts);
         * const reply = await ai.chat("Hello");
         */
        options(): Record<string, MacotronPluginOption>;
        /**
         * A client for each source that is on, or the on-device model when none
         * is. `label` names it, such as "Groq · openai/gpt-oss-120b". Save `id`,
         * such as "groq", to remember which one the user picked.
         */
        fromOptions(opts: Record<string, any>): (AIClient & { id: string; label: string })[];
    };

    markdown: {
        /**
         * Markdown as HTML for a panel: CommonMark, tables and strikethrough.
         * Safe to put in `innerHTML`: raw HTML in the text is escaped, images
         * become links, and only http, https and mailto links survive.
         */
        html(markdown: string): string;
    };

    spotlight: {
        /**
         * Find files and folders by name. A plain query matches by name prefix
         * first, then fuzzily across folder names, so a few letters spanning a
         * parent and child folder still land. A query containing "/" is
         * completed as a path, one segment per level, with "~" for home and a
         * trailing "/" listing a folder's children.
         */
        search(query: string, opts?: { folder?: string; kind?: string }): Promise<Array<{ path: string; name: string; kind: string }>>;
    };

    files: {
        /**
         * Point the file index at a set of folders. Replaces the previous
         * configuration; identical settings are a no-op, anything else starts
         * a background rebuild. "~" is expanded. `ignore` takes gitignore-style
         * globs, matched against the path relative to its root and against the
         * bare name. Defaults: roots `["~", "/Applications"]`, no ignores,
         * hidden files skipped, `.gitignore`/`.ignore`/`.macotronignore`
         * honoured. Resolves without effect when the indexer is unavailable.
         */
        configure(opts: {
            roots?: string[]; ignore?: string[]; hidden?: boolean; ignoreFiles?: boolean;
        }): Promise<void>;
        /**
         * Find files and folders by name in the index, best match first: exact
         * name, then name prefix, word prefix, substring, subsequence, and
         * finally a subsequence of the path. Spaces separate tokens that must
         * all match. Answers in milliseconds where `spotlight.search` takes
         * most of a second, but knows only the configured roots. `kind` is an
         * extension without the dot; `limit` defaults to 50, max 500. Rejects
         * with "file indexer unavailable" when the indexer is missing: fall
         * back to `macotron.spotlight.search` then.
         */
        search(query: string, opts?: {
            folder?: string; kind?: string; dirsOnly?: boolean; limit?: number;
        }): Promise<Array<{ path: string; name: string; isDir: boolean; score: number; modified: number }>>;
        /**
         * How the index is doing. `available` is false when the indexer binary
         * cannot be found or started; every other field is zero or empty then.
         */
        status(): Promise<{
            entries: number; indexing: boolean; watching: boolean; roots: string[];
            lastIndexed: number; memoryBytes: number; available: boolean;
        }>;
        /** Drop the index and walk the roots again. */
        reindex(): Promise<void>;
    };

    launcher: {
        set(id: string, items: LauncherItem[]): void;
        /**
         * Answer the launcher's text directly instead of matching a fixed list.
         * Runs on every keystroke, so return fast and return `[]` when the text
         * is not yours. These results appear above the fuzzy-matched ones.
         *
         * A promise is allowed, but the launcher does not wait on it: the
         * keystroke is answered with whatever is ready and late rows are pushed
         * in when it settles, so a stale answer is dropped and a rejection
         * clears this provider's rows.
         *
         * @example
         * macotron.launcher.query("calc", (q) => {
         *     const n = Number(q);
         *     return isFinite(n) ? [{ id: "n", title: String(n * 2), subtitle: "double" }] : [];
         * });
         */
        query(
            id: string,
            handler: (query: string) => LauncherItem[] | Promise<LauncherItem[]>,
            opts?: {
                /** Runs a row from its id alone, e.g. a shortcut after a restart. */
                run?: (rowId: string) => void;
                /** Answers almost any text (file search): never leads the list, loses ties. */
                secondary?: boolean;
            }
        ): void;
        remove(id: string): void;
    };

    notes: {
        list(): Promise<Array<{ id: string; title: string; folder: string }>>;
        open(id: string): Promise<void>;
    };

    contacts: {
        list(): Promise<Array<{
            id: string;
            name: string;
            first: string;
            last: string;
            organization: string;
            emails: string[];
            phones: string[];
        }>>;
        search(query: string): Promise<Array<{
            id: string;
            name: string;
            first: string;
            last: string;
            organization: string;
            emails: string[];
            phones: string[];
        }>>;
    };

    app: {
        list(): Array<{ name: string; bundleID: string; pid: number }>;
        /** False when no app has that bundle id. */
        launch(bundleID: string): boolean;
        switch(bundleID: string): boolean;
        frontmost(): { name: string; bundleID: string; pid: number } | null;
        hide(bundleID?: string): boolean;
        quit(bundleID?: string): boolean;
        /** AX menu path, e.g. `["File", "New Window"]`. Omit bundle id for the frontmost app. */
        menu(path: string[], bundleID?: string): boolean;
        /** Where the app is installed, or null. */
        path(bundleID: string): string | null;
        /** Read fresh from the bundle's Info.plist; null when `path` is not a bundle. */
        info(path: string): { bundleID: string | null; name: string; version: string | null; build: string | null; path: string } | null;
    };

    audio: {
        devices(): Array<{ id: number; name: string; uid: string; input: boolean; output: boolean }>;
        input(): { id: number; name: string; uid: string; input: boolean; output: boolean } | null;
        output(): { id: number; name: string; uid: string; input: boolean; output: boolean } | null;
        setInput(idOrName: number | string): boolean;
        setOutput(idOrName: number | string): boolean;
        volume(id?: number | string): number | null;
        setVolume(level: number, id?: number | string): boolean;
        isMuted(id?: number | string): boolean;
        setMuted(on: boolean, id?: number | string): boolean;
        record(opts: { path: string }): boolean;
        stopRecord(): { path: string; seconds: number } | null;
        isRecording(): boolean;
    };

    spaces: {
        list(): Array<{
            id: number;
            index: number;
            desktop: number;
            display: string;
            current: boolean;
            type: string;
        }>;
        current(): { id: number; index: number; desktop: number; display: string; current: boolean; type: string } | null;
        /**
         * `{ by: 1 }` is the next space on the display under the pointer, `{ by: -1 }` the previous.
         * Experimental: `instant` skips the switch animation with a synthetic trackpad swipe. It needs
         * Accessibility, and returns false for a space on a display the pointer is not on.
         */
        go(
            spec: number | { id?: number; index?: number; display?: string; by?: number },
            opts?: { instant?: boolean }
        ): boolean;
        moveWindow(
            windowID: number,
            spec: number | { id?: number; index?: number; display?: string; by?: number }
        ): boolean;
        /**
         * Make the Mission Control shortcuts that are on in System Settings (move left or right a space,
         * switch to desktop N) switch instantly, on the same keys. Lasts until plugins reload or Macotron
         * quits. Returns how many it replaced.
         */
        replaceSystemShortcuts(): number;
    };

    usb: {
        list(): Array<{ name: string; vendor: string; vendorID: number; productID: number }>;
    };

    disks: {
        /** Volumes Finder shows. Sizes are bytes; `available` includes purgeable space. */
        list(): Array<{
            name: string;
            path: string;
            device: string;
            fsType: string;
            total: number;
            free: number;
            available: number;
            internal: boolean;
            removable: boolean;
            ejectable: boolean;
            network: boolean;
            readOnly: boolean;
            root: boolean;
        }>;
        /** Unmount every volume on the disk holding `path`, then eject it. */
        eject(path: string): Promise<{ ok: boolean; error?: string }>;
    };

    image: {
        /** Convert with ImageIO, keeping metadata and orientation. `format` defaults to `dest`'s extension. */
        convert(
            src: string,
            dest: string,
            opts?: { format?: "jpeg" | "png" | "heic" | "tiff"; quality?: number; maxSize?: number }
        ): Promise<{ ok: boolean; error?: string }>;
    };

    speech: {
        /** Speak `text` with the system voice, or `voice` by identifier or name. Returns at once. */
        say(text: string, opts?: { voice?: string }): void;
    };

    /** Click-through web layers over every screen, for pointers, highlights, and drawing. */
    overlay: {
        /** Open a layer on every screen. Returns its id. `pointer` (default true) sends `macotron:pointer` events to the page. */
        open(opts: { html: string; id?: string; pointer?: boolean; hideCursor?: boolean }): string;
        close(id: string): void;
        /** While on, the layer takes clicks and drags instead of the app underneath. */
        setInteractive(id: string, on: boolean): boolean;
        setCursorHidden(id: string, on: boolean): boolean;
        /** Delivered to the page as a `message` event. */
        postMessage(id: string, data: any): void;
        isOpen(id: string): boolean;
    };

    hid: {
        list(filter?: HIDFilter | string): HIDDeviceInfo[];
        open(filter?: HIDFilter | string): (HIDDeviceInfo & { id: string }) | null;
        close(id: string): void;
        sendOutput(id: string, data: number[] | string, opts?: { length?: number }): { ok: boolean; written?: number; error?: string };
        sendFeature(id: string, data: number[] | string, opts?: { length?: number }): { ok: boolean; written?: number; error?: string };
        /**
         * Wait for the next input report on the interrupt pipe, the way
         * `hid_read` does — what a device answers a query with. Reports queue
         * from the moment `open` returns, so a reply that beats this call is
         * not lost. Resolves `null` if nothing arrives before `timeout`
         * (default 1000 ms). While `listen` is on, reports arrive as
         * `hid:input` events instead.
         */
        readInput(
            id: string,
            opts?: { timeout?: number }
        ): Promise<{ id: string; reportId: number; data: number[] } | null>;
        /** Control GetReport for an input report. Most devices never answer it. */
        readInputReport(id: string, opts?: { reportId?: number; length?: number }): number[] | null;
        readFeature(id: string, reportId: number, opts?: { length?: number }): number[] | null;
        listen(id: string): { ok: boolean; error?: string };
        unlisten(id: string): void;
        reportDescriptor(id: string): number[] | null;
    };

    shortcuts: {
        list(): Promise<string[]>;
        run(name: string): Promise<boolean>;
    };

    calendar: {
        /** `calendars` narrows the fetch to calendars with those names (the
         *  title, plus the account in parentheses when two accounts share a
         *  title); omit it (or pass an empty array) to search every calendar.
         *  `from` (epoch ms, not after now) starts the window earlier so
         *  events already over come back too; `hours` still counts from now. */
        upcoming(opts?: { hours?: number; calendars?: string[]; from?: number }): Promise<Array<{
            id: string;
            title: string;
            start: number;
            end: number;
            allDay: boolean;
            location: string;
            calendar: string;
            /** Join link from the URL field, location, or notes; `""` if there is none. */
            url: string;
        }>>;
    };

    reminders: {
        list(opts?: { days?: number; completed?: boolean }): Promise<Array<{
            id: string;
            title: string;
            due: number | null;
            completed: boolean;
            list: string;
        }>>;
        add(row: { title: string; due?: number; list?: string }): { ok: boolean; id?: string; error?: string };
        complete(id: string, on?: boolean): { ok: boolean; error?: string };
    };

    /** Home scenes: shortcuts kept in one Shortcuts folder ("Home" by default). */
    homekit: {
        /** Names of the shortcuts in the folder. */
        scenes(opts?: { folder?: string }): Promise<string[]>;
        /** Runs a shortcut by name and resolves when it finishes. */
        run(name: string): Promise<boolean>;
    };

    dock: {
        badges(): Array<{ app: string; bundleID?: string; badge: string }>;
    };

    ax: {
        focused(): { id: number; role: string; title: string; value: string; frame: { x: number; y: number; width: number; height: number } } | null;
        selectedText(): Promise<string | null>;
        children(id: number): Array<{ id: number; role: string; title: string; value: string; frame: { x: number; y: number; width: number; height: number } }>;
        parent(id: number): { id: number; role: string; title: string; value: string; frame: { x: number; y: number; width: number; height: number } } | null;
        press(id: number): boolean;
        setValue(id: number, value: string): boolean;
        find(opts: { role?: string; title?: string }): { id: number; role: string; title: string; value: string; frame: { x: number; y: number; width: number; height: number } } | null;
    };

    camera: {
        list(): Array<{ id: string; name: string }>;
        preview(opts?: { id?: string; width?: number; height?: number }): boolean;
        stopPreview(): void;
        snapshot(): string | null;
    };

    share: {
        open(opts: { files?: string[]; text?: string; url?: string }): boolean;
        airDrop(paths: string[]): boolean;
    };

    ocr: {
        recognize(opts: { path?: string; image?: string }): Promise<string>;
    };

    qr: {
        /** First QR payload in an image, or `null`. */
        detect(opts: { path?: string; image?: string }): Promise<string | null>;
        /** Interactive scan. Camera preview, or a screenshot (selection by default). */
        scan(opts?: { camera?: boolean; screenshot?: boolean; selection?: boolean }): Promise<string | null>;
        /** PNG (base64) of a QR code. */
        image(text: string, opts?: { size?: number }): string | null;
        /** Show a QR code in a floating window. */
        show(text: string, opts?: { size?: number }): void;
    };

    system: {
        /** `performance` / `efficiency` are per-cluster busy percentages; Intel Macs report every core as performance. */
        cpu(): {
            usage: number;
            performance: number;
            efficiency: number;
            performanceCores: number;
            efficiencyCores: number;
        };
        locale(): { language: string; region: string; measurement: "metric" | "us"; hour12: boolean };
        /**
         * The time now in an IANA zone or abbreviation, e.g. `timeIn("Europe/London")` -> "18:42".
         * There is no Intl in this runtime, so this is the way to format another
         * zone. `format` is a DateFormatter pattern and defaults to "HH:mm".
         * Returns "" for a zone macOS does not know.
         */
        timeIn(zone: string, format?: string): string;
        memory(): {
            total: number;
            used: number;
            free: number;
            active: number;
            inactive: number;
            wired: number;
            compressed: number;
            /**
             * What Activity Monitor's memory pressure graph shows. Read this
             * rather than comparing `used` to `total`: macOS fills free memory
             * with cache on purpose, so a nearly-full Mac under no pressure is
             * the normal case.
             */
            pressure: "normal" | "warning" | "critical";
        };
        battery(): {
            level: number;
            /** Taking charge now; false on AC when full or held short of full. Use `source` for plugged in. */
            charging: boolean;
            charged: boolean;
            /** Minutes until empty, or -1 if unknown. */
            timeRemaining: number;
            /** Minutes until full, or -1 if unknown. */
            timeToFull: number;
            /** `"ac"` or `"battery"`. */
            source: "ac" | "battery";
            /** Maximum capacity as a percent of design, when known. */
            health?: number;
            /** Charge cycle count, when known. */
            cycles?: number;
            /** Adapter wattage when on AC, when known. */
            watts?: number;
            lowPowerMode: boolean;
        };
        /** Needs an admin password. `pmset` Low Power Mode for battery and adapter. */
        setLowPowerMode(enabled: boolean): Promise<{
            ok: boolean;
            lowPowerMode: boolean;
            error?: string;
        }>;
        /** System appearance, not Macotron's own Settings theme. */
        darkMode(): boolean;
        setDarkMode(on: boolean): Promise<{ ok: boolean; darkMode: boolean; error?: string }>;
        /** `auto` means macOS switches between light and dark with the time of day. */
        appearance(): "light" | "dark" | "auto";
        setAppearance(mode: "light" | "dark" | "auto"): Promise<{ ok: boolean; appearance: "light" | "dark" | "auto"; darkMode?: boolean; error?: string }>;
        /** Whether a Focus mode (Do Not Disturb, Sleep, Work, …) is on. */
        focus(): { focused: boolean };
        /** The user's home directory path. */
        home(): string;
        disk(): { total: number; free: number; used: number };
        network(): { bytesIn: number; bytesOut: number };
        processes(limit?: number): Promise<Array<{ name: string; pid: number; cpu: number }>>;
        gpu(): { name: string; usage: number } | null;
        /**
         * Fan floor. `available` means this Mac has fans, so RPM can be read;
         * `controllable` means a floor can be set right now, which needs the
         * background helper (install it from this plugin's Settings page with the
         * `helper` permission). `floor` is the minimum in percent (1–100) while Macotron is holding one;
         * omitted means system default. Actual RPM is never forced below what
         * macOS already wants.
         */
        fans(): {
            available: boolean;
            controllable: boolean;
            floor?: number;
            error?: string;
            fans: Array<{ index: number; rpm: number; min: number; max: number }>;
        };
        /** `null` restores system default. Built-in fan plugin left-click uses 100. Resolves with `error` when not `controllable`. */
        setFanFloor(percent: number | null): Promise<{
            available: boolean;
            controllable: boolean;
            floor?: number;
            error?: string;
            fans: Array<{ index: number; rpm: number; min: number; max: number }>;
        }>;
    };

    /**
     * A request that fails resolves with `status: 0` and the reason in `body`
     * rather than rejecting, so one status check covers a 500 and a dead
     * network alike.
     *
     * `timeout` is milliseconds and defaults to 30000. It is enforced by
     * URLSession, so a request that runs out of time is actually cancelled --
     * racing the promise against setTimeout in the plugin would leave the
     * request and its socket running.
     *
     * `headers` carries the common ones: Content-Type, Authorization, Accept,
     * User-Agent, X-API-Key, X-Request-ID. Others are dropped.
     */
    http: {
        get(url: string, opts?: HTTPOptions): Promise<HTTPResponse>;
        post(url: string, body: any, opts?: HTTPOptions): Promise<HTTPResponse>;
        put(url: string, body: any, opts?: HTTPOptions): Promise<HTTPResponse>;
        delete(url: string, opts?: HTTPOptions): Promise<HTTPResponse>;
    };

    menubar: {
        add(id: string, opts: { title: string; icon?: string; onClick?: () => void; section?: string; menu?: MenuBarMenuItem[] }): void;
        update(id: string, opts: { title?: string; icon?: string }): void;
        remove(id: string): void;
        setIcon(sfSymbolName: string): void;
        /** Tint the Macotron menu bar glyph. Pass `null` to restore the system color. */
        setIconColor(color?: string | null): void;
        setTitle(text: string): void;
        /** Extra status item next to the Macotron icon. */
        status(
            id: string,
            opts: {
                /** Defaults to the id; pass "" for an icon-only item. */
                title?: string;
                subtitle?: string;
                color?: string;
                subtitleColor?: string;
                bold?: boolean;
                italic?: boolean;
                /** Smaller, dimmer subtitle. Default is the same size and color as title. */
                secondary?: boolean;
                /** Minimum extra width in points. Stops proportional digits from shifting neighbors. */
                minWidth?: number;
                sfSymbol?: string;
                icon?: string;
                image?: string;
                /**
                 * Warn in Settings, with a Restore button, when the user
                 * command-drags this item out of the menu bar. Default true.
                 * Pass `false` for an item that is fine to hide.
                 */
                required?: boolean;
                sparkline?: { values: number[]; width?: number; height?: number; color?: string };
                svg?: string;
                /**
                 * Treat `svg` as a mask the menu bar tints for its own
                 * background, so the icon stays legible whatever the bar
                 * looks like. Off by default, which keeps the SVG's own
                 * colors -- use that only for an icon that is meant to be
                 * colorful, since the bar's background is not predictable.
                 */
                template?: boolean;
                onClick?: () => void;
                /** Called with true when the pointer enters the item, false when it leaves. */
                onHover?: (hovering: boolean) => void;
                /** Left-click runs `onClick` when set; right/ctrl-click opens this menu. */
                menu?: MenuBarMenuItem[];
            }
        ): void;
        /**
         * Whether a `status` item is actually on screen. False when the user
         * dragged it out, or when the menu bar has no room to draw it
         * (usually the notch). Settings warns about both; few plugins need
         * to ask.
         */
        isVisible(id: string): boolean;
        /**
         * Whether the menu bar draws light text right now. The bar follows the
         * wallpaper, not only the system theme, so use this (not
         * `system.darkMode()`) to pick colors for a non-template `svg`.
         * `macotron.on("menubar:appearance", ...)` fires when it flips.
         */
        isDark(): boolean;
    };

    display: {
        list(): Array<{
            id: number;
            width: number;
            height: number;
            main: boolean;
            /** Cocoa screen points: origin at the bottom-left of the main display, +y up. Window frames are top-left; flip with the main display's height. */
            frame: { x: number; y: number; width: number; height: number };
            /** `frame` minus the menu bar and Dock, in the same bottom-left space. */
            visibleFrame: { x: number; y: number; width: number; height: number };
            scale: number;
            rotation: number;
            builtin: boolean;
            mirrored: boolean;
            serial: number;
            mm: { width: number; height: number };
        }>;
        getBrightness(id?: number): number;
        setBrightness(level: number, id?: number): boolean;
        /**
         * Per-channel gamma LUT. `white` / `black` are `{ red, green, blue }` in 0…1.
         * Omit `id` to apply to every display. Red-only: `setGamma({ red: 1, green: 0, blue: 0 })`.
         */
        setGamma(
            white: { red?: number; green?: number; blue?: number },
            black?: { red?: number; green?: number; blue?: number } | number,
            id?: number
        ): boolean;
        getGamma(id?: number): {
            white: { red: number; green: number; blue: number };
            black: { red: number; green: number; blue: number };
        };
        restoreGamma(): boolean;
        setXDREnabled(enabled: boolean): boolean;
        isXDREnabled(): boolean;
        /**
         * Draws a CRT mask (scanlines, phosphor grille, vignette, rolling bar) over
         * every screen. It composites on top of the desktop, so it darkens and tints
         * but cannot warp the pixels underneath. Returns false when Metal is
         * unavailable. Covers the screens present when it is switched on.
         */
        setCRTEnabled(enabled: boolean): boolean;
        isCRTEnabled(): boolean;
        nightShift(): { on: boolean; strength?: number; available: boolean };
        setNightShift(on: boolean | { on?: boolean; strength?: number }): { ok: boolean; on: boolean; strength?: number; available: boolean; error?: string };
        trueTone(): { on: boolean; available: boolean };
        setTrueTone(on: boolean): { ok: boolean; on: boolean; available: boolean; error?: string };
        grayscale(): { on: boolean; available: boolean };
        setGrayscale(on: boolean): { ok: boolean; on: boolean; available: boolean; error?: string };
    };

    keychain: {
        get(key: string): string | null;
        set(key: string, value: string): void;
        delete(key: string): void;
        has(key: string): boolean;
    };

    panel: {
        /** `html` is body markup in a host document (fonts, padding, light/dark). `rawHtml` is a full document. `url` loads a web page first-party, so its localStorage persists. `glass` is Liquid Glass (`true`/`"regular"` or `"clear"`) or `"translucent"` for a HUD blur. `frameless` hides the title bar. `closeOnBlur` closes when the panel loses key focus. */
        open(opts: {
            title?: string;
            width?: number;
            height?: number;
            html?: string;
            rawHtml?: string;
            /** http(s) page to load instead of html/rawHtml. First-party, so site storage persists. */
            url?: string;
            glass?: boolean | "regular" | "clear" | "translucent";
            /** No title bar. Escape closes. */
            frameless?: boolean;
            closeOnBlur?: boolean;
            /** Escape closes a frameless or fullscreen panel unless this is false. */
            escapeCloses?: boolean;
            /** Reuse this id. Closes an existing panel with the same id. */
            id?: string;
            /** Stretch to the edges of the screen under the cursor. */
            fullscreen?: boolean;
            /** QR payload. Host appends a PNG of the code. */
            qr?: string;
        }): string;
        close(id: string): void;
        /** Brings an open panel forward without reloading it. False if no panel has that id. */
        focus(id: string): boolean;
        postMessage(id: string, data: any): void;
        onMessage(id: string, callback: (data: any) => void): void;
        /** Messages from every panel this plugin opens; kept until reload. */
        onMessage(callback: (data: any) => void): void;
    };

    config(options: Record<string, any>): void;

    /**
     * Declare plugin metadata, permissions, and configurable options.
     * Returns resolved options (user overrides from Settings, else defaults).
     *
     * Option types:
     * - "string"      — text field. Plugin sees the string value.
     * - "text"        — multi-line text area, for values with one entry per line.
     * - "boolean"     — checkbox. Plugin sees true/false.
     * - "number"      — number field. Plugin sees a number.
     * - "keybinding"  — hotkey recorder. Plugin sees a combo like "cmd+shift+c".
     * - "dropdown"    — popup menu. Requires `choices`. Plugin sees the choice value.
     * - "password"    — secure field. The secret lives in the Keychain;
     *                   settings.json stores only a Keychain ref. The plugin
     *                   receives the resolved secret string ("" when unset) —
     *                   never the ref. `default` is ignored; passwords start unset.
     * - "file"        — absolute path chosen via NSOpenPanel (files).
     * - "directory"   — absolute path chosen via NSOpenPanel (directories).
     * - "calendars"   — checkbox list of the user's calendars (Settings fills
     *                   in the choices). Plugin sees an array of calendar
     *                   titles; an empty array means every calendar.
     *
     * Every option takes `label` (shown in Settings), optional `default`,
     * and optional `required` (Settings shows a "Needs setup" hint while unset;
     * commands are not blocked). `showIf: { source: "openai" }` hides an option
     * until the option it names holds that value, or one of a list of values.
     * `showIf: { advanced: true }` follows a checkbox.
     *
     * Users configure values in Macotron Settings → Plugins. Never write real
     * secrets into settings.json or plugin source.
     *
     * @example
     * const opts = macotron.plugin({
     *     title: "Chat",
     *     description: "Talk to a model",
     *     permissions: ["accessibility"],
     *     options: {
     *         model:      { type: "dropdown",   label: "Model", default: "sonnet",
     *                       choices: [
     *                           { value: "sonnet", label: "Claude Sonnet" },
     *                           { value: "opus",   label: "Claude Opus" },
     *                       ] },
     *         apiKey:     { type: "password",   label: "Anthropic API key", required: true },
     *         openHotkey: { type: "keybinding", label: "Open chat", default: "cmd+shift+c" },
     *         notesFile:  { type: "file",       label: "Notes file" },
     *         workspace:  { type: "directory",  label: "Workspace folder" },
     *     }
     * });
     * // opts.apiKey === resolved secret string (or "")
     */
    plugin(metadata: {
        title?: string;
        description?: string;
        /** Extra explanation shown in Settings → Plugins. */
        help?: string;
        /** `helper` lists the background helper on this plugin's Settings page. */
        permissions?: MacotronPermission[];
        options?: Record<string, MacotronPluginOption>;
    }): Record<string, any>;
    /** @deprecated Use plugin() */
    module(metadata: {
        title?: string;
        description?: string;
        help?: string;
        permissions?: MacotronPermission[];
        options?: Record<string, MacotronPluginOption>;
    }): Record<string, any>;
    /** @deprecated Pass `permissions` to plugin() */
    requirePermissions(list: MacotronPermission[]): void;
};

/**
 * `placeholder` is the grey hint shown in an empty field. It is read when the
 * plugin loads, so it can describe live state — e.g. `macotron.system.locale().language`.
 *
 * `help` is a sentence shown under the field. Put the explanation there and
 * keep `label` to a few words, rather than writing a sentence as the label.
 */
/** `helper` lists the background helper on the plugin's Settings page; `menuBar` asks to keep its menu bar items visible. */
type MacotronPermission =
    | "accessibility" | "inputMonitoring" | "screenRecording" | "camera" | "microphone"
    | "calendar" | "automation" | "menuBar" | "helper";

type MacotronPluginOption = {
    /** Show this option only while every named option holds the value, or one of the values. */
    showIf?: Record<string, string | boolean | string[]>;
} & (
    | { type: "string"; label: string; default?: string; required?: boolean; placeholder?: string; help?: string }
    | { type: "text"; label: string; default?: string; required?: boolean; placeholder?: string; help?: string }
    | { type: "boolean"; label: string; default?: boolean; required?: boolean; help?: string }
    /** Give both `min` and `max` and Settings shows a slider instead of a field. */
    | { type: "number"; label: string; default?: number; required?: boolean; placeholder?: string; help?: string; min?: number; max?: number; step?: number }
    | { type: "keybinding"; label: string; default?: string; required?: boolean; help?: string }
    | { type: "dropdown"; label: string; default?: string; required?: boolean; choices: Array<{ value: string; label: string }>; help?: string }
    | { type: "password"; label: string; required?: boolean; placeholder?: string; help?: string }
    | { type: "file"; label: string; default?: string; required?: boolean; placeholder?: string; help?: string }
    | { type: "directory"; label: string; default?: string; required?: boolean; placeholder?: string; help?: string }
    | { type: "calendars"; label: string; default?: string[]; required?: boolean; help?: string }
);

interface HTTPOptions {
    headers?: Record<string, string>;
    /** Milliseconds. Default 30000. */
    timeout?: number;
}

interface HTTPResponse {
    /** 0 when the request never completed; `body` is then the reason. */
    status: number;
    body: string;
    headers: Record<string, string>;
}

interface PlayerState {
    status: "stopped" | "loading" | "playing" | "paused" | "error";
    url: string | null;
    title: string | null;
    artist: string | null;
    /** The station's ICY `StreamTitle`, usually `Artist - Song`. */
    streamTitle: string | null;
    /** Seconds. */
    position: number;
    /** Seconds; null for a live stream or before it is known. */
    duration: number | null;
    volume: number;
    /** AVFoundation's message, when `status` is "error". */
    error?: string;
}

interface AIChatMessage {
    role: "user" | "assistant";
    content: string;
}

/** Resolves to the whole reply, and rejects with a message fit to show. */
interface AIStream extends Promise<string> {
    /** Stop the model. The promise rejects with "Cancelled". Not on a promise from `.then()`. */
    cancel(): void;
}

interface AIClient {
    chat(
        promptOrMessages: string | AIChatMessage[],
        opts?: { system?: string; model?: string; maxTokens?: number; temperature?: number }
    ): Promise<string>;
    stream(
        promptOrMessages: string | AIChatMessage[],
        opts?: {
            system?: string;
            model?: string;
            maxTokens?: number;
            temperature?: number;
            onChunk?: (chunk: string) => void;
        }
    ): AIStream;
}

declare const console: {
    log(...args: any[]): void;
    warn(...args: any[]): void;
    error(...args: any[]): void;
    info(...args: any[]): void;
    debug(...args: any[]): void;
};

declare function setTimeout(callback: () => void, ms?: number): number;
declare function setInterval(callback: () => void, ms: number): number;
declare function clearTimeout(id: number): void;
declare function clearInterval(id: number): void;

declare const localStorage: {
    getItem(key: string): string | null;
    setItem(key: string, value: string): void;
    removeItem(key: string): void;
    clear(): void;
};
