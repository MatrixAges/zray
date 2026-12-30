const std = @import("std");
const zx = @import("zx");
const rx = @import("rx");
const Flow = @import("../program.zig").Flow;
const frontend = @import("frontend");
const traversal = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxTraverseFlow", "rx_traverse_flow");
pub const Kind = std.meta.Elem(@FieldType(traversal.ValueInput, "kinds"));
pub const Unit = rx.IndexedFlow.Unit;

pub const Case = struct {
    pub const Label = struct {
        pub const Kind = enum(u8) { Case, Affirmative, Default };

        kind: @This().Kind,
        source: ?*const rx.ast.Attribute = null,
        pub fn attribute(self: Label) ?rx.ast.Attribute {
            return switch (self.kind) {
                .Case => self.source.?.*,
                .Affirmative => .{
                    .name = "value",
                    .value = "true",
                    .kind = .expression,
                    .location = self.source.?.location,
                    .value_location = self.source.?.value_location,
                },
                .Default => null,
            };
        }
    };
    label: Label,
    body: Unit,
    /// Written by inference before the plan is passed to lowering.
    truth: ?bool = null,
};

pub const Task = struct {
    id: ?u32 = null,
    node: *const rx.ast.Node,
    body: Unit,
    output: ?*const rx.ast.Attribute = null,
};

pub const Selection = struct { subject: *const rx.ast.Attribute, cases: []Case };

pub const Plan = struct {
    root: Unit = .{},
    kinds: []const Kind = &.{},
    items: []const u32 = &.{},
    results: []const rx.ast.Attribute = &.{},
    tasks: []const Task = &.{},
    groups: []const Unit = &.{},
    selections: []const Selection = &.{},
};

pub const Region = @FieldType(TraversalRuntime.View, "region");
pub const Opened = zx.facade.DerefOne(@FieldType(TraversalRuntime.Input, "opened"));
const LabelsField = @FieldType(Opened, "labels");

pub fn begin(unit: Unit, target_first: u32) Opened {
    return .{ .first = unit.first, .count = unit.count, .target_first = target_first, .labels = empty_labels, .label_kinds = null, .parent = null };
}

const empty_labels: zx.facade.DerefOne(LabelsField) = .{ .bytes = &.{}, .count = 0, .offset = 0, .stride = 0 };
pub const lower = TraversalRuntime.lower;

pub fn retain(allocator: std.mem.Allocator, plan: anytype) std.mem.Allocator.Error!Plan {
    const results = try allocator.alloc(rx.ast.Attribute, plan.results.len);
    const tasks = try allocator.alloc(Task, plan.tasks.len);
    const groups = try allocator.alloc(Unit, plan.groups.len);
    const selections = try allocator.alloc(Selection, plan.selections.len);
    const cases = try allocator.alloc(Case, plan.cases.len);

    for (results, plan.results) |*target, attribute| target.* = readBytes(rx.ast.Attribute, attribute);

    for (tasks, plan.tasks) |*target, task| target.* = .{
        .id = task.id,
        .node = try retainValue(rx.ast.Node, allocator, task.node),
        .output = if (task.output) |attribute| try retainValue(rx.ast.Attribute, allocator, attribute) else null,
        .body = rowUnit(task),
    };

    for (groups, plan.groups) |*target, group| target.* = rowUnit(group);

    for (cases, plan.cases) |*branch, item| branch.* = .{
        .label = .{
            .kind = @fromBackingInt(@backingInt(item.kind)),
            .source = if (item.source) |attribute| try retainValue(rx.ast.Attribute, allocator, attribute) else null,
        },
        .body = rowUnit(item),
    };

    for (selections, plan.selections) |*target, selection| target.* = .{
        .subject = try retainValue(rx.ast.Attribute, allocator, selection.subject),
        .cases = cases[@intCast(selection.case_start)..@intCast(selection.case_end)],
    };

    return .{
        .root = rowUnit(plan),
        .kinds = try allocator.dupe(Kind, plan.kinds),
        .items = try allocator.dupe(u32, plan.items),
        .results = results,
        .tasks = tasks,
        .groups = groups,
        .selections = selections,
    };
}

fn rowUnit(row: anytype) Unit {
    return .{ .first = row.first, .count = row.count };
}

