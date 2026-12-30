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
const Compilation = @import("../module_compile.zig");
const Zx = @import("mixed/zx.zig");
const Reuse = @import("mixed/reuse.zig");
const Export = @import("../project.zig").Export;

/// Analyze and link each module in dependency order over the shared signature tables.
pub fn compile(allocator: std.mem.Allocator, backing: std.mem.Allocator, derived: Frame, selected: []const rx.ModuleSource, sources: []const frontend.project.Source, exports: []const Export, cache: *frontend.project.ParseCache, record: ?*@import("history.zig").History, arguments: *const Inputs) rx.HostError!Module.Value {
    const dependencies = derived.dependencies;
    const loaded = derived.loaded;

    var state = State.init(allocator, backing, dependencies, derived.signatures, derived.signature_indices, derived.types, loaded.project, derived.definitions) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return @errorCast(err);

        return .{ .diagnostic = .{ .path = dependencies.modules.items(.path)[dependencies.entry], .location = .{ .offset = 0, .line = 1, .column = 1 }, .code = "contract", .message = "source signatures cannot initialize the shared compilation context" } };
    };

    defer state.scratch.deinit();
    defer state.import_scratch.deinit();
    defer state.deinitTransient(state.backing);
    defer state.types.base_index.deinit(backing);

    var prov_refs: std.ArrayList([]const u8) = .empty;

    defer prov_refs.deinit(backing);

    for (loaded.modules) |mod| {
        for (mod.calls.items(.dispatch)) |disp_opt| if (disp_opt) |disp| if (disp.provider_ref) |pr| {
            try prov_refs.append(backing, pr);
        };
    }

    state.provided_refs = prov_refs.items;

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
        .ahead = .{ .bindings = .init(backing), .collect_scratch = .init(backing) },
        .output = &output,
    };

    defer transaction.ahead.deinit();

    transaction.execute() catch |err| switch (err) {
        error.OutOfMemory, error.InternalOverflow => return @errorCast(err),
        error.InvalidSourceGraph => return .{ .diagnostic = state.issue.? },
    };

    return .{ .contract = output };
}

fn maxRssMb() isize {
    if (@import("builtin").os.tag != .macos) return 0;

    var ru: std.c.rusage = undefined;

    return if (std.c.getrusage(0, &ru) == 0) @divTrunc(ru.maxrss, 1024 * 1024) else 0;
}

