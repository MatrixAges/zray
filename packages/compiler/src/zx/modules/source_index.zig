const std = @import("std");
const columns = @import("zx").columns;
pub const Map = if (@import("parser_options").generated_parser) @import("source_index/fixed.zig") else @import("source_index/seed.zig");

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
