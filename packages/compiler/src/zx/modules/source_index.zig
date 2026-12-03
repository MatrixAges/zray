const std = @import("std");
const zx = @import("zx");
pub const Map = Fixed;

/// The map and canonical keys belong to the surrounding analysis arena.
pub fn buildIn(allocator: std.mem.Allocator, sources: anytype, root: []const u8) std.mem.Allocator.Error!*const Map {
    const result = try allocator.create(Map);

    result.* = try Map.init(allocator, sources.len);

    for (sources, 0..) |source, index| {
        const path = try std.fs.path.resolve(allocator, &.{ root, source.path });

        if (!result.claim(index, path)) allocator.free(path);
    }

    return result;
}

pub const Known = struct {
    paths: *const Map,
    matched_row: ?*?usize = null,
    pub fn has(self: Known, path: []const u8) std.mem.Allocator.Error!bool {
        const row = self.paths.get(path);

        if (self.matched_row) |matched| matched.* = row;

        return row != null;
    }
};

pub const Fixed = struct {
    const Self = @This();
    pub const empty: Self = .{ .keys = &.{}, .buckets = &.{} };
    keys: [][]const u8,
    buckets: []u64,
    owns_keys: bool = true,
    pub fn init(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Self {
        if (count == 0) return empty;

        const keys = try allocator.alloc([]const u8, count);

        errdefer allocator.free(keys);

        return .{ .keys = keys, .buckets = try bucketsFor(allocator, count) };
    }
    pub fn bucketsFor(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error![]u64 {
        if (count == 0) return &.{};

        const capacity = try fixedCapacity(count);
        const buckets = try allocator.alloc(u64, capacity);

        @memset(buckets, 0);

        return buckets;
    }
    fn fixedCapacity(count: usize) std.mem.Allocator.Error!usize {
        const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "SourceIndexFixedCapacity", "source_index_fixed_capacity", .{ .wrap_out = true });
        const input: std.meta.Child(rule.Input) = .{ .rows = count, .maximum = std.math.maxInt(usize) };
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const capacity = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;

        return @intCast(capacity orelse return error.OutOfMemory);
    }
    pub fn borrowKeys(allocator: std.mem.Allocator, keys: [][]const u8) std.mem.Allocator.Error!Self {
        return .{ .keys = keys, .buckets = try bucketsFor(allocator, keys.len), .owns_keys = false };
    }
    pub fn deinit(self: Self, allocator: std.mem.Allocator) void {
        allocator.free(self.buckets);

        if (self.owns_keys) allocator.free(self.keys);
    }
    pub fn claim(self: *Self, row: usize, key: []const u8) bool {
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SourceIndexTruncate", "source_index_truncate");

        const input: std.meta.Child(rule.Input) = .{
            .keys = self.keys,
            .buckets = &.{ .values = self.buckets },
            .capacity = self.buckets.len,
            .row = row,
            .key = key,
        };

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const update = rule.executeIn(scratch.allocator(), &input) catch unreachable;

        if (!update.vacant) return false;

        self.keys[row] = key;

        self.buckets[@intCast(update.slot)] = update.entry;

        return true;
    }
    /// Registers the borrowed paths in an empty index and identifies the first duplicate.
    pub fn registerPaths(self: *Self, allocator: std.mem.Allocator, paths: *const @import("zx").memory.TextColumn) std.mem.Allocator.Error!?usize {
        const unique = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ByteIndexUnique", "byte_index_unique");
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const input: std.meta.Child(unique.Input) = .{
            .count = self.keys.len,
            .capacity = self.buckets.len,
            .source = @ptrCast(paths),
        };

        const indexed = unique.executeIn(arena.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (indexed.duplicate) |row| return @intCast(row);

        @memcpy(self.keys, indexed.keys);
        @memcpy(self.buckets, indexed.buckets);

        return null;
    }
    pub fn get(self: *const Self, key: []const u8) ?usize {
        if (self.buckets.len == 0) return null;

        const found = locate(self.keys, self.buckets, key);

        return if (found.entry == 0) null else @intCast(found.entry - 1);
    }
};

pub fn Growing(comptime Value: type) type {
    return struct {
        const Self = @This();
        pub const empty: Self = .{};
        keys: std.ArrayList([]const u8) = .empty,
        values: std.ArrayList(Value) = .empty,
        buckets: []u64 = &.{},
        pub const Slot = struct { position: usize, existing: ?Value = null };
        pub const Position = struct { slot: usize, row: ?usize = null };

        pub fn get(self: *const Self, path: []const u8) ?Value {
            return self.probe(path).existing;
        }
        pub fn probe(self: *const Self, path: []const u8) Slot {
            const found = self.position(path);

            return .{ .position = found.slot, .existing = if (found.row) |row| self.values.items[row] else null };
        }
        pub fn getPtr(self: *const Self, path: []const u8) ?*Value {
            const row = self.position(path).row orelse return null;

            return &self.values.items[row];
        }
        pub fn position(self: *const Self, path: []const u8) Position {
            if (self.buckets.len == 0) return .{ .slot = 0 };

            const located = locate(self.keys.items, self.buckets, path);

            return .{
                .slot = located.slot,
                .row = if (located.entry != 0) @intCast(located.entry - 1) else null,
            };
        }
        pub fn prepare(self: *Self, allocator: std.mem.Allocator, key: []const u8, slot: usize) std.mem.Allocator.Error!usize {
            try self.keys.ensureUnusedCapacity(allocator, 1);
            try self.values.ensureUnusedCapacity(allocator, 1);

            const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "SourceIndexPrepare", "source_index_prepare", .{ .wrap_out = true });

            const input: std.meta.Child(rule.Input) = .{
                .keys = self.keys.items,
                .key = key,
                .capacity = self.buckets.len,
                .maximum = std.math.maxInt(usize),
                .slot = slot,
            };

            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            var buffer: [512]u8 = undefined;
            var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

            const prepared = (rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow => return error.OutOfMemory,
                else => unreachable,
            }) orelse return error.OutOfMemory;

            if (prepared.buckets) |next| {
                const owned = try allocator.dupe(u64, next);

                allocator.free(self.buckets);

                self.buckets = owned;
            }

            return @intCast(prepared.slot);
        }
        pub fn append(self: *Self, slot: usize, key: []const u8, entry: Value) void {
            std.debug.assert(self.buckets[slot] == 0);

            const entry_index = index: {
                const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SourceIndexPublish", "source_index_publish");
                var buffer: [2048]u8 = undefined;
                var scratch = std.heap.FixedBufferAllocator.init(&buffer);

                break :index rule.executeIn(scratch.allocator(), &.{ .length = self.keys.items.len }) catch unreachable;
            };

            self.keys.appendAssumeCapacity(key);
            self.values.appendAssumeCapacity(entry);

            self.buckets[slot] = entry_index;
        }

        /// Rebuilds the index after its owner compacts the retained rows in place.
        pub fn truncate(self: *Self, count: usize) void {
            self.keys.shrinkRetainingCapacity(count);
            self.values.shrinkRetainingCapacity(count);
            @memset(self.buckets, 0);

            const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SourceIndexTruncate", "source_index_truncate");
            const view: []const u64 = self.buckets;
            var buffer: [1024]u8 = undefined;

            for (0..count) |row| {
                var scratch = std.heap.FixedBufferAllocator.init(&buffer);

                const input: std.meta.Child(rule.Input) = .{
                    .keys = self.keys.items,
                    .buckets = @ptrCast(&view),
                    .capacity = view.len,
                    .row = row,
                    .key = null,
                };

                const update = rule.executeIn(scratch.allocator(), &input) catch unreachable;

                self.buckets[@intCast(update.slot)] = update.entry;
            }
        }
        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.keys.deinit(allocator);
            self.values.deinit(allocator);
            allocator.free(self.buckets);
        }
    };
}

const Located = struct { slot: usize, entry: u64 };

fn locate(keys: []const []const u8, buckets: []const u64, path: []const u8) Located {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ByteIndexSlot", "byte_index_slot");

    const input: std.meta.Child(rule.Input) = .{
        .keys = keys,
        .rows = null,
        .buckets = &.{ .values = buckets },
        .capacity = buckets.len,
        .key = path,
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const found = rule.executeIn(scratch.allocator(), &input) catch unreachable;

    return .{ .slot = @intCast(found.slot), .entry = found.entry };
}
