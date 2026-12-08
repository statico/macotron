const opts = macotron.plugin({
  title: "Block Apps",
  description: "Quit apps you never want open, like Music launching from a stray media key.",
  options: {
    apps: {
      type: "string",
      label: "Bundle IDs",
      default: "com.apple.Music",
      help: "Comma-separated, e.g. com.apple.Music, com.apple.TV",
    },
  },
});

const blocked = opts.apps.split(",").map((s) => s.trim()).filter(Boolean);

function block(bundleID, name) {
  if (!blocked.includes(bundleID)) return;
  if (macotron.app.quit(bundleID)) macotron.notify.toast("Block Apps", `Quit ${name || bundleID}`);
}

macotron.on("app:launched", (app) => block(app.bundleID, app.name));
for (const app of macotron.app.list()) block(app.bundleID, app.name);
