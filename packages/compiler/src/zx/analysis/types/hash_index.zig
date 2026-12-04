const std = @import("std");
const Self = @This();

buckets: std.ArrayList(u32) = .empty,
next_in_bucket: std.ArrayList(u32) = .empty,
hashes: std.ArrayList(u64) = .empty,
// Paired with the table's immutable prefix. Truncation must invalidate the index.
pub fn view(self: *const Self, comptime Target: type) Target {
    return .{
        .buckets = self.buckets.items,
        .next_in_bucket = self.next_in_bucket.items,
        .hashes = self.hashes.items,
    };
}

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    self.buckets.deinit(allocator);
    self.next_in_bucket.deinit(allocator);
    self.hashes.deinit(allocator);
}

pub fn invalidate(self: *Self) void {
    self.buckets.clearRetainingCapacity();
    self.next_in_bucket.clearRetainingCapacity();
    self.hashes.clearRetainingCapacity();
}

pub fn reserve(self: *Self, allocator: std.mem.Allocator, refreshed: anytype, extra: usize) !void {
    const count = if (refreshed) |index| index.hashes.len else self.hashes.items.len;

    if (refreshed) |index| try self.buckets.ensureTotalCapacity(allocator, index.buckets.len);
    try self.next_in_bucket.ensureTotalCapacity(allocator, count + extra);
    try self.hashes.ensureTotalCapacity(allocator, count + extra);
}

pub fn publish(self: *Self, refreshed: anytype) void {
    if (refreshed) |index| {
        self.buckets.appendSliceAssumeCapacity(index.buckets);
        self.next_in_bucket.appendSliceAssumeCapacity(index.next_in_bucket);
        self.hashes.appendSliceAssumeCapacity(index.hashes);
    }
}

pub fn append(self: *Self, hash: u64, slot: usize) void {
    self.hashes.appendAssumeCapacity(hash);
    self.next_in_bucket.appendAssumeCapacity(if (hash == 0) 0 else self.buckets.items[slot]);

    if (hash != 0) self.buckets.items[slot] = @intCast(self.hashes.items.len);
}

pub fn apply(self: *Self, allocator: std.mem.Allocator, refreshed_index: anytype, rows: anytype) std.mem.Allocator.Error!void {
    var refreshed: Self = .{};

    errdefer refreshed.deinit(allocator);

    const target = if (refreshed_index != null) &refreshed else self;

    try target.reserve(allocator, refreshed_index, rows.len);

    target.publish(refreshed_index);

    for (rows) |row| target.append(row.hash, @intCast(row.slot));

    if (refreshed_index != null) {
        self.deinit(allocator);

        self.* = refreshed;
    }
}
