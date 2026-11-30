const std = @import("std");
const application = @import("application");
const State = @import("zxc_state");

test "a failing second edit preserves both Objects and Region roots" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    _ = try execute(&state, &small(0, 1, null));

    const first = state.value_0;
    const second = state.value_1;
    const left_first = first.untouched[0] == 31;
    const left = if (left_first) first.items else second.items;
    const right = if (left_first) second.items else first.items;
    const root = state.retained.?;
    const next = root.next;
    var input = small(0, 0, null);

    input.second_index = left.len;

    {
        var request = state.request();

        defer request.deinit();

        try std.testing.expectError(error.IndexOutOfBounds, request.execute(&input));
        try std.testing.expectEqual(null, request.retained);
        try std.testing.expectEqual(first, state.value_0);
        try std.testing.expectEqual(second, state.value_1);
        try std.testing.expectEqual(root, state.retained.?);
        try std.testing.expectEqual(next, root.next);
    }

    try std.testing.expectEqualSlices(u64, &.{ 11, 9 }, left);
    try std.testing.expectEqualSlices(u64, &.{ 2, 3 }, right);
    try std.testing.expectEqualSlices(u64, &.{31}, if (left_first) first.untouched else second.untouched);
    try std.testing.expectEqualSlices(u64, &.{41}, if (left_first) second.untouched else first.untouched);

    input.second_index = input.index;

    const recovered = try execute(&state, &input);

    try std.testing.expectEqualSlices(u64, &.{ 10, 9 }, recovered.after);
}

test "a host snapshot of a generated column survives append in a later execution" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    _ = try execute(&state, &small(0, 1, null));

    const first = state.value_0;
    const second = state.value_1;
    const left_first = first.untouched[0] == 31;
    const before = if (left_first) first.items else second.items;
    const untouched = if (left_first) first.untouched else second.untouched;
    const tail = before[1..];
    var input = small(0, 1, null);
    input.append = true;

    const report = try execute(&state, &input);
    const after = if (left_first) state.value_0.items else state.value_1.items;
    const shared = if (left_first) state.value_0.untouched else state.value_1.untouched;

    if (left_first) {
        try std.testing.expectEqual(second, state.value_1);
    } else {
        try std.testing.expectEqual(first, state.value_0);
    }

    try std.testing.expect(before.ptr != after.ptr);
    try std.testing.expectEqual(untouched.ptr, shared.ptr);
    try std.testing.expectEqual(before.ptr, report.before.ptr);
    try std.testing.expectEqual(after.ptr, report.after.ptr);
    try std.testing.expectEqualSlices(u64, &.{9}, tail);
    try std.testing.expectEqualSlices(u64, &.{ 11, 9, 6, 9 }, after);
}

test "a helper's interior Store slice survives a later publication in the same execution" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    var input = small(0, 1, null);
    input.capture_at = 3;

    const report = try execute(&state, &input);

    try std.testing.expectEqualSlices(u64, &.{6}, report.before);
    try std.testing.expectEqualSlices(u64, &.{ 11, 9 }, report.after);
    try std.testing.expect(report.before.ptr != report.after[1..].ptr);
}

test "a failing nested Store loop preserves both Objects and the same State can execute again" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    const first = state.value_0;
    const second = state.value_1;
    const root = state.retained;
    const left_first = first.items[0] == 11;
    const left = if (left_first) first.items else second.items;
    const right = if (left_first) second.items else first.items;

    try std.testing.expectEqualSlices(u64, &.{ 11, 12 }, left);
    try std.testing.expectEqualSlices(u64, &.{ 2, 3 }, right);

    {
        var request = state.request();

        defer request.deinit();

        const skipped = try request.execute(&small(3, 2, null));

        try std.testing.expectEqual(@as(u64, 3), skipped.cursor);
        try std.testing.expectEqual(left.ptr, skipped.after.ptr);
    }

    try std.testing.expectError(error.IndexOutOfBounds, execute(&state, &small(0, 2, null)));
    try std.testing.expectEqual(first, state.value_0);
    try std.testing.expectEqual(second, state.value_1);
    try std.testing.expectEqual(root, state.retained);
    try std.testing.expectError(error.IndexOutOfBounds, execute(&state, &small(0, 1, 3)));

    const partial = if (left_first) state.value_0.items else state.value_1.items;

    try std.testing.expectEqualSlices(u64, &.{ 11, 6 }, partial);
    try std.testing.expectEqual(right.ptr, (if (left_first) state.value_1.items else state.value_0.items).ptr);
    try std.testing.expectEqualSlices(u64, &.{ 11, 12 }, left);
    try std.testing.expectEqualSlices(u64, &.{ 2, 3 }, right);

    const report = try execute(&state, &small(0, 1, null));
    const published = if (left_first) state.value_0.items else state.value_1.items;
    const untouched = if (left_first) state.value_1.items else state.value_0.items;

    try std.testing.expectEqual(@as(u64, 3), report.cursor);
    try std.testing.expectEqualSlices(u64, &.{ 11, 9 }, published);
    try std.testing.expectEqual(published.ptr, report.after.ptr);
    try std.testing.expectEqual(right.ptr, untouched.ptr);
    try std.testing.expectEqual(partial.ptr, report.before.ptr);
    try std.testing.expectEqualSlices(u64, &.{ 11, 6 }, report.before);
    try std.testing.expectEqualSlices(u64, &.{ 2, 3 }, report.right);
}

