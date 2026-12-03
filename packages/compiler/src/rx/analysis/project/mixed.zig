const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const rx = @import("rx");
const Module = @import("../module.zig");
const Metadata = @import("../module_compile.zig").Metadata;
const History = @import("history.zig");
const Frame = History.Frame;
const State = @import("mixed/state.zig");
const Inputs = @import("prepare.zig").CallInputs;
const Ahead = @import("mixed/ahead.zig");
const Rx = @import("mixed/rx.zig");
const Zx = @import("mixed/zx.zig");
const Reuse = @import("mixed/reuse.zig");
const Export = @import("../project.zig").Export;

/// Analyze and link each module in dependency order over the shared signature tables.
pub fn compile(allocator: std.mem.Allocator, backing: std.mem.Allocator, derived: Frame, selected: []const rx.ModuleSource, sources: []const frontend.project.Source, exports: []const Export, cache: *frontend.project.ParseCache, record: ?*@import("history.zig").History, arguments: *const Inputs) std.mem.Allocator.Error!Module.Value {
    const dependencies = derived.dependencies;
    const loaded = derived.loaded;

    var state = State.init(allocator, backing, dependencies, derived.signatures, derived.signature_indices, derived.types, loaded.project) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .diagnostic = .{ .path = dependencies.modules.items(.path)[dependencies.entry], .location = .{ .offset = 0, .line = 1, .column = 1 }, .code = "contract", .message = "source signatures cannot initialize the shared compilation context" } };
    };

    defer state.scratch.deinit();
    defer state.import_scratch.deinit();

    var prefix: Reuse.Prefix = undefined;
    var output: Module.Contract = undefined;

    var transaction: Transaction = .{
        .state = &state,
        .derived = &derived,
        .selected = selected,
        .sources = sources,
        .exports = exports,
        .cache = cache,
        .keep_skipped = record != null,
        .arguments = arguments,
        .reuse = try Reuse.begin(&state, cache, record, derived, sources, &prefix),
        .ahead = .{ .collect_scratch = .init(backing) },
        .output = &output,
    };

    defer transaction.ahead.deinit();

    transaction.execute() catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSourceGraph => return .{ .diagnostic = state.issue.? },
    };

    return .{ .contract = output };
}

