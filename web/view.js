const $ = (id) => document.getElementById(id);
const icons = {
  pause: "M8 5v14 M16 5v14",
  play: "M6 4l13 8-13 8Z",
  step: "M5 5l10 7-10 7Z M19 5v14",
  slice: "M3 7l9-4 9 4-9 4z M3 12l9 4 9-4 M3 17l9 4 9-4",
  leaf: "M20 3C20 9 22 20 11 20A7 7 0 0 1 6 8C9 5 15 7 20 3Z M3 22L15 11",
  tag: "M3 3h9l9 9-9 9-9-9Z M8 8h.01",
  settings:
    "M4 7h4m4 0h8 M4 17h8m4 0h4 M8 7a2 2 0 1 0 4 0a2 2 0 1 0-4 0 M12 17a2 2 0 1 0 4 0a2 2 0 1 0-4 0",
  left: "M3 4v6h6 M3 10a9 9 0 1 1 2 8",
  right: "M21 4v6h-6 M21 10a9 9 0 1 0-2 8",
  close: "M5 5l14 14 M19 5L5 19",
};
function icon(name) {
  return (
    '<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="' +
    (name === "pause" ? 3 : 1.9) +
    '" stroke-linecap="round" stroke-linejoin="round"><path d="' +
    icons[name] +
    '"/></svg>'
  );
}
document
  .querySelectorAll("[data-icon]")
  .forEach((el) => (el.innerHTML = icon(el.dataset.icon)));
const canvas = $("scene"),
  c = canvas.getContext("2d", { alpha: false }),
  base = document.createElement("canvas"),
  b = base.getContext("2d");
const main = document.querySelector("main");
let engine,
  gridW,
  gridH,
  entry,
  layout,
  rooms,
  worldW,
  worldH,
  dpr,
  lip,
  sx,
  sy,
  unit,
  board;
let current,
  previous,
  stats,
  occupancy,
  debris,
  pools,
  pileSlope,
  terrain,
  food,
  scent,
  clock,
  angle = 0,
  depth = 32,
  surface = false,
  tool = 4;
const minZoom = 0.1;
let trackedKey = null,
  tracked = -1,
  zoom = 1,
  panX = 0,
  panY = 0;
function pan(x, y) {
  if (zoom < 1) {
    panX = (worldW * (1 - zoom)) / 2;
    panY = (worldH * (1 - zoom)) / 2;
    return;
  }
  panX = clamp(x, worldW * (1 - zoom), 0);
  panY = clamp(y, worldH * (1 - zoom), 0);
}
function magnify(value, x = worldW / 2, y = worldH / 2) {
  const maxZoom = surface ? 18 : 6;
  const next = clamp(Math.abs(value - 1) < 1e-8 ? 1 : value, minZoom, maxZoom);
  const ratio = next / zoom;
  zoom = next;
  pan(x - (x - panX) * ratio, y - (y - panY) * ratio);
  main.classList.toggle("zoomed", zoom > 1);
  $("out").disabled = zoom === minZoom;
  $("in").disabled = zoom === maxZoom;
  $("fit").hidden = zoom === 1;
  $("fit").textContent =
    zoom < 1 ? Math.round(zoom * 100) + "%" : +zoom.toFixed(1) + "×";
  hint();
}
function hint() {
  main.classList.toggle("painting", surface && (tool === 1 || tool === 2));
  $("hint").textContent =
    surface && (tool === 1 || tool === 2)
      ? "Drag to " + (tool === 1 ? "draw" : "erase") + " walls"
      : zoom > 1
        ? "Drag to pan · Tap an ant to follow"
        : surface
          ? tool === 4
            ? "Tap an ant to observe"
            : "Click the habitat to edit"
          : "Drag to rotate · Tap an ant";
}
const hit = new Float32Array(20000);
const atlas = sprites(),
  earth = document.createElement("canvas");
// For each worker cache screen x/y, dx/dy and direction between ticks.
const tracks = new Float32Array(10000 * 5);
let positionsDirty = true,
  backgroundDirty = true,
  deposited = 0;

let labels = false,
  trails = false,
  playing = true,
  speed = 1,
  lastTime = 0,
  fraction = 0,
  drag = null,
  pointer = null,
  toastTimer;
