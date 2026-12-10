const std = @import("std");
const zx = @import("zx");
const Error = std.mem.Allocator.Error;
const ir = @import("zx").ir;
const Function = @import("function.zig");
const Trace = @import("trace.zig");
pub const Memo = @import("memo.zig");
const Bodies = @import("program/bodies.zig");
pub const Basis = @import("basis.zig");
pub const Slots = @import("slots.zig");
pub const Summaries = @import("summaries.zig");
pub const Flags = Function.Flags;
/// How every list update of the program lowers. Appends extend a headered buffer in place when the appended value
/// sits at the buffer's frontier, checked at run time, so they need no uniqueness; element writes and pops rely on
/// static uniqueness. Facts start optimistic and only ever weaken, so the greatest fixpoint is sound. Plain lists that
/// reach an append get one growth copy where they enter; each new copy restarts the fixpoint, and copies only accrue.
pub const Renewals = Function.Renewals;
pub const Plan = Function.Plan;
pub const Result = struct { functions: []const Plan, entry: Plan };

pub const Calls = struct {
    active: []const bool,
    callees: []const []const u32,
    recursive: []const bool,
};

pub const Worker = struct {
    lasting: std.heap.ArenaAllocator,
    prepare_scratch: std.heap.ArenaAllocator,
    scratch: std.heap.ArenaAllocator,
    kept: std.heap.ArenaAllocator,
    fn arenas(w: *Worker) [4]*std.heap.ArenaAllocator { return .{ &w.lasting, &w.prepare_scratch, &w.scratch, &w.kept }; }
};

pub const Workers = struct {
    workers: []Worker,
    pub fn init(allocator: std.mem.Allocator, concurrent: bool) Error!Workers {
        const cores = if (concurrent) @min(zx.parallel.width(), 12) else 1;
        const workers = try allocator.alloc(Worker, cores);

        for (workers) |*w| w.* = .{ .lasting = .init(std.heap.page_allocator), .prepare_scratch = .init(std.heap.page_allocator), .scratch = .init(std.heap.page_allocator), .kept = .init(std.heap.page_allocator) };

        return .{ .workers = workers };
    }

    pub fn deinit(self: *Workers) void { for (self.workers) |*w| for (w.arenas()) |a| a.deinit(); }
    pub fn resetRound(self: *Workers) void { for (self.workers) |*w| for (w.arenas()[1..]) |a| { _ = a.reset(.free_all); }; }
    pub fn resetKept(self: *Workers) void { for (self.workers) |*w| { _ = w.kept.reset(.{ .retain_with_limit = 64 << 10 }); } }

    pub fn runBatch(self: *Workers, comptime Ctx: type, comptime run_item: fn (*Ctx, *Worker, u32) void, ctx: *Ctx, total: u32) void {
        if (total == 0) return;

        if (self.workers.len <= 1 or total == 1) {
            for (0..total) |idx| { run_item(ctx, &self.workers[0], @intCast(idx)); _ = self.workers[0].scratch.reset(.{ .retain_with_limit = 128 << 10 }); }

            return;
        }

        const Batch = struct {
            workers: []Worker,
            ctx: *Ctx,
            cursor: std.atomic.Value(u32) = .init(0),
            total: u32,
            fn work(batch: *@This(), participant: usize) void {
                const worker = &batch.workers[participant];

                while (true) {
                    const i = batch.cursor.fetchAdd(1, .monotonic);

                    if (i >= batch.total) break;

                    run_item(batch.ctx, worker, i);

                    _ = worker.scratch.reset(.{ .retain_with_limit = 128 << 10 });
                }
            }
        };

        var batch: Batch = .{ .workers = self.workers, .ctx = ctx, .total = total };

        zx.parallel.spread(Batch, &batch, Batch.work, @min(self.workers.len, @as(usize, total)));
    }
};

