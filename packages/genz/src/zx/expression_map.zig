const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
pub const ReadCounter = @import("iteration_value/read_counter.zig");

pub const Probe = struct {
    checked: bool = false,
    value: ?u32 = null,
    pub fn view(self: Probe, comptime Target: type) Target {
        return .{ .checked = self.checked, .value = self.value };
    }
};

// The generated readers use core/integer/map's slot order and fingerprint.
const Table = struct {
    const used: u8 = 128;
    const columns = .{ "metadata", "keys", "values" };
    count: u64 = 0,
    metadata: std.ArrayList(u8) = .empty,
    keys: std.ArrayList(u32) = .empty,
    values: std.ArrayList(u32) = .empty,
    // The generated publisher allocates its columns in the lowering arena.
    fn adopt(view: anytype) Table {
        var table: Table = .{ .count = view.count };

        inline for (columns) |name| {
            const column = &@field(table, name);

            column.* = @TypeOf(column.*).fromOwnedSlice(@constCast(@field(view, name)));
        }

        return table;
    }
    fn position(self: *const Table, key: u32, hash: u64, tag: u8) usize {
        const marks = self.metadata.items;
        const mask = marks.len - 1;
        var slot: usize = @intCast(hash & mask);

        while (marks[slot] != 0) : (slot = (slot + 1) & mask) {
            if (marks[slot] == tag and self.keys.items[slot] == key) break;
        }

        return slot;
    }
    fn fingerprint(hash: u64) u8 {
        return used | @as(u8, @intCast(hash >> 57));
    }

    fn insert(self: *Table, slot: usize, tag: u8, key: u32, value: u32) void {
        self.metadata.items[slot] = tag;
        self.keys.items[slot] = key;
        self.values.items[slot] = value;
        self.count += 1;
    }
    fn grow(self: *Table, allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
        const capacity = if (self.metadata.items.len == 0) 8 else std.math.mul(usize, self.metadata.items.len, 2) catch return error.OutOfMemory;
        var next: Table = .{};

        errdefer inline for (columns) |name| @field(next, name).deinit(allocator);

        inline for (columns) |name| {
            const column = &@field(next, name);

            column.* = try @TypeOf(column.*).initCapacity(allocator, capacity);

            column.appendNTimesAssumeCapacity(0, capacity);
        }

        for (self.metadata.items, self.keys.items, self.values.items) |tag, key, value| {
            if (tag < used) continue;

            next.insert(next.position(key, hashKey(key), tag), tag, key, value);
        }

        // In-flight lowering requests may still borrow the old columns from the arena.
        self.* = next;
    }
    fn remove(self: *Table, slot: usize) void {
        const mask = self.metadata.items.len - 1;
        var hole = slot;
        var scan = (slot + 1) & mask;

        while (self.metadata.items[scan] != 0) : (scan = (scan + 1) & mask) {
            const key = self.keys.items[scan];
            const ideal: usize = @intCast(hashKey(key) & mask);

            if (((hole -% ideal) & mask) < ((scan -% ideal) & mask)) {
                self.metadata.items[hole] = self.metadata.items[scan];
                self.keys.items[hole] = key;
                self.values.items[hole] = self.values.items[scan];
                hole = scan;
            }
        }

        self.metadata.items[hole] = 0;
        self.count -= 1;
    }
};

fn hashKey(key: u32) u64 {
    var x: u64 = key;
    x ^= x >> 30;
    x *%= 0xbf58476d1ce4e5b9;
    x ^= x >> 27;
    x *%= 0x94d049bb133111eb;
    x ^= x >> 31;

    return x;
}