const Transaction = struct {
    const Error = State.Error;
    state: *State,
    derived: *const Frame,
    selected: []const rx.ModuleSource,
    sources: []const frontend.project.Source,
    exports: []const Export,
    cache: *frontend.project.ParseCache,
    keep_skipped: bool,
    arguments: *const Inputs,
    reuse: Reuse,
    ahead: Ahead,
    entry: ?*Metadata = null,
    output: *Module.Contract,
    fn execute(self: *Transaction) Error!void {
        const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExecuteMixed", "rx_execute_mixed");
        const Request = std.meta.Child(entry.Input);
        const Cursor = std.meta.Child(@typeInfo(@FieldType(Request, "batch")).optional.child);
        const Publish = std.meta.Child(@typeInfo(@FieldType(Request, "publish")).optional.child);
        const Observations = std.meta.Child(@typeInfo(@FieldType(Publish, "observations")).optional.child);
        const memory = @import("zx").memory;
        const state = self.state;
        const graph = &self.derived.dependencies;
        const batch_ends = memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(graph.batch_ends)));
        const order = memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(graph.order)));
        var scratch = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer scratch.deinit();

        const temp = scratch.allocator();

        var cursor: *const Cursor = (runMixed(entry, temp, &.{
            .open = &.{
                .batch_ends = @ptrCast(&batch_ends),
                .length = graph.order.len,
                .rows = &.{
                    .order = @ptrCast(&order),
                    .sources = &.{ .zx_count = graph.sources.zx_count, .rx_end = graph.sources.rx_end },
                    .signatures = state.signature_indices,
                },
                .retain = self.keep_skipped,
            },
            .batch = null,
            .prefetch = null,
            .dispatch = null,
            .publish = null,
        }) catch |err| return mixedError(err)).cursor.?;

        while (cursor.position < graph.order.len) {
            if (cursor.position == cursor.limit) {
                const batch = runMixed(entry, temp, &.{
                    .open = null,
                    .batch = cursor,
                    .prefetch = null,
                    .dispatch = null,
                    .publish = null,
                }) catch |err| return mixedError(err);

                const count = try self.prefetch(.{ .first = @intCast(cursor.position), .end = @intCast(batch.end) });

                cursor = (runMixed(entry, temp, &.{
                    .open = null,
                    .batch = null,
                    .prefetch = &.{ .cursor = cursor, .count = count, .positions = self.ahead.items.items(.position) },
                    .dispatch = null,
                    .publish = null,
                }) catch |err| return mixedError(err)).cursor.?;
            }

            const reused = try self.reuse.reuse(state, @intCast(cursor.position), @intCast(cursor.limit));

            const step = runMixed(entry, temp, &.{
                .open = null,
                .batch = null,
                .prefetch = null,
                .dispatch = &.{ .cursor = cursor, .reused = reused },
                .publish = null,
            }) catch |err| return mixedError(err);

            if (step.selection) |selection| {
                const index: usize = @intCast(selection.index);
                const prepared_row: ?usize = if (selection.prepared_row) |row| @intCast(row) else null;

                state.owner = index;

                switch (selection.action) {
                    .Skip => {},
                    .MissingSignature => return self.reject(index),
                    .AnalyzeZX => try self.analyzeMixedZX(index, prepared_row),
                    .LowerRX => try self.lowerMixedRX(index, prepared_row),
                }

                if (self.keep_skipped) try self.reuse.analyzed(state, index, @intCast(selection.position));
            }

            cursor = step.cursor.?;
        }

        const publication = state.openEntry(self.output);
        const id = if (publication.loaded != null) state.finished.function(state.owner) else null;
        var observation_functions: memory.ListColumn = undefined;
        var observations_input: Observations = undefined;

        if (self.entry) |observed| {
            observation_functions = Metadata.functionRows(observed.calls);

            observations_input = .{
                .functions = @ptrCast(&observation_functions),
                .count = observed.calls.len,
            };
        }

        const published = runMixed(entry, temp, &.{
            .open = null,
            .batch = null,
            .prefetch = null,
            .dispatch = null,
            .publish = &.{
                .entry = &.{
                    .present = publication.loaded != null,
                    .function = if (id) |function| @backingInt(function) else null,
                    .natives = publication.table.native_modules,
                    .rx = state.graph.sources.at(state.owner) == .rx,
                    .has_exports = self.exports.len != 0,
                    .has_members = if (publication.loaded) |loaded| loaded.members.len != 0 else false,
                },
                .observations = if (self.entry != null) &observations_input else null,
            },
        }) catch |err| return mixedError(err);

        const entry_outcome = published.entry.?;

        if (entry_outcome.message) |message| {
            return state.openEntry(self.output).reject(message);
        } else if (entry_outcome.function) |function| {
            const entry_id = if (entry_outcome.entry) |entry_fn| @as(?@import("zx").ir.FunctionId, @fromBackingInt(entry_fn)) else null;

            try state.openEntry(self.output).installFunction(@fromBackingInt(function), @intCast(entry_outcome.visible), entry_id);
        } else {
            state.openEntry(self.output).installType(@intCast(entry_outcome.visible));
        }

        for (published.observations) |obs| {
            try self.restoreObservations(@intCast(obs.first), @intCast(obs.end), obs.shared);
        }

        self.publishObservations();

        if (self.exports.len != 0) try self.publishExports();
        if (self.keep_skipped) self.reuse.finish(state, self.selected, self.sources);

        return;
    }
    fn runMixed(comptime entry: type, allocator: std.mem.Allocator, input: *const std.meta.Child(entry.Input)) anyerror!@typeInfo(@TypeOf(entry.executeIn(allocator, input))).error_union.payload {
        return entry.executeIn(allocator, input);
    }
    fn mixedError(err: anyerror) Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
    fn analyzeMixedZX(self: *Transaction, index: usize, prepared_row: ?usize) Error!void {
        if (self.ahead.zxRow(prepared_row)) |row| {
            if (self.ahead.acceptsZX(self.state, row)) {
                return self.ahead.linkZX(self.state, row, index);
            }

            self.ahead.retireZX(row);
        }

        try self.analyzeAtTurn(index);
    }
    fn lowerMixedRX(self: *Transaction, index: usize, prepared_row: ?usize) Error!void {
        if (self.ahead.acceptedRX(self.state, prepared_row)) |row| {
            if (try self.ahead.linkRX(self.state, row)) |metadata| {
                self.entry = metadata;
            }

            return;
        }

        try self.lowerAtTurn(index);
    }
    fn prefetch(self: *Transaction, window: Ahead.Window) std.mem.Allocator.Error!usize {
        const consumed = try self.ahead.analyze(self.state, self.cache, self.sources, self.derived.*, &self.reuse, window, self.arguments);

        std.debug.assert(consumed != 0 and consumed <= window.end - window.first);

        return consumed;
    }
    fn restoreObservations(self: *Transaction, first: usize, end: usize, shared: ?bool) std.mem.Allocator.Error!void {
        const observed = self.entry.?;
        const state = self.state;
        const functions = state.functions.view().prefix(observed.functions);
        const natives = state.native_modules.view().prefix(observed.natives);
        const initializers = state.initializers.items[0..observed.initializers];

        for (observed.calls[first..end]) |*call| {
            if (shared orelse (call.callee.functions.count() == 0)) {
                call.callee.functions = if (call.callee_suffix) |tail|
                    try frontend.project.artifact.function_table.join(state.allocator, functions, tail.*)

                else
                    functions;

                call.callee_suffix = null;
            }

            call.callee.native_modules = natives;
            call.argument.native_modules = natives;

            if (call.function_id != null) call.store_initializers = initializers;
        }
    }

    fn publishObservations(self: *Transaction) void {
        const observed = self.entry orelse return;

        if (observed.result) |*result| result.native_modules = self.state.native_modules.view().prefix(observed.natives);

        self.output.calls = observed.calls;
        self.output.result = observed.result;
    }

    fn publishExports(self: *Transaction) Error!void {
        self.output.exports = try collectExports(self.state, self.exports, self.derived.export_roots);
    }

    fn reject(self: *Transaction, index: usize) error{InvalidSourceGraph} {
        const state = self.state;

        state.issue = .{
            .path = state.graph.modules.items(.path)[index],
            .location = .{ .offset = 0, .line = 1, .column = 1 },
            .code = "module",
            .message = "source module signature is missing",
        };

        return error.InvalidSourceGraph;
    }
    fn analyzeAtTurn(self: *Transaction, index: usize) Error!void {
        const state = self.state;

        try Zx.compile(state, self.cache, self.sources, index, null, state.finished.destination(index));
    }
    fn lowerAtTurn(self: *Transaction, index: usize) Error!void {
        const derived = self.derived;
        const source = derived.dependencies.sources.at(index).rx;
        const metadata = try Rx.compile(self.state, self.cache, self.sources, index, derived.loaded.modules[source], derived.resolved.at(source), self.arguments.module(source));

        if (metadata) |entry| self.entry = entry;
    }
};