const RssPeak = struct {
    best_jump: isize = 0,
    best_max: isize = 0,
    best_tag: []const u8 = "-",
    path: []const u8 = "-",
    fn record(self: *RssPeak, before: isize, tag: []const u8, path: []const u8) void {
        const after = maxRssMb();
        const jump = after - before;

        if (jump > self.best_jump) self.* = .{ .best_jump = jump, .best_max = after, .best_tag = tag, .path = path };
    }
};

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
        const Request = entry.ValueInput;
        const OpenOptChild = @typeInfo(@FieldType(Request, "open")).optional.child;
        const OpenInput = zx.facade.DerefOne(OpenOptChild);
        const RowsField = @FieldType(OpenInput, "rows");
        const RowsInput = zx.facade.DerefOne(RowsField);
        const SourcesField = @FieldType(RowsInput, "sources");
        const BatchOptChild = @typeInfo(@FieldType(Request, "batch")).optional.child;
        const PrefetchOptChild = @typeInfo(@FieldType(Request, "prefetch")).optional.child;
        const DispatchOptChild = @typeInfo(@FieldType(Request, "dispatch")).optional.child;
        const PublishOptChild = @typeInfo(@FieldType(Request, "publish")).optional.child;
        const Publish = zx.facade.DerefOne(PublishOptChild);
        const EntryField = @FieldType(Publish, "entry");
        const ObservationsOptChild = @typeInfo(@FieldType(Publish, "observations")).optional.child;
        const Observations = zx.facade.DerefOne(ObservationsOptChild);
        const memory = @import("zx").memory;
        const state = self.state;
        const graph = &self.derived.dependencies;
        const batch_ends = memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(graph.batch_ends)));
        const order = memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(graph.order)));
        var scratch = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer scratch.deinit();

        var batch_scratch = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer batch_scratch.deinit();

        var dispatch_scratch = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

        defer dispatch_scratch.deinit();

        const temp = scratch.allocator();

        try @import("mixed/listeners.zig").ensureCompiled(state, self.cache, self.sources);

        const sources_val: zx.facade.DerefOne(SourcesField) = .{ .zx_count = graph.sources.zx_count, .rx_end = graph.sources.rx_end };
        const rows_val: RowsInput = .{ .order = zx.columns.pointer(@FieldType(RowsInput, "order"), &order), .sources = sources_val, .signatures = state.signature_indices };

        const open_val: OpenInput = .{
            .batch_ends = zx.columns.pointer(@FieldType(OpenInput, "batch_ends"), &batch_ends),
            .length = graph.order.len,
            .retain = self.keep_skipped,
            .rows = rows_val,
        };

        var cursor: BatchOptChild = (try stepMixed(entry, temp, "open", open_val)).cursor.?;
        const profiling = zx.profile.isEnabled();
        var peak: RssPeak = if (profiling) .{} else undefined;

        while (cursor.position < graph.order.len) {
            if (cursor.position == cursor.limit) {
                _ = batch_scratch.reset(.{ .retain_with_limit = 64 << 10 });
                cursor.prepared_positions = &.{};
                const batch_alloc = batch_scratch.allocator();
                const batch = try stepMixed(entry, batch_alloc, "batch", cursor);
                const window: Ahead.Window = .{ .first = @intCast(cursor.position), .end = @intCast(batch.end) };
                const before = if (profiling) maxRssMb() else null;
                const count = try self.ahead.analyze(state, self.cache, self.sources, self.derived.*, &self.reuse, window, self.arguments);

                if (before) |rss| peak.record(rss, "ahead", state.graph.modules.items(.path)[graph.order[window.first]]);

                std.debug.assert(count != 0 and count <= window.end - window.first);

                const prefetch_val: zx.facade.DerefOne(PrefetchOptChild) = .{ .cursor = cursor, .count = count, .positions = self.ahead.items.items(.position) };
                const prefetch_cursor = (try stepMixed(entry, batch_alloc, "prefetch", prefetch_val)).cursor.?;

                cursor.limit = prefetch_cursor.limit;
                cursor.end = prefetch_cursor.end;
                cursor.batch = prefetch_cursor.batch;
                cursor.prepared_positions = prefetch_cursor.prepared_positions;
                cursor.prepared_cursor = prefetch_cursor.prepared_cursor;
            }

            _ = dispatch_scratch.reset(.{ .retain_with_limit = 64 << 10 });

            const reused = try self.reuse.reuse(state, @intCast(cursor.position), @intCast(cursor.limit));
            const dispatch_val: zx.facade.DerefOne(DispatchOptChild) = .{ .cursor = cursor, .reused = reused };
            const step = try stepMixed(entry, dispatch_scratch.allocator(), "dispatch", dispatch_val);

            if (step.selection) |selection| {
                const index: usize = @intCast(selection.index);
                const prepared_row: ?usize = if (selection.prepared_row) |row| @intCast(row) else null;
                state.owner = index;

                const before = if (profiling and selection.action != .Skip) maxRssMb() else null;

                switch (selection.action) {
                    .Skip => {},
                    .MissingSignature => {
                        state.issue = .{ .path = state.graph.modules.items(.path)[index], .location = .{ .offset = 0, .line = 1, .column = 1 }, .code = "module", .message = "source module signature is missing" };

                        return error.InvalidSourceGraph;
                    },
                    .AnalyzeZX => try self.analyzeMixedZX(index, prepared_row),
                    .LowerRX => try self.lowerMixedRX(index, prepared_row),
                }

                if (before) |rss| peak.record(rss, if (selection.action == .AnalyzeZX) "zx" else "rx", state.graph.modules.items(.path)[index]);
                if (self.keep_skipped) try self.reuse.analyzed(state, index, @intCast(selection.position));
            }

            const next_cursor = step.cursor.?;

            cursor.position = next_cursor.position;
            cursor.prepared_cursor = next_cursor.prepared_cursor;
        }

        if (profiling) {
            const mb = 1024 * 1024;

            self.ahead.samplePeaks();
            zx.profile.mark("03e1_loop_done");

            std.debug.print("[profile] 03e_detail ahead_arenas={d}MB zx_scratch={d}MB chk_scratch={d}MB bindings={d}MB types={d} funcs={d} jump=+{d}MB({s}:{s}->{d}MB) top_zx={d}KB({s})\n", .{
                self.ahead.peak_arenas / mb, self.ahead.peak_zx_scratches / mb, self.ahead.peak_check_scratches / mb, self.ahead.peak_bindings / mb,
                state.types.items.count(),   state.functions.count(),           peak.best_jump,                       peak.best_tag,
                peak.path,                   peak.best_max,                       self.ahead.top_zx_bytes / 1024,       self.ahead.top_zx_path,
            });
        }

        self.ahead.releaseWindow();

        if (profiling) zx.profile.mark("03e2_ahead_released");
        if (self.cache.bulk_syntax) self.cache.releaseSyntax();
        if (profiling) zx.profile.mark("03e3_syntax_released");

        const publication = state.openEntry(self.output);
        var id = if (publication.loaded != null) state.finished.function(state.owner) else null;
        var observation_functions: memory.ListColumn = undefined;
        var observations_input: Observations = undefined;

        if (self.entry) |observed| {
            observation_functions = Metadata.functionRows(observed.calls);
            observations_input = .{ .functions = zx.columns.pointer(@FieldType(Observations, "functions"), @as(*const memory.ListColumn, &observation_functions)), .count = observed.calls.len };
        }

        const entry_val: zx.facade.DerefOne(EntryField) = .{
            .present = publication.loaded != null,
            .function = if (id) |function| @backingInt(function) else null,
            .natives = publication.table.externals,
            .rx = state.graph.sources.at(state.owner) == .rx,
            .has_exports = self.exports.len != 0,
            .has_members = if (publication.loaded) |loaded| loaded.members.len != 0 else false,
        };

        const publish_val: Publish = .{
            .entry = entry_val,
            .observations = if (self.entry != null) observations_input else null,
        };

        const published = try stepMixed(entry, temp, "publish", publish_val);
        const entry_outcome = published.entry.?;

        if (entry_outcome.message) |message| {
            return state.openEntry(self.output).reject(message);
        } else if (entry_outcome.function) |function| {
            const entry_id = if (entry_outcome.entry) |entry_fn| @as(?zx.ir.FunctionId, @fromBackingInt(entry_fn)) else null;

            try state.openEntry(self.output).installFunction(@fromBackingInt(function), @intCast(entry_outcome.visible), entry_id);
        } else {
            state.openEntry(self.output).installType(@intCast(entry_outcome.visible));
        }

        for (published.observations) |obs| try self.restoreObservations(@intCast(obs.first), @intCast(obs.end), obs.shared);

        if (self.entry) |observed| {
            if (observed.result) |*result| result.native_modules = state.native_modules.view().prefix(observed.natives);

            self.output.calls, self.output.result = .{ observed.calls, observed.result };
        }

        var exports_mut: []frontend.project.compiled.Export = &.{};

        if (self.exports.len != 0) {
            exports_mut = try collectExports(state, self.exports, self.derived.export_roots);
            self.output.exports = exports_mut;
        }

        const had_type_params = std.mem.indexOfScalar(u8, state.types.items.kinds.items, @backingInt(std.meta.Tag(zx.ir.Type).type_param)) != null;

        if (had_type_params) {
            const RootSlot = union(enum) {
                entry_id,
                export_fn: usize,
                export_member: struct { export_idx: usize, member_idx: usize },
                initializer: usize,
                listener_dispatch: usize,
                listener_defer: usize,
            };

            var extra_roots: std.ArrayList(u32) = .empty;
            var root_slots: std.ArrayList(RootSlot) = .empty;

            if (id) |function| {
                try extra_roots.append(temp, @backingInt(function));
                try root_slots.append(temp, .entry_id);
            }

            for (exports_mut, 0..) |item, eidx| {
                if (item.function) |function| {
                    try extra_roots.append(temp, @backingInt(function));
                    try root_slots.append(temp, .{ .export_fn = eidx });
                }

                for (item.members, 0..) |member, midx| if (member.id) |function| {
                    try extra_roots.append(temp, @backingInt(function));
                    try root_slots.append(temp, .{ .export_member = .{ .export_idx = eidx, .member_idx = midx } });
                };
            }

            for (state.initializers.items, 0..) |init, iidx| {
                try extra_roots.append(temp, @backingInt(init.function));
                try root_slots.append(temp, .{ .initializer = iidx });
            }

            for (state.listener_keys.items, 0..) |key, lidx| {
                const dispatcher = state.listener_dispatchers.get(key).?;

                try extra_roots.append(temp, @backingInt(dispatcher.dispatch_fn_id));
                try root_slots.append(temp, .{ .listener_dispatch = lidx });
                try extra_roots.append(temp, @backingInt(dispatcher.defer_fn_id));
                try root_slots.append(temp, .{ .listener_defer = lidx });
            }

            var rx_call_indices: std.ArrayList(usize) = .empty;
            var rx_call_fns: std.ArrayList(u32) = .empty;
            var rx_call_inputs: std.ArrayList(u32) = .empty;
            var rx_call_outputs: std.ArrayList(u32) = .empty;

            if (self.entry) |observed| {
                for (observed.calls, 0..) |call, call_idx| {
                    const fn_id = call.function_id orelse continue;

                    try rx_call_indices.append(temp, call_idx);
                    try rx_call_fns.append(temp, @backingInt(fn_id));
                    try rx_call_inputs.append(temp, @backingInt(call.callee.input_type));
                    try rx_call_outputs.append(temp, @backingInt(call.callee.output_type));
                }
            }

            const prev_types = state.types.items.count();

            if (try frontend.project.monomorphize.runMixed(
                state.allocator,
                state.scratch.child_allocator,
                &state.types.items,
                &state.functions,
                &self.output.program,
                &self.output.entry_function,
                extra_roots.items,
                rx_call_fns.items,
                rx_call_inputs.items,
                rx_call_outputs.items,
            )) |diag| {
                state.issue = .{
                    .path = state.graph.modules.items(.path)[state.graph.entry],
                    .location = .{ .offset = 0, .line = 1, .column = 1 },
                    .code = @tagName(diag.code),
                    .message = diag.message,
                };

                return error.InvalidSourceGraph;
            }

            if (state.types.items.count() > prev_types) state.noteTypesAppended();

            const all_types = state.types.items.view();
            const all_functions = state.functions.view();
            self.output.program.types = all_types;
            self.output.types = all_types;
            self.output.program.functions = all_functions;

            if (self.entry) |observed| {
                const natives = state.native_modules.view().prefix(observed.natives);

                for (rx_call_indices.items, rx_call_fns.items) |call_idx, new_fn_id| {
                    const call = &observed.calls[call_idx];

                    if (new_fn_id != @backingInt(call.function_id.?)) {
                        call.function_id = @fromBackingInt(new_fn_id);
                        call.callee = try State.programView(state.allocator, state.functions.at(new_fn_id), @fromBackingInt(new_fn_id), all_functions, all_types, natives);
                        call.callee_suffix = null;
                    }
                }

                for (observed.calls) |*call| {
                    call.callee.types = all_types;
                    call.argument.types = all_types;
                    call.callee.functions = all_functions;
                }

                if (observed.result) |*result| result.types = all_types;

                self.output.calls, self.output.result = .{ observed.calls, observed.result };
            }

            const cloned_members = try temp.alloc(?[]frontend.project.FunctionImport, exports_mut.len);

            @memset(cloned_members, null);

            for (root_slots.items, extra_roots.items) |slot, new_id| switch (slot) {
                .entry_id => id = @fromBackingInt(new_id),
                .export_fn => |eidx| exports_mut[eidx].function = @fromBackingInt(new_id),
                .export_member => |em| {
                    const orig_id = @backingInt(exports_mut[em.export_idx].members[em.member_idx].id.?);

                    if (new_id != orig_id) {
                        const mutable = cloned_members[em.export_idx] orelse blk: {
                            const duped = try state.allocator.dupe(frontend.project.FunctionImport, exports_mut[em.export_idx].members);
                            cloned_members[em.export_idx] = duped;
                            exports_mut[em.export_idx].members = duped;

                            break :blk duped;
                        };

                        mutable[em.member_idx].id = @fromBackingInt(new_id);
                    }
                },
                .initializer => |iidx| state.initializers.items[iidx].function = @fromBackingInt(new_id),
                .listener_dispatch => |lidx| {
                    const key = state.listener_keys.items[lidx];
                    var dispatcher = state.listener_dispatchers.get(key).?;

                    if (@backingInt(dispatcher.dispatch_fn_id) != new_id) {
                        dispatcher.dispatch_fn_id = @fromBackingInt(new_id);

                        try state.listener_dispatchers.put(state.backing, key, dispatcher);
                    }
                },
                .listener_defer => |lidx| {
                    const key = state.listener_keys.items[lidx];
                    var dispatcher = state.listener_dispatchers.get(key).?;

                    if (@backingInt(dispatcher.defer_fn_id) != new_id) {
                        dispatcher.defer_fn_id = @fromBackingInt(new_id);

                        try state.listener_dispatchers.put(state.backing, key, dispatcher);
                    }
                },
            };

            if (self.exports.len != 0) self.output.exports = exports_mut;

            if (state.graph.sources.at(state.owner) == .rx) {
                var own_reporter: zx.Reporter = .{};

                const refreshed_own = frontend.analyzeOwnershipWithSuffix(state.allocator, self.output.program, .{}, &own_reporter) catch |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;

                    const diag = own_reporter.diagnostic.?;

                    state.issue = .{
                        .path = state.graph.modules.items(.path)[state.graph.entry],
                        .location = .{ .offset = 0, .line = 1, .column = 1 },
                        .code = @tagName(diag.code),
                        .message = diag.message,
                    };

                    return error.InvalidSourceGraph;
                };

                self.output.program.output_ownership = refreshed_own;

                if (id) |entry_id| {
                    const eidx: usize = @intCast(@backingInt(entry_id));

                    if (eidx < state.functions.ownership.items.len) {
                        state.functions.ownership.items[eidx] = @fromBackingInt(@intCast(@backingInt(refreshed_own)));
                    }
                }
            }
        }

        var roots: std.ArrayList(u32) = .empty;

        if (id) |function| try roots.append(temp, @backingInt(function));
        if (self.output.entry_function) |function| try roots.append(temp, @backingInt(function));

        for (self.output.exports) |item| {
            if (item.function) |function| try roots.append(temp, @backingInt(function));
            for (item.members) |member| if (member.id) |function| try roots.append(temp, @backingInt(function));
        }

        for (state.initializers.items) |init| try roots.append(temp, @backingInt(init.function));

        for (state.listener_keys.items) |key| {
            const dispatcher = state.listener_dispatchers.get(key).?;

            try roots.appendSlice(temp, &.{ @backingInt(dispatcher.dispatch_fn_id), @backingInt(dispatcher.defer_fn_id) });
        }

        if (state.graph.entry < state.graph.sources.zx_count) {
            for (state.definitions) |def| {
                for (def.refs) |rf| {
                    if (rf.has_global_init) continue;

                    for (self.output.program.stores.paths) |spath| {
                        if (std.mem.eql(u8, spath, rf.identity)) {
                            const msg = try std.fmt.allocPrint(state.allocator, "scoped ref '{s}' requires an enclosing <Provider ref=\"...\">", .{rf.name});
                            state.issue = .{ .path = state.graph.modules.items(.path)[state.graph.entry], .location = .{ .offset = 0, .line = 1, .column = 1 }, .code = "capability", .message = msg };

                            return error.InvalidSourceGraph;
                        }
                    }
                }
            }
        }

        if (try frontend.project.capability_firewall.check(state.allocator, state.scratch.child_allocator, state.functions.view(), state.types.items.view(), state.native_modules.view(), &self.output.program, roots.items, state.options.package_scopes)) |violation| {
            state.issue = .{ .path = violation.path, .location = .{ .offset = 0, .line = 1, .column = 1 }, .code = "capability", .message = violation.message };

            return error.InvalidSourceGraph;
        }

        self.output.local_refs = try state.local_refs.toOwnedSlice(state.allocator);
        self.output.local_states = try state.local_states.toOwnedSlice(state.allocator);
        self.output.provider_bindings = try state.provider_bindings.toOwnedSlice(state.allocator);

        if (self.keep_skipped) self.reuse.finish(state, self.selected, self.sources);
    }
    fn stepMixed(comptime entry: type, allocator: std.mem.Allocator, comptime field: []const u8, value: @FieldType(entry.ValueInput, field)) Error!entry.ValueOutput {
        var req: entry.ValueInput = .{ .open = null, .batch = null, .prefetch = null, .dispatch = null, .publish = null };

        @field(req, field) = value;

        return entry.executeCanonical(allocator, req) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };
    }
    fn analyzeMixedZX(self: *Transaction, index: usize, prepared_row: ?usize) Error!void {
        if (try self.ahead.publishZX(self.state, prepared_row, index)) return;
        if (self.state.finished.present[index]) return;
        try Zx.compile(self.state, self.cache, self.sources, index, null, self.state.finished.destination(index));
    }
    fn lowerMixedRX(self: *Transaction, index: usize, prepared_row: ?usize) Error!void {
        if (self.ahead.acceptedRX(self.state, prepared_row)) |row| {
            if (try self.ahead.linkRX(self.state, row, index)) |metadata| self.entry = metadata;

            return;
        }

        const preparation: Ahead.Preparation = .{
            .ahead = &self.ahead,
            .state = self.state,
            .cache = self.cache,
            .sources = self.sources,
            .derived = self.derived.*,
            .arguments = self.arguments,
        };

        if (try preparation.compileFlow(index)) |entry| self.entry = entry;
    }
    fn restoreObservations(self: *Transaction, first: usize, end: usize, shared: ?bool) std.mem.Allocator.Error!void {
        const observed = self.entry.?;
        const state = self.state;
        const functions = state.functions.view().prefix(observed.functions);
        const natives = state.native_modules.view().prefix(observed.natives);
        const initializers = state.initializers.items[0..observed.initializers];

        for (observed.calls[first..end]) |*call| {
            if (shared orelse (call.callee.functions.count() == 0)) {
                call.callee.functions = if (call.callee_suffix) |tail| try frontend.project.artifact.function_table.join(state.allocator, functions, tail.*) else functions;
                call.callee_suffix = null;
            }

            call.callee.native_modules, call.argument.native_modules = .{ natives, natives };

            if (call.function_id != null) call.store_initializers = initializers;
        }
    }
};