pub fn Map(comptime Key: type) type {
    comptime {
        const info = @typeInfo(Key);

        if (info != .@"enum" or info.@"enum".tag_type != u32) @compileError("Expression map keys must use enum(u32)");
    }

    return struct {
        const Self = @This();
        const Slot = struct { gen: u32 = 0, value: node.ExpressionId = @fromBackingInt(0) };
        state: Table = .{},
        slots: std.ArrayList(Slot) = .empty,
        current_gen: u32 = 1,
        allocator: ?std.mem.Allocator = null,
        pub const empty: Self = .{};
        pub const SnapshotBuffer = [256]u8;

        pub fn put(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId) std.mem.Allocator.Error!void {
            if (self.overwrite(key, value)) return;

            const raw = @backingInt(key);

            try self.reserveSlot(allocator, raw);

            const capacity: u64 = self.state.metadata.items.len;

            if ((self.state.count + 1) * 8 > capacity * 7) try self.state.grow(allocator);

            const hash = hashKey(raw);
            const tag = Table.fingerprint(hash);

            self.state.insert(self.state.position(raw, hash, tag), tag, raw, @backingInt(value));
            self.record(raw, value);
        }
        pub fn observe(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId, dense: ?[]const u64, sparse: ?*const ReadCounter) std.mem.Allocator.Error!u64 {
            const raw = @backingInt(key);
            const prior: u64 = if (dense) |reads| reads[raw] else if (sparse) |reads| reads.get(@fromBackingInt(raw)) orelse 0 else 0;

            try self.put(allocator, key, value);

            return prior;
        }
        pub const Binding = struct {
            map: *Self,
            allocator: std.mem.Allocator,
            key: Key,
            previous: ?node.ExpressionId,
            pub inline fn restore(self: Binding) void {
                self.map.restoreEntry(self.allocator, self.key, self.previous);
            }
        };
        pub inline fn bind(self: *Self, allocator: std.mem.Allocator, key: Key, value: node.ExpressionId) std.mem.Allocator.Error!Binding {
            const previous = self.get(key);

            try self.put(allocator, key, value);

            return .{ .map = self, .allocator = allocator, .key = key, .previous = previous };
        }
        pub fn restoreEntry(self: *Self, allocator: std.mem.Allocator, key: Key, previous: ?node.ExpressionId) void {
            if (previous) |value| {
                self.put(allocator, key, value) catch unreachable;
            } else {
                _ = self.remove(key);
            }
        }

        fn overwrite(self: *Self, key: Key, value: node.ExpressionId) bool {
            const previous = self.get(key) orelse return false;

            if (previous == value) return true;

            const raw = @backingInt(key);
            const hash = hashKey(raw);
            const slot = self.state.position(raw, hash, Table.fingerprint(hash));

            self.state.values.items[slot] = @backingInt(value);

            self.record(raw, value);

            return true;
        }
        pub fn get(self: *const Self, key: Key) ?node.ExpressionId {
            return self.lookup(@backingInt(key));
        }
        fn lookup(self: *const Self, index: u32) ?node.ExpressionId {
            if (index >= self.slots.items.len) return null;

            const slot = self.slots.items[index];

            return if (slot.gen == self.current_gen) slot.value else null;
        }
        pub fn read(self: *const Self, key: Key, reads: []u64, probe: Probe) ?node.ExpressionId {
            const value: node.ExpressionId = if (probe.checked)
                @fromBackingInt(probe.value orelse return null)
            else
                self.get(key) orelse return null;

            reads[@backingInt(key)] += 1;

            return value;
        }

        pub fn contains(self: *const Self, key: Key) bool {
            return self.get(key) != null;
        }

        pub fn remove(self: *Self, key: Key) bool {
            return self.removeRaw(@backingInt(key));
        }
        fn removeRaw(self: *Self, raw: u32) bool {
            if (self.lookup(raw) == null) return false;

            const hash = hashKey(raw);

            self.state.remove(self.state.position(raw, hash, Table.fingerprint(hash)));

            self.slots.items[raw].gen = 0;

            return true;
        }
        pub fn removeKeys(self: *Self, keys: []const u32) void {
            for (keys) |key| {
                if (self.state.count == 0) break;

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
        pub fn restore(self: *Self, allocator: std.mem.Allocator, keys: []const Key, values: []const ?u32) void {
            if (self.state.metadata.items.len == 0) return;

            for (keys, 0..) |key, index| {
                self.restoreEntry(allocator, key, if (values[index]) |id| @fromBackingInt(id) else null);
            }
        }
        fn reserveSlot(self: *Self, allocator: std.mem.Allocator, key: u32) std.mem.Allocator.Error!void {
            if (key < self.slots.items.len) return;

            const len = std.math.add(usize, key, 1) catch return error.OutOfMemory;

            try self.slots.appendNTimes(allocator, .{}, len - self.slots.items.len);
        }
        fn record(self: *Self, key: u32, value: node.ExpressionId) void {
            self.slots.items[key] = .{ .gen = self.current_gen, .value = value };
        }
        // Reserve before the generated batch so synchronization cannot fail after publication.
        pub fn reserveKeys(self: *Self, allocator: std.mem.Allocator, keys: []const u32) std.mem.Allocator.Error!void {
            if (keys.len != 0) try self.reserveSlot(allocator, std.mem.max(u32, keys));
        }
        pub fn applyColumns(self: *Self, columns: anytype, keys: []const u32, values: []const u32) void {
            self.state = Table.adopt(columns);

            for (keys, values) |key, value| self.record(key, @fromBackingInt(value));
        }
        pub fn view(self: *const Self, comptime Target: type) Target {
            return .{
                .count = self.state.count,
                .metadata = self.state.metadata.items,
                .keys = self.state.keys.items,
                .values = self.state.values.items,
            };
        }
    };
}

pub fn lowerOperands(comptime entry: type, lowering: *@import("lower.zig"), allocator: std.mem.Allocator, input: std.meta.Child(entry.Input)) @import("lower.zig").Error!entry.Output {
    const Progress = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(entry.Input), "operands")).optional.child);
    const publication = @import("construction/publication.zig");
    var request = input;
    var outcome = entry.executeIn(allocator, &request) catch |err| return publication.failure(err);

    while (outcome.operands) |step| {
        const cursor = step.cursor.?;
        var progress: Progress = .{ .cursor = cursor, .prepared = null, .value = null, .operand = null, .prior = null };

        if (step.prepared) |prepared| {
            const expression = try lowering.expr(@fromBackingInt(prepared.key));

            progress.prepared = prepared;
            progress.value = @backingInt(expression);
        } else {
            const operand = step.operand.?;
            const key: zx.ir.ExprId = @fromBackingInt(operand.key);
            const reference: node.ExpressionId = @fromBackingInt(operand.reference);
            progress.operand = operand;

            progress.prior = if (cursor.buffered) buffered: {
                const context = lowering.iteration_value.?;

                break :buffered try context.cache.observe(lowering.allocator, key, reference, null, &context.reads);
            } else try lowering.cache.observe(lowering.allocator, key, reference, lowering.cache_reads, null);
        }

        request.operands = &progress;
        outcome = entry.executeIn(allocator, &request) catch |err| return publication.failure(err);
    }

    return outcome;
}
