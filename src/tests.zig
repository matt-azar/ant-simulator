const std = @import("std");
const t = std.testing;
const sim = @import("colony.zig");
const land = sim.land;
const Game = sim.Game;
fn advance(g: *Game, n: usize) !void {
    for (0..n) |_| try g.step();
}

test "seed 42 grows a colony and accounts for every unit" {
    const g = try Game.start(t.allocator, 42, 180);
    defer g.destroy();
    try advance(g, 600);
    try g.validate();
    try t.expect(g.world.state.delivered > 0);
    try t.expect(g.world.entities.count() > 180);
    try t.expect(g.world.state.family.count > 0);
    try t.expect(g.totals().carrying > 0);
}
test "edits and incubating brood survive a checkpoint and a change of worker count" {
    const g = try Game.start(t.allocator, 7, 600);
    defer g.destroy();
    try g.edit(.food, land.central(44, 30));
    try g.edit(.wall, land.central(41, 31));
    try advance(g, 210);
    try t.expect(g.world.state.family.count != 0);
    const mid = try g.save(t.allocator);
    defer t.allocator.free(mid);
    const restored = try Game.load(t.allocator, mid);
    defer restored.destroy();
    try advance(g, 220);
    for (0..220) |_| try restored.parallelStep(t.io, 4);
    const ref = try g.save(t.allocator);
    defer t.allocator.free(ref);
    const actual = try restored.save(t.allocator);
    defer t.allocator.free(actual);
    try t.expectEqualSlices(u8, ref, actual);
    mid[mid.len - 1] ^= 1;
    try t.expectError(error.BadChecksum, Game.load(t.allocator, mid));
}
test "an established colony with empty crops and no food cannot fund an egg" {
    const g = try Game.start(t.allocator, 14, 5);
    defer g.destroy();
    @memset(&g.world.state.ground.food, 0);
    g.world.state.supplied = 0;
    for (g.world.entities.rowsMut()) |*row| row.value.body.crop = 0;
    g.world.state.metabolized = 5 * sim.life.capacity;
    try advance(g, 300);
    try t.expectEqual(0, g.world.state.family.count);
    try t.expectEqual(g.world.state.delivered, g.world.state.stored);
    try g.validate();
}
test "all scouts can compete for a single crumb but only one can claim it" {
    const g = try Game.start(t.allocator, 15, 20);
    for (&g.world.state.site.nodes) |*node| node.claimed = false;
    defer g.destroy();
    const source = land.central(44, 31);
    for (g.world.entities.rowsMut()) |*row| row.value = .{ .cell = source, .previous = source };
    g.world.state.ground.food[source] = 1;
    g.world.state.supplied += 1;
    try g.step();
    try t.expectEqual(1, g.totals().carrying);
    try advance(g, 6);
    try t.expectEqual(0, g.world.state.stored);
    try t.expectEqual(1, g.totals().carrying);
    try advance(g, sim.nest.founding);
    try t.expectEqual(1, g.world.state.stored);
    try t.expect(g.world.state.ground.trail[source] > 0);
    try g.validate();
}
test "a disconnected edit is rejected without changing the save or breaking routes" {
    const g = try Game.start(t.allocator, 8, 25);
    defer g.destroy();
    try t.expectError(error.Protected, g.edit(.wall, land.nest));
    try t.expectError(error.Protected, g.edit(.food, land.central(76, 14)));
    try t.expectError(error.Outside, g.edit(.wall, land.size));
    try g.edit(.wall, 1);
    const before = try g.save(t.allocator);
    defer t.allocator.free(before);
    try t.expectError(error.Disconnected, g.edit(.wall, land.width));
    const after = try g.save(t.allocator);
    defer t.allocator.free(after);
    try t.expectEqualSlices(u8, before, after);
    try t.expect(try g.home.step(0) != null);
    try g.edit(.clear, 1);
    try t.expect(try g.home.step(1) != null);
}
test "invalid population and checksummed impossible stock are rejected" {
    try t.expectError(error.InvalidDepth, Game.create(t.allocator, 0, 0, 0));
    try t.expectError(error.InvalidPopulation, Game.start(t.allocator, 0, sim.max_ants + 1));
    const g = try Game.start(t.allocator, 0, 42);
    defer g.destroy();
    g.world.state.stored = 999;
    const invalid = try g.save(t.allocator);
    defer t.allocator.free(invalid);
    try t.expectError(error.InvalidStorage, Game.load(t.allocator, invalid));
}

