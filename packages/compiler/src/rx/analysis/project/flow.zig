const std = @import("std");
const rx = @import("rx");
const generated = @import("rx_options").generated_graph;
const traversal = if (generated) @import("generated_rx_traverse_flow") else void;

pub const Kind = if (generated) std.meta.Elem(@FieldType(std.meta.Child(traversal.Input), "kinds")) else enum(u8) {
    Call,
    Result,
    Task,
    Parallel,
    Selection,
    ParallelTask,
};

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
const Row = struct { kind: Kind, item: u32 };
const Rows = std.MultiArrayList(Row);

pub const Operation = union(Kind) {
    Call: usize,
    Result: rx.ast.Attribute,
    Task: Task,
    Parallel: Unit,
    Selection: Selection,
    ParallelTask: Task,
};

pub const Plan = struct {
    root: Unit = .{},
    kinds: []const Kind = &.{},
    items: []const u32 = &.{},
    results: []const rx.ast.Attribute = &.{},
    tasks: []const Task = &.{},
    groups: []const Unit = &.{},
    selections: []const Selection = &.{},
};

pub const Builder = struct {
    rows: Rows = .empty,
    results: std.ArrayList(rx.ast.Attribute) = .empty,
    tasks: std.ArrayList(Task) = .empty,
    groups: std.ArrayList(Unit) = .empty,
    selections: std.ArrayList(Selection) = .empty,
    pub fn init(allocator: std.mem.Allocator, capacity: @FieldType(rx.IndexedFlow, "capacity")) std.mem.Allocator.Error!Builder {
        const payloads = .{ "results", "tasks", "groups", "selections" };
        var builder: Builder = .{};

        errdefer {
            builder.rows.deinit(allocator);
            inline for (payloads) |field| @field(builder, field).deinit(allocator);
        }

        try builder.rows.setCapacity(allocator, capacity.steps);

        builder.rows.len = capacity.steps;

        inline for (payloads) |field| {
            const list = &@field(builder, field);
            const count = @field(capacity, field);

            try list.ensureTotalCapacityPrecise(allocator, count);

            list.items.len = count;
        }

        return builder;
    }
    pub fn reserve(self: *Builder, allocator: std.mem.Allocator, capacity: usize) std.mem.Allocator.Error!u32 {
        const first = try index(self.rows.len);
        const count = try index(capacity);
        const end = std.math.add(u32, first, count) catch return error.OutOfMemory;

        try self.rows.resize(allocator, end);

        return first;
    }
    pub fn write(self: *Builder, allocator: std.mem.Allocator, row: u32, operation: Operation) std.mem.Allocator.Error!void {
        const item = switch (operation) {
            .Call => |call| try index(call),
            .Result => |value| try append(allocator, &self.results, value),
            .Task, .ParallelTask => |task| try append(allocator, &self.tasks, task),
            .Parallel => |group| try append(allocator, &self.groups, group),
            .Selection => |selection| try append(allocator, &self.selections, selection),
        };

        self.rows.set(row, .{ .kind = std.meta.activeTag(operation), .item = item });
    }

    pub fn finish(self: *const Builder, root: Unit) Plan {
        const rows = self.rows.slice();

        return .{
            .root = root,
            .kinds = rows.items(.kind),
            .items = rows.items(.item),
            .results = self.results.items,
            .tasks = self.tasks.items,
            .groups = self.groups.items,
            .selections = self.selections.items,
        };
    }
};

fn append(allocator: std.mem.Allocator, list: anytype, value: anytype) std.mem.Allocator.Error!u32 {
    const item = try index(list.items.len);

    try list.append(allocator, value);

    return item;
}

fn index(value: usize) std.mem.Allocator.Error!u32 {
    return std.math.cast(u32, value) orelse error.OutOfMemory;
}

pub const Exits = struct {
    returns: bool = false,
    terminates: bool = false,
    pub const returned: Exits = .{ .returns = true, .terminates = true };

    pub fn advance(self: *Exits, exits: Exits) void {
        self.returns = self.returns or exits.returns;
        self.terminates = exits.terminates;
    }
};

