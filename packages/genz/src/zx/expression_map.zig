const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");

pub const Probe = struct {
    checked: bool = false,
    value: ?u32 = null,
    pub fn view(self: Probe, comptime Target: type) Target {
        return .{ .checked = self.checked, .value = self.value };
    }
};

pub fn Map(comptime Key: type) type {
    comptime {
        const info = @typeInfo(Key);

        if (info != .@"enum" or info.@"enum".tag_type != u32) @compileError("Expression map keys must use enum(u32)");
    }

    return struct {
        const Self = @This();

        gens: std.ArrayList(u32) = .empty,
        values: std.ArrayList(u32) = .empty,
        current_gen: u32 = 1,
        count: u64 = 0,
        allocator: ?std.mem.Allocator = null,
        pub const empty: Self = .{};
        pub const SnapshotBuffer = [256]u8;

        pub fn put(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId) std.mem.Allocator.Error!void {
            const raw = @backingInt(key);

            try self.reserveSlot(allocator, raw);
            if (self.gens.items[raw] != self.current_gen) self.count += 1;

            self.gens.items[raw] = self.current_gen;
            self.values.items[raw] = @backingInt(value);
        }
        pub fn observe(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId, reads: []const u64) std.mem.Allocator.Error!u64 {
            const raw = @backingInt(key);
            const prior: u64 = if (raw < reads.len) reads[raw] else 0;

            try self.put(allocator, key, value);

            return prior;
        }
        pub const Binding = struct {
            map: *Self,
            key: Key,
            previous: ?node.ExpressionId,
            pub inline fn restore(self: Binding) void {
                self.map.restoreSlot(self.key, self.previous);
            }
        };
        pub inline fn bind(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId) std.mem.Allocator.Error!Binding {
            const previous = self.get(key);

            try self.put(allocator, key, value);

            return .{ .map = self, .key = key, .previous = previous };
        }
        pub fn restoreEntry(self: *Self, _: std.mem.Allocator, key: Key, previous: ?node.ExpressionId) void {
            self.restoreSlot(key, previous);
        }
        fn restoreSlot(self: *Self, key: Key, previous: ?node.ExpressionId) void {
            if (previous) |value| {
                const raw = @backingInt(key);

                std.debug.assert(raw < self.gens.items.len and raw < self.values.items.len);

                if (self.gens.items[raw] != self.current_gen) self.count += 1;

                self.gens.items[raw] = self.current_gen;
                self.values.items[raw] = @backingInt(value);
            } else {
                _ = self.remove(key);
            }
        }
        pub fn get(self: *const Self, key: Key) ?node.ExpressionId {
            const index = @backingInt(key);

            if (index >= self.gens.items.len or self.gens.items[index] != self.current_gen) return null;

            return @fromBackingInt(self.values.items[index]);
        }
        pub fn read(self: *const Self, key: Key, reads: []u64, probe: Probe) ?node.ExpressionId {
            const value: node.ExpressionId = if (probe.checked)
                @fromBackingInt(probe.value orelse return null)
            else
                self.get(key) orelse return null;

            reads[@backingInt(key)] += 1;

            return value;
        }

        pub fn remove(self: *Self, key: Key) bool {
            return self.removeRaw(@backingInt(key));
        }
        fn removeRaw(self: *Self, raw: u32) bool {
            if (raw >= self.gens.items.len or self.gens.items[raw] != self.current_gen) return false;

            self.gens.items[raw] = 0;
            self.count -= 1;

            return true;
        }
        pub fn removeKeys(self: *Self, keys: []const u32) void {
            for (keys) |key| {
                if (self.count == 0) break;

                _ = self.removeRaw(key);
            }
        }
        pub fn snapshot(self: *const Self, allocator: std.mem.Allocator, keys: []const Key) std.mem.Allocator.Error![]const ?u32 {
            if (keys.len == 0) return &.{};

            const values = try allocator.alloc(?u32, keys.len);

            for (keys, values) |key, *value| {
                value.* = if (self.get(key)) |id| @backingInt(id) else null;
            }

            return values;
        }
        pub fn restore(self: *Self, _: std.mem.Allocator, keys: []const Key, values: []const ?u32) void {
            if (self.gens.items.len == 0) return;

            for (keys, 0..) |key, index| {
                self.restoreSlot(key, if (values[index]) |id| @fromBackingInt(id) else null);
            }
        }
        fn reserveSlot(self: *Self, allocator: std.mem.Allocator, key: u32) std.mem.Allocator.Error!void {
            if (key < self.gens.items.len) return;

            const len = std.math.add(usize, key, 1) catch return error.OutOfMemory;
            const additional = len - self.gens.items.len;

            try self.gens.appendNTimes(allocator, 0, additional);
            try self.values.appendNTimes(allocator, 0, additional);
        }
        pub fn reserveKeys(self: *Self, allocator: std.mem.Allocator, keys: []const u32) std.mem.Allocator.Error!void {
            if (keys.len != 0) try self.reserveSlot(allocator, std.mem.max(u32, keys));
        }
        pub fn view(self: *const Self, comptime Target: type) Target {
            return .{
                .count = self.count,
                .current_gen = self.current_gen,
                .gens = self.gens.items,
                .values = self.values.items,
            };
        }
    };
}