test "Store loop leaves both Objects and Region roots unchanged when the first registration fails" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var arena = std.heap.ArenaAllocator.init(failing.allocator());

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    const left = state.value_0;
    const right = state.value_1;
    const root = state.retained;

    failing.fail_index = failing.alloc_index;

    {
        var request = state.request();

        request.arena = std.heap.ArenaAllocator.init(std.testing.allocator);

        defer request.deinit();

        try std.testing.expectError(error.OutOfMemory, request.execute(&small(0, 1, null)));
        try std.testing.expect(failing.has_induced_failure);
        try std.testing.expectEqual(null, request.retained);
    }

    try std.testing.expectEqual(root, state.retained);
    try std.testing.expectEqual(left, state.value_0);
    try std.testing.expectEqual(right, state.value_1);

    failing.fail_index = std.math.maxInt(usize);

    const recovered = try execute(&state, &small(0, 1, null));

    try std.testing.expectEqualSlices(u64, &.{ 11, 9 }, recovered.after);
}

test "a Store slice from a helper survives later loop steps and request teardown" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    var input = small(0, 1, null);

    input.probe = &.{ 1, 2, 3, 4 };
    input.publish_at = 2;
    input.keep_slice = true;

    const report = try execute(&state, &input);

    try std.testing.expectEqualSlices(u64, &.{ 6, 9, 12 }, report.after);
    try std.testing.expectEqualSlices(u64, &.{ 11, 12 }, report.before);
    try std.testing.expectEqualSlices(u64, &.{ 2, 3 }, report.right);

    var request = state.request();

    defer request.deinit();

    const skipped = try request.execute(&small(3, 1, null));

    try std.testing.expectEqual(report.after.ptr, skipped.after.ptr);
    try std.testing.expectEqualSlices(u64, &.{ 6, 9, 12 }, skipped.after);
}

test "scan misses do not accumulate probe buffers in the Request arena" {
    const probe = try std.testing.allocator.alloc(u64, 65_536);

    defer std.testing.allocator.free(probe);

    @memset(probe, 1);

    for ([_]bool{ true, false }) |publishes| {
        const short = try scan(probe, 63, 1, publishes);
        const long = try scan(probe, 0, 5, publishes);
        const allowance = std.mem.sliceAsBytes(probe).len / 2;

        try std.testing.expect(short.peak >= std.mem.sliceAsBytes(probe).len);
        try std.testing.expect(long.peak <= short.peak + allowance);
        try std.testing.expect(long.retained <= short.retained + allowance);
        if (!publishes) try std.testing.expectEqual(@as(usize, 0), long.retained);
    }
}

fn scan(probe: []const u64, cursor: u64, rounds: u64, publishes: bool) !struct { peak: usize, retained: usize } {
    var measured: Peak = .{};
    var arena = std.heap.ArenaAllocator.init(measured.allocator());

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    const baseline = measured.live;
    measured.peak = baseline;

    var request = state.request();

    const report = report: {
        defer request.deinit();

        const value = try request.execute(&.{
            .cursor = cursor,
            .limit = 64,
            .index = 1,
            .fail_at = null,
            .probe = probe,
            .publish_at = if (publishes) 64 else 65,
            .probe_rounds = rounds,
            .keep_slice = null,
            .append = null,
            .second_index = null,
            .capture_at = null,
            .captured = null,
        });

        try std.testing.expectEqual(@as(u64, 64), value.cursor);
        try std.testing.expectEqualSlices(u64, &.{ 11, if (publishes) 64 else 12 }, value.after);

        break :report value;
    };

    if (publishes) {
        try std.testing.expectEqualSlices(u64, &.{ 11, 64 }, report.after);
        try std.testing.expectEqualSlices(u64, &.{ 2, 3 }, report.right);
    }

    return .{ .peak = measured.peak - baseline, .retained = measured.live - baseline };
}

const Peak = struct {
    live: usize = 0,
    peak: usize = 0,
    fn allocator(self: *Peak) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = allocate, .resize = std.mem.Allocator.noResize, .remap = std.mem.Allocator.noRemap, .free = free } };
    }
    fn allocate(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Peak = @ptrCast(@alignCast(context));
        const result = std.testing.allocator.rawAlloc(len, alignment, ret_addr) orelse return null;

        self.live += len;
        self.peak = @max(self.peak, self.live);

        return result;
    }
    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *Peak = @ptrCast(@alignCast(context));

        self.live -= memory.len;

        std.testing.allocator.rawFree(memory, alignment, ret_addr);
    }
};

fn small(cursor: u64, index: u64, fail_at: ?u64) std.meta.Child(application.Input) {
    return .{
        .cursor = cursor,
        .limit = 3,
        .index = index,
        .fail_at = fail_at,
        .probe = null,
        .publish_at = null,
        .probe_rounds = null,
        .keep_slice = null,
        .append = null,
        .second_index = null,
        .capture_at = null,
        .captured = null,
    };
}

fn execute(state: *State, input: application.Input) !application.Output {
    var request = state.request();

    defer request.deinit();

    return request.execute(input);
}
