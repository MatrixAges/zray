const std = @import("std");
const columns = @import("zx").columns;
pub const Map = if (@import("parser_options").generated_parser) Fixed else @import("source_index/seed.zig");

pub const Owned = struct {
    const generated = @import("parser_options").generated_parser;
    const claim = if (generated) @import("generated_library_index_claim").executeState else void;
    const Parameter = if (generated) @typeInfo(@TypeOf(claim)).@"fn".param_types[1].? else void;
    const Input = if (generated and @typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
    const State = if (generated) @FieldType(Input, "index") else std.StringHashMapUnmanaged(u32);

    state: State = if (generated) emptyGenerated(State) else .empty,
    pub fn register(self: *Owned, allocator: std.mem.Allocator, key: []const u8, row: usize) std.mem.Allocator.Error!?u32 {
        const id = std.math.cast(u32, row) orelse return error.OutOfMemory;

        if (comptime !generated) {
            const entry = try self.state.getOrPut(allocator, key);

            if (entry.found_existing) return entry.value_ptr.*;

            entry.value_ptr.* = id;

            return null;
        }

        const input: Input = .{
            .index = self.state,
            .key = if (@typeInfo(@FieldType(Input, "key")) == .pointer) key else .{ .items = key, .storage = .plain },
            .value = id,
        };

        const result = claim(allocator, if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        self.state = result.index;

        return result.previous;
    }
};

pub fn emptyGenerated(comptime State: type) State {
    const indirect = @typeInfo(State) == .pointer;
    const Index = if (indirect) std.meta.Child(State) else State;

    const Empty = struct {
        const Origin = if (@hasField(Index, "zx_origin"))
            std.meta.Child(@typeInfo(@FieldType(Index, "zx_origin")).optional.child)
        else
            struct {
                keys: []const []const u8,
                values: []const u32,
                buckets: []const ?u32,
            };

        const source: Origin = .{
            .keys = &.{},
            .values = &.{},
            .buckets = &.{},
        };

        const index: Index = columns.borrow(Index, &source);
    };

    return if (indirect) &Empty.index else Empty.index;
}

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
    const execute = @import("generated_byte_index_slot").executeValue;
    const Parameter = @typeInfo(@TypeOf(execute)).@"fn".param_types[1].?;
    const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
    const Slot = @typeInfo(@TypeOf(execute(undefined, undefined))).error_union.payload;
    const capacity_ratio = 2;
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

        const desired = std.math.mul(usize, count, capacity_ratio) catch return error.OutOfMemory;
        const capacity = std.math.ceilPowerOfTwo(usize, desired) catch return error.OutOfMemory;
        const buckets = try allocator.alloc(u64, capacity);

        @memset(buckets, 0);

        return buckets;
    }
    pub fn borrowKeys(allocator: std.mem.Allocator, keys: [][]const u8) std.mem.Allocator.Error!Self {
        return .{ .keys = keys, .buckets = try bucketsFor(allocator, keys.len), .owns_keys = false };
    }
    pub fn deinit(self: Self, allocator: std.mem.Allocator) void {
        allocator.free(self.buckets);

        if (self.owns_keys) allocator.free(self.keys);
    }
    pub fn claim(self: *Self, row: usize, key: []const u8) bool {
        const rule = @import("generated_source_index_truncate");

        const input: std.meta.Child(rule.Input) = .{
            .keys = self.keys,
            .buckets = &.{ .values = self.buckets },
            .capacity = self.buckets.len,
            .row = row,
            .key = key,
        };

        var buffer: [256]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const update = columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;

        if (!update.vacant) return false;

        self.keys[row] = key;

        self.buckets[@intCast(update.slot)] = update.entry;

        return true;
    }
    /// Registers the borrowed paths in an empty index and identifies the first duplicate.
    pub fn registerPaths(self: *Self, allocator: std.mem.Allocator, paths: *const @import("zx").memory.TextColumn) std.mem.Allocator.Error!?usize {
        const generated = @import("generated_byte_index_unique");
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const input: std.meta.Child(generated.Input) = .{
            .count = self.keys.len,
            .capacity = self.buckets.len,
            .source = @ptrCast(paths),
        };

        const indexed = @import("zx").columns.invoke(generated.executeValue, arena.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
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

        const found = self.locate(key);

        return if (found.entry == 0) null else @intCast(found.entry - 1);
    }
    fn locate(self: *const Self, key: []const u8) Slot {
        var scratch = std.heap.FixedBufferAllocator.init(&.{});

        const input: Input = .{
            .keys = self.keys,
            .buckets = .{ .values = self.buckets },
            .capacity = self.buckets.len,
            .key = key,
            .rows = null,
        };

        return execute(scratch.allocator(), if (@typeInfo(Parameter) == .pointer) &input else input) catch unreachable;
    }
};
