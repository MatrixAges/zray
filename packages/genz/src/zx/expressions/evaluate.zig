const std = @import("std");
const publication = @import("../construction/publication.zig");
const AstWriterStorage = publication.Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Iteration = @import("../iteration_value/root.zig");
const regular_entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerParallel", "lower_parallel");
const buffered_entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerBuffered", "lower_buffered");
const ValueMode = zx.facade.DerefOptionalField(regular_entry.Input, "value_mode");
const Probe = @import("../expression_map.zig").Probe;
const RegIn = zx.facade.DerefOne(regular_entry.Input);
const HostAction = zx.facade.DerefOptionalField(@FieldType(zx.facade.DerefOptionalField(RegIn, "resume"), "state"), "action");

pub const LoopProjection = zx.facade.DerefOptionalField(zx.facade.DerefField(HostAction, "LoopStep"), "fields");
pub const Consumer = struct { symbol: ir.SymbolId, result: ir.ExprId, layout: bool = false };
pub const LoopMode = @FieldType(zx.facade.DerefOptionalField(RegIn, "loop_mode"), "mode");
pub const TransformVal = @typeInfo(@FieldType(RegIn, "transform")).optional.child;
pub const TransformPass = struct { input: TransformVal, worker: ?*Lower = null };
pub const Api = @import("execution_abi").layouts.@"zig:lowering_host";
const TaskSource = @FieldType(zx.facade.DerefOptionalField(RegIn, "task_start"), "source");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const CallIn = zx.facade.DerefOptionalField(RegIn, "call");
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
    growth: ?struct { value: node.ExpressionId, normalize: bool } = null,
    string_append: ?struct { active: *Lower.StringAppendLoop, entry: Lower.StringAppendMatch } = null,
    loop_mode: ?LoopModeOpt = null,
};

const LoopModeOpt = struct { mode: LoopMode = .Reference, consumer: ?Consumer = null };

const Outcome = union(enum) {
    ready: node.ExpressionId,
    empty_loop,
    regular: Probe,
    term: struct { operation: Api.LowerTerm, id: ir.ExprId },
    task_started: @typeInfo(@FieldType(regular_entry.ValueOutput, "task_started")).optional.child,
    converted: ?Ast.StateConversion,
};

