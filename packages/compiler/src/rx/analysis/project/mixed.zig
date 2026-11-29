const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const Module = @import("../module.zig");
const Metadata = @import("../module_compile.zig").Metadata;
const Frame = @import("history.zig").Frame;
const State = @import("mixed/state.zig");
const Inputs = @import("prepare.zig").CallInputs;
const Ahead = @import("mixed/ahead.zig");
const Rx = @import("mixed/rx.zig");
const Zx = @import("mixed/zx.zig");
const Reuse = @import("mixed/reuse.zig");
const Dispatch = Ahead.Dispatch;
const Export = @import("../project.zig").Export;
const generated = @import("rx_options").generated_graph;

/// Analyze and link each module in dependency order over the shared signature tables.
pub fn compile(allocator: std.mem.Allocator, backing: std.mem.Allocator, derived: Frame, selected: []const rx.ModuleSource, sources: []const frontend.project.Source, exports: []const Export, cache: *frontend.project.ParseCache, record: ?*@import("history.zig").History, arguments: *const Inputs) std.mem.Allocator.Error!Module.Value {
    const dependencies = derived.dependencies;
    const loaded = derived.loaded;

    var state = State.init(allocator, backing, dependencies, derived.signatures, derived.signature_indices, derived.types, loaded.project) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .diagnostic = .{ .path = dependencies.modules.items(.path)[dependencies.entry], .location = .{ .offset = 0, .line = 1, .column = 1 }, .code = "contract", .message = "source signatures cannot initialize the shared compilation context" } };
    };

    defer state.scratch.deinit();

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
    ahead: Ahead = .{},
    entry: ?*Metadata = null,
    output: *Module.Contract,
    fn execute(self: *Transaction) Error!void {
        if (comptime generated) {
            const entry = @import("generated_rx_execute_mixed");
            const columns = @import("history/columns.zig");
            const graph = &self.derived.dependencies;
            const batch_ends = columns.words(std.mem.sliceAsBytes(graph.batch_ends));
            const order = columns.words(std.mem.sliceAsBytes(graph.order));

            const input: std.meta.Child(entry.Input) = .{
                .batch_ends = @ptrCast(&batch_ends),
                .length = graph.order.len,
                .rows = &.{
                    .order = @ptrCast(&order),
                    .sources = &.{ .zx_count = graph.sources.zx_count, .rx_end = graph.sources.rx_end },
                    .signatures = self.state.signature_indices,
                },
                .has_exports = self.exports.len != 0,
                .retain = self.keep_skipped,
            };

            const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

            var snapshot: std.meta.Child(Store) = .{
                .step = .SelectOwner,
                .first = null,
                .end = null,
                .row = null,
                .selection = null,
                .positions = &.{},
                .count = 0,
                .prepared = null,
                .accepted = false,
                .visible = null,
                .function = null,
                .entry = null,
                .message = null,
                .shared = null,
                .entry_present = false,
                .entry_function = null,
                .entry_natives = &.{},
                .entry_rx = false,
                .entry_members = false,
                .observed_functions = null,
            };

            var store: Store = &snapshot;

            const Host = struct {
                transaction: *Transaction,
                snapshot: *std.meta.Child(Store),
                store_0: *Store,
                observation_functions: @import("zx").memory.ListColumn = undefined,
                pub fn commit(host: *@This(), pending: anytype) Error!void {
                    const effect = pending.store_0 orelse return;
                    const current = host.transaction;
                    const state = current.state;

                    switch (effect.step) {
                        .Prefetch => {
                            host.snapshot.count = try current.prefetch(.{ .first = @intCast(effect.first.?), .end = @intCast(effect.end.?) });
                            host.snapshot.positions = current.ahead.items.items(.position);
                        },
                        .RestorePrefix => host.snapshot.count = try current.reuse.reuse(state, @intCast(effect.first.?), @intCast(effect.end.?)),
                        .SelectOwner => state.owner = @intCast(effect.row.?),
                        .Reject => return current.reject(@intCast(effect.selection.?.index)),
                        .PreparedZX => host.snapshot.prepared = current.ahead.zxRow(if (effect.row) |row| @intCast(row) else null),
                        .AcceptZX => host.snapshot.accepted = current.ahead.acceptsZX(state, @intCast(effect.row.?)),
                        .RetireZX => current.ahead.retireZX(@intCast(effect.row.?)),
                        .LinkZX => try current.ahead.linkZX(state, @intCast(effect.row.?), @intCast(effect.selection.?.index)),
                        .AnalyzeZX => try current.analyzeAtTurn(@intCast(effect.selection.?.index)),
                        .AcceptedRX => host.snapshot.prepared = current.ahead.acceptedRX(state, if (effect.row) |row| @intCast(row) else null),
                        .LinkRX => if (try current.ahead.linkRX(state, @intCast(effect.row.?))) |metadata| {
                            current.entry = metadata;
                        },
                        .LowerRX => try current.lowerAtTurn(@intCast(effect.selection.?.index)),
                        .Record => {
                            const selected = effect.selection.?;

                            try current.reuse.analyzed(state, @intCast(selected.index), @intCast(selected.position));
                        },
                        .ReadEntry => {
                            const publication = state.openEntry(current.output);
                            const id = if (publication.loaded != null) state.finished.function(state.owner) else null;
                            host.snapshot.entry_present = publication.loaded != null;
                            host.snapshot.entry_function = if (id) |function| @backingInt(function) else null;
                            host.snapshot.entry_natives = publication.table.native_modules;
                            host.snapshot.entry_rx = state.graph.sources.at(state.owner) == .rx;
                            host.snapshot.entry_members = if (publication.loaded) |loaded| loaded.members.len != 0 else false;
                        },
                        .RejectEntry => return state.openEntry(current.output).reject(effect.message.?),
                        .PublishType => state.openEntry(current.output).installType(@intCast(effect.visible.?)),
                        .PublishFunction => {
                            const entry_id = if (effect.entry) |id| @as(?@import("zx").ir.FunctionId, @fromBackingInt(id)) else null;

                            try state.openEntry(current.output).installFunction(@fromBackingInt(effect.function.?), @intCast(effect.visible.?), entry_id);
                        },
                        .ReadObservations => {
                            host.snapshot.observed_functions = null;
                            host.snapshot.count = 0;

                            if (current.entry) |observed| {
                                host.observation_functions = Metadata.functionRows(observed.calls);
                                host.snapshot.observed_functions = @ptrCast(&host.observation_functions);
                                host.snapshot.count = observed.calls.len;
                            }
                        },
                        .RestoreObservations => try current.restoreObservations(@intCast(effect.first.?), @intCast(effect.end.?), effect.shared),
                        .Observations => current.publishObservations(),
                        .Exports => try current.publishExports(),
                        .Retain => current.reuse.finish(state, current.selected, current.sources),
                    }
                }
            };

            var host: Host = .{ .transaction = self, .snapshot = &snapshot, .store_0 = &store };

            return Body.run(entry, self.state.scratch.child_allocator, &input, &host);
        }

        return self.executeSeed();
    }
    fn executeSeed(self: *Transaction) Error!void {
        const state = self.state;
        const dependencies = &self.derived.dependencies;
        var window: Ahead.Window = .{ .first = 0, .end = 0 };
        var batch: usize = 0;
        var position: usize = 0;

        while (position < dependencies.order.len) {
            if (window.first == position) {
                if (window.first == window.end) {
                    window.end = dependencies.batch_ends[batch];
                    batch += 1;
                }

                window.first += try self.prefetch(window);
            }

            position = try self.reuse.reuse(state, position, window.first);

            const next = self.ahead.nextSeed(state, position, window.first) orelse {
                position = window.first;

                continue;
            };

            state.owner = next.index;

            switch (next.action) {
                .Skip => {},
                .MissingSignature => return self.reject(next.index),
                .AnalyzeZX => if (!try self.linkPreparedZX(next)) try self.analyzeAtTurn(next.index),
                .LowerRX => if (!try self.linkPreparedRX(next)) try self.lowerAtTurn(next.index),
            }

            try self.reuse.analyzed(state, next.index, next.position);

            position = next.following;
        }

        try state.openEntry(self.output).installSeed(self.exports.len != 0);
        if (self.entry) |observed| try self.restoreObservations(0, observed.calls.len, null);

        self.publishObservations();

        try self.publishExports();

        self.reuse.finish(state, self.selected, self.sources);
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
    fn linkPreparedZX(self: *Transaction, next: Dispatch) Error!bool {
        const row = self.ahead.zxRow(next.prepared_row) orelse return false;

        if (!self.ahead.acceptsZX(self.state, row)) {
            self.ahead.retireZX(row);

            return false;
        }

        try self.ahead.linkZX(self.state, row, next.index);

        return true;
    }
    fn analyzeAtTurn(self: *Transaction, index: usize) Error!void {
        const state = self.state;

        try Zx.compile(state, self.cache, self.sources, index, null, state.finished.destination(index));
    }

    fn linkPreparedRX(self: *Transaction, next: Dispatch) Error!bool {
        const row = self.ahead.acceptedRX(self.state, next.prepared_row) orelse return false;

        if (try self.ahead.linkRX(self.state, row)) |metadata| self.entry = metadata;

        return true;
    }
    fn lowerAtTurn(self: *Transaction, index: usize) Error!void {
        const derived = self.derived;
        const source = derived.dependencies.sources.at(index).rx;
        const metadata = try Rx.compile(self.state, self.cache, self.sources, index, derived.loaded.modules[source], derived.resolved.at(source), self.arguments.module(source));

        if (metadata) |entry| self.entry = entry;
    }
};

