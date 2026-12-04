const std = @import("std");
const ir = @import("zx").ir;
const Self = @This();
/// Numbers the list positions of every type depth first, so a sub-value at a path covers a contiguous slot range.
pub const Range = struct { lo: u32, hi: u32 };

types: ir.TypeTable,
counts: []const u32,
offsets: []const []const u32,
members: []const []const ir.TypeId,
unwrapped: []const ir.TypeId,
pub fn count(self: *const Self, type_id: ir.TypeId) u32 {
    return self.counts[@backingInt(type_id)];
}

pub fn listType(self: *const Self, type_id: ir.TypeId, slot: u32) ir.TypeId {
    var storage: [1024]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&storage);
    const list_type = @import("generated_genz_exports").uniqueness_list_type;
    const value = query(list_type, memory.allocator(), self, type_id, slot) catch |err| std.debug.panic("allocation-free slot query failed: {s}", .{@errorName(err)});

    return @fromBackingInt(value);
}

pub fn path(self: *const Self, allocator: std.mem.Allocator, type_id: ir.TypeId, slot: u32) std.mem.Allocator.Error![]const u32 {
    const slot_path = @import("generated_genz_exports").uniqueness_slot_path;

    return query(slot_path, allocator, self, type_id, slot) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}

pub fn bindGenerated(types: ir.TypeTable, output: anytype) Self {
    comptime std.debug.assert(@typeInfo(ir.TypeId).@"enum".tag_type == u32);

    return .{
        .types = types,
        .counts = output.counts,
        .offsets = output.offsets,
        .members = @ptrCast(output.members),
        .unwrapped = @ptrCast(output.unwrapped),
    };
}

fn query(comptime function: anytype, allocator: std.mem.Allocator, slots: *const Self, type_id: ir.TypeId, slot: u32) @typeInfo(@TypeOf(function)).@"fn".return_type.? {
    const Input = std.meta.Child(@typeInfo(@TypeOf(function)).@"fn".param_types[1].?);
    const Layout = std.meta.Child(@FieldType(Input, "layout"));
    const layout = Layout{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) };

    return function(allocator, &.{ .layout = &layout, .kinds = slots.types.kinds, .type_id = @backingInt(type_id), .slot = slot });
}
