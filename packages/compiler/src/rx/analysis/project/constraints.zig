const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Graph = @import("../inference/types.zig");
const Expression = @import("../inference/expression.zig");
const Scope = @import("../inference/scope.zig");
const Flow = @import("flow.zig");
const SourceMap = @import("../module.zig").SourceMap;
const Prepared = @import("prepare.zig");
const Inputs = @import("prepare.zig").CallInputs;
const names = @import("../call.zig").result_name;
const Requests = @import("signatures.zig").Requests;
const PortStorage = @import("contracts.zig").ConstraintPorts;
pub const Ports = PortStorage.Slice;

pub const Walker = struct {
    expression: *Expression,
    module: *const Prepared.Module,
    states: Ports,
    arguments: Inputs.Module,
    output: Graph.Id,
    requests: *Requests,
    binding_first: usize,
    task_first: usize,
    returned: bool = false,
    pub fn forwardShortcut(self: *Walker) zx.Error!void {
        const expression = self.expression;
        const graph = expression.graph;
        const shortcut = self.module.calls.get(@import("flow.zig").Shorthand.call_index);
        const target = shortcut.callee.module;
        const span = graph.nodes.items(.span)[@backingInt(expression.input)];

        try graph.unify(expression.input, self.states.items(.input)[target], span);
        try graph.unify(self.output, self.states.items(.output)[target], span);
        try self.bindResult(names.resolveCall(shortcut.name_source.*), self.output, .call, &expression.bindings);

        expression.input_used = true;
    }
    pub fn inferBody(self: *Walker) zx.Error!void {
        try Traversal.run(self, self.module.plan.root);
    }

    pub fn inferReturn(self: *Walker, attribute: rx.ast.Attribute) zx.Error!void {
        _ = try self.inferAttr(attribute, self.output);
    }
    pub fn enterParallelTask(self: *Walker, entry: *const Flow.Task) zx.Error!void {
        self.output = try self.expression.graph.add(.unknown, self.taskSpan(entry));
        self.returned = false;
    }

    pub fn taskOutput(self: *Walker, entry: *const Flow.Task) zx.Error!?Graph.Id {
        const attribute = entry.output orelse return null;

        return try self.inferAttr(attribute.*, null);
    }

    pub fn inferAttr(self: *Walker, attribute: rx.ast.Attribute, expected: ?Graph.Id) zx.Error!Graph.Id {
        if (self.arguments.cache) |cache| {
            const parsed = try cache.getOrParse(attribute, self.module.source.path);

            return inferParsedAttribute(self.expression, parsed, attribute, expected);
        }

        return inferAttribute(self.expression, self.module.source.path, attribute, expected);
    }
    pub fn constrainTaskOutput(self: *Walker, entry: *const Flow.Task, type_id: zx.ir.TypeId) zx.Error!void {
        const graph = self.expression.graph;
        const span = self.taskSpan(entry);

        try graph.unify(self.output, try graph.known(type_id, span), span);
    }
    pub fn requestTaskOutput(self: *Walker, entry: *const Flow.Task) zx.Error!void {
        try self.requests.recordTask(self.expression.graph.types.allocator, self.task_first, entry.id.?, self.requests.bindings.len - self.binding_first);
    }
    pub fn bindTaskOutput(self: *Walker, entry: *const Flow.Task, value: Graph.Id, outputs: *Scope.Storage) zx.Error!void {
        try self.bindResult(names.resolve(entry.node.*), value, .task, outputs);
    }
    fn taskSpan(self: *const Walker, entry: *const Flow.Task) zx.Span {
        const offset = self.expression.span_offset + entry.node.location.offset;

        return .{ .start = offset, .end = offset };
    }
    pub fn inferParsed(self: *Walker, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, expected: ?Graph.Id) zx.Error!Graph.Id {
        return inferParsedAttribute(self.expression, parsed, attribute, expected);
    }
    pub fn call(self: *Walker, row: usize, outputs: *Scope.Storage) zx.Error!void {
        const count = self.expression.bindings.len;
        var work: Call = undefined;

        try Call.prepare(self, row, &work);

        if (work.invocation.input != null) {
            try work.bindGetters(self);
            try work.argument(self);

            self.expression.bindings.shrinkRetainingCapacity(count);
        } else {
            try work.unit(self);
        }

        try work.publish(self, outputs);
    }
    pub fn bindResult(self: *Walker, result: names.Resolved, output: Graph.Id, kind: enum { call, task }, outputs: *Scope.Storage) zx.Error!void {
        const expression = self.expression;
        const graph = expression.graph;
        expression.attribute = result.attribute;
        const span = expression.sourceSpan(.{ .start = 0, .end = result.attribute.value.len });

        const name = switch (try names.bind(graph.types.allocator, result.name, kind == .task)) {
            .name => |name| name,
            .invalid => return graph.reporter.fail(.name, span, "result name must be one identifier; Call targets must have a valid filename"),
            .reserved => return graph.reporter.fail(.name, span, "Call target name task is reserved for Task results"),
        };

        const binding: Scope.Binding = .{ .name = name, .value = output, .span = span };

        try self.requests.bindings.append(graph.types.allocator, .{ .name = name, .value = output });
        try Scope.publishResult(graph, expression.bindings.slice(), outputs, expression.scope, binding);
    }
};

pub fn inferAttribute(expression: *Expression, owner: []const u8, attribute: rx.ast.Attribute, expected: ?Graph.Id) zx.Error!Graph.Id {
    var parsed = try @import("../expression.zig").Attribute.parseBorrowed(expression.graph.scratch, attribute, owner);

    defer parsed.deinit();

    return inferParsedAttribute(expression, &parsed, attribute, expected);
}