pub fn lower(self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe) Lower.Error!node.ExpressionId {
    if (active == null) {
        if (self.string_appends) |appends| {
            if (self.program.expressions.kinds[@backingInt(id)] == .Template) {
                if (appends.findMatch(@backingInt(id))) |found| {
                    found.active.used = true;

                    return (try evaluate(regular_entry, self, id, null, .{}, .{ .string_append = .{ .active = found.active, .entry = found.entry } })).ready;
                }
            }
        }
    }

    var outcome = if (active != null and self.program.expressions.kinds[@backingInt(id)] != .SystemOp)
        try evaluate(buffered_entry, self, id, active.?, probe, .{})
    else
        try evaluate(regular_entry, self, id, null, probe, .{});

    if (outcome == .regular) {
        if (self.cache.read(id, self.cache_reads, outcome.regular)) |expression| return expression;

        outcome = try evaluate(regular_entry, self, id, null, .{}, .{});
    }

    return switch (outcome) {
        .ready => |expression| expression,
        .term => |term| Terms.term(self, term.id, term.operation),
        .empty_loop, .regular, .task_started, .converted => unreachable,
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

pub fn restoreLoopUpdate(guard: *Iteration.LoopGuard) void {
    switch (guard.step_scope) {
        .None => return,
        .Projected => guard.step_scope.Projected.restore(),
        .Ordinary => {
            guard.step_scope.Ordinary.restore();
            guard.params.restoreCtx();
        },
    }

    guard.step_scope = .None;
}

fn runLoopStep(self: *Lower, guard: *Iteration.LoopGuard, op: anytype, comptime LoopReply: type, spans: anytype, cache: anytype) Lower.Error!struct { reply: LoopReply, string_append_used: bool } {
    const state_scope = @import("../state_value/root.zig").Scope;

    if (op.begin) |plan| {
        guard.param_kind = switch (plan.parameters) { .Plain => .Plain, .Stack => .Stack, .State => .State, .Deep => .Deep };
        guard.context = .{ .lowering = self, .declarations = &guard.body, .inline_lists = plan.buffered, .symbols = .{}, .cache = .{ .allocator = self.allocator } };
        guard.resources.push(&guard.context);
        guard.resources_open = true;
    }

    if (op.initial_scope orelse false) guard.initial_scope = state_scope.activate(self, .Iteration, .{ .iteration_value = &guard.context });

    if (op.guard_name) |name| {
        guard.params.guard_name = self.names[guard.c_id];

        self.names[guard.c_id] = name;

        guard.initial_scope = state_scope.activate(self, .Iteration, .{ .iteration_value = null });
    }

    if (op.fields) |fields| guard.fields = zx.facade.val(fields);

    if (op.parameters) |b| {
        guard.params.bind(self, guard.c_id, guard.s_id, b, guard.param_kind == .Deep, &guard.context);

        if (guard.param_kind != .Plain) {
            const syms = switch (guard.param_kind) { .State => &self.state_symbols, .Stack => &self.stack_symbols, .Deep => &guard.context.symbols, .Plain => unreachable };
            const ids = [_]ir.SymbolId{ @fromBackingInt(guard.c_id), @fromBackingInt(guard.s_id) };

            try syms.addMany(self.allocator, ids[@intFromBool(!b.add_condition) .. ids.len - @intFromBool(!b.add_step)]);
        }
    }

    if (op.rename) |name| {
        self.names[guard.c_id] = name;
        self.names[guard.s_id] = name;
    }

    if (op.update) |u| {
        if (u.projected) |p| {
            guard.step_scope = if (p) .{ .Projected = state_scope.activate(self, .Projected, .{ .loop_fields = &guard.fields.? }) } else .{ .Ordinary = state_scope.activate(self, .Deferred, .{ .deferred_lists = u.delayed }) };
        } else restoreLoopUpdate(guard);
    }

    var reply: LoopReply = .{ .cache = undefined, .expression = null, .in_place = null, .spans = null };

    if (op.string_append) |sa| {
        const matches = try self.allocator.alloc(Lower.StringAppendMatch, sa.matches.len);

        for (sa.matches, matches) |src, *dst| dst.* = .{ .template_expr = src.template_expr, .field_index = src.field_index, .buf_slot = src.buf_slot, .first_non_empty = src.first_non_empty };
        guard.string_appends = .{ .state_symbol = sa.state_symbol, .buf_names = sa.buf_names, .init_names = sa.init_names, .matches = matches, .parent = self.string_appends };
    }

    if (op.child) |child| {
        const eligible = guard.step_scope == .Ordinary and guard.fields == null and guard.param_kind != .Deep and self.iteration_value == null and self.loop_fields == null and child.id == guard.body_id and self.program.expressions.kinds[@intCast(child.id)] == .Scope;
        const prev_sym = self.loop_state_symbol;
        const prev_ip = self.loop_state_in_place;
        const prev_sa = self.string_appends;

        defer { self.loop_state_symbol = prev_sym; self.loop_state_in_place = prev_ip; self.string_appends = prev_sa; }
        self.loop_state_symbol = if (eligible) guard.s_id else null;
        self.loop_state_in_place = false;
        self.string_appends = if (eligible and guard.string_appends != null) &guard.string_appends.? else prev_sa;
        reply.expression = @backingInt(try @import("operand.zig").lower(self, child));
        reply.in_place = if (eligible) self.loop_state_in_place else null;
    }

    if (op.restore_name) |name| { self.names[guard.c_id] = name; self.names[guard.s_id] = name; }

    if (op.restore_initial orelse false) {
        if (guard.initial_scope) |s| s.restore();
        guard.initial_scope = null;

        if (guard.params.guard_name) |prev| { self.names[guard.c_id] = prev; guard.params.guard_name = null; }
    }

    if (op.activate orelse false) guard.representation = try @import("../state_value/root.zig").enter(self);

    if (op.drain orelse false) {
        std.mem.swap(std.ArrayList(u64), &guard.drained, &guard.body.parts);

        spans.* = .{ .parts = guard.drained.items, .last = guard.body.last };

        guard.body.clearRetainingCapacity();

        reply.spans = zx.facade.ref(@FieldType(LoopReply, "spans"), spans);
    }

    cache.* = self.cache.view(@TypeOf(cache.*));
    reply.cache = zx.facade.ref(@FieldType(LoopReply, "cache"), cache);

    return .{ .reply = reply, .string_append_used = if (guard.string_appends) |*s| s.used else false };
}

fn runParallelMapWorker(self: *Lower, allocator: std.mem.Allocator, req: anytype, comptime Reply: type) Lower.Error!Reply {
    const scope = @import("../functions/scope.zig");
    var worker: Lower = scope.inherit(self, .Sort);

    try scope.reserve(&worker, self.allocator, .Sort);

    worker.state_active = false;
    worker.value_output = false;
    worker.public_value_output = false;
    worker.abi_state = false;
    worker.borrow_input = false;
    worker.thread_state = false;
    worker.thread_return = false;
    worker.allows_allocation = true;
    worker.uses_allocator = false;
    worker.placement.used = 0;
    const elem_sym: usize = req.elem_sym;
    const idx_sym: usize = req.idx_sym;
    const ctx_sym: usize = req.ctx_sym;
    const prev_elem = worker.names[elem_sym];
    const prev_idx = worker.names[idx_sym];
    const prev_ctx = worker.names[ctx_sym];

    defer {
        worker.names[ctx_sym] = prev_ctx;
        worker.names[idx_sym] = prev_idx;
        worker.names[elem_sym] = prev_elem;
    }

    worker.names[elem_sym] = "__zx_pm_item";
    worker.names[idx_sym] = "__zx_pm_idx";
    worker.names[ctx_sym] = "__zx_pm_ctx";
    worker.used[elem_sym] = false;
    worker.used[idx_sym] = false;
    worker.used[ctx_sym] = false;

    const body_expr = try worker.expr(@fromBackingInt(req.body_expr));
    const refs = try allocator.dupe(u64, worker.reference_storage.items);

    worker.reference_storage.deinit(self.allocator);

    return .{
        .value = @backingInt(body_expr),
        .auxiliary_base = self.task_declarations.count(),
        .uses_allocator = worker.uses_allocator,
        .used_scratch = worker.placement.used != 0,
        .used_elem = worker.used[elem_sym],
        .used_idx = worker.used[idx_sym],
        .used_ctx = worker.used[ctx_sym],
        .references = refs,
        .serial = worker.serial,
    };
}

fn runResume(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *zx.facade.DerefOne(entry.Input), state_view: anytype, stack_view: anytype, cache_view: anytype, sort_worker: ?*Lower, active: ?*Iteration, guard: anytype, loop_guard: ?*Iteration.LoopGuard) Lower.Error!entry.ValueOutput {
    const Req = zx.facade.DerefOne(entry.Input);
    const Resume = zx.facade.DerefOptionalField(Req, "resume");
    const Receipt = zx.facade.DerefField(Resume, "receipt");
    const HostReply = zx.facade.DerefOptionalField(Resume, "action");
    const TaskBody = zx.facade.DerefField(HostReply, "TaskBody");
    const ParallelMapBody = zx.facade.DerefField(HostReply, "ParallelMapBody");
    const LoopReply = @FieldType(@FieldType(HostReply, "Loop"), "reply");
    const empty_receipt: Receipt = .{ .borrowed = null, .task = null, .consumer = null, .expression = null, .capture_unused = null, .prior = null };
    var receipts: [2]Receipt = .{ empty_receipt, empty_receipt };
    var slot: usize = 0;
    var action_reply: ?HostReply = null;
    var loop_spans: zx.facade.DerefOptionalField(LoopReply, "spans") = undefined;
    var loop_cache: zx.facade.DerefField(LoopReply, "cache") = undefined;
    var outcome = entry.executeCanonical(allocator, input.*) catch |err| return publication.failure(err);

    while (outcome.work != null or outcome.action != null) {
        if (outcome.used_symbol) |sym| self.used[sym] = true;

        action_reply = null;
        receipts[slot] = empty_receipt;

        if (outcome.work) |work| {
            const prev_loop_sym = self.loop_state_symbol;

            if (outcome.forward_loop_state) |sym| self.loop_state_symbol = sym;

            defer self.loop_state_symbol = prev_loop_sym;
            receipts[slot] = try @import("requests.zig").resolve(self, allocator, work, Receipt);
        } else if (outcome.action) |act| switch (act) {
            .Continue => action_reply = .Continue,
            .TransformScope => |members| self.state_symbols.current().* = @import("../members.zig").fromSlices(members.count, members.keys, members.buckets),
            .SortWorker => |sw| {
                const res = try @import("../functions/scope.zig").runSortWorker(self, sort_worker.?, sw, @FieldType(TaskBody, "state"));

                action_reply = .{ .SortBody = .{ .value = res.value, .state = res.state } };
            },
            .ParallelMapWorker => |pm| {
                action_reply = .{ .ParallelMapBody = try runParallelMapWorker(self, allocator, pm, ParallelMapBody) };
            },
            .TaskWorker => |tw| {
                const res = try @import("requests.zig").runTaskWorker(self, allocator, tw, @FieldType(TaskBody, "state"));

                action_reply = .{ .TaskBody = .{ .value = res.value, .state = res.state } };
            },
            .ScopeSetup => |setup| { try guard.enter(self, allocator, setup); action_reply = .Continue; },
            .ScopeLocals => |locals| { try active.?.symbols.addMany(self.allocator, @ptrCast(locals)); action_reply = .Continue; },
            .LoopStep => |op| {
                const step_res = try runLoopStep(self, loop_guard.?, op, LoopReply, &loop_spans, &loop_cache);

                action_reply = .{ .Loop = .{ .reply = step_res.reply, .string_append_used = step_res.string_append_used } };
            },
            .LoopDereference => action_reply = .{ .LoopDereferenced = @backingInt((try evaluate(regular_entry, self, @fromBackingInt(input.id), null, .{}, .{ .loop_mode = .{ .mode = .Reference } })).ready) },
        };

        refreshViews(self, input, state_view, stack_view, cache_view);

        const resumed: Resume = .{ .state = zx.facade.ref(@FieldType(Resume, "state"), &outcome), .receipt = zx.facade.ref(@FieldType(Resume, "receipt"), &receipts[slot]), .action = if (action_reply) |*act| zx.facade.ref(@FieldType(Resume, "action"), act) else null };
        input.@"resume" = zx.facade.ref(@FieldType(Req, "resume"), &resumed);
        const next_outcome = entry.executeCanonical(allocator, input.*) catch |err| return publication.failure(err);

        outcome = next_outcome;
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
        .abi_state = self.abi_state,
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
        input.shared = self.shared_types;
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
                const cond: zx.facade.DerefOptionalField(Input, "condition") = .{
                    .shared = b.shared,
                    .vector_select = b.vector_select,
                    .condition = @backingInt(try self.expr(@fromBackingInt(b.@"test"))),
                    .yes = @backingInt(try self.expr(@fromBackingInt(b.yes))),
                    .no = @backingInt(try self.expr(@fromBackingInt(b.no))),
                };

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
        const plain_eval = mode.growth == null and mode.string_append == null and mode.loop_mode == null and mode.value_mode == null and mode.match_layout == null and mode.call == null and mode.materialize == null and mode.task_start == null;
        const is_object = plain_eval and row.value == .object;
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
        const body_mod = @import("../functions/body.zig");
        const mode_base = body_mod.effectiveMode(&self.program);
        const store_mode: ir.StoreMode = if (mode_base == .transaction and self.program.stores.handles.len > 0 and std.mem.startsWith(u8, self.program.stores.handles[0], "__zx_apply:")) .orchestration else mode_base;
        const atomic_slots = if (self.program.stores.paths.len == 0) &.{} else try body_mod.atomicMask(allocator, self.program.stores.paths);
        const store_val: Store = .{ .queries = zx.columns.slice(@FieldType(Store, "queries"), self.state_plan.queries), .active = self.state_active, .count = self.program.stores.count(), .mode = zx.columns.view(@FieldType(Store, "mode"), store_mode), .ephemeral_getters = self.placement.ephemeral_getters, .atomic_slots = atomic_slots };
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

        const is_scope = plain_eval and row.value == .scope;
        const is_loop = mode.loop_mode != null or (plain_eval and !mode.object_layout and !mode.union_layout and mode.collection_layout == null and row.value == .iteration);
        const incoming_loop = if (is_scope) self.loop_state_symbol else null;

        if (is_scope) self.loop_state_symbol = null;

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

        const need_call = mode.growth == null and mode.string_append == null and mode.loop_mode == null and mode.materialize == null and mode.transform == null and mode.task_start == null and (mode.call != null or (mode.match_layout == null and !mode.object_layout and !mode.union_layout and mode.collection_layout == null and row.value == .call));
        const call_val = if (need_call) @import("requests.zig").callInput(self, CallIn, id, mode.call orelse CallMode{}, mode.call != null) else undefined;

        input.call = if (need_call) zx.facade.ref(@FieldType(Input, "call"), &call_val) else null;

        const MatIn = zx.facade.DerefOptionalField(Input, "materialize");
        const mat_val: MatIn = if (mode.materialize) |m| .{ .constructed_outputs = self.constructed_outputs, .evaluation = if (m.evaluation) |ev| @ptrCast(ev) else null } else undefined;

        input.materialize = if (mode.materialize != null) zx.facade.ref(@FieldType(Input, "materialize"), &mat_val) else null;

        const GrowthIn = zx.facade.DerefOptionalField(Input, "growth");
        const growth_val: GrowthIn = if (mode.growth) |g| .{ .value = @backingInt(g.value), .normalize = g.normalize } else undefined;

        input.core_expressions = zx.columns.pointer(@FieldType(Input, "core_expressions"), @as(*const ir.ExpressionTable, &self.program.expressions));

        const renewals_view = zx.columns.view(@FieldType(Input, "renewals"), self.plan.renewals);

        input.renewals = zx.facade.ref(@FieldType(Input, "renewals"), &renewals_view);
        input.used = self.used;
        input.inline_lists = if (self.iteration_value) |context| context.inline_lists else false;
        input.scratch = if (plain_eval and !mode.object_layout and !mode.union_layout and ((mode.collection_layout == null and (row.value == .transform or row.value == .template or row.value == .list or (row.value == .unary and row.value.unary.operator == .copy))) or (!mode.collection_removed and row.value == .list_operation))) self.scratchFor(id) else null;

        const SaIn = zx.facade.DerefOptionalField(Input, "string_append");
        const sa_val: SaIn = if (mode.string_append) |sa| .{ .buf_name = sa.active.buf_names[sa.entry.buf_slot], .init_name = sa.active.init_names[sa.entry.buf_slot], .state_name = self.names[sa.active.state_symbol], .field_name = self.program.types.get(@fromBackingInt(self.program.symbols.types[sa.active.state_symbol])).object.at(sa.entry.field_index).name, .first_non_empty = sa.entry.first_non_empty } else undefined;

        input.string_append = if (mode.string_append != null) zx.facade.ref(@FieldType(Input, "string_append"), &sa_val) else null;

        const LoopModeIn = zx.facade.DerefOptionalField(Input, "loop_mode");
        const EnvField = @FieldType(LoopModeIn, "environment");
        const ConsumerField = zx.facade.DerefOptionalField(LoopModeIn, "consumer");
        const lm: LoopModeOpt = mode.loop_mode orelse .{};
        const loop_consumer_val: ConsumerField = if (lm.consumer) |c| .{ .symbol = @backingInt(c.symbol), .result = @backingInt(c.result), .result_type = self.program.expressions.types[@backingInt(c.result)], .layout = c.layout } else undefined;
        const loop_env_val: EnvField = if (is_loop) .{ .modules = self.function_modules, .self_function = if (self.self_function) |sid| @backingInt(sid) else null, .local_regular = self.local_regular_function } else undefined;
        const loop_mode_val: LoopModeIn = if (is_loop) .{ .mode = lm.mode, .consumer = if (lm.consumer != null) zx.facade.ref(@FieldType(LoopModeIn, "consumer"), &loop_consumer_val) else null, .scratch = std.mem.indexOfScalar(u32, self.placement.scratch_loops, @backingInt(id)) != null, .layouts = zx.columns.slice(@FieldType(LoopModeIn, "layouts"), self.layout_types), .slot_counts = self.slot_counts, .symbol_count = self.program.symbols.count(), .fields_allowed = self.loop_fields == null and self.iteration_value == null and self.capture == null, .pure_functions = self.pure_functions, .local_functions = self.local_functions, .identity_free_functions = self.identity_free_functions, .function_inputs = self.program.functions.input_types, .function_outputs = self.program.functions.output_types, .environment = zx.facade.ref(EnvField, &loop_env_val) } else undefined;

        input.loop_mode = if (is_loop) zx.facade.ref(@FieldType(Input, "loop_mode"), &loop_mode_val) else null;
        input.growth = if (mode.growth != null) zx.facade.ref(@FieldType(Input, "growth"), &growth_val) else null;
        input.@"resume" = null;
        const previous_state = self.state_symbols.current().*;
        const restore_transform_state = mode.transform != null or (plain_eval and row.value == .transform);

        defer if (restore_transform_state) {
            self.state_symbols.current().* = previous_state;
        };

        var loop_guard = if (is_loop) Iteration.LoopGuard.init(self, self.program.expressions.extra[self.program.expressions.lhs[@backingInt(id)]..]) else undefined;

        if (is_loop) {
            self.iteration_spans = &loop_guard.body;
            self.scoped_bindings = &loop_guard.scoped_bindings;
        }

        defer if (is_loop) loop_guard.deinit();

        const output = try runResume(entry, self, allocator, &input, &state_view, &stack_view, &regular_cache, if (mode.transform) |t| t.worker else null, active, &scope_guard, if (is_loop) &loop_guard else null);

        self.uses_context = self.uses_context or output.uses_context;
        self.uses_io = self.uses_io or output.uses_io;

        if (output.comparison) |child| try self.comparisons.append(self.allocator, @fromBackingInt(child));
        if (output.used_symbol) |symbol| self.used[symbol] = true;
        if (output.task_started) |started| return .{ .task_started = started };
        if (mode.materialize != null or (mode.call != null and mode.call.?.borrowed)) return .{ .converted = if (output.converted) |c| zx.columns.view(Ast.StateConversion, c) else null };
        if (output.term) |term| return .{ .term = .{ .operation = term.operation, .id = @fromBackingInt(term.id) } };
        if (is_loop and output.expression == null) return .empty_loop;

        return .{ .ready = @fromBackingInt(output.expression.?) };
    }
}

pub fn callValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return (try regularMode(self, id, .{ .call = .{ .pointer = false } })).ready;
}

pub fn pointerInvocation(self: *Lower, operation: anytype) Lower.Error!node.ExpressionId {
    return (try regularMode(self, operation.argument, .{ .call = .{ .pointer = true, .op = .{ .function = @backingInt(operation.function), .operand = @backingInt(operation.argument), .mapping = operation.stores, .bind = operation.bind } } })).ready;
}

pub fn lowerCall(self: *Lower, id: ir.ExprId, call: CallMode) Lower.Error!?Ast.StateConversion {
    return (try regularMode(self, id, .{ .call = call })).converted;
}

pub fn lowerMaterialize(self: *Lower, id: ir.ExprId, evaluation: ?[]const ir.ExprId) Lower.Error!Ast.StateConversion {
    return (try regularMode(self, id, .{ .materialize = .{ .evaluation = evaluation } })).converted.?;
}

pub fn startTask(self: *Lower, source: anytype, comptime Started: type) Lower.Error!Started {
    const started = (try regularMode(self, @fromBackingInt(source.task), .{ .task_start = &zx.columns.view(TaskSource, source) })).task_started;

    for (started.captures) |sym| self.used[sym] = true;

    return .{ .expression = started.expression, .span = started.span };
}

pub fn value(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId { return valueMode(self, id, .Normal); }
pub fn capture(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId { return valueMode(self, id, .Capture); }
pub fn tuple(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId { return valueMode(self, id, .Tuple); }
pub fn objectValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId { return (try regularMode(self, id, .{ .object_layout = true })).ready; }
pub fn lowerTransformPass(self: *Lower, id: ir.ExprId, pass: *const TransformPass) Lower.Error!node.ExpressionId { return (try regularMode(self, id, .{ .transform = pass })).ready; }

pub fn finishGrowth(self: *Lower, id: ir.ExprId, value_expr: node.ExpressionId) Lower.Error!node.ExpressionId {
    const kind = self.program.expressions.kinds[@backingInt(id)];

    if (kind == .None or kind == .Unit) return value_expr;

    const getters = self.placement.ephemeral_getters;
    const flags = self.plan.get(id);

    if ((getters.len != 0 and getters[@backingInt(id)]) or (!flags.normalize and !flags.renew)) return value_expr;

    return (try regularMode(self, id, .{ .growth = .{ .value = value_expr, .normalize = flags.normalize } })).ready;
}

fn regularMode(self: *Lower, id: ir.ExprId, mode: Mode) Lower.Error!Outcome {
    return evaluate(regular_entry, self, id, null, .{}, mode);
}

fn valueMode(self: *Lower, id: ir.ExprId, mode: ValueMode) Lower.Error!node.ExpressionId {
    return switch (try regularMode(self, id, .{ .value_mode = mode })) {
        .ready => |expression| expression,
        .term => |term| Terms.term(self, term.id, term.operation),
        .empty_loop, .regular, .task_started, .converted => unreachable,
    };
}

pub fn discard(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    if (self.program.expressions.kinds[@backingInt(id)] != .Iteration) return self.expr(id);

    return (try regularMode(self, id, .{ .loop_mode = .{ .mode = .Discard } })).ready;
}

pub fn consume(self: *Lower, id: ir.ExprId, consumer_val: Consumer) Lower.Error!?node.ExpressionId {
    return switch (try regularMode(self, id, .{ .loop_mode = .{ .mode = .Consume, .consumer = consumer_val } })) {
        .ready => |expression| expression,
        .empty_loop => null,
        else => unreachable,
    };
}

const Terms = struct {
    fn collection(self: *Lower, id: ir.ExprId, layout: ?node.ExpressionId, removed_only: bool) Lower.Error!node.ExpressionId {
        return (try regularMode(self, id, .{ .collection_layout = layout, .collection_removed = removed_only })).ready;
    }
    fn term(self: *Lower, expression: ir.ExprId, operation: Api.LowerTerm) Lower.Error!node.ExpressionId {
        const row = self.program.expression(expression);

        return switch (operation) {
            .Match, .ValueMatch => (try regularMode(self, expression, .{ .match_layout = operation == .ValueMatch })).ready,
            .UnionValue, .ValueUnionValue, .UnionMatch, .ValueUnionMatch => (try regularMode(self, expression, .{ .union_layout = operation == .ValueUnionValue or operation == .ValueUnionMatch })).ready,
            .Object, .ValueObject => (try regularMode(self, expression, .{ .object_layout = operation == .ValueObject })).ready,
            .BufferedList, .BufferedAggregate, .Scope, .Call, .ValueCall => unreachable,
            .Collection, .CollectionLayout => try collection(self, expression, if (operation == .CollectionLayout) try self.layoutExpr(row.type_id) else null, false),
            .BufferedCollection => try collection(self, expression, @fromBackingInt(try @import("../types.zig").materializeType(self, @backingInt(row.type_id), .ActiveIterationType)), false),
            .RemovedCollection => try collection(self, expression, null, true),
            .Transform => try @import("../functions/scope.zig").lowerSortTransform(self, expression, row.value.transform),
            .ValueScope => (try regularMode(self, expression, .{ .scope_layout = true })).ready,
            .BufferedScope => (try evaluate(regular_entry, self, expression, self.iteration_value, .{}, .{ .scope_iteration = true })).ready,
            .Iteration => (try regularMode(self, expression, .{ .loop_mode = .{ .mode = .Reference } })).ready,
            .ValueIteration => (try regularMode(self, expression, .{ .loop_mode = .{ .mode = .Value } })).ready,
            .DiscardIteration => try discard(self, expression),
        };
    }
};
