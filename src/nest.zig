//! Only excavated cells exist. Each cell links to the face it was dug
//! from. An ant can walk the parent chain back to the single entrance.
const std = @import("std");
const geo = @import("geonomos");
pub const capacity = 768;
pub const max_depth = 41;
pub const max_vertical = 124;
pub const default_depth = 1;
pub const founding = 5;
pub const Kind = enum(u8) { entrance, tunnel, junction, granary, nursery, queen, rest };
const Point = struct {
    x: i8 = 0,
    y: i8 = 0,
    z: i8 = 0,
    fn diff(p: Point, q: Point) Point {
        return .{ .x = p.x - q.x, .y = p.y - q.y, .z = p.z - q.z };
    }
    fn dot(p: Point, q: Point) i32 {
        return @as(i32, p.x) * q.x + @as(i32, p.y) * q.y + @as(i32, p.z) * q.z;
    }
    fn dist(p: Point, q: Point) i32 {
        const delta = p.diff(q);
        return delta.dot(delta);
    }
    fn inside(p: Point, layers: u8) bool {
        const back: i32 = @divTrunc(@as(i32, layers), 2);
        return p.y >= 2 and p.y <= max_vertical and p.z >= -back and p.z < @as(i32, layers) - back and @as(i32, p.x) * p.x + @as(i32, p.z) * p.z <= 31 * 31;
    }
};
pub const Node = struct {
    pos: Point = .{},
    parent: u16 = 0,
    length: u16 = 0,
    kind: Kind = .entrance,
    children: u8 = 0,
    branch: u8 = 0,
    claimed: bool = false,
    closed: bool = false,
    stock: u64 = 0,
    // A gallery costs one load. Wider rooms take multiple return trips.
    volume: u8 = 0,
    pub fn fullVolume(n: Node) u8 {
        return switch (n.kind) {
            .entrance => 0,
            .tunnel, .junction => 1,
            .rest => 3,
            .nursery, .granary => 5,
            .queen => 7,
        };
    }
    pub fn complete(n: Node) bool {
        return n.volume == n.fullVolume();
    }
};
pub const Trip = struct {
    target: u16 = 0,
    distance: u16 = 0,
    returning: bool = false,
    dwell: u8 = 0,
    digging: bool = false,
    soil: bool = false,

    pub fn position(self: Trip, site: *const Site) u16 {
        var n = self.target;
        while (site.nodes[n].length > self.distance) n = site.nodes[n].parent;
        return n;
    }
    pub fn valid(self: Trip, site: *const Site, nurse: bool, loaded: bool) bool {
        if (self.target == 0) return !nurse and std.meta.eql(self, Trip{});
        if (self.target >= site.count or self.distance > site.nodes[self.target].length) return false;
        if (self.digging or self.soil) return nurse and !loaded and self.digging != self.soil and self.soil == self.returning and self.dwell <= 12;
        const kind = site.nodes[self.target].kind;
        if (nurse) return !loaded and self.dwell <= 228 and (self.returning or @backingInt(kind) >= 2);
        if (self.dwell != 0 or loaded == self.returning) return false;
        return kind == .granary or kind == .queen or (kind == .nursery and self.returning);
    }
};

