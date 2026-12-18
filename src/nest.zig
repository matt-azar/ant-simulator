//! Only excavated cells exist. Each cell links to the face it was dug
//! from. Returning ants can also take shortcuts through breakthroughs.
const std = @import("std");
const geo = @import("geonomos");
const physics = geo.physics;
const land = @import("habitat.zig");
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
        if (nurse) return !loaded and self.dwell <= 228 and (self.returning or @backingInt(kind) >= 2 or (self.target > founding and self.dwell == 0));
        if (self.dwell != 0 or loaded == self.returning) return false;
        return kind == .granary or kind == .queen or (self.returning and self.target > founding);
    }
};

// Cohesive soil is easier to shape than hard layers or very wet/dry
// patches. Neighboring cells share a layer. Moisture is an index, not RH.
const Soil = struct {
    moisture: i32,
    effort: u8,

    fn at(seed: u64, p: Point, humidity: u8) Soil {
        const band: u64 = @intCast(@divFloor(@as(i32, p.y), 5));
        const x: u64 = @intCast(@divFloor(@as(i32, p.x) + 32, 6));
        const z: u64 = @intCast(@divFloor(@as(i32, p.z) + 32, 6));
        var strata = geo.rng.at(seed, band, 0, 11);
        var patch = geo.rng.at(seed, x * 16 + z, band, 12);
        const water = std.math.clamp(@as(i32, humidity) - 24 + @min(27, @divTrunc(@as(i32, p.y), 2)) + @as(i32, @intCast(patch.below(21))) - 10, 0, 100);
        const cost = strata.below(4) + patch.below(3) + @abs(water - 66) / 13;
        return .{ .moisture = water, .effort = @intCast(@min(10, cost)) };
    }
};

// Surface water penetrates deeper layers more slowly. Compaction and
// saturation are separate indices. Air humidity only nudges pore moisture.
pub const Groundwater = struct {
    moisture: u8 = 45,
    compaction: u8 = 60,
    layers: [max_vertical + 1]u8 = @splat(45),

    pub fn material(w: *const Groundwater, depth: u8) physics.Soil {
        return .{ .compaction = w.compaction, .saturation = w.layers[depth] };
    }

    fn sample(w: *const Groundwater, seed: u64, p: Point, humidity: u8) Soil {
        var soil = Soil.at(seed, p, humidity);
        const water = @as(i32, w.layers[@intCast(p.y)]) - 45;
        soil.moisture = std.math.clamp(soil.moisture + water, 0, 100);
        const hard = @divTrunc(@as(i32, w.compaction) - 60, 15);
        soil.effort = @intCast(std.math.clamp(@as(i32, soil.effort) + hard + @divTrunc(@as(i32, @intCast(@abs(water))), 16), 0, 10));
        return soil;
    }
};

pub const StabilityV6 = struct {
    ground: Groundwater = .{},
    // One entry per gallery roof between a node and its parent.
    stress: [capacity]u16 = @splat(0),
    falls: [capacity]u8 = @splat(0),
    debris: [capacity]u8 = @splat(0), // work remaining to lift the fallen load
    total: u16 = 0,
    blocked: u16 = 0,
};

