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
const Collection = @import("constraints/collection.zig");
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
    const condition = @import("../condition.zig");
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
