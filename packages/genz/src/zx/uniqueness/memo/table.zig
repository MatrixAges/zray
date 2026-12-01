const std = @import("std");
const generated = @import("genz_options").generated_analysis;
const Digest = @import("../memo.zig").Digest;
const Error = std.mem.Allocator.Error;

pub fn Table(comptime Value: type) type {
    if (!generated) return std.AutoHashMapUnmanaged(Digest, Value);

    return struct {
        const Self = @This();
        pub const empty: Self = .{};

        keys: std.ArrayList(Digest) = .empty,
        values: std.ArrayList(Value) = .empty,
        buckets: []u32 = &.{},
        limit: usize = 0,
        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.keys.deinit(allocator);
            self.values.deinit(allocator);
            allocator.free(self.buckets);
        }

        pub fn install(self: *Self, key: Digest, value: Value, slot: anytype) void {
            if (slot.bucket) |bucket| {
                self.keys.appendAssumeCapacity(key);
                self.values.appendAssumeCapacity(value);

                self.buckets[bucket] = @intCast(slot.row + 1);
            } else {
                self.values.items[slot.row] = value;
            }
        }
        pub fn installCapacity(self: *Self, allocator: std.mem.Allocator, limit: u64, buckets: []const u32) Error!void {
            const capacity: usize = @intCast(limit);

            try self.keys.ensureTotalCapacity(allocator, capacity);
            try self.values.ensureTotalCapacity(allocator, capacity);

            const next = try allocator.dupe(u32, buckets);

            allocator.free(self.buckets);

            self.buckets = next;
            self.limit = capacity;
        }

        pub fn probe(self: *const Self, comptime View: type) View {
            return .{
                .keys = std.mem.sliceAsBytes(self.keys.items),
                .buckets = self.buckets,
            };
        }
    };
}

pub const Record = struct {
    const Memo = @import("../memo.zig");

    pub fn Frame(comptime kind: Memo.Kind, comptime Target: type) type {
        return struct {
            const Self = @This();
            memo: *Memo,
            target: Target,
            pub fn open(self: *Self, memo: *Memo) void {
                const table = &@field(memo, @tagName(kind));

                self.* = .{
                    .memo = memo,
                    .target = .{
                        .keys = std.mem.sliceAsBytes(table.keys.items),
                        .buckets = table.buckets,
                        .current = table.keys.items.len,
                        .limit = table.limit,
                        .digest = &memo.key,
                    },
                };
            }
            pub fn publish(self: *Self, value: Memo.Result(kind), receipt: anytype) Error!?u32 {
                const state = receipt orelse return null;
                const memo = self.memo;
                const table = &@field(memo, @tagName(kind));

                if (state.reserved) |reserve| try table.installCapacity(memo.arena.child_allocator, reserve.limit, reserve.buckets);

                table.install(memo.key, value, state);

                memo.changed = true;

                return @intCast(state.row);
            }
        };
    }
};
