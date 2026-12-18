// Exercise both save directions without a browser, server or npm dependencies.
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { execFileSync } from "node:child_process";
import assert from "node:assert/strict";

const dir = mkdtempSync(join(tmpdir(), "ants-"));
const { instance } = await WebAssembly.instantiate(
  readFileSync("zig-out/web/ants.wasm"),
);
const api = instance.exports;
function native(name, ...args) {
  const file = join(dir, name);
  execFileSync("zig-out/bin/ants", [...args.map(String), "--save", file], {
    stdio: "inherit",
  });
  return readFileSync(file);
}
function save() {
  const n = api.save();
  assert(n > 0);
  return Buffer.from(new Uint8Array(api.memory.buffer, api.transfer(), n));
}
function load(bytes) {
  new Uint8Array(api.memory.buffer, api.transfer(), bytes.length).set(bytes);
  return api.load(bytes.length);
}
function run(n) {
  for (let i = 0; i < n; i++) assert.equal(api.step(), 0);
}
try {
  const expected = native("ref", "--ticks", 600);
  const half = native("half", "--ticks", 311);
  assert.equal(api.init(42n, 180, 1), 0);
  run(311);
  assert(save().equals(half));
  assert.equal(load(half), 0);
  run(289);
  assert(save().equals(expected));
  const broken = Buffer.from(expected);
  broken[broken.length - 1] ^= 1;
  assert.equal(load(broken), -1);
  assert(save().equals(expected), "failed load mutated the colony");
  assert.equal(api.change(0, 0), 0);
  assert.equal(api.decay(0), -1);
  assert.equal(api.decay(2001), -1);
  assert.equal(api.decay(37), 0);
  api.sensing(false);
  writeFileSync(join(dir, "edited"), save());
  const edited = native(
    "resumed",
    "--load",
    join(dir, "edited"),
    "--ticks",
    240,
    "--threads",
    4,
  );
  run(240);
  assert(save().equals(edited));
  for (const [workers, depth, ticks] of [
    [0, 1, 24],
    [0, 11, 630],
    [3000, 41, 480],
    [180, 11, 7000],
  ]) {
    const reference = native(
      "deep",
      "--ants",
      workers,
      "--depth",
      depth,
      "--ticks",
      ticks,
    );
    assert.equal(api.init(42n, workers, depth), 0);
    run(ticks);
    assert(save().equals(reference));
    assert.equal(load(reference), 0);
  }
  for (const [temperature, humidity] of [
    [12, 80],
    [29, 88],
    [25, 35],
    [38, 70],
  ]) {
    const reference = native(
      "climate",
      "--load",
      join(dir, "half"),
      "--temperature",
      temperature,
      "--humidity",
      humidity,
      "--ticks",
      420,
    );
    assert.equal(load(half), 0);
    assert.equal(api.climate(temperature, humidity), 0);
    run(420);
    assert(save().equals(reference));
    assert.equal(load(reference), 0);
  }
  for (const [value, rate] of [
    ["0.01", 1],
    ["0.37", 37],
    ["1.00", 100],
    ["2.5", 250],
    ["20", 2000],
  ]) {
    const reference = native(
      "percentage",
      "--load",
      join(dir, "half"),
      "--decay",
      value,
      "--ticks",
      120,
    );
    assert.equal(load(half), 0);
    assert.equal(api.decay(rate), 0);
    run(120);
    assert(save().equals(reference));
  }
  assert.equal(api.init(7n, 360, 1), 0);
  assert.equal(api.soil(100, 101), -1);
  assert.equal(api.soil(100, 0), 0);
  run(2200);
  const collapse = native(
    "collapse",
    "--seed",
    7,
    "--ants",
    360,
    "--moisture",
    100,
    "--compaction",
    0,
    "--ticks",
    2200,
  );
  const stats = new Uint32Array(api.memory.buffer, api.stats(), 44);
  assert(stats[34] > 0 && stats[38] > 0 && stats[43] > 0);
  assert.equal(stats[17] + stats[34], stats[5] + stats[19] + stats[31] + stats[35]);
  assert(save().equals(collapse));
  assert.equal(load(collapse), 0);
  run(300);
  assert(
    save().equals(
      native("repair", "--load", join(dir, "collapse"), "--ticks", 300),
    ),
  );
  const stress = native(
    "many",
    "--ants",
    10000,
    "--ticks",
    600,
    "--threads",
    4,
  );
  assert.equal(api.init(42n, 10000, 1), 0);
  run(600);
  assert(save().equals(stress));
  console.log(
    "Native and WebAssembly runs match, including edits, reloads and 10,000 workers.",
  );
} finally {
  rmSync(dir, { recursive: true, force: true });
}
