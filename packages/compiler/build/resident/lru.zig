const std = @import("std");
const rx = @import("rx");

pub fn select(comptime Batch: type, slots: [8]?*Batch, sources: []const rx.TextSource, packages: *const [32]u8) ?*Batch {
    var best: ?*Batch = slots[0];
    var best_score: usize = 0;

    for (slots) |maybe| {
        const batch = maybe orelse break;
        const same_pkg = std.mem.eql(u8, &batch.packages, packages);

        if (same_pkg and batch.versions.len == sources.len and (sources.len == 0 or (std.mem.eql(u8, batch.versions[0].path, sources[0].path) and std.mem.eql(u8, batch.versions[sources.len - 1].path, sources[sources.len - 1].path)))) return batch;

        var score: usize = @intFromBool(same_pkg);
        var i: usize = 0;
        var j: usize = 0;

        while (i < batch.versions.len and j < sources.len) {
            switch (std.mem.order(u8, batch.versions[i].path, sources[j].path)) {
                .eq => {
                    score += 2;
                    i += 1;
                    j += 1;
                },
                .lt => i += 1,
                .gt => j += 1,
            }
        }

        if (score > best_score) {
            best_score = score;
            best = batch;
        }
    }

    return best;
}

pub fn promote(comptime Batch: type, slots: *[8]?*Batch, target: *Batch) bool {
    for (slots, 0..) |slot, i| {
        if (slot != target) continue;

        std.mem.copyBackwards(?*Batch, slots[1 .. i + 1], slots[0..i]);

        slots[0] = target;

        return true;
    }

    return false;
}

pub fn push(comptime Batch: type, slots: *[8]?*Batch, target: *Batch) ?*Batch {
    const evicted = slots[slots.len - 1];

    std.mem.copyBackwards(?*Batch, slots[1..], slots[0 .. slots.len - 1]);

    slots[0] = target;

    return evicted;
}