fn readBytes(comptime Value: type, bytes: []const u8) Value {
    std.debug.assert(bytes.len == @sizeOf(Value));

    return std.mem.bytesToValue(Value, bytes[0..@sizeOf(Value)]);
}

fn retainValue(comptime Value: type, allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error!*const Value {
    const slot = try allocator.create(Value);

    slot.* = readBytes(Value, bytes);

    return slot;
}

pub fn borrow(comptime Value: type, bytes: []const u8) *const Value {
    std.debug.assert(bytes.len == @sizeOf(Value));

    return @ptrCast(@alignCast(bytes.ptr));
}

pub const Shorthand = struct {
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxShortcutLower", "rx_shortcut_lower");
    pub const call_index = 0;

    pub fn call(node: rx.ast.Node) rx.ast.Node {
        const attribute = rx.findAttribute(node, "fn").?;
        const attributes: *const [1]rx.ast.Attribute = @ptrCast(attribute);

        return .{ .name = "Call", .location = node.location, .attributes = attributes };
    }
    pub fn lower(allocator: std.mem.Allocator, node: rx.ast.Node, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId) rx.HostError!struct { node: rx.ast.Node, input: ?*const rx.ast.Attribute, flow: Plan } {
        const attribute = &node.attributes[0];
        const PortsField = @FieldType(rule.ValueInput, "ports");
        const ports_val: zx.facade.DerefOne(PortsField) = .{ .input_type = @backingInt(input_type), .output_type = @backingInt(output_type) };

        const route = rule.executeCanonical(allocator, .{
            .ports = ports_val,
            .function_name = @import("../call.zig").result_name.resolve(node).name,
        }) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };

        var invocation = node;

        if (route.takes_input) {
            const attributes = try allocator.alloc(rx.ast.Attribute, 2);
            attributes[0] = attribute.*;
            attributes[1] = .{ .name = "in", .value = "$in", .kind = .expression, .location = attribute.location, .value_location = attribute.value_location };
            invocation.attributes = attributes;
        }

        const results = if (route.result) |value|
            try allocator.dupe(rx.ast.Attribute, &.{.{ .name = "value", .value = value, .kind = .expression, .location = attribute.location, .value_location = attribute.value_location }})

        else
            &.{};

        return .{
            .node = invocation,
            .input = if (route.takes_input) &invocation.attributes[1] else null,
            .flow = .{ .root = .{ .count = @intCast(route.kinds.len) }, .kinds = zx.columns.slice([]const Kind, route.kinds), .items = route.items, .results = results },
        };
    }
};

