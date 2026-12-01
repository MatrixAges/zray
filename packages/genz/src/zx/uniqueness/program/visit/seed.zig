const std = @import("std");
const Context = @import("../../root.zig").Context;
const Function = @import("../../function.zig");
const Plan = Function.Plan;
const Feedback = @import("../../work.zig").Round.Feedback;
const Error = std.mem.Allocator.Error;
const Growth = @import("../../row_output.zig").Growth;

pub fn settle(ctx: *Context, round: *std.heap.ArenaAllocator, index: usize) Error!Feedback {
    const scratch = round.allocator();
    const memo = ctx.memo;

    if (try memo.getSettled(ctx.summaries, ctx.bodies.state(ctx.summaries, index))) |cached| {
        const changed = try Function.replay(scratch, ctx.summaries, cached.passed);

        return .{ .body = index, .changed = changed, .levels = cached.output };
    }

    var function = try ctx.bodies.analyze(scratch, ctx.temporary, ctx.slots, ctx.summaries, index);
    const count = if (index < ctx.summaries.output.len) ctx.summaries.output[index].len else 0;
    const result = try function.settle(memo.arena.allocator(), count);
    _ = try memo.putOwnedSettled(memo.key, result.passed, result.output);

    return .{ .body = index, .changed = result.changed, .levels = result.output };
}

pub fn demand(ctx: *Context, round: *std.heap.ArenaAllocator, index: usize) Error!Feedback {
    const scratch = round.allocator();
    const memo = ctx.memo;
    const growth = &ctx.bodies.units[index].growth;

    if (try memo.getDemanded(ctx.summaries, ctx.bodies.state(ctx.summaries, index))) |cached| {
        const changed = try Function.replayMarksSeed(scratch, ctx.summaries, cached.marks);

        try Growth.restore(growth, .{ .normalized = cached.normalized, .renewed = cached.renewed });

        return .{ .body = index, .changed = changed, .grew = cached.grew };
    }

    var function = try ctx.bodies.analyze(scratch, ctx.temporary, ctx.slots, ctx.summaries, index);
    const result = try function.demand(memo.arena.allocator());

    _ = try memo.putOwnedDemanded(memo.key, result.marks, growth, function.grew);

    return .{ .body = index, .changed = result.changed, .grew = function.grew };
}

pub fn plan(ctx: *Context, round: *std.heap.ArenaAllocator, index: usize) Error!Plan {
    const memo = ctx.memo;

    if (memo.persistent) {
        if (try memo.getPlanned(ctx.summaries, ctx.bodies.state(ctx.summaries, index))) |cached| return cached.plan().copy(ctx.allocator);
    }

    _ = round.reset(.retain_capacity);
    const owner = if (memo.persistent) memo.arena.allocator() else ctx.allocator;
    var function = try ctx.bodies.analyze(round.allocator(), ctx.temporary, ctx.slots, ctx.summaries, index);
    const built = try function.plan(owner);

    if (memo.persistent) {
        _ = try memo.putOwnedPlan(memo.key, built);

        return built.copy(ctx.allocator);
    }

    return built;
}