test "a solitary queen excavates before laying, then workers take over" {
    const g = try Game.create(t.allocator, 42, 0, 9);
    defer g.destroy();
    const w = &g.world;
    const site = &w.state.site;
    var seen_surface = false;
    var seen_carrier = false;
    for (0..300) |_| {
        try g.validate();
        try g.step();
        const totals = g.totals();
        try t.expectEqual(site.excavated(), totals.deposited + totals.hauling);
        if (w.state.queen.soil) {
            seen_carrier = true;
            if (w.state.queen.cell != land.nest) seen_surface = true;
        }
        if (w.state.family.count == 1) break;
        if (!w.state.queen.settled(site)) try t.expectEqual(0, w.state.family.count);
    }
    try t.expect(seen_surface and seen_carrier);
    try t.expectEqual(.queen, site.nodes[5].kind);
    try t.expectEqual(11, g.totals().deposited);
    try t.expect(w.state.queen.settled(site));
    try t.expectEqual(1, w.state.family.count);
    try t.expect(w.state.family.energy < w.state.family.initial);
    try advance(g, 80);
    try t.expect(w.state.family.stages()[1] > 0);
    try advance(g, 150);
    try t.expect(w.state.family.stages()[2] > 0);
    try t.expectEqual(0, w.entities.count());
    for (0..130) |_| {
        try g.step();
        if (w.entities.count() > 0) break;
    }
    try t.expectEqual(1, w.entities.count());
    try t.expect(w.state.family.feedings > 0);
    try t.expectEqual(6, site.count);
    try advance(g, 650);
    try t.expect(w.entities.count() >= 6);
    try t.expect(site.count > 6);
    try t.expect(g.totals().deposited > 11);
    try g.validate();
}

test "physical depth bounds every dig and soil survives mid-trip saves" {
    try t.expectError(error.InvalidDepth, Game.create(t.allocator, 1, 1, sim.nest.max_depth + 1));
    for ([_]u8{ 1, 2, 11, 41 }, 0..) |layers, seed| {
        const g = try Game.create(t.allocator, seed, 90, layers);
        defer g.destroy();
        const site = &g.world.state.site;
        try advance(g, 250);
        for (0..150) |_| {
            if (g.totals().hauling > 0) break;
            try g.step();
        }
        try t.expect(g.totals().hauling > 0);
        try g.validate();
        const bytes = try g.save(t.allocator);
        defer t.allocator.free(bytes);
        const resumed = try Game.load(t.allocator, bytes);
        defer resumed.destroy();
        try advance(g, 40);
        try advance(resumed, 40);
        try g.validate();
        try resumed.validate();
        try t.expectEqualDeep(site.*, resumed.world.state.site);
        try t.expectEqualSlices(u16, &g.world.state.ground.spoil, &resumed.world.state.ground.spoil);
        var front_to_back = false;
        for (site.nodes[0..site.count]) |node| {
            const plane = @as(i16, node.pos.z) + layers / 2;
            try t.expect(plane >= 0 and plane < layers);
            if (node.pos.z != 0) front_to_back = true;
        }
        try t.expectEqual(layers > 1, front_to_back);
        g.world.state.ground.spoil[0] += 1;
        try t.expectError(error.MissingSoil, g.validate());
        g.world.state.ground.spoil[0] -= 1;
        site.nodes[6].parent = 6;
        try t.expectError(error.InvalidTunnel, g.validate());
    }
}

test "widening a chamber costs repeated trips and every pellet reaches the pile" {
    const g = try Game.create(t.allocator, 61, 270, 9);
    defer g.destroy();
    const s = &g.world.state;
    var saw_widening = false;
    var saw_surface = false;
    for (0..700) |_| {
        const before = g.totals();
        const removed = s.site.excavated();
        const length = s.site.count;
        try g.step();
        const after = g.totals();
        if (s.site.excavated() - removed > s.site.count - length) saw_widening = true;
        for (g.world.entities.rows()) |row| if (row.value.trip.soil and row.value.cell != land.nest) {
            saw_surface = true;
        };
        try t.expect(after.deposited >= before.deposited);
        try t.expectEqual(s.site.excavated(), after.deposited + after.hauling);
    }
    try t.expect(saw_widening and saw_surface);
    try g.validate();
    // Moving soil into water conserves mass but is not a valid dry pile.
    for (&s.ground.spoil) |*v| if (v.* > 0) {
        v.* -= 1;
        break;
    };
    s.ground.spoil[land.central(76, 14)] = 1;
    try t.expectError(error.InvalidPile, g.validate());
}

test "spoil slumps around walls, settles into a cleared gap and cannot be erased by an edit" {
    const g = try Game.start(t.allocator, 7, 8);
    defer g.destroy();
    const ground = &g.world.state.ground;
    const barrier = land.nest + 3;
    try g.edit(.wall, barrier);
    const before = g.totals().deposited;
    for (0..800) |i| ground.unload(land.nest + 1, i);
    try t.expectEqual(0, ground.spoil[barrier]);
    try t.expectEqual(0, ground.spoil[land.nest]);
    try t.expectError(error.Occupied, g.edit(.wall, land.nest + 4));
    try g.edit(.clear, barrier);
    try t.expect(ground.spoil[barrier] > 0);
    for (0..land.size) |i| try t.expect(ground.stable(@intCast(i)));
    try t.expectEqual(before + 800, g.totals().deposited);
}

