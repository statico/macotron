const opts = macotron.plugin({
    title: "Pointer",
    description: "A big pointer for demos and screen shares. Clicks show a tap; hold a key and drag to draw.",
    permissions: ["accessibility"],
    options: {
        toggle: { type: "keybinding", label: "Turn on or off", default: "ctrl+opt+h" },
        clear: { type: "keybinding", label: "Clear drawing", default: "ctrl+opt+x" },
        style: {
            type: "dropdown",
            label: "Pointer",
            default: "point-up",
            choices: [
                { value: "point-up", label: "Hand pointing up" },
                { value: "point-left", label: "Hand pointing left" },
                { value: "dot", label: "Laser dot" },
                { value: "ring", label: "Ring" },
            ],
        },
        size: { type: "number", label: "Size", default: 56, min: 24, max: 128 },
        color: { type: "string", label: "Drawing color", default: "#ff3b30" },
        draw: {
            type: "dropdown",
            label: "Hold to draw",
            default: "opt",
            choices: [
                { value: "opt", label: "Option" },
                { value: "cmd", label: "Command" },
                { value: "ctrl", label: "Control" },
                { value: "fn", label: "Fn" },
            ],
            help: "While the key is held, dragging draws instead of reaching the app underneath.",
        },
        fade: { type: "number", label: "Lines fade after (s)", default: 3, min: 1, max: 30 },
    },
});

const ID = "pointer";
let drawing = false;

// The pointer art is drawn here, not loaded: an SVG hand whose fingertip is
// the hot spot, so the tip lands where the real pointer would click.
const HAND = `<svg viewBox="0 0 64 64" xmlns="http://www.w3.org/2000/svg">
  <path d="M24 6c3 0 5 2 5 5v19l2-1V25c0-3 2-5 5-5s5 2 5 5v3l1-.5c.5-2.5 2.5-4 4.5-4 3 0 5 2 5 5v3c.5-2 2.5-3.5 4.5-3.5 3 0 5 2 5 5V45c0 9-7 16-16 16h-5c-6 0-10-2-14-7L7 41c-2-2.5-1.5-6 1-7.5 2-1.5 5-1.2 7 .5l4 3.5V11c0-3 2-5 5-5z"
    fill="#fff" stroke="#111" stroke-width="2.5" stroke-linejoin="round"/>
</svg>`;

function page() {
    const s = opts.size;
    // Where the hot spot sits inside the pointer art, as fractions of its box.
    const hot = { "point-up": [0.38, 0.08], "point-left": [0.08, 0.38], dot: [0.5, 0.5], ring: [0.5, 0.5] }[opts.style];
    const art = {
        "point-up": HAND,
        "point-left": `<div style="transform:rotate(-90deg);width:100%;height:100%">${HAND}</div>`,
        dot: `<div style="width:40%;height:40%;margin:30%;border-radius:50%;background:${opts.color};box-shadow:0 0 ${s / 3}px ${opts.color}"></div>`,
        ring: `<div style="width:80%;height:80%;margin:10%;border-radius:50%;border:3px solid ${opts.color}"></div>`,
    }[opts.style];
    return `
<canvas id="c"></canvas>
<div id="p" style="position:fixed;left:0;top:0;width:${s}px;height:${s}px;pointer-events:none;
  filter:drop-shadow(0 2px 4px rgba(0,0,0,.35));transition:transform .08s;display:none">${art}</div>
<style>#c{position:fixed;inset:0}.tap{position:fixed;width:${s}px;height:${s}px;margin:${-s / 2}px 0 0 ${-s / 2}px;
  border-radius:50%;border:3px solid ${opts.color};pointer-events:none;animation:tap .45s ease-out forwards}
  @keyframes tap{from{transform:scale(.2);opacity:1}to{transform:scale(1.2);opacity:0}}</style>
<script>
const S = ${s}, HOT = ${JSON.stringify(hot)}, FADE = ${opts.fade * 1000}, COLOR = ${JSON.stringify(opts.color)};
const p = document.getElementById("p"), c = document.getElementById("c"), g = c.getContext("2d");
let drawing = false, stroke = null, strokes = [];
function size() { c.width = innerWidth * devicePixelRatio; c.height = innerHeight * devicePixelRatio; c.style.width = innerWidth + "px"; c.style.height = innerHeight + "px"; }
size(); addEventListener("resize", size);
addEventListener("message", (e) => {
  if (e.data.drawing !== undefined) { drawing = e.data.drawing; if (!drawing) stroke = null; }
  if (e.data.clear) strokes = [];
});
addEventListener("macotron:pointer", (e) => {
  const d = e.detail;
  p.style.display = d.onScreen ? "block" : "none";
  p.style.left = (d.x - S * HOT[0]) + "px";
  p.style.top = (d.y - S * HOT[1]) + "px";
  if (d.type === "down") {
    if (drawing) { stroke = { pts: [[d.x, d.y]], t: 0 }; strokes.push(stroke); }
    else if (d.onScreen) {
      const r = document.createElement("div"); r.className = "tap";
      r.style.left = d.x + "px"; r.style.top = d.y + "px";
      document.body.appendChild(r); setTimeout(() => r.remove(), 500);
      p.style.transform = "scale(.85)";
    }
  } else if (d.type === "drag" && stroke) {
    stroke.pts.push([d.x, d.y]);
  } else if (d.type === "up") {
    if (stroke) stroke.t = performance.now();
    stroke = null;
    p.style.transform = "";
  }
});
function frame(now) {
  g.setTransform(devicePixelRatio, 0, 0, devicePixelRatio, 0, 0);
  g.clearRect(0, 0, innerWidth, innerHeight);
  strokes = strokes.filter((s) => !s.t || now - s.t < FADE);
  g.lineCap = g.lineJoin = "round"; g.lineWidth = 5; g.strokeStyle = COLOR;
  for (const s of strokes) {
    // Full strength, then fade out over the last half second.
    g.globalAlpha = s.t ? Math.min(1, (FADE - (now - s.t)) / 500) : 1;
    g.beginPath(); s.pts.forEach(([x, y], i) => i ? g.lineTo(x, y) : g.moveTo(x, y)); g.stroke();
  }
  requestAnimationFrame(frame);
}
requestAnimationFrame(frame);
</script>`;
}

function setDrawing(on) {
    if (on === drawing) return;
    drawing = on;
    macotron.overlay.setInteractive(ID, on);
    macotron.overlay.postMessage(ID, { drawing: on });
}

function toggle() {
    if (macotron.overlay.isOpen(ID)) {
        drawing = false;
        macotron.overlay.close(ID);
    } else {
        macotron.overlay.open({ id: ID, html: page(), hideCursor: opts.style.startsWith("point") });
    }
}

macotron.keyboard.on("Pointer", opts.toggle, toggle);
macotron.keyboard.on("Clear Pointer Drawing", opts.clear, () => macotron.overlay.postMessage(ID, { clear: true }));

macotron.event.tap("flagsChanged", (e) => {
    if (macotron.overlay.isOpen(ID)) setDrawing(e.flags.includes(opts.draw));
});
