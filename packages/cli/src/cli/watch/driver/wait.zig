const std = @import("std");
const interrupt = @import("../interrupt.zig");
const storage = @import("storage.zig");
const State = storage.State;
const Error = storage.Error;

pub fn interrupted(_: *const anyopaque) bool {
    return interrupt.requested();
}

pub fn delay(io: std.Io, milliseconds: u64) std.Io.Cancelable!void {
    try std.Io.sleep(io, .fromMilliseconds(@intCast(milliseconds)), .awake);
}

pub fn scanInputs(allocator: std.mem.Allocator, handle: *const anyopaque, slot: storage.SnapshotSlot) (Error || std.mem.Allocator.Error)!*const storage.ScanResult {
    const self = State.get(handle);
    const baseline = &self.snapshotSlot(slot).*.?;
    const result = try allocator.create(storage.ScanResult);

    const unchanged = scan(self, baseline) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return self.fail(err);

        result.* = .{ .changed = false, .error_name = @errorName(err) };

        return result;
    };

    result.* = .{ .changed = !unchanged, .error_name = null };

    return result;
}

fn scan(self: *State, snapshot: *@import("watch_inputs").Snapshot) !bool {
    var scratch = std.heap.ArenaAllocator.init(self.allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();

    const result = try @import("cli_source").poll_snapshot.executeIn(temporary, &.{
        .rows = snapshot.entries,
        .consistent = snapshot.consistent,
    }, self.io);

    snapshot.applyUpdates(result.updates);

    if (result.failure) |failure| return @import("watch_inputs").observation.read.failure(failure);

    return result.same;
}
