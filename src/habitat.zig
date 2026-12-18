//! The fixed grid is part of the versioned world format. Each cell is one step.
const physics = @import("geonomos").physics;
const std = @import("std");
pub const width = 288;
pub const height = 180;
pub const size = width * height;
pub const Cell = u16;
pub const nest = central(38, 31);
pub const old_size = 96 * 60;
pub const OldGround = struct {
    terrain: [old_size]Terrain,
    food: [old_size]u16,
    trail: [old_size]u16,
    spoil: [old_size]u16,
};

pub fn central(x: usize, y: usize) Cell {
    return at(x + 96, y + 60);
}
pub fn expand(old: Cell) !Cell {
    if (old >= old_size) return error.InvalidGround;
    return central(old % 96, old / 96);
}
pub const patches = [_]Cell{ central(16, 13), central(55, 13), central(17, 48), central(68, 39), central(84, 50), at(39, 31), at(76, 74), at(31, 130), at(117, 26), at(181, 25), at(220, 52), at(254, 88), at(230, 148), at(157, 154), at(80, 145) };
pub const Terrain = enum(u8) { soil, wall, water };
pub const Trail = [size]u16;

pub fn validDecay(rate: u32) bool {
    return rate >= 1 and rate <= 2000;
}

// Parse decimal percentages directly into basis points without floating point.
pub fn parseDecay(input: []const u8) !u16 {
    var parts = std.mem.splitScalar(u8, input, '.');
    const whole = parts.first();
    const fraction = parts.next() orelse "";
    if (parts.next() != null or fraction.len > 2 or whole.len + fraction.len == 0) return error.InvalidDecay;
    for (input) |ch| if (ch != '.' and !std.ascii.isDigit(ch)) return error.InvalidDecay;
    const units: u32 = if (whole.len == 0) 0 else std.fmt.parseInt(u16, whole, 10) catch return error.InvalidDecay;
    var rate = units * 100;
    if (fraction.len > 0) rate += (fraction[0] - '0') * 10;
    if (fraction.len > 1) rate += fraction[1] - '0';
    if (!validDecay(rate)) return error.InvalidDecay;
    return @intCast(rate);
}

pub fn at(x: usize, y: usize) Cell {
    return @intCast(x + y * width);
}

pub fn within(a: Cell, b: Cell, radius: i32) bool {
    const diff_x = @as(i32, a % width) - @as(i32, b % width);
    const diff_y = @as(i32, a / width) - @as(i32, b / width);
    return diff_x * diff_x + diff_y * diff_y <= radius * radius;
}

// Direction bits match the Geonomos navigation grid, including its diagonal clearance rules.
pub const dx = [8]i16{ 1, -1, 0, 0, 1, -1, 1, -1 };
pub const dy = [8]i16{ 0, 0, 1, -1, 1, 1, -1, -1 };
pub fn neighbor(cell: Cell, d: usize) Cell {
    return @intCast(@as(i32, cell) + dx[d] + dy[d] * width);
}