pub const Stability = struct {
    ground: Groundwater = .{},
    // One entry per gallery roof between a node and its parent.
    stress: [capacity]u16 = @splat(0),
    falls: [capacity]u8 = @splat(0),
    debris: [capacity]u8 = @splat(0), // work remaining to lift the fallen load
    total: u16 = 0,
    blocked: u16 = 0,

    // Pore and free-water reservoirs have the same 100-unit capacity.
    pool: [capacity]u8 = @splat(0),
    initial_water: u16 = 45 * (max_vertical + 1),
    incoming: u64 = 0,
    outgoing: u64 = 0,
    slope: u16 = 2,
    shifts: u32 = 0,
    delays: u64 = 0,

    pub fn pooled(s: *const Stability) u32 {
        var units: u32 = 0;
        for (s.pool) |v| units += v;
        return units;
    }

    fn flowEdge(s: *Stability, site: *const Site, a: usize, b: usize) void {
        if (s.pool[a] == 0 and s.pool[b] == 0) return;
        const drop = @as(i16, site.nodes[b].pos.y) - site.nodes[a].pos.y;
        _ = physics.flow(&s.pool[a], &s.pool[b], 100 * drop, 0, 20);
    }

    fn infiltrate(s: *Stability, site: *const Site, links: *const Links, humidity: u8, step: u64) void {
        const w = &s.ground;
        const rate = w.material(0).permeability();
        // Open bottom and a controlled surface reservoir. Traverse upwards
        // so today's rain cannot pass through the whole column in one step.
        const drained = @min(rate, w.layers[max_vertical] -| 55);
        w.layers[max_vertical] -= drained;
        s.outgoing += drained;
        var i: usize = max_vertical;
        while (i > 0) : (i -= 1) {
            _ = physics.flow(&w.layers[i - 1], &w.layers[i], rate / 3 + 1, 55, rate);
        }
        const added = @min(2 * rate, w.moisture -| w.layers[0]);
        const removed = @min(2 * rate, w.layers[0] -| w.moisture);
        w.layers[0] += added;
        w.layers[0] -= removed;
        s.incoming += added;
        s.outgoing += removed;

        if (site.count <= 1) return;
        // Rotate first contact so chambers sharing the same stratum get
        // a turn as water becomes available. Dry soil can take it back.
        for (0..site.count - 1) |k| {
            const j: usize = 1 + (k + @as(usize, @intCast(step % (site.count - 1)))) % (site.count - 1);
            const pore = &w.layers[@intCast(site.nodes[j].pos.y)];
            const water = &s.pool[j];
            if (pore.* > 84 and water.* < 100 and step % 2 == 0) {
                pore.* -= 1;
                water.* += 1;
            } else if (pore.* < 65 and water.* > 0) {
                pore.* += 1;
                water.* -= 1;
            }
            if (water.* > 0 and humidity < 100 and step % (6 + humidity / 4) == 0) {
                water.* -= 1;
                s.outgoing += 1;
            }
        }
        // Stagger tree edges so water descends at most one tree level
        // per pass. A plug seals its own edge, leaving shortcuts open.
        for (site.nodes[1..site.count], 1..) |n, j| {
            if (n.parent != 0 and s.debris[j] == 0 and n.length % 2 == step % 2)
                s.flowEdge(site, n.parent, j);
            const peer = links.peer[j];
            if (peer > j) s.flowEdge(site, j, peer);
        }
    }

    fn roof(site: *const Site, i: usize) bool {
        if (i <= founding) return false;
        const n = site.nodes[i];
        return n.kind == .tunnel or n.kind == .junction;
    }

    fn open(s: *const Stability, site: *const Site, i: usize) bool {
        return roof(site, i) and s.debris[i] == 0 and s.falls[i] < 3;
    }

    // A loose plug can slide down an unobstructed incline. Descending
    // index order keeps each plug from traversing multiple edges at once.
    fn slide(s: *Stability, site: *const Site) void {
        if (s.blocked == 0) return;
        var i: usize = site.count;
        while (i > founding + 1) {
            i -= 1;
            const n = site.nodes[i];
            const parent = site.nodes[n.parent];
            if (s.debris[n.parent] == 0 or s.debris[i] != 0 or !roof(site, i) or n.pos.y <= parent.pos.y) continue;
            if (parent.pos.y < site.nodes[parent.parent].pos.y) continue;
            const soil = s.ground.material(@intCast(n.pos.y));
            if (soil.repose() > 1 and n.pos.dist(parent.pos) > 1) continue;
            s.debris[i] = s.debris[n.parent];
            s.debris[n.parent] = 0;
            s.stress[i] = 0;
            s.shifts +|= 1;
        }
    }

    pub fn assess(s: *Stability, site: *const Site, links: *const Links, ground: *land.Ground, seed: u64, humidity: u8, now: u64) void {
        if (now % 8 != 0) return;
        s.infiltrate(site, links, humidity, now / 8);
        const slope = s.ground.material(0).repose();
        if (slope < s.slope) ground.settleAt(slope);
        s.slope = slope;
        s.slide(site);
        if (site.count <= founding + 1) return;
        var spans: [capacity]physics.Span = undefined;
        var degree: [capacity]u16 = @splat(0);
        const nodes = site.nodes[founding + 1 .. site.count];
        for (nodes, founding + 1..) |n, i| {
            if (!s.open(site, i)) continue;
            const p = n.pos;
            const parent = site.nodes[n.parent];
            const depth: u8 = @intCast(p.y);
            const sample = s.ground.sample(seed, p, humidity);
            var soil = s.ground.material(depth);
            // Local climate and texture perturb the bulk water profile.
            soil.saturation = @intCast(@divTrunc(3 * @as(i32, soil.saturation) + sample.moisture, 4));
            soil.saturation = @max(soil.saturation, s.pool[i]);
            const above: usize = @intCast(land.nest + @as(i32, p.x) + @as(i32, p.z) * land.width);
            const geometry = physics.Roof{
                .depth = depth,
                .arch_depth = 8,
                .width = @as(u8, if (p.y == parent.pos.y) 21 else 16) + @as(u8, if (links.peer[i] != 0) 2 else 0) + parent.volume / 4,
                .surcharge = ground.spoil[above] + s.pool[i] / 25,
            };
            const bond = soil.strength() * (50 + @as(u16, @min(50, soil.compaction))) / 100;
            spans[i] = .{ .load = geometry.stress(soil), .strength = bond + 9 * @as(u16, s.falls[i]) };
            for ([_]usize{ n.parent, links.peer[i] }) |other| {
                if (other >= i or !s.open(site, other)) continue;
                degree[i] += 1;
                degree[other] += 1;
            }
        }
        for (nodes, founding + 1..) |n, i| {
            if (degree[i] == 0) continue;
            for ([_]usize{ n.parent, links.peer[i] }) |other| {
                if (other < i and s.open(site, other)) spans[i].connect(&spans[other], degree[i], degree[other]);
            }
        }
        for (nodes, founding + 1..) |n, i| {
            if (!s.open(site, i)) continue;
            const soil = s.ground.sample(seed, n.pos, humidity);
            if (!spans[i].advance(&s.stress[i], 480 + @as(u16, soil.effort) * 40)) continue;
            s.stress[i] = 0;
            s.falls[i] += 1;
            s.total += 1;
            s.blocked += 1;
            s.debris[i] = 8 + soil.effort;
        }
    }

    pub fn firstBlock(s: *const Stability, site: *const Site) ?u16 {
        if (s.blocked == 0) return null;
        // Parents precede children, so the earliest blockage can always be
        // approached from the entrance without crossing another blockage.
        for (s.debris[0..site.count], 0..) |v, i| if (v != 0) return @intCast(i);
        return null;
    }

    pub fn validate(s: *const Stability, site: *const Site) !void {
        if (s.ground.compaction > 100 or s.ground.moisture > 100) return error.InvalidSoil;
        if (s.slope == 0 or s.slope > 2 or s.initial_water > 100 * (max_vertical + 1)) return error.InvalidSoil;
        var water: u128 = s.outgoing;
        for (s.ground.layers) |v| {
            if (v > 100) return error.InvalidSoil;
            water += v;
        }
        for (s.pool, 0..) |v, i| {
            if (v > 100 or (v != 0 and (i == 0 or i >= site.count))) return error.InvalidSoil;
            water += v;
        }
        if (water != @as(u128, s.initial_water) + s.incoming) return error.InvalidWater;
        var fallen: u16 = 0;
        var blocks: u16 = 0;
        for (s.stress, s.debris, s.falls, 0..) |stress, work, falls, i| {
            if (stress == 0 and work == 0 and falls == 0) continue;
            if (i <= founding or i >= site.count or (site.nodes[i].kind != .tunnel and site.nodes[i].kind != .junction)) return error.InvalidSoil;
            if (falls > 3 or stress >= 1800 or work > 18 or (work != 0 and stress != 0)) return error.InvalidSoil;
            fallen += falls;
            blocks += @intFromBool(work != 0);
        }
        if (fallen != s.total or blocks != s.blocked or blocks > fallen) return error.InvalidSoil;
    }
};

