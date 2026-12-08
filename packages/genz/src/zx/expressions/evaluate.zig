const std = @import("std");
const publication = @import("../construction/publication.zig");
const AstWriterStorage = publication.Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Iteration = @import("../iteration_value/root.zig");
const regular_entry = zx.facade.Operation(@import("generated_execution_genz_heavy_facade"), "LowerParallel", "lower_parallel");
const buffered_entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerBuffered", "lower_buffered");
const ValueMode = zx.facade.DerefOptionalField(regular_entry.Input, "value_mode");
const Probe = @import("../expression_map.zig").Probe;
pub const TransformVal = @typeInfo(@FieldType(zx.facade.DerefOne(regular_entry.Input), "transform")).optional.child;
pub const TransformPass = struct { input: TransformVal, worker: ?*Lower = null };
pub const Api = @import("execution_abi").layouts.@"zig:lowering_host";
const TaskSource = @FieldType(zx.facade.DerefOptionalField(zx.facade.DerefOne(regular_entry.Input), "task_start"), "source");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const CallIn = zx.facade.DerefOptionalField(zx.facade.DerefOne(regular_entry.Input), "call");

pub const CallMode = struct { borrowed: bool = false, pointer: ?bool = null, local: ?zx.facade.DerefOptionalField(CallIn, "local") = null, op: ?zx.facade.DerefOptionalField(CallIn, "operation") = null };

const Mode = struct {
    collection_layout: ?node.ExpressionId = null,
    collection_removed: bool = false,
    union_layout: bool = false,
    object_layout: bool = false,
    value_mode: ?ValueMode = null,
    match_layout: ?bool = null,
    transform: ?*const TransformPass = null,
    scope_layout: bool = false,
    scope_iteration: bool = false,
    task_start: ?*const TaskSource = null,
    call: ?CallMode = null,
    materialize: ?struct { evaluation: ?[]const ir.ExprId = null } = null,
};

const Outcome = union(enum) {
    ready: node.ExpressionId,
    regular: Probe,
    term: struct { operation: Api.LowerTerm, id: ir.ExprId },
    task_started: @typeInfo(@FieldType(regular_entry.ValueOutput, "task_started")).optional.child,
    converted: ?Ast.StateConversion,
};

pub fn lower(self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe) Lower.Error!node.ExpressionId {
    const expr_kind = self.program.expressions.kinds[@backingInt(id)];

    if (expr_kind == .Map) return emitMapLiteral(self, id);

    if (expr_kind == .Length) {
        const len_target = self.program.expression(id).value.length;
        const target_kind = self.program.types.get(self.program.expression(len_target).type_id);

        if (target_kind == .map or target_kind == .set) return emitMapOp(self, id, null, len_target);
    }

    if (expr_kind == .ListOperation) {
        const op_val = self.program.expression(id).value.list_operation;
        const op_kind = op_val.kind;

        switch (op_kind) {
            .map_get, .map_has, .map_set, .map_delete, .set_add, .set_has, .set_delete => return emitMapOp(self, id, op_val, op_val.target),
            else => {},
        }
    }

    if (active == null) {
        if (self.string_appends) |appends| {
            if (self.program.expressions.kinds[@backingInt(id)] == .Template) {
                if (appends.findMatch(@backingInt(id))) |found| return emitStringAppend(self, id, found.active, found.entry);
            }
        }
    }

    var outcome = if (active) |context|
        try evaluate(buffered_entry, self, id, context, probe, .{})
    else
        try evaluate(regular_entry, self, id, null, probe, .{});

    if (outcome == .regular) {
        if (self.cache.read(id, self.cache_reads, outcome.regular)) |expression| return expression;

        outcome = try evaluate(regular_entry, self, id, null, .{}, .{});
    }

    return switch (outcome) {
        .ready => |expression| expression,
        .term => |term| Terms.term(self, term.id, term.operation),
        .regular, .task_started, .converted => unreachable,
    };
}

fn refreshViews(self: *Lower, input: anytype, state_view: anytype, stack_view: anytype, cache_view: anytype) void {
    const Req = std.meta.Child(@TypeOf(input));

    if (@TypeOf(state_view) != @TypeOf(null)) {
        state_view.* = self.state_symbols.view(std.meta.Child(@TypeOf(state_view)));

        if (@hasField(Req, "references")) input.references.state = state_view.*;
    }

    if (@TypeOf(stack_view) != @TypeOf(null)) {
        stack_view.* = self.stack_symbols.view(std.meta.Child(@TypeOf(stack_view)));

        if (@hasField(Req, "references")) input.references.stack = stack_view.*;
    }

    if (@TypeOf(cache_view) != @TypeOf(null)) {
        cache_view.* = self.cache.view(std.meta.Child(@TypeOf(cache_view)));

        if (@hasField(Req, "splice")) input.splice.regular = cache_view.*;
    }
}