const TraversalRuntime = struct {
    const Condition = @import("../expression.zig").Condition;
    const Expression = @import("../expression.zig").Attribute;
    const Resources = @import("flow/resources.zig").Resources;
    const Lowering = Resources(Compiler, frontend.expressions.BindingStorage, *const zx.ir.Program, void);
    const LowerCall = @import("../flow_compile.zig").Call;
    const Compiler = @import("../flow_compile.zig");
    const entry = traversal;
    const Input = entry.ValueInput;
    const OpenedField = @FieldType(Input, "opened");
    const Lengths = zx.facade.DerefOne(@FieldType(Input, "lengths"));
    const WalkField = @FieldType(Input, "walk");
    const ResultRows = zx.facade.DerefOptional(@FieldType(Input, "results"));
    const Reply = zx.facade.DerefOptional(@FieldType(Input, "reply"));
    const CallPrepared = zx.facade.DerefOptional(@FieldType(Reply, "call_prepared"));
    const LoopPredicate = zx.facade.DerefOptional(@FieldType(CallPrepared, "loop_predicate"));
    const LoopTypes = zx.facade.DerefOne(@FieldType(LoopPredicate, "types"));
    const SelectionReply = zx.facade.DerefOptional(@FieldType(Reply, "selection"));
    const Subject = zx.facade.DerefOne(@FieldType(SelectionReply, "subject"));
    const CaseView = zx.facade.DerefOptional(std.meta.Elem(@FieldType(SelectionReply, "labels")));
    const OptionalTruth = zx.facade.DerefOptional(@FieldType(Reply, "label"));
    const CaseRefine = zx.facade.DerefOptional(@FieldType(OptionalTruth, "union_case"));
    const OptionalId = zx.facade.DerefOptional(@FieldType(Reply, "call_committed"));
    const ParallelWriteCheck = zx.facade.DerefOptional(@FieldType(OptionalId, "parallel_check"));
    const Purity = @FieldType(ParallelWriteCheck, "purity");
    const Error = error{ OutOfMemory, InternalOverflow, InvalidSource, InvalidFlow };
    const Step = entry.ValueOutput;
    const Effects = zx.facade.DerefOne(@FieldType(Step, "effects"));

    pub const View = zx.facade.DerefOne(@FieldType(Step, "active"));

    const State = struct {
        target: *Lowering,
        call: LowerCall = undefined,
        plan: *const Plan,
        task: Compiler.TaskOutput = undefined,
        return_value: *const zx.ir.Program = undefined,
        case_label: ?*const zx.ir.Program = null,
        loop_predicate: LoopPredicate = undefined,
        loop_types: LoopTypes = undefined,
        active: TraversalRuntime.View = undefined,
        slots: [2]*usize,
        lengths: [2]Lengths = undefined,
        lengths_slot: u1 = 0,
        results: ResultRows,
        subject: Subject = undefined,
        selection_reply: SelectionReply = undefined,
        inline_provider_task: ?struct { unit: u32, name: []const u8, value: *const zx.ir.Program } = null,
        provider_exit_step: bool = false,
        fn refreshLengths(self: *State) *const Lengths {
            self.lengths_slot ^= 1;
            const slot = &self.lengths[self.lengths_slot];
            slot.* = .{ .bindings = self.slots[0].*, .facts = self.slots[1].* };
            self.results.row = self.target.work.next_binding;

            return slot;
        }
        fn shrink(self: *State, slot: usize, length: u64) void {
            const target = self.slots[slot];

            std.debug.assert(length <= target.*);

            target.* = @intCast(length);

            if (slot == 0) {
                self.target.work.shrinkContextScope(@intCast(length));
            }
        }
    };

    pub fn lower(compiler: *Compiler, body: Unit) Compiler.Error!u32 {
        var state: Lowering = .{ .work = compiler, .memory = compiler.binding_allocator };

        defer state.deinit();

        const prepended = compiler.prepended_steps;
        compiler.prepended_steps = 0;

        const root = try reserve(compiler, body);

        std.debug.assert(prepended == 0 or root.target_first == prepended);
        run(&state, compiler.plan, root) catch |err| return @errorCast(err);

        return compiler.compiled.unit(compiler.binding_allocator, root.target_first - prepended, root.count + prepended, true);
    }
    fn reserve(compiler: *Compiler, unit: Unit) std.mem.Allocator.Error!Opened {
        return begin(unit, try compiler.compiled.reserveSteps(compiler.binding_allocator, unit.count));
    }
    fn run(target: *Lowering, plan: *const Plan, root: Opened) Error!void {
        var state: State = .{
            .target = target,
            .plan = plan,
            .slots = .{ &target.work.bindings.len, &target.work.nonnull.items.len },
            .results = .{ .row = undefined, .types = @ptrCast(target.work.results.types) },
        };

        const memory = target.memory;
        var scratch_buf: [2048]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(memory);

        defer arena.deinit();

        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());
        const alloc = fallback.allocator();
        const initial_lengths = state.refreshLengths();
        const empty_walk: zx.facade.DerefOne(WalkField) = .{ .frames = &.{} };

        var reply_buf: struct {
            val: Reply = undefined,
            call_prepared: CallPrepared = undefined,
            id: OptionalId = undefined,
            parallel_check: ParallelWriteCheck = undefined,
            purity_bind: Compiler.ParallelTask.PurityBinder(Purity) = .{},
            truth: OptionalTruth = undefined,
            case_view: CaseView = undefined,
            union_case: CaseRefine = undefined,
            task_fin: zx.facade.DerefOne(@typeInfo(@FieldType(Reply, "task_finished")).optional.child) = undefined,
        } = .{};

        const task_has_output = try alloc.alloc(bool, plan.tasks.len);

        for (task_has_output, plan.tasks) |*slot, task| slot.* = task.output != null;

        var opened = root;

        var input: Input = .{
            .opened = opened,
            .lengths = initial_lengths.*,
            .fallback = @backingInt(Case.Label.Kind.Default),
            .task_has_output = task_has_output,
            .returns = null,
            .results = state.results,
            .kinds = plan.kinds,
            .items = plan.items,
            .walk = empty_walk,
            .pending = null,
            .reply = null,
        };

        while (true) {
            const dispatched = entry.executeCanonical(alloc, input) catch |err| switch (@as(anyerror, err)) {
                error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
                error.OutOfMemory, error.InvalidSource, error.InvalidFlow => return @errorCast(err),
                else => unreachable,
            };

            state.active = dispatched.active;

            const out = dispatched.effects;

            if (out.evaluate_return) |ret| try evaluateFlowReturn(&state, ret.item, ret.returned);
            if (out.write) |write| writeFlowStep(&state, write);
            if (out.open) |open| opened = try openFlowNode(&state, open);

            if (out.push_case) |push| {
                try refineFlowCase(&state, push.row, push.coverage, push.union_fact);

                opened = try pushFlowCase(&state, push);
            }

            if (out.merge_bindings) try mergeFlowParallelBindings(&state);
            if (out.finish_case) |fc| try finishFlowCase(&state, fc.row, fc.facts, fc.bindings);
            if (out.pop) state.target.release(state.active.region);
            if (out.reject_loop) return state.call.rejectLoop(state.target.work);

            if (out.reject_call) |rej| {
                return state.target.work.failAt(state.target.work.inputs.calls.items(.node)[rej.item].location, .unsupported, try state.target.work.allocator.dupe(u8, rej.message));
            }

            if (out.reject_selection) |rej| {
                const source = &state.plan.selections[state.active.item];
                const attribute = if (rej.row) |row| source.cases[@intCast(row)].label.attribute().? else source.subject.*;

                return state.target.work.failAt(attribute.value_location, if (rej.name_error) .name else .type_mismatch, rej.message);
            }

            if (!out.running) return;

            input.opened = opened;
            input.reply = try buildReply(&state, out, &reply_buf, alloc);
            input.lengths = state.refreshLengths().*;
            input.results = state.results;
            input.walk = out.walk;
            input.pending = out.pending;
        }
    }
    fn buildReply(work: *State, out: anytype, buf: anytype, alloc: std.mem.Allocator) Error!@FieldType(Input, "reply") {
        inline for (@typeInfo(Reply).@"struct".field_names) |name| @field(buf.val, name) = null;

        if (out.prepare_call) |item| {
            try prepareFlowCall(work, &buf.call_prepared, item);

            buf.val.call_prepared = buf.call_prepared;
        } else if (out.commit_call) |cc| {
            const committed_id = try commitFlowCall(work, cc);

            buf.id = .{ .id = committed_id, .parallel_check = buildParallelCheck(work, cc, committed_id, buf) };
            buf.val.call_committed = buf.id;
        } else if (out.evaluate_label orelse out.read_label) |row| {
            buf.truth = .{ .truth = null, .union_case = if (out.evaluate_label != null) try buildUnionCase(work, row, buf) else null };
            buf.val.label = buf.truth;
        } else if (out.finish_task) |ft| {
            const compiler = work.target.work;
            const frame = work.active;

            work.task = .{ .body = try compiler.compiled.unit(compiler.binding_allocator, frame.target_first, frame.target_count, false) };

            if (ft.evaluate) |ev| {
                compiler.next_binding = @intCast(ev.next.?);

                try work.task.evaluate(compiler, work.plan.tasks[frame.item].output.?.*, compiler.selectedResult(ev.row, ev.visible));
            }

            work.shrink(0, ft.bindings);

            buf.task_fin = .{ .truth = try work.task.publish(compiler), .body = work.task.body };
            buf.val.task_finished = buf.task_fin;
        } else if (out.check_selection) {
            const target = work.target;
            const frame = work.active;
            const id = target.selections.getLast().subject.output_type;
            const kind = target.work.types.get(id);
            const raw_labels = target.work.compiled.cases.items(.value)[frame.target_first..][0..frame.target_count];
            const views = try alloc.alloc(CaseView, raw_labels.len);
            const labels = try alloc.alloc(std.meta.Elem(@FieldType(SelectionReply, "labels")), raw_labels.len);

            for (raw_labels, views, labels) |maybe_label, *view_slot, *ptr_slot| {
                if (maybe_label) |label| {
                    view_slot.* = packCaseView(label);
                    ptr_slot.* = view_slot.*;
                } else {
                    ptr_slot.* = null;
                }
            }

            work.subject = .{
                .type_id = @backingInt(id),
                .enum_members = switch (kind) {
                    .enumeration => |enum_type| enum_type.members.len,
                    .tagged_union => |union_type| union_type.variants.len,
                    else => null,
                },
                .case_count = frame.target_count,
            };

            work.selection_reply = .{ .subject = work.subject, .labels = labels };
            buf.val.selection = work.selection_reply;
        } else return null;

        return buf.val;
    }
    fn packCaseView(label: *const zx.ir.Program) CaseView {
        return .{ .control = zx.columns.pointer(@FieldType(CaseView, "control"), label.body.control), .expressions = zx.columns.pointer(@FieldType(CaseView, "expressions"), &label.expressions), .root = if (label.body.root) |root| @backingInt(root) else null };
    }
    fn buildParallelCheck(work: *State, cc: anytype, committed_id: ?u32, buf: anytype) @FieldType(OptionalId, "parallel_check") {
        const cid = committed_id orelse return null;

        if (cc.parallel or work.target.work.inputs.calls.items(.dispatch)[cc.item] != null or work.target.work.tx_depth == 0) return null;

        const callee = &work.target.work.calls.items[cid].callee;

        if (std.mem.indexOfScalar(bool, callee.stores.writable, true) == null) return null;

        buf.parallel_check = .{
            .item = cc.item,
            .root_parallel_values = callee.body.control.parallel_values,
            .fn_controls = zx.columns.slice(@FieldType(@TypeOf(buf.parallel_check), "fn_controls"), callee.functions.control),
            .purity = buf.purity_bind.bind(callee, null),
        };

        return buf.parallel_check;
    }
    fn buildUnionCase(work: *State, row: u64, buf: anytype) Error!@FieldType(OptionalTruth, "union_case") {
        try evaluateFlowCaseLabel(work, row);

        const label = work.case_label orelse return null;
        const compiler = work.target.work;
        const sel = &work.target.selections.items[work.target.selections.items.len - 1];
        const subject_type = compiler.types.get(sel.subject.output_type);

        if (subject_type != .tagged_union) return null;

        const subject_path = (try @import("../expression.zig").Scope.pathText(compiler.binding_allocator, &sel.parsed)) orelse return null;

        buf.case_view = packCaseView(label);
        buf.union_case = .{ .label = buf.case_view, .variant_names = subject_type.tagged_union.variants.names, .subject_path = subject_path };

        return buf.union_case;
    }
    fn commitFlowCall(work: *State, cc: anytype) Error!?u32 {
        if (cc.has_loop) try work.call.lowerLoop(work.target.work, cc.loop_field);

        if (cc.has_input) {
            try work.call.bindGetters(work.target.work);
            try work.call.argument(work.target.work);
        } else try work.call.unit(work.target.work);

        const id = try registerFlowCall(work, cc);

        if (id) |val| if (cc.parallel) try work.target.work.checkParallelCall(cc.item, val);

        return id;
    }
    fn prepareFlowCall(state: *State, reply: *CallPrepared, item: u32) Error!void {
        const work = &state.call;
        const compiler = state.target.work;

        try LowerCall.prepare(compiler, item, work);

        const flag = work.input != null;
        var predicate_ptr: @FieldType(CallPrepared, "loop_predicate") = null;

        if (work.loop_condition) |predicate| {
            const callee = work.invocation.callee;

            state.loop_types = zx.columns.view(LoopTypes, compiler.types);

            state.loop_predicate = .{
                .predicate = predicate.value,
                .input_type = @backingInt(callee.input_type),
                .output_type = @backingInt(callee.output_type),
                .keywords = std.zig.Token.keywords.keys(),
                .types = state.loop_types,
            };

            predicate_ptr = state.loop_predicate;
        }

        reply.* = .{ .flag = flag, .loop_predicate = predicate_ptr };
    }

    fn registerFlowCall(state: *State, commit: anytype) Error!?u32 {
        state.inline_provider_task = null;
        state.provider_exit_step = false;

        state.shrink(0, commit.bindings);

        state.target.work.next_binding = @intCast(commit.next.?);
        const disp_opt = state.target.work.inputs.calls.items(.dispatch)[commit.item];

        if (!commit.parallel) {
            if (disp_opt) |disp| {
                if (disp.provider_scope == .exit) {
                    state.target.work.popContextScope();

                    const exit_act = state.target.work.popRefExitScope();

                    if (exit_act.dispose_fn_id != null) {
                        const loc = state.target.work.inputs.calls.items(.node)[commit.item].location;
                        const dispose_id = try state.target.work.buildRefDisposeCall(exit_act, loc);

                        state.provider_exit_step = true;

                        return dispose_id;
                    }

                    return null;
                }
            }
        }

        var res = state.target.work.selectedResult(commit.row, commit.visible);
        var pctx_prov: ?@import("../module_compile.zig").PctxProvider = null;

        for (state.target.work.inputs.pctx_providers) |pp| {
            if (pp.call_idx == commit.item) {
                pctx_prov = pp;

                break;
            }
        }

        if (pctx_prov) |pp| {
            res = .{
                .name = try std.fmt.allocPrint(state.target.work.binding_allocator, "__pctx_bind_{d}", .{commit.item}),
                .type_id = pp.value_type,
            };
        }

        if (!commit.parallel) {
            if (disp_opt) |disp| {
                if (disp.provider_ref != null and state.target.work.captures != null) {
                    try state.target.work.isolated_ref_types.append(state.target.work.binding_allocator, @backingInt(disp.provider_ref_type.?));
                }

                if (disp.provider_ref_mode == .value) {
                    if (pctx_prov) |pp| {
                        try res.publish(state.target.work.binding_allocator, state.target.outputs(&state.target.work.bindings, commit.parallel));

                        if (disp.provider_scope == .enter) {
                            try state.target.work.pushContextScope();

                            try state.target.work.pushRefExitScope(.{
                                .binding_name = res.name,
                                .ref_type = res.type_id,
                                .dispose_fn_id = disp.provider_ref_dispose_fn,
                            });
                        }

                        if (res.name) |bname| {
                            try state.target.work.pushContext(pp.identity, bname, state.target.work.bindings.len);

                            const empty_unit = try state.target.work.compiled.unit(state.target.work.binding_allocator, 0, 0, false);

                            state.inline_provider_task = .{
                                .unit = empty_unit,
                                .name = bname,
                                .value = try state.target.work.keep(state.call.invocation.argument),
                            };
                        }

                        return 0;
                    }
                }
            }
        }

        const call_id = try state.call.publish(state.target.work, state.target.outputs(&state.target.work.bindings, commit.parallel), res);

        if (!commit.parallel) {
            if (disp_opt) |disp| {
                if (disp.tx_op == .begin) state.target.work.tx_depth += 1 else if (disp.tx_op == .commit) state.target.work.tx_depth -|= 1;

                if (disp.provider_scope == .enter) {
                    try state.target.work.pushContextScope();

                    try state.target.work.pushRefExitScope(if (disp.provider_ref != null) .{
                        .binding_name = res.name,
                        .ref_type = res.type_id,
                        .dispose_fn_id = disp.provider_ref_dispose_fn,
                    } else .{});
                }

                if (disp.provider_context) |ctx_id| {
                    if (res.name) |bname| {
                        try state.target.work.pushContext(ctx_id, bname, state.target.work.bindings.len);
                    }
                }

                if (pctx_prov) |pp| {
                    if (res.name) |bname| {
                        try state.target.work.pushContext(pp.identity, bname, state.target.work.bindings.len);
                    }
                }
            }
        }

        return call_id;
    }
    fn evaluateFlowReturn(state: *State, item: u32, _: bool) Error!void {
        const compiler = state.target.work;
        const retain_return = state.active.region == .Root and compiler.retain_metadata;
        state.return_value = try compiler.keep(try compiler.value(state.plan.results[item], compiler.output_type, retain_return));

        if (retain_return) compiler.root_return = state.return_value;
    }
    fn writeFlowStep(state: *State, write: anytype) void {
        const target = state.target;

        if (state.inline_provider_task) |ipt| {
            state.inline_provider_task = null;

            target.work.compiled.steps.set(@intCast(write.index), .{
                .kind = .Task,
                .output = .Constant,
                .first = ipt.unit,
                .count = 0,
                .exhaustive = false,
                .skipped = false,
                .is_provider_exit = false,
                .name = ipt.name,
                .value = ipt.value,
            });

            return;
        }

        const kind = write.kind;
        const task = if (kind == .Task) &state.task else null;
        const is_exit = state.provider_exit_step;
        state.provider_exit_step = false;

        target.work.compiled.steps.set(@intCast(write.index), .{
            .kind = @fromBackingInt(@backingInt(kind)),
            .output = @fromBackingInt(@backingInt(write.output)),
            .first = write.first,
            .count = write.count,
            .exhaustive = write.exhaustive,
            .skipped = false,
            .is_provider_exit = is_exit,
            .name = if (task) |value| value.name() else null,
            .value = switch (kind) {
                .Return => state.return_value,
                .Task => state.task.value,
                .Selection => target.selections.getLast().subject,
                else => null,
            },
        });
    }

    fn openFlowNode(state: *State, open: anytype) Error!Opened {
        if (open.action == .OpenSelection) return openSelection(state, open.item);

        const parallel_task = open.action == .OpenParallelTask;

        if (open.action == .OpenParallel) {
            const unit = state.plan.groups[open.item];

            try state.target.parallels.append(state.target.memory, .empty);

            return begin(unit, try Flow.index(state.target.work.calls.items.len));
        }

        const task = &state.plan.tasks[open.item];

        if (!parallel_task) return try reserve(state.target.work, task.body);

        _ = try Compiler.ParallelTask.compile(state.target.work, task, state.target.outputs(&state.target.work.bindings, true));

        return begin(.{}, 0);
    }
    fn openSelection(state: *State, item: u32) Error!Opened {
        const source = &state.plan.selections[item];
        const count = try Flow.index(source.cases.len);
        const attribute = source.subject.*;
        var opened = begin(.{ .count = count }, 0);
        const compiler = state.target.work;
        var parsed = try Expression.parseBorrowed(compiler.scratch, attribute, compiler.owner);

        errdefer parsed.deinit();

        const subject = try compiler.keep(try compiler.valueParsed(&parsed, attribute, null, false));
        opened.target_first = try compiler.compiled.reserveCases(compiler.binding_allocator, count);

        try state.target.selections.append(state.target.memory, .{ .parsed = parsed, .subject = subject, .labels = {} });

        return opened;
    }
    fn evaluateFlowCaseLabel(state: *State, row: u64) Error!void {
        const selected = state.plan.selections[state.active.item];
        const attribute = selected.cases[@intCast(row)].label.attribute();
        const compiler = state.target.work;
        const subject_type = state.target.selections.getLast().subject.output_type;
        const is_union = compiler.types.get(subject_type) == .tagged_union;
        state.case_label = if (attribute) |from| try compiler.keep(try compiler.caseLabel(from, subject_type, is_union)) else null;
    }
    fn refineFlowCase(state: *State, row: u64, coverage: anytype, union_fact: ?[]const u8) Error!void {
        const selected = &state.plan.selections[state.active.item].cases[@intCast(row)];

        if (coverage) |update| selected.truth = update.truth;

        const compiler = state.target.work;
        const sel = &state.target.selections.items[state.target.selections.items.len - 1];

        if (selected.truth) |truth| {
            Condition.assumeParsed(compiler.allocator, &sel.parsed, truth, compiler.conditionScope()) catch |err| {
                if (err == error.OutOfMemory) return err;

                return error.InvalidFlow;
            };

            return;
        }

        if (union_fact) |fact| {
            try compiler.nonnull.append(compiler.allocator, try compiler.binding_allocator.dupe(u8, fact));
        }
    }
    fn pushFlowCase(state: *State, push: anytype) Error!Opened {
        const unit = state.plan.selections[state.active.item].cases[@intCast(push.row)].body;
        const compiler = state.target.work;

        compiler.compiled.cases.items(.value)[@intCast(push.destination)] = state.case_label;

        return reserve(compiler, unit);
    }
    fn mergeFlowParallelBindings(state: *State) Error!void {
        try state.target.work.checkParallelGroup(@intCast(state.active.target_first), state.plan.groups[state.active.item]);
        try zx.columns.appendRows(&state.target.work.bindings, state.target.work.binding_allocator, state.target.parallels.getLast().slice(), 0);
    }
    fn finishFlowCase(state: *State, row: ?u64, facts: u64, bindings: u64) std.mem.Allocator.Error!void {
        if (row) |item| {
            const compiler = state.target.work;
            const frame = state.active;

            compiler.compiled.cases.items(.body)[@intCast(item)] = try compiler.compiled.unit(compiler.binding_allocator, frame.target_first, frame.target_count, true);
        }

        state.shrink(1, facts);
        state.shrink(0, bindings);
    }
};
