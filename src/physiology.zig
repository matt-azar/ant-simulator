//! Discrete worker metabolism. One food unit fills an empty crop.
//! Durations are accelerated sandbox parameters, not species life tables.
const std = @import("std");
const geo = @import("geonomos");
pub const capacity = 4096;
pub const tired = 380;
pub const grace = 480;
pub const Cause = enum { age, starvation, dehydration };

pub const Body = struct {
    crop: u16 = capacity,
    water: u16 = capacity,
    fatigue: u16 = 0,
    fasting: u16 = 0,
    dry: u16 = 0,
    lifespan: u16 = 48000,
    exchange: u8 = 0,

    pub fn init(seed: u64, id: u64, birth: u64) Body {
        var rng = geo.rng.at(seed, id, birth, 8);
        return .{ .lifespan = @intCast(24000 + rng.below(32001)) };
    }
    pub fn valid(b: Body) bool {
        return b.crop <= capacity and b.water <= capacity and b.fasting < grace and b.dry < grace and b.lifespan > 0 and b.exchange <= 8;
    }
    pub fn hungry(b: Body) bool {
        return b.crop <= capacity / 3;
    }
    pub fn thirsty(b: Body) bool {
        return b.water <= capacity / 3;
    }
    pub fn advance(b: *Body, now: u64, exposure: u16, resting: bool, heavy: bool) u16 {
        b.exchange -|= 1;
        const cost: u16 = if (resting) 1 else if (heavy) 3 else 2;
        const used = @min(b.crop, cost);
        b.crop -= used;
        if (exposure > 0) b.water -|= exposure else if (now % 4 == 0) b.water -|= 1;
        if (resting) {
            b.fatigue -|= 8;
        } else if (exposure > 0 and !heavy) {
            // Unladen walking on the surface is less taxing than hauling.
            b.fatigue +|= (exposure + @as(u16, @intCast(now % 2))) / 2;
        } else b.fatigue +|= cost - 1;
        return used;
    }
    pub fn mortality(b: *Body, age: u16) ?Cause {
        b.fasting = if (b.crop == 0) b.fasting + 1 else 0;
        b.dry = if (b.water == 0) b.dry + 1 else 0;
        if (age >= b.lifespan) return .age;
        if (b.fasting >= grace) return .starvation;
        if (b.dry >= grace) return .dehydration;
        return null;
    }
    pub fn eat(b: *Body, amount: u16) void {
        std.debug.assert(amount <= capacity - b.crop);
        b.crop += amount;
        b.water = @min(capacity, b.water + amount / 2);
    }
};

// Greenwald et al., eLife 2018, doi:10.7554/eLife.31730, Fig. 3.
// Positive forager-to-recipient transfers were approximately exponential
// with mean 0.14 times the recipient's remaining capacity. Precompute
// midpoint quantiles so all hosts use the same integer arithmetic at runtime.
const quantiles = blk: {
    @setEvalBranchQuota(12000);
    var table: [256]u16 = undefined;
    for (&table, 0..) |*q, i| {
        const tail = (@as(f64, @floatFromInt(i)) + 0.5) / 256.0;
        q.* = @intFromFloat(@round(-@log(tail) * 0.14 * capacity));
    }
    break :blk table;
};

pub fn transfer(donor: *Body, recipient: *Body, draw: u8) u16 {
    const vacancy = capacity - recipient.crop;
    const offered = (@as(u32, vacancy) * quantiles[draw] + capacity / 2) / capacity;
    const amount: u16 = @intCast(@min(offered, vacancy, donor.crop -| capacity / 4));
    if (amount == 0) return 0;
    donor.crop -= amount;
    recipient.crop += amount;
    const water = @min(amount / 2, donor.water / 2, capacity - recipient.water);
    donor.water -= water;
    recipient.water += water;
    recipient.exchange = 8;
    donor.exchange = 8;
    return amount;
}

test "well supplied donors transfer about 14 percent of empty space without creating food or water" {
    for ([_]u16{ 0, 1024, 3072 }) |filled| {
        var sum: u32 = 0;
        for (0..256) |i| {
            var donor = Body{};
            var recipient = Body{ .crop = filled, .water = 32 };
            sum += transfer(&donor, &recipient, @intCast(i));
            try std.testing.expectEqual(capacity + filled, donor.crop + recipient.crop);
            try std.testing.expectEqual(capacity + 32, donor.water + recipient.water);
        }
        const mean = @as(f64, @floatFromInt(sum)) / 256.0 / @as(f64, @floatFromInt(capacity - filled));
        try std.testing.expectApproxEqAbs(@as(f64, 0.14), mean, 0.001);
    }
}