fn runResume(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *zx.facade.DerefOne(entry.Input), state_view: anytype, stack_view: anytype, cache_view: anytype, sort_worker: ?*Lower, active: ?*Iteration, guard: anytype, incoming_loop: ?u32) Lower.Error!entry.ValueOutput {
    const Req = zx.facade.DerefOne(entry.Input);
    const Resume = zx.facade.DerefOptionalField(Req, "resume");
    const Receipt = zx.facade.DerefField(Resume, "receipt");
    const HostReply = zx.facade.DerefOptionalField(Resume, "action");
    const TaskBody = zx.facade.DerefField(HostReply, "TaskBody");
    var receipts: [2]Receipt = undefined;
    var slot: usize = 0;
    var action_reply: ?HostReply = null;
    var outcome = entry.executeCanonical(allocator, input.*) catch |err| return publication.failure(err);

    while (outcome.work != null or outcome.action != null) {
        if (outcome.used_symbol) |sym| self.used[sym] = true;

        action_reply = null;

        if (outcome.work) |work| {
            const fwd = outcome.forward_loop_state orelse false;

            if (fwd) self.loop_state_symbol = incoming_loop;

            defer if (fwd) {
                self.loop_state_symbol = null;
            };

            receipts[slot] = try @import("requests.zig").resolve(self, allocator, work, Receipt);
        } else if (outcome.action) |act| switch (act) {
            .Continue => action_reply = .Continue,
            .TransformScope => |members| self.state_symbols.current().* = @import("../members.zig").fromSlices(members.count, members.keys, members.buckets),
            .SortWorker => |sw| {
                const res = try @import("../functions/scope.zig").runSortWorker(self, sort_worker.?, sw, @FieldType(TaskBody, "state"));

                action_reply = .{ .SortBody = .{ .value = res.value, .state = res.state } };
            },
            .TaskWorker => |tw| {
                const res = try @import("requests.zig").runTaskWorker(self, allocator, tw, @FieldType(TaskBody, "state"));

                action_reply = .{ .TaskBody = .{ .value = res.value, .state = res.state } };
            },
            .ScopeSetup => |setup| {
                try guard.enter(self, allocator, setup);

                action_reply = .Continue;
            },
            .ScopeLocals => |locals| {
                try active.?.symbols.addMany(self.allocator, @ptrCast(locals));

                action_reply = .Continue;
            },
        };

        refreshViews(self, input, state_view, stack_view, cache_view);

        const resumed: Resume = .{ .state = zx.facade.ref(@FieldType(Resume, "state"), &outcome), .receipt = zx.facade.ref(@FieldType(Resume, "receipt"), &receipts[slot]), .action = if (action_reply) |*act| zx.facade.ref(@FieldType(Resume, "action"), act) else null };
        input.@"resume" = zx.facade.ref(@FieldType(Req, "resume"), &resumed);

        outcome = entry.executeCanonical(allocator, input.*) catch |err| return publication.failure(err);
        slot ^= 1;
    }

    return outcome;
}

pub fn runExchange(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *zx.facade.DerefOne(entry.Input), initial: ?entry.ValueOutput) Lower.Error!entry.ValueOutput {
    return runExchangeWithViews(entry, self, allocator, input, initial, null, null, null, null);
}

fn runExchangeWithViews(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *zx.facade.DerefOne(entry.Input), initial: ?entry.ValueOutput, state_view: anytype, stack_view: anytype, cache_view: anytype, active: ?*Iteration) Lower.Error!entry.ValueOutput {
    const Req = zx.facade.DerefOne(entry.Input);
    const Receipt = zx.facade.DerefOptionalField(Req, "receipt");
    var output = initial orelse entry.executeCanonical(allocator, input.*) catch |err| return publication.failure(err);

    while (output.work) |work| {
        const id: ir.ExprId = @fromBackingInt(work.child);
        const layout = if (@hasField(zx.facade.DerefOne(@TypeOf(work)), "layout")) work.layout else false;
        const allow_pointer = if (@hasField(zx.facade.DerefOne(@TypeOf(work)), "allow_pointer")) work.allow_pointer orelse false else false;
        var prior: ?u64 = null;

        const resolved: node.ExpressionId = if (@hasField(zx.facade.DerefOne(@TypeOf(work)), "observe") and work.observe != null) blk: {
            const obs = work.observe.?;

            prior = try active.?.cache.observe(self.allocator, @fromBackingInt(obs.key), @fromBackingInt(obs.reference), active.?.reads);

            break :blk @fromBackingInt(0);
        } else if (layout) try value(self, id) else blk: {
            const previous_pointer = self.allow_borrowed_pointer;
            self.allow_borrowed_pointer = allow_pointer;
            defer self.allow_borrowed_pointer = previous_pointer;

            break :blk try self.expr(id);
        };

        refreshViews(self, input, state_view, stack_view, cache_view);

        var rec: Receipt = if (@hasField(Receipt, "prior")) .{ .work = work, .value = @backingInt(resolved), .prior = prior } else .{ .work = work, .value = @backingInt(resolved) };

        input.receipt = zx.facade.ref(@FieldType(Req, "receipt"), &rec);
        output = entry.executeCanonical(allocator, input.*) catch |err| return publication.failure(err);
    }

    return output;
}