const Surface = frontend.project.artifact.source_link.Surface;
const generated_exports = @import("rx_options").generated_graph and @bitSizeOf(usize) == 64 and @alignOf(usize) >= @alignOf(u64);
const invalid_name = "public module names must be nonempty and unique";
const missing_root = "public module was not compiled in the shared source graph";

fn collectExports(state: *State, requested: []const Export, roots: []const usize) State.Error![]const frontend.project.compiled.Export {
    if (requested.len == 0) return &.{};

    const location: rx.ast.Location = .{ .offset = 0, .line = 1, .column = 1 };

    if (!state.scratch.reset(.retain_capacity)) return error.OutOfMemory;

    if (comptime generated_exports) {
        const rule = @import("generated_rx_mixed_exports");
        const memory = @import("zx").memory;
        const names = memory.borrowTextColumn("name", requested);
        const empty_rows: []const struct { name: []const u8, id: ?u32 } = &.{};
        const unused_names = memory.borrowTextColumn("name", empty_rows);
        const unused_ids = memory.borrowOptionalU32Column("id", empty_rows);

        const input: std.meta.Child(rule.Input) = .{
            .roots = @ptrCast(roots),
            .compiled = state.finished.present,
            .names = &.{
                .keys = &.{
                    .first = @ptrCast(&names),
                    .second = @ptrCast(&unused_names),
                    .third = @ptrCast(&unused_names),
                    .second_start = requested.len,
                    .third_start = requested.len,
                    .count = requested.len,
                },
                .roots = true,
                .own = null,
                .ids = @ptrCast(&unused_ids),
                .signature = null,
            },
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

    const invalid = try frontend.project.public_exports.invalidRootName(state.scratch.allocator(), requested);
    const result = try state.allocator.alloc(frontend.project.compiled.Export, requested.len);

    for (requested, roots, result, 0..) |exported, root, *item, index| {
        if (invalid == index) return state.fail(location, invalid_name);

        const loaded = state.finished.get(root) orelse return state.fail(location, missing_root);

        item.* = try materialize(state, exported, state.finished.function(root), loaded);
    }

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
    const zx = @import("zx");
    const Finished = @import("mixed/state.zig").Finished;
    const Source = enum { ZX, RX, Store };
    pub const Action = enum { Skip, MissingSignature, AnalyzeZX, LowerRX };

    pub fn run(comptime rule: type, backing: std.mem.Allocator, input: *const std.meta.Child(rule.Input), host: anytype) State.Error!void {
        var scratch = std.heap.ArenaAllocator.init(backing);

        defer scratch.deinit();

        return rule.executeIn(scratch.allocator(), input, host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            error.InvalidSourceGraph => error.InvalidSourceGraph,
            else => unreachable,
        };
    }

    pub fn effect(comptime rule: type) type {
        return std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
    }

    pub fn snapshot(comptime Store: type) std.meta.Child(Store) {
        return .{
            .step = .OpenZX,
            .checked = null,
            .entry = null,
            .message = null,
            .ready = false,
            .declared = false,
            .slots = 0,
        };
    }

    pub fn admitSeed(state: *const State, index: usize) Action {
        const source: Source = switch (state.graph.sources.at(index)) {
            .zx => .ZX,
            .rx => .RX,
            .store => .Store,
        };

        const signature = if (source == .ZX) state.signature_indices[index] else 0;

        return switch (source) {
            .ZX => if (signature == 0) .MissingSignature else if (signature < 0) .Skip else .AnalyzeZX,
            .RX => .LowerRX,
            .Store => .Skip,
        };
    }

    pub fn accept(state: *const State, original_native_modules: usize, original_initializers: usize, original_functions: usize, lowered_functions: ?usize) bool {
        if (comptime generated) {
            const rule = @import("generated_rx_mixed_body_accept");
            var empty = std.heap.FixedBufferAllocator.init(&.{});

            const input: std.meta.Child(rule.Input) = .{
                .native_modules = state.native_modules.count(),
                .original_native_modules = original_native_modules,
                .initializers = state.initializers.items.len,
                .original_initializers = original_initializers,
                .functions = if (lowered_functions != null) state.functions.count() else original_functions,
                .original_functions = original_functions,
                .lowered_functions = if (lowered_functions) |count| count else null,
            };

            return @import("zx").columns.invoke(rule.executeValue, empty.allocator(), &input) catch unreachable;
        }

        if (state.native_modules.count() != original_native_modules or state.initializers.items.len != original_initializers) return false;

        return if (lowered_functions) |count| count == original_functions or state.functions.count() == original_functions else true;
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

        const Plan = struct {
            replace_prefix: bool,
            prefix: ?usize,
            share_initializers: bool,
            message: []const u8,
        };

        const plan: Plan = if (comptime generated) generated_plan: {
            const rule = @import("generated_rx_mixed_body_link");

            const input: std.meta.Child(rule.Input) = .{
                .source = source,
                .boundary = &.{
                    .prepared = &.{ .functions = prepared.functions, .types = prepared.types },
                    .current = &.{ .functions = current.functions, .types = current.types },
                    .body_functions = body_functions,
                },
            };

            var scratch = std.heap.FixedBufferAllocator.init(&.{});

            const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            break :generated_plan .{
                .replace_prefix = result.replace_prefix,
                .prefix = if (result.type_prefix) |value| @intCast(value) else null,
                .share_initializers = result.shared_initializers,
                .message = result.message,
            };
        } else .{
            .replace_prefix = body_functions == prepared.functions,
            .prefix = if (current.functions == prepared.functions and current.types == prepared.types) null else prepared.types,
            .share_initializers = source,
            .message = if (source) "source module body cannot be linked to its shared compilation context" else "RX module body cannot be linked to its shared compilation context",
        };

        const initializers = if (plan.share_initializers) publication.shared_initializers else body.store_initializers;

        state.verified = try publication.link(plan.replace_prefix, plan.prefix, initializers) orelse return state.fail(location, plan.message);

        if (destination.present) |cell| cell.* = true;
    }
};