test "age and fresh trail cues change task selection at the entrance" {
    var outdoors: [4]usize = @splat(0);
    for (0..4) |i| {
        const g = try Game.start(t.allocator, 13, 500);
        defer g.destroy();
        const s = &g.world.state;
        for (&s.site.nodes) |*node| node.claimed = false;
        // Present the same arriving workers with one changed cue at a time.
        for (g.world.entities.rowsMut()) |*row| row.value = .{
            .age = if (i == 0) 0 else 1200,
            .nurse = true,
            .trip = .{ .target = 5, .distance = 1, .returning = true },
        };
        if (i >= 2) s.ground.trail[land.nest + 1] = 30000;
        s.sensing = i != 3;
        try g.step();
        try g.validate();
        for (g.world.entities.rows()) |row| outdoors[i] += @intFromBool(!row.value.nurse);
    }
    try t.expect(outdoors[0] < outdoors[1]);
    try t.expect(outdoors[1] < outdoors[2]);
    try t.expectEqual(outdoors[1], outdoors[3]);
}

test "a scout remembers a find, then loses its bearing when the patch is empty" {
    const g = try Game.start(t.allocator, 8, 1);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    const patch = land.nest + 6;
    s.ground.food[patch] = 1;
    s.supplied += 1;
    const ant = &g.world.entities.rowsMut()[0].value;
    ant.* = .{ .cell = patch, .previous = patch };
    try g.step();
    try t.expect(ant.cargo);
    try t.expectEqual(patch, ant.source);
    try t.expect(ant.memory > 0);
    // Isolate the arrival event. The worker has already delivered
    // the unit and visits the same (now depleted) cell without scent.
    s.delivered += 1;
    s.stored += 1;
    s.site.nodes[sim.nest.founding].stock += 1;
    ant.cargo = false;
    ant.cell = patch - 1;
    ant.previous = patch - 2;
    s.sensing = false;
    for (0..40) |_| {
        try g.step();
        if (ant.cell == patch) break;
        try t.expect(ant.memory > 0);
    }
    try t.expectEqual(patch, ant.cell);
    try t.expectEqual(0, ant.memory);
    try g.validate();
}

test "a tired worker rests, spends less energy and drinks only beside water" {
    const g = try Game.start(t.allocator, 5, 1);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    const ant = &g.world.entities.rowsMut()[0].value;
    ant.* = .{ .body = .{ .fatigue = sim.life.tired, .water = 40 } };
    try g.step();
    try t.expect(ant.nurse and ant.trip.dwell > 0);
    try advance(g, sim.nest.founding);
    try t.expect(ant.resting(&s.site));
    const fatigue = ant.body.fatigue;
    const crop = ant.body.crop;
    try g.step();
    try t.expect(ant.body.fatigue < fatigue);
    try t.expectEqual(crop - 1, ant.body.crop);
    try t.expect(ant.body.water <= 40);
    const shore = land.central(67, 14);
    try t.expect(s.ground.waterNearby(shore));
    ant.cell = shore;
    ant.previous = shore;
    ant.nurse = false;
    ant.trip = .{};
    try g.step();
    try t.expectEqual(sim.life.capacity, ant.body.water);
    try g.validate();
}

test "opened food remains in the chamber and can feed multiple workers" {
    const g = try Game.start(t.allocator, 9, 2);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    s.site.nodes[sim.nest.founding].stock = 1;
    s.supplied += 1;
    s.stored = 1;
    s.delivered = 1;
    for (g.world.entities.rowsMut()) |*row| {
        row.value = .{ .nurse = true, .trip = .{ .distance = 5, .target = 5, .dwell = 20 }, .body = .{ .crop = 1000 } };
        s.metabolized += sim.life.capacity - 1000;
    }
    try g.step();
    try t.expectEqual(1, s.meals);
    try t.expectEqual(0, s.stored);
    try t.expectEqual(0, s.portions[5]);
    try t.expectEqual(sim.life.capacity, g.world.entities.rows()[0].value.body.crop);
    try t.expectEqual(1998, g.world.entities.rows()[1].value.body.crop);
    try g.validate();
}

test "food exchange requires sharing the same chamber" {
    const g = try Game.start(t.allocator, 6, 2);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    const rows = g.world.entities.rowsMut();
    rows[0].value = .{ .nurse = true, .trip = .{ .distance = 5, .target = 5, .dwell = 100 } };
    rows[1].value = .{ .cell = land.central(30, 25), .previous = land.central(30, 25), .body = .{ .crop = 1100 } };
    s.metabolized = sim.life.capacity - 1100;
    try advance(g, 8);
    try t.expectEqual(0, s.exchanges);
    rows[1].value.cell = land.nest;
    rows[1].value.previous = land.nest;
    rows[1].value.nurse = true;
    rows[1].value.trip = .{ .distance = 5, .target = 5, .dwell = 100 };
    try advance(g, 8);
    try t.expectEqual(1, s.exchanges);
    try t.expect(rows[1].value.body.crop > 1100 - 24);
    try g.validate();
}

