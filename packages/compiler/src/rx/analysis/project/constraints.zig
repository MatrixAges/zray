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
            const view = try result.view(expression.graph.scratch);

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
};

pub const Solver = struct {
    const Derivation = @import("../project.zig").Derivation;
    const Contracts = @import("contracts.zig");
    const Signatures = @import("signatures.zig");
    const StepScratch = @import("constraints/step_scratch.zig");
    const Error = zx.Error;
    pub const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExecuteInference", "rx_execute_inference");
    pub const RuleInput = rule.ValueInput;
    pub const PortsInput = zx.facade.DerefOne(@FieldType(RuleInput, "Ports"));
    pub const CollectionInput = zx.facade.DerefOne(@FieldType(zx.facade.DerefOne(@FieldType(RuleInput, "Collection")), "request"));
    pub const Solve = zx.facade.DerefOne(@FieldType(zx.facade.DerefOne(@FieldType(RuleInput, "Solve")), "request"));
    pub const SignaturesInput = zx.facade.DerefOne(@FieldType(RuleInput, "Signatures"));
    pub const GraphStateType = zx.facade.DerefOne(@FieldType(Solve, "graph"));
    pub const GraphNodes = zx.facade.DerefOne(@FieldType(GraphStateType, "nodes"));
    pub const StorageSlot = std.meta.Elem(@FieldType(GraphNodes, "fields"));
    pub const FieldStorage = zx.facade.DerefOne(@typeInfo(StorageSlot).optional.child);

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

        const ports_req: RuleInput = .{ .Ports = zx.facade.ref(@FieldType(RuleInput, "Ports"), &stages.ports) };

        const batches = switch (try callBorrowed(stages.scope.allocator(), &ports_req)) {
            .Batches => |value| value,
            else => unreachable,
        };

        for (batches) |batch| try PortStorage.publishBatch(&state.graph, state.ports, batch);

        stages.scope.active = stages.idle;

        stages.declarations.reset(0);

        stages.body.graph = &state.graph;
        stages.body.modules = state.derivation.prepared.?.modules;
        stages.body.states = state.ports;
        stages.scope.active = stages.collection_scratch.allocator();

        try runCollection(state, stages);

        stages.scope.active = stages.idle;
        _ = stages.collection_scratch.reset(.free_all);

        try stages.inference.bind(&state.graph, &stages.scope);
        try runSolver(state, stages);

        stages.scope.active = stages.idle;

        try runSignatures(state, stages);

        stages.inference.release();
        state.releasePending();
    }

    const CollReq = zx.facade.DerefOne(@FieldType(RuleInput, "Collection"));
    const CollOut = @FieldType(rule.ValueOutput, "Collection");

    fn callColl(allocator: std.mem.Allocator, coll: *CollReq, comptime field: []const u8, value: @FieldType(CollReq, field)) Error!CollOut {
        @field(coll.*, field) = value;
        defer @field(coll.*, field) = null;

        const req: RuleInput = .{ .Collection = zx.facade.ref(@FieldType(RuleInput, "Collection"), coll) };

        return switch (try callBorrowed(allocator, &req)) {
            .Collection => |out| out,
            else => unreachable,
        };
    }
    fn runCollection(state: *State, stages: *Stages) Error!void {
        const body = &stages.body;
        const alloc = stages.scope.allocator();
        const modules = state.derivation.prepared.?.modules.len;
        const shortcuts = zx.memory.borrowReadColumn(bool, "deferred_shortcut", body.modules);
        var coll = empty(CollReq);
        var unused: u64 = 0;

        coll.request = .{
            .modules = modules,
            .shortcuts = zx.columns.pointer(@FieldType(CollectionInput, "shortcuts"), &shortcuts),
            .fixed = body.states.items(.input_fixed),
        };

        var shortcut = if (modules == 0) false else (try callColl(alloc, &coll, "row", 0)).shortcut;

        for (0..modules) |row| {
            body.open(row);

            if (shortcut) try body.walker.forwardShortcut() else try Flow.infer(&body.walker);

            const step = try callColl(alloc, &coll, "publish", .{
                .row = row,
                .shortcut = shortcut,
                .body = .{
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

        const edges = state.graph.pending.assignments.slice();

        const step = try callColl(alloc, &coll, "defaults_open", .{
            .unused = unused,
            .inputs = @ptrCast(body.states.items(.input)),
            .edges_left = @ptrCast(edges.items(.value)),
            .edges_right = @ptrCast(edges.items(.expected)),
            .graph = state.graph.graphState(GraphStateType, null),
        });

        if (step.default_inputs) |inputs| {
            const default_type: zx.ir.TypeId = @fromBackingInt(step.default_type.?);

            for (inputs) |input_id| try body.defaultType(@fromBackingInt(input_id), default_type);
        }
    }
    fn runSolver(state: *State, stages: *Stages) Error!void {
        const frame = &stages.inference;
        const SolveReq = zx.facade.DerefOne(@FieldType(RuleInput, "Solve"));
        const Cursor = zx.facade.DerefOptional(@FieldType(SolveReq, "cursor"));
        const Reply = zx.facade.DerefOptional(@FieldType(SolveReq, "reply"));
        const ObjReply = zx.facade.DerefOptional(@FieldType(Reply, "objects"));
        var cursor_buf: Cursor = undefined;
        var has_cursor = false;
        var reply = empty(Reply);
        var solve_req: SolveReq = .{ .request = frame.input, .cursor = null, .reply = null };

        while (true) {
            solve_req.request = frame.input;
            solve_req.cursor = if (has_cursor) cursor_buf else null;
            solve_req.reply = reply;

            const req: RuleInput = .{ .Solve = zx.facade.ref(@FieldType(RuleInput, "Solve"), &solve_req) };

            const out = switch (try callBorrowed(frame.steps.arena.allocator(), &req)) {
                .Solve => |value| value,
                else => unreachable,
            };

            cursor_buf = out.cursor;
            has_cursor = true;
            reply = empty(Reply);

            if (out.watch_update) |upd| try frame.applyWatch(upd);
            if (out.mark_index) |mark| state.graph.pending.indexes.items(.resolved)[@intCast(mark)] = true;

            const before_extent = if (out.extent_node) |id| nodeExtent(&state.graph, @fromBackingInt(id)) else null;

            if (out.expectations) |batch| {
                try state.graph.expectFields(batch.sources, batch.targets, resolveSpan(&state.graph, batch.site));
            }

            var refresh_views = true;

            switch (out.action) {
                .Step => unreachable,
                .Done => {
                    if (out.publication) |plan| {
                        var writer: frontend.type_publication_view = undefined;

                        writer.init(.{ .allocator = state.graph.types.allocator, .payload = state.graph.types.allocator, .types = &state.graph.types.items, .origins = null, .text_mode = .Own });

                        try writer.commit(plan);
                    }

                    if (out.base_index) |base_index| {
                        const index_allocator = state.graph.types.index_allocator orelse state.graph.types.allocator;
                        const refreshed: ?@TypeOf(base_index) = base_index;

                        try state.graph.types.construction_index.apply(index_allocator, refreshed, &[_]struct { hash: u64, slot: u64 }{});
                    }

                    if (out.resolved_nodes) |resolved_nodes| {
                        const rows = state.graph.nodes.slice();
                        const kinds = rows.items(.kind);
                        const args = rows.items(.argument);

                        for (resolved_nodes) |item| {
                            kinds[item.node] = .Known;
                            args[item.node] = item.type_id;
                        }
                    }

                    return;
                },
                .WatchUpdate => refresh_views = false,
                .Unify => try applyUnify(&state.graph, out.unify.?),
                .Expect => try applyExpect(&state.graph, out.expect),
                .Field => {
                    if (try applyField(&state.graph, out.field.?)) |id| {
                        var objects_reply = empty(ObjReply);

                        objects_reply.id = id;
                        reply.objects = objects_reply;
                    }
                },
                .Register => {
                    const reg = out.register.?;
                    const origin = resolveSpan(&state.graph, reg.site);

                    switch (reg.mode) {
                        .Payload => {
                            const res = try state.graph.registerKnown(reg.types, reg.budget, origin);
                            reply.registered = .{ .id = res.value, .remaining = res.remaining orelse 0 };
                        },
                        .Source => {
                            var objects_reply = empty(ObjReply);

                            objects_reply.id = @backingInt(try state.graph.known(@fromBackingInt(reg.types[0]), origin));
                            reply.objects = objects_reply;
                        },
                        .Members => _ = try state.graph.registerKnown(reg.types, null, origin),
                    }
                },
                .Reject => return applyReject(&state.graph, out.reject.?),
            }

            if (before_extent) |shape| {
                const after = nodeExtent(&state.graph, @fromBackingInt(out.extent_node.?));

                if (after.kind != shape.kind or after.count != shape.count) state.graph.revision += 1;
            }

            if (refresh_views) frame.refresh(&state.graph);

            if (cursor_buf.construction == null and cursor_buf.selection == null and cursor_buf.readiness_cache == null and
                cursor_buf.classes_state == null and cursor_buf.classes == null and cursor_buf.merge == null and
                cursor_buf.materialization == null and cursor_buf.watch_ready.len == 0)
            {
                frame.steps.limit = StepScratch.initial_limit;

                frame.steps.arena.reset(frame.steps.limit);
            } else try frame.steps.preserve(&cursor_buf);
        }
    }
    fn applyUnify(graph: *Graph, unify: anytype) zx.Error!void {
        for (unify.items) |item| {
            const origin = resolveSpan(graph, item.site);

            const left: Graph.Id = switch (item.left_wrap) {
                .None => @fromBackingInt(item.left),
                .Known => try graph.known(@fromBackingInt(item.left), origin),
                .ListPayload => try graph.payload(@fromBackingInt(item.left), .list, origin),
                .OpenLength => try Graph.FieldAccess.open(graph, @fromBackingInt(item.left), Graph.FieldAccess.length_name, origin),
            };

            if (!item.unify) continue;

            const right: Graph.Id = switch (item.right_wrap) {
                .None => @fromBackingInt(item.right),
                .Known => try graph.known(@fromBackingInt(item.right), origin),
                .Optional => try graph.add(.{ .optional = @fromBackingInt(item.right) }, origin),
                .OptionalLayers => layers: {
                    const count = std.math.cast(usize, item.layers) orelse return error.OutOfMemory;

                    break :layers try graph.addContainers(@fromBackingInt(item.right), .optional, count, origin);
                },
            };

            try graph.unify(left, right, origin);
        }
    }
    fn applyExpect(graph: *Graph, maybe_expect: anytype) zx.Error!void {
        const exp = maybe_expect orelse return;
        const sequence = graph.pending.sequences.get(@intCast(exp.sequence_row));

        if (exp.repeated) {
            const element_origin = sequence.spans[0];

            const repeated: Graph.Id = if (exp.declared)
                try graph.known(@fromBackingInt(exp.argument), element_origin)
            else
                @fromBackingInt(exp.argument);

            return graph.expectMany(sequence.elements, sequence.spans, .{ .repeated = repeated });
        }

        if (exp.declared) return graph.expectMany(sequence.elements, sequence.spans, .{ .declared = exp.members });

        return graph.expectMany(sequence.elements, sequence.spans, .{ .inferred = exp.members });
    }
    fn applyField(graph: *Graph, field: anytype) zx.Error!?u32 {
        const origin = resolveSpan(graph, field.site);

        if (field.access) |access| {
            const result: Graph.Id = @fromBackingInt(field.object_result);
            var frame: Graph.FieldAccess.Frame = .{ .graph = graph, .target = result, .root_id = graph.root(result), .span = origin };

            return @backingInt(try Graph.FieldAccess.applyOutcome(&frame, access));
        }

        const value = try graph.field(@fromBackingInt(field.source_value), field.name, origin);

        try graph.expect(value, @fromBackingInt(field.target), origin);

        return null;
    }
    fn applyReject(graph: *Graph, reject: anytype) zx.Error {
        if (reject.type_construction) return frontend.reportTypeConstruction(&graph.types, .{ .start = 0, .end = 0 }, reject.code, reject.message);

        const origin = resolveSpan(graph, reject.site);
        const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), reject.code) orelse .type_mismatch;

        return graph.reporter.fail(code, origin, reject.message);
    }
    fn resolveSpan(graph: *const Graph, site: anytype) zx.Span {
        const row: usize = @intCast(site.row);

        return switch (site.source) {
            .Node => graph.nodes.items(.span)[row],
            .Assignment => graph.pending.assignments.items(.span)[row],
            .Length => graph.pending.lengths.items(.span)[row],
            .Index => graph.pending.indexes.items(.span)[row],
            .IndexPosition => graph.pending.indexes.items(.index_span)[row],
            .Sequence => graph.pending.sequences.items(.span)[row],
            .SequenceElement => graph.pending.sequences.items(.spans)[row][0],
            .Selection => graph.pending.selections.items(.span)[row],
            .Construction => graph.pending.constructions.items(.span)[row],
            .ConstructionPart => graph.pending.construction_parts.items(.span)[row],
            .NonNull => graph.pending.nonnull.items(.span)[row],
            .BindingCollision => graph.pending.binding_collisions.items(.span)[row],
            .BindingLookup => graph.pending.binding_lookups.items(.span)[row],
            .ValueUse => graph.pending.value_uses.items(.span)[row],
        };
    }

    fn nodeExtent(graph: *const Graph, id: Graph.Id) struct { kind: @import("../inference/nodes.zig").Kind, count: usize } {
        const index = @backingInt(graph.root(id));
        const rows = graph.nodes.slice();
        const kind = rows.items(.kind)[index];

        const count = switch (kind) {
            .Object => rows.items(.members)[index].len,
            .Known => blk: {
                const arg = rows.items(.argument)[index];

                break :blk if (graph.types.items.kinds.items[arg] == @intFromEnum(zx.ir.TypeTable.Rows.Kind.object)) graph.types.items.second.items[arg] else 0;
            },
            else => 0,
        };

        return .{ .kind = kind, .count = count };
    }
    fn runSignatures(state: *State, stages: *Stages) Error!void {
        const frame = &stages.inference;
        const table = Signatures.borrow(state.ports, state.requests);
        var base_index = state.graph.types.construction_index.view(InferenceState.BaseIndexType);

        const sig_input: SignaturesInput = .{
            .graph = state.graph.graphState(GraphStateType, &base_index),
            .columns = zx.columns.view(zx.facade.DerefOne(@FieldType(SignaturesInput, "columns")), .{
                .ports = .{
                    .inputs = table.inputs,
                    .outputs = table.outputs,
                    .binding_ends = table.binding_ends,
                    .task_ends = table.task_ends,
                    .binding_values = table.binding_types,
                    .task_offsets = table.task_types,
                },
            }),
        };

        const req: RuleInput = .{ .Signatures = zx.facade.ref(@FieldType(RuleInput, "Signatures"), &sig_input) };

        const out = switch (try callBorrowed(frame.steps.arena.allocator(), &req)) {
            .Signatures => |value| value,
            else => unreachable,
        };

        if (out.reject) |reject| {
            return if (reject.type_error)
                frontend.reportTypeConstruction(&state.graph.types, .{ .start = 0, .end = 0 }, reject.code, reject.message)
            else
                state.reporter.fail(std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), reject.code) orelse unreachable, state.graph.nodes.items(.span)[reject.node], reject.message);
        }

        if (out.publication) |plan| {
            var writer: frontend.type_publication_view = undefined;

            writer.init(.{ .allocator = state.graph.types.allocator, .payload = state.graph.types.allocator, .types = &state.graph.types.items, .origins = null, .text_mode = .Own });

            try writer.commit(plan);
        }

        publishFlowSignatures(state, table, out.table.?);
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
            .inference = .{ .steps = .{ .arena = .init(backing) }, .workspace = .init(backing) },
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
        collection_scratch: std.heap.ArenaAllocator,
        inference: InferenceState,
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
            .origins = stages.port_origins,
        };
    }

    fn publishFlowSignatures(state: *State, table: Signatures.Table, signatures: anytype) void {
        const stages = state.stages;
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
        pub const BaseIndexType = zx.facade.DerefOptional(@FieldType(GraphStateType, "base_index"));

        graph: *Graph = undefined,
        input: Solve = undefined,
        base_index: BaseIndexType = undefined,
        watch_items: std.ArrayList(WatchItem) = .empty,
        watch_head: std.ArrayList(u32) = .empty,
        watch_link: std.ArrayList(u32) = .empty,
        steps: StepScratch,
        workspace: std.heap.ArenaAllocator,
        scope: *zx.memory.ArenaScope = undefined,
        view_sizes: ?[4]usize = null,
        pub fn bind(self: *InferenceState, graph: *Graph, scope: *zx.memory.ArenaScope) Error!void {
            self.graph = graph;
            self.scope = scope;
            scope.active = self.workspace.allocator();

            graph.watchObjects();

            self.view_sizes = null;

            self.refresh(graph);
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

            self.input.watch = .{ .items = self.watch_items.items, .head = self.watch_head.items, .link = self.watch_link.items, .events = self.graph.watch_events.items };
        }

        pub fn refresh(self: *InferenceState, graph: *Graph) void {
            self.input.watch = .{ .items = self.watch_items.items, .head = self.watch_head.items, .link = self.watch_link.items, .events = graph.watch_events.items };
            self.input.revision = graph.revision;
            self.input.void_revision = graph.void_revision;
            self.input.object_revision = graph.object_revision;
            self.input.object_topology = graph.object_topology;
            self.input.has_objects = graph.pending.constructions.len != 0 or graph.pending.selections.len != 0;

            const sizes = [4]usize{ graph.nodes.len, graph.pending.assignments.len, graph.pending.lengths.len, graph.types.items.count() };

            if (self.view_sizes) |previous| if (std.mem.eql(usize, &sizes, &previous)) return;

            self.view_sizes = sizes;

            const pending = &graph.pending;
            const collisions = pending.binding_collisions.slice();
            const lookups = pending.binding_lookups.slice();
            const uses = pending.value_uses.slice();
            const nonnull = pending.nonnull.slice();
            const lengths = pending.lengths.slice();
            const indexes = pending.indexes.slice();
            const sequences = pending.sequences.slice();
            const assignments = pending.assignments.slice();
            const constructions = pending.constructions.slice();
            const parts = pending.construction_parts.slice();
            const selections = pending.selections.slice();

            self.base_index = graph.types.construction_index.view(BaseIndexType);
            self.input.graph = graph.graphState(GraphStateType, &self.base_index);

            self.input.pending = .{
                .bindings = .{
                    .collisions_left = @ptrCast(collisions.items(.left)),
                    .collisions_right = @ptrCast(collisions.items(.right)),
                    .collision_messages = collisions.items(.message),
                    .lookup_candidates = @ptrCast(lookups.items(.candidates)),
                    .lookup_values = @ptrCast(lookups.items(.value)),
                    .uses = @ptrCast(uses.items(.value)),
                },
                .non_null = .{
                    .sources = @ptrCast(nonnull.items(.source)),
                    .values = @ptrCast(nonnull.items(.value)),
                },
                .lengths = .{
                    .targets = @ptrCast(lengths.items(.target)),
                    .values = @ptrCast(lengths.items(.value)),
                },
                .indexes = .{
                    .targets = @ptrCast(indexes.items(.target)),
                    .values = @ptrCast(indexes.items(.value)),
                    .resolved = indexes.items(.resolved),
                    .positions = indexes.items(.position),
                },
                .sequences = .{
                    .values = @ptrCast(sequences.items(.value)),
                    .elements = @ptrCast(sequences.items(.elements)),
                },
                .assignments = .{
                    .left = @ptrCast(assignments.items(.value)),
                    .right = @ptrCast(assignments.items(.expected)),
                },
                .objects = .{
                    .construction_results = @ptrCast(constructions.items(.result)),
                    .part_first = constructions.items(.first),
                    .part_count = constructions.items(.count),
                    .part_names = parts.items(.name),
                    .part_values = @ptrCast(parts.items(.value)),
                    .selection_results = @ptrCast(selections.items(.result)),
                    .selection_sources = @ptrCast(selections.items(.source)),
                    .selection_keys = selections.items(.keys),
                    .selection_omit = selections.items(.omit),
                },
            };
        }

        pub fn release(self: *InferenceState) void {
            self.watch_items = .empty;
            self.watch_head = .empty;
            self.watch_link = .empty;

            self.steps.arena.reset(0);

            self.steps.limit = StepScratch.initial_limit;
            _ = self.workspace.reset(.free_all);
        }

        pub fn deinit(self: *InferenceState, _: *zx.memory.ArenaScope) void {
            self.steps.arena.deinit();
            self.workspace.deinit();
        }
    };
};
