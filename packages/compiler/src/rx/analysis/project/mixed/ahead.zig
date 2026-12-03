//! Analyzes the ZX bodies and lowers the RX modules of one run of the dependency order on all cores before the run is
//! linked. Modules of one depth depend on none of each other, so each reads the shared tables as the run found them,
//! and linking still follows the order: the type merge maps a type a module made to the same type an earlier module of
//! the run added. A module this skips, whose analysis fails, or whose tables changed in ways the link cannot account
//! for is analyzed at its turn.
const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const State = @import("state.zig");
const Reuse = @import("reuse.zig");
const Zx = @import("zx.zig");
const Rx = @import("rx.zig");
const Compilation = @import("../../module_compile.zig");
const History = @import("../history.zig");
const Frame = History.Frame;
const Inputs = @import("../prepare.zig").CallInputs;
const Self = @This();
const Diagnostic = @import("../../call/target.zig").Diagnostic;

pub const Window = struct { first: usize, end: usize };

arenas: []std.heap.ArenaAllocator = &.{},
/// Holds the prepared bindings of the current run.
bindings: std.heap.ArenaAllocator = .init(default_backing),
items: std.MultiArrayList(Item) = .empty,
const Item = struct {
    position: u64,
    zx_result: bool,
    result: Result,
};

const PreparedZX = struct {
    prepared: Zx.Prepared,
    scratch: ?zx.Arena = null,
    outcome: ?Zx.Outcome = null,
    fn release(self: *PreparedZX) void {
        if (self.scratch) |*scratch| scratch.deinit();

        self.scratch = null;
        self.outcome = null;
    }
};

const Result = union(enum) {
    zx: PreparedZX,
    rx: struct { prepared: Rx.Prepared, value: ?Compilation.Value = null },
};

fn initArenas(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
    if (self.arenas.len != 0) return;

    self.arenas = try allocator.alloc(std.heap.ArenaAllocator, zx.parallel.width());

    for (self.arenas) |*arena| arena.* = .init(default_backing);
}

pub fn deinit(self: *Self) void {
    self.clearResults();

    for (self.arenas) |*arena| arena.deinit();

    self.bindings.deinit();
}

fn clearResults(self: *Self) void {
    if (self.items.len == 0) return;

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxRetireMixedResults", "rx_retire_mixed_results");
    const results = self.items.items(.result);

    var input: std.meta.Child(rule.Input) = .{
        .zx_results = self.items.items(.zx_result),
        .first = 0,
    };

    while (input.first < results.len) {
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const row = rule.executeIn(scratch.allocator(), &input) catch unreachable;

        if (row == results.len) break;

        results[@intCast(row)].zx.release();

        input.first = row + 1;
    }

    self.items.clearRetainingCapacity();
}

fn resetBindings(self: *Self) void {
    _ = self.bindings.reset(.{ .retain_with_limit = 1 << 20 });
}

/// Analyzes a bounded prefix of the run and returns its module count. Runs below the parallel minimum are left to
/// their turn; only successfully prepared modules consume the batch's parallel slots.
pub fn analyze(self: *Self, state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, derived: Frame, reuse: *const Reuse, window: Window, arguments: *const Inputs) std.mem.Allocator.Error!usize {
    const owner = state.owner;
    defer state.owner = owner;

    var frame: Preparation = .{ .ahead = self, .state = state, .cache = cache, .sources = sources, .derived = derived, .arguments = arguments };

    return executeWindow(&frame, reuse, window);
}

fn execute(self: *Self, state: *const State, participants: usize) void {
    var work = Work{ .state = state, .results = self.items.items(.result), .arenas = self.arenas };

    zx.parallel.spread(Work, &work, Work.run, participants);
}

const Work = struct {
    state: *const State,
    results: []Result,
    arenas: []std.heap.ArenaAllocator,
    next: std.atomic.Value(usize) = .init(0),
    fn run(work: *Work, participant: usize) void {
        const worker: Worker = .{ .state = work.state, .results = work.results, .arena = work.arenas[participant].allocator() };

        while (true) {
            const position = work.next.fetchAdd(1, .monotonic);

            if (position >= work.results.len) return;

            switch (work.results[position]) {
                .zx => worker.analyze(position),
                .rx => worker.lower(position),
            }
        }
    }
};

const Worker = struct {
    state: *const State,
    results: []Result,
    arena: std.mem.Allocator,
    fn analyze(self: *const Worker, position: usize) void {
        const item = &self.results[position].zx;

        item.scratch = .init(self.arena);
        item.outcome = Zx.analyze(self.state, self.arena, &item.scratch.?, item.prepared, &.{}) catch null;
    }
    fn lower(self: *const Worker, position: usize) void {
        const item = &self.results[position].rx;
        item.value = Rx.lower(self.state, self.arena, item.prepared) catch null;
    }
};

const Preparation = struct {
    ahead: *Self,
    state: *State,
    cache: *frontend.project.ParseCache,
    sources: []const frontend.project.Source,
    derived: Frame,
    arguments: *const Inputs,
    issue: ?Diagnostic = null,
    candidate: Result = undefined,
    fn open(self: *Preparation, index: usize) void {
        self.issue = self.state.issue;
        self.state.owner = index;
    }
    fn restore(self: *Preparation) void {
        self.state.issue = self.issue;
    }

    fn prepareZX(self: *Preparation, index: usize) State.Error!Zx.Prepared {
        return Zx.prepare(self.state, self.ahead.bindings.allocator(), self.cache, self.sources, index, false);
    }
    fn prepareRX(self: *Preparation, index: usize) State.Error!Rx.Prepared {
        const source = self.state.graph.sources.at(index).rx;
        const module = self.derived.loaded.modules[source];
        const callees = @import("rx.zig").Callees;
        const ids = try callees.load(self.state, self.ahead.bindings.allocator(), self.cache, self.sources, module);

        return Rx.prepare(self.state, index, module, self.derived.resolved.at(source), ids, self.arguments.module(source), self.state.functions.view());
    }
    fn append(self: *Preparation, position: u64, result: *const Result) std.mem.Allocator.Error!void {
        try self.ahead.items.append(self.state.allocator, .{
            .position = position,
            .zx_result = result.* == .zx,
            .result = result.*,
        });
    }
};

