const std = @import("std");
const ir = @import("zx").ir;
const Self = @This();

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

pub fn path(self: *const Self, allocator: std.mem.Allocator, type_id: ir.TypeId, slot: u32) @import("root.zig").Error![]const u32 {
    const slot_path = @import("generated_genz_exports").uniqueness_slot_path;

    return query(slot_path, allocator, self, type_id, slot) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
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
    const facade = @import("zx").facade;
    const Param = @typeInfo(@TypeOf(function)).@"fn".param_types[1].?;
    const Input = facade.DerefOne(Param);
    const Layout = facade.DerefField(Input, "layout");
    const layout = Layout{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) };
    const req: Input = .{ .layout = facade.ref(@FieldType(Input, "layout"), &layout), .kinds = slots.types.kinds, .type_id = @backingInt(type_id), .slot = slot };

    return function(allocator, facade.ref(Param, &req));
}