pub const Context = struct {
    allocator: std.mem.Allocator,
    workspace: std.mem.Allocator,
    temporary: std.mem.Allocator,
    slots: Slots,
    summaries: *Summaries,
    bodies: *Bodies,
    calls: Calls,
    exported: []const ir.FunctionId,
    memo: *Memo,
    preloaded: [3]bool = .{ false, false, false },
    replay: *Trace.Replay,
    concurrent: bool,
    skip_demand: bool = false,
    round_memory: ?std.heap.ArenaAllocator = null,
    workers: ?Workers = null,
    rounds: ?Rounds = null,
    pub const Revisions = struct {
        inputs: []u64,
        outputs: []u64,
        visited: []u64,
        epoch: u64 = 1,
        pub fn init(allocator: std.mem.Allocator, count: usize) Error!Revisions {
            const rows = try allocator.alloc(u64, count * 3);

            @memset(rows, 0);

            return .{ .inputs = rows[0..count], .outputs = rows[count..][0..count], .visited = rows[count * 2 ..] };
        }
    };

    const Rounds = struct {
        memo_rows: Memo.BodyRows,
        queued: []u8,
        settled: Revisions,
        demanded: Revisions,
        demand_guarantees: []u8,
    };
    pub fn roundMemory(self: *Context) std.mem.Allocator {
        if (self.round_memory == null) self.round_memory = .init(std.heap.page_allocator);

        return self.round_memory.?.allocator();
    }

    pub fn prepareWorkers(self: *Context) Error!void {
        self.workers = try Workers.init(self.roundMemory(), self.concurrent);
    }

    pub fn release(self: *Context) void {
        if (self.workers) |*workers| workers.deinit();
        if (self.round_memory) |*memory| memory.deinit();

        self.rounds = null;
        self.workers = null;
        self.round_memory = null;
    }

    pub fn commit(self: *Context) Error!void {
        const trace = try self.replay.finish();

        if (self.memo.trace) |*previous| previous.deinit();

        self.memo.trace = trace;
    }
};

/// `exported` functions are also called from outside the program, so nothing is known about their input. A persistent
/// `memo` carries body analyses over from earlier programs; without one, the records last for this analysis.
pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Basis, return_allocations: []const bool, persistent: ?*Memo) std.mem.Allocator.Error!Result {
    return analyzeWithConcurrency(allocator, workspace, program, exported, basis, return_allocations, persistent, false, false);
}

/// All allocators must be threadsafe, including shared parents and the exclusively borrowed memo.
pub fn analyzeConcurrent(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Basis, return_allocations: []const bool, persistent: ?*Memo) std.mem.Allocator.Error!Result {
    return analyzeWithConcurrency(allocator, workspace, program, exported, basis, return_allocations, persistent, true, false);
}

/// All allocators must be threadsafe. Skips demand/growth-copy rounds for conflict-only audits.
pub fn analyzeConcurrentSkipDemand(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Basis, return_allocations: []const bool) std.mem.Allocator.Error!Result {
    return analyzeWithConcurrency(allocator, workspace, program, exported, basis, return_allocations, null, true, true);
}

fn analyzeWithConcurrency(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Basis, return_allocations: []const bool, persistent: ?*Memo, comptime concurrent: bool, skip_demand: bool) std.mem.Allocator.Error!Result {
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    var local = Memo.init(workspace, false);

    defer local.deinit();

    const memo = persistent orelse &local;
    const temporary = scratch.allocator();
    var replay = Trace.Replay{ .allocator = temporary };
    var summaries: Summaries = undefined;
    var bodies: Bodies = undefined;

    var state: Context = .{
        .allocator = allocator,
        .workspace = workspace,
        .temporary = temporary,
        .slots = basis.slots,
        .summaries = &summaries,
        .bodies = &bodies,
        .calls = undefined,
        .exported = exported,
        .memo = memo,
        .preloaded = .{
            memo.persistent and memo.settled.values.items.len != 0,
            memo.persistent and memo.demanded.values.items.len != 0,
            memo.persistent and memo.planned.values.items.len != 0,
        },
        .replay = &replay,
        .concurrent = concurrent,
        .skip_demand = skip_demand,
    };

    defer replay.deinit();
    errdefer state.release();

    return @import("program/driver.zig").run(&state, .{
        .program = &program,
        .basis = basis,
        .return_allocations = return_allocations,
    });
}

/// The plan of an entry body analyzed on its own, as a host entry into functions planned for another program: no
/// callee summary is known, so only the body's own appends and growth copies count.
pub fn analyzeEntry(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, basis: *const Basis) std.mem.Allocator.Error!Plan {
    if (program.type_only) return .{ .flags = &.{} };

    const slots = basis.slots;
    var summaries = Summaries.independent(basis);
    var unit: Bodies.Unit = .{};
    const body = Bodies.View.at(&program, program.functions.count());

    return @import("program/visits.zig").Analysis.entry(allocator, workspace, body, &unit, slots, &summaries);
}

pub const PlanWriter = struct {
    pub const PlanTarget = struct { functions: []Plan, entry: *Plan };
    const Self = @This();
    const empty: Plan = .{ .flags = &.{} };
    rows: []Plan,
    entry: Plan = empty,
    pub fn fromLayout(allocator: std.mem.Allocator, plan: anytype) Error!Self {
        const rows = try allocator.alloc(Plan, @intCast(plan.count));

        for (rows, plan.initialize[0..rows.len]) |*row, initialize| {
            if (initialize) row.* = empty;
        }

        return .{ .rows = rows };
    }
    pub fn target(self: *Self) PlanTarget {
        return .{ .functions = self.rows, .entry = &self.entry };
    }

    pub fn result(self: *const Self) Result {
        return .{ .functions = self.rows, .entry = self.entry };
    }
};