const Surface = frontend.project.artifact.source_link.Surface;
const invalid_name = "public module names must be nonempty and unique";
const missing_root = "public module was not compiled in the shared source graph";

fn collectExports(state: *State, requested: []const Export, roots: []const usize) State.Error![]const frontend.project.compiled.Export {
    if (requested.len == 0) return &.{};

    const location: rx.ast.Location = .{ .offset = 0, .line = 1, .column = 1 };

    if (!state.scratch.reset(.retain_capacity)) return error.OutOfMemory;

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedExports", "rx_mixed_exports");
    const memory = @import("zx").memory;
    const names = memory.borrowTextColumn("name", requested);
    const rows = memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(roots)));

    const input: std.meta.Child(rule.Input) = .{
        .roots = @ptrCast(&rows),
        .compiled = state.finished.present,
        .names = @ptrCast(&names),
    };

    const plan = rule.executeIn(state.scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const count: usize = @intCast(plan.count);
    const result = try state.allocator.alloc(frontend.project.compiled.Export, requested.len);

    for (requested[0..count], roots[0..count], result[0..count]) |exported, root, *item| {
        const loaded = state.finished.getAssumePresent(root);

        item.* = try materialize(state, exported, state.finished.function(root), loaded);
    }

    if (plan.message) |message| return state.fail(location, message);

    return result;
}