fn inferParsedAttribute(expression: *Expression, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, expected: ?Graph.Id) zx.Error!Graph.Id {
    expression.attribute = attribute;
    const allocator = expression.graph.allocator;

    if (parsed.diagnostic()) |issue| {
        const message = try allocator.dupe(u8, issue.message);

        return expression.graph.reporter.fail(issue.code, expression.sourceSpan(issue.span), message);
    }

    return switch (parsed.*) {
        .native => |result| expression.infer(result.value.parsed.expression, expected),
        .indexed => |result| block: {
            var scratch = std.heap.ArenaAllocator.init(expression.graph.scratch);

            defer scratch.deinit();

            const view = try result.view(scratch.allocator());

            break :block try expression.infer(view.expression(result.output.result), expected);
        },
    };
}

pub const Call = struct {
    const Self = @This();

    invocation: Prepared.Call,
    row: usize,
    span: zx.Span,
    input: Graph.Id,
    pub fn prepare(walker: *Walker, row: usize, work: *Self) zx.Error!void {
        const expression = walker.expression;
        const graph = expression.graph;
        const invocation = walker.module.calls.get(row);
        const offset = if (invocation.input) |value| value.value_location.offset else invocation.node.location.offset;
        const span = zx.Span{ .start = expression.span_offset + offset, .end = expression.span_offset + offset };

        const input = switch (invocation.callee) {
            .module => |module| walker.states.items(.input)[module],
            .signature => |signature| try graph.known(signature.input_type, span),
        };

        work.* = .{ .invocation = invocation, .row = row, .span = span, .input = input };
    }
    pub fn bindGetters(self: *const Self, walker: *Walker) zx.Error!void {
        const attribute = self.invocation.input orelse return;
        const expression = walker.expression;
        expression.attribute = attribute.*;

        try @import("../store/references.zig").Bindings.infer(expression.graph, &expression.bindings, expression.scope, self.invocation.getters, self.span);
    }
    pub fn argument(self: *const Self, walker: *Walker) zx.Error!void {
        const attribute = self.invocation.input.?.*;

        if (Inputs.input(walker.arguments, self.row)) |parsed| {
            _ = try walker.inferParsed(parsed, attribute, self.input);
        } else {
            _ = try inferAttribute(walker.expression, walker.module.source.path, attribute, self.input);
        }
    }
    pub fn unit(self: *const Self, walker: *Walker) zx.Error!void {
        const graph = walker.expression.graph;

        try graph.unify(self.input, try graph.scalar(.void, self.span), self.span);
    }
    pub fn publish(self: *const Self, walker: *Walker, outputs: *Scope.Storage) zx.Error!void {
        const graph = walker.expression.graph;

        const output = switch (self.invocation.callee) {
            .module => |module| walker.states.items(.output)[module],
            .signature => |signature| try graph.known(signature.output_type, self.span),
        };

        try walker.bindResult(names.resolveCall(self.invocation.name_source.*), output, .call, outputs);
    }
};

