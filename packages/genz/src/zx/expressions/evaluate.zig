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
const CallIn = zx.facade.DerefField(RegIn, "call");
pub const CallMode = struct { borrowed: bool = false, pointer: ?bool = null, local: ?zx.facade.DerefOptionalField(CallIn, "local") = null, op: ?zx.facade.DerefOptionalField(CallIn, "operation") = null };

const Mode = struct {
    collection_layout: ?node.ExpressionId = null,
    collection_removed: bool = false,
    object_layout: bool = false,
    value_mode: ?ValueMode = null,
    match_layout: ?bool = null,
    transform: ?*const TransformPass = null,
    scope_iteration: bool = false,
    task_start: ?*const TaskSource = null,
    call: ?CallMode = null,
    materialize: ?struct { evaluation: ?[]const ir.ExprId = null } = null,
    growth: ?node.ExpressionId = null,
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
        guard.param_kind = switch (plan.parameters) {
            .Plain => .Plain,
            .Stack => .Stack,
            .State => .State,
            .Deep => .Deep,
        };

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

    if (op.capacities) |caps| {
        const entries = try self.allocator.alloc(Lower.LoopCapacityEntry, caps.entries.len);
        var last_outer: ?struct { source: u32, expr: u32 } = null;

        for (caps.entries, entries) |src, *dst| {
            const op_expr = self.program.expressions;
            const op_base = op_expr.lhs[src.operation];
            const op_target = op_expr.extra[op_base + 1];
            const op_type = op_expr.types[op_target];

            const needs_minimum = self.state_active and
                op_type < self.state_plan.selected.len and
                self.state_plan.selected[op_type] and
                self.program.types.kinds[op_type] == @backingInt(ir.TypeTable.Rows.Kind.list) and
                self.scratchFor(@fromBackingInt(src.operation)) == null;

            const minimum: ?u32 = if (src.kind == .OuterLength and needs_minimum) blk: {
                if (last_outer) |prev| if (prev.source == src.source) break :blk prev.expr;

                const lowered = @backingInt(try value(self, @fromBackingInt(src.source)));

                last_outer = .{ .source = src.source, .expr = lowered };

                break :blk lowered;
            } else null;

            dst.* = .{ .operation = src.operation, .source = src.source, .kind = src.kind, .minimum = minimum };
        }

        guard.capacities = .{ .state_symbol = guard.s_id, .type_id = caps.type_id, .seed_name = caps.seed_name, .entries = entries };
    }

    if (op.parameters) |b| {
        guard.params.bind(self, guard.c_id, guard.s_id, b, guard.param_kind == .Deep, &guard.context);

        if (guard.param_kind != .Plain) {
            const syms = switch (guard.param_kind) {
                .State => &self.state_symbols,
                .Stack => &self.stack_symbols,
                .Deep => &guard.context.symbols,
                .Plain => unreachable,
            };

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
        const prev_caps = self.loop_capacities;

        defer {
            self.loop_state_symbol = prev_sym;
            self.loop_state_in_place = prev_ip;
            self.string_appends = prev_sa;
            self.loop_capacities = prev_caps;
        }

        self.loop_state_symbol = if (eligible) guard.s_id else null;
        self.loop_state_in_place = false;
        self.string_appends = if (eligible and guard.string_appends != null) &guard.string_appends.? else prev_sa;
        self.loop_capacities = if (child.id == guard.body_id and guard.capacities != null) &guard.capacities.? else prev_caps;
        reply.expression = @backingInt(try @import("operand.zig").lower(self, child));
        reply.in_place = if (eligible) self.loop_state_in_place else null;
    }

    if (op.restore_name) |name| {
        self.names[guard.c_id] = name;
        self.names[guard.s_id] = name;
    }

    if (op.restore_initial orelse false) {
        if (guard.initial_scope) |s| s.restore();
        guard.initial_scope = null;

        if (guard.params.guard_name) |prev| {
            self.names[guard.c_id] = prev;

            guard.params.guard_name = null;
        }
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

fn markStringAppendUsed(head: ?*Lower.StringAppendLoop, depth: u32) void {
    var cursor: ?*const Lower.StringAppendLoop = head;

    for (0..depth) |_| cursor = cursor.?.parent;
    if (cursor) |item| @constCast(item).used = true;
}

fn isTailThreadReturnWork(comptime entry: type, pending: anytype, work_expr: anytype) bool {
    if (comptime entry != regular_entry) return false;

    const active = pending orelse return false;

    return switch (zx.facade.val(active)) {
        .Conditional => |c| c.condition != null,
        .Scope => |s| zx.facade.val(s.step) == .BindingsWork and !s.in_place_loop_state and work_expr.id == s.result,
        .Match => |m| switch (zx.facade.val(m.stage)) {
            .Fallback => true,
            .ArmLeft => if (m.pending) |mp| blk: {
                const index = mp.cursor.index;

                break :blk index < 2 * mp.plan.count and (index & 1) == 1;
            } else false,
            else => false,
        },
        .TaggedUnion => |u| if (u.match_cursor) |mc| mc.subject != null else false,
        else => false,
    };
}

fn runResume(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *zx.facade.DerefOne(entry.Input), state_view: anytype, stack_view: anytype, cache_view: anytype, sort_worker: ?*Lower, active: ?*Iteration, guard: anytype) Lower.Error!entry.ValueOutput {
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
    var loop_guard_storage: Iteration.LoopGuard = undefined;
    var owns_loop_guard = false;
    const previous_state = self.state_symbols.current().*;
    var restore_state = false;

    defer if (restore_state) {
        self.state_symbols.current().* = previous_state;
    };

    defer if (owns_loop_guard) loop_guard_storage.deinit();

    var outcome = entry.executeCanonical(allocator, input.*) catch |err| return publication.failure(err);

    while (outcome.work != null or outcome.action != null) {
        if (outcome.used_symbol) |sym| self.used[sym] = true;
        if (outcome.used_scratch) |iter| self.placement.used |= if (iter) 2 else 1;
        if (outcome.used_string_append) |depth| markStringAppendUsed(self.string_appends, depth);

        action_reply = null;
        receipts[slot] = empty_receipt;

        if (outcome.work) |work| {
            const prev_loop_sym = self.loop_state_symbol;
            const prev_thread = self.thread_return;

            if (outcome.pending != null and outcome.pending.? == .Scope) {
                self.loop_state_symbol = outcome.forward_loop_state;
            } else if (outcome.forward_loop_state) |sym| self.loop_state_symbol = sym;

            if (work.expression) |we| if (we.id != input.id and !isTailThreadReturnWork(entry, outcome.pending, we)) {
                self.thread_return = false;
            };

            defer {
                self.loop_state_symbol = prev_loop_sym;
                self.thread_return = prev_thread;
            }

            receipts[slot] = try @import("requests.zig").resolve(self, allocator, work, Receipt);
        } else if (outcome.action) |act| switch (act) {
            .Continue => action_reply = .Continue,
            .TransformScope => |members| {
                restore_state = true;

                self.state_symbols.current().* = @import("../members.zig").fromSlices(members.count, members.keys, members.buckets);
            },
            .SortWorker => |sw| {
                const res = try @import("../functions/scope.zig").runSortWorker(self, sort_worker.?, sw, @FieldType(TaskBody, "state"));

                action_reply = .{ .SortBody = .{ .value = res.value, .state = res.state } };
            },
            .ParallelMapWorker => |pm| action_reply = .{ .ParallelMapBody = try runParallelMapWorker(self, allocator, pm, ParallelMapBody) },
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
            .LoopStep => |op| {
                if (!owns_loop_guard) {
                    loop_guard_storage = Iteration.LoopGuard.init(self, self.program.expressions.extra[self.program.expressions.lhs[input.id]..]);
                    self.iteration_spans = &loop_guard_storage.body;
                    self.scoped_bindings = &loop_guard_storage.scoped_bindings;
                    owns_loop_guard = true;
                }

                const step_res = try runLoopStep(self, &loop_guard_storage, op, LoopReply, &loop_spans, &loop_cache);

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

    if (outcome.used_scratch) |iter| self.placement.used |= if (iter) 2 else 1;
    if (outcome.used_string_append) |depth| markStringAppendUsed(self.string_appends, depth);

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
        const eval_keys = if (row.value == .object and mode.growth == null and mode.materialize == null) row.value.object.evaluation else &.{};
        const saved_cache = if (eval_keys.len != 0) try self.cache.snapshot(allocator, eval_keys) else &.{};

        defer if (eval_keys.len != 0) self.cache.restore(self.allocator, eval_keys, saved_cache);

        const match_subject = if (row.value == .match_expr and mode.growth == null and mode.materialize == null) row.value.match_expr.subject else null;
        const previous_match = if (match_subject) |key| self.cache.get(key) else null;

        defer if (match_subject) |key| {
            if (self.cache.get(key) != previous_match) self.cache.restoreEntry(self.allocator, key, previous_match);
        };

        const allow_thread_return = self.thread_return;

        if (row.value == .object and mode.value_mode == null and mode.growth == null and mode.materialize == null) self.thread_return = false;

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
        const collection_loop: CollectionLoop = if (self.loop_fields) |f| .{ .type_id = f.type_id, .seed = f.seed } else undefined;
        const LoopCapScope = zx.facade.DerefOptionalField(Input, "loop_capacities");
        const LoopCapEntry = std.meta.Elem(@FieldType(LoopCapScope, "entries"));
        var loop_cap_scope: LoopCapScope = undefined;
        var cap_buf: [8]LoopCapEntry = undefined;

        if (self.loop_capacities) |caps| {
            const entries = if (caps.entries.len <= cap_buf.len) cap_buf[0..caps.entries.len] else try allocator.alloc(LoopCapEntry, caps.entries.len);

            for (caps.entries, entries) |src, *dst| dst.* = .{ .operation = src.operation, .source = src.source, .kind = src.kind, .minimum = src.minimum };

            loop_cap_scope = .{ .type_id = caps.type_id, .target_name = if (caps.seed_name) |sn| sn else self.names[caps.state_symbol], .entries = entries };
        }

        const store_val: Store = .{ .queries = zx.columns.slice(@FieldType(Store, "queries"), self.state_plan.queries), .active = self.state_active, .count = self.program.stores.count(), .ephemeral_getters = self.placement.ephemeral_getters, .raw_mode = @fromBackingInt(@backingInt(self.program.store_mode)), .handles = self.program.stores.handles, .paths = self.program.stores.paths, .writable = self.program.stores.writable };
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
        input.loop_capacities = if (self.loop_capacities != null) zx.facade.ref(@FieldType(Input, "loop_capacities"), &loop_cap_scope) else null;
        input.collection_layout = if (mode.collection_layout) |target| @backingInt(target) else null;
        input.collection_removed = mode.collection_removed;
        input.named = self.type_names != null;
        input.comparisons = @ptrCast(self.comparisons.items);
        input.object = zx.facade.ref(@FieldType(Input, "object"), &object_val);
        input.value_mode = mode.value_mode;
        input.match_layout = mode.match_layout;
        input.transform = if (mode.transform) |t| zx.facade.ref(@FieldType(Input, "transform"), &t.input) else null;

        var scope_guard: @import("../functions/context.zig").ScopeGuard(@FieldType(HostAction, "ScopeSetup")) = .{};

        defer scope_guard.restore(self);

        const iter_mark = if (mode.scope_iteration) active.?.symbols.checkpoint() else undefined;

        defer if (mode.scope_iteration) active.?.symbols.restore(iter_mark);

        const ScopeSource = zx.facade.DerefField(Input, "scope");
        const ScopeIter = zx.facade.DerefOptionalField(ScopeSource, "iteration_locals");
        const iter_idx = if (mode.scope_iteration) active.?.symbols.view(@FieldType(ScopeIter, "index")) else undefined;
        const iter_locals_val: ScopeIter = if (mode.scope_iteration) .{ .layouts = zx.columns.slice(@FieldType(ScopeIter, "layouts"), self.layout_types), .inline_lists = active.?.inline_lists, .index = zx.facade.ref(@FieldType(ScopeIter, "index"), &iter_idx) } else undefined;
        var scope_val = @import("requests.zig").scopeInput(self, ScopeSource, self.loop_state_symbol, false);

        if (mode.scope_iteration) scope_val.iteration_locals = zx.facade.ref(@FieldType(ScopeSource, "iteration_locals"), &iter_locals_val);

        input.scope = zx.facade.ref(@FieldType(Input, "scope"), &scope_val);

        const TaskStart = zx.facade.DerefOptionalField(Input, "task_start");
        const task_val: TaskStart = if (mode.task_start) |ts| .{ .source = zx.facade.val(ts), .auxiliary_base = self.task_declarations.count(), .process = self.entry_flags.body_process, .borrow_input = self.borrow_input } else undefined;

        input.task_start = if (mode.task_start != null) zx.facade.ref(@FieldType(Input, "task_start"), &task_val) else null;

        const call_val = @import("requests.zig").callInput(self, CallIn, id, mode.call orelse CallMode{}, mode.call != null);

        input.call = zx.facade.ref(@FieldType(Input, "call"), &call_val);

        const MatIn = zx.facade.DerefOptionalField(Input, "materialize");
        const mat_val: MatIn = if (mode.materialize) |m| .{ .constructed_outputs = self.constructed_outputs, .evaluation = if (m.evaluation) |ev| @ptrCast(ev) else null } else undefined;

        input.materialize = if (mode.materialize != null) zx.facade.ref(@FieldType(Input, "materialize"), &mat_val) else null;
        input.core_expressions = zx.columns.pointer(@FieldType(Input, "core_expressions"), @as(*const ir.ExpressionTable, &self.program.expressions));
        const renewals_view = zx.columns.view(@FieldType(Input, "renewals"), self.plan.renewals);

        input.renewals = zx.facade.ref(@FieldType(Input, "renewals"), &renewals_view);
        input.used = self.used;
        input.inline_lists = if (self.iteration_value) |context| context.inline_lists else false;
        input.scratch = if (self.placement.scratch_sites.len != 0) self.placement.scratch_sites[@backingInt(id)] else null;

        const SaLoopIn = std.meta.Elem(@FieldType(Input, "string_append_loops"));
        const SaMatchIn = std.meta.Elem(@FieldType(SaLoopIn, "matches"));
        var sa_loops: std.ArrayList(SaLoopIn) = .empty;

        if (active == null and row.value == .template) {
            var cur: ?*const Lower.StringAppendLoop = self.string_appends;

            while (cur) |item| : (cur = item.parent) {
                const matches = try allocator.alloc(SaMatchIn, item.matches.len);

                for (item.matches, matches) |src_m, *dst_m| dst_m.* = .{ .template_expr = src_m.template_expr, .field_index = src_m.field_index, .buf_slot = src_m.buf_slot, .first_non_empty = src_m.first_non_empty };
                try sa_loops.append(allocator, .{ .buf_names = item.buf_names, .init_names = item.init_names, .state_name = self.names[item.state_symbol], .state_type_id = self.program.symbols.types[item.state_symbol], .matches = matches });
            }
        }

        input.string_append_loops = sa_loops.items;

        const LoopModeIn = zx.facade.DerefOptionalField(Input, "loop_mode");
        const ConsumerField = zx.facade.DerefOptionalField(LoopModeIn, "consumer");
        const LoopCtxIn = zx.facade.DerefField(Input, "loop_context");
        const loop_consumer_val: ConsumerField = if (mode.loop_mode) |lm| (if (lm.consumer) |c| .{ .symbol = @backingInt(c.symbol), .result = @backingInt(c.result), .result_type = self.program.expressions.types[@backingInt(c.result)], .layout = c.layout } else undefined) else undefined;
        const loop_mode_val: LoopModeIn = if (mode.loop_mode) |lm| .{ .mode = lm.mode, .consumer = if (lm.consumer != null) zx.facade.ref(@FieldType(LoopModeIn, "consumer"), &loop_consumer_val) else null } else undefined;
        const loop_ctx_val: LoopCtxIn = .{ .scratch_loops = self.placement.scratch_loops, .slot_counts = self.slot_counts, .symbol_count = self.program.symbols.count(), .fields_allowed = self.loop_fields == null and self.iteration_value == null and self.capture == null, .identity_free_functions = self.identity_free_functions };

        input.loop_mode = if (mode.loop_mode != null) zx.facade.ref(@FieldType(Input, "loop_mode"), &loop_mode_val) else null;
        input.loop_context = zx.facade.ref(@FieldType(Input, "loop_context"), &loop_ctx_val);
        input.growth = if (mode.growth) |g| @backingInt(g) else null;
        input.@"resume" = null;
        const output = try runResume(entry, self, allocator, &input, &state_view, &stack_view, &regular_cache, if (mode.transform) |t| t.worker else null, active, &scope_guard);

        self.uses_context = self.uses_context or output.uses_context;
        self.uses_io = self.uses_io or output.uses_io;

        if (output.comparison) |child| try self.comparisons.append(self.allocator, @fromBackingInt(child));
        if (output.used_symbol) |symbol| self.used[symbol] = true;
        if (output.task_started) |started| return .{ .task_started = started };
        if (mode.materialize != null or (mode.call != null and mode.call.?.borrowed)) return .{ .converted = if (output.converted) |c| zx.columns.view(Ast.StateConversion, c) else null };
        if (output.term) |term| return .{ .term = .{ .operation = term.operation, .id = @fromBackingInt(term.id) } };
        if (output.expression == null) return .empty_loop;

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
    return (try regularMode(self, id, .{ .object_layout = true })).ready;
}

pub fn lowerTransformPass(self: *Lower, id: ir.ExprId, pass: *const TransformPass) Lower.Error!node.ExpressionId {
    return (try regularMode(self, id, .{ .transform = pass })).ready;
}

pub fn finishGrowth(self: *Lower, id: ir.ExprId, value_expr: node.ExpressionId) Lower.Error!node.ExpressionId {
    const kind = self.program.expressions.kinds[@backingInt(id)];

    if (kind == .None or kind == .Unit) return value_expr;

    const getters = self.placement.ephemeral_getters;
    const flags = self.plan.get(id);

    if ((getters.len != 0 and getters[@backingInt(id)]) or (!flags.normalize and !flags.renew)) return value_expr;

    return (try regularMode(self, id, .{ .growth = value_expr })).ready;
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
            .Match => (try regularMode(self, expression, .{ .match_layout = false })).ready,
            .BufferedCollection => try collection(self, expression, @fromBackingInt(try @import("../types.zig").materializeType(self, @backingInt(row.type_id), .ActiveIterationType)), false),
            .RemovedCollection => try collection(self, expression, null, true),
            .Transform => try @import("../functions/scope.zig").lowerSortTransform(self, expression, row.value.transform),
            .BufferedScope => (try evaluate(regular_entry, self, expression, self.iteration_value, .{}, .{ .scope_iteration = true })).ready,
            .ValueMatch, .UnionValue, .ValueUnionValue, .UnionMatch, .ValueUnionMatch, .Object, .ValueObject, .BufferedList, .BufferedAggregate, .Collection, .CollectionLayout, .Scope, .ValueScope, .Iteration, .ValueIteration, .DiscardIteration, .Call, .ValueCall => unreachable,
        };
    }
};
