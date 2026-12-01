const std = @import("std");
const zx = @import("zx");
const generated = @import("genz_options").generated_analysis;
const Digest = @import("../memo.zig").Digest;
const unused = @import("generated_uniqueness_memo_unused");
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

                self.buckets[bucket] = slot.row + 1;
            } else {
                self.values.items[slot.row] = value;
            }
        }
        pub fn installCapacity(self: *Self, allocator: std.mem.Allocator, limit: u64, buckets: []const u32) Error!void {
            const next = try Reserve.prepare(self, allocator, @intCast(limit), buckets);

            allocator.free(self.buckets);

            self.buckets = next;
            self.limit = @intCast(limit);
        }

        pub fn hasUnused(self: *const Self) bool {
            const used = zx.memory.borrowReadColumn(bool, "used", self.values.items);
            const input: std.meta.Child(unused.Input) = .{ .count = self.values.items.len, .used = @ptrCast(&used) };
            var buffer: [512]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            return unused.executeIn(scratch.allocator(), &input) catch unreachable;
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
    const publication = Publication;

    pub fn Frame(comptime kind: Memo.Kind, comptime Target: type) type {
        return struct {
            const Self = @This();

            table: Publication.Write(@FieldType(Memo, @tagName(kind))),
            value: Memo.Result(kind),
            target: Target,
            pub fn open(self: *Self, memo: *Memo) void {
                self.table.open(&@field(memo, @tagName(kind)), memo.arena.child_allocator, &memo.changed, &memo.key, std.mem.asBytes(&self.value));

                self.target = self.table.view(Target);
            }

            pub fn publish(self: *Self, value: Memo.Result(kind), receipt: anytype) Error!?u32 {
                const state = receipt orelse return null;
                self.value = value;

                try self.table.finish(state);

                return @intCast(state.row);
            }
        };
    }
};

pub const Publication = struct {
    pub fn Write(comptime TableType: type) type {
        return struct {
            const Self = @This();
            table: *TableType,
            allocator: std.mem.Allocator,
            changed: *bool,
            key: []const u8,
            value: []const u8,
            pub fn open(self: *Self, table: *TableType, allocator: std.mem.Allocator, changed: *bool, key: []const u8, value: []const u8) void {
                self.* = .{
                    .table = table,
                    .allocator = allocator,
                    .changed = changed,
                    .key = key,
                    .value = value,
                };
            }
            pub fn view(self: *Self, comptime View: type) View {
                return .{
                    .keys = std.mem.sliceAsBytes(self.table.keys.items),
                    .buckets = self.table.buckets,
                    .current = self.table.keys.items.len,
                    .limit = self.table.limit,
                    .digest = self.key,
                };
            }
            pub fn finish(self: *Self, state: anytype) std.mem.Allocator.Error!void {
                const table = self.table;
                const limit: usize = @intCast(state.limit);

                const buckets = if (state.buckets.len == 0)
                    table.buckets
                else
                    try Reserve.prepare(table, self.allocator, limit, state.buckets);

                const row: usize = @intCast(state.row);

                if (state.bucket) |bucket| {
                    @memcpy(std.mem.asBytes(&table.keys.allocatedSlice()[row]), self.key);

                    buckets[bucket] = @intCast(row + 1);
                }

                @memcpy(std.mem.asBytes(&table.values.allocatedSlice()[row]), self.value);

                if (state.buckets.len != 0) {
                    self.allocator.free(table.buckets);

                    table.buckets = buckets;
                }

                table.keys.items.len = state.used;
                table.values.items.len = state.used;
                table.limit = limit;
                self.changed.* = true;
            }
        };
    }
};

const Reserve = struct {
    pub fn prepare(table: anytype, allocator: std.mem.Allocator, limit: usize, buckets: []const u32) std.mem.Allocator.Error![]u32 {
        try table.keys.ensureTotalCapacity(allocator, limit);
        try table.values.ensureTotalCapacity(allocator, limit);

        return allocator.dupe(u32, buckets);
    }
};
