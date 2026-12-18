//! Thin WebAssembly host. All mutable colony state and time steps live in Zig.
const std = @import("std");
const sim = @import("colony.zig");
const a = std.heap.wasm_allocator;
var current: ?*sim.Game = null;
var buffer: [sim.limits.bytes]u8 = undefined;
var poses: [sim.max_ants][4]u16 = undefined;
var rooms: [sim.nest.capacity][7]i16 = undefined;
var usage: [sim.nest.capacity][4]u32 = undefined;
var counts: [44]u32 = undefined;
var message: [:0]const u8 = "";

fn fail(e: anyerror) i32 {
    message = @errorName(e);
    return -1;
}
fn replace(g: *sim.Game) i32 {
    if (current) |old| old.destroy();
    current = g;
    return 0;
}
export fn problem() [*:0]const u8 {
    return message.ptr;
}
export fn init(seed: u64, n: u32, layers: u8) i32 {
    return replace(sim.Game.create(a, seed, n, layers) catch |e| return fail(e));
}
export fn step() i32 {
    current.?.step() catch |e| return fail(e);
    return 0;
}
export fn tick() u64 {
    return current.?.world.clock.tick;
}
export fn seedValue() u64 {
    return current.?.world.seed;
}
var stroke: [sim.land.width + sim.land.height]sim.land.Cell = undefined;
export fn brush() [*]sim.land.Cell {
    return &stroke;
}
export fn walls(n: u32, erase: bool) i32 {
    if (n > stroke.len) return fail(error.Outside);
    return @intCast(current.?.walls(stroke[0..n], erase) catch |e| return fail(e));
}
export fn change(tool: u32, cell: u32) i32 {
    const action = std.enums.fromInt(sim.Tool, tool) orelse return fail(error.InvalidTool);
    current.?.edit(action, cell) catch |e| return fail(e);
    return 0;
}
export fn sensing(enabled: bool) void {
    current.?.world.state.sensing = enabled;
}
export fn decay(value: u32) i32 {
    if (!sim.land.validDecay(value)) return fail(error.InvalidDecay);
    current.?.world.state.decay = @intCast(value);
    return 0;
}
export fn transfer() [*]u8 {
    return &buffer;
}
export fn capacity() usize {
    return buffer.len;
}
export fn save() i32 {
    const bytes = current.?.save(a) catch |e| return fail(e);
    defer a.free(bytes);
    @memcpy(buffer[0..bytes.len], bytes);
    return @intCast(bytes.len);
}
export fn load(len: usize) i32 {
    if (len > buffer.len) return fail(error.TooLarge);
    return replace(sim.Game.load(a, buffer[0..len]) catch |e| return fail(e));
}
export fn terrain() [*]const sim.land.Terrain {
    return &current.?.world.state.ground.terrain;
}
export fn stock() [*]const u16 {
    return &current.?.world.state.ground.food;
}
export fn spoil() [*]const u16 {
    return &current.?.world.state.ground.spoil;
}
export fn trail() [*]const u16 {
    return &current.?.world.state.ground.trail;
}
export fn width() u32 {
    return sim.land.width;
}
export fn height() u32 {
    return sim.land.height;
}
export fn entrance() u32 {
    return sim.land.nest;
}
export fn frequency() u32 {
    return sim.hz;
}
export fn roomCount() u32 {
    return current.?.world.state.site.count;
}
export fn layout() [*]const [7]i16 {
    const site = &current.?.world.state.site;
    for (site.nodes[0..site.count], 0..) |n, i| rooms[i] = .{ n.pos.x, n.pos.y, n.pos.z, @intCast(n.parent), @intCast(100 * @as(u16, n.volume) / @max(1, n.fullVolume())), @backingInt(n.kind), @intCast(current.?.world.state.links.peer[i]) };
    return &rooms;
}
var condition: [4]u16 = undefined;
export fn vitals(index: u32) [*]const u16 {
    const ant = current.?.world.entities.rows()[index].value;
    const b = ant.body;
    condition = .{ ant.age, @intCast(@as(u32, b.crop) * 100 / sim.life.capacity), @intCast(@as(u32, b.water) * 100 / sim.life.capacity), @intCast(@min(100, @as(u32, b.fatigue) * 100 / sim.life.tired)) };
    return &condition;
}
export fn identity(index: u32) u64 {
    return current.?.world.entities.rows()[index].id.key();
}
export fn ants() [*]const [4]u16 {
    for (current.?.world.entities.rows(), 0..) |row, i| {
        const ant = row.value;
        const pos = ant.trip.position(&current.?.world.state.site);
        poses[i] = .{ ant.cell, pos, @intCast(row.id.slot), @as(u16, @intFromBool(ant.cargo)) + 2 * @as(u16, @intFromBool(ant.nurse)) + 4 * @as(u16, @intFromBool(ant.trip.returning)) + 8 * @as(u16, @intFromBool(ant.trip.digging)) + 16 * @as(u16, @intFromBool(ant.trip.soil)) +
            32 * @as(u16, @intFromBool(ant.homing)) +
            64 * @as(u16, @intFromBool(ant.memory > 0)) +
            128 * @as(u16, @intFromBool(ant.resting(&current.?.world.state.site))) +
            256 * @as(u16, @intFromBool(ant.body.exchange > 0)) +
            512 * @as(u16, @intFromBool(ant.small)) };
        if (current.?.world.state.stability.blocked > 0) {
            const state = &current.?.world.state;
            const t = ant.trip;
            if (t.returning and state.stability.debris[pos] != 0) poses[i][3] |= 2048;
            if (!t.returning and t.distance < state.site.nodes[t.target].length) {
                var next = t;
                next.distance += 1;
                if (state.stability.debris[next.position(&state.site)] != 0) poses[i][3] |= if (ant.nurse) @as(u16, 1024) else 2048;
            }
        }
    }
    return &poses;
}
export fn contents() [*]const [4]u32 {
    return &usage;
}
var family_stats: [18]u32 = undefined;
export fn climate(temperature: u8, humidity: u8) i32 {
    const env = sim.rearing.Climate{ .temperature = temperature, .humidity = humidity };
    if (!env.valid()) return fail(error.InvalidClimate);
    current.?.world.state.family.climate = env;
    return 0;
}
export fn soil(moisture: u32, compaction: u32) i32 {
    if (moisture > 100 or compaction > 100) return fail(error.InvalidSoil);
    const settings = &current.?.world.state.stability.ground;
    settings.moisture = @intCast(moisture);
    settings.compaction = @intCast(compaction);
    return 0;
}
export fn pools() [*]const u8 {
    return &current.?.world.state.stability.pool;
}
export fn debris() [*]const u8 {
    return &current.?.world.state.stability.debris;
}
export fn family() [*]const u32 {
    const s = &current.?.world.state;
    const f = &s.family;
    var carried: u32 = 0;
    for (f.young[0..f.count]) |b| carried += @intFromBool(b.carrier != 0);
    family_stats = .{ @backingInt(f.cause), f.age, f.energy * 100 / sim.rearing.max_reserve, @as(u32, f.water) * 100 / sim.life.capacity, f.climate.temperature, f.climate.humidity, @intCast(@min(0xffffffff, f.laid)), @intCast(@min(0xffffffff, f.feedings)), f.hungry(), f.lost[0], f.lost[1], f.lost[2], f.lost[3], carried, @intCast(@min(0xffffffff, f.transfers)), f.climate.rate(), f.ovary, @intCast(@min(0xffffffff, f.laid - f.count - f.losses())) };
    return &family_stats;
}
export fn stats() [*]const u32 {
    const g = current.?;
    const t = g.totals();
    const w = &g.world;
    const s = &w.state;
    counts = .{ @intCast(w.entities.count()), @intCast(t.carrying), s.family.count, @intCast(t.available), @intCast(@min(s.stored, 0xffffffff)), t.deposited, s.decay, s.founding, 0, 0, 0, 0, 0, 0, 0, 0, s.site.layers, s.site.excavated(), 0, t.hauling, s.queen.node, s.queen.cell, @intFromBool(s.queen.soil), @intFromBool(s.queen.settled(&s.site)), 0, 0, 0, @intCast(@min(s.exchanges, 0xffffffff)), s.deaths[0], s.deaths[1], s.deaths[2], t.loose, @intCast(@min(s.meals, 0xffffffff)), 0, s.stability.total, s.stability.blocked, s.stability.ground.moisture, s.stability.ground.compaction, s.stability.pooled(), @intCast(@min(0xffffffff, s.stability.incoming)), @intCast(@min(0xffffffff, s.stability.outgoing)), @intCast(@min(0xffffffff, s.stability.delays)), s.stability.slope, s.stability.shifts };
    for (s.site.nodes[0..s.site.count], 0..) |n, i| usage[i] = .{ @intCast(@min(n.stock, 0xffffffff)), 0, 0, 0 };
    for (s.family.young[0..s.family.count]) |young| {
        const stage: usize = @backingInt(young.stage);
        counts[8 + stage] += 1;
        usage[young.node][1 + stage] += 1;
    }
    for (w.entities.rows()) |row| {
        counts[14] += @intFromBool(row.value.trip.distance != 0);
        counts[24] += @intFromBool(row.value.body.hungry());
        counts[25] += @intFromBool(row.value.body.thirsty());
        counts[26] += @intFromBool(row.value.resting(&s.site));
        counts[18] += @intFromBool(row.value.trip.digging);
    }
    counts[11] = s.site.deepest();
    counts[12] = sim.nest.max_vertical;
    counts[13] = s.links.count();
    counts[15] = @intFromBool(s.sensing);
    counts[33] = @intCast(@min(0xffffffff, s.links.crossings));
    return &counts;
}