fn evaluate(comptime entry: type, self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe, mode: Mode) Lower.Error!Outcome {
    const allow_pointer = self.allow_borrowed_pointer;

    self.allow_borrowed_pointer = false;
    defer self.allow_borrowed_pointer = allow_pointer;

    const Input = zx.facade.DerefOne(entry.Input);
    const References = zx.facade.DerefField(Input, "references");
    const Member = zx.facade.DerefField(References, "stack");
    const Splice = zx.facade.DerefField(Input, "splice");
    const ActiveCache = zx.facade.DerefOptionalField(Splice, "iteration");
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    const types = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), self.program.types);
    var regular_cache = self.cache.view(zx.facade.DerefField(Splice, "regular"));
    var iter_cache = if (self.iteration_value) |context| context.cache.view(ActiveCache) else undefined;
    var stack_view = self.stack_symbols.view(Member);
    var state_view = self.state_symbols.view(Member);

    const references: References = .{
        .names = self.names,
        .stack = zx.facade.ref(@FieldType(References, "stack"), &stack_view),
        .state = zx.facade.ref(@FieldType(References, "state"), &state_view),
        .active = self.state_active,
        .public_value_output = self.public_value_output,
        .thread = self.thread_state,
        .borrow_input = self.borrow_input,
        .borrowed_symbols = self.borrowed_symbols,
        .allow_pointer = allow_pointer,
    };

    const splice: Splice = .{
        .regular = zx.facade.ref(@FieldType(Splice, "regular"), &regular_cache),
        .iteration = if (self.iteration_value != null) zx.facade.ref(@FieldType(Splice, "iteration"), &iter_cache) else null,
    };

    const expressions = zx.columns.borrow(zx.facade.DerefField(Input, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions));

    var input: Input = undefined;

    input.frame = @ptrCast(self);
    input.writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer);
    input.references = zx.facade.ref(@FieldType(Input, "references"), &references);
    input.splice = zx.facade.ref(@FieldType(Input, "splice"), &splice);
    input.types = zx.facade.ref(@FieldType(Input, "types"), &types);
    input.id = @backingInt(id);
    input.expressions = zx.facade.ref(@FieldType(Input, "expressions"), &expressions);

    const mark = self.expr_scratch.checkpoint();

    defer if ((mark.chunk == null or mark.chunk == self.expr_scratch.first) and mark.end == 0) {
        self.expr_scratch.reset(256 << 10);
    } else if (self.expr_scratch.queryCapacity() > (512 << 10)) {
        self.expr_scratch.rewind(mark);
    } else {
        self.expr_scratch.rewindRetainingCapacity(mark);
    };

    const allocator = self.expr_scratch.allocator();

    if (comptime entry == buffered_entry) {
        const context = active.?;
        const Buffered = zx.facade.DerefField(Input, "buffered");
        const buf_symbols = context.symbols.view(zx.facade.DerefField(Buffered, "symbols"));
        const buf_probe = probe.view(zx.facade.DerefField(Buffered, "probe"));

        const buffered: Buffered = .{
            .layouts = zx.columns.slice(@FieldType(Buffered, "layouts"), self.layout_types),
            .inline_lists = context.inline_lists,
            .symbols = zx.facade.ref(@FieldType(Buffered, "symbols"), &buf_symbols),
            .probe = zx.facade.ref(@FieldType(Buffered, "probe"), &buf_probe),
            .argument_id = if (context.argument) |a| @backingInt(a.id) else null,
            .argument_value = if (context.argument) |a| @backingInt(a.value) else null,
            .store_backed = self.placement.store_backed,
            .proven_bounds = self.placement.proven_bounds,
            .reads = context.reads,
        };

        const row = self.program.expression(id);
        const is_obj = row.value == .object;
        const eval_keys = if (is_obj) row.value.object.evaluation else &.{};
        const saved_iter = if (is_obj) try context.cache.snapshot(allocator, eval_keys) else &.{};

        defer if (is_obj) context.cache.restore(self.allocator, eval_keys, saved_iter);

        input.buffered = zx.facade.ref(@FieldType(Input, "buffered"), &buffered);
        input.cache = splice.iteration.?;
        input.value_functions = self.value_functions;
        input.receipt = null;
        input.condition = null;
        input.unpacked = null;
        input.call_resolved = null;

        var output = try runExchangeWithViews(entry, self, allocator, &input, null, &state_view, &stack_view, &regular_cache, context);

        if (output.request) |request| {
            if (request.regular) |prior| return .{ .regular = .{ .checked = prior.checked, .value = prior.value } };
            if (request.term) |term| return .{ .term = .{ .operation = term.operation, .id = @fromBackingInt(term.id) } };

            var call_res: zx.facade.DerefOptionalField(Input, "call_resolved") = undefined;

            if (request.call) |prepared| {
                const resolved_val = try context.callWithArgument(id, prepared);

                call_res = .{ .prepared = prepared, .result = @backingInt(resolved_val) };
                input.call_resolved = zx.facade.ref(@FieldType(Input, "call_resolved"), &call_res);
            } else if (request.branches) |b| {
                const cond: zx.facade.DerefOptionalField(Input, "condition") = .{ .condition = @backingInt(try self.expr(@fromBackingInt(b.@"test"))), .yes = @backingInt(try self.expr(@fromBackingInt(b.yes))), .no = @backingInt(try self.expr(@fromBackingInt(b.no))) };

                input.condition = zx.facade.ref(@FieldType(Input, "condition"), &cond);
            } else {
                const prior = request.unpack.?;

                input.unpacked = @backingInt(try self.regularWithCache(id, .{ .checked = prior.checked, .value = prior.value }));
            }

            refreshViews(self, &input, &state_view, &stack_view, &regular_cache);

            iter_cache = context.cache.view(ActiveCache);
            input.cache = iter_cache;
            output = entry.executeCanonical(allocator, input) catch |err| return publication.failure(err);
        }

        const ready = output.ready.?;

        if (ready.declarations) |span| try context.declarations.append(publication.unpackSpan(span));

        if (ready.reused) {
            if (context.reads.len == 0) {
                context.reads = try self.workspace.alloc(u64, self.program.expressions.count());

                @memset(context.reads, 0);
            }

            context.reads[@backingInt(id)] += 1;
        }

        if (ready.used_symbol) |symbol| self.used[symbol] = true;

        return .{ .ready = @fromBackingInt(ready.expression) };
    } else {
        const row = self.program.expression(id);
        const is_object = mode.value_mode == null and mode.match_layout == null and mode.call == null and mode.materialize == null and mode.task_start == null and row.value == .object;
        const eval_keys = if (is_object) row.value.object.evaluation else &.{};
        const saved_cache = if (is_object) try self.cache.snapshot(allocator, eval_keys) else &.{};

        defer if (is_object) self.cache.restore(self.allocator, eval_keys, saved_cache);

        const match_subject = if (mode.match_layout != null) row.value.match_expr.subject else null;
        const previous_match = if (match_subject) |key| self.cache.get(key) else null;

        defer if (match_subject) |key| {
            if (self.cache.get(key) != previous_match) self.cache.restoreEntry(self.allocator, key, previous_match);
        };

        const allow_thread_return = self.thread_return;

        if (is_object) self.thread_return = false;

        defer self.thread_return = allow_thread_return;

        const Store = zx.facade.DerefField(Input, "store");
        const Projection = zx.facade.DerefField(Input, "projection");
        const Update = zx.facade.DerefField(Input, "update");
        const ObjectOpt = zx.facade.DerefField(Input, "object");
        const Conversion = @import("../state_value/conversion.zig").Emission;
        var conversion_types: Conversion.Types = undefined;
        var conversion_tables: Conversion.Tables = undefined;
        const conversion = Conversion.borrowSource(self, &writer, &conversion_types, &conversion_tables);
        const CollectionLoop = zx.facade.DerefOptionalField(Input, "collection_loop");
        const CapVal: zx.facade.DerefOptionalField(CollectionLoop, "capacity") = if (self.loop_fields) |f| (if (f.capacity) |limit| .{ .operation = limit.operation, .source = limit.source } else undefined) else undefined;
        const has_cap = if (self.loop_fields) |f| f.capacity != null else false;
        const collection_loop: CollectionLoop = if (self.loop_fields) |f| .{ .type_id = f.type_id, .seed = f.seed, .capacity = if (has_cap) zx.facade.ref(@FieldType(CollectionLoop, "capacity"), &CapVal) else null } else undefined;
        const store_val: Store = .{ .queries = zx.columns.slice(@FieldType(Store, "queries"), self.state_plan.queries), .active = self.state_active, .count = self.program.stores.count(), .mode = zx.columns.view(@FieldType(Store, "mode"), self.program.store_mode), .ephemeral_getters = self.placement.ephemeral_getters };
        const loop_fields_val: zx.facade.DerefOptionalField(Projection, "loop_fields") = if (self.loop_fields) |f| .{ .states = f.states, .borrowed = f.borrowed } else undefined;
        const projection_val: Projection = .{ .field_names = self.program.types.field_names, .selected = self.state_plan.selected, .unboxed = self.state_plan.unboxed, .element_storage = self.state_plan.element_storage, .value_functions = self.value_functions, .flags = std.mem.sliceAsBytes(self.plan.flags), .iteration = self.iteration_value != null, .proven_bounds = self.placement.proven_bounds, .loop_fields = if (self.loop_fields != null) zx.facade.ref(@FieldType(Projection, "loop_fields"), &loop_fields_val) else null };

        input.conversion = zx.columns.pointer(@FieldType(Input, "conversion"), &conversion);
        input.store = zx.facade.ref(@FieldType(Input, "store"), &store_val);
        input.projection = zx.facade.ref(@FieldType(Input, "projection"), &projection_val);

        const FunctionsView = zx.facade.DerefField(Input, "functions");
        const FunctionsExtField = @FieldType(FunctionsView, "external");
        var functions_view: FunctionsView = undefined;
        var functions_ext: zx.facade.DerefOne(FunctionsExtField) = undefined;

        ir.FunctionTable.bind(FunctionsView, &functions_view, &functions_ext, &self.program.functions);

        const update_val: Update = .{ .first = self.plan.slot_first, .transfers = self.plan.transfers, .store_backed = self.placement.store_backed, .deferred_lists = self.deferred_lists, .iteration = self.iteration_value != null or self.loop_fields != null, .may_grow = self.may_grow, .shared = self.shared_types };
        const object_val: ObjectOpt = .{ .layout_only = mode.object_layout, .thread_return = allow_thread_return, .projection_layout = if (self.loop_fields) |f| f.layout else null, .symbol_types = self.program.symbols.types, .borrowed = self.state_plan.borrowed, .cache_reads = self.cache_reads };

        input.functions = zx.facade.ref(@FieldType(Input, "functions"), &functions_view);
        input.native_names = self.program.native_modules.import_names;
        input.update = zx.facade.ref(@FieldType(Input, "update"), &update_val);
        input.collection_loop = if (self.loop_fields != null) zx.facade.ref(@FieldType(Input, "collection_loop"), &collection_loop) else null;
        input.collection_layout = if (mode.collection_layout) |target| @backingInt(target) else null;
        input.collection_removed = mode.collection_removed;
        input.union_layout = mode.union_layout;
        input.named = self.type_names != null;
        input.comparisons = @ptrCast(self.comparisons.items);
        input.object = zx.facade.ref(@FieldType(Input, "object"), &object_val);
        input.value_mode = mode.value_mode;
        input.match_layout = mode.match_layout;
        input.transform = if (mode.transform) |t| zx.facade.ref(@FieldType(Input, "transform"), &t.input) else null;

        const is_scope = mode.value_mode == null and mode.match_layout == null and mode.call == null and mode.materialize == null and mode.task_start == null and row.value == .scope;
        const incoming_loop = if (is_scope) self.loop_state_symbol else null;

        if (is_scope) self.loop_state_symbol = null;

        const HostAction = zx.facade.DerefOptionalField(@FieldType(zx.facade.DerefOptionalField(Input, "resume"), "state"), "action");
        var scope_guard: @import("../functions/context.zig").ScopeGuard(@FieldType(HostAction, "ScopeSetup")) = .{};

        defer scope_guard.restore(self);

        const iter_mark = if (mode.scope_iteration) active.?.symbols.checkpoint() else undefined;

        defer if (mode.scope_iteration) active.?.symbols.restore(iter_mark);

        const ScopeSource = zx.facade.DerefOptionalField(Input, "scope");
        const ScopeIter = zx.facade.DerefOptionalField(ScopeSource, "iteration_locals");
        const iter_idx = if (mode.scope_iteration) active.?.symbols.view(@FieldType(ScopeIter, "index")) else undefined;
        const iter_locals_val: ScopeIter = if (mode.scope_iteration) .{ .layouts = zx.columns.slice(@FieldType(ScopeIter, "layouts"), self.layout_types), .inline_lists = active.?.inline_lists, .index = zx.facade.ref(@FieldType(ScopeIter, "index"), &iter_idx) } else undefined;
        var scope_val = if (is_scope) @import("requests.zig").scopeInput(self, ScopeSource, incoming_loop, mode.scope_layout) else undefined;

        if (mode.scope_iteration) scope_val.iteration_locals = zx.facade.ref(@FieldType(ScopeSource, "iteration_locals"), &iter_locals_val);

        input.scope = if (is_scope) zx.facade.ref(@FieldType(Input, "scope"), &scope_val) else null;

        const TaskStart = zx.facade.DerefOptionalField(Input, "task_start");
        const task_val: TaskStart = if (mode.task_start) |ts| .{ .source = zx.facade.val(ts), .auxiliary_base = self.task_declarations.count(), .process = self.entry_flags.body_process, .borrow_input = self.borrow_input } else undefined;

        input.task_start = if (mode.task_start != null) zx.facade.ref(@FieldType(Input, "task_start"), &task_val) else null;

        const need_call = mode.materialize == null and mode.transform == null and mode.task_start == null and (mode.call != null or (mode.match_layout == null and !mode.object_layout and !mode.union_layout and mode.collection_layout == null and row.value == .call));
        const call_val = if (need_call) @import("requests.zig").callInput(self, CallIn, id, mode.call orelse CallMode{}, mode.call != null) else undefined;

        input.call = if (need_call) zx.facade.ref(@FieldType(Input, "call"), &call_val) else null;

        const MatIn = zx.facade.DerefOptionalField(Input, "materialize");
        const mat_val: MatIn = if (mode.materialize) |m| .{ .constructed_outputs = self.constructed_outputs, .evaluation = if (m.evaluation) |ev| @ptrCast(ev) else null } else undefined;

        input.materialize = if (mode.materialize != null) zx.facade.ref(@FieldType(Input, "materialize"), &mat_val) else null;
        input.@"resume" = null;
        const previous_state = self.state_symbols.current().*;

        defer if (mode.transform != null) {
            self.state_symbols.current().* = previous_state;
        };

        const output = try runResume(entry, self, allocator, &input, &state_view, &stack_view, &regular_cache, if (mode.transform) |t| t.worker else null, active, &scope_guard, incoming_loop);

        self.uses_context = self.uses_context or output.uses_context;
        self.uses_io = self.uses_io or output.uses_io;

        if (output.comparison) |child| try self.comparisons.append(self.allocator, @fromBackingInt(child));
        if (output.used_symbol) |symbol| self.used[symbol] = true;
        if (output.task_started) |started| return .{ .task_started = started };
        if (mode.materialize != null or (mode.call != null and mode.call.?.borrowed)) return .{ .converted = if (output.converted) |c| zx.columns.view(Ast.StateConversion, c) else null };
        if (output.term) |term| return .{ .term = .{ .operation = term.operation, .id = @fromBackingInt(term.id) } };

        return .{ .ready = @fromBackingInt(output.expression.?) };
    }
}

