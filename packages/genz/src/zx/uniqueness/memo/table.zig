const std = @import("std");
const zx = @import("zx");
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
        pub fn restore(self: *Self, records: anytype) void {
            for (records) |record| {
                var value: Value = undefined;

                inline for (@typeInfo(Value).@"struct".field_names) |name| {
                    const Column = @FieldType(Value, name);
                    const source = @field(record, name);

                    @field(value, name) = if (comptime std.mem.eql(u8, name, "output") or std.mem.eql(u8, name, "flags"))
                        std.mem.bytesAsSlice(std.meta.Elem(Column), source)

                    else
                        zx.columns.view(Column, source);
                }

                self.install(record.digest[0..@sizeOf(Digest)].*, value, record.slot);
            }
        }

        pub fn probe(self: *const Self, comptime View: type) View {
            return zx.columns.view(View, .{
                .keys = @as([]const u8, std.mem.sliceAsBytes(self.keys.items)),
                .buckets = @as([]const u32, self.buckets),
                .limit = @as(u64, self.limit),
            });
        }
    };
}

pub const Record = struct {
    const Memo = @import("../memo.zig");

    pub fn view(comptime kind: Memo.Kind, comptime Target: type, memo: ?*const Memo) ?Target {
        const cache = memo orelse return null;
        const table = &@field(cache, @tagName(kind));

        return .{
            .keys = std.mem.sliceAsBytes(table.keys.items),
            .buckets = table.buckets,
            .current = table.keys.items.len,
            .limit = table.limit,
            .digest = &cache.key,
        };
    }

    pub fn commit(comptime kind: Memo.Kind, memo: ?*Memo, value: Memo.Result(kind), receipt: anytype) Error!?u32 {
        const state = receipt orelse return null;
        const cache = memo.?;
        const table = &@field(cache, @tagName(kind));

        if (state.reserved) |reserve| try table.installCapacity(cache.arena.child_allocator, reserve.limit, reserve.buckets);

        table.install(cache.key, value, state);

        cache.changed = true;

        return @intCast(state.row);
    }
};