function toast(text) {
  $("toast").textContent = text;
  $("toast").hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => ($("toast").hidden = true), 2500);
}
function check(status) {
  if (status >= 0) return status;
  const bytes = new Uint8Array(engine.memory.buffer, engine.problem());
  const e = new TextDecoder().decode(bytes.subarray(0, bytes.indexOf(0)));
  throw new Error(
    {
      Disconnected: "That wall would isolate part of the habitat.",
      Occupied: "This spot is occupied.",
      Protected: "Water and the nest entrance are protected.",
      NoWall: "Select a wall to remove it.",
      NoFood: "No food here.",
      Full: "This patch is already full.",
    }[e] || e,
  );
}
let spoil, painted, excavated, queen, priorQueen, family;
function showFamily(open) {
  $("family").hidden = !open;
  $("inspect").setAttribute("aria-expanded", open);
  if (open) {
    selectWorker(-1);
    updateFamily();
  }
}
function updateFamily() {
  if ($("family").hidden) return;
  const cause = ["", "age", "starvation", "dehydration", "heat"][family[0]];
  const state = cause
    ? "Died of " + cause
    : !stats[23]
      ? "Excavating"
      : family[15] === 0
        ? "Development paused"
        : family[3] < 25
          ? "Dehydrated"
          : family[2] < 7
            ? "Low reserves"
            : "Alive";
  $("queenState").textContent = "Queen · " + state;
  $("queenVitals").textContent =
    "Age " +
    family[1].toLocaleString("en-US") +
    " ticks" +
    (cause ? "" : " · Reserves " + family[2] + "% · Water " + family[3] + "%");
  $("eggCount").textContent = stats[8];
  $("larvaCount").textContent = stats[9];
  $("pupaCount").textContent = stats[10];
  $("broodHistory").textContent =
    family[4] +
    " °C · " +
    family[5] +
    "% RH · " +
    family[8] +
    " awaiting food\n" +
    family[6] +
    " laid · " +
    family[17] +
    " emerged · " +
    family[13] +
    " in transit\n" +
    family[7] +
    " larval meals · " +
    family[14] +
    " queen feedings\n" +
    "Brood losses by cause\n" +
    "Hunger " +
    family[9] +
    " · Dry air " +
    family[10] +
    " · Heat " +
    family[11] +
    " · Neglect " +
    family[12];
}
function read(reset = false) {
  positionsDirty = true;
  // Refresh views after any allocation. Copy the previous poses for sub-tick interpolation.
  const mem = engine.memory.buffer;
  stats = new Uint32Array(mem, engine.stats(), 44);
  family = new Uint32Array(mem, engine.family(), 18);
  updateFamily();
  spoil = new Uint16Array(mem, engine.spoil(), gridW * gridH);
  const nextQueen = [stats[21], stats[20], 1, stats[22]];
  priorQueen = reset ? nextQueen : queen;
  queen = nextQueen;
  const poses = new Uint16Array(mem, engine.ants(), stats[0] * 4);
  previous = reset ? poses.slice() : current;
  current = poses.slice();
  // Dense rows move on death. Follow the same generational entity ID
  // through compaction and stop when the slot is reused.
  if (trackedKey !== null) {
    if (tracked >= stats[0] || engine.identity(tracked) !== trackedKey) {
      const slot = Number(trackedKey & 0xffffffffn);
      let found = -1;
      for (let i = 0; i < stats[0]; i++)
        if (current[i * 4 + 2] === slot && engine.identity(i) === trackedKey) {
          found = i;
          break;
        }
      selectWorker(found);
      if (found < 0) toast("The worker you were following has died.");
    }
    if (tracked >= 0) showCondition(mem);
  }
  terrain = new Uint8Array(mem, engine.terrain(), gridW * gridH);
  food = new Uint16Array(mem, engine.stock(), gridW * gridH);
  scent = new Uint16Array(mem, engine.trail(), gridW * gridH);
  clock = Number(engine.tick());
  const count = engine.roomCount();
  debris = new Uint8Array(mem, engine.debris(), count);
  pools = new Uint8Array(mem, engine.pools(), count);
  occupancy = new Uint32Array(mem, engine.contents(), count * 4);
  // A slump moves soil without changing the total deposited.
  const slumped = pileSlope > stats[42];
  pileSlope = stats[42];
  if (reset || slumped || (!surface && excavated !== stats[17])) {
    excavated = stats[17];
    const nodes = new Int16Array(mem, engine.layout(), count * 7);
    layout = Array.from({ length: count }, (_, i) =>
      Array.from(nodes.slice(i * 7, i * 7 + 7)),
    );
    rebuild();
  }
  addSoil();
  $("time").textContent =
    (playing ? "Tick " : "Paused · ") + clock.toLocaleString("en-US");
  $("workers").textContent = stats[0].toLocaleString("en-US");
  $("brood").textContent = stats[2];
  updateFood();
}
function updateFood() {
  $("foodLabel").textContent = surface ? "Surface food" : "Stored food";
  $("food").textContent = stats[surface ? 3 : 4].toLocaleString("en-US");
  $("top").classList.toggle("depleted", stats[3] === 0);
  $("top").title =
    stats[3] === 0
      ? "Out of surface food · Select + Food to replenish"
      : "Observe the surface";
}
function project() {
  const a = (angle * Math.PI) / 180,
    cos = Math.cos(a),
    sin = Math.sin(a);
  rooms = layout.map(([x, d, z, parent, percent, kind, peer], id) => {
    const growth = Math.sqrt(percent / 100);
    const rx = [0, 0, 1, 1.42, 1.44, 1.93, 1.13][kind] * sx * growth;
    const ry = [0, 0, 0.55, 0.75, 0.73, 1, 0.57][kind] * sy * growth;
    return {
      id,
      parent,
      peer,
      growth,
      kind,
      x: worldW / 2 + (x * cos + z * sin + 0.115 * Math.sin(id * 1.533)) * sx,
      y: lip + (d + 0.1 * Math.sin(id * 2.43)) * sy,
      z: z * cos - x * sin,
      rx,
      ry,
    };
  });
  rooms[0].y -= unit * 7;
}
function rebuild() {
  positionsDirty = true;
  if (!engine || !terrain) return;
  const w = worldW,
    h = worldH;
  b.setTransform(dpr, 0, 0, dpr, 0, 0);
  deposited = 0;
  painted = new Uint16Array(spoil.length);
  if (surface) {
    drawMeadow(b, w, h);
    addSoil();
    return;
  }
  lip = clamp(h * 0.175, 82, 154);
  // Keep a new colony large. Expand the view only as the lowest tunnel
  // needs the room, independently of rotation and visible slice.
  const extent = Math.max(33, stats[11] + 2);
  const spacing = Math.max(1, h - lip - 69) / extent;
  const scaleX = Math.min(w / 71, (h - lip) / 26, spacing * 1.5);
  if (zoom > 1 && sy && !backgroundDirty && spacing !== sy) {
    const midX = worldW / 2,
      midY = worldH / 2;
    pan(
      midX - zoom * midX - ((midX - panX - zoom * midX) * scaleX) / sx,
      midY - zoom * lip - ((midY - panY - zoom * lip) * spacing) / sy,
    );
  }
  sx = scaleX;
  sy = spacing;
  unit = clamp(Math.min(sx / 13, sy / 13), 0.12, 1.65);
  project();
  if (backgroundDirty) {
    earth.width = base.width;
    earth.height = base.height;
    const ec = earth.getContext("2d");
    ec.scale(dpr, dpr);
    landscape(
      ec,
      w,
      h,
      lip,
      clamp(Math.min(w / 71, (h - lip - 69) / 33) / 13, 0.5, 1.65),
    );
    backgroundDirty = false;
  }
  b.drawImage(earth, 0, 0, w, h);
  // Clip tunnel polylines at the two faces of the rotating slab.
  const visible = [];
  function segment(n, a) {
    const dz = n.z - a.z;
    if ((a.z > depth && n.z > depth) || (a.z < -depth && n.z < -depth)) return;
    const clip = (p) => {
      if (Math.abs(p.z) <= depth) return p;
      const t = (Math.sign(p.z) * depth - a.z) / dz;
      return { x: a.x + (n.x - a.x) * t, y: a.y + (n.y - a.y) * t };
    };
    visible.push({
      ...n,
      path: [clip(a), clip(n)],
      kind: Math.abs(n.z) <= depth ? n.kind : 1,
    });
  }
  visible.push(rooms[0]);
  for (const n of rooms.slice(1)) {
    segment(n, rooms[n.parent]);
    if (n.peer && n.peer < n.id) segment(n, rooms[n.peer]);
  }
  gallery(b, visible, unit);
  addSoil();
}
// Project the same stored surface heights in either view. Between
// slumps or terrain edits the pile can only grow. Draw new loads.
function addSoil() {
  if (deposited === stats[5]) return;
  deposited = stats[5];
  const a = (angle * Math.PI) / 180;
  for (let i = 0; i < spoil.length; i++) {
    if (painted[i] === spoil[i]) continue;
    const x = i % gridW,
      y = Math.floor(i / gridW);
    const dx = x - (entry % gridW),
      dz = y - Math.floor(entry / gridW);
    const side = dx * Math.cos(a) + dz * Math.sin(a);
    if (!surface && Math.abs(dz * Math.cos(a) - dx * Math.sin(a)) > depth)
      continue;
    for (let k = painted[i]; k < spoil[i]; k++) {
      const r = stream(i * 179797 + k * 24);
      for (let j = 0; j < 7; j++) {
        const color = ["#825f38", "#ba9760", "#886638", "#ceb080"][
          Math.floor(r() * 4)
        ];
        if (surface) {
          pebble(
            b,
            board.x + (x + 0.1 + 0.8 * r()) * board.s,
            board.y + (y + 0.1 + 0.8 * r()) * board.s,
            board.s * (0.14 + r() * 0.21),
            color,
            r,
          );
        } else {
          pebble(
            b,
            worldW / 2 + (side + r() - 0.5) * sx,
            lip - (3 + 2 * k + r() * 5) * unit,
            unit * (1.5 + r() * 2.2),
            color,
            r,
          );
        }
      }
    }
    painted[i] = spoil[i];
  }
}
function resize() {
  backgroundDirty = true;
  const rect = canvas.getBoundingClientRect();
  worldW = Math.max(1, rect.width);
  worldH = Math.max(1, rect.height);
  dpr = Math.min(devicePixelRatio, 2);
  canvas.width = base.width = Math.round(worldW * dpr);
  canvas.height = base.height = Math.round(worldH * dpr);
  c.setTransform(dpr, 0, 0, dpr, 0, 0);
  pan(panX, panY);
  rebuild();
}
function drawMeadow(ctx, w, h) {
  const r = stream(91);
  const scale = Math.min((w - 18) / gridW, Math.max(1, h - 190) / gridH);
  board = {
    s: scale,
    x: (w - gridW * scale) / 2,
    y: (h - gridH * scale) / 2 + 6,
  };
  const { s, x, y } = board;
  ctx.fillStyle = gradient(ctx, 0, h, "#34573e", "#1e342b");
  ctx.fillRect(0, 0, w, h);
  ctx.save();
  ctx.translate(x, y);
  ctx.scale(s, s);
  ctx.fillStyle = gradient(ctx, 0, gridH, "#81825b", "#998762", "#7a7450");
  ctx.fillRect(0, 0, gridW, gridH);
  for (let i = 0; i < 22000; i++) {
    oval(
      ctx,
      r() * gridW,
      r() * gridH,
      0.05 + r() * 0.45,
      0.12,
      i % 2 ? "#d4b98945" : "#3d311e55",
      r() * 3,
    );
  }
  for (let i = 0; i < terrain.length; i++) {
    const px = i % gridW,
      py = Math.floor(i / gridW);
    if (terrain[i] === 2) {
      ctx.fillStyle = "#577477";
      ctx.fillRect(px, py, 1.06, 1.06);
      if (r() < 0.24) oval(ctx, px + 0.5, py + 0.5, 0.67, 0.08, "#98cac2");
    }
  }
  const nx = (entry % gridW) + 0.5,
    ny = Math.floor(entry / gridW) + 0.5;
  oval(ctx, nx, ny, 1.25, 1, "#33221b");
  ctx.restore();
  grain(ctx, w, h, r, 0.4);
}
function surfaceOverlay() {
  const { s, x, y } = board;
  c.save();
  c.translate(x, y);
  c.scale(s, s);
  // Clip the surface overlay to the viewport when inspecting a small region.
  const left = Math.max(0, Math.floor((-panX / zoom - x) / s) - 1),
    right = Math.min(gridW, Math.ceil(((worldW - panX) / zoom - x) / s) + 1),
    top = Math.max(0, Math.floor((-panY / zoom - y) / s) - 1),
    bottom = Math.min(gridH, Math.ceil(((worldH - panY) / zoom - y) / s) + 1);
  for (let row = top; row < bottom; row++)
    for (let i = row * gridW + left; i < row * gridW + right; i++) {
      const px = (i % gridW) + 0.5,
        py = Math.floor(i / gridW) + 0.5;
      if (terrain[i] === 1) {
        // Static ground texture never depends on the presence of a wall.
        c.fillStyle = "#413e35";
        c.fillRect(px - 0.51, py - 0.51, 1.02, 1.02);
        c.fillStyle = "#b3a894";
        if (i < gridW || terrain[i - gridW] !== 1)
          c.fillRect(px - 0.5, py - 0.5, 1, 0.15);
        if (i % gridW === 0 || terrain[i - 1] !== 1)
          c.fillRect(px - 0.5, py - 0.5, 0.12, 1);
        continue;
      }
      if (trails && scent[i] > 20) {
        c.fillStyle =
          "rgba(147,255,241," + Math.min(0.87, scent[i] / 8000) + ")";
        c.fillRect(px - 0.52, py - 0.52, 1.04, 1.04);
      }
      if (food[i]) {
        const size = Math.min(0.61, 0.27 + food[i] / 110);
        oval(c, px, py, size, size * 0.82, "#805123");
        oval(c, px, py - 0.09, size * 0.85, size * 0.74, "#edd194", i);
      }
    }
  if (pointer !== null && tool !== 4) {
    c.strokeStyle = "white";
    c.lineWidth = 2 / (s * Math.max(zoom, 1));
    c.beginPath();
    c.arc(
      (pointer % gridW) + 0.5,
      Math.floor(pointer / gridW) + 0.5,
      tool === 0 || tool === 3 ? 2.45 : 0.68,
      0,
      tau,
    );
    c.stroke();
  }
  c.restore();
}
function contents() {
  for (const n of rooms) {
    if (Math.abs(n.z) > depth) continue;
    const { x, y, rx, ry, id } = n,
      r = stream(id * 349);
    if (pools[id]) {
      const level = pools[id] / 100;
      const halfWidth = Math.max(rx * 0.85, 4 * unit);
      const halfHeight = Math.max(ry * 0.8, 3 * unit);
      const waterline = y + halfHeight * (1 - 1.85 * level);
      c.save();
      c.beginPath();
      c.ellipse(x, y, halfWidth, halfHeight, 0, 0, tau);
      c.clip();
      c.fillStyle = "#518a91cc";
      c.fillRect(x - halfWidth, waterline, halfWidth * 2, halfHeight * 2);
      c.fillStyle = "#c6ede2";
      c.fillRect(x - halfWidth, waterline, halfWidth * 2, unit * 0.9);
      c.restore();
    }
    if (n.kind === 3 || n.kind === 5) {
      const amount = occupancy[id * 4];
      for (let i = 0; i < Math.min(25, amount); i++) {
        const dx = (r() - 0.5) * 1.35;
        oval(
          c,
          x + dx * rx,
          y + ry * (0.6 - dx * dx - r() * 0.65),
          unit * (1.4 + r()),
          unit * 1.3,
          ["#e1c687", "#815438", "#b88541", "#ddc49a"][i % 4],
          r() * 3,
        );
      }
    }
    if (
      occupancy[id * 4 + 1] + occupancy[id * 4 + 2] + occupancy[id * 4 + 3] >
      0
    ) {
      let pos = 0;
      for (let stage = 0; stage < 3; stage++)
        for (let j = 0; j < occupancy[id * 4 + 1 + stage]; j++) {
          const count =
            occupancy[id * 4 + 1] +
            occupancy[id * 4 + 2] +
            occupancy[id * 4 + 3];
          const phase = pos * 2.4,
            radius = Math.sqrt((pos++ + 0.5) / count);
          const dx = Math.cos(phase) * radius * rx * 0.8;
          const dy = Math.sin(phase) * radius * ry * 0.75;
          oval(
            c,
            x + dx,
            y + dy,
            unit * (2.1 + stage * 0.7),
            unit * (1.3 + stage * 0.3),
            ["#fff9e0", "#fff0bd", "#b66a2e"][stage],
            -0.5,
          );
        }
    }
  }
}
function drawQueen(f) {
  const next = pose(queen, 0);
  if (!next) return;
  const prev = pose(priorQueen, 0) || next;
  const dx = next.x - prev.x,
    dy = next.y - prev.y;
  if (family[0]) return;
  const facing =
    dx || dy ? Math.atan2(dy, dx) : stats[23] ? 0.06 : queen[3] ? -1.4 : 1.4;
  ant(
    c,
    prev.x + dx * f,
    prev.y + dy * f,
    facing,
    surface ? board.s * 1.8 : 20 * unit,
    queen[3] ? 2 : 0,
    true,
    dx || dy ? f * tau : 0,
  );
}
function annotations(occupied) {
  if (!labels) return;
  c.font = "600 12px system-ui";
  c.textAlign = "center";
  c.textBaseline = "middle";
  for (const n of rooms) {
    if (Math.abs(n.z) > depth || n.kind < 3 || n.growth < 1) continue;
    const text = [
      "",
      "",
      "",
      "Granary",
      "Nursery",
      "Queen chamber",
      "Rest chamber",
    ][n.kind];
    const w = c.measureText(text).width + 20;
    const x = clamp(n.x, w / 2 + 7, worldW - w / 2 - 7),
      y = n.y - n.ry - 25;
    if (
      occupied.some(
        (a) => Math.abs(a.x - x) < (a.w + w) / 2 + 5 && Math.abs(a.y - y) < 30,
      ) ||
      rooms.some(
        (m) =>
          m.id !== n.id &&
          m.kind > 1 &&
          Math.abs(m.z) <= depth &&
          Math.abs(m.x - x) < m.rx * 0.84 + w / 2 &&
          Math.abs(m.y - y) < m.ry + 9,
      )
    )
      continue;
    occupied.push({ x, y, w });
    line(c, "#fff3d1b3", 1, [
      [x, y + 11],
      [n.x, n.y - n.ry + 1],
    ]);
    oval(c, n.x, n.y - n.ry + 1, 2, 2, "#fff4d7");
    c.beginPath();
    c.roundRect(x - w / 2, y - 12, w, 24, 7);
    c.fillStyle = "#281d18d9";
    c.fill();
    c.fillStyle = "#fff3d5";
    c.fillText(text, x, y);
  }
}
function pose(arr, i) {
  const p = arr[i],
    room = arr[i + 1];
  if (room) {
    if (surface) return null;
    const n = rooms[room];
    if (arr === queen || arr === priorQueen) return n;
    // Keep each resting worker at a stable spot inside its chamber.
    if (n.kind > 1) {
      const phase = i * 0.599991;
      const radius = Math.sqrt(((i / 4) * 0.75487766) % 1) * 0.78;
      return {
        x: n.x + n.rx * radius * Math.cos(phase),
        y: n.y + n.ry * radius * Math.sin(phase),
        z: n.z,
      };
    }
    return n;
  }
  const x = p % gridW,
    y = Math.floor(p / gridW);
  if (surface)
    return {
      x: board.x + (x + 0.5) * board.s,
      y: board.y + (y + 0.5) * board.s,
      z: 0,
    };
  const dx = x - (entry % gridW),
    dz = y - Math.floor(entry / gridW);
  const a = (angle * Math.PI) / 180,
    z = dz * Math.cos(a) - dx * Math.sin(a);
  if (depth < 32 && Math.abs(z) > depth) return null;
  return {
    x: worldW / 2 + (dx * Math.cos(a) + dz * Math.sin(a)) * sx,
    y: lip - (6 + 2 * spoil[p]) * unit + z * 0.13 * unit,
    z,
  };
}
function showCondition(mem) {
  const [age, crop, water, fatigue] = new Uint16Array(
    mem,
    engine.vitals(tracked),
    4,
  );
  $("condition").textContent =
    "Age " +
    age.toLocaleString("en-US") +
    " ticks · Food " +
    crop +
    "% · Water " +
    water +
    "% · Fatigue " +
    fatigue +
    "%";
}
function selectWorker(index) {
  tracked = index;
  trackedKey = index < 0 ? null : engine.identity(index);
  if (index >= 0) {
    showFamily(false);
    showCondition(engine.memory.buffer);
  }
  $("tracker").hidden = index < 0;
}
function pick(e) {
  const rect = canvas.getBoundingClientRect();
  const x = (e.clientX - rect.left - panX) / zoom,
    y = (e.clientY - rect.top - panY) / zoom;
  const q = pose(queen, 0);
  if (
    q &&
    !family[0] &&
    Math.hypot(x - q.x, y - q.y) < Math.max(7 / zoom, unit * 9)
  ) {
    showFamily(true);
    return;
  }
  let best = 10 + 6 / zoom,
    id = -1;
  for (let i = 0; i < current.length / 4; i++) {
    const d = Math.hypot(x - hit[i * 2], y - hit[i * 2 + 1]);
    if (d < best) {
      id = i;
      best = d;
    }
  }
  selectWorker(id);
}
function projectWorkers() {
  const visibleDepth = surface || depth === 32 ? Infinity : depth;
  for (let i = 0, k = 0; i < current.length; i += 4, k += 5) {
    tracks[k] = NaN;
    const next = pose(current, i);
    if (!next || Math.abs(next.z) > visibleDepth) continue;
    const prior =
      i < previous.length && previous[i + 2] === current[i + 2]
        ? pose(previous, i)
        : null;
    const prev = prior && Math.abs(prior.z) <= visibleDepth ? prior : next;
    const dx = next.x - prev.x,
      dy = next.y - prev.y;
    const moving = Math.abs(dx) + Math.abs(dy) > 0.01;
    const j = i * 0.599991;
    const spread = surface
      ? board.s * 0.32
      : unit * (current[i + 1] ? 1.75 : 1.6);
    tracks[k] = prev.x + Math.cos(j) * spread;
    tracks[k + 1] = prev.y + Math.sin(j) * spread;
    tracks[k + 2] = dx;
    tracks[k + 3] = dy;
    tracks[k + 4] =
      Math.round(((moving ? Math.atan2(dy, dx) : j) * 32) / tau) & 31;
  }
  positionsDirty = false;
}
// Continue the landscape around the nest without repeating excavated
// passages. Surface tools stay bounded by the simulation grid.
let subsoil;
function drawContext() {
  const x = -panX / zoom,
    y = -panY / zoom,
    w = worldW / zoom,
    h = worldH / zoom;
  if (surface) {
    c.fillStyle = gradient(c, 0, worldH, "#34573e", "#1e342b");
    c.fillRect(x, y, w, h);
    return;
  }
  c.fillStyle = "#f8f8f4";
  c.fillRect(x, y, w, h);
  if (!subsoil) {
    const tile = document.createElement("canvas");
    tile.width = tile.height = 384;
    const ctx = tile.getContext("2d");
    ctx.fillStyle = "#c4a676";
    ctx.fillRect(0, 0, tile.width, tile.height);
    grain(ctx, tile.width, tile.height, stream(513), 0.34);
    subsoil = c.createPattern(tile, "repeat");
  }
  c.fillStyle = subsoil;
  c.fillRect(x, worldH - 1, w, h);
  const span = Math.ceil(-x / worldW);
  for (let j = -span; j <= span; j++)
    c.drawImage(earth, j * worldW, 0, worldW, worldH);
}
// Collapsed roofs obstruct the gallery between a node and its parent.
// Draw debris in the same rotating slab as the corresponding passage.
function drawFalls(occupied) {
  if (!stats[35]) return;
  for (let i = 1; i < rooms.length; i++) {
    if (!debris[i]) continue;
    const n = rooms[i],
      a = rooms[n.parent];
    if (Math.abs((n.z + a.z) / 2) > depth) continue;
    const x = (n.x + a.x) / 2,
      y = (n.y + a.y) / 2;
    const r = stream(7403 * i),
      u = Math.max(unit, 0.38);
    oval(c, x, y, 7 * u, 6 * u, "#694321");
    for (let j = 0; j < 18; j++) {
      const theta = j * 2.4;
      const radius = Math.sqrt((j + 0.5) / 18) * 5.5 * u;
      pebble(
        c,
        x + Math.cos(theta) * radius,
        y + Math.sin(theta) * radius,
        (1.6 + r() * 1.5) * u,
        ["#aa713c", "#cc9a57", "#88562e", "#dfb773"][j % 4],
        r,
      );
    }
    if (
      labels &&
      !occupied.some(
        (a) => Math.abs(a.x - x) < 66 && Math.abs(a.y - (y - 20)) < 23,
      )
    ) {
      occupied.push({ x, y: y - 20, w: 60 });
      c.font = "600 12px system-ui";
      c.textAlign = "center";
      c.fillStyle = "#412b17";
      c.fillRect(x - 30, y - 29, 60, 17);
      c.fillStyle = "#fff4db";
      c.fillText("Blocked", x, y - 16);
    }
  }
}
function paint(f) {
  if (positionsDirty) projectWorkers();
  if (tracked >= 0 && zoom > 1 && Number.isFinite(tracks[5 * tracked])) {
    const k = tracked * 5;
    pan(
      worldW / 2 - zoom * (tracks[k] + f * tracks[k + 2]),
      worldH / 2 - zoom * (tracks[k + 1] + f * tracks[k + 3]),
    );
  }
  c.save();
  c.translate(panX, panY);
  c.scale(zoom, zoom);
  if (zoom < 1) drawContext();
  c.drawImage(base, 0, 0, worldW, worldH);
  if (surface) surfaceOverlay();
  else contents();
  const scale = clamp(Math.pow(300 / stats[0], 0.32), 0.36, 1.08);
  const width = surface
    ? Math.max(3, Math.min(13, board.s * 1.23) * scale)
    : Math.max(4, unit * 12 * scale);
  for (let i = 0, k = 0; i < current.length; i += 4, k += 5) {
    hit[i / 2] = NaN;
    if (!Number.isFinite(tracks[k])) continue;
    const dx = tracks[k + 2],
      dy = tracks[k + 3];
    const x = tracks[k] + dx * f,
      y = tracks[k + 1] + dy * f;
    hit[i / 2] = x;
    hit[i / 2 + 1] = y;
    if (
      (x + width) * zoom + panX < 0 ||
      (x - width) * zoom + panX > worldW ||
      (y + width) * zoom + panY < 0 ||
      (y - width) * zoom + panY > worldH
    )
      continue;
    const stride = dx || dy ? (Math.floor(f * 4) + i / 4) & 3 : 0;
    const row = stride + (current[i + 3] & 16 ? 8 : (current[i + 3] & 1) * 4);
    const size = current[i + 3] & 512 ? width * 0.78 : width;
    c.drawImage(
      atlas,
      tracks[k + 4] * 48,
      row * 48,
      48,
      48,
      x - size / 2,
      y - size / 2,
      size,
      size,
    );
  }
  drawQueen(f);
  if (!surface) {
    const occupied = [];
    drawFalls(occupied);
    annotations(occupied);
  }
  if (tracked >= 0) {
    const i = tracked * 4,
      indoor = current[i + 1] !== 0,
      flags = current[i + 3];
    const x = hit[tracked * 2],
      y = hit[tracked * 2 + 1];
    const visible =
      Number.isFinite(x) && x * zoom + panX >= 0 && x * zoom + panX <= worldW;
    const activity =
      flags & 1024
        ? "Clearing a collapse"
        : flags & 2048
          ? "Waiting at a collapse"
          : flags & 256
            ? "Sharing food"
            : flags & 128
              ? "Resting"
              : flags & 16
                ? "Carrying soil"
                : flags & 8
                  ? "Excavating"
                  : flags & 1
                    ? indoor
                      ? "Storing food"
                      : "Returning with food"
                    : flags & 2
                      ? "Nest attendant"
                      : indoor
                        ? "Heading outside"
                        : flags & 32
                          ? "Returning empty"
                          : flags & 64
                            ? "Revisiting a food patch"
                            : "Foraging";
    const location = visible
      ? ""
      : surface
        ? " · Below ground"
        : " · Outside slice";
    const text =
      (flags & 512 ? "Nanitic " : "Worker ") +
      (current[i + 2] + 1) +
      " · " +
      activity +
      location;
    if ($("who").textContent !== text) $("who").textContent = text;
    if (visible) {
      c.beginPath();
      c.arc(x, y, Math.max(8 / zoom, unit * 12), 0, tau);
      c.lineWidth = 4 / zoom;
      c.strokeStyle = "#33220e";
      c.stroke();
      c.lineWidth = 2 / zoom;
      c.strokeStyle = "#fff496";
      c.stroke();
    }
  }
  c.restore();
}

