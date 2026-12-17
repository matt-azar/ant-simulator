//! An accelerated, single-queen, claustral colony. Temperature determines
//! potential development. Larvae also need repeated physical feedings.
//! All food quantities use the same fixed-point units as a worker crop.
const std = @import("std");
const geo = @import("geonomos");
const life = @import("physiology.zig");
const nest = @import("nest.zig");

pub const capacity = 96;
pub const max_reserve = 36000;
const yolk = 512;
const ration = 256;
const safety = 2400;
pub const Stage = enum(u8) { egg, larva, pupa };
pub const Cause = enum(u8) { alive, age, starvation, dehydration, heat };
pub const Loss = enum(u8) { starvation, desiccation, heat, neglect };

pub const Climate = struct {
    temperature: u8 = 25,
    humidity: u8 = 80,

    pub fn valid(c: Climate) bool {
        return c.temperature >= 12 and c.temperature <= 38 and c.humidity >= 35 and c.humidity <= 100;
    }
    // Degree-ticks above a lower threshold. Development slows again
    // near the upper thermal limit. These rates are model parameters.
    pub fn rate(c: Climate) u16 {
        const t: u16 = c.temperature;
        return @min(t -| 15, (38 - t) * 2);
    }
};

pub const Young = struct {
    id: u64 = 0,
    node: u16 = nest.founding,
    carrier: u64 = 0,
    stage: Stage = .egg,
    growth: u16 = 0,
    // A small first worker (nanitic) requires less larval food.
    small: bool = false,
    fed: u16 = 0,
    prepaid: u16 = 0,
    since_meal: u16 = 0,
    unattended: u16 = 0,
    dry: u16 = 0,
    hot: u16 = 0,

    pub fn need(b: Young) u16 {
        return if (b.small) 4096 else 8192;
    }
    pub fn duration(b: Young) u16 {
        return switch (b.stage) {
            .egg => 800,
            .larva => if (b.small) 1280 else 1600,
            .pupa => 1120,
        };
    }
    fn budget(b: Young) u32 {
        return yolk + @as(u32, b.fed) + b.prepaid;
    }
    pub fn hungry(b: Young) bool {
        return b.stage == .larva and b.fed < b.need() and b.since_meal >= 4;
    }
    pub fn feed(b: *Young) void {
        std.debug.assert(b.hungry());
        b.fed += ration;
        b.since_meal = 0;
    }
    fn stress(b: *Young, c: Climate, tended: bool) ?Loss {
        b.unattended = if (tended) 0 else b.unattended +| 1;
        // Eggs have no protective cocoon. Attendants buffer moderate
        // drying but cannot compensate for a very dry or hot nest.
        const threshold: u16 = if (b.stage == .egg) 70 else if (b.stage == .larva) 65 else 55;
        const deficit = threshold -| (@as(u16, c.humidity) + @as(u16, if (tended) 8 else 0));
        b.dry = if (deficit > 0) b.dry +| deficit else b.dry -| 5;
        b.hot = if (c.temperature > 34) b.hot +| (c.temperature - 34) else b.hot -| 2;
        if (b.dry >= 1600) return .desiccation;
        if (b.hot >= 360) return .heat;
        if (b.unattended >= 180) return .neglect;
        if (b.stage == .larva and b.since_meal >= 120 and b.fed < b.need()) return .starvation;
        return null;
    }
    // Returns true only when a viable pupa ecloses. Growth cannot
    // outrun nutrition. Lost development time cannot be banked.
    pub fn develop(b: *Young, c: Climate) bool {
        const limit = b.duration();
        b.growth += c.rate();
        if (b.stage == .larva) {
            b.since_meal +|= 1;
            b.growth = @min(b.growth, @as(u32, limit) * b.fed / b.need());
        }
        if (b.growth < limit) return false;
        b.growth = 0;
        b.since_meal = 0;
        switch (b.stage) {
            .egg => b.stage = .larva,
            .larva => b.stage = .pupa,
            .pupa => return true,
        }
        return false;
    }
};

