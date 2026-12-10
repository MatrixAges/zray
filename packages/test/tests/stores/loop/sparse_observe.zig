const std = @import("std");
const base = @import("sparse_application");
pub const Input = base.Input;
pub const zx_pending = base.zx_pending;

pub const Output = struct {
    before: usize,
    first: usize,
    after_write: usize,
    after_append: usize,
    full: usize,
    after_growth: usize,
    after_snapshot: usize,
    snapshot_value: u64,
    untouched_before: usize,
    untouched_after: usize,
    old_first: u64,
    old_second: u64,
    previous_length: u64,
    full_length: usize,
};

pub fn execute(arena: *std.heap.ArenaAllocator, _: Input, request: anytype) !Output {
    const claim = @TypeOf(request.*).zx.storeClaim(request) orelse return error.MissingExecutionClaim;

    try std.testing.expectEqual(@as(usize, 0), claim.count());

    const before = @intFromPtr(request.store_0.*.items.ptr);
    const untouched = @intFromPtr(request.store_0.*.untouched.ptr);
    const old_first = (try base.execute(arena, 0, request)).value;
    const first = @intFromPtr(request.store_0.*.items.ptr);
    const old_second = (try base.execute(arena, 0, request)).value;
    const after_write = @intFromPtr(request.store_0.*.items.ptr);
    const capacity = claim.get(.{ @intFromPtr(request.store_0), first }) orelse return error.MissingColumnClaim;

    try std.testing.expect(capacity > request.store_0.*.items.len);

    const previous_length = (try base.execute(arena, 1, request)).value;
    const after_append = @intFromPtr(request.store_0.*.items.ptr);

    while (request.store_0.*.items.len < capacity) {
        _ = try base.execute(arena, 1, request);
    }

    const full = @intFromPtr(request.store_0.*.items.ptr);
    const full_length = request.store_0.*.items.len;
    _ = try base.execute(arena, 1, request);

    const after_growth = @intFromPtr(request.store_0.*.items.ptr);
    const snapshot = (try base.execute(arena, 2, request)).snapshot.?;

    _ = try base.execute(arena, 0, request);

    return .{
        .before = before,
        .first = first,
        .after_write = after_write,
        .after_append = after_append,
        .full = full,
        .after_growth = after_growth,
        .after_snapshot = @intFromPtr(request.store_0.*.items.ptr),
        .snapshot_value = snapshot[0],
        .untouched_before = untouched,
        .untouched_after = @intFromPtr(request.store_0.*.untouched.ptr),
        .old_first = old_first,
        .old_second = old_second,
        .previous_length = previous_length,
        .full_length = full_length,
    };
}