pub const Site = struct {
    // Physical front-to-back extent in cells. Slice thickness is a camera setting.
    layers: u8,
    count: u16 = 1,

    nodes: [capacity]Node = @splat(.{}),

    pub fn deepest(self: *const Site) u8 {
        var bottom: i8 = 0;
        for (self.nodes[0..self.count]) |n| bottom = @max(bottom, n.pos.y);
        return @intCast(bottom);
    }

    pub fn excavated(self: *const Site) u16 {
        var total: u16 = 0;
        for (self.nodes[0..self.count]) |n| total += n.volume;
        return total;
    }

    pub fn found(self: *Site) void {
        if (self.count > founding) {
            self.nodes[founding].volume += 1;
            return;
        }
        const i = self.count;
        self.nodes[i] = .{ .volume = 1, .pos = .{ .y = @intCast(i) }, .parent = i - 1, .length = i, .kind = if (i == founding) .queen else .tunnel };
        self.nodes[i - 1].children += 1;
        self.count += 1;
    }

    pub fn choose(self: *const Site, kind: Kind, rng: *geo.rng.Rng) u16 {
        var selected: u16 = founding;
        var seen: u32 = 0;
        for (self.nodes[founding..self.count], founding..) |n, i| {
            if (!n.complete()) continue;
            if (if (kind == .rest) @backingInt(n.kind) < 2 else n.kind != kind) continue;
            seen += 1;
            if (rng.below(seen) == 0) selected = @intCast(i);
        }
        return selected;
    }
    pub fn feed(self: *Site, units: u64) void {
        var need = units;
        for (self.nodes[0..self.count]) |*n| {
            const used = @min(n.stock, need);
            n.stock -= used;
            need -= used;
            if (need == 0) return;
        }
        unreachable;
    }
    fn reserveFace(self: *Site, rng: *geo.rng.Rng, extend: bool) ?u16 {
        // Prefer unfinished tips. Chambers allow another departure in a
        // different direction. No inbound workers share an excavation face.
        var chosen: ?u16 = null;
        var total: u32 = 0;
        for (self.nodes[founding..self.count], founding..) |n, i| {
            const limit: u8 = if (n.kind == .queen) 3 else if (n.kind == .tunnel) 1 else 2;
            if ((!extend and n.complete()) or n.claimed or n.closed or n.children >= limit) continue;
            total += if (n.children == 0) @as(u32, 8) else 1;
            if (rng.below(total) < (if (n.children == 0) @as(u32, 8) else 1)) chosen = @intCast(i);
        }
        if (chosen) |i| self.nodes[i].claimed = true;
        return chosen;
    }
    pub fn assign(self: *Site, seed: u64, id: u64, tick: u64, workers: usize, builder: bool) Trip {
        var rng = geo.rng.at(seed, id, tick, 2);
        if (builder) {
            if (self.reserveFace(&rng, self.count < @min(capacity, 40 + workers * 2))) |target| return .{ .target = target, .digging = true, .dwell = @intCast(3 + rng.below(5)) };
        }
        const target = self.choose(.rest, &rng);
        return .{ .target = target, .distance = if (tick == 0) self.nodes[target].length else 0, .dwell = if (builder) @intCast(3 + rng.below(18)) else @intCast(35 + rng.below(120)) };
    }
    // Contact with soil is local. Favor continuing the digger's heading,
    // deeper soil and clearance from other passages. No destination map.
    fn dig(self: *Site, face: u16, rng: *geo.rng.Rng) ?u16 {
        const start = &self.nodes[face];
        start.claimed = false;
        if (!start.complete()) {
            start.volume += 1;
            return face;
        }
        if (self.count == capacity) return null;
        const heading = start.pos.diff(self.nodes[start.parent].pos);
        var best: i32 = -10000;
        var next: ?Point = null;
        for (0..27) |i| {
            const d = Point{ .x = @as(i8, @intCast(i % 3)) - 1, .y = @as(i8, @intCast(i / 3 % 3)) - 1, .z = @as(i8, @intCast(i / 9)) - 1 };
            const p = Point{ .x = start.pos.x + d.x, .y = start.pos.y + d.y, .z = start.pos.z + d.z };
            if (!p.inside(self.layers) or d.dot(d) == 0) continue;
            var score = @as(i32, @intCast(rng.below(35))) + 6 * @as(i32, d.y);
            if (start.children == 0 and start.kind != .queen) score += heading.dot(d) * 18 - 6 * d.dot(d);
            if (start.kind == .queen) score += @as(i32, @abs(d.x)) * 22;
            for (self.nodes[0..self.count], 0..) |near, j| {
                if (j == face) continue;
                const gap = p.dist(near.pos);
                if (gap <= 1 or (gap <= 2 and near.parent == face)) {
                    score = -10000;
                    break;
                }
                if (gap < 6 and j != start.parent) score -= 15;
            }
            if (score > best) {
                best = score;
                next = p;
            }
        }
        const pos = next orelse {
            start.closed = true;
            return null;
        };
        start.children += 1;
        const id = self.count;
        var n = Node{ .volume = 1, .pos = pos, .parent = face, .length = start.length + 1, .branch = start.branch + 1, .kind = .tunnel };
        if (n.branch >= 8 and (n.branch >= 12 or rng.below(4) == 0)) {
            n.kind = switch (rng.below(3)) {
                0 => .nursery,
                1 => .granary,
                else => .rest,
            };
            n.branch = 0;
        }
        self.nodes[id] = n;
        self.count += 1;
        return id;
    }

    pub fn work(self: *Site, trip: *Trip, seed: u64, id: u64, now: u64) void {
        if (trip.dwell > 0) {
            trip.dwell -= 1;
            return;
        }
        var rng = geo.rng.at(seed, id, now, 3);
        if (self.dig(trip.target, &rng)) |new| {
            trip.target = new;
            trip.distance = self.nodes[new].length;
            trip.soil = true;
        }
        trip.digging = false;
        trip.returning = true;
    }

    pub fn validate(self: *const Site, stored: u64) !void {
        if (self.layers == 0 or self.layers > max_depth or self.count == 0 or self.count > capacity) return error.InvalidHabitat;
        var children: [capacity]u16 = @splat(0);
        var sum: u128 = 0;
        for (self.nodes[0..self.count], 0..) |n, i| {
            if (n.volume > n.fullVolume() or (i > 0 and n.volume == 0) or (!n.complete() and (n.stock > 0 or n.children > 0 or n.closed))) return error.InvalidVolume;
            if (i <= founding) {
                const kind: Kind = if (i == 0) .entrance else if (i == founding) .queen else .tunnel;
                if (n.kind != kind or n.length != i or n.parent != i -| 1 or n.branch != 0 or !std.meta.eql(n.pos, Point{ .y = @intCast(i) })) return error.InvalidShaft;
            } else {
                if (n.parent < founding or n.parent >= i or !n.pos.inside(self.layers)) return error.InvalidTunnel;
                const from = self.nodes[n.parent];
                if (n.length != from.length + 1 or n.pos.dist(from.pos) > 3 or n.kind == .entrance or n.kind == .queen or n.kind == .junction) return error.InvalidTunnel;
                if (n.branch > 11 or (if (n.kind == .tunnel) n.branch != from.branch + 1 else n.branch != 0)) return error.InvalidTunnel;
                for (self.nodes[0..i]) |prev| if (std.meta.eql(prev.pos, n.pos)) return error.InvalidTunnel;
            }
            if (i > 0) children[n.parent] += 1;
            if (n.stock > 0 and n.kind != .queen and n.kind != .granary) return error.InvalidStorage;
            sum += n.stock;
        }
        for (self.nodes[0..self.count], 0..) |n, i| if (n.children != children[i] or n.children > 3) return error.InvalidTunnel;
        if (sum != stored) return error.InvalidStorage;
    }
};