pub const Needs = struct {
    ground: *const Groundwater = &.{},
    workers: usize,
    brood: u16,
    stores: u64,
    humidity: u8,
};

// Count chambers being widened as committed space. Otherwise simultaneous
// diggers would all start the same type of room before the first is ready.
const Demand = struct {
    nursery: i32,
    granary: i32,
    rest: i32,

    fn measure(site: *const Site, needs: Needs) Demand {
        var d = Demand{
            .nursery = @intCast((needs.brood + 3) / 5),
            .granary = @intCast((@min(needs.stores, 1000000) + 79) / 100),
            .rest = @intCast((needs.workers + 13) / 14),
        };
        for (site.nodes[0..site.count]) |n| switch (n.kind) {
            .nursery => d.nursery -= 1,
            .granary => d.granary -= 1,
            .rest => d.rest -= 1,
            else => {},
        };
        return d;
    }

    fn active(d: Demand) bool {
        return @max(d.nursery, d.granary, d.rest) > 0;
    }

    fn chamber(d: Demand, soil: Soil, depth: i8) Kind {
        // Prefer moist, sheltered nurseries and drier, shallower stores.
        // These are soft preferences. Crowding can outweigh them.
        const nursery = if (d.nursery > 0) 50 + 10 * d.nursery - @as(i32, @intCast(@abs(soil.moisture - 78))) else -1000;
        const granary = if (d.granary > 0) 32 + @min(24, d.granary * 4) - @as(i32, @intCast(@abs(soil.moisture - 48))) - @divTrunc(@as(i32, depth), 4) else -1000;
        const rest = if (d.rest > 0) 10 + @min(18, d.rest * 2) - soil.effort else -1000;
        if (nursery >= granary and nursery >= rest) return .nursery;
        if (granary >= rest) return .granary;
        return .rest;
    }
};

