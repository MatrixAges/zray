const std = @import("std");
const simd = @import("simd");
const table = @import("intern/table.zig");
pub const StringId = u32;

/// Deterministic contiguous byte pool and open-addressing interner (`StringId: u32`).
pub const StringInterner = struct {
    const Self = @This();

    pool: std.ArrayList(u8) = .empty,
    entries: std.ArrayList(table.Entry) = .empty,
    controls: []u8 = &.{},
    buckets: []u32 = &.{},
    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        self.pool.deinit(allocator);
        self.entries.deinit(allocator);
        allocator.free(self.controls);
        allocator.free(self.buckets);
    }

    pub fn count(self: *const Self) usize {
        return self.entries.items.len;
    }

    pub fn slice(self: *const Self, id: StringId) []const u8 {
        const entry = self.entries.items[id];

        return self.pool.items[entry.offset..][0..entry.len];
    }
    fn probe(self: *const Self, text: []const u8, hash: u64) table.Probe {
        return table.probe(self.controls, self.buckets, self.entries.items, self.pool.items, text, hash);
    }
    pub fn find(self: *const Self, text: []const u8) ?StringId {
        return self.probe(text, simd.rapidhashNano(text)).id;
    }
    pub fn intern(self: *Self, allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!StringId {
        const hash = simd.rapidhashNano(text);
        var hit = self.probe(text, hash);

        if (hit.id) |id| return id;

        if (text.len > std.math.maxInt(u32) - self.pool.items.len or
            self.count() >= std.math.maxInt(u32)) return error.OutOfMemory;

        if (self.count() == self.buckets.len - self.buckets.len / 8) {
            try table.grow(allocator, &self.controls, &self.buckets, self.entries.items);

            hit = self.probe(text, hash);
        }

        // Both lists own any reserved space even if the second reservation fails.
        try self.entries.ensureUnusedCapacity(allocator, 1);
        try self.pool.ensureUnusedCapacity(allocator, text.len);

        const id: StringId = @intCast(self.entries.items.len);

        self.entries.appendAssumeCapacity(.{ .offset = @intCast(self.pool.items.len), .len = @intCast(text.len), .hash = hash });
        self.pool.appendSliceAssumeCapacity(text);
        table.insert(self.controls, self.buckets, hit.slot, hash, id);

        return id;
    }
};