test "death frees claims and a second worker recovers dropped soil after reload" {
    const g = try Game.start(t.allocator, 2, 3);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    s.site.nodes[5].claimed = true;
    const rows = g.world.entities.rowsMut();
    rows[0].value = .{ .nurse = true, .trip = .{ .target = 5, .digging = true }, .body = .{ .lifespan = 1 } };
    rows[1].value = .{ .nurse = true, .trip = .{ .target = 5, .distance = 3, .returning = true, .soil = true }, .body = .{ .water = 0, .dry = sim.life.grace - 1 } };
    rows[2].value = .{ .nurse = true, .trip = .{ .target = 5, .distance = 2, .dwell = 30 } };
    for (&s.ground.spoil) |*v| if (v.* > 0) {
        v.* -= 1;
        break;
    };
    try g.step();
    try t.expectEqual(1, g.world.entities.count());
    try t.expect(!s.site.nodes[5].claimed);
    try t.expectEqual(1, s.loose[3]);
    try t.expectEqualSlices(u32, &.{ 1, 0, 1 }, &s.deaths);
    try g.validate();
    const bytes = try g.save(t.allocator);
    defer t.allocator.free(bytes);
    const resumed = try Game.load(t.allocator, bytes);
    defer resumed.destroy();
    try resumed.step();
    try t.expectEqual(0, resumed.totals().loose);
    try t.expectEqual(1, resumed.totals().hauling);
    try advance(resumed, 5);
    try t.expectEqual(11, resumed.totals().deposited);
    try resumed.validate();
}

test "starvation removes a worker without deleting an unrelated worker or its reserves" {
    const g = try Game.start(t.allocator, 6, 2);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    const rows = g.world.entities.rowsMut();
    const other = rows[1].id;
    rows[0].value = .{ .body = .{ .crop = 0, .fasting = sim.life.grace - 1 } };
    rows[1].value = .{};
    s.metabolized = sim.life.capacity;
    try g.step();
    try t.expectEqual(1, s.deaths[1]);
    try t.expectEqual(other, g.world.entities.rows()[0].id);
    try g.validate();
}

test "a hungry worker checks its last store and forgets it only on contact" {
    const g = try Game.start(t.allocator, 1, 1);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    const ant = &g.world.entities.rowsMut()[0].value;
    ant.* = .{ .last_store = 5, .body = .{ .crop = 1000 } };
    s.metabolized = sim.life.capacity - 1000;
    try g.step();
    try t.expectEqual(5, ant.trip.target);
    try advance(g, 5);
    try t.expectEqual(5, ant.last_store);
    try g.step();
    try t.expectEqual(0, ant.last_store);
    try g.validate();
}

test "wall strokes skip protected cells, ignore duplicates and roll back disconnected segments" {
    const g = try Game.start(t.allocator, 8, 0);
    defer g.destroy();
    const before = try g.save(t.allocator);
    defer t.allocator.free(before);
    try t.expectError(error.Disconnected, g.walls(&.{ land.width, 1, 10 }, false));
    const after = try g.save(t.allocator);
    defer t.allocator.free(after);
    try t.expectEqualSlices(u8, before, after);
    try t.expect(try g.home.step(0) != null);
    const points = [_]land.Cell{ land.nest, 10, 10, 11, 12, land.central(76, 14) };
    try t.expectEqual(3, try g.walls(&points, false));
    try t.expectEqual(0, try g.walls(&points, false));
    try t.expectEqual(3, try g.walls(&points, true));
    try g.validate();
}

test "cold pauses laying and warmth lets a queen raise small first workers on finite reserves" {
    const g = try Game.start(t.allocator, 42, 0);
    defer g.destroy();
    const f = &g.world.state.family;
    f.climate.temperature = 12;
    try advance(g, 300);
    try t.expect(g.world.state.queen.settled(&g.world.state.site));
    try t.expectEqual(0, f.laid);
    const initial = f.energy;
    f.climate.temperature = 25;
    try advance(g, 300);
    try t.expect(f.stages()[1] > 0 and f.feedings > 0 and f.energy < initial);
    try t.expectEqual(0, f.donations);
    try advance(g, 75);
    try t.expect(g.world.entities.count() > 0);
    try t.expect(g.world.entities.rows()[0].value.small);
    try g.validate();
}

test "a starving queen cannot feed larvae out of an empty reserve" {
    const g = try Game.start(t.allocator, 42, 0);
    defer g.destroy();
    const f = &g.world.state.family;
    try advance(g, 300);
    try t.expect(f.stages()[1] > 0);
    f.spent += f.energy;
    f.energy = 0;
    const feeds = f.feedings;
    try advance(g, 125);
    try t.expectEqual(feeds, f.feedings);
    try t.expect(f.lost[0] > 0);
    try g.validate();
}