fn materialize(state: *const State, exported: Export, function: ?@import("zx").ir.FunctionId, loaded: *const Surface) std.mem.Allocator.Error!frontend.project.compiled.Export {
    return .{
        .name = try state.allocator.dupe(u8, exported.name),
        .path = try state.allocator.dupe(u8, exported.path),
        .function = function,
        .types = loaded.exports,
        .constants = loaded.constant_exports,
        .members = loaded.members,
    };
}

pub const Body = struct {
    const Finished = @import("mixed/state.zig").Finished;
    pub const Action = enum { Skip, MissingSignature, AnalyzeZX, LowerRX };

    pub fn accept(state: *const State, original_native_modules: usize, original_initializers: usize, original_functions: usize, lowered_functions: ?usize) bool {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxMixedBodyAccept", "rx_mixed_body_accept");
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const input: std.meta.Child(rule.Input) = .{
            .native_modules = state.native_modules.count(),
            .original_native_modules = original_native_modules,
            .initializers = state.initializers.items.len,
            .original_initializers = original_initializers,
            .functions = if (lowered_functions != null) state.functions.count() else original_functions,
            .original_functions = original_functions,
            .lowered_functions = if (lowered_functions) |count| count else null,
        };

        return @import("zx").columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;
    }

    const SourceLink = frontend.project.artifact.source_link;
    const Boundary = struct { functions: usize, types: usize };

    pub fn link(state: *State, body: *const SourceLink.Input, prepared: Boundary, flow_location: ?rx.ast.Location, destination: Finished.Destination) State.Error!void {
        const current: Boundary = .{ .functions = state.functions.count(), .types = state.types.items.count() };
        const body_functions = body.program.functions.count();
        const source = flow_location == null;

        const publication: SourceLink.Body = .{
            .input = body,
            .destination = state.destination(),
            .output = destination.value,
            .prefix = prepared.functions,
            .verified = state.verified,
            .shared_initializers = state.initializers.items,
        };

        const location = flow_location orelse rx.ast.Location{ .offset = 0, .line = 1, .column = 1 };

        const plan = generated_plan: {
            const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedBodyLink", "rx_mixed_body_link");

            const input: std.meta.Child(rule.Input) = .{
                .source = source,
                .boundary = &.{
                    .prepared = &.{ .functions = prepared.functions, .types = prepared.types },
                    .current = &.{ .functions = current.functions, .types = current.types },
                    .body_functions = body_functions,
                },
            };

            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            break :generated_plan (rule.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            }).*;
        };

        const initializers = if (plan.share_initializers) publication.shared_initializers else body.store_initializers;

        state.verified = try publication.link(plan.replace_prefix, if (plan.prefix) |prefix| @intCast(prefix) else null, initializers) orelse return state.fail(location, plan.message);

        if (destination.present) |cell| cell.* = true;
    }
};