pub fn callValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return (try evaluate(regular_entry, self, id, null, .{}, .{ .call = .{ .pointer = false } })).ready;
}

pub fn pointerInvocation(self: *Lower, operation: anytype) Lower.Error!node.ExpressionId {
    return (try evaluate(regular_entry, self, operation.argument, null, .{}, .{ .call = .{ .pointer = true, .op = .{ .function = @backingInt(operation.function), .operand = @backingInt(operation.argument), .mapping = operation.stores, .bind = operation.bind } } })).ready;
}

pub fn lowerCall(self: *Lower, id: ir.ExprId, call: CallMode) Lower.Error!?Ast.StateConversion {
    return (try evaluate(regular_entry, self, id, null, .{}, .{ .call = call })).converted;
}

pub fn lowerMaterialize(self: *Lower, id: ir.ExprId, evaluation: ?[]const ir.ExprId) Lower.Error!Ast.StateConversion {
    return (try evaluate(regular_entry, self, id, null, .{}, .{ .materialize = .{ .evaluation = evaluation } })).converted.?;
}

pub fn startTask(self: *Lower, source: anytype, comptime Started: type) Lower.Error!Started {
    const started = (try evaluate(regular_entry, self, @fromBackingInt(source.task), null, .{}, .{ .task_start = &zx.columns.view(TaskSource, source) })).task_started;

    for (started.captures) |sym| self.used[sym] = true;

    return .{ .expression = started.expression, .span = started.span };
}

