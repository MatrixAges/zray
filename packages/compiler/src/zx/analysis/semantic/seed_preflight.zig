const std = @import("std");
const ir = @import("zx").ir;
const Origins = @import("nominal_data");
const Error = std.mem.Allocator.Error || error{InvalidModule};

const Result = struct {
    origins: []const u64,
    mapping: []ir.TypeId,
    arena: std.heap.ArenaAllocator,
    pub fn deinitScratch(self: *Result) void {
        self.arena.deinit();
    }
};

pub fn prepare(allocator: std.mem.Allocator, temporary: std.mem.Allocator, values: ir.TypeTable, nominal_types: Origins.Table, target: ir.TypeTable, first: usize, complete: bool) Error!Result {
    if (!nominal_types.hasValidShape()) return error.InvalidModule;

    var arena = std.heap.ArenaAllocator.init(temporary);

    errdefer arena.deinit();

    const origins = try arena.allocator().alloc(u64, values.count());

    @memset(origins, 0);

    for (0..nominal_types.count()) |origin_index| {
        const item = nominal_types.at(origin_index);
        const index = @backingInt(item.type_id);

        if (index >= values.count() or origins[index] != 0) return error.InvalidModule;

        const name = values.at(index).nominalName() orelse return error.InvalidModule;

        if (!std.mem.eql(u8, name, item.name)) return error.InvalidModule;
        if (values.at(index) == .native_reference and item.origin != .native) return error.InvalidModule;

        origins[index] = origin_index + 1;
    }

    if (first > values.count() or first > target.count()) return error.InvalidModule;
    if (complete and first != 0 and first != target.count()) return error.InvalidModule;

    const mapping = try allocator.alloc(ir.TypeId, values.count());

    errdefer allocator.free(mapping);

    if (complete or @import("../../ir/validate.zig").internal) for (0..first) |index| {
        if (!sameType(values.at(index), target.at(index))) return error.InvalidModule;
        if (values.at(index) == .native_reference and values.first[index] != target.first[index]) return error.InvalidModule;
    };

    for (mapping[0..first], 0..) |*id, index| id.* = @fromBackingInt(@intCast(index));

    return .{ .origins = origins, .mapping = mapping, .arena = arena };
}

fn sameType(left: ir.Type, right: ir.Type) bool {
    if (std.meta.activeTag(left) != std.meta.activeTag(right)) return false;

    return switch (left) {
        .scalar => |value| value == right.scalar,
        .native_reference => |name| std.mem.eql(u8, name, right.native_reference),
        .task => |task| task.result == right.task.result and task.errors == right.task.errors,
        .error_set => |members| sameNames(members, right.error_set),
        .optional => |child| child == right.optional,
        .list => |child| child == right.list,
        .tuple => |children| blk: {
            if (children.len != right.tuple.len) break :blk false;
            for (0..children.len) |position| if (children.at(position) != right.tuple.at(position)) break :blk false;

            break :blk true;
        },
        .object => |fields| sameFields(fields, right.object),
        .enumeration => |value| std.mem.eql(u8, value.name, right.enumeration.name) and sameNames(value.members, right.enumeration.members),
        .tagged_union => |value| std.mem.eql(u8, value.name, right.tagged_union.name) and sameFields(value.variants, right.tagged_union.variants),
    };
}

pub fn sameNames(left: []const []const u8, right: []const []const u8) bool {
    if (left.len != right.len) return false;
    for (left, right) |a, b| if (!std.mem.eql(u8, a, b)) return false;

    return true;
}

pub fn sameFields(left: anytype, right: anytype) bool {
    if (left.len != right.len) return false;

    for (0..left.len) |position| {
        const a = left.at(position);
        const b = right.at(position);

        if (a.type_id != b.type_id or !std.mem.eql(u8, a.name, b.name)) return false;
    }

    return true;
}