test "queen death ends laying but does not destroy a viable pupa" {
    const g = try Game.start(t.allocator, 42, 0);
    defer g.destroy();
    const f = &g.world.state.family;
    for (0..650) |_| {
        if (f.stages()[2] > 0) break;
        try g.step();
    }
    try t.expect(f.stages()[2] > 0);
    try t.expectEqual(0, g.world.entities.count());
    f.lifespan = f.age + 1;
    const laid = f.laid;
    try advance(g, 115);
    try t.expectEqual(.age, f.cause);
    try t.expectEqual(laid, f.laid);
    try t.expect(g.world.entities.count() > 0);
    try g.validate();
}

test "dry air kills vulnerable brood and sustained extreme heat kills the queen" {
    const g = try Game.start(t.allocator, 42, 0);
    defer g.destroy();
    const f = &g.world.state.family;
    try advance(g, 250);
    f.climate.humidity = 35;
    try advance(g, 90);
    try t.expect(f.lost[1] > 0);
    f.climate = .{ .temperature = 38 };
    try advance(g, 305);
    try t.expect(f.lost[2] > 0);
    try t.expectEqual(.heat, f.cause);
    try g.validate();
}

test "a nurse transporting brood retains the same charge through a checkpoint" {
    const g = try Game.create(t.allocator, 7, 360, 11);
    defer g.destroy();
    const f = &g.world.state.family;
    search: for (0..1800) |_| {
        try g.step();
        for (f.young[0..f.count]) |b| if (b.carrier != 0 and b.node > sim.nest.founding) break :search;
    } else return error.NoTransport;
    try g.validate();
    const mid = try g.save(t.allocator);
    defer t.allocator.free(mid);
    const restored = try Game.load(t.allocator, mid);
    defer restored.destroy();
    try advance(g, 90);
    try advance(restored, 90);
    const ref = try g.save(t.allocator);
    defer t.allocator.free(ref);
    const actual = try restored.save(t.allocator);
    defer t.allocator.free(actual);
    try t.expectEqualSlices(u8, ref, actual);
    try restored.validate();
}

test "scent loss is exact to a hundredth of a percent, including faint trails" {
    try t.expectEqual(1, try land.parseDecay("0.01"));
    try t.expectEqual(79, try land.parseDecay(".79"));
    try t.expectEqual(125, try land.parseDecay("1.25"));
    try t.expectEqual(2000, try land.parseDecay("20"));
    for ([_][]const u8{ "", "0", "1.001", "20.01", "-2", ".", "3.2.5", "nan" }) |bad|
        try t.expectError(error.InvalidDecay, land.parseDecay(bad));
    var ground = land.Ground{};
    var scratch: land.Trail = undefined;
    var evaporation: land.Trail = @splat(0);
    @memset(&ground.trail, 10000);
    ground.disperse(&scratch, &evaporation, 125);
    try t.expectEqual(9875, ground.trail[0]);
    @memset(&ground.trail, 1);
    for (0..99) |_| ground.disperse(&scratch, &evaporation, 100);
    try t.expectEqual(1, ground.trail[0]);
    ground.disperse(&scratch, &evaporation, 100);
    try t.expectEqual(0, ground.trail[0]);
}

test "a wall cuts a live trail and keeps food, odor and pheromones on their own side" {
    const g = try Game.start(t.allocator, 1, 0);
    defer g.destroy();
    const s = &g.world.state;
    try t.expectEqual(100, s.decay);
    var wall: [21]land.Cell = undefined;
    for (&wall, 0..) |*cell, i| cell.* = land.central(30, 5 + i);
    const gap = wall[10];
    const left = gap - 1;
    const right = gap + 1;
    s.ground.trail[left] = 60000;
    s.ground.trail[gap] = 700;
    s.evaporation[gap] = 20;
    try t.expectEqual(wall.len, try g.walls(&wall, false));
    try t.expectEqual(0, s.ground.trail[gap]);
    try t.expectEqual(0, s.evaporation[gap]);
    try g.edit(.food, left);
    try t.expectEqual(0, s.ground.food[right]);
    try t.expectEqual(0, g.odor[right]);
    // The shortest open detour around the wall exceeds ten passes.
    try advance(g, 30);
    try t.expectEqual(0, s.ground.trail[right]);
    try t.expectEqual(0, s.ground.trail[gap]);
    try g.edit(.clear, gap);
    try t.expect(g.odor[right] > 0);
    try advance(g, 6);
    try t.expect(s.ground.trail[right] > 0);
    try g.edit(.wall, gap);
    try t.expectEqual(0, g.odor[right]);
    try t.expectEqual(0, s.ground.trail[gap]);
    try g.validate();
}

