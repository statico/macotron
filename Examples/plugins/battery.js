const opts = macotron.plugin({
    title: "Battery Meter",
    description: "Show charge level and time remaining in the menu bar.",
    options: {
        compact: {
            type: "boolean",
            label: "Compact mode",
            help: "Take less room in the menu bar: N/C for not charging, 1:23 for 1h 23m. Click the item for the full words.",
            default: false,
        },
    },
});

function minutesLabel(n) {
    if (n == null || n <= 0) return "";
    const h = Math.floor(n / 60);
    const m = n % 60;
    if (h && m) return h + "h " + m + "m";
    if (h) return h + "h";
    return m + "m";
}

function symbol(level, charging) {
    if (charging) return "battery.100percent.bolt";
    if (level >= 90) return "battery.100percent";
    if (level >= 65) return "battery.75percent";
    if (level >= 40) return "battery.50percent";
    if (level >= 15) return "battery.25percent";
    return "battery.0percent";
}

function snapshot() {
    const bat = macotron.system.battery();
    const level = bat && bat.level != null ? Math.round(bat.level) : -1;
    const charging = !!(bat && bat.charging);
    const pluggedIn = !!bat && bat.source === "ac";
    const toFull = bat && bat.timeToFull;
    // kIOPSIsCharged says a battery is full when it can, but not always, so
    // 100%, or no minutes left near the top, on the adapter counts as charged
    // too. Just after plugging in, timeToFull is also 0 for a while, before
    // macOS has an estimate, so 0 alone at 32% is not "Charged".
    const charged = !!(bat && bat.charged) || (pluggedIn && (level >= 100 || (toFull === 0 && level >= 95)));
    return {
        level,
        charging,
        pluggedIn,
        charged,
        // Optimized Charging or a charge limit holding it short of full.
        held: pluggedIn && !charging && !charged,
        remaining: bat && bat.timeRemaining,
        toFull: bat && bat.timeToFull,
        source: bat && bat.source,
        health: bat && bat.health,
        cycles: bat && bat.cycles,
        watts: bat && bat.watts,
        lowPowerMode: !!(bat && bat.lowPowerMode),
    };
}

function subtitle(s) {
    if (s.level < 0) return "Power adapter";
    if (s.charged) return "Charged";
    if (s.held) return "Not charging";
    if (s.charging) {
        const t = minutesLabel(s.toFull);
        return t ? t + " to full" : "Charging";
    }
    return minutesLabel(s.remaining) || "On battery";
}

// No wider than the "100%" above it. The bolt in the icon tells time to full
// from time remaining.
function compactSubtitle(s) {
    if (s.level < 0) return undefined;
    if (s.charged) return "Full";
    if (s.held) return "N/C";
    const n = s.charging ? s.toFull : s.remaining;
    if (n > 0) return Math.floor(n / 60) + ":" + String(n % 60).padStart(2, "0");
    return s.charging ? "Chg" : "Batt";
}

function sourceLabel(s) {
    if (s.pluggedIn || s.charging) {
        if (s.charged) return "Power adapter · Charged";
        if (s.held) return "Power adapter · Not charging";
        return "Power adapter · Charging";
    }
    return "On battery";
}

function menu(s) {
    if (s.level < 0) {
        return [
            { title: "Power adapter", icon: "powerplug.fill" },
            { title: "No battery" },
            "-",
            { title: "Battery Settings", icon: "gearshape", onClick: openSettings },
        ];
    }
    const rows = [
        { title: s.level + "%", icon: symbol(s.level, s.charging) },
        { title: sourceLabel(s), icon: s.pluggedIn ? "powerplug.fill" : "minus.plus.batteryblock" },
    ];
    if (s.charging && !s.charged) {
        const t = minutesLabel(s.toFull);
        if (t) rows.push({ title: t + " until full", icon: "clock" });
    } else if (!s.pluggedIn) {
        const t = minutesLabel(s.remaining);
        if (t) rows.push({ title: t + " remaining", icon: "clock" });
    }
    if (s.health > 0 || s.cycles > 0 || (s.pluggedIn && s.watts > 0)) {
        rows.push("-");
        if (s.health > 0) {
            rows.push({ title: "Maximum capacity " + s.health + "%", icon: "heart.fill" });
        }
        if (s.cycles > 0) {
            rows.push({ title: s.cycles + " cycles", icon: "arrow.triangle.2.circlepath" });
        }
        if (s.pluggedIn && s.watts > 0) {
            rows.push({ title: s.watts + "W adapter", icon: "bolt.fill" });
        }
    }
    rows.push(
        "-",
        { title: "Low Power Mode: " + (s.lowPowerMode ? "On" : "Off"), icon: "leaf", onClick: enableLowPowerMode },
        "-",
        { title: "Battery Settings", icon: "gearshape", onClick: openSettings }
    );
    return rows;
}

async function enableLowPowerMode() {
    const r = await macotron.system.setLowPowerMode(true);
    if (r && r.error) {
        macotron.notify.toast("Low Power Mode", r.error, { color: "error" });
        return;
    }
    macotron.notify.toast("Low Power Mode", "on", { color: "success" });
    paint();
}

function openSettings() {
    macotron.url.open("x-apple.systempreferences:com.apple.settings.BATTERY");
}

function paint() {
    const s = snapshot();
    const low = s.level >= 0 && s.level < 20 && !s.pluggedIn;
    macotron.menubar.status("battery", {
        title: s.level < 0 ? "AC" : s.level + "%",
        subtitle: opts.compact ? compactSubtitle(s) : subtitle(s),
        sfSymbol: s.level < 0 ? "powerplug.fill" : symbol(s.level, s.charging),
        color: low ? "red" : undefined,
        secondary: true,
        minWidth: opts.compact ? 0 : 56,
        menu: menu(s),
    });
}

paint();
macotron.every(30000, paint);

macotron.command("Battery", "Show battery level and time remaining", () => {
    const s = snapshot();
    macotron.notify.toast(
        s.level < 0 ? "AC power" : s.level + "%",
        subtitle(s)
    );
});
