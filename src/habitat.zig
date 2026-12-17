//! The fixed grid is part of the versioned world format. Each cell is one step.
const std = @import("std");
pub const width = 96;
pub const height = 60;
pub const size = width * height;
pub const Cell = u16;
pub const nest = at(38, 31);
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
    // water, walls or the edge. Two loads per cell is a model parameter.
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
        std.debug.assert(p != nest and g.terrain[p] == .soil);
        var cell = p;
        while (true) {
            const q = g.downhill(cell, start);
            if (g.spoil[cell] - g.spoil[q] < 2) break;
            cell = q;
        }
        g.spoil[cell] += 1;
    }
    pub fn stable(g: *const Ground, p: Cell) bool {
        return g.spoil[p] - g.spoil[g.downhill(p, 0)] <= 2;
    }

    // Clearing a wall can expose a lower neighbor to the pile.
    pub fn settle(g: *Ground) void {
        var changed = true;
        while (changed) {
            changed = false;
            for (&g.spoil, 0..) |*amount, i| {
                const p: Cell = @intCast(i);
                if (amount.* <= 2 or g.stable(p)) continue;
                amount.* -= 1;
                g.unload(p, 0);
                changed = true;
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
            if (within(p, at(76, 14), 8) or within(p, at(83, 12), 6) or within(p, at(73, 18), 5)) g.terrain[i] = .water;
        }
        for ([_]Cell{ at(16, 13), at(55, 13), at(17, 48), at(68, 39), at(84, 50) }) |patch| _ = g.seedFood(patch);
        return g;
    }

    // The brush covers the center, its eight neighbors and four cells two
    // straight steps away. Block both diagonal shortcuts and jumps over walls.
    pub fn inPatch(g: *const Ground, center: Cell, p: Cell) bool {
        if (!within(p, center, 2) or g.terrain[p] != .soil or g.terrain[center] != .soil) return false;
        if (within(p, center, 1)) return true;
        if (p % width == center % width or p / width == center / width) return g.terrain[(p + center) / 2] == .soil;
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
        for (g.trail, 0..) |strength, i| {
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
