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

pub fn collectSeed(graph: *Graph, modules: []const Prepared.Module, source_map: SourceMap, arguments: *const Inputs, requests: *Requests) zx.Error!Ports {
    const states = try PortStorage.initializeSeed(graph, modules, source_map);

    var collection: Collection = .{
        .graph = graph,
        .modules = modules,
        .source_map = source_map,
        .states = states,
        .arguments = arguments,
        .requests = requests,
        .scope = zx.Arena.init(graph.scratch),
    };

    defer collection.scope.deinit();

    try collection.seed();

    return states;
}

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
        _ = try inferAttribute(self.expression, self.module.source.path, attribute, self.output);
    }
    pub fn enterParallelTask(self: *Walker, entry: *const Flow.Task) zx.Error!void {
        self.output = try self.expression.graph.add(.unknown, self.taskSpan(entry));
        self.returned = false;
    }

    pub fn finishTask(self: *Walker, entry: *const Flow.Task, parallel_task: bool, bindings: usize, parent_output: Graph.Id, parent_returned: bool, outputs: *Scope.Storage) zx.Error!void {
        const output = if (parallel_task) try self.parallelTaskOutput(entry) else try self.taskOutput(entry);

        if (parallel_task) {
            try self.requestTaskOutput(entry);

            self.output = parent_output;
            self.returned = parent_returned;
        }

        self.expression.bindings.shrinkRetainingCapacity(bindings);

        if (output) |value| try self.bindTaskOutput(entry, value, outputs);
    }

    pub fn taskOutput(self: *Walker, entry: *const Flow.Task) zx.Error!?Graph.Id {
        const attribute = entry.output orelse return null;

        return try inferAttribute(self.expression, self.module.source.path, attribute.*, null);
    }
    pub fn parallelTaskOutput(self: *Walker, entry: *const Flow.Task) zx.Error!Graph.Id {
        if (!self.returned) {
            const graph = self.expression.graph;
            const span = self.taskSpan(entry);

            try graph.unify(self.output, try graph.scalar(.void, span), span);
        }

        return self.output;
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
        if (@import("../inference/bindings.zig").isVoid(graph, output)) return;
        try Scope.check(graph, expression.bindings.slice(), expression.bindings.len, binding, "flow result paths must not overlap; each visible Call target name must be unique");
        try outputs.append(expression.scope, binding);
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
        .indexed => |result| if (@import("frontend").ExpressionInput.indexed_enabled) block: {
            var scratch = std.heap.ArenaAllocator.init(expression.graph.scratch);

            defer scratch.deinit();

            const view = try result.view(scratch.allocator());

            break :block try expression.infer(view.expression(result.output.result), expected);
        } else unreachable,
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
        parsed: frontend.ExpressionInput.Result,
        labels: condition.Cases,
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
                    selection.parsed.deinit();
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
            var parsed = try @import("../expression.zig").Attribute.parseBorrowed(scope, selected.subject.*, owner);

            errdefer parsed.deinit();

            const subject = try walker.inferParsed(&parsed, selected.subject.*, null);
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
            var label = try selected.labels.label(attribute);

            defer label.deinit();

            _ = try self.walker.inferParsed(&label, attribute, selected.subject);

            return condition.boolean(&label);
        }
        pub fn refineCase(self: *Host, current: *Frame, first: usize) zx.Error!void {
            const selected = &current.payload.Selection;
            const expression = self.walker.expression;

            if (selected.cases[first].truth) |present| {
                try condition.assumeParsed(expression.graph.scratch, &selected.parsed, present, expression.conditionScope());
            }
        }
        pub fn pushCase(self: *Host, current: *Frame, first: usize, bindings: usize, facts: usize) zx.Error!void {
            const unit = current.payload.Selection.cases[first].body;
            const child = try self.stack.addOne(self.memory);
            child.* = .{ .cursor = Cursor.body(unit), .payload = .{ .Case = .{ .bindings = bindings, .facts = facts } } };
        }

        pub fn closeTask(self: *Host, parallel_task: bool) zx.Error!void {
            const walker = self.walker;
            const current = self.frame();
            const saved = if (parallel_task) current.payload.ParallelTask else current.payload.Task;
            const outputs = if (parallel_task) &self.stack.items[self.stack.items.len - 2].payload.Parallel else &walker.expression.bindings;

            try walker.finishTask(&walker.module.plan.tasks[saved.item], parallel_task, saved.bindings, saved.output, saved.returned, outputs);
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
    pub fn seed(self: *Self) zx.Error!void {
        const fixed = self.states.items(.input_fixed);
        const binding_ends = self.states.items(.binding_end);
        const task_ends = self.states.items(.task_end);
        var unused: usize = 0;

        for (0..self.modules.len) |row| {
            self.open(row);

            if (self.modules[row].deferred_shortcut) {
                try self.walker.forwardShortcut();

                fixed[row] = true;
            } else {
                try self.walker.inferBody();
                if (!self.walker.returned) try self.defaultType(self.walker.output, @import("frontend").types.scalarId(.void));

                fixed[row] = fixed[row] or self.expression.input_used;
            }

            unused += @intFromBool(!fixed[row]);
            binding_ends[row] = self.requests.bindings.len;
            task_ends[row] = self.requests.tasks.items.len;
        }

        self.scope.reset(0);

        if (unused != 0) try self.defaultInputs(fixed);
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
            pub fn commit(frame: *Frame, effect: anytype, reply: anytype) zx.Error!void {
                const state = frame.state;

                switch (effect.collection_step) {
                    .Open => state.open(@intCast(effect.row.?)),
                    .Release => state.scope.reset(0),
                    .Forward => {
                        try state.walker.forwardShortcut();

                        frame.summarize(reply);
                    },
                    .Infer => {
                        try state.walker.inferBody();

                        frame.summarize(reply);
                    },
                    .DefaultOutput => try state.defaultType(state.walker.output, @fromBackingInt(effect.default_type.?)),
                    .PublishPort => {
                        const index: usize = @intCast(effect.row.?);

                        state.states.items(.input_fixed)[index] = effect.fixed.?;
                        state.states.items(.binding_end)[index] = effect.binding_end.?;
                        state.states.items(.task_end)[index] = effect.task_end.?;
                    },
                    .OpenDefaults => reply.parents = frame.openDefaults(),
                    .DefaultInput => {
                        try state.defaultType(@fromBackingInt(effect.input.?), @fromBackingInt(effect.default_type.?));

                        reply.parents = state.graph.parents();
                    },
                }
            }
            fn summarize(frame: *Frame, reply: anytype) void {
                const state = frame.state;
                reply.returned = state.walker.returned;
                reply.used = state.expression.input_used;
                reply.bindings = state.requests.bindings.len;
                reply.tasks = state.requests.tasks.items.len;
            }
            fn openDefaults(frame: *Frame) []const u32 {
                const state = frame.state;
                const graph = state.graph;
                const edges = graph.pending.assignments.slice();

                frame.edges = .{
                    .left = @ptrCast(edges.items(.value)),
                    .right = @ptrCast(edges.items(.expected)),
                };

                frame.known = graph.pending.known_types.borrow(@TypeOf(frame.known));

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
                .parents = self.topology.parents,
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

    const Known = @import("../inference/known.zig");
    const Objects = @import("../inference/object_closure/replay.zig");
    const SequenceProjection = @import("../inference/sequences.zig").Projection;
    const Contracts = @import("contracts.zig");
    const Signatures = @import("signatures.zig");
    const Error = zx.Error;
    const generated = @import("rx_options").generated_graph;
    pub const rule = @import("generated_rx_execute_inference");
    pub const Input = std.meta.Child(@FieldType(std.meta.Child(rule.Input), "constraints"));
    pub const PortsInput = std.meta.Child(@FieldType(Input, "ports"));
    pub const CollectionInput = std.meta.Child(@FieldType(Input, "collection"));
    pub const Solve = std.meta.Child(@FieldType(Input, "solve"));
    pub const SignaturesInput = std.meta.Child(@FieldType(Input, "signatures"));

    pub fn slot(comptime marker: []const u8) []const u8 {
        inline for (@typeInfo(rule.zx_pending).@"struct".field_names) |name| {
            if (@hasField(std.meta.Child(Store(name)), marker)) return name;
        }

        @compileError("Missing constraint store field: " ++ marker);
    }

    pub fn Store(comptime name: []const u8) type {
        return std.meta.Child(@FieldType(rule.zx_pending, name));
    }

    const FlowSlot = slot("flow_step");
    const ReplaySlot = slot("revision");
    const ProjectionSlot = slot("projection_step");
    const ObjectSlot = slot("object_step");
    const CollectionSlot = slot("collection_step");
    const ResolveSlot = slot("resolve_step");
    pub const StorePointers = @Struct(.auto, null, @typeInfo(rule.zx_pending).@"struct".field_names, &storeTypes(), &@splat(.{}));

    fn storeTypes() [@typeInfo(rule.zx_pending).@"struct".field_names.len]type {
        const fields = @typeInfo(rule.zx_pending).@"struct".field_names;
        var types: [fields.len]type = undefined;

        for (fields, &types) |name, *member| member.* = Store(name);

        return types;
    }
    pub const Replies = struct {
        const execution = @import("../project.zig").execution;

        flow: std.meta.Child(Store(FlowSlot)) = .{ .flow_step = .OpenPorts, .batch = null, .signatures = null },
        replay: std.meta.Child(Store(ReplaySlot)) = execution.snapshot(std.meta.Child(Store(ReplaySlot)), .{ .step = .RefreshBindings, .id = 0, .revision = 0, .remaining = 0 }),
        projection: std.meta.Child(Store(ProjectionSlot)) = execution.snapshot(std.meta.Child(Store(ProjectionSlot)), .{ .projection_step = .Merge, .id = 0 }),
        object: std.meta.Child(Store(ObjectSlot)) = execution.snapshot(std.meta.Child(Store(ObjectSlot)), .{ .object_step = .FinishRow, .id = 0, .ready = false }),
        collection: std.meta.Child(Store(CollectionSlot)) = execution.snapshot(std.meta.Child(Store(CollectionSlot)), .{
            .collection_step = .Open,
            .returned = false,
            .used = false,
            .bindings = 0,
            .tasks = 0,
            .parents = @as([]const u32, &.{}),
        }),
        resolution: std.meta.Child(Store(ResolveSlot)) = execution.snapshot(std.meta.Child(Store(ResolveSlot)), .{ .resolve_step = .Record }),
        pub fn bind(self: *Replies, host: anytype, slots: anytype) void {
            inline for (.{
                .{ FlowSlot, "flow" },
                .{ ReplaySlot, "replay" },
                .{ ProjectionSlot, "projection" },
                .{ ObjectSlot, "object" },
                .{ CollectionSlot, "collection" },
                .{ ResolveSlot, "resolution" },
            }) |pair| {
                @field(slots, pair[0]) = &@field(self, pair[1]);
                @field(host, pair[0]) = &@field(slots, pair[0]);
            }
        }
    };
    pub fn runSeed(derivation: *Derivation) Error!void {
        const backing = derivation.backing;
        var state: State = .{ .derivation = derivation, .workspace = .init(backing), .pending = .init(backing) };

        defer state.workspace.deinit();
        defer state.pending.deinit();
        defer state.close();

        try state.open();

        state.seed() catch |err| return state.report(err);
    }
    pub fn prepare(state: *State, stages: *Stages, idle: std.mem.Allocator) Input {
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
            .inference = .{ .workspace = .init(backing), .closure = .init(backing) },
        };

        state.stages = stages;

        return .{
            .ports = &stages.ports,
            .collection = &stages.collection.input,
            .solve = &stages.inference.input,
            .signatures = &stages.signatures.input,
        };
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
        workspace: zx.Arena,
        pending: zx.Arena,
        reporter: zx.Reporter = .{},
        graph: Graph = undefined,
        requests: Requests = .{},
        ports: PortStorage.Slice = undefined,
        stages: if (generated) *Stages else void = undefined,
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

            if (comptime generated) self.stages.body.source_map = self.source_map;
        }
        pub fn close(self: *State) void {
            if (self.started) {
                self.source_map.deinit(self.derivation.backing);

                self.started = false;
            }
        }

        pub fn commit(self: *State, pending: rule.zx_pending, replies: *Replies) Error!void {
            const current = self.stages;
            const frame = &current.inference;

            if (@field(pending, FlowSlot)) |effect| switch (effect.flow_step) {
                .OpenPorts => try openFlowPorts(self),
                .PublishPorts => try PortStorage.publishBatch(&self.graph, self.ports, effect.batch.?),
                .ReleasePorts => releaseFlowPorts(self),
                .OpenCollection => openFlowCollection(self),
                .ReleaseCollection => releaseFlowCollection(self),
                .OpenSolver => openFlowSolver(self),
                .ReleasePending => releaseFlowPending(self),
                .BindSignatures => bindFlowSignatures(self),
                .PublishSignatures => publishFlowSignatures(self, effect.signatures.?),
            };

            if (@field(pending, ObjectSlot)) |effect| try frame.objects.commit(effect, &replies.object);
            if (@field(pending, CollectionSlot)) |effect| try current.collection.commit(effect, &replies.collection);
            if (@field(pending, ResolveSlot)) |effect| try Graph.Resolution.commit(&frame.resolution, effect);
            if (@field(pending, ProjectionSlot)) |effect| try SequenceProjection.commit(frame.graph, null, effect, &replies.projection);
            if (@field(pending, ReplaySlot)) |effect| try frame.replay(effect, &replies.replay);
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
        }

        fn releasePending(self: *State) void {
            self.graph.pending = undefined;

            self.pending.reset(0);
        }

        fn publish(self: *State, table: Signatures.Table) void {
            const derivation = self.derivation;
            derivation.frame.resolved = table;
            derivation.frame.types = self.graph.types.items.view();
        }
        fn seed(self: *State) Error!void {
            const derivation = self.derivation;
            const loaded = &derivation.prepared.?;

            try self.openGraph();

            self.ports = try collectSeed(&self.graph, loaded.modules, self.source_map, derivation.inputs, &self.requests);

            try @import("../inference/solve/seed.zig").finish(&self.graph);

            self.releasePending();
            self.publish(try Signatures.resolveSeed(&self.graph, self.ports, self.requests));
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

    fn releaseFlowPorts(state: *State) void {
        const stages = state.stages;

        stages.scope.active = stages.idle;

        stages.declarations.reset(0);
    }
    fn openFlowCollection(state: *State) void {
        const stages = state.stages;

        stages.body.graph = &state.graph;
        stages.body.modules = state.derivation.prepared.?.modules;
        stages.body.states = state.ports;
        stages.scope.active = stages.collection_scratch.allocator();

        stages.collection.bind(&stages.body);
    }
    fn releaseFlowCollection(state: *State) void {
        const stages = state.stages;

        stages.scope.active = stages.idle;
        _ = stages.collection_scratch.reset(.free_all);
    }
    fn openFlowSolver(state: *State) void {
        state.stages.inference.bind(&state.graph, &state.stages.scope);
    }

    fn releaseFlowPending(state: *State) void {
        const stages = state.stages;

        stages.scope.active = stages.idle;

        stages.inference.release();
        state.releasePending();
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
        _ = stages.inference.workspace.reset(.free_all);

        state.publish(table);
    }
    pub const InferenceState = struct {
        graph: *Graph = undefined,
        input: if (generated) Solve else void = undefined,
        resolution: if (generated) Graph.Resolution.Cursor else void = if (generated) .{} else {},
        workspace: std.heap.ArenaAllocator,
        closure: if (generated) std.heap.ArenaAllocator else void,
        scope: *zx.memory.ArenaScope = undefined,
        objects: if (generated) Objects else void = if (generated) .{} else {},
        assignments: if (generated) Assignments.ViewFrame else void = undefined,
        bindings: if (generated) Bindings.Frame else void = undefined,
        non_null: if (generated) NonNullFrame else void = undefined,
        projections: if (generated) SequenceProjection.ProjectionFrame else void = undefined,
        pub fn bind(self: *InferenceState, graph: *Graph, scope: *zx.memory.ArenaScope) void {
            self.graph = graph;
            self.scope = scope;
            scope.active = self.workspace.allocator();

            self.input = .{
                .bindings = &self.bindings.view,
                .non_null = &self.non_null.view,
                .lengths = &self.projections.lengths,
                .indexes = &self.projections.indexes,
                .assignments = &self.assignments.view,
                .objects = &self.objects.view,
                .sequences = &self.projections.sequences,
                .validation = &self.assignments.validation,
            };
        }
        pub fn release(self: *InferenceState) void {
            _ = self.workspace.reset(.free_all);
            _ = self.closure.reset(.free_all);
        }
        pub fn deinit(self: *InferenceState, scope: *zx.memory.ArenaScope) void {
            if (comptime generated) {
                self.resolution.close();
                self.objects.memory.close(scope);
            }

            self.workspace.deinit();

            if (comptime generated) self.closure.deinit();
        }
        pub fn replay(self: *InferenceState, effect: anytype, reply: anytype) zx.Error!void {
            const graph = self.graph;

            switch (effect.step) {
                .ReadRevision => reply.revision = graph.revision,
                .RefreshLengths => self.projections.bindLengths(graph),
                .RefreshIndexes => self.projections.bindIndexes(graph),
                .MarkIndexResolved => graph.pending.indexes.items(.resolved)[@intCast(effect.row.?)] = true,
                .RefreshSequences => self.projections.bindSequences(graph),
                .RefreshObjects => self.objects.bind(graph, &self.closure, self.scope),
                .RefreshAssignments => self.assignments.bind(graph),
                .RefreshValidation => {
                    self.resolution.bind(graph, self.scope);
                    self.assignments.bindValidation(graph, &self.resolution.view);
                },
                .RefreshAssignmentTypes => self.assignments.topology.bindTypes(graph),
                .RegisterAssignmentPayload => {
                    const span = graph.nodes.items(.span)[effect.left.?];
                    const result = try Known.registerPayload(graph, effect.right.?, effect.budget.?, span);

                    self.assignments.refresh();

                    reply.id = @backingInt(result.node);
                    reply.remaining = result.remaining;
                },
                .ReserveAssignmentOptional => {
                    const span = graph.nodes.items(.span)[effect.left.?];
                    const count = std.math.cast(usize, effect.budget.?) orelse return error.OutOfMemory;

                    reply.id = @backingInt(try graph.addContainers(@fromBackingInt(effect.right.?), .optional, count, span));
                },
                .MergeAssignmentClass => {
                    const index: u32 = @intCast(effect.row.?);

                    try graph.unify(@fromBackingInt(index), @fromBackingInt(effect.right.?), graph.nodes.items(.span)[index]);

                    self.assignments.refresh();
                },
                .RejectAssignmentDepth => return graph.reporter.fail(.unsupported, graph.nodes.items(.span)[effect.left.?], "type inference nesting exceeds 256 levels"),
                .UnifyBinding => try self.bindings.unify(@intCast(effect.row.?), effect.right.?),
                .RefreshBindings => self.bindings.bind(graph),
                .RejectBinding => return self.bindings.reject(effect.diagnostic.?),
                .MergeNonNull => try self.non_null.merge(@intCast(effect.row.?), effect.left.?, effect.right.?),
                .RefreshNonNull => self.non_null.bind(graph),
                .ReserveNonNull => reply.id = try self.non_null.reserve(@intCast(effect.row.?), effect.right.?),
                .RegisterNonNull => reply.id = try self.non_null.register(@intCast(effect.row.?), effect.right.?),
            }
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
                    .parents = self.topology.parents,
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
                    .parents = self.topology.parents,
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