// Each breakthrough is a single new excavated cell touching an older
// passage. Keep parent paths stable for workers already walking outbound.
pub const Links = struct {
    peer: [capacity]u16 = @splat(0),
    crossings: u64 = 0,

    pub fn count(links: *const Links) u16 {
        var n: u16 = 0;
        for (links.peer, 0..) |other, i| n += @intFromBool(other > i);
        return n;
    }

    pub fn stepHome(links: *Links, site: *const Site, trip: *Trip, stability: *const Stability) void {
        const before = trip.target;
        links.previewHome(site, trip, stability);
        if (trip.target != before) links.crossings +|= 1;
    }

    pub fn previewHome(links: *const Links, site: *const Site, trip: *Trip, stability: *const Stability) void {
        if (trip.distance > founding) {
            const here = trip.position(site);
            const other = links.peer[here];
            if (other != 0 and site.nodes[other].length + 1 < trip.distance) {
                trip.target = other;
                trip.distance = site.nodes[other].length;
                return;
            }
            if (stability.debris[here] != 0) return;
        }
        trip.distance -|= 1;
    }

    pub fn validate(links: *const Links, site: *const Site) !void {
        for (links.peer, 0..) |other, i| {
            if (other == 0) {
                if (i < site.count and site.nodes[i].kind == .junction) return error.InvalidLink;
                continue;
            }
            if (i <= founding or i >= site.count or other <= founding or other >= site.count or links.peer[other] != i) return error.InvalidLink;
            const a = site.nodes[i];
            const b = site.nodes[other];
            if (a.pos.dist(b.pos) != 1 or !a.complete() or !b.complete() or
                site.nodes[@min(i, other)].kind != .tunnel or site.nodes[@max(i, other)].kind != .junction or @abs(@as(i32, a.length) - b.length) < 3) return error.InvalidLink;
        }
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
            if (if (kind == .rest) @backingInt(n.kind) < 3 else n.kind != kind) continue;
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
    fn reserveFace(self: *Site, rng: *geo.rng.Rng, extend: bool, seed: u64, needs: Needs) ?u16 {
        // Prefer unfinished tips. Chambers allow another departure in a
        // different direction. No inbound workers share an excavation face.
        var chosen: ?u16 = null;
        var total: u32 = 0;
        for (self.nodes[founding..self.count], founding..) |n, i| {
            const limit: u8 = if (n.kind == .queen) 3 else if (n.kind == .tunnel) 1 else 2;
            if ((!extend and n.complete()) or n.claimed or n.closed or n.children >= limit) continue;
            const soil = needs.ground.sample(seed, n.pos, needs.humidity);
            const priority: u32 = if (!n.complete()) 24 else if (n.children == 0) 8 else 1;
            const weight = priority * (12 - @as(u32, soil.effort));
            total += weight;
            if (rng.below(total) < weight) chosen = @intCast(i);
        }
        if (chosen) |i| self.nodes[i].claimed = true;
        return chosen;
    }
    pub fn assign(self: *Site, seed: u64, id: u64, tick: u64, needs: Needs, builder: bool) Trip {
        var rng = geo.rng.at(seed, id, tick, 2);
        if (builder) {
            const extend = self.count < capacity and Demand.measure(self, needs).active();
            if (self.reserveFace(&rng, extend, seed, needs)) |target| {
                const soil = needs.ground.sample(seed, self.nodes[target].pos, needs.humidity);
                return .{ .target = target, .digging = true, .dwell = 2 + soil.effort };
            }
        }
        const target = self.choose(.rest, &rng);
        return .{ .target = target, .distance = if (tick == 0) self.nodes[target].length else 0, .dwell = if (builder) @intCast(3 + rng.below(18)) else @intCast(35 + rng.below(120)) };
    }
    // Contact with soil is local. Favor continuing the digger's heading,
    // deeper soil and clearance from other passages. No destination map.
    fn dig(self: *Site, face: u16, rng: *geo.rng.Rng, seed: u64, needs: Needs, links: *Links) ?u16 {
        const start = &self.nodes[face];
        start.claimed = false;
        if (!start.complete()) {
            start.volume += 1;
            return face;
        }
        if (self.count == capacity) return null;
        const demand = Demand.measure(self, needs);
        if (!demand.active()) return null;
        const heading = start.pos.diff(self.nodes[start.parent].pos);
        var best: i32 = -10000;
        var next: ?Point = null;
        var link: u16 = 0;
        for (0..27) |i| {
            const d = Point{ .x = @as(i8, @intCast(i % 3)) - 1, .y = @as(i8, @intCast(i / 3 % 3)) - 1, .z = @as(i8, @intCast(i / 9)) - 1 };
            const p = Point{ .x = start.pos.x + d.x, .y = start.pos.y + d.y, .z = start.pos.z + d.z };
            if (!p.inside(self.layers) or d.dot(d) == 0) continue;
            const soil = needs.ground.sample(seed, p, needs.humidity);
            var score = @as(i32, @intCast(rng.below(35))) + 8 * @as(i32, d.y) - 4 * @as(i32, soil.effort);
            var contact: u16 = 0;
            if (start.children == 0 and start.kind != .queen) score += heading.dot(d) * 18 - 6 * d.dot(d);
            if (start.kind == .queen) score += @as(i32, @abs(d.x)) * 22;
            for (self.nodes[0..self.count], 0..) |near, j| {
                if (j == face) continue;
                const gap = p.dist(near.pos);
                // A single open neighbor can become a shortcut, but don't
                // punch through the shaft or destroy the walls of rooms.
                if (gap == 1 and contact == 0 and j > founding and near.kind == .tunnel and links.peer[j] == 0 and
                    @abs(@as(i32, near.length) - start.length - 1) >= 3)
                {
                    contact = @intCast(j);
                    score += 18;
                    continue;
                }
                if (gap <= 1 or (gap <= 2 and near.parent == face)) {
                    score = -10000;
                    break;
                }
                if (gap < 6 and j != start.parent) score -= 15;
            }
            if (score > best) {
                best = score;
                next = p;
                link = contact;
            }
        }
        const pos = next orelse {
            start.closed = true;
            return null;
        };
        start.children += 1;
        const id = self.count;
        var n = Node{ .volume = 1, .pos = pos, .parent = face, .length = start.length + 1, .branch = start.branch +| 1, .kind = .tunnel };
        const soil = needs.ground.sample(seed, pos, needs.humidity);
        // A widened chamber needs intact soil around it. Favor softer
        // material and space away from the previous widened section.
        const willingness = @min(100, @as(u32, n.branch -| 3) * 6 + @as(u32, 10 - soil.effort) * 2);
        if (link != 0) {
            links.peer[id] = link;
            links.peer[link] = id;
            n.kind = .junction;
            n.branch = 0;
        } else if (n.branch >= 4 and rng.below(100) < willingness) {
            n.kind = demand.chamber(soil, pos.y);
            n.branch = 0;
        }
        self.nodes[id] = n;
        self.count += 1;
        return id;
    }

    pub fn work(self: *Site, trip: *Trip, seed: u64, id: u64, now: u64, needs: Needs, links: *Links) void {
        if (trip.dwell > 0) {
            trip.dwell -= 1;
            return;
        }
        var rng = geo.rng.at(seed, id, now, 3);
        if (self.dig(trip.target, &rng, seed, needs, links)) |new| {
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
                if (n.length != from.length + 1 or n.pos.dist(from.pos) > 3 or n.kind == .entrance or n.kind == .queen) return error.InvalidTunnel;
                if (if (n.kind == .tunnel) n.branch != from.branch +| 1 else n.branch != 0) return error.InvalidTunnel;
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

test "diggers finish required rooms, stop expanding and resume when demand changes" {
    const t = std.testing;
    var site = Site{ .layers = 5 };
    var links = Links{};
    for (0..11) |_| site.found();
    var needs = Needs{ .workers = 6, .stores = 0, .brood = 0, .humidity = 80 };
    var now: u64 = 1;
    for ([_]Kind{ .rest, .nursery, .granary }) |wanted| {
        if (wanted == .nursery) needs.brood = 4;
        if (wanted == .granary) needs.stores = 70;
        const before = site.count;
        for (0..100) |_| {
            var trip = site.assign(7, 3, now, needs, true);
            if (!trip.digging) break;
            trip.distance = site.nodes[trip.target].length;
            while (trip.digging) : (now += 1) site.work(&trip, 7, 3, now, needs, &links);
        } else return error.StillDigging;
        var rooms: usize = 0;
        for (site.nodes[before..site.count]) |node| {
            if (node.kind == .tunnel or node.kind == .junction) continue;
            try t.expectEqual(wanted, node.kind);
            try t.expect(node.complete());
            rooms += 1;
        }
        try t.expectEqual(1, rooms);
        try t.expect(!Demand.measure(&site, needs).active());
        try site.validate(0);
        try links.validate(&site);
    }
}

test "a soil layer persists across adjacent cells and digging time responds to moisture" {
    const t = std.testing;
    const at = Point{ .x = 0, .y = 5, .z = 0 };
    const mild = Soil.at(13, at, 80);
    const dry = Soil.at(13, at, 35);
    try t.expectEqual(mild, Soil.at(13, .{ .x = 1, .y = 5 }, 80));
    try t.expect(dry.moisture < mild.moisture and dry.effort > mild.effort);
    var site = Site{ .layers = 1 };
    for (0..11) |_| site.found();
    var needs = Needs{ .workers = 30, .brood = 0, .stores = 0, .humidity = 80 };
    const quick = site.assign(13, 4, 10, needs, true);
    site.nodes[founding].claimed = false;
    needs.humidity = 35;
    const slow = site.assign(13, 4, 10, needs, true);
    try t.expect(slow.dwell > quick.dwell);
    const choices = Demand{ .granary = 1, .nursery = 1, .rest = 0 };
    try t.expectEqual(.granary, choices.chamber(.{ .moisture = 45, .effort = 3 }, 6));
    try t.expectEqual(.nursery, choices.chamber(.{ .moisture = 78, .effort = 3 }, 16));
}