pub const Ground = struct {
    terrain: [size]Terrain = @splat(.soil),
    food: [size]u16 = @splat(0),
    trail: Trail = @splat(0),
    // Height in discrete, equal-mass loads of loose excavated soil.
    spoil: [size]u16 = @splat(0),

    pub fn unloadingCell(g: *const Ground, start: usize) Cell {
        // The first ring stays accessible through surface edits.
        var best = neighbor(nest, start % 8);
        for (1..8) |i| {
            const next = neighbor(nest, (start + i) % 8);
            if (g.spoil[next] < g.spoil[best]) best = next;
        }
        return best;
    }

    // Keep a stable pile by rolling the new load downhill until it can
    // rest. Each hop strictly decreases height. Never cross the entrance,
    // water, walls or the edge. Moisture and packing determine the stable slope.
    fn downhill(g: *const Ground, p: Cell, start: usize) Cell {
        var best = p;
        for (0..4) |i| {
            const d = (start + i) % 4;
            if ((d == 0 and p % width == width - 1) or (d == 1 and p % width == 0) or (d == 2 and p >= size - width) or (d == 3 and p < width)) continue;
            const q = neighbor(p, d);
            if (q != nest and g.terrain[q] == .soil and g.spoil[q] < g.spoil[best]) best = q;
        }
        return best;
    }
    pub fn unload(g: *Ground, p: Cell, start: usize) void {
        g.unloadAt(p, start, 2);
    }

    pub fn unloadAt(g: *Ground, p: Cell, start: usize, slope: u16) void {
        std.debug.assert(p != nest and g.terrain[p] == .soil);
        var cell = p;
        while (true) {
            const q = g.downhill(cell, start);
            if (g.spoil[cell] - g.spoil[q] < slope) break;
            cell = q;
        }
        g.spoil[cell] += 1;
    }
    pub fn stable(g: *const Ground, p: Cell) bool {
        return g.stableAt(p, 2);
    }
    pub fn stableAt(g: *const Ground, p: Cell, slope: u16) bool {
        return g.spoil[p] - g.spoil[g.downhill(p, 0)] <= slope;
    }

    // Clearing a wall can expose a lower neighbor to the pile.
    pub fn settle(g: *Ground) void {
        g.settleAt(2);
    }

    pub fn settleAt(g: *Ground, slope: u16) void {
        var changed = true;
        while (changed) {
            changed = false;
            for (&g.spoil, 0..) |*amount, i| {
                const p: Cell = @intCast(i);
                if (amount.* <= slope) continue;
                const q = g.downhill(p, 0);
                if (q != p and physics.slump(amount, &g.spoil[q], slope, amount.*) > 0) changed = true;
            }
        }
    }

    pub fn waterNearby(g: *const Ground, p: Cell) bool {
        return (p % width != 0 and g.terrain[p - 1] == .water) or
            (p % width != width - 1 and g.terrain[p + 1] == .water) or
            (p >= width and g.terrain[p - width] == .water) or
            (p < size - width and g.terrain[p + width] == .water);
    }

    pub fn meadow() Ground {
        var g = Ground{};
        for (0..size) |i| {
            const p: Cell = @intCast(i);
            if (within(p, central(76, 14), 8) or within(p, central(83, 12), 6) or within(p, central(73, 18), 5) or within(p, at(52, 95), 10) or within(p, at(58, 92), 9) or within(p, at(205, 132), 12) or within(p, at(198, 129), 8) or within(p, at(94, 36), 7)) g.terrain[i] = .water;
        }
        for (patches) |patch| _ = g.seedFood(patch);
        return g;
    }

    // The brush covers the center, its eight neighbors and four cells two
    // straight steps away. Block both diagonal shortcuts and jumps over walls.
    pub fn inPatch(g: *const Ground, center: Cell, p: Cell) bool {
        if (!within(p, center, 2) or g.terrain[p] != .soil or g.terrain[center] != .soil) return false;
        if (within(p, center, 1)) return true;
        if (p % width == center % width or p / width == center / width) return g.terrain[(@as(usize, p) + center) / 2] == .soil;
        return g.terrain[at(p % width, center / width)] == .soil and g.terrain[at(center % width, p / width)] == .soil;
    }

    pub fn seedFood(g: *Ground, center: Cell) u32 {
        var added: u32 = 0;
        for (0..size) |i| {
            const p: Cell = @intCast(i);
            if (!g.inPatch(center, p) or within(p, nest, 2)) continue;
            const amount = @min(28, @as(u16, 200) -| g.food[i]);
            g.food[i] += amount;
            added += amount;
        }
        return added;
    }

    // Spread a fraction to each open cardinal neighbor, retaining blocked
    // shares at the source. Read one generation throughout the entire pass.
    pub fn disperse(g: *Ground, scratch: *Trail, evaporation: *Trail, decay: u16) void {
        @memset(scratch, 0);
        var active: [height]bool = undefined;
        for (&active, 0..) |*row, y| row.* = !std.mem.allEqual(u16, g.trail[y * width ..][0..width], 0);
        for (0..height) |y| {
            if (!active[y] and (y == 0 or !active[y - 1]) and (y == height - 1 or !active[y + 1])) continue;
            for (g.trail[y * width ..][0..width], y * width..) |strength, i| {
                if (g.terrain[i] != .soil) {
                    scratch[i] = 0;
                    evaporation[i] = 0;
                    continue;
                }
                var value: u32 = strength;
                for (0..4) |d| {
                    if ((d == 0 and i % width == width - 1) or (d == 1 and i % width == 0) or (d == 2 and i >= size - width) or (d == 3 and i < width)) continue;
                    const n = neighbor(@intCast(i), d);
                    if (g.terrain[n] == .soil) value = value - strength / 32 + g.trail[n] / 32;
                }
                // Carry sub-unit losses forward. Rounding up each pass would
                // make weak trails disappear equally fast at 0.01% and 1%.
                const loss = value * decay + evaporation[i];
                scratch[i] = @intCast(value - loss / 10000);
                evaporation[i] = if (scratch[i] == 0) 0 else @intCast(loss % 10000);
            }
        }
        g.trail = scratch.*;
    }
};

test "pheromones decay and cannot cross a barrier or wrap a row" {
    const t = std.testing;
    var g = Ground{};
    var scratch: Trail = undefined;
    var evaporation: Trail = @splat(0);
    g.trail[width] = 3200;
    g.terrain[width + 1] = .wall;
    g.disperse(&scratch, &evaporation, 300);
    try t.expectEqual(0, g.trail[width - 1]);
    try t.expectEqual(0, g.trail[width + 1]);
    try t.expectEqual(97, g.trail[0]);
    for (0..500) |_| g.disperse(&scratch, &evaporation, 300);
    for (g.trail) |v| try t.expectEqual(0, v);
}