fn collectExports(state: *State, requested: []const Export, roots: []const usize) State.Error![]frontend.project.compiled.Export {
    if (requested.len == 0) return &.{};
    if (!state.scratch.reset(.{ .retain_with_limit = 256 << 10 })) return error.OutOfMemory;

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedExports", "rx_mixed_exports");
    const names = zx.memory.borrowTextColumn("name", requested);
    const rows = zx.memory.borrowReadColumn(usize, "value", std.mem.bytesAsSlice(History.Word, std.mem.sliceAsBytes(roots)));

    const plan = rule.executeCanonical(state.scratch.allocator(), .{ .roots = zx.columns.pointer(@FieldType(rule.ValueInput, "roots"), &rows), .compiled = state.finished.present, .names = zx.columns.pointer(@FieldType(rule.ValueInput, "names"), &names) }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    const count: usize = @intCast(plan.count);
    const result = try state.allocator.alloc(frontend.project.compiled.Export, requested.len);

    for (requested[0..count], roots[0..count], result[0..count]) |exported, root, *item| {
        const loaded = state.finished.getAssumePresent(root);

        item.* = .{
            .name = try state.allocator.dupe(u8, exported.name),
            .path = try state.allocator.dupe(u8, exported.path),
            .function = state.finished.function(root),
            .types = loaded.exports,
            .constants = loaded.constant_exports,
            .members = loaded.members,
        };
    }

    if (plan.message) |message| return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, message);

    return result;
}