pub const Traversal = struct {
    const condition = @import("../expression.zig").Condition;
    const traversal = @import("flow.zig");
    const Cursor = traversal.Cursor;
    const Region = traversal.Region;
    const inline_frames = 4;

    const Task = struct {
        item: u32,
        bindings: usize,
        output: Graph.Id,
        returned: bool,
    };
    const Selection = struct {
        cases: []Flow.Case,
        subject: Graph.Id,
        parsed: union(enum) { borrowed: *const frontend.ExpressionInput.Result, owned: frontend.ExpressionInput.Result },
        labels: condition.Cases,
        fn parsedPtr(self: *const Selection) *const frontend.ExpressionInput.Result {
            return switch (self.parsed) {
                .borrowed => |ptr| ptr,
                .owned => |*val| val,
            };
        }
    };

    const Payload = union(Region) {
        Root: void,
        Task: Task,
        ParallelTask: Task,
        Parallel: Scope.Storage,
        Selection: Selection,
        Case: struct { bindings: usize, facts: usize },
    };

    const Frame = struct {
        cursor: Cursor,
        payload: Payload,
        fn release(self: *Frame, allocator: std.mem.Allocator) void {
            switch (self.payload) {
                .Selection => |*selection| {
                    selection.labels.deinit();

                    if (selection.parsed == .owned) selection.parsed.owned.deinit();
                },
                .Parallel => |*outputs| outputs.deinit(allocator),
                else => {},
            }
        }
    };
    pub const Host = struct {
        walker: *Walker,
        root: Frame,
        stack: std.ArrayList(Frame) = .empty,
        memory: std.mem.Allocator,
        pub fn frame(self: *Host) *Frame {
            if (self.stack.items.len == 0) return &self.root;

            return &self.stack.items[self.stack.items.len - 1];
        }
        pub fn pop(self: *Host) void {
            const last = self.stack.items.len - 1;

            self.stack.items[last].release(self.walker.expression.scope);

            self.stack.items.len = last;
        }
        pub fn calls(self: *Host, current: *Frame, _: usize, items: []const u32) zx.Error!void {
            const outputs = self.callOutputs(current);

            for (items) |item| try self.walker.call(item, outputs);
        }
        pub fn callOutputs(self: *Host, current: *Frame) *Scope.Storage {
            return if (current.payload == .Parallel) &current.payload.Parallel else &self.walker.expression.bindings;
        }
        pub fn result(self: *Host, _: *Frame, _: usize, item: u32) zx.Error!void {
            const walker = self.walker;
            const plan = &walker.module.plan;

            try walker.inferReturn(plan.results[item]);

            walker.returned = true;
        }
        pub fn task(self: *Host, _: *Frame, _: usize, item: u32, parallel_task: bool) zx.Error!void {
            const walker = self.walker;
            const plan = &walker.module.plan;
            const target = &plan.tasks[item];
            const saved: Task = .{ .item = item, .bindings = walker.expression.bindings.len, .output = walker.output, .returned = walker.returned };
            const child = try self.stack.addOne(self.memory);

            child.* = .{
                .cursor = Cursor.body(target.body),
                .payload = if (parallel_task) .{ .ParallelTask = saved } else .{ .Task = saved },
            };

            if (parallel_task) try walker.enterParallelTask(target);
        }
        pub fn parallel(self: *Host, _: *Frame, _: usize, item: u32) zx.Error!void {
            const plan = &self.walker.module.plan;
            const child = try self.stack.addOne(self.memory);
            child.* = .{ .cursor = Cursor.body(plan.groups[item]), .payload = .{ .Parallel = .empty } };
        }
        pub fn selection(self: *Host, _: *Frame, _: usize, item: u32) zx.Error!void {
            const walker = self.walker;
            const plan = &walker.module.plan;
            const selected = &plan.selections[item];
            const owner = walker.module.source.path;
            const scope = walker.expression.scope;

            var parsed: @FieldType(Selection, "parsed") = if (walker.arguments.cache) |cache|
                .{ .borrowed = try cache.getOrParse(selected.subject.*, owner) }

            else
                .{ .owned = try @import("../expression.zig").Attribute.parseBorrowed(scope, selected.subject.*, owner) };

            errdefer if (parsed == .owned) parsed.owned.deinit();

            const parsed_ptr: *const frontend.ExpressionInput.Result = switch (parsed) {
                .borrowed => |ptr| ptr,
                .owned => |*val| val,
            };

            const subject = try walker.inferParsed(parsed_ptr, selected.subject.*, null);
            const child = try self.stack.addOne(self.memory);

            child.* = .{ .cursor = Cursor.cases(selected.cases.len), .payload = .{ .Selection = .{
                .cases = selected.cases,
                .subject = subject,
                .parsed = parsed,
                .labels = .{ .allocator = scope, .owner = owner },
            } } };
        }
        pub fn openCase(self: *Host, current: *Frame, first: usize) zx.Error!void {
            const walker = self.walker;
            const bindings = walker.expression.bindings.len;
            const selected = &current.payload.Selection;

            if (selected.cases[first].label.kind == .Default) {
                selected.cases[first].truth = try selected.labels.remaining(selected.cases[first + 1 ..]);
            } else {
                const truth = try self.labelCase(current, first);

                selected.cases[first].truth = truth;

                selected.labels.observe(truth);
            }

            const facts = walker.expression.nonnull.items.len;

            try self.refineCase(current, first);
            try self.pushCase(current, first, bindings, facts);
        }
        pub fn labelCase(self: *Host, current: *Frame, first: usize) zx.Error!?bool {
            const selected = &current.payload.Selection;
            const case = &selected.cases[first];
            const attribute = case.label.attribute() orelse return null;

            if (self.walker.arguments.cache) |cache| {
                const parsed = try cache.getOrParse(attribute, self.walker.module.source.path);
                _ = try self.walker.inferParsed(parsed, attribute, selected.subject);

                return condition.boolean(parsed);
            }

            var label = try selected.labels.label(attribute);

            defer label.deinit();

            _ = try self.walker.inferParsed(&label, attribute, selected.subject);

            return condition.boolean(&label);
        }
        pub fn refineCase(self: *Host, current: *Frame, first: usize) zx.Error!void {
            const selected = &current.payload.Selection;
            const expression = self.walker.expression;

            if (selected.cases[first].truth) |present| {
                try condition.assumeParsed(expression.graph.scratch, selected.parsedPtr(), present, expression.conditionScope());
            }
        }
        pub fn pushCase(self: *Host, current: *Frame, first: usize, bindings: usize, facts: usize) zx.Error!void {
            const unit = current.payload.Selection.cases[first].body;
            const child = try self.stack.addOne(self.memory);
            child.* = .{ .cursor = Cursor.body(unit), .payload = .{ .Case = .{ .bindings = bindings, .facts = facts } } };
        }
        pub fn closeTask(self: *Host) zx.Error!void {
            const walker = self.walker;
            const saved = self.frame().payload.Task;
            const entry = &walker.module.plan.tasks[saved.item];
            const output = try walker.taskOutput(entry);
            const bindings = &walker.expression.bindings;

            bindings.shrinkRetainingCapacity(saved.bindings);

            if (output) |value| try walker.bindTaskOutput(entry, value, bindings);
        }
        pub fn closeParallel(self: *Host) zx.Error!void {
            const expression = self.walker.expression;

            try Scope.publishParallel(expression.graph, &expression.bindings, expression.scope, self.frame().payload.Parallel.slice());
        }

        pub fn closeSelection(_: *Host) zx.Error!void {}

        pub fn closeCase(self: *Host) zx.Error!void {
            const expression = self.walker.expression;
            const saved = self.frame().payload.Case;

            expression.nonnull.shrinkRetainingCapacity(saved.facts);
            expression.bindings.shrinkRetainingCapacity(saved.bindings);
        }
    };
    pub fn run(walker: *Walker, body: Flow.Unit) zx.Error!void {
        var buffer: [inline_frames]Frame = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(std.mem.asBytes(&buffer), walker.expression.scope);

        var state: Host = .{
            .walker = walker,
            .root = .{ .cursor = Cursor.body(body), .payload = .Root },
            .memory = scratch.allocator(),
        };

        defer {
            while (state.stack.items.len != 0) state.pop();

            state.stack.deinit(state.memory);
        }

        try traversal.traverse(&state, &walker.module.plan);
    }
};

