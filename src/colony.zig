//! One deterministic world. Rendering and wall time stay in the hosts.
const std = @import("std");
const geo = @import("geonomos");
pub const land = @import("habitat.zig");
pub const nest = @import("nest.zig");
const Cell = land.Cell;
const A = std.mem.Allocator;
pub const hz = 8;
pub const max_ants = 10_000;
pub const brood_cost = 12;
const brood_interval = 48;
pub const stage_time = 80;
pub const hatch_delay = 3 * stage_time;
pub const limits = geo.snapshot.Limits{ .bytes = 512 * 1024, .slots = max_ants, .events = hatch_delay / brood_interval };
const Worker = struct {
    cell: Cell = land.nest,
    previous: Cell = land.nest,
    cargo: bool = false,
    nurse: bool = false,
    age: u16 = 0,
    search_left: u16 = 0,
    source: Cell = land.nest,
    memory: u16 = 0,
    trip: nest.Trip = .{},

    // Reassess at the entrance between bouts, never abandon cargo.
    // Young workers tend to stay inside. Older workers explore more.
    // A fresh trail or the memory of a find recruits more searchers.
    fn chooseTask(ant: *Worker, s: *Colony, seed: u64, id: u64, now: u64, count: usize) void {
        var r = geo.rng.at(seed, id, now, 6);
        var cue: u16 = 0;
        if (s.sensing) {
            for (0..8) |d| cue = @max(cue, s.ground.trail[land.neighbor(land.nest, d)]);
        }
        const maturity = @min(ant.age, 1200);
        const urgency: u32 = if (count <= 8) 25 else 0;
        const recall: u32 = if (ant.memory > 0) 25 else 0;
        const forage = 8 + maturity / 45 + @min(20, cue / 800) + urgency + recall;
        ant.nurse = r.below(100) >= forage;
        if (!ant.nurse) {
            ant.trip = .{};
            ant.search_left = @intCast(90 + r.below(121));
            return;
        }
        ant.search_left = 0;
        const dig = r.below(100) < (if (count <= 8) @as(u32, 65) else 12 + (1200 - maturity) / 80);
        ant.trip = s.site.assign(seed, id, now, count, dig);
    }
};
const Queen = struct {
    node: u16 = 0,
    cell: Cell = land.nest,
    soil: bool = false,
    work: u8 = 0,

    pub fn settled(q: Queen, site: *const nest.Site) bool {
        return !q.soil and q.node == nest.founding and site.nodes[nest.founding].complete();
    }
    // Walk back through the existing shaft after every load. Egg laying
    // starts only once the last load is out and the queen has returned.
    fn act(q: *Queen, site: *nest.Site, ground: *land.Ground) void {
        if (q.settled(site)) return;
        if (q.soil) {
            if (q.node > 0) {
                q.node -= 1;
            } else if (q.cell == land.nest) {
                q.cell = ground.unloadingCell(site.excavated());
            } else {
                ground.unload(q.cell, site.excavated());
                q.soil = false;
            }
        } else if (q.cell != land.nest) {
            q.cell = land.nest;
        } else if (q.node + 1 < site.count) {
            q.node += 1;
        } else {
            q.work += 1;
            if (q.work == 4) {
                site.found();
                q.node = site.count - 1;
                q.work = 0;
                q.soil = true;
            }
        }
    }
};
const Colony = struct {
    queen: Queen = .{},
    ground: land.Ground,
    founding: u16,
    supplied: u64 = 0,
    delivered: u64 = 0,
    stored: u64 = 0,
    decay: u8 = 3,
    sensing: bool = true,
    site: nest.Site,
    reserves: u8 = 0,
};
const World = geo.World(Colony, Worker, u16, .{ .name = "ANTS".*, .version = 1 });
pub const Tool = enum(u8) { food, rock, clear, remove_food };
pub const Totals = struct { carrying: usize = 0, available: u64 = 0, deposited: u32 = 0, hauling: u32 = 0 };

