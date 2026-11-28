const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn pendingType(comptime Pending: type) bool {
    return @hasField(std.meta.Child(Pending), "reserve_functions");
}

pub fn commit(storage: *ir.FunctionStorage, allocator: std.mem.Allocator, pending: anytype) std.mem.Allocator.Error!void {
    if (pending.reserve_functions) |count| {
        try storage.reserve(allocator, @intCast(count));
    }

    if (pending.function_body) |body| storage.publishBody(body);
}

pub fn publishLengths(target: *ir.FunctionStorage, count: u64) void {
    if (count == 0) return;

    var scratch = std.heap.FixedBufferAllocator.init(&.{});
    const generated = @import("generated_column_lengths_publish");
    const published = generated.executeIn(scratch.allocator(), &.{ .first = target.count(), .count = count }) catch unreachable;

    inline for (@typeInfo(ir.FunctionStorage).@"struct".field_names) |field| {
        const column = &@field(target, field);

        column.items = column.allocatedSlice()[0..@intCast(published)];
    }
}

pub fn borrowColumns(comptime Layout: type, source: anytype) Layout {
    var result: Layout = undefined;

    inline for (@typeInfo(Layout).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "zx_origin")) {
            @field(result, name) = null;
        } else {
            const Field = @FieldType(Layout, name);

            @field(result, name) = .{
                .items = zx.columns.slice(@FieldType(Field, "items"), @field(source, name)),
                .storage = .plain,
            };
        }
    }

    return result;
}

pub fn viewColumns(comptime Layout: type, source: anytype) Layout {
    var result: Layout = undefined;

    inline for (@typeInfo(Layout).@"struct".field_names) |name| {
        const column = @field(source, name);
        const entries = if (@typeInfo(@TypeOf(column)) == .pointer) column else column.items;

        @field(result, name) = zx.columns.slice(@FieldType(Layout, name), entries);
    }

    return result;
}
