"use strict";
// Deterministic scenery uses its own stream. It never advances an ant.
function stream(seed) {
  return () => {
    seed = (Math.imul(1664525, seed) + 1013904223) >>> 0;
    return seed / 4294967296;
  };
}
const tau = 2 * Math.PI,
  clamp = (x, min, max) => Math.max(min, Math.min(max, x));
function oval(c, x, y, rx, ry, fill, rot = 0) {
  c.beginPath();
  c.ellipse(x, y, rx, ry, rot, 0, tau);
  c.fillStyle = fill;
  c.fill();
}
function gradient(c, y, h, ...colors) {
  const g = c.createLinearGradient(0, y, 0, y + h);
  colors.forEach((v, i) => g.addColorStop(i / (colors.length - 1), v));
  return g;
}
function line(c, color, width, points) {
  c.beginPath();
  for (const [x, y] of points) c.lineTo(x, y);
  c.lineCap = "round";
  c.lineJoin = "round";
  c.strokeStyle = color;
  c.lineWidth = width;
  c.stroke();
}
function pebble(c, x, y, r, fill, rng) {
  const a = rng() * 3;
  c.save();
  c.translate(x, y);
  c.rotate(a);
  c.scale(r, r * (0.35 + rng() * 0.5));
  c.beginPath();
  for (let i = 0; i < 8; i++) {
    const size = 0.75 + rng() * 0.35;
    c.lineTo(Math.cos((tau * i) / 8) * size, Math.sin((tau * i) / 8) * size);
  }
  c.closePath();
  c.fillStyle = fill;
  c.fill();
  c.restore();
}
// Static layers are rasterized once per resize. Combine several frequencies
// of mineral texture so the earth reads naturally even at large sizes.
function grain(ctx, w, h, r, amount) {
  const tile = document.createElement("canvas");
  tile.width = tile.height = 192;
  const t = tile.getContext("2d"),
    image = t.createImageData(192, 192);
  for (let i = 0; i < image.data.length; i += 4) {
    const v = r() * 255;
    image.data.set([v, v, v, 255], i);
  }
  t.putImageData(image, 0, 0);
  ctx.save();
  ctx.globalCompositeOperation = "soft-light";
  for (const size of [1, 2.5, 8, 26]) {
    ctx.globalAlpha = amount / size ** 0.32;
    for (let x = 0; x < w; x += 192 * size)
      for (let y = 0; y < h; y += 192 * size)
        ctx.drawImage(tile, x, y, 192 * size, 192 * size);
  }
  ctx.restore();
}
function landscape(c, w, h, lip, u) {
  const r = stream(328);
  c.fillStyle = "#f8f8f4";
  c.fillRect(0, 0, w, h);
  // Fine dry sand. Draw once, independent of camera orientation.
  c.save();
  c.beginPath();
  c.rect(0, lip, w, h - lip);
  c.clip();
  c.fillStyle = gradient(
    c,
    lip,
    h - lip,
    "#c1a471",
    "#d6b986",
    "#cdaf7e",
    "#c4a676",
  );
  c.fillRect(0, lip, w, h);
  grain(c, w, h, r, 0.34);
  for (let i = 0; i < (w * h) / 29; i++) {
    const x = r() * w,
      y = lip + r() * (h - lip);
    c.fillStyle = i % 2 ? "#fff2cc5b" : "#5b402943";
    c.fillRect(x, y, 1.4 * r(), 1.2 * r());
  }
  c.restore();
  for (let i = 0; i < w * 5; i++) {
    const x = r() * w,
      y = lip + u * (r() * 8 - 3);
    pebble(c, x, y, (0.3 + r() * 2) * u, i % 2 ? "#865f33a8" : "#b49254a8", r);
  }
  for (let i = 0; i < w * 7; i++) {
    const x = r() * w;
    const y =
      lip - u * (2 + r() * (6 + 3 * Math.sin(x / 45) + 2 * Math.sin(x / 13)));
    const tint = [
      "#617235",
      "#91a04b",
      "#738339",
      "#657934",
      "#9da449",
      "#465923",
    ][i % 6];
    oval(c, x, y, (0.5 + r() * 2.6) * u, (1 + r() * 2.6) * u, tint, r() * 3);
  }
  for (let j = 0; j < w / 4; j++) {
    const x = r() * w;
    line(c, r() > 0.5 ? "#85994a" : "#79853b", 0.8 * u, [
      [x, lip - 4 * u],
      [x + u * (r() - 0.5) * 7, lip - u * (6 + r() * 12)],
    ]);
  }
}
function gallery(c, rooms, u) {
  const byDepth = rooms.slice(1).sort((a, b) => a.z - b.z);
  for (const n of byDepth) {
    // One rough-edged stroke per excavated cell. Never connect unrelated
    // tunnels merely because their projections happen to cross.
    const r = stream(n.id * 176237);
    const [a, end] = n.path;
    const path = [
      [a.x, a.y],
      [
        (a.x + end.x) / 2 + (r() - 0.5) * u * 3.2,
        (a.y + end.y) / 2 + (r() - 0.5) * u * 3.2,
      ],
      [end.x, end.y],
    ];
    const radius = u * (5.5 + r() * 2.2);
    line(c, "#6b502b9a", radius + 1.8 * u, path);
    line(c, "#886339", radius, path);
    line(c, "#a77f4a", radius * 0.6, path);
    for (let j = 0; j < 21; j++) {
      const f = r();
      const x = a.x + (end.x - a.x) * f,
        y = a.y + (end.y - a.y) * f;
      c.fillStyle = j % 2 ? "#58432291" : "#eccb9590";
      c.fillRect(
        x + (r() - 0.5) * radius * 1.5,
        y + (r() - 0.5) * radius * 1.5,
        u * (r() + 0.55),
        u * (r() + 0.55),
      );
    }
  }
  for (const n of byDepth) {
    if (n.kind < 3) continue;
    const r = stream(n.id * 6487);
    const { x, y, rx, ry } = n;
    const path = new Path2D();
    for (let j = 0; j < 40; j++) {
      const a = (j * tau) / 40,
        k = 0.92 + 0.09 * Math.sin(a * 3 + n.id) + 0.15 * r();
      path.lineTo(x + rx * k * Math.cos(a), y + ry * k * Math.sin(a));
    }
    path.closePath();
    c.strokeStyle = "#62442195";
    c.lineWidth = 1.6 * u;
    c.stroke(path);
    c.fillStyle = gradient(c, y - ry, 2 * ry, "#70522e", "#a47c47", "#b48f5a");
    c.fill(path);
    c.save();
    c.clip(path);
    for (let j = 0; j < 90; j++) {
      c.fillStyle = j % 2 ? "#59412475" : "#ffe4b368";
      c.fillRect(x + rx * (r() * 2 - 1), y + ry * (r() * 2 - 1), u, u);
    }
    c.restore();
  }
}
function ant(c, x, y, angle, size, loaded = false, queen = false, phase = 0) {
  c.save();
  c.translate(x, y);
  c.rotate(angle);
  c.scale(size / 20, size / 20);
  const dark = "#201913";
  for (const side of [-1, 1]) {
    for (let i = -1; i <= 1; i++) {
      const gait = Math.sin(phase + side * 1.5 + i * Math.PI) * 1.3;
      line(c, dark, 0.88, [
        [i * 1.2, 0],
        [i * 2.5 + 1, side * 3.8],
        [i * 6 + gait - 1, side * (6 - i)],
        [i * 7 + gait - 1, side * (6.6 - i)],
      ]);
    }
    line(c, dark, 0.68, [
      [6, side],
      [10, side * 4],
      [14, side * 2.7],
    ]);
  }
  oval(c, -6, 0, queen ? 7 : 4.6, queen ? 4.2 : 3.2, "#17120e");
  oval(c, -1.8, 0, 2.2, 1.1, dark);
  oval(c, 1, 0, 2.8, queen ? 2.5 : 1.9, "#452417");
  oval(c, 6, 0, 2.9, 2.55, dark);
  oval(c, -6, -1.5, 2.3, 0.69, "#e8c49c69");
  oval(c, 5.7, -1.5, 1.3, 0.43, "#ebceaa66");
  if (queen)
    for (const dx of [-9, -6, -3])
      line(c, "#986549", 0.33, [
        [dx, -3.53],
        [dx + 0.6, 0],
        [dx, 3.53],
      ]);
  if (loaded === 2) {
    oval(c, 10, 0, 3, 2.8, "#b39978");
    oval(c, 9.8, 0, 2.5, 2.4, "#e3c586");
  } else if (loaded) {
    oval(c, 10, 0, 3.5, 2.4, "#684323");
    oval(c, 10, -0.4, 3.2, 2.1, "#ecd089", -0.6);
  }
  c.restore();
}
// Pre-render articulated gait phases, directions and both cargo states.
// Rendering a moving worker then costs one blit regardless of population.
function sprites() {
  const atlas = document.createElement("canvas"),
    a = atlas.getContext("2d");
  atlas.width = 32 * 48;
  atlas.height = 12 * 48;
  for (let d = 0; d < 32; d++)
    for (let i = 0; i < 12; i++) {
      ant(
        a,
        d * 48 + 24,
        i * 48 + 24,
        (d * tau) / 32,
        30,
        Math.floor(i / 4),
        false,
        ((i % 4) * tau) / 4,
      );
    }
  return atlas;
}