pub fn value(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return valueMode(self, id, .Normal);
}

pub fn capture(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return valueMode(self, id, .Capture);
}

pub fn tuple(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return valueMode(self, id, .Tuple);
}

pub fn objectValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const previous_pointer = self.allow_borrowed_pointer;
    self.allow_borrowed_pointer = false;
    defer self.allow_borrowed_pointer = previous_pointer;

    return (try evaluate(regular_entry, self, id, null, .{}, .{ .object_layout = true })).ready;
}

pub fn lowerTransformPass(self: *Lower, id: ir.ExprId, pass: *const TransformPass) Lower.Error!node.ExpressionId {
    return (try evaluate(regular_entry, self, id, null, .{}, .{ .transform = pass })).ready;
}

fn valueMode(self: *Lower, id: ir.ExprId, mode: ValueMode) Lower.Error!node.ExpressionId {
    const previous_pointer = self.allow_borrowed_pointer;

    self.allow_borrowed_pointer = false;
    defer self.allow_borrowed_pointer = previous_pointer;

    return switch (try evaluate(regular_entry, self, id, null, .{}, .{ .value_mode = mode })) {
        .ready => |expression| expression,
        .term => |term| Terms.term(self, term.id, term.operation),
        .regular, .task_started, .converted => unreachable,
    };
}

