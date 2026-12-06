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

    const Expr = @import("../expression.zig");

    pub const Selection = struct {
        parsed: Expr.ParsedAttribute,
        subject: Graph.Id,
        labels: Expr.Condition.Cases,
    };
    pub fn openSelection(self: *Walker, attribute: rx.ast.Attribute) zx.Error!Selection {
        const path = self.module.source.path;
        const scope = self.expression.scope;
        var parsed = try Expr.ParsedAttribute.read(scope, attribute, path, self.arguments.cache);

        errdefer parsed.deinit();

        return .{ .parsed = parsed, .subject = try self.inferParsed(parsed.parsed(), attribute, null), .labels = .{ .allocator = scope, .owner = path } };
    }
    pub fn labelSelection(self: *Walker, attribute: rx.ast.Attribute, subject: Graph.Id, labels: *Expr.Condition.Cases) zx.Error!?bool {
        if (self.arguments.cache) |cache| {
            const parsed = try cache.getOrParse(attribute, self.module.source.path);
            _ = try self.inferParsed(parsed, attribute, subject);

            return Expr.Condition.boolean(parsed);
        }

        var parsed = try labels.label(attribute);

        defer parsed.deinit();

        _ = try self.inferParsed(&parsed, attribute, subject);

        return Expr.Condition.boolean(&parsed);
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
        .native => |result| block: {
            const span = expression.sourceSpan(result.value.parsed.expression.span);
            const value = try expression.graph.scalar(.string, span);

            if (expected) |target| {
                try expression.graph.expect(value, target, span);

                break :block target;
            }

            break :block value;
        },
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
        const getters = self.invocation.getters;

        if (getters.len == 0) return;

        const GetterScope = @import("../store.zig").GetterScope;
        var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
        var local = std.heap.BufferFirstAllocator.init(&buffer, expression.scope);
        var scratch = std.heap.ArenaAllocator.init(local.allocator());

        defer scratch.deinit();

        var known = expression.graph.knownView(GetterScope.Known);
        var rows = try GetterScope.plan(scratch.allocator(), getters, &known);

        if (rows.missing.len != 0) {
            _ = try expression.graph.registerKnown(rows.missing, null, self.span);
            known = expression.graph.knownView(GetterScope.Known);
            rows = try GetterScope.plan(scratch.allocator(), getters, &known);
        }

        const first = expression.bindings.len;

        try expression.bindings.resize(expression.scope, first + getters.len);

        @memcpy(expression.bindings.items(.name)[first..], rows.names);
        @memcpy(std.mem.sliceAsBytes(expression.bindings.items(.value)[first..]), std.mem.sliceAsBytes(rows.values));
        @memset(expression.bindings.items(.span)[first..], .{ .start = 0, .end = 0 });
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
    pub const Execution = struct {
        const Input = Solver.CollectionInput;
        const ColumnsField = @FieldType(Input, "default_columns");
        const Columns = zx.facade.DerefOne(ColumnsField);
        const EdgesField = @FieldType(Columns, "edges");
        const KnownField = @FieldType(Input, "default_known");
        pub const Frame = struct {
            state: *Self = undefined,
            input: Input = undefined,
            shortcuts: zx.memory.ReadColumn = undefined,
            edges: zx.facade.DerefOne(EdgesField) = undefined,
            known: zx.facade.DerefOne(KnownField) = undefined,
            columns: Columns = undefined,
            pub fn bind(self: *Frame, state: *Self) void {
                self.state = state;
                self.shortcuts = zx.memory.borrowReadColumn(bool, "deferred_shortcut", state.modules);

                self.input = .{
                    .modules = state.modules.len,
                    .shortcuts = zx.columns.pointer(@FieldType(Input, "shortcuts"), @as(*const zx.memory.ReadColumn, &self.shortcuts)),
                    .fixed = state.states.items(.input_fixed),
                    .default_columns = rx.ptrOrVal(ColumnsField, &self.columns),
                    .default_known = rx.ptrOrVal(KnownField, &self.known),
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
                    .edges = rx.ptrOrVal(EdgesField, &frame.edges),
                };

                frame.input.default_columns = rx.ptrOrVal(ColumnsField, &frame.columns);
                frame.input.default_known = rx.ptrOrVal(KnownField, &frame.known);

                return graph.parents();
            }
        };
    };
};