test "no diagonal food or scent shortcut between touching wall corners" {
    const g = try Game.start(t.allocator, 1, 0);
    defer g.destroy();
    const p = land.central(30, 15);
    const diagonal = p + land.width + 1;
    const barrier = [_]land.Cell{ p + 1, p + 2, p + 3, p + 4, p + land.width, p + 2 * land.width, p + 3 * land.width, p + 4 * land.width };
    try t.expectEqual(barrier.len, try g.walls(&barrier, false));
    try g.edit(.food, p);
    const ground = &g.world.state.ground;
    try t.expectEqual(0, ground.food[diagonal]);
    try t.expectEqual(0, g.odor[diagonal]);
    ground.trail[p] = 60000;
    try advance(g, 12);
    try t.expectEqual(0, ground.trail[diagonal]);
}

test "fresh scouts outlast the former search limit and budget for the actual return route" {
    const g = try Game.start(t.allocator, 27, 1);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*n| n.claimed = false;
    for (land.patches) |p| try g.edit(.remove_food, p);
    g.world.entities.rowsMut()[0].value = .{};
    try advance(g, 400);
    const scout = g.world.entities.rows()[0].value;
    try t.expect(!scout.homing and scout.trip.target == 0);
    for (0..400) |_| {
        try g.step();
        if (g.world.entities.rows()[0].value.homing) break;
    } else return error.NoReturn;
    try g.validate();
}

test "27 workers discover food beyond a narrow passage and a winding enclosure" {
    const g = try Game.start(t.allocator, 7, 27);
    defer g.destroy();
    for (land.patches) |p| try g.edit(.remove_food, p);
    var wall: std.ArrayList(land.Cell) = .empty;
    defer wall.deinit(t.allocator);
    for (0..land.height) |y| if (y < 82 or y > 86) try wall.append(t.allocator, land.at(145, y));
    for (50..64) |x| for ([_]usize{ 21, 27 }) |y| try wall.append(t.allocator, land.central(x, y));
    for (72..93) |x| for ([_]usize{ 36, 57 }) |y| try wall.append(t.allocator, land.central(x, y));
    for (37..57) |y| for ([_]usize{ 72, 92 }) |x| if (x != 72 or y != 44) try wall.append(t.allocator, land.central(x, y));
    for (73..89) |x| try wall.append(t.allocator, land.central(x, 46));
    try t.expectEqual(wall.items.len, try g.walls(wall.items, false));
    try g.edit(.food, land.central(82, 52));
    try advance(g, 1000);
    try t.expect(g.world.state.delivered >= 2);
    try g.validate();
}

test "workers excavate at the new vertical limit and bring the soil back to the surface" {
    const g = try Game.start(t.allocator, 27, 1);
    defer g.destroy();
    const s = &g.world.state;
    const site = &s.site;
    const bottom = sim.nest.max_vertical;
    for (&site.nodes) |*n| n.claimed = false;
    // A straight shaft with a room every ten cells and an unfinished
    // chamber at its lowest point. Only this fixture skips the approach dig.
    for (sim.nest.founding + 1..bottom + 1) |i| {
        const n = &site.nodes[i];
        site.nodes[i - 1].children += 1;
        const room = i % 10 == 5 or i == bottom;
        n.* = .{ .kind = if (room) .rest else .tunnel, .length = @intCast(i), .parent = @intCast(i - 1), .branch = if (room) 0 else site.nodes[i - 1].branch + 1, .pos = .{ .y = @intCast(i) } };
        n.volume = if (i == bottom) 1 else n.fullVolume();
        for (0..n.volume) |k| s.ground.unload(land.nest + 1, k);
        site.count += 1;
    }
    site.nodes[bottom].claimed = true;
    g.world.entities.rowsMut()[0].value = .{ .nurse = true, .trip = .{ .target = bottom, .digging = true } };
    try g.validate();
    const before = g.totals().deposited;
    try advance(g, bottom);
    try t.expectEqual(bottom, site.deepest());
    try t.expectEqual(1, g.totals().hauling);
    try advance(g, bottom + 2);
    // The loaded ascent is slower than the unladen descent.
    try t.expectEqual(1, g.totals().hauling);
    try advance(g, bottom / 2);
    try t.expectEqual(before + 1, g.totals().deposited);
    try g.validate();
    site.nodes[bottom].pos.y += 1;
    try t.expectError(error.InvalidTunnel, g.validate());
}