const Terms = struct {
    fn collection(self: *Lower, id: ir.ExprId, layout: ?node.ExpressionId, removed_only: bool) Lower.Error!node.ExpressionId {
        return (try evaluate(regular_entry, self, id, null, .{}, .{ .collection_layout = layout, .collection_removed = removed_only })).ready;
    }
    fn term(self: *Lower, expression: ir.ExprId, operation: Api.LowerTerm) Lower.Error!node.ExpressionId {
        const previous_pointer = self.allow_borrowed_pointer;

        self.allow_borrowed_pointer = false;
        defer self.allow_borrowed_pointer = previous_pointer;

        const row = self.program.expression(expression);

        return switch (operation) {
            .Match, .ValueMatch => (try evaluate(regular_entry, self, expression, null, .{}, .{ .match_layout = operation == .ValueMatch })).ready,
            .UnionValue, .ValueUnionValue, .UnionMatch, .ValueUnionMatch => (try evaluate(regular_entry, self, expression, null, .{}, .{ .union_layout = operation == .ValueUnionValue or operation == .ValueUnionMatch })).ready,
            .Object, .ValueObject => (try evaluate(regular_entry, self, expression, null, .{}, .{ .object_layout = operation == .ValueObject })).ready,
            .BufferedList, .BufferedAggregate, .Scope, .Call, .ValueCall => unreachable,
            .Collection, .CollectionLayout => blk: {
                if (row.value == .list_operation) {
                    const op_val = row.value.list_operation;
                    const op_kind = op_val.kind;

                    switch (op_kind) {
                        .map_get, .map_has, .map_set, .map_delete, .set_add, .set_has, .set_delete => break :blk try emitMapOp(self, expression, op_val, op_val.target),
                        else => {},
                    }
                }

                break :blk try collection(self, expression, if (operation == .CollectionLayout) try self.layoutExpr(row.type_id) else null, false);
            },
            .BufferedCollection => try collection(self, expression, @fromBackingInt(try @import("../types.zig").materializeType(self, @backingInt(row.type_id), .ActiveIterationType)), false),
            .RemovedCollection => try collection(self, expression, null, true),
            .Transform => try @import("../growth.zig").lowerTransform(self, expression, row.value.transform),
            .ValueScope => (try evaluate(regular_entry, self, expression, null, .{}, .{ .scope_layout = true })).ready,
            .BufferedScope => (try evaluate(regular_entry, self, expression, self.iteration_value, .{}, .{ .scope_iteration = true })).ready,
            .Iteration => try @import("../iteration.zig").lower(self, expression, row.value.iteration),
            .ValueIteration => try @import("../iteration.zig").lowerValue(self, expression, row.value.iteration),
            .DiscardIteration => try @import("../iteration.zig").discard(self, expression),
        };
    }
};

