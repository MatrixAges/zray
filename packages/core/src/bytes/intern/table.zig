const std = @import("std");
const simd = @import("simd");
const width = simd.config.group_width;
const Group = simd.hash_map.ControlGroup(false);
const empty = 0x80;
pub const Entry = struct { offset: u32, len: u32, hash: u64 };
pub const Probe = struct { slot: usize, id: ?u32 };

pub fn probe(controls: []const u8, buckets: []const u32, entries: []const Entry, pool: []const u8, text: ?[]const u8, hash: u64) Probe {
    if (buckets.len == 0) return .{ .slot = 0, .id = null };

    const mask = buckets.len - 1;
    var base = @as(usize, @truncate(hash)) & mask;
    var stride: usize = 0;

    while (true) {
        const group = controls[base..][0..width];

        // Rehashing only needs an empty slot. Existing IDs are already unique.
        if (text) |key| {
            var tags = Group.matches(group, @intCast(hash >> 57));

            while (tags != 0) : (tags &= tags - 1) {
                const slot = (base + Group.firstLane(tags)) & mask;
                const id = buckets[slot] - 1;
                const entry = entries[id];

                if (entry.hash == hash and entry.len == key.len and
                    std.mem.eql(u8, pool[entry.offset..][0..entry.len], key))
                {
                    return .{ .slot = slot, .id = id };
                }
            }
        }

        const free = Group.matches(group, empty);

        if (free != 0) return .{ .slot = (base + Group.firstLane(free)) & mask, .id = null };

        stride += width;
        base = (base + stride) & mask;
    }
}

pub fn insert(controls: []u8, buckets: []u32, slot: usize, hash: u64, id: u32) void {
    const tag: u8 = @intCast(hash >> 57);
    buckets[slot] = id + 1;
    controls[slot] = tag;

    if (slot < width) controls[buckets.len + slot] = tag;
}

pub fn grow(allocator: std.mem.Allocator, controls: *[]u8, buckets: *[]u32, entries: []const Entry) std.mem.Allocator.Error!void {
    const capacity = @max(@as(usize, width), buckets.*.len * 2);
    const next_controls = try allocator.alloc(u8, capacity + width);

    errdefer allocator.free(next_controls);

    const next_buckets = try allocator.alloc(u32, capacity);

    @memset(next_controls, empty);
    @memset(next_buckets, 0);

    for (entries, 0..) |entry, id| {
        const hit = probe(next_controls, next_buckets, entries, &.{}, null, entry.hash);

        insert(next_controls, next_buckets, hit.slot, entry.hash, @intCast(id));
    }

    allocator.free(controls.*);
    allocator.free(buckets.*);

    controls.* = next_controls;
    buckets.* = next_buckets;
}
