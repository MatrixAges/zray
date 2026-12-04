const std = @import("std");
const zx = @import("zx");
const rx = @import("rx");
const Flow = @import("../program.zig").Flow;
const frontend = @import("frontend");
const traversal = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxTraverseFlow", "rx_traverse_flow");
pub const Kind = std.meta.Elem(@FieldType(std.meta.Child(traversal.Input), "kinds"));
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
pub const Opened = std.meta.Child(@FieldType(TraversalRuntime.Input, "opened"));

pub fn begin(unit: Unit, target_first: u32) Opened {
    return .{ .first = unit.first, .count = unit.count, .target_first = target_first, .labels = &empty_labels, .parent = null };
}

const empty_labels: std.meta.Child(@FieldType(Opened, "labels")) = .{ .bytes = &.{}, .count = 0, .offset = 0, .stride = 0 };

pub fn declareLabels(allocator: std.mem.Allocator, cases: []const Case) std.mem.Allocator.Error!@FieldType(Opened, "labels") {
    const column = try allocator.create(std.meta.Child(@FieldType(Opened, "labels")));
    const labels = zx.memory.borrowNestedColumn(Case.Label.Kind, &.{ "label", "kind" }, cases);
    column.* = zx.columns.view(@TypeOf(column.*), labels);

    return column;
}

pub const infer = TraversalRuntime.infer;
pub const lower = TraversalRuntime.lower;