fn executeWindow(frame: *Preparation, reuse: *const Reuse, window: Window) std.mem.Allocator.Error!usize {
    const collect_plan = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedCollect", "rx_mixed_collect");
    const Input = std.meta.Child(collect_plan.Input);
    const Selection = std.meta.Child(@FieldType(Input, "selection"));
    const state = frame.state;
    const graph = &state.graph;
    const order = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(graph.order)));
    const previous = if (reuse.aligned) reuse.prefix else null;

    if (frame.ahead.items.len != 0) {
        const rows = frame.ahead.items.len;

        frame.ahead.clearResults();

        for (0..@min(rows, frame.ahead.arenas.len)) |row| {
            _ = frame.ahead.arenas[row].reset(.{ .retain_with_limit = 1 << 20 });
        }
    }

    frame.ahead.resetBindings();

    const selection: Selection = .{
        .order = @ptrCast(&order),
        .start = window.first,
        .end = window.end,
        .entry = graph.entry,
        .signatures = state.signature_indices,
        .local_calls = frame.derived.loaded.local_calls,
        .compiled_dependencies = graph.modules.items(.compiled_dependency),
        .history = if (previous) |prefix| &prefix.history else null,
    };

    var scratch = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

    defer scratch.deinit();

    var step = runCollect(collect_plan, scratch.allocator(), &.{
        .selection = &selection,
        .workers = frame.ahead.arenas.len,
        .cursor = null,
        .ready = null,
    }) catch |err| return collectError(err);

    if (step.reserve) {
        try frame.ahead.initArenas(state.allocator);

        step = runCollect(collect_plan, scratch.allocator(), &.{
            .selection = &selection,
            .workers = frame.ahead.arenas.len,
            .cursor = null,
            .ready = null,
        }) catch |err| return collectError(err);
    }

    while (!step.done) {
        const candidate = step.candidate.?;
        const row: usize = @intCast(candidate.index);

        frame.open(row);

        const ready = if (candidate.zx) ready_zx: {
            if (frame.prepareZX(row)) |prepared| {
                frame.candidate = .{ .zx = .{ .prepared = prepared } };

                break :ready_zx true;
            } else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidSourceGraph => {
                    frame.restore();

                    break :ready_zx false;
                },
            }
        } else ready_rx: {
            if (frame.prepareRX(row)) |prepared| {
                frame.candidate = .{ .rx = .{ .prepared = prepared } };

                break :ready_rx true;
            } else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidSourceGraph => {
                    frame.restore();

                    break :ready_rx false;
                },
            }
        };

        if (ready) try frame.append(candidate.position, &frame.candidate);

        step = runCollect(collect_plan, scratch.allocator(), &.{
            .selection = &selection,
            .workers = frame.ahead.arenas.len,
            .cursor = step.cursor,
            .ready = ready,
        }) catch |err| return collectError(err);
    }

    if (step.participants != 0) {
        frame.ahead.execute(state, @intCast(step.participants));
    } else if (step.recorded != 0) {
        frame.ahead.clearResults();
    }

    return @intCast(step.consumed);
}

fn runCollect(comptime collect_plan: type, allocator: std.mem.Allocator, input: *const std.meta.Child(collect_plan.Input)) anyerror!@typeInfo(@TypeOf(collect_plan.executeIn(allocator, input))).error_union.payload {
    return collect_plan.executeIn(allocator, input);
}

fn collectError(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}

pub fn zxRow(self: *const Self, selected: ?usize) ?usize {
    const row = selected orelse return null;

    return if (self.items.items(.result)[row] == .zx) row else null;
}

pub fn acceptsZX(self: *const Self, state: *const State, row: usize) bool {
    const item = &self.items.items(.result)[row].zx;
    const outcome = if (item.outcome) |*value| value else return false;

    return outcome.* == .analyzed and Zx.current(state, outcome.analyzed);
}

pub fn retireZX(self: *Self, row: usize) void {
    self.items.items(.result)[row].zx.release();
}

/// Links an accepted body while its dedicated analysis storage is still alive.
pub fn linkZX(self: *Self, state: *State, row: usize, index: usize) State.Error!void {
    const item = &self.items.items(.result)[row].zx;

    defer item.release();

    _ = state.scratch.reset(.retain_capacity);

    try Zx.link(state, item.outcome.?.analyzed, state.finished.destination(index));
}

pub fn acceptedRX(self: *const Self, state: *const State, selected: ?usize) ?usize {
    const row = selected orelse return null;
    const item = &self.items.items(.result)[row];

    if (item.* != .rx) return null;

    const lowering = &item.rx;
    const value = if (lowering.value) |*value| value else return null;

    return if (value.* == .body and Rx.current(state, lowering.prepared, value.body)) row else null;
}

pub fn linkRX(self: *Self, state: *State, row: usize) State.Error!?*Compilation.Metadata {
    const item = &self.items.items(.result)[row].rx;

    _ = state.scratch.reset(.retain_capacity);

    return Rx.link(state, item.prepared, item.value.?.body);
}
