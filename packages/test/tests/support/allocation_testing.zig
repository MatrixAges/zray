const std = @import("std");

pub fn checkAllAllocationFailures(backing_allocator: std.mem.Allocator, comptime test_fn: anytype, extra_args: anytype) !void {
    const DeterministicBacking = struct {
        child: std.mem.Allocator,
        const min_align: std.mem.Alignment = .@"64";

        fn effectiveAlignment(alignment: std.mem.Alignment) std.mem.Alignment {
            return if (@backingInt(alignment) < @backingInt(min_align)) min_align else alignment;
        }
        fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            return self.child.rawAlloc(len, effectiveAlignment(alignment), ret_addr);
        }
        fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            self.child.rawFree(memory, effectiveAlignment(alignment), ret_addr);
        }
    };

    var deterministic: DeterministicBacking = .{ .child = backing_allocator };

    const allocator: std.mem.Allocator = .{
        .ptr = &deterministic,
        .vtable = &.{
            .alloc = DeterministicBacking.alloc,
            .resize = std.mem.Allocator.noResize,
            .remap = std.mem.Allocator.noRemap,
            .free = DeterministicBacking.free,
        },
    };

    const Errors = @typeInfo(@typeInfo(@TypeOf(test_fn)).@"fn".return_type.?).error_union.error_set;

    const Checked = struct {
        fn run(memory: std.mem.Allocator, args: @TypeOf(extra_args)) (Errors || std.mem.Allocator.Error)!void {
            try @call(.auto, test_fn, .{memory} ++ args);
        }
    };

    try std.testing.checkAllAllocationFailures(allocator, Checked.run, .{extra_args});
}