function turn(value) {
  angle = value > 180 ? value - 360 : value < -180 ? value + 360 : value;
  $("angle").value = angle;
  $("zero").textContent = Math.round(angle) + "°";
  rebuild();
}
function mode(top) {
  surface = top;
  magnify(zoom < 1 ? zoom : 1);
  pointer = null;
  $("cut").setAttribute("aria-pressed", !top);
  $("top").setAttribute("aria-pressed", top);
  main.classList.toggle("surface", top);
  $("tools").hidden = !top;
  $("rotation").hidden = top;
  $("labels").setAttribute("aria-pressed", top ? trails : labels);
  $("layer").textContent = top ? "Scent trails" : "Labels";
  read(true);
}
function pause(value) {
  playing = !value;
  main.classList.toggle("paused", value);
  $("pause").innerHTML = icon(value ? "play" : "pause");
  $("pause").title = (value ? "Resume" : "Pause") + " (Space)";
  $("pause").setAttribute("aria-label", value ? "Resume" : "Pause");
  $("time").textContent =
    (playing ? "Tick " : "Paused · ") + clock.toLocaleString("en-US");
}
function stepOnce() {
  pause(true);
  check(engine.step());
  read(true);
  fraction = 0;
}
function cellAt(e) {
  const box = canvas.getBoundingClientRect();
  const x = Math.floor(
      ((e.clientX - box.left - panX) / zoom - board.x) / board.s,
    ),
    y = Math.floor(((e.clientY - box.top - panY) / zoom - board.y) / board.s);
  return x >= 0 && x < gridW && y >= 0 && y < gridH ? x + y * gridW : null;
}
function start(seed, n, warmup, layers = 1) {
  if (seed > 18446744073709551615n) throw Error("Seed is too large");
  check(engine.init(seed, n, layers));
  for (let i = 0; i < warmup; i++) check(engine.step());
  selectWorker(-1);
  fraction = 0;
  angle = 0;
  $("angle").value = 0;
  $("zero").textContent = "0°";
  magnify(1);
  mode(false);
  pause(false);
}
function climate() {
  const temp = +$("temperature").value,
    humidity = +$("humidity").value;
  $("tempText").textContent = temp + " °C";
  $("humidText").textContent = humidity + "%";
  const moisture = +$("moisture").value,
    compaction = +$("compaction").value;
  $("moistureText").textContent = moisture + "%";
  $("compactionText").textContent = compaction + "%";
  check(engine.soil(moisture, compaction));
  engine.stats();
  check(engine.climate(temp, humidity));
  engine.family();
  updateFamily();
}
function settings() {
  $("moisture").value = stats[36];
  $("compaction").value = stats[37];
  $("temperature").value = family[4];
  $("humidity").value = family[5];
  climate();
  $("observations").textContent =
    `Below ground ${stats[14]} · Carrying food ${stats[1]} · Outside food ${stats[3]}\n` +
    `Eggs ${stats[8]} · Larvae ${stats[9]} · Pupae ${stats[10]}\n` +
    `Deepest tunnel ${stats[11]} of ${stats[12]} cells below the surface\n` +
    `Tunnel connections ${stats[13]} · Shortcuts taken ${stats[33]}\n` +
    `Collapses ${stats[34]} · Blocked ${stats[35]} · Cleared ${stats[34] - stats[35]}\n` +
    `Water in tunnels ${stats[38]} · Inflow ${stats[39]} · Outflow ${stats[40]}\n` +
    `Debris slides ${stats[43]} · Delayed steps ${stats[41]}\n` +
    `Soil dug ${stats[17]} · Deposited ${stats[5]} · Carried ${stats[19]} · Loose ${stats[31]}\n` +
    `Hungry ${stats[24]} · Thirsty ${stats[25]} · Resting ${stats[26]}\n` +
    `Food exchanges ${stats[27]} · Stores opened ${stats[32]}\n` +
    `Deaths by age ${stats[28]}, starvation ${stats[29]}, dehydration ${stats[30]}`;
  $("layers").value = stats[16];
  $("layers").oninput();
  $("sensing").checked = Boolean(stats[15]);
  $("population").value = stats[7];
  $("seed").value = engine.seedValue().toString();
  $("decay").value = (stats[6] / 100).toFixed(2);
  $("panel").showModal();
}
function controls() {
  $("layers").oninput = () => {
    const d = +$("layers").value;
    $("extent").textContent = d + (d === 1 ? " layer" : " layers");
  };
  $("cut").onclick = () => mode(false);
  $("top").onclick = () => mode(true);
  $("left").onclick = () => turn(angle - 15);
  $("right").onclick = () => turn(angle + 15);
  $("zero").onclick = () => turn(0);
  $("angle").oninput = (e) => turn(+e.target.value);
  $("labels").onclick = () => {
    if (surface) trails = !trails;
    else labels = !labels;
    $("labels").setAttribute("aria-pressed", surface ? trails : labels);
  };
  $("step").onclick = stepOnce;
  $("pause").onclick = () => pause(playing);
  $("speed").onclick = () => {
    speed = speed === 4 ? 0.5 : speed * 2;
    $("speed").textContent = speed + "×";
  };
  $("inspect").onclick = () => showFamily($("family").hidden);
  $("dismiss").onclick = () => showFamily(false);
  $("moisture").oninput =
    $("compaction").oninput =
    $("temperature").oninput =
    $("humidity").oninput =
      climate;
  $("options").onclick = settings;
  $("queen").onclick = () => {
    $("population").value = 0;
    $("population").focus();
  };
  const loss = $("decay");
  function applyLoss() {
    if (!loss.reportValidity()) return false;
    const rate = Math.round(loss.valueAsNumber * 100);
    check(engine.decay(rate));
    engine.stats();
    loss.value = (rate / 100).toFixed(2);
    return true;
  }
  loss.onchange = applyLoss;
  loss.onkeydown = (e) => {
    if (e.key === "Enter") {
      e.preventDefault();
      if (applyLoss()) loss.blur();
    }
  };
  $("close").onclick = () => {
    if (applyLoss()) $("panel").close();
  };
  $("new").onsubmit = (e) => {
    e.preventDefault();
    try {
      if (!applyLoss()) return;
      start(
        BigInt($("seed").value),
        +$("population").value,
        0,
        +$("layers").value,
      );
      climate();
      applyLoss();
      engine.sensing($("sensing").checked);
      read();
      $("panel").close();
    } catch (e) {
      $("observations").textContent = e.message;
    }
  };
  $("release").onclick = () => selectWorker(-1);
  $("sensing").onchange = (e) => {
    engine.sensing(e.target.checked);
    read();
  };
  $("slice").oninput = (e) => {
    depth = +e.target.value;
    $("depth").textContent =
      depth === 32 ? "Whole nest" : "±" + depth + " cells";
    rebuild();
  };
  $("save").onclick = () => {
    if (!applyLoss()) return;
    try {
      const len = check(engine.save());
      const url = URL.createObjectURL(
        new Blob([
          new Uint8Array(engine.memory.buffer, engine.transfer(), len),
        ]),
      );
      const a = document.createElement("a");
      a.href = url;
      a.download = "colony-" + clock + ".ants";
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 5000);
    } catch (e) {
      $("observations").textContent = e.message;
    } finally {
      read(true);
    }
  };
  $("open").onclick = () => $("file").click();
  $("file").onchange = async (e) => {
    const file = e.target.files[0];
    if (!file) return;
    try {
      if (file.size > engine.capacity()) throw Error("File too large");
      const data = await file.arrayBuffer();
      new Uint8Array(engine.memory.buffer, engine.transfer(), file.size).set(
        new Uint8Array(data),
      );
      check(engine.load(file.size));
      selectWorker(-1);
      fraction = 0;
      $("panel").close();
      magnify(1);
      playing = false;
      toast("Colony loaded");
    } catch (e) {
      $("observations").textContent =
        "Could not load colony (" + e.message + ").";
    } finally {
      e.target.value = "";
      read(true);
      pause(!playing);
    }
  };
  for (const el of document.querySelectorAll("[data-tool]"))
    el.onclick = () => {
      tool = Number(el.dataset.tool);
      if (tool !== 4) selectWorker(-1);
      hint();
      for (const item of document.querySelectorAll("[data-tool]"))
        item.setAttribute("aria-pressed", item === el);
    };
  $("in").onclick = () => magnify(zoom * 1.5);
  $("out").onclick = () => magnify(zoom / 1.5);
  $("fit").onclick = () => magnify(1);
  canvas.addEventListener(
    "wheel",
    (e) => {
      if (e.ctrlKey || e.metaKey) return;
      e.preventDefault();
      const rect = canvas.getBoundingClientRect();
      magnify(
        zoom * Math.exp(-e.deltaY * (e.deltaMode ? 0.04 : 0.002)),
        e.clientX - rect.left,
        e.clientY - rect.top,
      );
      pointer = surface ? cellAt(e) : null;
    },
    { passive: false },
  );
  function paintWall(e) {
    const p = cellAt(e),
      last = drag.last;
    pointer = drag.last = p;
    if (p === null || p === last) return;
    const cells = new Uint16Array(
      engine.memory.buffer,
      engine.brush(),
      gridW + gridH,
    );
    let x = (last ?? p) % gridW,
      y = Math.floor((last ?? p) / gridW),
      count = 0;
    const dx = (p % gridW) - x,
      dy = Math.floor(p / gridW) - y;
    // Traverse every crossed grid boundary. Four-connected strokes prevent
    // pinholes even when the pointer jumps diagonally between events.
    if (last === null) cells[count++] = p;
    let ix = 0,
      iy = 0;
    while (ix < Math.abs(dx) || iy < Math.abs(dy)) {
      const delta = (2 * ix + 1) * Math.abs(dy) - (2 * iy + 1) * Math.abs(dx);
      if (delta < 0 || (delta === 0 && dx > 0)) {
        x += Math.sign(dx);
        ix++;
      } else {
        y += Math.sign(dy);
        iy++;
      }
      cells[count++] = y * gridW + x;
    }
    try {
      const changed = check(engine.walls(count, tool === 2));
      // Only clearing a wall can move the soil mound. Preserve camera
      // and interpolation even when that cached layer must be replaced.
      if (changed && tool === 2 && painted.some((v, i) => v !== spoil[i]))
        rebuild();
    } catch (error) {
      toast(error.message);
    }
  }
  canvas.onpointerdown = (e) => {
    if (e.button !== 0 || !e.isPrimary) return;
    drag = { x: e.clientX, y: e.clientY, panX, panY, angle, moved: false };
    canvas.setPointerCapture(e.pointerId);
    if (surface && (tool === 1 || tool === 2)) {
      drag.wall = true;
      drag.last = null;
      paintWall(e);
    }
  };
  canvas.onpointermove = (e) => {
    if (!e.isPrimary) return;
    if (drag?.wall) return paintWall(e);
    if (drag) {
      const dx = e.clientX - drag.x,
        dy = e.clientY - drag.y;
      if (Math.hypot(dx, dy) >= 4) drag.moved = true;
      if (drag.moved) {
        if (zoom > 1) {
          selectWorker(-1);
          pan(drag.panX + dx, drag.panY + dy);
        } else if (!surface) turn((drag.angle + (360 * dx) / worldW) % 360);
      }
    }
    if (surface) pointer = cellAt(e);
  };
  canvas.onpointerleave = () => (pointer = null);
  canvas.onpointerup = (e) => {
    if (!e.isPrimary || !drag) return;
    if (drag.wall) {
      paintWall(e);
      drag = null;
      return;
    }
    const tap = !drag.moved;
    drag = null;
    if (!tap) return;
    if (!surface || tool === 4) {
      pick(e);
      return;
    }
    pointer = cellAt(e);
    if (pointer === null) return;
    try {
      check(engine.change(tool, pointer));
      engine.stats();
      updateFood();
    } catch (e) {
      toast(e.message);
    }
  };
  canvas.onpointercancel = canvas.onlostpointercapture = (e) => {
    if (e.isPrimary) drag = null;
  };
  window.addEventListener("keydown", (e) => {
    if (
      $("panel").open ||
      e.ctrlKey ||
      e.metaKey ||
      e.altKey ||
      e.target.matches("input")
    )
      return;
    if (e.key === "Escape") {
      selectWorker(-1);
      showFamily(false);
    }
    if (e.key === " " && !e.repeat && e.target.tagName !== "BUTTON") {
      e.preventDefault();
      pause(playing);
    }
    if (e.key === "+" || e.key === "=") magnify(zoom * 1.5);
    if (e.key === "-") magnify(zoom / 1.5);
    if (e.key === "Home") magnify(1);
    if (e.key === ".") stepOnce();
    if (!surface && e.key === "ArrowLeft") turn(angle - 5);
    if (!surface && e.key === "ArrowRight") turn(angle + 5);
  });
}
function frame(time) {
  const elapsed = clamp(time - lastTime, 0, 150);
  lastTime = time;
  if (!$("panel").open && playing) {
    fraction += (elapsed * speed * engine.frequency()) / 1000;
    while (fraction >= 1) {
      check(engine.step());
      if (fraction < 3) read();
      fraction--;
    }
  }
  paint(playing ? fraction : 1);
  requestAnimationFrame(frame);
}
async function boot() {
  const bytes = Uint8Array.from(atob($("wasm").textContent), (c) =>
    c.charCodeAt(0),
  );
  engine = (await WebAssembly.instantiate(bytes)).instance.exports;
  gridW = engine.width();
  gridH = engine.height();
  entry = engine.entrance();
  resize();
  start(7n, 360, 1320);
  controls();
  new ResizeObserver(resize).observe(canvas);
  requestAnimationFrame((time) => {
    lastTime = time;
    frame(time);
  });
}
boot().catch((e) => {
  toast(e.message);
  console.error(e);
});