pub const Family = struct {
    climate: Climate = .{},
    age: u32 = 0,
    lifespan: u32,
    energy: u32,
    water: u16 = life.capacity,
    fasting: u16 = 0,
    dry: u16 = 0,
    hot: u16 = 0,
    cause: Cause = .alive,
    ovary: u16 = 0,
    count: u16 = 0,
    young: [capacity]Young = @splat(.{}),
    laid: u64 = 0,
    lost: [4]u32 = @splat(0),
    feedings: u64 = 0,
    transfers: u64 = 0,
    // Energy bookkeeping includes yolk, maternal reserves, failed
    // brood, tissue construction and the starting crop of each adult.
    initial: u64,
    donations: u64 = 0,
    spent: u64 = 0,
    adult_crops: u64 = 0,
    legacy_paid: u64 = 0,

    pub fn init(seed: u64, founding: bool) Family {
        var r = geo.rng.at(seed, 0, 0, 10);
        const energy: u32 = if (founding) 33648 else safety;
        return .{ .lifespan = @intCast(500000 + r.below(500001)), .energy = energy, .initial = energy };
    }
    pub fn alive(f: *const Family) bool {
        return f.cause == .alive;
    }
    pub fn losses(f: *const Family) u64 {
        var n: u64 = 0;
        for (f.lost) |v| n += v;
        return n;
    }
    pub fn stages(f: *const Family) [3]u16 {
        var totals: [3]u16 = @splat(0);
        for (f.young[0..f.count]) |b| totals[@backingInt(b.stage)] += 1;
        return totals;
    }
    pub fn hungry(f: *const Family) u16 {
        var n: u16 = 0;
        for (f.young[0..f.count]) |b| n += @intFromBool(b.hungry());
        return n;
    }
    pub fn maintain(f: *Family, now: u64, digging: bool) void {
        if (!f.alive()) return;
        f.age +|= 1;
        const c = f.climate;
        const cost: u32 = if (digging) 7 else if (c.temperature <= 16) 1 else if (c.temperature >= 30) 3 else 2;
        const used = @min(f.energy, cost);
        f.spent += used;
        f.energy -= used;
        if (digging or now % 4 == 0) f.water -|= 1;
        if (c.humidity < 60 or c.temperature > 31) f.water -|= 1;
        f.dry = if (f.water == 0) f.dry +| 1 else 0;
        f.fasting = if (f.energy == 0) f.fasting +| 1 else 0;
        f.hot = if (c.temperature > 34) f.hot +| (c.temperature - 34) else f.hot -| 2;
        if (f.age >= f.lifespan) f.cause = .age else if (f.fasting >= life.grace) f.cause = .starvation else if (f.dry >= life.grace) f.cause = .dehydration else if (f.hot >= 1200) f.cause = .heat;
    }
    pub fn receive(f: *Family, donor: *life.Body) void {
        if (!f.alive()) return;
        const food: u16 = if (f.energy < 9000) @min(ration, donor.crop -| life.capacity / 2) else 0;
        const drink: u16 = if (f.water < life.capacity * 3 / 4) @min(128, donor.water -| life.capacity / 2) else 0;
        if (food + drink == 0) return;
        donor.crop -= food;
        donor.water -= drink;
        donor.exchange = 8;
        f.energy += food;
        f.donations += food;
        f.water += drink;
        f.transfers += 1;
    }
    pub fn nourish(f: *Family, b: *Young, donor: ?*life.Body, maternal: bool) void {
        if (!b.hungry() or b.carrier != 0) return;
        if (b.prepaid >= ration) {
            b.prepaid -= ration;
        } else if (donor != null and donor.?.crop >= life.capacity / 2 + ration) {
            donor.?.crop -= ration;
            donor.?.exchange = 8;
            f.donations += ration;
        } else if (maternal and f.alive() and b.node == nest.founding and f.energy >= ration + 512) {
            f.energy -= ration;
        } else return;
        b.feed();
        f.feedings += 1;
    }
    pub fn lay(f: *Family, foundress: bool, workers: usize) void {
        if (!f.alive() or f.count >= capacity or f.water < life.capacity / 4 or f.hot > 0) return;
        // Keep enough of the foundress's finite tissue reserves to finish
        // her existing first brood before committing to another egg.
        var cost: u32 = safety + yolk;
        if (foundress) {
            cost += 4096;
            for (f.young[0..f.count]) |b| cost += b.need() - b.fed - b.prepaid;
        }
        // Prevent a small colony from starting another clutch while
        // existing larvae wait for meals or the queen is underfed.
        if (!foundress) {
            cost += 2700;
            for (f.young[0..f.count]) |b| if (b.hungry() and b.since_meal > 24) return;
        }
        if (f.energy < cost) return;
        const interval: u16 = if (foundress) 420 else if (workers < 20) 540 else if (workers < 200) 380 else 240;
        f.ovary += f.climate.rate();
        if (f.ovary < interval) return;
        f.ovary = 0;
        f.energy -= yolk;
        f.laid += 1;
        f.young[f.count] = .{ .id = f.laid, .small = foundress };
        f.count += 1;
    }
    pub fn remove(f: *Family, i: usize, loss: ?Loss) Young {
        const b = f.young[i];
        if (loss) |why| f.lost[@backingInt(why)] += 1;
        const crop: u16 = if (loss != null) 0 else if (b.small) 1536 else 2048;
        f.adult_crops += crop;
        f.spent += b.budget() - crop;
        f.count -= 1;
        f.young[i] = f.young[f.count];
        f.young[f.count] = .{};
        return b;
    }
    pub fn validate(f: *const Family, site: *const nest.Site, emerged: u64) !void {
        if (!f.climate.valid() or f.energy > max_reserve or f.water > life.capacity or f.lifespan == 0 or f.age > f.lifespan or f.ovary >= 540) return error.InvalidQueen;
        if (f.count > capacity or f.laid != emerged + f.count + f.losses()) return error.InvalidBrood;
        var total: u128 = @as(u128, f.spent) + f.energy + f.adult_crops;
        for (f.young[0..f.count], 0..) |b, i| {
            if (b.id == 0 or b.id > f.laid or b.node >= site.count or b.node < nest.founding or b.growth >= b.duration() or b.fed % ration != 0 or b.prepaid % ration != 0 or @as(u32, b.fed) + b.prepaid > b.need()) return error.InvalidBrood;
            // A carrier can die at any intermediate node on the route to a nursery.
            if ((b.stage == .egg and b.fed != 0) or (b.stage == .pupa and b.fed != b.need())) return error.InvalidBrood;
            for (f.young[0..i]) |other| if (b.id == other.id or (b.carrier != 0 and b.carrier == other.carrier)) return error.InvalidBrood;
            total += b.budget();
        }
        if (total != @as(u128, f.initial) + f.donations) return error.UnbalancedBrood;
    }
    pub fn stress(f: *const Family, b: *Young, tended: bool) ?Loss {
        return b.stress(f.climate, tended);
    }
};