pub fn retain(allocator: std.mem.Allocator, plan: anytype) std.mem.Allocator.Error!Plan {
    const results = try allocator.alloc(rx.ast.Attribute, plan.results.len);
    const tasks = try allocator.alloc(Task, plan.tasks.len);
    const groups = try allocator.alloc(Unit, plan.groups.len);
    const selections = try allocator.alloc(Selection, plan.selections.len);
    const cases = try allocator.alloc(Case, plan.cases.len);

    for (results, plan.results) |*target, attribute| target.* = borrow(rx.ast.Attribute, attribute).*;

    for (tasks, plan.tasks) |*target, task| target.* = .{
        .id = task.id,
        .node = borrow(rx.ast.Node, task.node),
        .output = if (task.output) |attribute| borrow(rx.ast.Attribute, attribute) else null,
        .body = rowUnit(task),
    };

    for (groups, plan.groups) |*target, group| target.* = rowUnit(group);

    for (cases, plan.cases) |*branch, item| branch.* = .{
        .label = .{
            .kind = @fromBackingInt(@backingInt(item.kind)),
            .source = if (item.source) |attribute| borrow(rx.ast.Attribute, attribute) else null,
        },
        .body = rowUnit(item),
    };

    for (selections, plan.selections) |*target, selection| target.* = .{
        .subject = borrow(rx.ast.Attribute, selection.subject),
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

pub fn borrow(comptime Value: type, bytes: []const u8) *const Value {
    std.debug.assert(bytes.len == @sizeOf(Value));

    return @ptrCast(@alignCast(bytes.ptr));
}

pub const Shorthand = struct {
    const target = @import("../call/target.zig");
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxShortcutLower", "rx_shortcut_lower");
    pub const call_index = 0;

    pub fn call(node: rx.ast.Node) rx.ast.Node {
        const attribute = target.borrowAttribute(node, "fn").?;
        const attributes: *const [1]rx.ast.Attribute = @ptrCast(attribute);

        return .{ .name = "Call", .location = node.location, .attributes = attributes };
    }
    pub fn lower(allocator: std.mem.Allocator, node: rx.ast.Node, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId) std.mem.Allocator.Error!struct { node: rx.ast.Node, input: ?*const rx.ast.Attribute, flow: Plan } {
        const attribute = &node.attributes[0];
        const route = try describe(allocator, node, input_type, output_type);
        var invocation = node;

        if (route.takes_input) {
            const attributes = try allocator.alloc(rx.ast.Attribute, 2);
            attributes[0] = attribute.*;
            attributes[1] = expression(attribute, "in", "$in");
            invocation.attributes = attributes;
        }

        const results = if (route.result) |value|
            try allocator.dupe(rx.ast.Attribute, &.{expression(attribute, "value", value)})

        else
            &.{};

        const root: Unit = .{ .count = @intCast(route.kinds.len) };
        const kinds = zx.columns.slice([]const Kind, route.kinds);

        return .{
            .node = invocation,
            .input = if (route.takes_input) &invocation.attributes[1] else null,
            .flow = .{ .root = root, .kinds = kinds, .items = route.items, .results = results },
        };
    }

    const Route = @typeInfo(@TypeOf(rule.executeIn(undefined, undefined))).error_union.payload;

    fn describe(allocator: std.mem.Allocator, node: rx.ast.Node, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId) std.mem.Allocator.Error!Route {
        return rule.executeIn(allocator, &.{
            .ports = &.{ .input_type = @backingInt(input_type), .output_type = @backingInt(output_type) },
            .function_name = @import("../call.zig").result_name.resolve(node).name,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => unreachable,
        };
    }

    fn expression(attribute: *const rx.ast.Attribute, name: []const u8, value: []const u8) rx.ast.Attribute {
        return .{
            .name = name,
            .value = value,
            .kind = .expression,
            .location = attribute.location,
            .value_location = attribute.value_location,
        };
    }
};

const TraversalRuntime = struct {
    const Walker = @import("constraints.zig").Walker;
    const Scope = @import("../inference/scope.zig");
    const Condition = @import("../expression.zig").Condition;
    const Expression = @import("../expression.zig").ParsedAttribute;
    const Resources = @import("flow/resources.zig").Resources;
    const Inference = Resources(Walker, Scope.Storage, @import("../inference/types.zig").Id, Condition.Cases);
    const Lowering = Resources(Compiler, frontend.expressions.BindingStorage, *const zx.ir.Program, void);
    const Host = union(enum) { inference: *Inference, lowering: *Lowering };
    const InferCall = @import("constraints.zig").Call;
    const LowerCall = @import("../flow_compile.zig").Call;
    const Compiler = @import("../flow_compile.zig");
    const entry = traversal;
    const Input = std.meta.Child(entry.Input);
    const Reply = std.meta.Child(@typeInfo(@FieldType(Input, "reply")).optional.child);
    const CallPrepared = std.meta.Child(@typeInfo(@FieldType(Reply, "call_prepared")).optional.child);
    const LoopPredicate = std.meta.Child(@typeInfo(@FieldType(CallPrepared, "loop_predicate")).optional.child);
    const LoopTypes = std.meta.Child(@FieldType(LoopPredicate, "types"));
    const Subject = std.meta.Child(@typeInfo(@FieldType(Reply, "selection")).optional.child);
    const CaseView = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(@typeInfo(@FieldType(Reply, "selection_label")).optional.child), "label")).optional.child);
    const Error = error{ OutOfMemory, InvalidSource, InvalidFlow };
    const Step = std.meta.Child(entry.Output);
    const Effects = std.meta.Child(@FieldType(Step, "effects"));
    pub const View = std.meta.Child(@FieldType(Step, "active"));
    const Lengths = std.meta.Child(@FieldType(Input, "lengths"));
    const Saved = std.meta.Child(@typeInfo(@FieldType(Input, "returns")).optional.child);
    const ResultRows = std.meta.Child(@typeInfo(@FieldType(Input, "results")).optional.child);

    const State = struct {
        target: Host,
        call: union(enum) { inference: InferCall, lowering: LowerCall },
        plan: *const Plan,
        task: Compiler.TaskOutput = undefined,
        return_value: *const zx.ir.Program = undefined,
        case_label: ?*const zx.ir.Program = null,
        loop_predicate: LoopPredicate = undefined,
        loop_types: LoopTypes = undefined,
        active: *const TraversalRuntime.View = undefined,
        returned: Saved = .{ .output = 0, .returned = false, .child_returned = false },
        slots: [2]*usize,
        lengths: [2]Lengths = undefined,
        lengths_slot: u1 = 0,
        results: ?ResultRows,
        subject: Subject = undefined,
        selection_labels: []const ?*const zx.ir.Program = &.{},
        label_view: CaseView = undefined,
        fn refreshLengths(self: *State) *const Lengths {
            self.lengths_slot ^= 1;

            const slot = &self.lengths[self.lengths_slot];

            slot.* = .{ .bindings = self.slots[0].*, .facts = self.slots[1].* };

            if (self.results) |*results| results.row = self.target.lowering.work.next_binding;

            return slot;
        }
        fn shrink(self: *State, slot: usize, length: u64) void {
            const target = self.slots[slot];

            std.debug.assert(length <= target.*);

            target.* = @intCast(length);
        }
    };
    pub fn infer(walker: *Walker) zx.Error!void {
        var state: Inference = .{ .work = walker, .memory = walker.expression.scope };

        defer state.deinit();

        const plan = &walker.module.plan;

        run(.{ .inference = &state }, plan, begin(plan.root, 0)) catch |err| return @errorCast(err);
    }
    pub fn lower(compiler: *Compiler, body: Unit) Compiler.Error!u32 {
        var state: Lowering = .{ .work = compiler, .memory = compiler.binding_allocator };

        defer state.deinit();

        const root = try reserve(compiler, body);

        run(.{ .lowering = &state }, compiler.plan, root) catch |err| return @errorCast(err);

        return compiler.compiled.unit(compiler.binding_allocator, root.target_first, root.count, true);
    }
    fn reserve(compiler: *Compiler, unit: Unit) std.mem.Allocator.Error!Opened {
        return begin(unit, try compiler.compiled.reserveSteps(compiler.binding_allocator, unit.count));
    }
    fn run(target: Host, plan: *const Plan, root: Opened) Error!void {
        const inference = target == .inference;

        var state: State = .{
            .target = target,
            .plan = plan,
            .call = if (inference) .{ .inference = undefined } else .{ .lowering = undefined },
            .slots = if (inference)
                .{ &target.inference.work.expression.bindings.len, &target.inference.work.expression.nonnull.items.len }
            else
                .{ &target.lowering.work.bindings.len, &target.lowering.work.nonnull.items.len },
            .results = if (inference) null else .{ .row = undefined, .types = @ptrCast(target.lowering.work.results.types) },
        };

        const memory = switch (target) { inline else => |host| host.memory };
        var scratch_buf: [2048]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(memory);

        defer arena.deinit();

        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());
        const alloc = fallback.allocator();
        const initial_lengths = state.refreshLengths();
        var empty_walk: std.meta.Child(@FieldType(Input, "walk")) = .{ .frames = &.{} };

        var reply_buf: struct {
            val: Reply = undefined,
            call_prepared: CallPrepared = undefined,
            id: std.meta.Child(@typeInfo(@FieldType(Reply, "call_committed")).optional.child) = undefined,
            truth: std.meta.Child(@typeInfo(@FieldType(Reply, "label")).optional.child) = undefined,
            task_fin: std.meta.Child(@typeInfo(@FieldType(Reply, "task_finished")).optional.child) = undefined,
            sel_label: std.meta.Child(@typeInfo(@FieldType(Reply, "selection_label")).optional.child) = undefined,
        } = .{};

        var opened = root;

        var input: Input = .{
            .opened = &opened,
            .lengths = initial_lengths,
            .fallback = @backingInt(Case.Label.Kind.Default),
            .returns = if (inference) &state.returned else null,
            .results = if (state.results) |*results| results else null,
            .kinds = plan.kinds,
            .items = plan.items,
            .walk = &empty_walk,
            .pending = null,
            .reply = null,
        };

        while (true) {
            const dispatched = entry.executeIn(alloc, &input) catch |err| switch (@as(anyerror, err)) {
                error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                error.OutOfMemory, error.InvalidSource, error.InvalidFlow => return @errorCast(err),
                else => unreachable,
            };

            state.active = dispatched.active;

            const out = dispatched.effects;

            if (out.evaluate_return) |ret| try evaluateFlowReturn(&state, ret.item, ret.returned);
            if (out.write) |write| writeFlowStep(&state, write);
            if (out.open) |open| opened = try openFlowNode(&state, open, alloc);

            if (out.push_case) |push| {
                try refineFlowCase(&state, push.row, push.coverage);

                opened = try pushFlowCase(&state, push);
            }

            if (out.merge_bindings) try mergeFlowParallelBindings(&state);
            if (out.finish_case) |fc| try finishFlowCase(&state, fc.row, fc.facts, fc.bindings);

            if (out.bind_task_output) |bt| {
                if (bt.request) |req| try requestParallelTaskOutput(&state, req.value, req.returned);
                try bindFlowTaskOutput(&state, bt.parallel, bt.value, bt.bindings);
            }

            if (out.pop) switch (state.target) {
                inline else => |flow_target| flow_target.release(state.active.region),
            };

            if (out.reject_loop) return state.call.lowering.rejectLoop(state.target.lowering.work);
            if (out.reject_selection) |rej| return rejectSelection(&state, rej);
            if (!out.running) return;

            input.reply = try buildReply(&state, out, &reply_buf);
            input.lengths = state.refreshLengths();

            if (inference) state.returned.child_returned = target.inference.work.returned;

            input.walk = out.walk;
            input.pending = out.pending;
        }
    }
    fn buildReply(work: *State, out: *const Effects, buf: anytype) Error!?*const Reply {
        inline for (@typeInfo(Reply).@"struct".field_names) |name| @field(buf.val, name) = null;

        if (out.prepare_call) |item| {
            try prepareFlowCall(work, &buf.call_prepared, item);

            buf.val.call_prepared = &buf.call_prepared;
        } else if (out.commit_call) |cc| {
            buf.id = .{ .id = try commitFlowCall(work, cc) };
            buf.val.call_committed = &buf.id;
        } else if (out.evaluate_label orelse out.read_label) |row| {
            buf.truth = .{ .truth = if (out.evaluate_label != null) try evaluateFlowCaseLabel(work, row) else try readFlowConditionLabel(work, row) };
            buf.val.label = &buf.truth;
        } else if (out.infer_task_output) |req| {
            buf.id = .{ .id = try inferFlowTaskOutput(work, req.parallel, req.default_type) };
            buf.val.task_output = &buf.id;
        } else if (out.prepare_task_output) {
            const compiler = work.target.lowering.work;
            const frame = work.active;
            work.task = .{ .body = try compiler.compiled.unit(compiler.binding_allocator, frame.target_first, frame.target_count, false) };
            buf.val.task_prepared = work.plan.tasks[frame.item].output != null;
        } else if (out.finish_task) |ft| {
            if (ft.evaluate) |ev| try evaluateFlowTaskOutput(work, ev.row, ev.visible, ev.next);

            buf.task_fin = .{ .truth = try finishLoweredFlowTask(work, ft.bindings), .body = work.task.body };
            buf.val.task_finished = &buf.task_fin;
        } else if (out.check_selection) {
            const target = work.target.lowering;
            const frame = work.active;
            const id = target.selections.getLast().subject.output_type;
            const kind = target.work.types.get(id);
            work.selection_labels = target.work.compiled.cases.items(.value)[frame.target_first..][0..frame.target_count];

            work.subject = .{
                .type_id = @backingInt(id), .enum_members = if (kind == .enumeration) kind.enumeration.members.len else null,
                .case_count = frame.target_count,
            };

            buf.val.selection = &work.subject;
        } else if (out.read_selection_label) |row| {
            buf.sel_label = .{ .label = if (work.selection_labels[@intCast(row)]) |label| label: {
                work.label_view = .{
                    .control = zx.columns.pointer(@FieldType(CaseView, "control"), label.body.control),
                    .expressions = zx.columns.pointer(@FieldType(CaseView, "expressions"), &label.expressions),
                    .root = if (label.body.root) |root| @backingInt(root) else null,
                };

                break :label &work.label_view;
            } else null };

            buf.val.selection_label = &buf.sel_label;
        } else return null;

        return &buf.val;
    }
    fn commitFlowCall(work: *State, cc: anytype) Error!?u32 {
        if (cc.has_loop) try work.call.lowering.lowerLoop(work.target.lowering.work, cc.loop_field);

        if (cc.has_input) {
            try callEffect(work, "bindGetters");
            try callEffect(work, "argument");
        } else try callEffect(work, "unit");

        const id = try registerFlowCall(work, cc);

        if (id) |val| if (cc.parallel) try work.target.lowering.work.checkParallelCall(cc.item, val);

        return id;
    }
    fn prepareFlowCall(state: *State, reply: *CallPrepared, item: u32) Error!void {
        var flag = false;
        var predicate_ptr: ?*const LoopPredicate = null;

        switch (state.target) {
            .inference => |target| {
                try InferCall.prepare(target.work, item, &state.call.inference);

                flag = state.call.inference.invocation.input != null;
            },
            .lowering => |target| {
                const work = &state.call.lowering;
                const compiler = target.work;

                try LowerCall.prepare(compiler, item, work);

                flag = work.input != null;

                if (work.loop_condition) |predicate| {
                    const callee = work.invocation.callee;

                    state.loop_types = zx.columns.view(LoopTypes, compiler.types);

                    state.loop_predicate = .{
                        .predicate = predicate.value,
                        .input_type = @backingInt(callee.input_type),
                        .output_type = @backingInt(callee.output_type),
                        .keywords = std.zig.Token.keywords.keys(),
                        .types = &state.loop_types,
                    };

                    predicate_ptr = &state.loop_predicate;
                }
            },
        }

        reply.* = .{ .flag = flag, .loop_predicate = predicate_ptr };
    }

    fn callEffect(state: *State, comptime method: []const u8) Error!void {
        switch (state.target) {
            .inference => |target| try @field(InferCall, method)(&state.call.inference, target.work),
            .lowering => |target| try @field(LowerCall, method)(&state.call.lowering, target.work),
        }
    }

    fn registerFlowCall(state: *State, commit: anytype) Error!?u32 {
        state.shrink(0, commit.bindings);

        switch (state.target) {
            .inference => |target| try state.call.inference.publish(target.work, target.outputs(&target.work.expression.bindings, commit.parallel)),
            .lowering => |target| {
                target.work.next_binding = @intCast(commit.next.?);

                return try state.call.lowering.publish(target.work, target.outputs(&target.work.bindings, commit.parallel), target.work.selectedResult(commit.row, commit.visible));
            },
        }

        return null;
    }
    fn evaluateFlowReturn(state: *State, item: u32, returned: bool) Error!void {
        switch (state.target) {
            .inference => |target| {
                try target.work.inferReturn(target.work.module.plan.results[item]);

                target.work.returned = returned;
            },
            .lowering => |target| {
                const compiler = target.work;
                const retain_return = state.active.region == .Root and compiler.retain_metadata;
                state.return_value = try compiler.keep(try compiler.value(state.plan.results[item], compiler.output_type, retain_return));

                if (retain_return) compiler.root_return = state.return_value;
            },
        }
    }
    fn writeFlowStep(state: *State, write: anytype) void {
        const target = state.target.lowering;
        const kind = write.kind;
        const task = if (kind == .Task) &state.task else null;

        target.work.compiled.steps.set(@intCast(write.index), .{
            .kind = @fromBackingInt(@backingInt(kind)), .output = @fromBackingInt(@backingInt(write.output)),
            .first = write.first, .count = write.count, .exhaustive = write.exhaustive,
            .name = if (task) |value| value.name() else null,
            .value = switch (kind) {
                .Return => state.return_value,
                .Task => state.task.value,
                .Selection => target.selections.getLast().subject,
                else => null,
            },
        });
    }
    fn openFlowNode(state: *State, open: anytype, allocator: std.mem.Allocator) Error!Opened {
        if (open.action == .OpenSelection) return openSelection(state, open.item, allocator);

        const parallel_task = open.action == .OpenParallelTask;

        if (open.action == .OpenParallel) {
            const unit = state.plan.groups[open.item];

            return switch (state.target) {
                inline else => |target| parallel: {
                    try target.parallels.append(target.memory, .empty);

                    const first = if (@TypeOf(target) == *Lowering) try Flow.index(target.work.calls.items.len) else 0;

                    break :parallel begin(unit, first);
                },
            };
        }

        const task = &state.plan.tasks[open.item];

        return switch (state.target) {
            .inference => |target| opened: {
                var result = begin(task.body, 0);
                const walker = target.work;

                if (parallel_task) {
                    const saved = try allocator.create(Saved);
                    saved.* = .{ .output = @backingInt(walker.output), .returned = walker.returned, .child_returned = false };
                    result.parent = saved;

                    try walker.enterParallelTask(task);
                }

                break :opened result;
            },
            .lowering => |target| opened: {
                if (!parallel_task) break :opened try reserve(target.work, task.body);

                _ = try Compiler.ParallelTask.compile(target.work, task, target.outputs(&target.work.bindings, true));

                break :opened begin(.{}, 0);
            },
        };
    }
    fn openSelection(state: *State, item: u32, allocator: std.mem.Allocator) Error!Opened {
        const source = &state.plan.selections[item];
        const count = try Flow.index(source.cases.len);
        const attribute = source.subject.*;
        var opened = begin(.{ .count = count }, 0);
        opened.labels = try declareLabels(allocator, source.cases);

        switch (state.target) {
            .inference => |target| {
                var selection = try target.work.openSelection(attribute);

                errdefer selection.parsed.deinit();

                try target.selections.append(target.memory, .{ .parsed = selection.parsed, .subject = selection.subject, .labels = selection.labels });
            },
            .lowering => |target| {
                const compiler = target.work;
                var parsed = try Expression.read(compiler.scratch, attribute, compiler.owner, null);

                errdefer parsed.deinit();

                const subject = try compiler.keep(try compiler.valueParsed(parsed.parsed(), attribute, null, false));
                opened.target_first = try compiler.compiled.reserveCases(compiler.binding_allocator, count);

                try target.selections.append(target.memory, .{ .parsed = parsed, .subject = subject, .labels = {} });
            },
        }

        return opened;
    }
    fn evaluateFlowCaseLabel(state: *State, row: u64) Error!?bool {
        const selected = state.plan.selections[state.active.item];
        const attribute = selected.cases[@intCast(row)].label.attribute();

        switch (state.target) {
            .inference => |target| {
                const selection = &target.selections.items[target.selections.items.len - 1];

                return target.work.labelSelection(attribute orelse return null, selection.subject, &selection.labels);
            },
            .lowering => |target| {
                const compiler = target.work;
                state.case_label = if (attribute) |from| try compiler.keep(try compiler.value(from, target.selections.getLast().subject.output_type, false)) else null;
            },
        }

        return null;
    }
    fn readFlowConditionLabel(state: *State, row: u64) std.mem.Allocator.Error!?bool {
        const target = state.target.inference;
        const label = state.plan.selections[state.active.item].cases[@intCast(row)].label;
        const labels = &target.selections.items[target.selections.items.len - 1].labels;

        return labels.lookAhead(label.attribute().?);
    }
    fn refineFlowCase(state: *State, row: u64, coverage: anytype) Error!void {
        const selected = &state.plan.selections[state.active.item].cases[@intCast(row)];

        if (coverage) |update| selected.truth = update.truth;

        const truth = selected.truth orelse return;

        const parsed = switch (state.target) {
            inline else => |target| target.selections.items[target.selections.items.len - 1].parsed.parsed(),
        };

        const backing, const scope = switch (state.target) {
            .inference => |target| .{ target.work.expression.graph.scratch, target.work.expression.conditionScope() },
            .lowering => |target| .{ target.work.allocator, target.work.conditionScope() },
        };

        Condition.assumeParsed(backing, parsed, truth, scope) catch |err| {
            if (state.target == .inference or err == error.OutOfMemory) return err;

            return error.InvalidFlow;
        };
    }
    fn pushFlowCase(state: *State, push: anytype) Error!Opened {
        const unit = state.plan.selections[state.active.item].cases[@intCast(push.row)].body;

        if (state.target == .inference) return begin(unit, 0);

        const compiler = state.target.lowering.work;

        compiler.compiled.cases.items(.value)[@intCast(push.destination)] = state.case_label;

        return reserve(compiler, unit);
    }
    fn rejectSelection(state: *const State, rejection: anytype) Error {
        const source = &state.plan.selections[state.active.item];
        const attribute = if (rejection.row) |row| source.cases[@intCast(row)].label.attribute().? else source.subject.*;

        return state.target.lowering.work.failAt(attribute.value_location, if (rejection.name_error) .name else .type_mismatch, rejection.message);
    }
    fn evaluateFlowTaskOutput(state: *State, row: u64, visible: bool, next: ?u64) Compiler.Error!void {
        const compiler = state.target.lowering.work;

        compiler.next_binding = @intCast(next.?);

        try state.task.evaluate(compiler, state.plan.tasks[state.active.item].output.?.*, compiler.selectedResult(row, visible));
    }
    fn inferFlowTaskOutput(state: *State, parallel: bool, default_type: ?u32) Error!?u32 {
        const target = state.target.inference;
        const walker = target.work;
        const task = &walker.module.plan.tasks[state.active.item];

        if (parallel) {
            if (default_type) |value| try walker.constrainTaskOutput(task, @fromBackingInt(value));

            return @backingInt(walker.output);
        }

        const output = try walker.taskOutput(task);

        return if (output) |value| @backingInt(value) else null;
    }
    fn requestParallelTaskOutput(state: *State, output: u32, returned: bool) Error!void {
        const target = state.target.inference;
        const walker = target.work;
        const task = &walker.module.plan.tasks[state.active.item];

        try walker.requestTaskOutput(task);

        walker.output = @fromBackingInt(output);
        walker.returned = returned;
    }
    fn bindFlowTaskOutput(state: *State, parallel: bool, value: ?u32, bindings: u64) Error!void {
        state.shrink(0, bindings);

        const output = value orelse return;
        const target = state.target.inference;
        const walker = target.work;

        try walker.bindTaskOutput(&walker.module.plan.tasks[state.active.item], @fromBackingInt(output), target.outputs(&walker.expression.bindings, parallel));
    }

    fn finishLoweredFlowTask(state: *State, bindings: u64) Compiler.Error!?bool {
        state.shrink(0, bindings);

        return state.task.publish(state.target.lowering.work);
    }

    fn mergeFlowParallelBindings(state: *State) Error!void {
        switch (state.target) {
            .inference => |target| {
                const expr = target.work.expression;

                try Scope.publishParallel(expr.graph, &expr.bindings, expr.scope, target.parallels.getLast().slice());
            },
            .lowering => |target| {
                const compiler = target.work;

                try zx.columns.appendRows(&compiler.bindings, compiler.binding_allocator, target.parallels.getLast().slice(), 0);
            },
        }
    }
    fn finishFlowCase(state: *State, row: ?u64, facts: u64, bindings: u64) std.mem.Allocator.Error!void {
        if (row) |item| {
            const compiler = state.target.lowering.work;
            const frame = state.active;
            const body = try compiler.compiled.unit(compiler.binding_allocator, frame.target_first, frame.target_count, true);

            compiler.compiled.cases.items(.body)[@intCast(item)] = body;
        }

        state.shrink(1, facts);
        state.shrink(0, bindings);
    }
};
