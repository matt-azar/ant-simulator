//! The fixed grid is part of the versioned world format. Each cell is one step.
const std = @import("std");
pub const width = 96;
pub const height = 60;
pub const size = width * height;
pub const Cell = u16;
pub const nest = at(38, 31);
pub const Terrain = enum(u8) { soil, stone, water };
pub const Trail = [size]u16;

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
    // water, rocks or the edge. Two loads per cell is a model parameter.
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

    // Clearing a rock can expose a lower neighbor to the pile.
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
            for ([_]Cell{ at(53, 27), at(54, 30), at(54, 33), at(24, 41), at(21, 39), at(30, 18), at(29, 16), at(73, 48), at(13, 21), at(62, 8) }) |rock| {
                if (within(p, rock, 2)) g.terrain[i] = .stone;
            }
        }
        for ([_]Cell{ at(16, 13), at(55, 13), at(17, 48), at(68, 39), at(84, 50) }) |patch| _ = g.seedFood(patch);
        return g;
    }

    pub fn seedFood(g: *Ground, center: Cell) u32 {
        var added: u32 = 0;
        for (0..size) |i| {
            const p: Cell = @intCast(i);
            if (!within(p, center, 2) or g.terrain[i] != .soil or within(p, nest, 2)) continue;
            const amount = @min(28, @as(u16, 200) -| g.food[i]);
            g.food[i] += amount;
            added += amount;
        }
        return added;
    }

    // Spread a fraction to each open cardinal neighbor, retaining blocked
    // shares at the source. Read one generation throughout the entire pass.
    pub fn disperse(g: *Ground, scratch: *Trail, decay: u8) void {
        for (g.trail, 0..) |strength, i| {
            if (g.terrain[i] != .soil) {
                scratch[i] = 0;
                continue;
            }
            var value: u32 = strength;
            for (0..4) |d| {
                if ((d == 0 and i % width == width - 1) or (d == 1 and i % width == 0) or (d == 2 and i >= size - width) or (d == 3 and i < width)) continue;
                const n = neighbor(@intCast(i), d);
                if (g.terrain[n] == .soil) value = value - strength / 32 + g.trail[n] / 32;
            }
            scratch[i] = @intCast(@min(65535, value * (100 - @as(u32, decay)) / 100));
        }
        g.trail = scratch.*;
    }
};

test "pheromones decay and cannot cross a barrier or wrap a row" {
    const t = std.testing;
    var g = Ground{};
    var scratch: Trail = undefined;
    g.trail[width] = 3200;
    g.terrain[width + 1] = .stone;
    g.disperse(&scratch, 3);
    try t.expectEqual(0, g.trail[width - 1]);
    try t.expectEqual(0, g.trail[width + 1]);
    try t.expectEqual(97, g.trail[0]);
    for (0..300) |_| g.disperse(&scratch, 3);
    for (g.trail) |v| try t.expectEqual(0, v);
}
