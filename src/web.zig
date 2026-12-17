//! Thin WebAssembly host. All mutable colony state and time steps live in Zig.
const std = @import("std");
const sim = @import("colony.zig");
const a = std.heap.wasm_allocator;
var current: ?*sim.Game = null;
var buffer: [sim.limits.bytes]u8 = undefined;
var poses: [sim.max_ants][4]u16 = undefined;
var rooms: [sim.nest.capacity][6]i16 = undefined;
var usage: [sim.nest.capacity][4]u32 = undefined;
var counts: [24]u32 = undefined;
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
export fn change(tool: u32, cell: u32) i32 {
    const action = std.enums.fromInt(sim.Tool, tool) orelse return fail(error.InvalidTool);
    current.?.edit(action, cell) catch |e| return fail(e);
    return 0;
}
export fn sensing(enabled: bool) void {
    current.?.world.state.sensing = enabled;
}
export fn decay(value: u32) i32 {
    if (value < 1 or value > 20) return fail(error.InvalidDecay);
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
export fn layout() [*]const [6]i16 {
    const site = &current.?.world.state.site;
    for (site.nodes[0..site.count], 0..) |n, i| rooms[i] = .{ n.pos.x, n.pos.y, n.pos.z, @intCast(n.parent), @intCast(100 * @as(u16, n.volume) / @max(1, n.fullVolume())), @backingInt(n.kind) };
    return &rooms;
}
export fn ants() [*]const [4]u16 {
    for (current.?.world.entities.rows(), 0..) |row, i| {
        const ant = row.value;
        const pos = ant.trip.position(&current.?.world.state.site);
        poses[i] = .{ ant.cell, pos, 1, @as(u16, @intFromBool(ant.cargo)) + 2 * @as(u16, @intFromBool(ant.nurse)) + 4 * @as(u16, @intFromBool(ant.trip.returning)) + 8 * @as(u16, @intFromBool(ant.trip.digging)) + 16 * @as(u16, @intFromBool(ant.trip.soil)) +
            32 * @as(u16, @intFromBool(!ant.nurse and !ant.cargo and ant.search_left == 0)) +
            64 * @as(u16, @intFromBool(ant.memory > 0)) };
    }
    return &poses;
}
export fn contents() [*]const [4]u32 {
    return &usage;
}
export fn stats() [*]const u32 {
    const g = current.?;
    const t = g.totals();
    const w = &g.world;
    const s = &w.state;
    counts = .{ @intCast(w.entities.count()), @intCast(t.carrying), @intCast(w.queue.count()), @intCast(t.available), @intCast(@min(s.stored, 0xffffffff)), t.deposited, s.decay, s.founding, 0, 0, 0, 0, 0, 0, 0, 0, s.site.layers, s.site.excavated(), 0, t.hauling, s.queen.node, s.queen.cell, @intFromBool(s.queen.soil), @intFromBool(s.queen.settled(&s.site)) };
    for (s.site.nodes[0..s.site.count], 0..) |n, i| usage[i] = .{ @intCast(@min(n.stock, 0xffffffff)), 0, 0, 0 };
    for (w.queue.pending()) |egg| {
        const stage = (sim.hatch_delay - (egg.tick - w.clock.tick)) / sim.stage_time;
        counts[8 + @as(usize, @intCast(stage))] += 1;
        usage[egg.value][1 + @as(usize, @intCast(stage))] += 1;
    }
    for (w.entities.rows()) |row| {
        counts[14] += @intFromBool(row.value.trip.target != 0);
        counts[18] += @intFromBool(row.value.trip.digging);
    }
    counts[15] = @intFromBool(s.sensing);
    return &counts;
}
