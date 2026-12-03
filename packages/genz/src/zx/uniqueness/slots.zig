const std = @import("std");
const zx = @import("zx");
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

/// Slot range and type of the member `step` of a value; optionals are transparent.
pub fn member(self: *const Self, type_id: ir.TypeId, step: u32) struct { offset: u32, type_id: ir.TypeId } {
    const owner = self.unwrap(type_id);

    return .{ .offset = self.offsets[@backingInt(owner)][step], .type_id = self.members[@backingInt(owner)][step] };
}

/// The member of an object or tuple whose slot range holds `slot`: the last one starting at or before it.
fn locate(self: *const Self, owner: ir.TypeId, slot: u32) u32 {
    const starts = self.offsets[@backingInt(owner)];
    var low: usize = 0;
    var high: usize = starts.len;

    while (high - low > 1) {
        const middle = low + (high - low) / 2;

        if (starts[middle] <= slot) low = middle else high = middle;
    }

    return @intCast(low);
}

pub fn unwrap(self: *const Self, type_id: ir.TypeId) ir.TypeId {
    return self.unwrapped[@backingInt(type_id)];
}

/// The list type stored at slot `slot` of a value of `type_id`.
pub fn listType(self: *const Self, type_id: ir.TypeId, slot: u32) ir.TypeId {
    return generatedListType(self, type_id, slot);
}

/// Member indices leading from a value of `type_id` to slot `slot`.
pub fn path(self: *const Self, allocator: std.mem.Allocator, type_id: ir.TypeId, slot: u32) std.mem.Allocator.Error![]const u32 {
    var steps: std.ArrayList(u32) = .empty;
    var current = self.unwrap(type_id);
    var remaining = slot;

    while (self.types.get(current) != .list) {
        const step = self.locate(current, remaining);
        const selected = self.member(current, step);

        try steps.append(allocator, step);

        remaining -= selected.offset;
        current = self.unwrap(selected.type_id);
    }

    return steps.toOwnedSlice(allocator);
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

fn generatedListType(slots: *const Self, type_id: ir.TypeId, slot: u32) ir.TypeId {
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessListType", "uniqueness_list_type");
    const Input = std.meta.Child(generated.Input);
    const Layout = std.meta.Child(@FieldType(Input, "layout"));
    const layout = Layout{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) };
    var storage: [1024]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&storage);
    const value = generated.executeIn(memory.allocator(), &.{ .layout = &layout, .kinds = slots.types.kinds, .type_id = @backingInt(type_id), .slot = slot }) catch |err| std.debug.panic("allocation-free slot query failed: {s}", .{@errorName(err)});

    return @fromBackingInt(value);
}