fn emitStringAppend(self: *Lower, id: ir.ExprId, active: *Lower.StringAppendLoop, match: Lower.StringAppendMatch) Lower.Error!node.ExpressionId {
    active.used = true;
    self.uses_allocator = true;

    const fn_entry = @import("generated_genz_exports").string_append_emit_append;
    const Param = @typeInfo(@TypeOf(fn_entry)).@"fn".param_types[1].?;
    const InputView = zx.facade.DerefOne(Param);
    const SuffixItem = std.meta.Elem(@FieldType(InputView, "suffix_items"));
    var scratch = std.heap.ArenaAllocator.init(self.workspace);

    defer scratch.deinit();

    var suffix_items: std.ArrayList(SuffixItem) = .empty;

    for (self.program.expression(id).value.template[match.first_non_empty + 1 ..]) |item| {
        if (self.program.expressions.kinds[@backingInt(item)] == .String and self.program.expression(item).value.string.len == 0) continue;

        const lowered = try self.expr(item);
        const scalar = self.program.typeOf(self.program.expression(item).type_id).scalar;

        try suffix_items.append(scratch.allocator(), .{ .expr_id = @backingInt(lowered), .scalar = @backingInt(scalar) });
    }

    const origin = publication.snapshot(zx.facade.DerefField(InputView, "origin"), self);
    const field_name = self.program.types.get(@fromBackingInt(self.program.symbols.types[active.state_symbol])).object.at(match.field_index).name;
    const input_val: InputView = .{ .origin = zx.facade.ref(@FieldType(InputView, "origin"), &origin), .shared_types = self.shared_types, .buf_name = active.buf_names[match.buf_slot], .init_name = active.init_names[match.buf_slot], .state_name = self.names[active.state_symbol], .field_name = field_name, .suffix_items = suffix_items.items };
    const out = fn_entry(scratch.allocator(), zx.facade.ref(Param, &input_val)) catch |err| return publication.failure(err);

    return publication.appendAstFragment(self, out);
}