pub const Game = struct {
    a: A,
    world: World,
    map: geo.route.Map,
    home: geo.flow.Field,
    intents: [max_ants]Cell = undefined,
    scratch: land.Trail = undefined,

    pub fn start(a: A, seed: u64, workers: usize) !*Game {
        return create(a, seed, workers, nest.default_depth);
    }
    pub fn create(a: A, seed: u64, workers: usize, layers: u8) !*Game {
        if (layers == 0 or layers > nest.max_depth) return error.InvalidDepth;
        if (workers > max_ants) return error.InvalidPopulation;
        var world = try World.init(a, hz, seed, .{ .founding = @intCast(workers), .ground = .meadow(), .site = .{ .layers = layers }, .reserves = if (workers == 0) 6 else 0 });
        errdefer world.deinit();
        for (world.state.ground.food) |n| world.state.supplied += n;
        if (workers > 0) {
            const s = &world.state;
            while (!s.queen.settled(&s.site)) s.queen.act(&s.site, &s.ground);
        }
        try world.entities.reserve(workers);
        for (0..workers) |i| {
            var rng = geo.rng.at(seed, i, 0, 7);
            var ant = Worker{ .age = @intCast(rng.below(2001)) };
            ant.chooseTask(&world.state, seed, i, 0, workers);
            _ = try world.entities.spawn(ant);
        }
        return attach(a, world);
    }
    // The field borrows a stable Map pointer. The caller transfers World
    // ownership only after all derived structures have been constructed.
    fn attach(a: A, world: World) !*Game {
        const g = try a.create(Game);
        errdefer a.destroy(g);
        g.* = .{ .a = a, .world = world, .map = try .init(a, land.width, land.height), .home = .{ .allocator = a } };
        errdefer g.map.deinit();
        errdefer g.home.deinit();
        try g.home.reserve(land.size, land.size * 8 + 1);
        var weights: [land.size]u16 = undefined;
        for (&weights, world.state.ground.terrain) |*w, v| w.* = @intFromBool(v == .soil);
        try g.map.setWeights(&weights);
        try g.rebuild();
        try g.validate();
        return g;
    }
    pub fn destroy(g: *Game) void {
        g.home.deinit();
        g.map.deinit();
        g.world.deinit();
        g.a.destroy(g);
    }
    pub fn save(g: *const Game, a: A) ![]u8 {
        return g.world.save(a, limits);
    }
    pub fn load(a: A, data: []const u8) !*Game {
        var world = try World.load(a, data, limits);
        errdefer world.deinit();
        return attach(a, world);
    }
    pub fn totals(g: *const Game) Totals {
        var result = Totals{};
        result.hauling = @intFromBool(g.world.state.queen.soil);
        for (g.world.entities.rows()) |row| {
            result.carrying += @intFromBool(row.value.cargo);
            result.hauling += @intFromBool(row.value.trip.soil);
        }
        for (g.world.state.ground.spoil) |amount| result.deposited += amount;
        for (g.world.state.ground.food) |n| result.available += n;
        return result;
    }
    pub fn validate(g: *const Game) !void {
        const w = &g.world;
        const s = &w.state;
        const n = w.entities.count();
        if (w.clock.hz != hz or w.clock.speed_milli != 1000 or w.clock.pending != 0 or w.clock.phase != 0 or w.clock.paused or w.clock.tick > std.math.maxInt(u64) - hatch_delay) return error.InvalidTime;
        if (n < s.founding or n + w.queue.count() > max_ants or w.entities.slots.items.len != n) return error.InvalidPopulation;
        if (s.decay < 1 or s.decay > 20) return error.InvalidEnvironment;
        try s.site.validate(s.stored);
        const q = s.queen;
        if (q.node >= s.site.count or q.node > nest.founding or q.cell >= land.size or q.work >= 4 or
            (q.cell != land.nest and (q.node != 0 or !land.within(q.cell, land.nest, 2) or s.ground.terrain[q.cell] != .soil)) or
            (q.soil and s.site.count == 1) or
            (!q.settled(&s.site) and (n != 0 or w.queue.count() != 0 or s.site.count > nest.founding + 1))) return error.InvalidShaft;
        const t = g.totals();
        if (t.deposited + t.hauling != s.site.excavated()) return error.MissingSoil;
        var claims: [nest.capacity]bool = @splat(false);

        for (w.entities.rows()) |row| {
            const ant = row.value;
            if (!ant.trip.valid(&s.site, ant.nurse, ant.cargo) or (ant.trip.target != 0 and ant.cell != land.nest and !(ant.trip.returning and ant.nurse and ant.trip.distance == 0 and land.within(ant.cell, land.nest, 2)))) return error.InvalidTrip;
            if (ant.source >= land.size or ant.memory > 360 or ant.search_left > 210 or (ant.nurse and ant.search_left != 0)) return error.InvalidWorker;
            if (ant.trip.digging) {
                if (claims[ant.trip.target] or ant.trip.target < nest.founding) return error.InvalidClaim;
                claims[ant.trip.target] = true;
            }

            if (ant.cell >= land.size or ant.previous >= land.size or !land.within(ant.cell, ant.previous, 2) or @abs(@as(i32, ant.cell % land.width) - @as(i32, ant.previous % land.width)) > 1 or @abs(@as(i32, ant.cell / land.width) - @as(i32, ant.previous / land.width)) > 1 or s.ground.terrain[ant.cell] != .soil) return error.InvalidWorker;
        }

        for (s.site.nodes[0..s.site.count], 0..) |node, i| if (node.claimed != claims[i]) return error.InvalidClaim;
        for (s.ground.terrain, 0..) |kind, i| {
            if (land.within(@intCast(i), land.nest, 2) and kind != .soil) return error.InvalidGround;
            if (s.ground.spoil[i] > 0 and (i == land.nest or kind != .soil or !s.ground.stable(@intCast(i)))) return error.InvalidPile;
            if ((s.ground.food[i] > 0 and land.within(@intCast(i), land.nest, 2)) or s.ground.food[i] > 200 or (kind != .soil and (s.ground.food[i] != 0 or s.ground.trail[i] != 0))) return error.InvalidGround;
        }
        const invested = n - s.founding + w.queue.count();
        if (w.queue.next_serial != invested) return error.InvalidBrood;
        for (w.queue.pending(), 0..) |entry, i| {
            if (entry.value >= s.site.count or (entry.value != nest.founding and s.site.nodes[entry.value].kind != .nursery) or entry.tick <= w.clock.tick or entry.tick - w.clock.tick > hatch_delay or entry.tick % brood_interval != 0 or entry.tick < hatch_delay + brood_interval) return error.InvalidBrood;
            for (w.queue.pending()[0..i]) |other| if (entry.tick == other.tick) return error.InvalidBrood;
        }

        const free: usize = if (s.founding == 0) @min(6, invested) else 0;
        if (s.reserves + @as(usize, free) != (if (s.founding == 0) @as(usize, 6) else 0)) return error.InvalidBrood;
        if (@as(u128, s.stored) + (invested - free) * brood_cost != s.delivered or @as(u128, s.delivered) + t.available + t.carrying != s.supplied) return error.UnbalancedFood;
    }
    fn rebuild(g: *Game) !void {
        try g.home.rebuildBounded(&g.map, &.{land.nest}, .{});
        for (g.map.grid.cells, 0..) |cell, i| if (cell.weight != 0 and try g.home.step(i) == null) return error.Disconnected;
    }
    pub fn edit(g: *Game, tool: Tool, index: usize) !void {
        if (index >= land.size) return error.Outside;
        const p: Cell = @intCast(index);
        const s = &g.world.state;
        const ground = &s.ground;
        const kind = ground.terrain[p];
        if (kind == .water or land.within(p, land.nest, 2)) return error.Protected;
        if (tool == .remove_food) {
            var removed: u64 = 0;
            for (&ground.food, 0..) |*n, i| if (land.within(@intCast(i), p, 2)) {
                removed += n.*;
                n.* = 0;
            };
            if (removed == 0) return error.NoFood;
            s.supplied -= removed;
            return;
        }
        if (tool == .food) {
            if (kind != .soil) return error.Occupied;
            if (s.supplied > std.math.maxInt(u64) - 364) return error.FoodOverflow;
            const amount = ground.seedFood(p);
            if (amount == 0) return error.Full;
            s.supplied += amount;
            return;
        }
        if (tool == .rock) {
            if (kind != .soil or ground.food[p] != 0 or ground.spoil[p] != 0) return error.Occupied;
            for (g.world.entities.rows()) |row| if (row.value.cell == p) return error.Occupied;
        } else if (kind != .stone) return error.NoStone;
        try g.map.setWeight(p, @intFromBool(tool == .clear));
        g.rebuild() catch |err| {
            try g.map.setWeight(p, @intFromBool(kind == .soil));
            try g.rebuild();
            return err;
        };
        ground.terrain[p] = if (tool == .rock) .stone else .soil;
        ground.trail[p] = 0;
        if (tool == .clear) ground.settle();
    }

    // Explorers know their heading and neighboring scent, never the
    // location of a distant food source. Carriers and tired scouts use the home field.
    fn explore(g: *const Game, ant: Worker, id: u64) Cell {
        const w = &g.world;
        const ground = &w.state.ground;
        const p = ant.cell;
        if (ground.food[p] > 0) return p;
        var rng = geo.rng.at(w.seed, id, w.clock.tick, 1);
        const vx = @as(i32, p % land.width) - @as(i32, ant.previous % land.width);
        const vy = @as(i32, p / land.width) - @as(i32, ant.previous / land.width);
        const follow = rng.below(100) < 82 and w.state.sensing;
        var weights: [8]u32 = @splat(0);
        var sum: u32 = 0;
        var mask = g.map.grid.cells[p].steps;
        while (mask != 0) : (mask &= mask - 1) {
            const d = @ctz(mask);
            const q = land.neighbor(p, d);
            const dot = vx * land.dx[d] + vy * land.dy[d];
            var weight: u32 = if (q == ant.previous) 1 else if (dot > 0) 48 else if (dot == 0) 10 else 3;
            if (follow and g.home.steps.items[q].cost > g.home.steps.items[p].cost)
                weight += @min(2400, ground.trail[q] / 4);
            if (ant.memory > 0) {
                // A fading bearing toward the last successful patch.
                // Obstacles and depletion elsewhere are still unknown.
                const tx = @as(i32, ant.source % land.width) - @as(i32, p % land.width);
                const ty = @as(i32, ant.source / land.width) - @as(i32, p / land.width);
                const bearing = std.math.sign(tx) * land.dx[d] + std.math.sign(ty) * land.dy[d];
                if (bearing > 0) weight += @as(u32, @intCast(bearing)) * ant.memory / 2;
            }
            if (ground.food[q] > 0) weight += 100_000;
            // Climbing a loose slope competes with trail strength.
            weight = @max(1, weight / (1 + @as(u32, ground.spoil[q] -| ground.spoil[p])));
            weights[d] = weight;
            sum += weight;
        }
        if (sum == 0) return p;
        var pick = rng.below(sum);
        for (weights, 0..) |weight, d| {
            if (pick < weight) return land.neighbor(p, d);
            pick -= weight;
        }
        unreachable;
    }

    fn decide(g: *Game, _: usize, first: usize, end: usize) void {
        for (g.world.entities.rows()[first..end], first..) |row, i| {
            const ant = row.value;
            g.intents[i] = if (ant.trip.target != 0 or (ant.cell == land.nest and ant.search_left == 0)) land.nest else if (ant.cargo or ant.search_left == 0) @intCast(g.home.steps.items[ant.cell].next) else g.explore(ant, row.id.key());
        }
    }
    pub fn step(g: *Game) !void {
        g.decide(0, 0, g.world.entities.count());
        try g.commit();
    }
    pub fn parallelStep(g: *Game, io: std.Io, threads: usize) !void {
        try geo.jobs.each(io, threads, g.world.entities.count(), g, decide);
        try g.commit();
    }
    // Resolve competition in stable entity order. Only this phase writes
    // resources, pheromone, the registry and the brood queue.
    fn commit(g: *Game) !void {
        const w = &g.world;
        const s = &w.state;
        const ground = &s.ground;
        if (w.clock.tick >= std.math.maxInt(u64) - hatch_delay) return error.TickOverflow;
        try w.entities.reserve(w.entities.count() + w.queue.count());
        try w.queue.heap.ensureTotalCapacity(g.a, limits.events);
        const now = try w.clock.step();
        const site = &s.site;
        s.queen.act(site, ground);
        if (now % 3 == 0) ground.disperse(&g.scratch, s.decay);
        for (w.entities.rowsMut(), 0..) |*row, i| {
            const ant = &row.value;
            ant.age +|= 1;
            ant.memory -|= 1;
            if (ant.trip.target != 0) {
                ant.previous = ant.cell;
                const trip = &ant.trip;
                if (trip.returning) {
                    trip.distance -|= 1;
                    if (trip.distance == 0) {
                        if (trip.soil) {
                            // Carry the load onto a real surface cell, put
                            // it down, then walk back to the entrance.
                            const direction: usize = @intCast((now +% row.id.key()) % 8);
                            if (ant.cell == land.nest) {
                                ant.cell = ground.unloadingCell(direction);
                            } else {
                                ground.unload(ant.cell, direction);
                                trip.soil = false;
                            }
                            continue;
                        }
                        ant.cell = land.nest;
                        ant.chooseTask(s, w.seed, row.id.key(), now, w.entities.count());
                    }
                } else {
                    const end = site.nodes[trip.target].length;
                    if (trip.distance < end) trip.distance += 1;
                    if (trip.distance == end) {
                        if (trip.digging) {
                            site.work(trip, w.seed, row.id.key(), now);
                            continue;
                        }
                        if (ant.cargo) {
                            ant.cargo = false;
                            s.delivered += 1;
                            s.stored += 1;
                            site.nodes[trip.target].stock += 1;
                        }
                        if (trip.dwell > 0) trip.dwell -= 1 else trip.returning = true;
                    }
                }
                continue;
            }
            ant.previous = ant.cell;
            ant.cell = g.intents[i];
            if (ant.cargo) {
                ground.trail[ant.previous] +|= 1800;
                if (ant.cell == land.nest) {
                    var rng = geo.rng.at(w.seed, row.id.key(), now, 4);
                    ant.trip = .{ .target = site.choose(.granary, &rng) };
                }
            } else if (ground.food[ant.cell] > 0) {
                ground.food[ant.cell] -= 1;
                ant.cargo = true;
                ant.source = ant.cell;
                ant.memory = 360;
            } else {
                ant.search_left -|= 1;
                if (ant.cell == ant.source) ant.memory = 0;
                if (ant.search_left == 0 and ant.cell == land.nest) ant.chooseTask(s, w.seed, row.id.key(), now, w.entities.count());
            }
        }
        while (w.popDue()) |event| {
            const target = event.value;
            _ = try w.entities.spawn(.{ .nurse = true, .trip = .{ .target = target, .distance = site.nodes[target].length, .returning = true } });
        }
        if (s.queen.settled(site) and now % brood_interval == 0 and (s.reserves > 0 or s.stored >= brood_cost) and w.entities.count() + w.queue.count() < max_ants) {
            var rng = geo.rng.at(w.seed, 0, now, 5);
            _ = try w.scheduleAfter(hatch_delay, site.choose(.nursery, &rng));
            if (s.reserves > 0) s.reserves -= 1 else {
                site.feed(brood_cost);
                s.stored -= brood_cost;
            }
        }
    }
};
