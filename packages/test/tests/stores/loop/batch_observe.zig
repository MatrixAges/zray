const std = @import("std");
const base = @import("sparse_application");
pub const Input = base.Input;
pub const Output = base.Output;
pub const zx_pending = base.zx_pending;

pub fn execute(arena: *std.heap.ArenaAllocator, input: Input, request: anytype) !Output {
    if (!input.repeat) return base.execute(arena, input, request);

    _ = try base.execute(arena, input, request);

    const first = request.store_0.*.first.ptr;
    const second = request.store_0.*.second.ptr;
    const rows = request.store_0.*.rows.ptr;
    const claim = @TypeOf(request.*).zx.storeClaim(request) orelse return error.MissingExecutionClaim;

    try std.testing.expectEqual(@as(usize, 3), claim.count());

    const result = try base.execute(arena, input, request);

    try std.testing.expectEqual(first, request.store_0.*.first.ptr);
    try std.testing.expectEqual(second, request.store_0.*.second.ptr);
    try std.testing.expectEqual(rows, request.store_0.*.rows.ptr);

    return result;
}
