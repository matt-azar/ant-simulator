//! One deterministic world. Rendering and wall time stay in the hosts.
const std = @import("std");
const geo = @import("geonomos");
pub const land = @import("habitat.zig");
pub const life = @import("physiology.zig");
pub const nest = @import("nest.zig");
const Cell = land.Cell;
const A = std.mem.Allocator;
pub const hz = 8;
pub const max_ants = 10_000;
pub const rearing = @import("rearing.zig");
pub const limits = geo.snapshot.Limits{ .bytes = 1536 * 1024, .slots = max_ants, .events = 5 };
const off_wall = 4;
const Move = struct { cell: Cell, edge: u8 = off_wall, homing: bool = false };
const Worker = struct {
    cell: Cell = land.nest,
    previous: Cell = land.nest,
    cargo: bool = false,
    nurse: bool = false,
    age: u16 = 0,
    homing: bool = false,
    edge: u8 = off_wall, // Compass direction to probe first when following a wall.
    source: Cell = land.nest,
    memory: u16 = 0,
    trip: nest.Trip = .{},
    body: life.Body = .{},
    last_store: u16 = 0,

    small: bool = false,

    pub fn resting(ant: Worker, site: *const nest.Site) bool {
        const t = ant.trip;
        return ant.nurse and !t.digging and !t.returning and t.dwell > 0 and t.distance == site.nodes[t.target].length;
    }

    // Reassess at the entrance between bouts, never abandon cargo.
    // Young workers tend to stay inside. Older workers explore more.
    // A fresh trail or the memory of a find recruits more searchers.
    fn chooseTask(ant: *Worker, s: *Colony, seed: u64, id: u64, now: u64, count: usize) void {
        var r = geo.rng.at(seed, id, now, 6);
        var cue: u16 = 0;
        if (s.sensing) {
            for (0..8) |d| cue = @max(cue, s.ground.trail[land.neighbor(land.nest, d)]);
        }
        // Finish deliveries before seeking an indoor meal or a rest.
        // If a meal is unavailable a hungry worker can search outside.
        const hungry = ant.body.hungry();
        const seek_meal = hungry and ant.last_store != 0;
        if (ant.homing or ant.body.fatigue >= life.tired or seek_meal) {
            ant.nurse = true;
            ant.homing = false;
            ant.trip = .{ .target = if (seek_meal) ant.last_store else s.site.choose(.rest, &r), .dwell = @intCast(@min(220, 16 + ant.body.fatigue / 8)) };
            return;
        }
        // Recruit some returning workers to excavate fallen material.
        // Other workers keep foraging and caring for brood.
        if (s.stability.blocked > 0 and r.below(100) < 35) {
            if (s.stability.firstBlock(&s.site)) |target| {
                ant.nurse = true;
                ant.trip = .{ .target = target };
                return;
            }
        }
        const maturity = @min(ant.age, 1200);
        const urgency: u32 = if (count <= 8) 25 else 0;
        const recall: u32 = if (ant.memory > 0) 25 else 0;
        const need: u32 = if (hungry or ant.body.thirsty()) 38 else 0;
        const forage = 8 + need + maturity / 45 + @min(20, cue / 800) + urgency + recall;
        ant.nurse = r.below(100) >= forage;
        if (!ant.nurse) {
            ant.trip = .{};
            return;
        }
        const dig = r.below(100) < (if (count <= 8) @as(u32, 65) else 12 + (1200 - maturity) / 80);
        ant.trip = s.site.assign(seed, id, now, s.needs(count), dig);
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
    fn act(q: *Queen, site: *nest.Site, ground: *land.Ground, slope: u16) void {
        if (q.settled(site)) return;
        if (q.soil) {
            if (q.node > 0) {
                q.node -= 1;
            } else if (q.cell == land.nest) {
                q.cell = ground.unloadingCell(site.excavated());
            } else {
                ground.unloadAt(q.cell, site.excavated(), slope);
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
    decay: u16 = 100, // hundredths of one percent per diffusion pass
    evaporation: land.Trail = @splat(0),
    sensing: bool = true,
    site: nest.Site,
    family: rearing.Family,
    // An opened unit may feed several workers at this chamber.
    portions: [nest.capacity]u16 = @splat(0),
    loose: [nest.capacity]u16 = @splat(0),
    meals: u64 = 0,
    metabolized: u64 = 0,
    remains: u64 = 0,
    lost_cargo: u64 = 0,
    deaths: [3]u32 = @splat(0),
    exchanges: u64 = 0,

    links: nest.Links = .{},
    stability: nest.Stability = .{},

    fn needs(s: *const Colony, workers: usize) nest.Needs {
        return .{ .ground = &s.stability.ground, .workers = workers, .brood = s.family.count, .stores = s.stored, .humidity = s.family.climate.humidity };
    }

    pub fn fatalities(s: *const Colony) u64 {
        return @as(u64, s.deaths[0]) + s.deaths[1] + s.deaths[2];
    }
    fn dine(s: *Colony, node: u16, body: *life.Body, provisioning: bool) void {
        const room = &s.site.nodes[node];
        if (!body.hungry() and !(provisioning and body.crop < life.capacity * 3 / 4)) return;
        const portion = &s.portions[node];
        if (portion.* == 0 and room.stock > 0) {
            room.stock -= 1;
            s.stored -= 1;
            s.meals += 1;
            portion.* = life.capacity;
        }
        const amount = @min(portion.*, life.capacity - body.crop);
        body.eat(amount);
        portion.* -= amount;
    }
};
const World = geo.World(Colony, Worker, u16, .{ .name = "ANTS".*, .version = 7 });
const StateV6 = struct {
    queen: Queen = .{},
    ground: land.Ground,
    founding: u16,
    supplied: u64 = 0,
    delivered: u64 = 0,
    stored: u64 = 0,
    decay: u16 = 100, // hundredths of one percent per diffusion pass
    evaporation: land.Trail = @splat(0),
    sensing: bool = true,
    site: nest.Site,
    family: rearing.Family,
    // An opened unit may feed several workers at this chamber.
    portions: [nest.capacity]u16 = @splat(0),
    loose: [nest.capacity]u16 = @splat(0),
    meals: u64 = 0,
    metabolized: u64 = 0,
    remains: u64 = 0,
    lost_cargo: u64 = 0,
    deaths: [3]u32 = @splat(0),
    exchanges: u64 = 0,

    links: nest.Links = .{},
    stability: nest.StabilityV6 = .{},
};
const WorldV6 = geo.World(StateV6, Worker, u16, .{ .name = "ANTS".*, .version = 6 });
const StateV5 = struct {
    queen: Queen = .{},
    ground: land.OldGround,
    founding: u16,
    supplied: u64 = 0,
    delivered: u64 = 0,
    stored: u64 = 0,
    decay: u16 = 100, // hundredths of one percent per diffusion pass
    evaporation: [land.old_size]u16 = @splat(0),
    sensing: bool = true,
    site: nest.Site,
    family: rearing.Family,
    // An opened unit may feed several workers at this chamber.
    portions: [nest.capacity]u16 = @splat(0),
    loose: [nest.capacity]u16 = @splat(0),
    meals: u64 = 0,
    metabolized: u64 = 0,
    remains: u64 = 0,
    lost_cargo: u64 = 0,
    deaths: [3]u32 = @splat(0),
    exchanges: u64 = 0,
    links: nest.Links = .{},
};
const WorldV5 = geo.World(StateV5, Worker, u16, .{ .name = "ANTS".*, .version = 5 });
const StateV4 = struct {
    queen: Queen = .{},
    ground: land.OldGround,
    founding: u16,
    supplied: u64 = 0,
    delivered: u64 = 0,
    stored: u64 = 0,
    decay: u16 = 100, // hundredths of one percent per diffusion pass
    evaporation: [land.old_size]u16 = @splat(0),
    sensing: bool = true,
    site: nest.Site,
    family: rearing.Family,
    // An opened unit may feed several workers at this chamber.
    portions: [nest.capacity]u16 = @splat(0),
    loose: [nest.capacity]u16 = @splat(0),
    meals: u64 = 0,
    metabolized: u64 = 0,
    remains: u64 = 0,
    lost_cargo: u64 = 0,
    deaths: [3]u32 = @splat(0),
    exchanges: u64 = 0,
};
const WorldV4 = geo.World(StateV4, Worker, u16, .{ .name = "ANTS".*, .version = 4 });
// Earlier saves used whole percentages and a countdown for each search.
const StateV3 = struct {
    queen: Queen = .{},
    ground: land.OldGround,
    founding: u16,
    supplied: u64 = 0,
    delivered: u64 = 0,
    stored: u64 = 0,
    decay: u8 = 3,
    sensing: bool = true,
    site: nest.Site,
    family: rearing.Family,
    // An opened unit may feed several workers at this chamber.
    portions: [nest.capacity]u16 = @splat(0),
    loose: [nest.capacity]u16 = @splat(0),
    meals: u64 = 0,
    metabolized: u64 = 0,
    remains: u64 = 0,
    lost_cargo: u64 = 0,
    deaths: [3]u32 = @splat(0),
    exchanges: u64 = 0,
};
const WorkerV3 = struct {
    cell: Cell = land.nest,
    previous: Cell = land.nest,
    cargo: bool = false,
    nurse: bool = false,
    age: u16 = 0,
    search_left: u16 = 0,
    source: Cell = land.nest,
    memory: u16 = 0,
    trip: nest.Trip = .{},
    body: life.Body = .{},
    last_store: u16 = 0,

    small: bool = false,
};
const WorldV3 = geo.World(StateV3, WorkerV3, u16, .{ .name = "ANTS".*, .version = 3 });
const StateV2 = struct {
    queen: Queen = .{},
    ground: land.OldGround,
    founding: u16,
    supplied: u64 = 0,
    delivered: u64 = 0,
    stored: u64 = 0,
    decay: u8 = 3,
    sensing: bool = true,
    site: nest.Site,
    reserves: u8 = 0,
    // An opened unit may feed several workers at this chamber.
    portions: [nest.capacity]u16 = @splat(0),
    loose: [nest.capacity]u16 = @splat(0),
    meals: u64 = 0,
    metabolized: u64 = 0,
    remains: u64 = 0,
    lost_cargo: u64 = 0,
    deaths: [3]u32 = @splat(0),
    exchanges: u64 = 0,
};
const WorkerV2 = struct {
    cell: Cell = land.nest,
    previous: Cell = land.nest,
    cargo: bool = false,
    nurse: bool = false,
    age: u16 = 0,
    search_left: u16 = 0,
    source: Cell = land.nest,
    memory: u16 = 0,
    trip: nest.Trip = .{},
    body: life.Body = .{},
    last_store: u16 = 0,
};
const WorldV2 = geo.World(StateV2, WorkerV2, u16, .{ .name = "ANTS".*, .version = 2 });
// Version one had no physiology or deaths. Restore the exact registry
// order and random stream IDs, then start each body with a full crop.
const OldWorker = struct {
    cell: Cell = land.nest,
    previous: Cell = land.nest,
    cargo: bool = false,
    nurse: bool = false,
    age: u16 = 0,
    search_left: u16 = 0,
    source: Cell = land.nest,
    memory: u16 = 0,
    trip: nest.Trip = .{},
};
const OldState = struct {
    queen: Queen = .{},
    ground: land.OldGround,
    founding: u16,
    supplied: u64 = 0,
    delivered: u64 = 0,
    stored: u64 = 0,
    decay: u8 = 3,
    sensing: bool = true,
    site: nest.Site,
    reserves: u8 = 0,
};

const OldWorld = geo.World(OldState, OldWorker, u16, .{ .name = "ANTS".*, .version = 1 });
// Dispatch directly after the current decoder reports UnsupportedVersion.
// Nested fallbacks would keep several large worlds on the native stack.
// The selected decoder still verifies the full Geonomos header and CRC.
fn upgrade(a: A, bytes: []const u8) !World {
    const version = std.mem.readInt(u32, bytes[8..12], .little);
    inline for (.{ OldWorld, WorldV2, WorldV3, WorldV4, WorldV5, WorldV6 }, 1..) |Legacy, v| {
        if (version == v) return readLegacy(Legacy, a, bytes);
    }
    return error.UnsupportedVersion;
}

noinline fn readLegacy(comptime Legacy: type, a: A, bytes: []const u8) !World {
    var old = try Legacy.load(a, bytes, limits);
    defer old.deinit();
    return migrate(a, &old);
}

fn migrate(a: A, old: anytype) !World {
    const original = old.state.founding;
    var state = Colony{ .founding = original, .ground = .{}, .site = old.state.site, .family = rearing.Family.init(old.seed, original == 0) };
    inline for (@typeInfo(@TypeOf(old.state)).@"struct".field_names) |name| {
        if (comptime @hasField(Colony, name) and !std.mem.eql(u8, name, "stability") and !std.mem.eql(u8, name, "ground") and !std.mem.eql(u8, name, "evaporation")) @field(state, name) = @field(old.state, name);
    }
    if (comptime @TypeOf(old.state) == StateV6) {
        state.ground = old.state.ground;
        state.evaporation = old.state.evaporation;
        const st = &state.stability;
        inline for (@typeInfo(nest.StabilityV6).@"struct".field_names) |name| {
            @field(st, name) = @field(old.state.stability, name);
        }
        st.initial_water = 0;
        for (st.ground.layers) |v| st.initial_water += v;
    } else {
        state.queen.cell = try land.expand(state.queen.cell);
        // Preserve every old cell. New ground outside a saved meadow is empty.
        for (0..land.old_size) |i| {
            const j = try land.expand(@intCast(i));
            inline for (.{ "terrain", "food", "trail", "spoil" }) |field| @field(state.ground, field)[j] = @field(old.state.ground, field)[i];
            if (comptime @hasField(@TypeOf(old.state), "evaporation")) state.evaporation[j] = old.state.evaporation[i];
        }
    }
    if (comptime !@hasField(@TypeOf(old.state), "evaporation")) {
        if (old.state.decay < 1 or old.state.decay > 20) return error.InvalidEnvironment;
        state.decay *= 100;
    }
    if (comptime @hasField(@TypeOf(old.state), "family")) {
        if (old.queue.count() != 0 or old.queue.next_serial != 0) return error.InvalidBrood;
    } else try restoreEarlyBrood(&state, old);
    var w = try World.init(a, hz, old.seed, state);
    errdefer w.deinit();
    w.clock = old.clock;
    try w.entities.reserve(old.entities.slots.items.len);
    try w.entities.slots.appendSlice(a, old.entities.slots.items);
    w.entities.free = old.entities.free;
    for (old.entities.rows()) |row| {
        var ant = Worker{ .body = life.Body.init(w.seed, row.id.key(), 0) };
        inline for (@typeInfo(@TypeOf(row.value)).@"struct".field_names) |name| {
            if (comptime @hasField(Worker, name)) @field(ant, name) = @field(row.value, name);
        }
        if (comptime @TypeOf(old.state) != StateV6) {
            ant.cell = try land.expand(ant.cell);
            ant.previous = try land.expand(ant.previous);
            ant.source = try land.expand(ant.source);
        }
        if (comptime @hasField(@TypeOf(row.value), "search_left")) {
            if (row.value.search_left > 210 or (ant.nurse and row.value.search_left != 0)) return error.InvalidWorker;
            ant.homing = !ant.nurse and !ant.cargo and ant.trip.target == 0 and row.value.search_left == 0;
        }
        if (comptime @TypeOf(row.value) == OldWorker) ant.body.lifespan = @max(ant.body.lifespan, ant.age +| 1);
        w.entities.dense.appendAssumeCapacity(.{ .id = row.id, .value = ant });
    }
    return w;
}

fn restoreEarlyBrood(state: *Colony, old: anytype) !void {
    const original = state.founding;
    const total = old.entities.count() + state.fatalities();
    if (total < original) return error.InvalidPopulation;
    const emerged = total - original;
    const f = &state.family;
    f.laid = emerged + old.queue.count();
    const free: u64 = if (original == 0) @min(6, f.laid) else 0;
    if (old.queue.next_serial != f.laid or old.state.reserves + @as(u64, free) != (if (original == 0) @as(u64, 6) else 0)) return error.InvalidBrood;
    f.legacy_paid = (f.laid - free) * 12;
    f.adult_crops = emerged * life.capacity;
    f.energy -= @intCast(free * 4608);
    f.initial = f.energy + f.adult_crops;
    f.age = @intCast(@min(f.lifespan - 1, old.clock.tick));
    // Old eggs were paid in full. Carry that credit forward so they
    // still develop by stage without charging the colony twice.
    for (old.queue.pending()) |event| {
        if (event.tick <= old.clock.tick or event.tick - old.clock.tick > 240 or event.tick % 48 != 0 or event.tick < 288 or event.value >= state.site.count or (event.value != 5 and state.site.nodes[event.value].kind != .nursery)) return error.InvalidBrood;
        const elapsed = 240 - (event.tick - old.clock.tick);
        var b = rearing.Young{ .id = event.serial + 1, .node = event.value, .small = original == 0 and event.serial < 6, .stage = @fromBackingInt(@intCast(elapsed / 80)) };
        b.growth = @intCast(elapsed % 80 * b.duration() / 80);
        if (b.stage == .pupa) b.fed = b.need() else if (b.stage == .larva) b.fed = @intCast((elapsed % 80 * (b.need() / 256) / 80) * 256);
        b.prepaid = b.need() - b.fed;
        f.initial += 512 + @as(u64, b.need());
        f.young[f.count] = b;
        f.count += 1;
    }
}
pub const Tool = enum(u8) { food, wall, clear, remove_food };
pub const Totals = struct { carrying: usize = 0, available: u64 = 0, deposited: u32 = 0, hauling: u32 = 0, loose: u32 = 0 };

pub const Game = struct {
    a: A,
    world: World,
    map: geo.route.Map,
    home: geo.flow.Field,
    intents: [max_ants]Move = undefined,
    odor: [land.size]u8 = undefined,
    scratch: land.Trail = undefined,
    dead: [max_ants]bool = undefined,

    // Passage usage lasts one tick. Workers reserve arrivals only after
    // gaining a foothold. Separate lanes let return traffic leave a queue.
    surface_lane: [land.size]geo.physics.Passage = @splat(.{}),
    touched: [max_ants]Cell = undefined,
    used: usize = 0,
    gallery: [2][nest.capacity]geo.physics.Passage = @splat(@splat(.{})),

    fn resetTraffic(g: *Game) void {
        for (g.touched[0..g.used]) |cell| g.surface_lane[cell] = .{};
        g.used = 0;
        for (&g.gallery) |*lane| @memset(lane[0..g.world.state.site.count], .{});
    }

    fn phase(now: u64, id: u64) u8 {
        return @intCast(((now % 100) * 37 + (id % 100) * 53) % 100);
    }

    fn walkSurface(g: *Game, ant: *Worker, to: Cell, cycle: u8) bool {
        if (to == land.nest or to == ant.cell) return true;
        const s = &g.world.state;
        const rise = s.ground.spoil[to] -| s.ground.spoil[ant.cell];
        const wet = s.stability.ground.layers[0] -| 75;
        const grip = 100 - wet * 2;
        const grade: u8 = @intCast(@min(100, (rise -| 1) *| 25));
        if (!geo.physics.canStep(grip, if (ant.cargo) 50 else 0, grade, cycle)) return false;
        const lane = &g.surface_lane[to];
        if (lane.used == 0) {
            g.touched[g.used] = to;
            g.used += 1;
        }
        if (!lane.admit(8, if (ant.cargo) 2 else 1)) return false;
        if (rise > 0) ant.body.fatigue +|= if (ant.cargo) @as(u16, 2) else 1;
        return true;
    }

    fn walkTunnel(g: *Game, ant: *Worker, next: nest.Trip, cycle: u8) bool {
        const s = &g.world.state;
        const t = ant.trip;
        if (next.distance == 0) return true;
        const from = t.position(&s.site);
        const to = next.position(&s.site);
        const node = s.site.nodes[to];
        const climb = s.site.nodes[from].pos.y > node.pos.y;
        const pool = @max(s.stability.pool[from], s.stability.pool[to]);
        const grip: u8 = @intCast(100 - @as(u16, pool) * 3 / 4);
        const payload: u8 = if (t.soil) 40 else if (ant.cargo) 25 else 0;
        // The established shaft has firm footholds. A loaded ascent
        // there still costs fatigue even when it doesn't slow the worker.
        const grade: u8 = if (climb and from > nest.founding) 100 else 0;
        if (!geo.physics.canStep(grip, payload, grade, cycle)) return false;
        const width: u16 = if (to <= nest.founding) 48 else 4 + 2 * @as(u16, node.volume);
        const lane = &g.gallery[@intFromBool(t.returning)][to];
        if (!lane.admit(width, if (payload > 0) 2 else 1)) return false;
        if (climb and payload > 0) ant.body.fatigue +|= 1;
        return true;
    }

    pub fn start(a: A, seed: u64, workers: usize) !*Game {
        return create(a, seed, workers, nest.default_depth);
    }
    pub fn create(a: A, seed: u64, workers: usize, layers: u8) !*Game {
        if (layers == 0 or layers > nest.max_depth) return error.InvalidDepth;
        if (workers > max_ants) return error.InvalidPopulation;
        var world = try World.init(a, hz, seed, .{ .founding = @intCast(workers), .ground = .meadow(), .site = .{ .layers = layers }, .family = rearing.Family.init(seed, workers == 0) });
        errdefer world.deinit();
        for (world.state.ground.food) |n| world.state.supplied += n;
        if (workers > 0) {
            const s = &world.state;
            while (!s.queen.settled(&s.site)) s.queen.act(&s.site, &s.ground, s.stability.slope);
        }
        try world.entities.reserve(workers);
        for (0..workers) |i| {
            var rng = geo.rng.at(seed, i, 0, 7);
            var ant = Worker{ .age = @intCast(rng.below(2001)), .body = life.Body.init(seed, (@as(u64, 1) << 32) | i, 0) };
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
        g.refreshOdor();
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
        var world = World.load(a, data, limits) catch |err| switch (err) {
            error.UnsupportedVersion => try upgrade(a, data),
            else => return err,
        };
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
        for (g.world.state.loose) |amount| result.loose += amount;
        for (g.world.state.ground.spoil) |amount| result.deposited += amount;
        for (g.world.state.ground.food) |n| result.available += n;
        return result;
    }
    pub fn validate(g: *const Game) !void {
        const w = &g.world;
        const s = &w.state;
        const n = w.entities.count();
        if (w.clock.hz != hz or w.clock.speed_milli != 1000 or w.clock.pending != 0 or w.clock.phase != 0 or w.clock.paused or w.clock.tick > std.math.maxInt(u64) - 240) return error.InvalidTime;
        const born = n + s.fatalities();
        if (born < s.founding or s.founding > max_ants or n + s.family.count > max_ants) return error.InvalidPopulation;
        if (!land.validDecay(s.decay)) return error.InvalidEnvironment;
        try s.site.validate(s.stored);
        try s.links.validate(&s.site);
        try s.stability.validate(&s.site);
        if (s.stability.incoming > @as(u128, w.clock.tick / 8) * 24) return error.InvalidWater;
        const q = s.queen;
        if (q.node >= s.site.count or q.node > nest.founding or q.cell >= land.size or q.work >= 4 or
            (q.cell != land.nest and (q.node != 0 or !land.within(q.cell, land.nest, 2) or s.ground.terrain[q.cell] != .soil)) or
            (q.soil and s.site.count == 1) or
            (!q.settled(&s.site) and (n != 0 or s.family.count != 0 or s.site.count > nest.founding + 1))) return error.InvalidShaft;
        const t = g.totals();
        if (t.deposited + t.hauling + t.loose + s.stability.blocked != @as(u32, s.site.excavated()) + s.stability.total) return error.MissingSoil;
        var crop: u128 = @as(u128, s.metabolized) + s.remains;
        for (s.portions, s.loose, 0..) |portion, loose, i| {
            if (i >= s.site.count and (portion != 0 or loose != 0)) return error.InvalidVolume;
            if (portion > life.capacity or (portion > 0 and s.site.nodes[i].kind != .queen and s.site.nodes[i].kind != .granary)) return error.InvalidStorage;
            crop += portion;
        }
        var claims: [nest.capacity]bool = @splat(false);

        for (w.entities.rows()) |row| {
            const ant = row.value;
            if (ant.last_store >= s.site.count or (ant.last_store != 0 and ant.last_store != nest.founding and s.site.nodes[ant.last_store].kind != .granary)) return error.InvalidStorage;
            if (!ant.body.valid() or ant.age > ant.body.lifespan) return error.InvalidBody;
            crop += ant.body.crop;
            if (!ant.trip.valid(&s.site, ant.nurse, ant.cargo) or (ant.trip.target != 0 and ant.cell != land.nest and !(ant.trip.returning and ant.nurse and ant.trip.distance == 0 and land.within(ant.cell, land.nest, 2)))) return error.InvalidTrip;
            if (ant.source >= land.size or ant.memory > 360 or ant.edge > off_wall or ((ant.homing or ant.edge != off_wall) and (ant.trip.target != 0 or ant.cargo))) return error.InvalidWorker;
            if (ant.trip.digging) {
                if (claims[ant.trip.target] or ant.trip.target < nest.founding) return error.InvalidClaim;
                claims[ant.trip.target] = true;
            }

            if (ant.cell >= land.size or ant.previous >= land.size or !land.within(ant.cell, ant.previous, 2) or @abs(@as(i32, ant.cell % land.width) - @as(i32, ant.previous % land.width)) > 1 or @abs(@as(i32, ant.cell / land.width) - @as(i32, ant.previous / land.width)) > 1 or s.ground.terrain[ant.cell] != .soil) return error.InvalidWorker;
        }

        for (s.site.nodes[0..s.site.count], 0..) |node, i| if (node.claimed != claims[i]) return error.InvalidClaim;
        for (s.ground.terrain, 0..) |kind, i| {
            if (s.evaporation[i] >= 10000) return error.InvalidEnvironment;
            if (land.within(@intCast(i), land.nest, 2) and kind != .soil) return error.InvalidGround;
            if (s.ground.spoil[i] > 0 and (i == land.nest or kind != .soil or !s.ground.stableAt(@intCast(i), s.stability.slope))) return error.InvalidPile;
            if ((s.ground.food[i] > 0 and land.within(@intCast(i), land.nest, 2)) or s.ground.food[i] > 200 or (kind != .soil and (s.ground.food[i] != 0 or s.ground.trail[i] != 0))) return error.InvalidGround;
        }
        const f = &s.family;
        if (w.queue.count() != 0 or w.queue.next_serial != 0) return error.InvalidBrood;
        try f.validate(&s.site, born - s.founding);
        for (f.young[0..f.count]) |b| {
            if (b.carrier == 0) continue;
            const ant = w.entities.get(.{ .slot = @truncate(b.carrier), .generation = @intCast(b.carrier >> 32) }) orelse return error.InvalidCarrier;
            if (!ant.nurse or ant.trip.returning or ant.trip.digging or ant.trip.position(&s.site) != b.node or s.site.nodes[ant.trip.target].kind != .nursery) return error.InvalidCarrier;
        }
        if (crop + f.donations != (@as(u128, s.founding) + s.meals) * life.capacity + f.adult_crops) return error.UnbalancedCrop;
        if (@as(u128, s.stored) + s.meals + f.legacy_paid != s.delivered or @as(u128, s.delivered) + s.lost_cargo + t.available + t.carrying != s.supplied) return error.UnbalancedFood;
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
            for (&ground.food, 0..) |*n, i| if (ground.inPatch(p, @intCast(i))) {
                removed += n.*;
                n.* = 0;
            };
            if (removed == 0) return error.NoFood;
            s.supplied -= removed;
            g.refreshOdor();
            return;
        }
        if (tool == .food) {
            if (kind != .soil) return error.Occupied;
            if (s.supplied > std.math.maxInt(u64) - 364) return error.FoodOverflow;
            const amount = ground.seedFood(p);
            if (amount == 0) return error.Full;
            s.supplied += amount;
            g.refreshOdor();
            return;
        }
        if (tool == .clear and kind != .wall) return error.NoWall;
        if (try g.walls(&.{p}, tool == .clear) == 0) return error.Occupied;
    }

    // Validate the entire brush segment before publishing terrain edits.
    // One route rebuild per segment, even for a fast diagonal stroke.
    pub fn walls(g: *Game, points: []const Cell, erase: bool) !usize {
        const ground = &g.world.state.ground;
        var blocked: [land.size]bool = @splat(false);
        if (!erase) for (g.world.entities.rows()) |row| {
            blocked[row.value.cell] = true;
        };
        var cells: [land.size]Cell = undefined;
        var n: usize = 0;
        for (points) |p| {
            if (p >= land.size) return error.Outside;
            if (blocked[p] or land.within(p, land.nest, 2)) continue;
            if (erase) {
                if (ground.terrain[p] != .wall) continue;
            } else if (ground.terrain[p] != .soil or ground.food[p] != 0 or ground.spoil[p] != 0) continue;
            cells[n] = p;
            blocked[p] = true;
            n += 1;
        }
        if (n == 0) return 0;
        for (cells[0..n]) |p| try g.map.setWeight(p, @intFromBool(erase));
        g.rebuild() catch |err| {
            for (cells[0..n]) |p| try g.map.setWeight(p, @intFromBool(!erase));
            try g.rebuild();
            return err;
        };
        for (cells[0..n]) |p| {
            ground.terrain[p] = if (erase) .soil else .wall;
            ground.trail[p] = 0;
            g.world.state.evaporation[p] = 0;
        }
        if (erase) ground.settleAt(g.world.state.stability.slope);
        g.refreshOdor();
        return n;
    }

    // Food odor is a short-range cue, separate from the colony's trail.
    // Flood at most four legal steps from a patch. Never sample through
    // walls or blocked diagonal corners. Only rebuild when a source changes.
    fn refreshOdor(g: *Game) void {
        var queue: [land.size]Cell = undefined;
        var end: usize = 0;
        @memset(&g.odor, 0);
        for (g.world.state.ground.food, 0..) |stock, i| {
            if (stock == 0) continue;
            g.odor[i] = 5;
            queue[end] = @intCast(i);
            end += 1;
        }
        var head: usize = 0;
        while (head < end) : (head += 1) {
            const p = queue[head];
            if (g.odor[p] == 1) continue;
            var mask = g.map.grid.cells[p].steps;
            while (mask != 0) : (mask &= mask - 1) {
                const q = land.neighbor(p, @ctz(mask));
                if (g.odor[q] != 0) continue;
                g.odor[q] = g.odor[p] - 1;
                queue[end] = q;
                end += 1;
            }
        }
    }

    // Keep one antenna toward the barrier. Probe that side first on
    // the next step, so a scout also turns into gaps and around corners.
    fn traceWall(g: *const Game, ant: Worker, id: u64, rng: *geo.rng.Rng) ?Move {
        const compass = [4]u8{ 0, 2, 1, 3 };
        const p = ant.cell;
        const mask = g.map.grid.cells[p].steps;
        if (mask == 255) return null; // The wall may have been erased mid-trip.
        var side = ant.edge;
        if (side == off_wall) {
            if (mask & 15 == 15) return null;
            for (compass, 0..) |d, i| {
                if (mask & (@as(u8, 1) << @intCast(d)) != 0) continue;
                const q = @as(i32, p) + land.dx[d] + land.dy[d] * land.width;
                if (q < 0 or q >= land.size or !land.within(p, @intCast(q), 1)) continue;
                if (g.world.state.ground.terrain[@intCast(q)] == .wall) {
                    side = @intCast(i);
                    break;
                }
            }
            if (side == off_wall or rng.below(4) == 0) return null;
        } else if (rng.below(48) == 0) return null;
        const turn: u8 = if (id & 1 == 0) 1 else 3;
        for (0..4) |_| {
            const d = compass[side];
            if (mask & (@as(u8, 1) << @intCast(d)) != 0)
                return .{ .cell = land.neighbor(p, d), .edge = (side + 4 - turn) % 4 };
            side = (side + turn) % 4;
        }
        return null;
    }

    fn explore(g: *const Game, ant: Worker, id: u64) Move {
        const w = &g.world;
        const ground = &w.state.ground;
        const p = ant.cell;
        if (ground.food[p] > 0) return .{ .cell = p };
        var rng = geo.rng.at(w.seed, id, w.clock.tick, 1);
        const vx = @as(i32, p % land.width) - @as(i32, ant.previous % land.width);
        const vy = @as(i32, p / land.width) - @as(i32, ant.previous / land.width);
        // Some scouts keep exploring independently even near strong trails.
        const follow = w.state.sensing and (ant.memory > 0 or id % 5 != 0) and rng.below(100) < 92;
        // Area-restricted search keeps some scouts near the entrance while
        // others range across the full meadow. A food cue overrides the bias.
        const radius: i32 = if (id % 4 == 0 or ant.memory > 0) 400 else 36 + @as(i32, @intCast(id % 30));
        const far = !land.within(p, land.nest, radius);
        var weights: [8]u32 = @splat(0);
        var sum: u32 = 0;
        var mask = g.map.grid.cells[p].steps;
        var cue = false;
        while (mask != 0) : (mask &= mask - 1) {
            const d = @ctz(mask);
            const q = land.neighbor(p, d);
            const dot = vx * land.dx[d] + vy * land.dy[d];
            var weight: u32 = if (q == ant.previous) 1 else if (dot > 0) 48 else if (dot == 0) 10 else 3;
            if (far) {
                const inward = (@as(i32, land.nest % land.width) - @as(i32, p % land.width)) * land.dx[d] + (@as(i32, land.nest / land.width) - @as(i32, p / land.width)) * land.dy[d];
                if (inward > 0) weight *= 8;
            }
            if (follow and g.home.steps.items[q].cost > g.home.steps.items[p].cost) {
                // Give more weight to a marked step on a returning carrier's
                // path than to scent diffusing off the side of that path.
                const upstream = g.home.steps.items[q].next == p;
                weight += @min(2400, ground.trail[q] / (if (upstream) @as(u16, 2) else 16));
                if (upstream and ground.trail[q] >= 400) cue = true;
            }
            if (ant.memory > 0) {
                const tx = @as(i32, ant.source % land.width) - @as(i32, p % land.width);
                const ty = @as(i32, ant.source / land.width) - @as(i32, p / land.width);
                const bearing = std.math.sign(tx) * land.dx[d] + std.math.sign(ty) * land.dy[d];
                if (bearing > 0) weight += @as(u32, @intCast(bearing)) * ant.memory / 2;
            }
            if (ant.body.thirsty() and ground.waterNearby(q)) {
                weight += 12000;
                cue = true;
            }
            if (ground.food[q] > 0 or (g.odor[p] > 0 and g.odor[q] > g.odor[p])) {
                weight += if (ground.food[q] > 0) @as(u32, 100_000) else 16000;
                cue = true;
            }
            weight = @max(1, weight / (1 + @as(u32, ground.spoil[q] -| ground.spoil[p])));
            weights[d] = weight;
            sum += weight;
        }
        if (!cue and land.within(p, land.nest, radius + 12)) if (g.traceWall(ant, id, &rng)) |move| return move;
        if (sum == 0) return .{ .cell = p };
        var pick = rng.below(sum);
        for (weights, 0..) |weight, d| {
            if (pick < weight) return .{ .cell = land.neighbor(p, d) };
            pick -= weight;
        }
        unreachable;
    }

    // Estimate travel effort from the current passable route, including
    // detours. A promising lead justifies spending more of the margin.
    fn turnBack(g: *const Game, ant: Worker) bool {
        const s = &g.world.state;
        const distance: u32 = @intCast(g.home.steps.items[ant.cell].cost / geo.route.straight);
        const lead = ant.memory > 0 or g.odor[ant.cell] > 0 or (s.sensing and s.ground.trail[ant.cell] >= 400);
        const margin: u32 = if (lead) 16 else 64;
        const exposure = surfaceExposure(s.family.climate);
        return (!lead and ant.body.hungry() and ant.last_store != 0) or
            ant.body.crop <= 2 * (distance + margin) or
            ant.body.water <= exposure * (distance + margin) or
            ant.body.fatigue + (distance * exposure + margin) / 2 >= life.tired;
    }

    fn surfaceExposure(c: rearing.Climate) u16 {
        return 1 + @as(u16, @intFromBool(c.temperature >= 32)) + @as(u16, @intFromBool(c.humidity < 50));
    }

    fn decide(g: *Game, _: usize, first: usize, end: usize) void {
        for (g.world.entities.rows()[first..end], first..) |row, i| {
            const ant = row.value;
            if (ant.trip.target != 0) {
                g.intents[i] = .{ .cell = land.nest };
            } else if (ant.cargo or ant.homing or g.turnBack(ant)) {
                const next = if (ant.cell == land.nest) land.nest else g.home.steps.items[ant.cell].next;
                g.intents[i] = .{ .cell = @intCast(next), .homing = !ant.cargo };
            } else g.intents[i] = g.explore(ant, row.id.key());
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
    fn share(g: *Game, now: u64) void {
        // One partner per encounter, only in the same chamber. Linear
        // pairing bounds work even when thousands crowd the queen.
        var waiting: [nest.capacity]?u16 = @splat(null);
        const w = &g.world;
        const rows = w.entities.rowsMut();
        for (rows, 0..) |*row, i| {
            const t = row.value.trip;
            if (t.distance < nest.founding or t.soil or t.digging) continue;
            const node = t.position(&w.state.site);
            if (@backingInt(w.state.site.nodes[node].kind) < 3) continue;
            const peer = waiting[node] orelse {
                waiting[node] = @intCast(i);
                continue;
            };
            waiting[node] = null;
            var donor = &row.value.body;
            var recipient = &rows[peer].value.body;
            if (donor.crop < recipient.crop) std.mem.swap(*life.Body, &donor, &recipient);
            if (donor.crop < life.capacity / 2 or donor.crop - recipient.crop < life.capacity / 8) continue;
            var rng = geo.rng.at(w.seed, row.id.key(), now, 9);
            if (life.transfer(donor, recipient, @intCast(rng.below(256))) > 0) w.state.exchanges += 1;
        }
    }

    // Resolve competition in stable entity order after all readers finish.
    fn commit(g: *Game) !void {
        const w = &g.world;
        const s = &w.state;
        const ground = &s.ground;
        if (w.clock.tick >= std.math.maxInt(u64) - 240) return error.TickOverflow;
        try w.entities.reserve(w.entities.count() + s.family.count);

        const now = try w.clock.step();
        const site = &s.site;
        const family = &s.family;
        s.stability.assess(site, &s.links, ground, w.seed, family.climate.humidity, now);
        g.resetTraffic();
        var clearing: [nest.capacity]bool = @splat(false);
        family.maintain(now, !s.queen.settled(site));
        if (family.alive()) s.queen.act(site, ground, s.stability.slope) else if (s.queen.soil) {
            s.queen.soil = false;
            if (s.queen.cell != land.nest) ground.unloadAt(s.queen.cell, 0, s.stability.slope) else s.loose[s.queen.node] += 1;
        }
        if (now % 3 == 0) ground.disperse(&g.scratch, &s.evaporation, s.decay);
        var odor_changed = false;
        const exposure = surfaceExposure(family.climate);
        var loose: u32 = 0;
        for (s.loose) |amount| loose += amount;
        for (w.entities.rowsMut(), 0..) |*row, i| {
            const ant = &row.value;
            ant.age +|= 1;
            ant.memory -|= 1;
            const body = &ant.body;
            const t = ant.trip;
            const outside = t.distance == 0;
            s.metabolized += body.advance(now, if (outside) exposure else 0, ant.resting(site), ant.cargo or t.soil or t.digging);
            if (outside and body.water < life.capacity * 3 / 4 and ground.waterNearby(ant.cell)) body.water = life.capacity;
            // A remembered granary can be empty by the time a worker
            // gets there. Only direct contact updates this memory.
            if (t.distance >= nest.founding and (body.hungry() or t.distance == site.nodes[t.target].length)) {
                const here = t.position(site);
                s.dine(here, body, !t.digging and !t.soil and (family.count > 0 or here == nest.founding));
                if (site.nodes[here].stock > 0 or s.portions[here] > 0) {
                    ant.last_store = here;
                } else if (ant.last_store == here) ant.last_store = 0;
            }
            if (body.mortality(ant.age)) |cause| {
                g.dead[i] = true;
                s.deaths[@backingInt(cause)] += 1;
                s.remains += body.crop;
                if (t.digging) site.nodes[t.target].claimed = false;
                if (t.soil) {
                    if (ant.cell != land.nest) ground.unloadAt(ant.cell, i, s.stability.slope) else s.loose[t.position(site)] += 1;
                }
                if (ant.cargo) {
                    odor_changed = true;
                    if (!land.within(ant.cell, land.nest, 2) and ground.food[ant.cell] < 200) ground.food[ant.cell] += 1 else s.lost_cargo += 1;
                }
                continue;
            }
            g.dead[i] = false;
            if (ant.nurse and !t.returning and loose > 0) {
                const here = t.position(site);
                if (s.loose[here] > 0) {
                    if (t.digging) site.nodes[t.target].claimed = false;
                    s.loose[here] -= 1;
                    loose -= 1;
                    ant.trip = .{ .target = t.target, .distance = t.distance, .returning = true, .soil = true };
                    continue;
                }
            }
            if (ant.trip.target != 0) {
                ant.previous = ant.cell;
                const trip = &ant.trip;
                if (trip.returning) {
                    var next = trip.*;
                    s.links.previewHome(site, &next, &s.stability);
                    if (next.distance == trip.distance and trip.distance != 0) continue;
                    if (!g.walkTunnel(ant, next, phase(now, row.id.key()))) {
                        s.stability.delays +|= 1;
                        continue;
                    }
                    if (next.target != trip.target) s.links.crossings +|= 1;
                    trip.* = next;
                    if (trip.distance == 0) {
                        if (trip.soil) {
                            // Carry the load onto a real surface cell, put
                            // it down, then walk back to the entrance.
                            const direction: usize = @intCast((now +% row.id.key()) % 8);
                            if (ant.cell == land.nest) {
                                ant.cell = ground.unloadingCell(direction);
                            } else {
                                ground.unloadAt(ant.cell, direction, s.stability.slope);
                                trip.soil = false;
                            }
                            continue;
                        }
                        ant.cell = land.nest;
                        ant.chooseTask(s, w.seed, row.id.key(), now, w.entities.count());
                    }
                } else {
                    const end = site.nodes[trip.target].length;
                    if (trip.distance < end) {
                        var next = trip.*;
                        next.distance += 1;
                        if (s.stability.blocked > 0) {
                            const edge = next.position(site);
                            if (s.stability.debris[edge] != 0) {
                                // One worker at the near face can make progress
                                // per tick. Carriers wait with their cargo.
                                if (ant.nurse and !clearing[edge]) {
                                    clearing[edge] = true;
                                    s.stability.debris[edge] -= 1;
                                    if (s.stability.debris[edge] == 0) {
                                        s.stability.blocked -= 1;
                                        if (trip.digging) site.nodes[trip.target].claimed = false;
                                        trip.* = .{ .target = trip.target, .distance = trip.distance, .returning = true, .soil = true };
                                    }
                                }
                                continue;
                            }
                        }
                        if (!g.walkTunnel(ant, next, phase(now, row.id.key()))) {
                            s.stability.delays +|= 1;
                            continue;
                        }
                        trip.distance = next.distance;
                    }
                    if (trip.distance == end) {
                        if (trip.digging) {
                            site.work(trip, w.seed, row.id.key(), now, s.needs(w.entities.count()), &s.links);
                            continue;
                        }
                        if (ant.cargo) {
                            ant.cargo = false;
                            s.delivered += 1;
                            s.stored += 1;
                            site.nodes[trip.target].stock += 1;
                            ant.last_store = trip.target;
                        }
                        if (trip.dwell > 0) trip.dwell -= 1 else trip.returning = true;
                    }
                }
                continue;
            }
            ant.previous = ant.cell;
            const move = g.intents[i];
            if (!g.walkSurface(ant, move.cell, phase(now, row.id.key()))) {
                s.stability.delays +|= 1;
                continue;
            }
            ant.cell = move.cell;
            ant.edge = move.edge;
            ant.homing = move.homing;
            if (ant.cargo) {
                ground.trail[ant.previous] +|= 1800;
                if (ant.cell == land.nest) {
                    var rng = geo.rng.at(w.seed, row.id.key(), now, 4);
                    ant.trip = .{ .target = site.choose(.granary, &rng) };
                }
            } else if (ground.food[ant.cell] > 0) {
                ground.food[ant.cell] -= 1;
                if (ground.food[ant.cell] == 0) odor_changed = true;
                ant.cargo = true;
                ant.edge = off_wall;
                ant.homing = false;
                ant.source = ant.cell;
                ant.memory = 360;
            } else {
                if (ant.cell == ant.source) ant.memory = 0;
                if (ant.homing and ant.cell == land.nest) ant.chooseTask(s, w.seed, row.id.key(), now, w.entities.count());
            }
        }
        if (odor_changed) g.refreshOdor();
        // Removal swaps the last row into the hole. Walk backwards so
        // no decision or death can be applied to the wrong individual.
        var end = w.entities.count();
        while (end > 0) {
            end -= 1;
            if (g.dead[end]) _ = w.entities.remove(w.entities.rows()[end].id);
        }
        if (now % 8 == 0) g.share(now);
        if (s.queen.settled(site)) try g.rear(now);
    }

    fn rear(g: *Game, now: u64) !void {
        const w = &g.world;
        const s = &w.state;
        const f = &s.family;
        const foundress = s.founding == 0 and w.entities.count() == 0 and s.fatalities() == 0;
        const rows = w.entities.rowsMut();
        // Find attendants already present, including workers passing
        // through the royal chamber. Prefer those able to share food.
        const Attendants = struct {
            available: [4]?*Worker = @splat(null),
            present: bool = false,
            fn offer(group: *@This(), a: *Worker) void {
                group.present = true;
                if (a.body.crop < life.capacity / 2 and a.body.water <= life.capacity / 2) return;
                for (&group.available) |*slot| {
                    if (slot.* == null) {
                        slot.* = a;
                        return;
                    }
                }
                if (group.available[0].?.body.crop < a.body.crop) group.available[0] = a;
            }
            fn next(group: *@This()) ?*life.Body {
                for (&group.available) |*slot| if (slot.*) |a| {
                    slot.* = null;
                    return &a.body;
                };
                return null;
            }
        };
        var carers: [nest.capacity]Attendants = @splat(.{});
        var pickup: ?u64 = null;
        for (rows) |*row| {
            const a = &row.value;
            const t = a.trip;
            if (t.distance < nest.founding or t.digging or t.soil or a.cargo) continue;
            const here = t.position(&s.site);
            carers[here].offer(a);
            if (a.nurse and t.distance == nest.founding and !t.returning and s.site.nodes[t.target].kind == .nursery) pickup = row.id.key();
        }
        // Eggs originate with the queen. An outbound attendant takes one
        // along its actual route. A lost carrier leaves it in the passage.
        if (pickup) |key| {
            for (f.young[0..f.count]) |*b| {
                if (b.stage != .egg or b.node != nest.founding or b.carrier != 0) continue;
                b.carrier = key;
                break;
            }
        }
        if (now % 2 == 0) if (carers[nest.founding].next()) |body| {
            f.receive(body);
        };
        var i: usize = 0;
        while (i < f.count) {
            const b = &f.young[i];
            if (b.carrier != 0) {
                if (w.entities.get(.{ .slot = @truncate(b.carrier), .generation = @intCast(b.carrier >> 32) })) |a| {
                    b.node = a.trip.position(&s.site);
                    if (a.trip.returning or b.node == a.trip.target) b.carrier = 0;
                } else b.carrier = 0;
            }
            const at_home = b.node == nest.founding and f.alive();
            const attended = at_home or carers[b.node].present or b.carrier != 0;
            if (b.hungry() and b.carrier == 0) {
                f.nourish(b, carers[b.node].next(), at_home and (b.small or rows.len < 8));
            }
            if (f.stress(b, attended)) |loss| {
                _ = f.remove(i, loss);
                continue;
            }
            if (b.develop(f.climate)) {
                const adult = f.remove(i, null);
                var body = life.Body.init(w.seed, adult.id, now);
                body.crop = if (adult.small) 1536 else 2048;
                _ = try w.entities.spawn(.{ .body = body, .small = adult.small, .nurse = true, .trip = .{ .target = adult.node, .distance = s.site.nodes[adult.node].length, .returning = true } });
                continue;
            }
            i += 1;
        }
        if (w.entities.count() + f.count < max_ants) f.lay(foundress, rows.len);
    }
};

test "oldest save upgrades directly and preserves the queen's surface position" {
    const a = std.testing.allocator;
    var old = try OldWorld.init(a, hz, 7, .{
        .queen = .{ .cell = 38 + 31 * 96 },
        .ground = .{ .terrain = @splat(.soil), .food = @splat(0), .trail = @splat(0), .spoil = @splat(0) },
        .founding = 0,
        .site = .{ .layers = 1 },
        .reserves = 6,
    });
    defer old.deinit();
    const bytes = try old.save(a, limits);
    defer a.free(bytes);
    const g = try Game.load(a, bytes);
    defer g.destroy();
    try std.testing.expectEqual(land.nest, g.world.state.queen.cell);
    try g.step();
    try g.validate();
}

test "version six keeps the expanded meadow and opens a water ledger at the saved moisture" {
    const a = std.testing.allocator;
    var old = try WorldV6.init(a, hz, 7, .{
        .ground = .{},
        .founding = 0,
        .site = .{ .layers = 1 },
        .family = rearing.Family.init(7, true),
    });
    defer old.deinit();
    old.state.ground.terrain[land.size - 1] = .wall;
    old.state.stability.ground.layers[7] = 87;
    const bytes = try old.save(a, limits);
    defer a.free(bytes);
    const g = try Game.load(a, bytes);
    defer g.destroy();
    try std.testing.expectEqual(.wall, g.world.state.ground.terrain[land.size - 1]);
    try std.testing.expectEqual(87, g.world.state.stability.ground.layers[7]);
    for (0..8) |_| try g.step();
    try g.validate();
}