pub const Solver = struct {
    const Derivation = @import("../project.zig").Derivation;
    const Bindings = @import("../inference/bindings.zig");

    const NonNullFrame = struct {
        const View = zx.facade.DerefOne(@FieldType(Solve, "non_null"));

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
                .graph = rx.ptrOrVal(@FieldType(View, "graph"), &self.topology.graph),
                .parents = graph.parents(),
                .known = rx.ptrOrVal(@FieldType(View, "known"), &self.topology.known),
                .sources = @ptrCast(projections.items(.source)),
                .values = @ptrCast(projections.items(.value)),
            };
        }
    };

    const Objects = @import("../inference/object_closure/replay.zig");
    const SequenceProjection = @import("../inference/sequences.zig").Projection;
    const Contracts = @import("contracts.zig");
    const Signatures = @import("signatures.zig");
    const Error = zx.Error;
    pub const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExecuteInference", "rx_execute_inference");
    pub const RuleInput = rule.ValueInput;
    pub const PortsInput = zx.facade.DerefOne(@typeInfo(@FieldType(RuleInput, "ports")).optional.child);
    pub const CollectionInput = zx.facade.DerefOne(@FieldType(zx.facade.DerefOne(@typeInfo(@FieldType(RuleInput, "collection")).optional.child), "request"));
    pub const Solve = zx.facade.DerefOne(@FieldType(zx.facade.DerefOne(@typeInfo(@FieldType(RuleInput, "solve")).optional.child), "request"));
    pub const SignaturesInput = zx.facade.DerefOne(@FieldType(zx.facade.DerefOne(@typeInfo(@FieldType(RuleInput, "signatures")).optional.child), "request"));

    pub fn empty(comptime T: type) T {
        var out: T = undefined;

        inline for (@typeInfo(T).@"struct".field_names) |name| {
            if (@typeInfo(@FieldType(T, name)) == .optional) @field(out, name) = null;
        }

        return out;
    }

    pub fn callBorrowed(allocator: std.mem.Allocator, request: *const RuleInput) Error!rule.ValueOutput {
        return rule.executeCanonical(allocator, request.*) catch |err| switch (@as(anyerror, err)) {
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

        ports_req.ports = rx.ptrOrVal(@typeInfo(@FieldType(RuleInput, "ports")).optional.child, &stages.ports);

        const ports_out = try callBorrowed(stages.scope.allocator(), &ports_req);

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

    const CollOptChild = @typeInfo(@FieldType(RuleInput, "collection")).optional.child;
    const CollReq = zx.facade.DerefOne(CollOptChild);
    const CollOut = @typeInfo(@FieldType(rule.ValueOutput, "collection")).optional.child;

    fn callColl(allocator: std.mem.Allocator, req: *RuleInput, coll: *CollReq, comptime field: []const u8, value: @FieldType(CollReq, field)) Error!CollOut {
        @field(coll.*, field) = value;
        defer @field(coll.*, field) = null;

        req.collection = rx.ptrOrVal(CollOptChild, coll);

        return (try callBorrowed(allocator, req)).collection.?;
    }
    fn runCollection(state: *State, stages: *Stages) Error!void {
        const body = &stages.body;
        const alloc = stages.scope.allocator();
        const modules = state.derivation.prepared.?.modules.len;
        var req = empty(RuleInput);
        var coll = empty(CollReq);
        var unused: u64 = 0;

        coll.request = rx.ptrOrVal(@FieldType(CollReq, "request"), &stages.collection.input);

        var shortcut = if (modules == 0) false else (try callColl(alloc, &req, &coll, "row", 0)).shortcut;
        const PublishOptChild = @typeInfo(@FieldType(CollReq, "publish")).optional.child;
        const PublishPayload = zx.facade.DerefOne(PublishOptChild);
        const BodyField = @FieldType(PublishPayload, "body");

        for (0..modules) |row| {
            body.open(row);

            if (shortcut) try body.walker.forwardShortcut() else try Flow.infer(&body.walker);

            const body_val: zx.facade.DerefOne(BodyField) = .{
                .returned = body.walker.returned,
                .used = body.expression.input_used,
                .binding_end = body.requests.bindings.len,
                .task_end = body.requests.tasks.items.len,
            };

            const pub_val: PublishPayload = .{
                .row = row,
                .shortcut = shortcut,
                .body = rx.ptrOrVal(BodyField, &body_val),
            };

            const step = try callColl(alloc, &req, &coll, "publish", rx.ptrOrVal(PublishOptChild, &pub_val));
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

        const DefaultsOpenOptChild = @typeInfo(@FieldType(CollReq, "defaults_open")).optional.child;
        const DefaultsNextOptChild = @typeInfo(@FieldType(CollReq, "defaults_next")).optional.child;
        const defaults_parents = stages.collection.openDefaults();

        coll.request = rx.ptrOrVal(@FieldType(CollReq, "request"), &stages.collection.input);

        const open_val: zx.facade.DerefOne(DefaultsOpenOptChild) = .{ .unused = unused, .parents = defaults_parents };
        const opened_defaults = (try callColl(alloc, &req, &coll, "defaults_open", rx.ptrOrVal(DefaultsOpenOptChild, &open_val))).defaults.?;
        var defaults = if (comptime @typeInfo(@TypeOf(opened_defaults)) == .pointer) opened_defaults.* else opened_defaults;

        while (defaults.next < defaults.columns.inputs.len) {
            const step = try callColl(alloc, &req, &coll, "defaults_next", rx.ptrOrVal(DefaultsNextOptChild, &defaults));
            const next_defaults = step.defaults.?;

            defaults = if (comptime @typeInfo(@TypeOf(next_defaults)) == .pointer) next_defaults.* else next_defaults;

            if (step.default_input) |input_id| {
                try body.defaultType(@fromBackingInt(input_id), @fromBackingInt(step.default_type.?));

                defaults.parents = state.graph.parents();
            }
        }
    }
    fn runSolver(state: *State, stages: *Stages) Error!void {
        const frame = &stages.inference;
        const SolveOptChild = @typeInfo(@FieldType(RuleInput, "solve")).optional.child;
        const SolveReq = zx.facade.DerefOne(SolveOptChild);
        const CursorOptChild = @typeInfo(@FieldType(SolveReq, "cursor")).optional.child;
        const Cursor = zx.facade.DerefOne(CursorOptChild);
        const ReplyOptChild = @typeInfo(@FieldType(SolveReq, "reply")).optional.child;
        const Reply = zx.facade.DerefOne(ReplyOptChild);
        const ObjReplyOptChild = @typeInfo(@FieldType(Reply, "objects")).optional.child;
        const ObjReply = zx.facade.DerefOne(ObjReplyOptChild);
        const RegReplyOptChild = @typeInfo(@FieldType(Reply, "registered")).optional.child;
        var cursor_buf: Cursor = undefined;
        var has_cursor = false;
        var reply = empty(Reply);
        var objects_reply: ObjReply = undefined;
        var registered_reply: zx.facade.DerefOne(RegReplyOptChild) = undefined;
        var solve_req: SolveReq = .{ .request = rx.ptrOrVal(@FieldType(SolveReq, "request"), &frame.input), .cursor = null, .reply = null };
        var req = empty(RuleInput);

        while (true) {
            solve_req.request = rx.ptrOrVal(@FieldType(SolveReq, "request"), &frame.input);
            solve_req.cursor = if (has_cursor) rx.ptrOrVal(CursorOptChild, &cursor_buf) else null;
            solve_req.reply = rx.ptrOrVal(ReplyOptChild, &reply);
            req.solve = rx.ptrOrVal(SolveOptChild, &solve_req);

            const solve_res = try callBorrowed(frame.steps.arena.allocator(), &req);
            const out = solve_res.solve.?;

            cursor_buf = if (comptime @typeInfo(@TypeOf(out.cursor)) == .pointer) out.cursor.* else out.cursor;
            has_cursor = true;
            reply = empty(Reply);

            if (out.watch_update) |upd| try frame.applyWatch(upd);

            var refresh_views = true;

            switch (out.action) {
                .Step => unreachable,
                .Done => return,
                .UnifyBinding => try frame.bindings.unify(@intCast(out.unify.?.row), out.unify.?.right),
                .RejectBinding => return frame.bindings.reject(out.binding_diagnostic.?),
                .NonNull => {
                    const nn = out.non_null.?;
                    const row: usize = @intCast(nn.row);
                    const span = frame.non_null.spans[row];

                    const right = if (nn.infer)
                        @backingInt(try state.graph.add(.{ .optional = @fromBackingInt(nn.right) }, span))

                    else if (nn.register)
                        @backingInt(try state.graph.known(@fromBackingInt(nn.right), span))
                    else
                        nn.right;

                    try state.graph.unify(@fromBackingInt(nn.left), @fromBackingInt(right), span);
                },
                .ExpectSequence => try SequenceProjection.applySequence(&state.graph, out.sequence.?),
                .Objects => {
                    const obj = try frame.objects.applyOutcome(out.objects.?, cursor_buf);

                    objects_reply = empty(ObjReply);
                    objects_reply.ready = obj.ready;
                    objects_reply.id = obj.id;
                    reply.objects = rx.ptrOrVal(ObjReplyOptChild, &objects_reply);
                },
                .ApplyLength => try SequenceProjection.applyLength(&state.graph, out.length.?),
                .Index => {
                    const idx = out.index.?;

                    if (idx.mark_row) |mark| state.graph.pending.indexes.items(.resolved)[@intCast(mark)] = true;
                    if (idx.application) |app| try SequenceProjection.applyIndex(&state.graph, null, app);

                    refresh_views = idx.application != null;
                },
                .AssignmentDepth => return state.graph.reporter.fail(.unsupported, state.graph.nodes.items(.span)[out.node.?], "type inference nesting exceeds 256 levels"),
                .RegisterPayload => {
                    const reg = out.register.?;
                    const res = try state.graph.registerKnown(&.{reg.right}, reg.budget, state.graph.nodes.items(.span)[reg.left]);
                    registered_reply = .{ .id = res.value, .remaining = res.remaining orelse 0 };
                    reply.registered = rx.ptrOrVal(RegReplyOptChild, &registered_reply);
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

                    if (resolution.publication != null) {
                        frame.assignments.bindValidation(&state.graph, rx.ptrOrVal(@FieldType(Assignments.Validation, "resolver"), &frame.resolution.view));
                        frame.syncInputs();
                    }

                    refresh_views = false;
                },
                .RejectDiagnostic => return SequenceProjection.rejectDiagnostic(&state.graph, out.diagnostic.?),
                .WatchUpdate => refresh_views = false,
            }

            if (refresh_views) frame.refresh(&state.graph);

            if (cursor_buf.construction == null and cursor_buf.selection == null and cursor_buf.classes_state == null and
                cursor_buf.classes == null and cursor_buf.merge == null and cursor_buf.materialization == null and cursor_buf.validation == null and
                cursor_buf.watch_ready.len == 0)
            {
                frame.steps.limit = 64 << 10;

                frame.steps.arena.reset(frame.steps.limit);
            } else try frame.steps.preserve(&cursor_buf);
        }
    }
    fn runSignatures(state: *State, stages: *Stages) Error!void {
        const SigOptChild = @typeInfo(@FieldType(RuleInput, "signatures")).optional.child;
        const SigReq = zx.facade.DerefOne(SigOptChild);
        const SigStateOptChild = @typeInfo(@FieldType(SigReq, "state")).optional.child;
        const SigState = zx.facade.DerefOne(SigStateOptChild);
        var sig_buf: SigState = undefined;
        var has_state = false;
        const frame = &stages.inference;
        var sig_req: SigReq = .{ .request = rx.ptrOrVal(@FieldType(SigReq, "request"), &stages.signatures.input), .state = null };
        var req = empty(RuleInput);

        while (true) {
            stages.signatures.input.resolver = rx.ptrOrVal(@FieldType(SignaturesInput, "resolver"), &frame.resolution.view);
            sig_req.request = rx.ptrOrVal(@FieldType(SigReq, "request"), &stages.signatures.input);
            sig_req.state = if (has_state) rx.ptrOrVal(SigStateOptChild, &sig_buf) else null;
            req.signatures = rx.ptrOrVal(SigOptChild, &sig_req);
            const out = (try callBorrowed(frame.steps.arena.allocator(), &req)).signatures.?;

            if (out.done) {
                publishFlowSignatures(state, out.table.?);

                return;
            }

            sig_buf = if (comptime @typeInfo(@TypeOf(out.state)) == .pointer) out.state.* else out.state;
            has_state = true;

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
        port_origins: zx.facade.DerefOne(@FieldType(PortsInput, "origins")) = undefined,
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

            self.releasePending();
            self.workspace.reset(0);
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
        stages.port_origins = .{ .ends = state.source_map.ends, .locations = zx.columns.pointer(@FieldType(@TypeOf(stages.port_origins), "locations"), @as(*const @TypeOf(stages.port_locations), &stages.port_locations)) };

        stages.ports = .{
            .owners = declared.owners,
            .types = @ptrCast(declared.types),
            .modules = modules.len,
            .origins = rx.ptrOrVal(@FieldType(PortsInput, "origins"), &stages.port_origins),
        };
    }
    fn bindFlowSignatures(state: *State) void {
        const stages = state.stages;
        const resolution = &stages.inference.resolution;
        const table = Signatures.borrow(state.ports, state.requests);

        stages.scope.active = stages.inference.workspace.allocator();

        resolution.bind(&state.graph, &stages.scope);
        stages.signatures.bind(&state.graph, table, rx.ptrOrVal(@FieldType(SignaturesInput, "resolver"), &resolution.view));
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
        const WatchView = zx.facade.DerefOne(@FieldType(Solve, "watch"));
        const WatchItem = std.meta.Elem(@FieldType(WatchView, "items"));

        graph: *Graph = undefined,
        input: Solve = undefined,
        watch_view: WatchView = undefined,
        watch_items: std.ArrayList(WatchItem) = .empty,
        watch_head: std.ArrayList(u32) = .empty,
        watch_link: std.ArrayList(u32) = .empty,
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
        view_sizes: ?[4]usize = null,
        pub fn bind(self: *InferenceState, graph: *Graph, scope: *zx.memory.ArenaScope) Error!void {
            self.graph = graph;
            self.scope = scope;
            scope.active = self.workspace.allocator();

            self.input = .{
                .revision = graph.revision,
                .void_revision = graph.void_revision,
                .has_objects = graph.pending.constructions.len != 0 or graph.pending.selections.len != 0,
                .watch = undefined,
                .bindings = undefined,
                .non_null = undefined,
                .lengths = undefined,
                .indexes = undefined,
                .assignments = undefined,
                .objects = undefined,
                .sequences = undefined,
                .validation = undefined,
            };

            try self.objects.bind(graph, &self.closure, scope.active);

            self.view_sizes = null;

            self.refresh(graph);
        }

        pub fn syncInputs(self: *InferenceState) void {
            self.input.watch = rx.ptrOrVal(@FieldType(Solve, "watch"), &self.watch_view);
            self.input.bindings = rx.ptrOrVal(@FieldType(Solve, "bindings"), &self.bindings.view);
            self.input.non_null = rx.ptrOrVal(@FieldType(Solve, "non_null"), &self.non_null.view);
            self.input.lengths = rx.ptrOrVal(@FieldType(Solve, "lengths"), &self.projections.lengths);
            self.input.indexes = rx.ptrOrVal(@FieldType(Solve, "indexes"), &self.projections.indexes);
            self.input.assignments = rx.ptrOrVal(@FieldType(Solve, "assignments"), &self.assignments.view);
            self.input.objects = rx.ptrOrVal(@FieldType(Solve, "objects"), &self.objects.view);
            self.input.sequences = rx.ptrOrVal(@FieldType(Solve, "sequences"), &self.projections.sequences);
            self.input.validation = rx.ptrOrVal(@FieldType(Solve, "validation"), &self.assignments.validation);
        }

        fn cloneWatchItem(alloc: std.mem.Allocator, item: WatchItem) std.mem.Allocator.Error!WatchItem {
            if (comptime @typeInfo(WatchItem) != .pointer) return item;

            const copy = try alloc.create(std.meta.Child(WatchItem));

            copy.* = item.*;

            return copy;
        }
        pub fn applyWatch(self: *InferenceState, upd: anytype) std.mem.Allocator.Error!void {
            const alloc = self.workspace.allocator();

            if (upd.seed) |s| {
                self.watch_items = .empty;
                self.watch_head = .empty;
                self.watch_link = .empty;

                try self.watch_items.ensureTotalCapacity(alloc, s.items.len);
                for (s.items) |it| self.watch_items.appendAssumeCapacity(try cloneWatchItem(alloc, it));
                try self.watch_head.appendSlice(alloc, s.head);
                try self.watch_link.appendSlice(alloc, s.link);
            } else {
                const target_nodes: usize = @intCast(upd.node_count);

                if (target_nodes > self.watch_head.items.len) try self.watch_head.appendNTimes(alloc, 0, target_nodes - self.watch_head.items.len);
                for (upd.cleared_heads) |n| self.watch_head.items[n] = 0;

                for (upd.relinks) |r| {
                    self.watch_link.items[r.item] = self.watch_head.items[r.root];
                    self.watch_head.items[r.root] = r.item + 1;
                }

                for (upd.appended) |a| {
                    const idx: u32 = @intCast(self.watch_items.items.len);

                    try self.watch_items.append(alloc, try cloneWatchItem(alloc, a));
                    try self.watch_link.append(alloc, self.watch_head.items[a.root]);

                    self.watch_head.items[a.root] = idx + 1;
                }
            }

            self.watch_view = .{ .items = self.watch_items.items, .head = self.watch_head.items, .link = self.watch_link.items, .events = self.graph.watch_events.items };
            self.input.watch = rx.ptrOrVal(@FieldType(Solve, "watch"), &self.watch_view);
        }

        pub fn refresh(self: *InferenceState, graph: *Graph) void {
            self.input.revision = graph.revision;
            self.input.void_revision = graph.void_revision;
            self.watch_view = .{ .items = self.watch_items.items, .head = self.watch_head.items, .link = self.watch_link.items, .events = graph.watch_events.items };

            self.objects.syncRevision();

            const sizes = [4]usize{ graph.nodes.len, graph.pending.assignments.len, graph.pending.lengths.len, graph.types.items.count() };

            if (self.view_sizes) |previous| if (std.mem.eql(usize, &sizes, &previous)) {
                self.syncInputs();

                return;
            };

            self.view_sizes = sizes;

            self.bindings.bind(graph);
            self.non_null.bind(graph);
            self.projections.bindSequences(graph);
            self.projections.bindLengths(graph);
            self.projections.bindIndexes(graph);
            self.objects.refresh();
            self.assignments.bind(graph);
            self.resolution.bind(graph, self.scope);
            self.assignments.bindValidation(graph, rx.ptrOrVal(@FieldType(Assignments.Validation, "resolver"), &self.resolution.view));
            self.syncInputs();
        }

        pub fn release(self: *InferenceState) void {
            self.watch_items = .empty;
            self.watch_head = .empty;
            self.watch_link = .empty;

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
                const rows = graph.nodes.slice();

                self.graph = graph;

                self.topology.bind(graph);

                self.nodes = .{ .kinds = self.topology.graph.kinds, .allowed = rows.items(.allowed) };
                self.sequences.members = rows.items(.members);

                self.merge_view = .{
                    .graph = rx.ptrOrVal(@FieldType(View, "graph"), &self.topology.graph),
                    .parents = graph.parents(),
                    .known = rx.ptrOrVal(@FieldType(View, "known"), &self.topology.known),
                    .allowed = self.nodes.allowed,
                };

                const edges = graph.pending.assignments.slice();

                self.edges = .{
                    .left = @ptrCast(edges.items(.value)),
                    .right = @ptrCast(edges.items(.expected)),
                };

                self.rows = .{ .edges = rx.ptrOrVal(@FieldType(Rows, "edges"), &self.edges), .spans = .Assignment };

                const sequences = graph.pending.sequences.slice();

                self.sequence_rows = .{ .values = @ptrCast(sequences.items(.value)), .elements = @ptrCast(sequences.items(.elements)) };
                self.sequences.sequence = rx.ptrOrVal(@FieldType(Sequences, "sequence"), &self.sequence_rows);
                self.sequences.spans = .Sequence;

                const indexes = graph.pending.indexes.slice();

                self.indexes = .{ .values = @ptrCast(indexes.items(.value)), .resolved = indexes.items(.resolved) };

                self.view = .{
                    .view = rx.ptrOrVal(@FieldType(Request, "view"), &self.merge_view),
                    .nodes = rx.ptrOrVal(@FieldType(Request, "nodes"), &self.nodes),
                    .rows = rx.ptrOrVal(@FieldType(Request, "rows"), &self.rows),
                    .sequences = rx.ptrOrVal(@FieldType(Request, "sequences"), &self.sequences),
                    .indexes = rx.ptrOrVal(@FieldType(Request, "indexes"), &self.indexes),
                    .node_spans = .Node,
                };
            }
            pub fn bindValidation(self: *ViewFrame, graph: *Graph, resolver: @FieldType(Validation, "resolver")) void {
                const edges = graph.pending.assignments.slice();

                self.topology.bind(graph);

                self.validation_columns = .{
                    .graph = rx.ptrOrVal(@FieldType(@TypeOf(self.validation_columns), "graph"), &self.topology.graph),
                    .left = @ptrCast(edges.items(.value)),
                    .right = @ptrCast(edges.items(.expected)),
                    .parents = graph.parents(),
                };

                self.validation = .{
                    .resolver = resolver,
                    .spans = .Assignment,
                    .columns = rx.ptrOrVal(@FieldType(Validation, "columns"), &self.validation_columns),
                };
            }
        };

        fn child(comptime T: type, comptime field: []const u8) type {
            return zx.facade.DerefOne(@FieldType(T, field));
        }
    };
};