fn emitMapLiteral(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const entries = self.program.expression(id).value.map;

    if (entries.len > 0) self.uses_allocator = true;

    const fn_entry = @import("generated_genz_exports").map_runtime_emit_literal;
    const Param = @typeInfo(@TypeOf(fn_entry)).@"fn".param_types[1].?;
    const InputView = zx.facade.DerefOne(Param);
    const EntryIn = std.meta.Elem(@FieldType(InputView, "entries"));
    var scratch = std.heap.ArenaAllocator.init(self.workspace);

    defer scratch.deinit();

    const items = try scratch.allocator().alloc(EntryIn, entries.len);

    for (0..entries.len) |i| {
        const e = entries.at(i);

        items[i] = .{ .key_expr = @backingInt(try self.expr(e.key)), .key_type = @backingInt(self.program.expression(e.key).type_id), .val_expr = @backingInt(try self.expr(e.value)), .val_type = @backingInt(self.program.expression(e.value).type_id) };
    }

    const map_ty: u32 = if (entries.len > 0) @backingInt(try self.typeExpr(self.program.expression(id).type_id)) else 0;
    const origin = publication.snapshot(zx.facade.DerefField(InputView, "origin"), self);
    const types = ir.TypeTable.borrow(zx.facade.DerefField(InputView, "types"), self.program.types);
    const input_val: InputView = .{ .origin = zx.facade.ref(@FieldType(InputView, "origin"), &origin), .state_active = self.state_active, .types = zx.facade.ref(@FieldType(InputView, "types"), &types), .map_type_expr = map_ty, .entries = items };
    const out = fn_entry(scratch.allocator(), zx.facade.ref(Param, &input_val)) catch |err| return publication.failure(err);

    return publication.appendAstFragment(self, out);
}

fn emitMapOp(self: *Lower, id: ir.ExprId, op_val: ?@FieldType(@FieldType(ir.Expression, "value"), "list_operation"), target: ir.ExprId) Lower.Error!node.ExpressionId {
    const fn_entry = @import("generated_genz_exports").map_runtime_emit_operation;
    const Param = @typeInfo(@TypeOf(fn_entry)).@"fn".param_types[1].?;
    const InputView = zx.facade.DerefOne(Param);

    const op: @FieldType(InputView, "op") = if (op_val) |ov| blk: {
        const kind = ov.kind;

        break :blk switch (kind) {
            .map_get => .MapGet,
            .map_has => .MapHas,
            .map_set => .MapSet,
            .map_delete => .MapDelete,
            .set_add => .SetAdd,
            .set_has => .SetHas,
            .set_delete => .SetDelete,
            else => unreachable,
        };
    } else .Length;

    const mutating = op == .MapSet or op == .MapDelete or op == .SetAdd or op == .SetDelete;

    if (mutating) self.uses_allocator = true;

    var scratch = std.heap.ArenaAllocator.init(self.workspace);

    defer scratch.deinit();

    const args = if (op_val) |ov| ov.arguments else &.{};
    const tgt_expr = @backingInt(try self.expr(target));
    const key_expr: ?u32 = if (args.len > 0) @backingInt(try self.expr(args[0])) else null;
    const val_expr: ?u32 = if (args.len > 1) @backingInt(try self.expr(args[1])) else null;

    const vt: ?u32 = if (self.state_active and (op == .MapGet or op == .MapSet or op == .MapDelete)) blk: {
        const val_t = self.program.types.get(self.program.expression(target).type_id).map.value;

        break :blk if (self.program.types.get(val_t) == .list) @backingInt(try self.typeExpr(self.program.types.get(val_t).list)) else null;
    } else null;

    const origin = publication.snapshot(zx.facade.DerefField(InputView, "origin"), self);
    const types = ir.TypeTable.borrow(zx.facade.DerefField(InputView, "types"), self.program.types);
    const input_val: InputView = .{ .origin = zx.facade.ref(@FieldType(InputView, "origin"), &origin), .shared_types = self.shared_types, .state_active = self.state_active, .types = zx.facade.ref(@FieldType(InputView, "types"), &types), .op = op, .target_expr = tgt_expr, .target_id = @backingInt(target), .in_place = mutating and self.plan.get(id).in_place, .store_backed = self.placement.store_backed, .slot_first = self.plan.slot_first, .transfers = self.plan.transfers, .key_expr = key_expr, .key_type = if (args.len > 0) @backingInt(self.program.expression(args[0]).type_id) else null, .val_expr = val_expr, .val_type = if (args.len > 1) @backingInt(self.program.expression(args[1]).type_id) else null, .opt_elem_type_expr = vt };
    const out = fn_entry(scratch.allocator(), zx.facade.ref(Param, &input_val)) catch |err| return publication.failure(err);

    return publication.appendAstFragment(self, out);
}