const Collection = struct {
    const Self = @This();

    graph: *Graph,
    modules: []const Prepared.Module,
    source_map: SourceMap,
    states: Ports,
    arguments: *const Inputs,
    requests: *Requests,
    scope: zx.Arena,
    expression: Expression = undefined,
    walker: Walker = undefined,
    pub fn open(self: *Self, row: usize) void {
        self.scope.reset(std.heap.page_size_min);

        const module = &self.modules[row];
        const location = module.source.node.location;

        self.expression = .{
            .graph = self.graph,
            .scope = self.scope.allocator(),
            .aliases = module.value_imports,
            .input = self.states.items(.input)[row],
            .attribute = .{ .name = "", .value = "", .location = location, .value_location = location },
            .span_offset = self.source_map.base(row),
        };

        self.walker = .{
            .expression = &self.expression,
            .module = module,
            .states = self.states,
            .output = self.states.items(.output)[row],
            .arguments = self.arguments.module(row),
            .requests = self.requests,
            .binding_first = self.requests.bindings.len,
            .task_first = self.requests.tasks.items.len,
        };
    }
    pub fn defaultType(self: *Self, input: Graph.Id, type_id: zx.ir.TypeId) zx.Error!void {
        const span = self.graph.nodes.items(.span)[@backingInt(input)];

        try self.graph.unify(input, try self.graph.known(type_id, span), span);
    }
    fn defaultInputs(self: *Self, fixed: []const bool) zx.Error!void {
        const graph = self.graph;
        const edges = graph.pending.assignments.slice();
        const inputs = self.states.items(.input);
        const void_type = @import("frontend").types.scalarId(.void);

        for (inputs, fixed) |input, skip| {
            if (skip) continue;

            const root = graph.root(input);

            const referenced = for (edges.items(.value), edges.items(.expected)) |value, expected| {
                if (graph.root(value) == root or graph.root(expected) == root) break true;
            } else false;

            if (!referenced) try self.defaultType(input, void_type);
        }
    }
    pub const Execution = struct {
        const Input = Solver.CollectionInput;
        const Columns = std.meta.Child(@FieldType(Input, "default_columns"));

        pub const Frame = struct {
            state: *Self = undefined,
            input: Input = undefined,
            shortcuts: zx.memory.ReadColumn = undefined,
            edges: std.meta.Child(@FieldType(Columns, "edges")) = undefined,
            known: std.meta.Child(@FieldType(Input, "default_known")) = undefined,
            columns: Columns = undefined,
            pub fn bind(self: *Frame, state: *Self) void {
                self.state = state;
                self.shortcuts = zx.memory.borrowReadColumn(bool, "deferred_shortcut", state.modules);

                self.input = .{
                    .modules = state.modules.len,
                    .shortcuts = @ptrCast(&self.shortcuts),
                    .fixed = state.states.items(.input_fixed),
                    .default_columns = &self.columns,
                    .default_known = &self.known,
                };
            }
            pub fn openDefaults(frame: *Frame) []const u32 {
                const state = frame.state;
                const graph = state.graph;
                const edges = graph.pending.assignments.slice();

                frame.edges = .{
                    .left = @ptrCast(edges.items(.value)),
                    .right = @ptrCast(edges.items(.expected)),
                };

                frame.known = graph.knownView(@TypeOf(frame.known));

                frame.columns = .{
                    .inputs = @ptrCast(state.states.items(.input)),
                    .fixed = state.states.items(.input_fixed),
                    .edges = &frame.edges,
                };

                return graph.parents();
            }
        };
    };
};