pub const Body = struct {
    const Finished = State.Finished;
    const SourceLink = frontend.project.artifact.source_link;
    const Boundary = struct { functions: usize, types: usize };

    pub fn accept(state: *const State, original_native_modules: usize, original_initializers: usize, original_functions: usize, lowered_functions: ?usize) bool {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxMixedBodyAccept", "rx_mixed_body_accept");
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const input: rule.ValueInput = .{
            .native_modules = state.native_modules.count(),
            .original_native_modules = original_native_modules,
            .initializers = state.initializers.items.len,
            .original_initializers = original_initializers,
            .functions = if (lowered_functions != null) state.functions.count() else original_functions,
            .original_functions = original_functions,
            .lowered_functions = lowered_functions,
        };

        return zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch unreachable;
    }
    pub fn publishFlow(state: *State, index: usize, options: *const Compilation.Options, body: Compilation.Body) State.Error!?*Metadata {
        const lowered = &body.lowered;

        try link(state, &.{
            .program = lowered.program,
            .type_suffix = body.type_suffix,
            .function_suffix = if (lowered.function_suffix.count() == 0) null else lowered.function_suffix,
            .nominal_types = body.nominal_types,
            .store_initializers = lowered.store_initializers,
        }, .{ .functions = options.shared_functions.count(), .types = body.base_types }, options.module.node.location, state.finished.destination(index));

        if (options.required_contexts.len != 0) {
            if (state.finished.function(index)) |fn_id| {
                const void_id = @backingInt(frontend.types.scalarId(.void));
                const orig_in = options.orig_input_type orelse options.input_type;
                const orig_void = @backingInt(orig_in) == void_id;
                const wrap_kind: State.ContextWrapKind = if (orig_void and options.required_contexts.len == 1) .direct_wrap else .tuple_wrap;

                try state.fn_contexts.put(state.backing, @backingInt(fn_id), options.required_contexts);

                try state.fn_context_meta.put(state.backing, @backingInt(fn_id), .{
                    .orig_input = orig_in,
                    .wrap_kind = wrap_kind,
                });
            }
        }

        return body.metadata;
    }
    pub fn link(state: *State, body: *const SourceLink.Input, prepared: Boundary, flow_location: ?rx.ast.Location, destination: Finished.Destination) State.Error!void {
        const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedBodyLink", "rx_mixed_body_link");
        const BoundaryField = @FieldType(rule.ValueInput, "boundary");
        const BoundaryPayload = zx.facade.DerefOne(BoundaryField);
        const PreparedField = @FieldType(BoundaryPayload, "prepared");
        const CurrentField = @FieldType(BoundaryPayload, "current");
        const prepared_val: zx.facade.DerefOne(PreparedField) = .{ .functions = prepared.functions, .types = prepared.types };
        const current_val: zx.facade.DerefOne(CurrentField) = .{ .functions = state.functions.count(), .types = state.types.items.count() };

        const boundary_val: BoundaryPayload = .{
            .prepared = prepared_val,
            .current = current_val,
            .body_functions = body.program.functions.count(),
        };

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const plan = rule.executeCanonical(scratch.allocator(), .{
            .source = flow_location == null,
            .boundary = boundary_val,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        const publication: SourceLink.Body = .{ .input = body, .destination = state.destination(), .output = destination.value, .prefix = prepared.functions, .verified = state.verified, .shared_initializers = state.initializers.items };
        const initializers = if (plan.share_initializers) publication.shared_initializers else body.store_initializers;

        state.verified = try publication.link(plan.replace_prefix, if (plan.prefix) |prefix| @intCast(prefix) else null, initializers) orelse return state.fail(flow_location orelse .{ .offset = 0, .line = 1, .column = 1 }, plan.message);

        if (destination.present) |cell| cell.* = true;
    }
};