test "foragers weigh route length, hydration, energy, heat and remembered success" {
    const g = try Game.start(t.allocator, 15, 1);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    const p = land.nest + 6;
    const cases = [_]struct { crop: u16 = 4096, water: u16 = 4096, heat: bool = false, memory: u16 = 0, detour: bool = false, turn: bool }{
        .{ .turn = false },
        .{ .crop = 130, .turn = true },
        .{ .crop = 130, .memory = 120, .turn = false },
        .{ .water = 60, .turn = true },
        .{ .water = 100, .turn = false },
        .{ .water = 100, .heat = true, .turn = true },
        .{ .crop = 160, .turn = false },
        .{ .crop = 160, .detour = true, .turn = true },
    };
    for (cases) |case| {
        if (case.detour) {
            var wall: [33]land.Cell = undefined;
            for (&wall, 0..) |*q, i| q.* = land.central(41, 15 + i);
            try t.expectEqual(wall.len, try g.walls(&wall, false));
        }
        s.family.climate.temperature = if (case.heat) 34 else 25;
        const a = &g.world.entities.rowsMut()[0].value;
        a.* = .{ .cell = p, .previous = p, .source = p + 4, .memory = case.memory, .body = .{ .water = case.water, .crop = case.crop } };
        s.metabolized = sim.life.capacity - case.crop;
        try g.step();
        try t.expectEqual(case.turn, g.world.entities.rows()[0].value.homing);
        try g.validate();
    }
}

test "breakthroughs conserve soil, shorten return trips and survive checkpoints" {
    const g = try Game.create(t.allocator, 7, 360, 11);
    defer g.destroy();
    const s = &g.world.state;
    for (0..4000) |_| {
        try g.step();
        if (s.links.crossings > 0) break;
    } else return error.NoShortcut;
    try t.expect(s.links.count() > 0);
    try g.validate();
    const bytes = try g.save(t.allocator);
    defer t.allocator.free(bytes);
    const restored = try Game.load(t.allocator, bytes);
    defer restored.destroy();
    try advance(g, 75);
    try advance(restored, 75);
    try restored.validate();
    const a = try g.save(t.allocator);
    defer t.allocator.free(a);
    const b = try restored.save(t.allocator);
    defer t.allocator.free(b);
    try t.expectEqualSlices(u8, a, b);
    for (s.links.peer, 0..) |other, i| {
        if (other == 0 or s.site.nodes[i].length < s.site.nodes[other].length) continue;
        var trip = sim.nest.Trip{ .target = @intCast(i), .distance = s.site.nodes[i].length, .soil = true, .returning = true };
        const distance = trip.distance;
        s.links.stepHome(&s.site, &trip, &s.stability);
        try t.expectEqual(other, trip.position(&s.site));
        try t.expect(trip.distance + 1 < distance);
        try t.expect(trip.soil);
        s.links.peer[i] = 0;
        try t.expectError(error.InvalidLink, g.validate());
        break;
    } else return error.NoShortcut;
}

test "loose or saturated roofs fail while compact soil stays open and moisture penetrates gradually" {
    var site = sim.nest.Site{ .layers = 1 };
    for (0..11) |_| site.found();
    for (6..16) |i| {
        site.nodes[i] = .{ .pos = .{ .x = @intCast(i - 5), .y = 5 }, .parent = @intCast(i - 1), .kind = .tunnel, .length = @intCast(i), .volume = 1, .branch = @intCast(i - 5) };
        site.nodes[i - 1].children += 1;
        site.count += 1;
    }
    try site.validate(0);
    var surface = land.Ground{};
    var stable = sim.nest.Stability{};
    var loose = stable;
    var wet = stable;
    loose.ground.compaction = 0;
    wet.ground.moisture = 100;
    wet.assess(&site, &.{}, &surface, 7, 80, 8);
    try t.expect(wet.ground.layers[0] > wet.ground.layers[5]);
    try t.expectEqual(45, wet.ground.layers[124]);
    for (2..900) |i| {
        stable.assess(&site, &.{}, &surface, 7, 80, i * 8);
        loose.assess(&site, &.{}, &surface, 7, 80, i * 8);
        wet.assess(&site, &.{}, &surface, 7, 80, i * 8);
    }
    try t.expectEqual(0, stable.total);
    try t.expect(loose.blocked > 0 and wet.blocked > 0);
    try t.expectEqual(0, wet.debris[sim.nest.founding]);
    try loose.validate(&site);
    try wet.validate(&site);
}