pub const Sequence = struct {
    unit: Unit,
    exits: Exits = .{},
};

pub const BranchExits = struct {
    has_default: bool = false,
    any_return: bool = false,
    all_terminate: bool = true,
    pub fn add(self: *BranchExits, default: bool, exits: Exits) void {
        self.has_default = self.has_default or default;
        self.any_return = self.any_return or exits.returns;
        self.all_terminate = self.all_terminate and exits.terminates;
    }

    pub fn finish(self: BranchExits) Exits {
        return .{ .returns = self.any_return, .terminates = self.has_default and self.all_terminate };
    }
};

const seed = @import("flow/traversal/seed.zig");
pub const Region = if (generated) @FieldType(TraversalRuntime.View, "region") else seed.Region;

pub const Cursor = struct {
    first: usize,
    end: usize,
    pub fn body(unit: Unit) Cursor {
        return .{ .first = unit.first, .end = @as(usize, unit.first) + unit.count };
    }
    pub fn cases(count: usize) Cursor {
        return .{ .first = 0, .end = count };
    }
};

pub fn traverse(state: anytype, plan: *const Plan) @TypeOf(state.closeCase()) {
    if (comptime generated) return TraversalRuntime.run(state, plan);

    return seed.run(state, plan);
}

pub fn retain(allocator: std.mem.Allocator, plan: anytype) std.mem.Allocator.Error!Plan {
    const results = try allocator.alloc(rx.ast.Attribute, plan.results.len);
    const tasks = try allocator.alloc(Task, plan.tasks.len);
    const groups = try allocator.alloc(Unit, plan.groups.len);
    const selections = try allocator.alloc(Selection, plan.selections.len);

    for (results, plan.results) |*target, attribute| target.* = borrow(rx.ast.Attribute, attribute).*;

    for (tasks, plan.tasks) |*target, task| target.* = .{
        .id = task.id,
        .node = borrow(rx.ast.Node, task.node),
        .output = if (task.output) |attribute| borrow(rx.ast.Attribute, attribute) else null,
        .body = rowUnit(task),
    };

    for (groups, plan.groups) |*target, group| target.* = rowUnit(group);

    for (selections, plan.selections) |*target, selection| {
        const cases = try allocator.alloc(Case, selection.cases.len);

        for (cases, selection.cases) |*branch, item| branch.* = .{
            .label = .{
                .kind = @fromBackingInt(item.kind),
                .source = if (item.source) |attribute| borrow(rx.ast.Attribute, attribute) else null,
            },
            .body = rowUnit(item),
        };

        target.* = .{ .subject = borrow(rx.ast.Attribute, selection.subject), .cases = cases };
    }

    return .{
        .root = rowUnit(plan),
        .kinds = try allocator.dupe(Kind, @ptrCast(plan.kinds)),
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

fn borrow(comptime Value: type, bytes: []const u8) *const Value {
    std.debug.assert(bytes.len == @sizeOf(Value));

    return @ptrCast(@alignCast(bytes.ptr));
}

pub const Shorthand = struct {
    const zx = @import("zx");
    const target = @import("../call/target.zig");
    const rule = if (generated) @import("generated_rx_shortcut_lower") else void;
    pub const call_index = 0;

    pub fn call(node: rx.ast.Node) rx.ast.Node {
        const attribute = target.borrowAttribute(node, "fn").?;
        const attributes: *const [1]rx.ast.Attribute = @ptrCast(attribute);

        return .{ .name = "Call", .location = node.location, .attributes = attributes };
    }
    pub fn lower(allocator: std.mem.Allocator, node: rx.ast.Node, invocation_row: usize, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId) std.mem.Allocator.Error!struct { node: rx.ast.Node, input: ?*const rx.ast.Attribute, flow: Plan } {
        const attribute = &node.attributes[0];
        const route = try describe(allocator, node, input_type, output_type);
        var invocation = node;

        if (route.takes_input) {
            const attributes = try allocator.alloc(rx.ast.Attribute, 2);
            attributes[0] = attribute.*;
            attributes[1] = expression(attribute, "in", "$in");
            invocation.attributes = attributes;
        }

        const results: u32 = @intFromBool(route.result != null);

        var flow = try Builder.init(allocator, .{
            .steps = route.steps,
            .calls = 1,
            .results = results,
            .tasks = 0,
            .groups = 0,
            .selections = 0,
        });

        flow.rows.set(0, .{ .kind = .Call, .item = std.math.cast(u32, invocation_row) orelse return error.OutOfMemory });

        if (route.result) |value| {
            flow.rows.set(1, .{ .kind = .Result, .item = 0 });
            flow.results.items[0] = expression(attribute, "value", value);
        }

        return .{
            .node = invocation,
            .input = if (route.takes_input) &invocation.attributes[1] else null,
            .flow = flow.finish(.{ .count = route.steps }),
        };
    }

    const Route = if (generated) @typeInfo(@TypeOf(rule.executeValue(undefined, undefined))).error_union.payload else struct {
        takes_input: bool,
        steps: u32,
        result: ?[]const u8,
    };
    fn describe(allocator: std.mem.Allocator, node: rx.ast.Node, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId) std.mem.Allocator.Error!Route {
        if (comptime generated) {
            return rule.executeValue(allocator, &.{
                .ports = &.{ .input_type = @backingInt(input_type), .output_type = @backingInt(output_type) },
                .function_name = @import("../call.zig").result_name.resolve(node).name,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
                else => unreachable,
            };
        }

        const void_type = @import("frontend").types.scalarId(.void);
        const returns_value = output_type != void_type;
        const value = if (returns_value) try std.fmt.allocPrint(allocator, "$ctx.{s}", .{@import("../call.zig").result_name.resolve(node).name}) else null;

        return .{ .takes_input = input_type != void_type, .steps = if (returns_value) 2 else 1, .result = value };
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
    const zx = @import("zx");
    const Inference = @import("constraints.zig").Traversal.Host;
    const Lowering = @import("../flow_compile/traversal.zig").Host;
    const InferCall = @import("constraints.zig").Call;
    const LowerCall = @import("../flow_compile.zig").Call;
    const Compiler = @import("../flow_compile.zig");
    const execution = @import("../project.zig").execution;
    const entry = traversal;
    const Input = std.meta.Child(entry.Input);
    const Label = Case.Label.Kind;
    const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
    const Snapshot = std.meta.Child(Store);
    const LoopPredicate = std.meta.Child(std.meta.Child(@FieldType(Snapshot, "loop_predicate")));
    const LoopTypes = std.meta.Child(@FieldType(LoopPredicate, "types"));
    const SelectionInput = std.meta.Child(std.meta.Child(@FieldType(Snapshot, "selection")));
    const Subject = std.meta.Child(@FieldType(SelectionInput, "subject"));
    const CaseLabel = std.meta.Elem(@FieldType(SelectionInput, "labels"));
    const CaseView = std.meta.Child(std.meta.Child(CaseLabel));
    const memory = zx.memory;
    const Error = error{ OutOfMemory, InvalidSource, InvalidFlow };
    pub const View = std.meta.Child(@FieldType(Input, "cursor"));
    const Lengths = std.meta.Child(@FieldType(Input, "lengths"));
    const Saved = std.meta.Child(@typeInfo(@FieldType(Input, "returns")).optional.child);
    const ResultRows = std.meta.Child(@typeInfo(@FieldType(Input, "results")).optional.child);

    const State = struct {
        target: union(enum) { inference: *Inference, lowering: *Lowering },
        call: union(enum) { inference: InferCall, lowering: LowerCall },
        task: Compiler.TaskOutput = undefined,
        return_value: *const zx.ir.Program = undefined,
        case_label: ?*const zx.ir.Program = null,
        loop_predicate: LoopPredicate = undefined,
        loop_types: LoopTypes = undefined,
        cursor: View = undefined,
        parent_return: Saved = undefined,
        slots: [2]*usize,
        lengths: Lengths = undefined,
        results: ?ResultRows,
        labels: memory.ReadColumn = undefined,
        selection_memory: std.heap.ArenaAllocator,
        selection: SelectionInput = undefined,
        subject: Subject = undefined,
        fn bindSelection(self: *State) std.mem.Allocator.Error!*const SelectionInput {
            _ = self.selection_memory.reset(.retain_capacity);
            const allocator = self.selection_memory.allocator();
            const source = self.target.lowering.selectionData();
            const labels = try allocator.alloc(CaseLabel, source.labels.len);
            const views = try allocator.alloc(CaseView, source.labels.len);

            for (source.labels, labels, views) |program, *label, *view| {
                if (program) |value| {
                    view.* = .{
                        .control = zx.columns.pointer(@FieldType(CaseView, "control"), value.body.control),
                        .expressions = zx.columns.pointer(@FieldType(CaseView, "expressions"), &value.expressions),
                        .root = if (value.body.root) |root| @backingInt(root) else null,
                    };

                    label.* = view;
                } else {
                    label.* = null;
                }
            }

            self.subject = .{
                .type_id = @backingInt(source.type_id),
                .enum_members = source.enum_members,
                .case_count = source.labels.len,
            };

            self.selection = .{ .subject = &self.subject, .labels = labels };

            return &self.selection;
        }
        fn refreshLengths(self: *State) void {
            self.lengths = .{ .bindings = self.slots[0].*, .facts = self.slots[1].* };

            if (self.results) |*results| results.row = self.target.lowering.compiler.next_binding;
        }
        fn shrink(self: *State, slot: usize, length: u64) void {
            const target = self.slots[slot];

            std.debug.assert(length <= target.*);

            target.* = @intCast(length);
        }
    };
    pub fn run(target: anytype, plan: *const Plan) @TypeOf(target.closeCase()) {
        const inference = @TypeOf(target) == *Inference;

        var state: State = .{
            .target = if (inference) .{ .inference = target } else .{ .lowering = target },
            .call = if (inference) .{ .inference = undefined } else .{ .lowering = undefined },
            .slots = if (inference)
                .{ &target.walker.expression.bindings.len, &target.walker.expression.nonnull.items.len }
            else
                .{ &target.compiler.bindings.len, &target.compiler.nonnull.items.len },
            .results = if (inference) null else .{ .row = undefined, .types = @ptrCast(target.compiler.results.types) },
            .selection_memory = .init(target.memory),
        };

        defer state.selection_memory.deinit();
        state.refreshLengths();

        const input: Input = .{
            .cursor = &state.cursor,
            .lengths = &state.lengths,
            .labels = @ptrCast(&state.labels),
            .fallback = @backingInt(Label.Default),
            .returns = if (inference) &state.parent_return else null,
            .results = if (state.results) |*results| results else null,
            .kinds = plan.kinds,
            .items = plan.items,
        };

        const Host = struct {
            state: *State,
            reply: *Snapshot,
            store_0: *Store,
            pub fn commit(host: *@This(), pending: entry.zx_pending) Error!void {
                const effect = pending.store_0 orelse return;
                const work = host.state;

                switch (effect.step) {
                    .Refresh => refreshFlowCursor(work, effect.next),
                    .PrepareCall => try prepareFlowCall(work, host.reply, effect.item.?),
                    .RejectLoop => return work.call.lowering.rejectLoop(work.target.lowering.compiler),
                    .LowerLoop => try work.call.lowering.lowerLoop(work.target.lowering.compiler, effect.id),
                    .BindGetters => try callEffect(work, "bindGetters"),
                    .EvaluateArgument => try callEffect(work, "argument"),
                    .CreateUnit => try callEffect(work, "unit"),
                    .RegisterCall => host.reply.result_id = try registerFlowCall(work, effect.row.?, effect.visible.?, effect.next, effect.bindings.?),
                    .CheckCall => try work.target.lowering.compiler.checkParallelCall(effect.item.?, effect.id.?),
                    .EvaluateReturn => try evaluateFlowReturn(work, effect.item.?, effect.returned.?),
                    .Publish => writeFlowStep(work, effect.row.?, effect.kind.?, effect.first.?, effect.count.?, effect.exhaustive.?, effect.output.?),
                    .OpenTask => try openFlowTask(work, effect.row.?, effect.item.?, effect.parallel.?),
                    .OpenParallel => try openRegion(work, "parallel", effect.row.?, effect.item.?),
                    .OpenSelection => try openRegion(work, "selection", effect.row.?, effect.item.?),
                    .EvaluateLabel => host.reply.truth = try evaluateFlowCaseLabel(work, effect.row.?),
                    .ReadLabel => host.reply.truth = try readFlowConditionLabel(work, effect.row.?),
                    .RefineCase => try refineFlowCase(work, effect.row.?, effect.coverage),
                    .PushCase => try pushFlowCase(work, effect.row.?, effect.bindings.?, effect.facts.?),
                    .PrepareTaskOutput => host.reply.flag = try work.target.lowering.prepareTaskOutput(&work.task),
                    .EvaluateTaskOutput => try evaluateFlowTaskOutput(work, effect.row.?, effect.visible.?, effect.next),
                    .InferTaskOutput => host.reply.result_id = try inferFlowTaskOutput(work, effect.parallel.?),
                    .RequestTaskOutput => try requestParallelTaskOutput(work, effect.value.?, effect.returned.?),
                    .BindTaskOutput => try bindFlowTaskOutput(work, effect.parallel.?, effect.value, effect.bindings.?),
                    .FinishTask => {
                        host.reply.truth = try finishLoweredFlowTask(work, effect.bindings.?);
                        host.reply.result_id = work.task.body;
                    },
                    .MergeBindings => try mergeFlowParallelBindings(work),
                    .CheckSelection => host.reply.selection = try work.bindSelection(),
                    .RejectSelection => return work.target.lowering.rejectSelection(effect.row, effect.name_error orelse false, effect.message.?),
                    .FinishCase => try finishFlowCase(work, effect.row, effect.facts.?, effect.bindings.?),
                    .Pop => popFlowFrame(work),
                }

                work.refreshLengths();
            }
        };

        var reply = execution.snapshot(Snapshot, .{ .step = .Refresh, .flag = false });
        var store: Store = &reply;
        var host: Host = .{ .state = &state, .reply = &reply, .store_0 = &store };
        var scratch_buf: [2048]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(target.memory);

        defer arena.deinit();

        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

        return entry.executeIn(fallback.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            error.OutOfMemory, error.InvalidSource, error.InvalidFlow => @errorCast(err),
            else => unreachable,
        };
    }

    fn refreshFlowCursor(state: *State, next: ?u64) void {
        switch (state.target) {
            inline else => |target| {
                const current = target.frame();
                const inference = @TypeOf(target) == *Inference;
                const body = !inference and current.payload != .ParallelTask;

                if (next) |position| {
                    current.cursor.first = @intCast(position);

                    return;
                }

                state.cursor = .{
                    .first = current.cursor.first,
                    .end = current.cursor.end,
                    .region = std.meta.activeTag(current.payload),
                    .saved_bindings = switch (current.payload) {
                        .Task => |task| task.bindings,
                        .ParallelTask => |task| if (inference) task.bindings else 0,
                        .Case => |case| case.bindings,
                        else => 0,
                    },
                    .saved_facts = if (current.payload == .Case) current.payload.Case.facts else 0,
                    .case_remaining = null,
                    .case_stopped = false,
                    .target_count = if (body) current.body.count else 0,
                    .target_first = if (body) current.body.first else 0,
                    .destination = if (inference) 0 else current.destination,
                };

                if (inference and current.payload == .ParallelTask) {
                    const task = current.payload.ParallelTask;
                    state.parent_return = .{ .output = @backingInt(task.output), .returned = task.returned };
                }

                if (current.payload == .Selection) {
                    const selection = &current.payload.Selection;
                    const cases = if (inference) selection.cases else target.compiler.plan.selections[selection.item].cases;

                    state.labels = memory.borrowNestedColumn(Label, &.{ "label", "kind" }, cases);

                    if (inference) {
                        state.cursor.case_remaining = selection.labels.coverage.remaining;
                        state.cursor.case_stopped = selection.labels.coverage.stopped;
                    }
                }
            },
        }
    }

    fn prepareFlowCall(state: *State, reply: *Snapshot, item: u32) Error!void {
        switch (state.target) {
            .inference => |target| {
                try InferCall.prepare(target.walker, item, &state.call.inference);

                reply.flag = state.call.inference.invocation.input != null;
                reply.loop_predicate = null;
            },
            .lowering => |target| {
                const work = &state.call.lowering;
                const compiler = target.compiler;

                try LowerCall.prepare(compiler, item, work);

                reply.flag = work.input != null;
                reply.loop_predicate = null;

                if (work.loop_condition) |predicate| {
                    const callee = work.invocation.callee;

                    state.loop_types = zx.columns.view(LoopTypes, compiler.types);

                    state.loop_predicate = .{
                        .predicate = predicate.value,
                        .input_type = @backingInt(callee.input_type),
                        .output_type = @backingInt(callee.output_type),
                        .types = &state.loop_types,
                    };

                    reply.loop_predicate = &state.loop_predicate;
                }
            },
        }
    }

    fn callEffect(state: *State, comptime method: []const u8) Error!void {
        switch (state.target) {
            .inference => |target| try @field(InferCall, method)(&state.call.inference, target.walker),
            .lowering => |target| try @field(LowerCall, method)(&state.call.lowering, target.compiler),
        }
    }
    fn registerFlowCall(state: *State, row: u64, visible: bool, next: ?u64, bindings: u64) Error!?u32 {
        state.shrink(0, bindings);

        switch (state.target) {
            .inference => |target| try state.call.inference.publish(target.walker, target.callOutputs(target.frame())),
            .lowering => |target| {
                target.compiler.next_binding = @intCast(next.?);

                return try state.call.lowering.publish(target.compiler, target.callOutputs(target.frame()), target.compiler.selectedResult(row, visible));
            },
        }

        return null;
    }
    fn evaluateFlowReturn(state: *State, item: u32, returned: bool) Error!void {
        switch (state.target) {
            .inference => |target| {
                try target.walker.inferReturn(target.walker.module.plan.results[item]);

                target.walker.returned = returned;
            },
            .lowering => |target| state.return_value = try target.evaluateReturn(target.frame(), item),
        }
    }
    fn writeFlowStep(state: *State, row: u64, kind: anytype, first: u32, count: u32, exhaustive: bool, output: anytype) void {
        const target = state.target.lowering;
        const task = if (kind == .Task) &state.task else null;
        const frame = target.frame();

        target.compiler.compiled.steps.set(@intCast(row), .{
            .kind = @fromBackingInt(@backingInt(kind)),
            .output = @fromBackingInt(@backingInt(output)),
            .first = first,
            .count = count,
            .exhaustive = exhaustive,
            .name = if (task) |value| value.name() else null,
            .value = switch (kind) {
                .Return => state.return_value,
                .Task => state.task.value,
                .Selection => frame.payload.Selection.subject,
                else => null,
            },
        });
    }

    fn openFlowTask(state: *State, row: u64, item: u32, parallel: bool) Error!void {
        switch (state.target) {
            inline else => |target| try target.task(target.frame(), @intCast(row), item, parallel),
        }
    }

    fn openRegion(state: *State, comptime method: []const u8, row: u64, item: u32) Error!void {
        switch (state.target) {
            inline else => |target| try @field(@TypeOf(target.*), method)(target, target.frame(), @intCast(row), item),
        }
    }

    fn evaluateFlowCaseLabel(state: *State, row: u64) Error!?bool {
        switch (state.target) {
            .inference => |target| return target.labelCase(target.frame(), @intCast(row)),
            .lowering => |target| state.case_label = try target.labelCase(target.frame(), @intCast(row)),
        }

        return null;
    }
    fn readFlowConditionLabel(state: *State, row: u64) std.mem.Allocator.Error!?bool {
        const selected = &state.target.inference.frame().payload.Selection;

        return selected.labels.lookAhead(selected.cases[@intCast(row)].label.attribute().?);
    }
    fn refineFlowCase(state: *State, row: u64, coverage: anytype) Error!void {
        if (coverage) |update| {
            const selection = &state.target.inference.frame().payload.Selection;

            selection.cases[@intCast(row)].truth = update.truth;

            if (update.stopped) |stopped| {
                selection.labels.coverage.stopped = stopped;
                selection.labels.coverage.remaining = update.remaining;
            }
        }

        switch (state.target) {
            inline else => |target| try target.refineCase(target.frame(), @intCast(row)),
        }
    }
    fn pushFlowCase(state: *State, row: u64, bindings: u64, facts: u64) Error!void {
        switch (state.target) {
            .inference => |target| try target.pushCase(target.frame(), @intCast(row), @intCast(bindings), @intCast(facts)),
            .lowering => |target| try target.pushCase(target.frame(), @intCast(row), @intCast(bindings), @intCast(facts), state.case_label),
        }
    }
    fn evaluateFlowTaskOutput(state: *State, row: u64, visible: bool, next: ?u64) Compiler.Error!void {
        const target = state.target.lowering;

        target.compiler.next_binding = @intCast(next.?);

        try target.evaluateTaskOutput(&state.task, target.compiler.selectedResult(row, visible));
    }
    fn inferFlowTaskOutput(state: *State, parallel: bool) Error!?u32 {
        const target = state.target.inference;
        const walker = target.walker;
        const frame = target.frame();
        const task = &walker.module.plan.tasks[if (parallel) frame.payload.ParallelTask.item else frame.payload.Task.item];
        const output = if (parallel) try walker.parallelTaskOutput(task) else try walker.taskOutput(task);

        return if (output) |value| @backingInt(value) else null;
    }
    fn requestParallelTaskOutput(state: *State, output: u32, returned: bool) Error!void {
        const target = state.target.inference;
        const walker = target.walker;
        const task = &walker.module.plan.tasks[target.frame().payload.ParallelTask.item];

        try walker.requestTaskOutput(task);

        walker.output = @fromBackingInt(output);
        walker.returned = returned;
    }
    fn bindFlowTaskOutput(state: *State, parallel: bool, value: ?u32, bindings: u64) Error!void {
        state.shrink(0, bindings);

        const output = value orelse return;
        const target = state.target.inference;
        const walker = target.walker;
        const item = if (parallel) target.frame().payload.ParallelTask.item else target.frame().payload.Task.item;
        const outputs = if (parallel) &target.stack.items[target.stack.items.len - 2].payload.Parallel else &walker.expression.bindings;

        try walker.bindTaskOutput(&walker.module.plan.tasks[item], @fromBackingInt(output), outputs);
    }

    fn finishLoweredFlowTask(state: *State, bindings: u64) Compiler.Error!?bool {
        state.shrink(0, bindings);

        return state.task.publish(state.target.lowering.compiler);
    }

    fn mergeFlowParallelBindings(state: *State) Error!void {
        switch (state.target) {
            .inference => |target| try target.closeParallel(),
            .lowering => |target| try target.mergeParallelBindings(),
        }
    }
    fn finishFlowCase(state: *State, row: ?u64, facts: u64, bindings: u64) std.mem.Allocator.Error!void {
        if (row) |item| try state.target.lowering.publishCase(@intCast(item));

        state.shrink(1, facts);
        state.shrink(0, bindings);
    }

    fn popFlowFrame(state: *State) void {
        switch (state.target) {
            inline else => |target| target.pop(),
        }
    }
};