pub const Solver = struct {
    const Derivation = @import("../project.zig").Derivation;
    const Bindings = @import("../inference/bindings.zig");

    const NonNullFrame = struct {
        const View = std.meta.Child(@FieldType(Solve, "non_null"));

        graph: *Graph,
        view: View,
        topology: Graph.OptionalTopology(View),
        spans: []const zx.Span,
        pub fn bind(self: *NonNullFrame, graph: *Graph) void {
            const projections = graph.pending.nonnull.slice();

            self.graph = graph;
            self.spans = projections.items(.span);

            self.topology.bind(graph);

            self.view = .{
                .graph = &self.topology.graph,
                .parents = graph.parents(),
                .known = &self.topology.known,
                .sources = @ptrCast(projections.items(.source)),
                .values = @ptrCast(projections.items(.value)),
            };
        }
        pub fn register(frame: *NonNullFrame, row: usize, value: u32) zx.Error!u32 {
            return @backingInt(try frame.graph.known(@fromBackingInt(value), frame.spans[row]));
        }
        pub fn reserve(frame: *NonNullFrame, row: usize, payload: u32) std.mem.Allocator.Error!u32 {
            const created = frame.graph.add(.{ .optional = @fromBackingInt(payload) }, frame.spans[row]) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            return @backingInt(created);
        }
        pub fn merge(frame: *NonNullFrame, row: usize, left: u32, right: u32) zx.Error!void {
            try frame.graph.unify(@fromBackingInt(left), @fromBackingInt(right), frame.spans[row]);
        }
    };

    const Objects = @import("../inference/object_closure/replay.zig");
    const WatchlistRun = @import("constraints/watchlist_run.zig");
    const SequenceProjection = @import("../inference/sequences.zig").Projection;
    const Contracts = @import("contracts.zig");
    const Signatures = @import("signatures.zig");
    const Error = zx.Error;
    pub const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExecuteInference", "rx_execute_inference");
    pub const RuleInput = std.meta.Child(rule.Input);
    pub const PortsInput = std.meta.Child(@typeInfo(@FieldType(RuleInput, "ports")).optional.child);
    pub const CollectionInput = std.meta.Child(@FieldType(std.meta.Child(@typeInfo(@FieldType(RuleInput, "collection")).optional.child), "request"));
    pub const Solve = std.meta.Child(@FieldType(std.meta.Child(@typeInfo(@FieldType(RuleInput, "solve")).optional.child), "request"));
    pub const SignaturesInput = std.meta.Child(@FieldType(std.meta.Child(@typeInfo(@FieldType(RuleInput, "signatures")).optional.child), "request"));

    pub fn empty(comptime T: type) T {
        var out: T = undefined;

        inline for (@typeInfo(T).@"struct".field_names) |name| {
            if (@typeInfo(@FieldType(T, name)) == .optional) @field(out, name) = null;
        }

        return out;
    }

    pub fn call(allocator: std.mem.Allocator, request: RuleInput) Error!rule.Output {
        return callBorrowed(allocator, &request);
    }
    fn callBorrowed(allocator: std.mem.Allocator, request: *const RuleInput) Error!rule.Output {
        return rule.executeIn(allocator, request) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => frontend.project.executionError(err),
        };
    }
    pub fn run(derivation: *Derivation, backing: std.mem.Allocator) Error!void {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        var stages: Stages = undefined;
        var state: State = .{ .derivation = derivation, .workspace = .init(backing), .pending = .init(backing) };

        prepare(&state, &stages, arena.allocator());
        defer stages.deinit();
        defer state.workspace.deinit();
        defer state.pending.deinit();
        defer state.close();
        runStages(&state, &stages) catch |err| return if (state.started) state.report(err) else err;
    }
    fn runStages(state: *State, stages: *Stages) Error!void {
        try state.open();
        try openFlowPorts(state);

        var ports_req = empty(RuleInput);

        ports_req.ports = &stages.ports;

        const ports_out = try call(stages.scope.allocator(), ports_req);

        for (ports_out.batches) |batch| try PortStorage.publishBatch(&state.graph, state.ports, batch);

        stages.scope.active = stages.idle;

        stages.declarations.reset(0);

        stages.body.graph = &state.graph;
        stages.body.modules = state.derivation.prepared.?.modules;
        stages.body.states = state.ports;
        stages.scope.active = stages.collection_scratch.allocator();

        stages.collection.bind(&stages.body);

        try runCollection(state, stages);

        stages.scope.active = stages.idle;
        _ = stages.collection_scratch.reset(.free_all);

        try stages.inference.bind(&state.graph, &stages.scope);
        try runSolver(state, stages);

        stages.scope.active = stages.idle;

        stages.inference.release();
        state.releasePending();
        bindFlowSignatures(state);

        try runSignatures(state, stages);
    }

    const CollReq = std.meta.Child(@typeInfo(@FieldType(RuleInput, "collection")).optional.child);
    const CollOut = @typeInfo(@FieldType(std.meta.Child(rule.Output), "collection")).optional.child;

    fn callColl(allocator: std.mem.Allocator, req: *const RuleInput, coll: *CollReq, comptime field: []const u8, value: @FieldType(CollReq, field)) Error!CollOut {
        @field(coll.*, field) = value;
        defer @field(coll.*, field) = null;

        return (try callBorrowed(allocator, req)).collection.?;
    }
    fn runCollection(state: *State, stages: *Stages) Error!void {
        const body = &stages.body;
        const alloc = stages.scope.allocator();
        const modules = state.derivation.prepared.?.modules.len;
        var req = empty(RuleInput);
        var coll = empty(CollReq);
        var unused: u64 = 0;
        coll.request = &stages.collection.input;
        req.collection = &coll;

        var shortcut = if (modules == 0) false else (try callColl(alloc, &req, &coll, "row", 0)).shortcut;

        for (0..modules) |row| {
            body.open(row);

            if (shortcut) try body.walker.forwardShortcut() else try body.walker.inferBody();

            const step = try callColl(alloc, &req, &coll, "publish", &.{
                .row = row,
                .shortcut = shortcut,
                .body = &.{
                    .returned = body.walker.returned,
                    .used = body.expression.input_used,
                    .binding_end = body.requests.bindings.len,
                    .task_end = body.requests.tasks.items.len,
                },
            });

            const port = step.port.?;

            if (port.default_type) |type_id| try body.defaultType(body.walker.output, @fromBackingInt(type_id));

            body.states.items(.input_fixed)[row] = port.fixed;
            body.states.items(.binding_end)[row] = port.binding_end;
            body.states.items(.task_end)[row] = port.task_end;

            unused += @intFromBool(!port.fixed);
            shortcut = step.shortcut;
        }

        body.scope.reset(0);

        if (unused == 0) return;

        var defaults = (try callColl(alloc, &req, &coll, "defaults_open", &.{ .unused = unused, .parents = stages.collection.openDefaults() })).defaults.?.*;

        while (defaults.next < defaults.columns.inputs.len) {
            const step = try callColl(alloc, &req, &coll, "defaults_next", &defaults);

            defaults = step.defaults.?.*;

            if (step.default_input) |input_id| {
                try body.defaultType(@fromBackingInt(input_id), @fromBackingInt(step.default_type.?));

                defaults.parents = state.graph.parents();
            }
        }
    }
    fn runSolver(state: *State, stages: *Stages) Error!void {
        const frame = &stages.inference;
        const SolveReq = std.meta.Child(@typeInfo(@FieldType(RuleInput, "solve")).optional.child);
        const Cursor = std.meta.Child(@typeInfo(@FieldType(SolveReq, "cursor")).optional.child);
        const Reply = std.meta.Child(@typeInfo(@FieldType(SolveReq, "reply")).optional.child);
        const ObjReply = std.meta.Child(@typeInfo(@FieldType(Reply, "objects")).optional.child);
        var cursor_buf: Cursor = undefined;
        var reply = empty(Reply);
        var objects_reply: ObjReply = undefined;
        var registered_reply: std.meta.Child(@typeInfo(@FieldType(Reply, "registered")).optional.child) = undefined;
        var solve_req: SolveReq = .{ .request = &frame.input, .cursor = null, .reply = &reply };
        var req = empty(RuleInput);

        req.solve = &solve_req;

        while (true) {
            const out = (try callBorrowed(frame.steps.arena.allocator(), &req)).solve.?;

            cursor_buf = out.cursor.*;
            solve_req.cursor = &cursor_buf;
            reply = empty(Reply);

            var refresh_views = true;

            switch (out.action) {
                .Step => unreachable,
                .Done => return,
                .UnifyBinding => try frame.bindings.unify(@intCast(out.unify.?.row), out.unify.?.right),
                .RejectBinding => return frame.bindings.reject(out.binding_diagnostic.?),
                .NonNull => {
                    const nn = out.non_null.?;
                    const row: usize = @intCast(nn.row);
                    const right = if (nn.infer) try frame.non_null.reserve(row, nn.right) else if (nn.register) try frame.non_null.register(row, nn.right) else nn.right;

                    try frame.non_null.merge(row, nn.left, right);
                    if (state.graph.watchlist) |*wl| wl.markResolved(.non_null, row);
                },
                .ExpectSequence => {
                    try SequenceProjection.applySequence(&state.graph, out.sequence.?);
                    if (state.graph.watchlist) |*wl| wl.markResolved(.sequence, @intCast(out.sequence.?.row));
                },
                .Objects => {
                    const obj = try frame.objects.applyOutcome(out.objects.?, cursor_buf);

                    objects_reply = empty(ObjReply);
                    objects_reply.ready = obj.ready;
                    objects_reply.id = obj.id;
                    reply.objects = &objects_reply;
                },
                .ApplyLength => {
                    try SequenceProjection.applyLength(&state.graph, out.length.?);
                    if (state.graph.watchlist) |*wl| wl.markResolved(.length, @intCast(out.length.?.site.row));
                },
                .Index => {
                    const idx = out.index.?;

                    if (idx.mark_row) |mark| {
                        const row: usize = @intCast(mark);
                        const previous: usize = @intCast(idx.next_row);

                        if (cursor_buf.phase != .PropagateWatchlist) frame.active_indexes[previous] = frame.active_indexes[row + 1];

                        state.graph.pending.indexes.items(.resolved)[row] = true;

                        if (state.graph.watchlist) |*wl| wl.markResolved(.index, row);
                    }

                    if (idx.application) |app| try SequenceProjection.applyIndex(&state.graph, null, app);

                    refresh_views = idx.application != null;
                },
                .AssignmentDepth => return state.graph.reporter.fail(.unsupported, state.graph.nodes.items(.span)[out.node.?], "type inference nesting exceeds 256 levels"),
                .RegisterPayload => {
                    const reg = out.register.?;
                    const res = try state.graph.registerKnown(&.{reg.right}, reg.budget, state.graph.nodes.items(.span)[reg.left]);
                    registered_reply = .{ .id = res.value, .remaining = res.remaining orelse 0 };
                    reply.registered = &registered_reply;
                },
                .MergeClass => {
                    const index: u32 = @intCast(out.merge_class.?.row);

                    try state.graph.unify(@fromBackingInt(index), @fromBackingInt(out.merge_class.?.right), state.graph.nodes.items(.span)[index]);
                },
                .RequireSequenceList => try SequenceProjection.defaultList(&state.graph, out.site_value.?),
                .MaterializeOptional => for (out.optionals.?) |opt| {
                    const count = std.math.cast(usize, opt.layers) orelse return error.OutOfMemory;
                    const id = try state.graph.addContainers(@fromBackingInt(opt.payload), .optional, count, state.graph.nodes.items(.span)[opt.node]);
                    const row: u32 = @intCast(opt.row);

                    try state.graph.unify(@fromBackingInt(row), id, state.graph.nodes.items(.span)[row]);
                },
                .DefaultIndex => try SequenceProjection.defaultIndex(&state.graph, out.default_index.?),
                .Resolve => {
                    const resolution = out.resolve.?;

                    try Graph.Resolution.apply(&frame.resolution, resolution);

                    if (resolution.publication != null) frame.assignments.topology.bindTypes(&state.graph);

                    refresh_views = false;
                },
                .RejectDiagnostic => return SequenceProjection.rejectDiagnostic(&state.graph, out.diagnostic.?),
                .DrainWatchlist => refresh_views = false,
            }

            if (refresh_views) frame.refresh(&state.graph);
            if (cursor_buf.phase == .PropagateWatchlist and cursor_buf.next == 0) WatchlistRun.refill(&state.graph, frame);

            if (cursor_buf.construction == null and cursor_buf.selection == null and cursor_buf.classes_state == null and
                cursor_buf.classes == null and cursor_buf.merge == null and cursor_buf.materialization == null and cursor_buf.validation == null)
            {
                frame.steps.limit = 64 << 10;

                frame.steps.arena.reset(frame.steps.limit);
            } else try frame.steps.preserve(&cursor_buf);
        }
    }
    fn runSignatures(state: *State, stages: *Stages) Error!void {
        const SigReq = std.meta.Child(@typeInfo(@FieldType(RuleInput, "signatures")).optional.child);
        const SigState = std.meta.Child(@typeInfo(@FieldType(SigReq, "state")).optional.child);
        var sig_buf: SigState = undefined;
        const frame = &stages.inference;
        var sig_req: SigReq = .{ .request = &stages.signatures.input, .state = null };
        var req = empty(RuleInput);

        req.signatures = &sig_req;

        while (true) {
            const out = (try callBorrowed(frame.steps.arena.allocator(), &req)).signatures.?;

            if (out.done) {
                publishFlowSignatures(state, out.table.?);

                return;
            }

            sig_buf = out.state.*;
            sig_req.state = &sig_buf;

            try Graph.Resolution.apply(&frame.resolution, out.resolve.?);
            try frame.steps.preserve(&sig_buf);
        }
    }
    pub fn prepare(state: *State, stages: *Stages, idle: std.mem.Allocator) void {
        const derivation = state.derivation;
        const backing = derivation.backing;

        stages.* = .{
            .idle = idle,
            .scope = .{ .active = idle },
            .declarations = .init(backing),
            .collection_scratch = .init(backing),
            .body = .{
                .graph = undefined,
                .modules = undefined,
                .source_map = undefined,
                .states = undefined,
                .arguments = derivation.inputs,
                .requests = &state.requests,
                .scope = .init(backing),
            },
            .inference = .{ .steps = .{ .arena = .init(backing) }, .workspace = .init(backing), .closure = .init(backing) },
        };

        state.stages = stages;
    }
    pub const Stages = struct {
        idle: std.mem.Allocator,
        scope: zx.memory.ArenaScope,
        declarations: zx.Arena,
        ports: PortsInput = undefined,
        port_origins: std.meta.Child(@FieldType(PortsInput, "origins")) = undefined,
        port_locations: zx.memory.ReadColumn = undefined,
        body: Collection,
        collection: Collection.Execution.Frame = .{},
        collection_scratch: std.heap.ArenaAllocator,
        inference: InferenceState,
        signatures: Signatures.Frame = .{},
        pub fn deinit(self: *Stages) void {
            self.inference.deinit(&self.scope);
            self.collection_scratch.deinit();
            self.body.scope.deinit();
            self.declarations.deinit();
        }
    };
    pub const State = struct {
        derivation: *Derivation,
        source_map: SourceMap = undefined,
        started: bool = false,
        graph_open: bool = false,
        workspace: zx.Arena,
        pending: zx.Arena,
        reporter: zx.Reporter = .{},
        graph: Graph = undefined,
        requests: Requests = .{},
        ports: PortStorage.Slice = undefined,
        stages: *Stages = undefined,
        pub fn open(self: *State) Error!void {
            const owner = self.derivation;

            self.source_map = SourceMap.init(owner.backing, owner.sources) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;

                return owner.fail(.{
                    .path = owner.entry,
                    .location = if (owner.entry_index) |row| owner.sources[row].node.location else .{ .offset = 0, .line = 1, .column = 1 },
                    .code = "unsupported",
                    .message = "RX source positions exceed the supported address range",
                });
            };

            self.started = true;
            self.stages.body.source_map = self.source_map;
        }
        pub fn close(self: *State) void {
            if (self.started) {
                self.source_map.deinit(self.derivation.backing);

                self.started = false;
            }

            if (self.graph_open) {
                self.graph.releasePending();

                self.graph_open = false;
            }

            self.workspace.reset(0);
            self.pending.reset(0);
        }
        fn openGraph(self: *State) Error!void {
            const derivation = self.derivation;
            const loaded = &derivation.prepared.?;

            self.graph = try Graph.init(.{
                .graph = self.workspace.allocator(),
                .pending = self.pending.allocator(),
                .result = derivation.allocator,
                .backing = derivation.backing,
            }, &self.reporter, loaded.project.context.types);

            self.graph_open = true;
        }

        fn releasePending(self: *State) void {
            if (self.graph_open) {
                self.graph.releasePending();

                self.graph_open = false;
            }

            self.graph.pending = undefined;

            self.pending.reset(0);
        }

        fn publish(self: *State, table: Signatures.Table) void {
            const derivation = self.derivation;
            derivation.frame.resolved = table;
            derivation.frame.types = self.graph.types.items.view();
        }
        pub fn report(self: *State, err: Error) Error {
            const project = @import("../project.zig");
            const value = try project.report(self.derivation.allocator, self.source_map, self.reporter, err);

            self.derivation.issue.* = value.diagnostic;

            return error.InvalidSource;
        }
    };
    fn openFlowPorts(state: *State) Error!void {
        const stages = state.stages;
        const modules = state.derivation.prepared.?.modules;

        try state.openGraph();

        state.ports = try PortStorage.reserve(state.graph.types.allocator, modules.len);

        const declared = try Contracts.resolve(stages.declarations.allocator(), &state.graph, modules, state.source_map);

        stages.scope.active = stages.declarations.allocator();
        stages.port_locations = zx.memory.borrowNestedColumn(usize, &.{ "source", "node", "location", "offset" }, modules);
        stages.port_origins = .{ .ends = state.source_map.ends, .locations = @ptrCast(&stages.port_locations) };

        stages.ports = .{
            .owners = declared.owners,
            .types = @ptrCast(declared.types),
            .modules = modules.len,
            .origins = &stages.port_origins,
        };
    }
    fn bindFlowSignatures(state: *State) void {
        const stages = state.stages;
        const resolution = &stages.inference.resolution;
        const table = Signatures.borrow(state.ports, state.requests);

        stages.scope.active = stages.inference.workspace.allocator();

        resolution.bind(&state.graph, &stages.scope);
        stages.signatures.bind(&state.graph, table, &resolution.view);
    }
    fn publishFlowSignatures(state: *State, signatures: anytype) void {
        const stages = state.stages;
        const table = stages.signatures.table;
        const requests = &state.requests;
        const ports = state.ports;

        if (ports.len != 0) {
            @memcpy(@as([]u32, @ptrCast(requests.bindings.items(.value))), signatures.bindings);
            @memcpy(requests.tasks.items, signatures.tasks);
            @memcpy(@as([]u32, @ptrCast(ports.items(.input))), signatures.inputs);
            @memcpy(@as([]u32, @ptrCast(ports.items(.output))), signatures.outputs);
        }

        stages.scope.active = stages.idle;

        stages.inference.steps.arena.reset(0);

        _ = stages.inference.workspace.reset(.free_all);

        state.publish(table);
    }
    pub const InferenceState = struct {
        graph: *Graph = undefined,
        input: Solve = undefined,
        resolution: Graph.Resolution.Cursor = .{},
        steps: @import("constraints/step_scratch.zig"),
        workspace: std.heap.ArenaAllocator,
        closure: zx.Arena,
        scope: *zx.memory.ArenaScope = undefined,
        objects: Objects = .{},
        assignments: Assignments.ViewFrame = undefined,
        bindings: Bindings.Frame = undefined,
        non_null: NonNullFrame = undefined,
        projections: SequenceProjection.ProjectionFrame = undefined,
        active_indexes: []u64 = &.{},
        ready_storage: [64]std.meta.Child(std.meta.Elem(@FieldType(Solve, "ready_items"))) = undefined,
        ready_batch: [64]std.meta.Elem(@FieldType(Solve, "ready_items")) = undefined,
        view_sizes: ?[4]usize = null,
        pub fn bind(self: *InferenceState, graph: *Graph, scope: *zx.memory.ArenaScope) Error!void {
            self.graph = graph;
            self.scope = scope;
            scope.active = self.workspace.allocator();

            // Entry zero is the head; row r is stored as r + 1.
            self.active_indexes = try graph.pending.allocator.alloc(u64, graph.pending.indexes.len + 1);

            for (self.active_indexes[0..graph.pending.indexes.len], 1..) |*link, next| link.* = next;

            self.active_indexes[graph.pending.indexes.len] = 0;

            try WatchlistRun.init(graph);

            self.input = .{
                .revision = graph.revision,
                .void_revision = graph.void_revision,
                .has_objects = graph.pending.constructions.len != 0 or graph.pending.selections.len != 0,
                .ready_items = &.{},
                .bindings = &self.bindings.view,
                .non_null = &self.non_null.view,
                .lengths = &self.projections.lengths,
                .indexes = &self.projections.indexes,
                .assignments = &self.assignments.view,
                .objects = &self.objects.view,
                .sequences = &self.projections.sequences,
                .validation = &self.assignments.validation,
            };

            try self.objects.bind(graph, &self.closure, scope.active);

            self.view_sizes = null;

            self.refresh(graph);
        }

        pub fn refresh(self: *InferenceState, graph: *Graph) void {
            self.input.revision = graph.revision;
            self.input.void_revision = graph.void_revision;

            self.objects.syncRevision();

            const sizes = [4]usize{ graph.nodes.len, graph.pending.assignments.len, graph.pending.lengths.len, graph.types.items.count() };

            if (self.view_sizes) |previous| if (std.mem.eql(usize, &sizes, &previous)) return;

            self.view_sizes = sizes;

            self.bindings.bind(graph);
            self.non_null.bind(graph);
            self.projections.bindSequences(graph);
            self.projections.bindLengths(graph);
            self.projections.bindIndexes(graph, self.active_indexes);
            self.objects.refresh();
            self.assignments.bind(graph);
            self.resolution.bind(graph, self.scope);
            self.assignments.bindValidation(graph, &self.resolution.view);
        }

        pub fn release(self: *InferenceState) void {
            self.graph.watchlist = null;

            self.steps.arena.reset(0);

            self.steps.limit = 64 << 10;
            _ = self.workspace.reset(.free_all);

            self.closure.reset(0);
        }

        pub fn deinit(self: *InferenceState, _: *zx.memory.ArenaScope) void {
            self.steps.arena.deinit();
            self.workspace.deinit();
            self.closure.deinit();
        }
    };
    const Assignments = struct {
        const Topology = Graph.OptionalTopology;
        const Request = child(Solve, "assignments");
        const View = child(Request, "view");
        const Validation = child(Solve, "validation");
        const Rows = child(Request, "rows");
        const Sequences = child(Request, "sequences");

        pub const ViewFrame = struct {
            graph: *Graph,
            view: Request,
            validation: Validation,
            validation_columns: child(Validation, "columns"),
            topology: Topology(View),
            merge_view: View,
            nodes: child(Request, "nodes"),
            edges: child(Rows, "edges"),
            rows: Rows,
            sequences: Sequences,
            sequence_rows: child(Sequences, "sequence"),
            indexes: child(Request, "indexes"),
            pub fn bind(self: *ViewFrame, graph: *Graph) void {
                self.graph = graph;

                self.refresh();

                const edges = graph.pending.assignments.slice();

                self.edges = .{
                    .left = @ptrCast(edges.items(.value)),
                    .right = @ptrCast(edges.items(.expected)),
                };

                self.rows = .{ .edges = &self.edges, .spans = .Assignment };

                const sequences = graph.pending.sequences.slice();

                self.sequence_rows = .{ .values = @ptrCast(sequences.items(.value)), .elements = @ptrCast(sequences.items(.elements)) };
                self.sequences.sequence = &self.sequence_rows;
                self.sequences.spans = .Sequence;

                const indexes = graph.pending.indexes.slice();

                self.indexes = .{ .values = @ptrCast(indexes.items(.value)), .resolved = indexes.items(.resolved) };

                self.view = .{
                    .view = &self.merge_view,
                    .nodes = &self.nodes,
                    .rows = &self.rows,
                    .sequences = &self.sequences,
                    .indexes = &self.indexes,
                    .node_spans = .Node,
                };
            }
            pub fn bindValidation(self: *ViewFrame, graph: *Graph, resolver: @FieldType(Validation, "resolver")) void {
                const edges = graph.pending.assignments.slice();

                self.topology.bind(graph);

                self.validation_columns = .{
                    .graph = &self.topology.graph,
                    .left = @ptrCast(edges.items(.value)),
                    .right = @ptrCast(edges.items(.expected)),
                    .parents = graph.parents(),
                };

                self.validation = .{
                    .resolver = resolver,
                    .spans = .Assignment,
                    .columns = &self.validation_columns,
                };
            }
            pub fn refresh(self: *ViewFrame) void {
                const rows = self.graph.nodes.slice();

                self.topology.bind(self.graph);

                self.nodes = .{ .kinds = self.topology.graph.kinds, .allowed = rows.items(.allowed) };
                self.sequences.members = rows.items(.members);

                self.merge_view = .{
                    .graph = &self.topology.graph,
                    .parents = self.graph.parents(),
                    .known = &self.topology.known,
                    .allowed = self.nodes.allowed,
                };
            }
        };

        fn child(comptime T: type, comptime field: []const u8) type {
            return std.meta.Child(@FieldType(T, field));
        }
    };
};
