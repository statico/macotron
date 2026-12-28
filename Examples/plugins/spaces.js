macotron.plugin({
  title: "Spaces Controls",
  description: "Switch to the next Mission Control desktop.",
  permissions: ["accessibility"],
});

function nextSpace() {
  const spaces = macotron.spaces.list().filter((s) => s.type === "user");
  if (!spaces.length) return;
  const current = macotron.spaces.current();
  const i = Math.max(0, spaces.findIndex((s) => s.id === current?.id));
  const next = spaces[(i + 1) % spaces.length];
  macotron.spaces.go({ id: next.id });
}

macotron.command("Next Space", "Switch to the next desktop", nextSpace);
