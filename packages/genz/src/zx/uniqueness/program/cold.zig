const std = @import("std");
const Memo = @import("../memo.zig");
const Summaries = @import("../summaries.zig");
const Revisions = @import("../work.zig").Round.Revisions;
const Cold = @This();

memo: Memo,
settled: *Revisions,
demanded: *Revisions,
demand_guarantees: []u8,
pub fn init(memory: std.mem.Allocator, backing: std.mem.Allocator, count: usize, guarantees: []const u8) std.mem.Allocator.Error!Cold {
    return .{
        .memo = Memo.init(backing, false),
        .settled = try Revisions.init(memory, count),
        .demanded = try Revisions.init(memory, count),
        .demand_guarantees = try memory.dupe(u8, guarantees),
    };
}

pub fn reset(self: *Cold, summaries: *const Summaries, next: []const u8, callees: []const []const u32) void {
    const state = self.settled;
    const epoch = summaries.reviseGuarantees(.settled, state, next) orelse return;

    // A reset can undo a visit's effects even when every guarantee it read is unchanged.
    for (state.visited, callees, 0..) |*visited, called, body| {
        if (visited.* == 0) continue;

        if (state.outputs[body] == epoch) {
            visited.* = 0;

            continue;
        }

        for (called) |callee| {
            if (state.inputs[callee] == epoch) {
                visited.* = 0;

                break;
            }
        }
    }
}

pub fn beginDemand(self: *Cold, summaries: *const Summaries) *Revisions {
    // Demand only observes the final guarantees of each settlement.
    if (summaries.reviseGuarantees(.demanded, self.demanded, self.demand_guarantees) != null)
        @memcpy(self.demand_guarantees, summaries.storage.?.guarantees);

    return self.demanded;
}
