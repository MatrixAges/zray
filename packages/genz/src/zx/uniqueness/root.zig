const std = @import("std");
const Ahead = @import("ahead.zig");
const Pool = Ahead.Pool;
const Error = std.mem.Allocator.Error;
const ir = @import("zx").ir;
const Function = @import("function.zig");
const Identity = @import("identity.zig");
const generated = @import("genz_options").generated_analysis;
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
pub const Renewal = Function.Renewal;
pub const Renewals = Function.Renewals;
pub const Plan = Function.Plan;
pub const Result = struct { functions: []const Plan, entry: Plan };

pub const Calls = struct {
    active: []const bool,
    callees: []const []const u32,
    recursive: []const bool,
};

pub const TopologyPlan = struct {
    callers: []const []const u64,
    known: []const bool,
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
    replay: if (generated) *Trace.Replay else void,
    concurrent: bool,
    round_memory: ?std.heap.ArenaAllocator = null,
    pool: ?Pool = null,
    rounds: ?Rounds = null,
    const Rounds = if (generated) struct {
        ahead: Ahead,
        queue: Work.Buffers,
    } else struct {
        work: Work,
        reverse: TopologyPlan,
    };
    pub fn roundMemory(self: *Context) std.mem.Allocator {
        if (self.round_memory == null) self.round_memory = .init(std.heap.page_allocator);

        return self.round_memory.?.allocator();
    }

    pub fn prepareWorkers(self: *Context) Error!Ahead {
        const memory = self.roundMemory();

        self.pool = try Pool.init(memory, self.concurrent);

        return Ahead.init(memory, &self.pool.?, self.slots, self.summaries, self.bodies, self.calls.recursive);
    }

    pub fn openSeed(self: *Context) Error!void {
        const reverse = try @import("topology/seed.zig").build(self.roundMemory(), self.calls.callees, self.exported);
        const work = try Work.init(self.workspace, self.calls.active.len);

        self.rounds = .{
            .work = work,
            .reverse = reverse,
        };
    }

    pub fn release(self: *Context) void {
        if (!generated) if (self.rounds) |*rounds| rounds.work.deinit();
        if (self.pool) |*pool| pool.deinit();
        if (self.round_memory) |*memory| memory.deinit();

        self.rounds = null;
        self.pool = null;
        self.round_memory = null;
    }

    pub fn commit(self: *Context) Error!void {
        const trace = try self.replay.finish();

        if (self.memo.trace) |*previous| previous.deinit();

        self.memo.trace = trace;
    }
};

/// `exported` functions are also called from outside the program, so nothing is known about their input. A persistent
/// `memo` carries body analyses over from earlier programs; without one, repeated states only replay within this call.
pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Basis, return_allocations: []const bool, persistent: ?*Memo) std.mem.Allocator.Error!Result {
    return analyzeWithConcurrency(allocator, workspace, program, exported, basis, return_allocations, persistent, false);
}

/// All allocators must be threadsafe, including shared parents and the exclusively borrowed memo.
pub fn analyzeConcurrent(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Basis, return_allocations: []const bool, persistent: ?*Memo) std.mem.Allocator.Error!Result {
    return analyzeWithConcurrency(allocator, workspace, program, exported, basis, return_allocations, persistent, true);
}

fn analyzeWithConcurrency(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Basis, return_allocations: []const bool, persistent: ?*Memo, comptime concurrent: bool) std.mem.Allocator.Error!Result {
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    var local = Memo.init(workspace, false);

    defer local.deinit();

    const memo = persistent orelse &local;
    const temporary = scratch.allocator();
    var replay = if (generated) Trace.Replay{ .allocator = temporary } else {};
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
        .replay = if (generated) &replay else {},
        .concurrent = concurrent,
    };

    defer if (generated) replay.deinit();
    errdefer state.release();

    if (generated) return @import("program/driver.zig").run(&state, .{
        .program = &program,
        .basis = basis,
        .return_allocations = return_allocations,
    });

    const topology = try @import("topology/seed.zig").collect(temporary, program);

    summaries = try Summaries.createSeed(temporary, &program, basis, topology.active);
    summaries.return_allocations = return_allocations;

    const identities = if (memo.persistent) hashed: {
        const shared = Identity.program(program, basis, return_allocations);

        break :hashed try Identity.bodies(temporary, &program, topology.active, &shared, basis.contents);
    } else &.{};

    bodies = try Bodies.init(temporary, &program, topology.callees, identities);
    state.calls = topology;

    return @import("program/seed.zig").run(&state);
}

/// The plan of an entry body analyzed on its own, as a host entry into functions planned for another program: no
/// callee summary is known, so only the body's own appends and growth copies count.
pub fn analyzeEntry(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, basis: *const Basis) std.mem.Allocator.Error!Plan {
    _ = workspace;

    if (program.type_only) return .{ .flags = &.{} };

    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const slots = basis.slots;
    var summaries = Summaries.independent(basis);
    var unit = Bodies.Unit.init(temporary);
    const body = Bodies.View.at(&program, program.functions.count());

    if (generated) return @import("program/visits.zig").Analysis.entry(allocator, temporary, body, &unit, slots, &summaries);

    while (true) {
        var analysis = try unit.analyze(temporary, temporary, body, slots, &summaries);

        _ = try analysis.demand(temporary);

        if (!analysis.grew) break;
    }

    var analysis = try unit.analyze(temporary, temporary, body, slots, &summaries);

    return analysis.plan(allocator);
}

pub const Work = if (generated) @import("work.zig") else @import("work/seed.zig");

pub const PlanWriter = struct {
    const Self = @This();
    const empty: Plan = .{ .flags = &.{} };
    rows: []Plan,
    entry: Plan = empty,
    pub fn initSeed(allocator: std.mem.Allocator, count: usize) Error!Self {
        const rows = try allocator.alloc(Plan, count);

        @memset(rows, empty);

        return .{ .rows = rows };
    }
    pub fn fromLayout(allocator: std.mem.Allocator, plan: anytype) Error!Self {
        const rows = try allocator.alloc(Plan, @intCast(plan.count));

        for (rows, plan.initialize[0..rows.len]) |*row, initialize| {
            if (initialize) row.* = empty;
        }

        return .{ .rows = rows };
    }

    pub fn target(self: *Self) @import("work.zig").Round.PlanTarget {
        return .{ .functions = self.rows, .entry = &self.entry };
    }
    pub fn putSeed(self: *Self, index: usize, value: Plan) void {
        if (index == self.rows.len) self.entry = value else self.rows[index] = value;
    }

    pub fn result(self: *const Self) Result {
        return .{ .functions = self.rows, .entry = self.entry };
    }
};
