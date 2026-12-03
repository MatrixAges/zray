const std = @import("std");
const table = @import("intern/table.zig");
pub const StringId = u32;

/// Deterministic contiguous byte pool and open-addressing interner (`StringId: u32`).
pub const StringInterner = struct {
    const Self = @This();

    pool: std.ArrayList(u8) = .empty,
    entries: std.ArrayList(table.Entry) = .empty,
    buckets: std.ArrayList(u32) = .empty,
    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        self.pool.deinit(allocator);
        self.entries.deinit(allocator);
        self.buckets.deinit(allocator);
    }

    pub fn count(self: *const Self) usize {
        return self.entries.items.len;
    }

    pub fn slice(self: *const Self, id: StringId) []const u8 {
        const entry = self.entries.items[id];

        return self.pool.items[entry.offset..][0..entry.len];
    }

    pub fn find(self: *const Self, text: []const u8) ?StringId {
        return table.probe(self.buckets.items, self.entries.items, self.pool.items, text, std.hash.Wyhash.hash(0, text)).id;
    }
    pub fn intern(self: *Self, allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!StringId {
        const hash = std.hash.Wyhash.hash(0, text);
        var hit = table.probe(self.buckets.items, self.entries.items, self.pool.items, text, hash);

        if (hit.id) |id| return id;

        if ((self.entries.items.len + 1) * 4 > self.buckets.items.len * 3) {
            try table.grow(allocator, &self.buckets, self.entries.items);

            hit = table.probe(self.buckets.items, self.entries.items, self.pool.items, text, hash);
        }

        if (text.len > std.math.maxInt(u32) - self.pool.items.len or self.entries.items.len >= std.math.maxInt(u32)) return error.OutOfMemory;
        try self.entries.ensureUnusedCapacity(allocator, 1);
        try self.pool.ensureUnusedCapacity(allocator, text.len);

        const id: StringId = @intCast(self.entries.items.len);

        self.entries.appendAssumeCapacity(.{ .offset = @intCast(self.pool.items.len), .len = @intCast(text.len), .hash = hash });
        self.pool.appendSliceAssumeCapacity(text);

        self.buckets.items[hit.slot] = id + 1;

        return id;
    }
};
