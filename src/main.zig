const std = @import("std");
const geo = @import("geonomos");
const sim = @import("colony.zig");

const usage = "ants [--ants 180] [--depth 1] [--seed 42] [--ticks 600] [--threads 1] [--sensing on|off] [--decay 1.00] [--temperature 25] [--humidity 80] [--moisture 45] [--compaction 60] [--save FILE] [--load FILE]\n";

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var count: ?usize = null;
    var depth: ?u8 = null;
    var seed: ?u64 = null;
    var sensing: ?bool = null;
    var temperature: ?u8 = null;
    var moisture: ?u8 = null;
    var compaction: ?u8 = null;
    var humidity: ?u8 = null;
    var decay: ?u16 = null;
    var threads: u8 = 1;
    var ticks: u32 = 600;
    var save: ?[]const u8 = null;
    var load: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        const opt = args[i];
        const eql = std.mem.eql;
        if (eql(u8, opt, "--help")) return std.debug.print(usage, .{});
        if (i + 1 >= args.len) return error.MissingValue;
        const val = args[i + 1];
        if (eql(u8, opt, "--depth")) {
            depth = try std.fmt.parseInt(u8, val, 10);
        } else if (eql(u8, opt, "--sensing")) {
            sensing = if (eql(u8, val, "on")) true else if (eql(u8, val, "off")) false else return error.InvalidSensing;
        } else if (eql(u8, opt, "--temperature")) {
            temperature = try std.fmt.parseInt(u8, val, 10);
        } else if (eql(u8, opt, "--humidity")) {
            humidity = try std.fmt.parseInt(u8, val, 10);
        } else if (eql(u8, opt, "--moisture")) {
            moisture = try std.fmt.parseInt(u8, val, 10);
        } else if (eql(u8, opt, "--compaction")) {
            compaction = try std.fmt.parseInt(u8, val, 10);
        } else if (eql(u8, opt, "--decay")) {
            decay = try sim.land.parseDecay(val);
        } else if (eql(u8, opt, "--ants")) {
            count = try std.fmt.parseInt(usize, val, 10);
        } else if (eql(u8, opt, "--ticks")) {
            ticks = try std.fmt.parseInt(u32, val, 10);
        } else if (eql(u8, opt, "--seed")) {
            seed = try std.fmt.parseInt(u64, val, 10);
        } else if (eql(u8, opt, "--threads")) {
            threads = try std.fmt.parseInt(u8, val, 10);
        } else if (eql(u8, opt, "--save")) {
            save = val;
        } else if (eql(u8, opt, "--load")) {
            load = val;
        } else return error.UnknownArgument;
    }
    if (load != null and (seed != null or count != null or depth != null)) return error.ConflictingOptions;
    if (threads == 0 or threads > 64) return error.InvalidWorkerCount;
    const dir = std.Io.Dir.cwd();
    const g = if (load) |path| game: {
        const data = try dir.readFileAlloc(init.io, path, a, .limited(sim.limits.bytes));
        defer a.free(data);
        break :game try sim.Game.load(a, data);
    } else try sim.Game.create(a, seed orelse 42, count orelse 180, depth orelse sim.nest.default_depth);
    defer g.destroy();
    const family = &g.world.state.family;
    const soil = &g.world.state.stability;
    if (moisture) |value| soil.ground.moisture = value;
    if (compaction) |value| soil.ground.compaction = value;
    if (soil.ground.moisture > 100 or soil.ground.compaction > 100) return error.InvalidSoil;
    if (temperature) |t| family.climate.temperature = t;
    if (humidity) |h| family.climate.humidity = h;
    if (!family.climate.valid()) return error.InvalidClimate;
    if (sensing) |enabled| g.world.state.sensing = enabled;
    if (decay) |value| {
        g.world.state.decay = value;
    }
    for (0..ticks) |_| {
        if (threads == 1) try g.step() else try g.parallelStep(init.io, threads);
    }
    try g.validate();
    const bytes = try g.save(a);
    defer a.free(bytes);
    if (save) |path| try geo.snapshot.replace(dir, init.io, path, bytes);
    const t = g.totals();
    const w = &g.world;
    const stages = family.stages();
    std.debug.print("Tick {d} | workers {d} | brood {d} | carrying {d} | delivered {d} | stores {d} | available {d} | dug {d} | deepest {d} | links {d} | crossings {d} | collapses {d} | blocked {d} | slides {d} | pooled {d} | inflow {d} | outflow {d} | delays {d}", .{ w.clock.tick, w.entities.count(), w.state.family.count, t.carrying, w.state.delivered, w.state.stored, t.available, w.state.site.excavated(), w.state.site.deepest(), w.state.links.count(), w.state.links.crossings, soil.total, soil.blocked, soil.shifts, soil.pooled(), soil.incoming, soil.outgoing, soil.delays });
    std.debug.print(" | deposited {d} | hauling {d} | loose {d} | opened {d} | exchanges {d} | deaths {d} | laid {d} | brood losses {d} | queen {s} | reserves {d} | eggs {d} | larvae {d} | pupae {d} | feedings {d} | CRC {x:0>8}\n", .{ t.deposited, t.hauling, t.loose, w.state.meals, w.state.exchanges, w.state.fatalities(), w.state.family.laid, w.state.family.losses(), @tagName(w.state.family.cause), family.energy, stages[0], stages[1], stages[2], family.feedings, std.hash.Crc32.hash(bytes) });
}

test {
    _ = @import("tests.zig");
}
