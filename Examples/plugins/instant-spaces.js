const opts = macotron.plugin({
  title: "Instant Spaces",
  description: "Switch between desktops with no animation.",
  help: "Based on InstantSpaceSwitcher by jurplel: github.com/jurplel/InstantSpaceSwitcher",
  permissions: ["accessibility"],
  options: {
    replaceSystem: {
      type: "boolean",
      label: "Replace the macOS desktop shortcuts",
      default: false,
      help: "Your keys for moving a space left or right and for switching to a numbered desktop stay the same, but switch instantly. Only the ones turned on in System Settings → Keyboard → Keyboard Shortcuts → Mission Control are replaced. They go back to normal when you turn this off.",
    },
  },
});

const instant = { instant: true };
const { spaces } = macotron;

if (opts.replaceSystem) spaces.replaceSystemShortcuts();

function add(name, description, combo, go) {
  macotron.command(name, description, go);
  macotron.keyboard.on(name, combo, go);
}

add("Instant Space Left", "Switch to the desktop on the left", "ctrl+opt+shift+left", () => {
  spaces.go({ by: -1 }, instant);
});
add("Instant Space Right", "Switch to the desktop on the right", "ctrl+opt+shift+right", () => {
  spaces.go({ by: 1 }, instant);
});

for (let n = 1; n <= 9; n++) {
  macotron.keyboard.on("Instant Desktop " + n, "ctrl+opt+shift+" + n, () => {
    const space = spaces.list().filter((s) => s.type === "user")[n - 1];
    if (!space) return;
    // Instant only reaches the display under the pointer.
    spaces.go({ id: space.id }, instant) || spaces.go({ id: space.id });
  });
}