test "a roof fall strands workers and brood until a worker clears and hauls the debris" {
    const g = try Game.start(t.allocator, 7, 2);
    defer g.destroy();
    const s = &g.world.state;
    const site = &s.site;
    site.nodes[5].claimed = false;
    site.nodes[5].children = 1;
    site.nodes[6] = .{ .pos = .{ .x = 1, .y = 5 }, .length = 6, .parent = 5, .branch = 1, .kind = .tunnel, .volume = 1, .children = 1 };
    site.nodes[7] = .{ .pos = .{ .x = 2, .y = 5 }, .length = 7, .parent = 6, .kind = .nursery, .volume = 5 };
    site.count = 8;
    for (0..6) |k| s.ground.unload(land.nest + 1, k);
    s.stability.total = 1;
    s.stability.falls[6] = 1;
    s.stability.blocked = 1;
    s.stability.debris[6] = 8;
    const rows = g.world.entities.rowsMut();
    rows[0].value = .{ .nurse = true, .trip = .{ .target = 7, .distance = 5, .dwell = 32 } };
    rows[1].value = .{ .nurse = true, .trip = .{ .target = 7, .distance = 6, .returning = true } };
    s.family.laid = 1;
    s.family.count = 1;
    s.family.energy -= 512;
    s.family.young[0] = .{ .id = 1, .node = 7 };
    const surface = g.totals().deposited;
    try g.validate();
    try advance(g, 5);
    try t.expectEqual(5, g.world.entities.rows()[0].value.trip.position(site));
    try t.expectEqual(6, g.world.entities.rows()[1].value.trip.position(site));
    try t.expectEqual(5, s.family.young[0].unattended);
    try t.expectEqual(3, s.stability.debris[6]);
    const mid = try g.save(t.allocator);
    defer t.allocator.free(mid);
    const restored = try Game.load(t.allocator, mid);
    defer restored.destroy();
    try advance(restored, 3);
    try t.expectEqual(0, restored.world.state.stability.blocked);
    try t.expectEqual(1, restored.totals().hauling);
    try t.expectEqual(5, restored.world.entities.rows()[1].value.trip.position(site));
    try advance(restored, 7);
    try t.expectEqual(surface + 1, restored.totals().deposited);
    try restored.validate();
    restored.world.state.stability.total = 0;
    try t.expectError(error.InvalidSoil, restored.validate());
}

test "expanded surface supports the far corner, food edits and walls beyond the old boundaries" {
    try t.expectEqual(9 * land.old_size, land.size);
    try t.expectEqual(land.nest, try land.expand(38 + 31 * 96));
    const g = try Game.start(t.allocator, 7, 0);
    defer g.destroy();
    const edge = land.at(land.width - 1, land.height - 1);
    try g.edit(.food, edge);
    try t.expect(g.world.state.ground.food[edge] > 0);
    try g.edit(.remove_food, edge);
    try g.edit(.wall, edge);
    try g.edit(.clear, edge);
    try g.validate();
}

test "rain reaches the nest, then pools recede after drying without losing water on reload" {
    const g = try Game.start(t.allocator, 7, 27);
    defer g.destroy();
    const s = &g.world.state.stability;
    s.ground.moisture = 100;
    try advance(g, 1800);
    try t.expect(s.incoming > 0 and s.pooled() > 0);
    try g.validate();
    const bytes = try g.save(t.allocator);
    defer t.allocator.free(bytes);
    const resumed = try Game.load(t.allocator, bytes);
    defer resumed.destroy();
    const r = &resumed.world.state.stability;
    try t.expectEqual(s.pooled(), r.pooled());
    r.ground.moisture = 5;
    try advance(resumed, 2400);
    try t.expect(r.outgoing > s.outgoing and r.pooled() < s.pooled());
    try resumed.validate();
    r.incoming += 1;
    try t.expectError(error.InvalidWater, resumed.validate());
}

test "a plug seals water flow and slides only one edge downhill per pass" {
    var site = sim.nest.Site{ .layers = 1 };
    for (0..11) |_| site.found();
    for (6..9) |i| {
        site.nodes[i] = .{ .parent = @intCast(i - 1), .pos = .{ .y = @intCast(i) }, .kind = .tunnel, .length = @intCast(i), .branch = @intCast(i - 5), .volume = 1 };
        site.nodes[i - 1].children += 1;
        site.count += 1;
    }
    try site.validate(0);
    var st = sim.nest.Stability{ .total = 1, .blocked = 1 };
    st.falls[6] = 1;
    st.debris[6] = 12;
    st.pool[5] = 40;
    st.incoming = 40;
    var ground = land.Ground{};
    st.assess(&site, &.{}, &ground, 7, 80, 16);
    try t.expectEqual(0, st.pool[6]);
    try t.expectEqual(12, st.debris[7]);
    try t.expectEqual(1, st.shifts);
    st.assess(&site, &.{}, &ground, 7, 80, 24);
    st.assess(&site, &.{}, &ground, 7, 80, 32);
    try t.expect(st.pool[6] > 0);
    try t.expectEqual(12, st.debris[8]);
    try t.expectEqual(1, st.blocked);
    try t.expectEqual(1, st.total);
    try st.validate(&site);
}

test "crowded surface traffic queues and carries every crumb home" {
    const g = try Game.start(t.allocator, 7, 12);
    defer g.destroy();
    const s = &g.world.state;
    for (&s.site.nodes) |*node| node.claimed = false;
    s.supplied += 12;
    for (g.world.entities.rowsMut()) |*row| row.value = .{ .cell = land.nest + 6, .previous = land.nest + 6, .cargo = true };
    try g.step();
    try t.expectEqual(8, s.stability.delays);
    try t.expectEqual(12, g.totals().carrying);
    try advance(g, 16);
    try t.expectEqual(12, s.delivered);
    try g.validate();
}
