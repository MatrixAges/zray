const std = @import("std");
pub const Entry = struct { offset: u32, len: u32, hash: u64 };
pub const Probe = struct { slot: usize, id: ?u32 };

pub fn probe(buckets: []const u32, entries: []const Entry, pool: []const u8, text: []const u8, hash: u64) Probe {
    if (buckets.len == 0) return .{ .slot = 0, .id = null };

    const mask = buckets.len - 1;
    var slot: usize = @intCast(hash & mask);

    while (true) {
        const encoded = buckets[slot];

        if (encoded == 0) return .{ .slot = slot, .id = null };

        const id = encoded - 1;
        const entry = entries[id];

        if (entry.hash == hash and entry.len == text.len and std.mem.eql(u8, pool[entry.offset..][0..entry.len], text)) {
            return .{ .slot = slot, .id = id };
        }

        slot = (slot + 1) & mask;
    }
}

pub fn grow(allocator: std.mem.Allocator, buckets: *std.ArrayList(u32), entries: []const Entry) std.mem.Allocator.Error!void {
    const capacity = @max(@as(usize, 16), buckets.items.len * 2);
    const next = try allocator.alloc(u32, capacity);

    @memset(next, 0);

    const mask = capacity - 1;

    for (entries, 0..) |entry, id| {
        var slot: usize = @intCast(entry.hash & mask);

        while (next[slot] != 0) slot = (slot + 1) & mask;

        next[slot] = @intCast(id + 1);
    }

    allocator.free(buckets.items);

    buckets.* = std.ArrayList(u32).fromOwnedSlice(next);
}
