const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");

pub fn hasContracts(program: *const zx.ir.Program) bool {
    return requiresProof(program, false, false);
}

pub fn requiresProof(program: *const zx.ir.Program, skip: bool, force: bool) bool {
    if (comptime !@import("parser_options").generated_parser) {
        if (skip) return false;
        if (force or program.contracts.count() != 0) return true;

        for (program.functions.contracts) |contracts| {
            if (contracts.count() != 0) return true;
        }

        return false;
    }

    const rule = @import("generated_verification_requirements");
    const Input = std.meta.Child(rule.Input);

    const input: Input = .{
        .skip = skip,
        .force = force,
        .root_count = program.contracts.count(),
        .functions = zx.columns.slice(@FieldType(Input, "functions"), program.functions.contracts),
    };

    var scratch = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;
}

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: union(enum) { query: Conditions.Query, diagnostic: zx.Diagnostic },
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn generate(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    if (try @import("frontend").validateIr(allocator, program)) |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } };

    var symbolic = std.heap.ArenaAllocator.init(allocator);

    defer symbolic.deinit();

    var scratch = zx.Arena.init(allocator);

    defer scratch.deinit();

    var reporter: zx.Reporter = .{};
    var conditions = Conditions{ .allocator = symbolic.allocator(), .scratch = &scratch, .program = program, .reporter = &reporter };

    const query = conditions.generate(arena.allocator(), allocator) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic orelse .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid symbolic value shape" } } };
    };

    return .{ .arena = arena, .value = .{ .query = query } };
}

pub const Options = struct {
    solver: ?[]const u8 = null,
    output: ?[]const u8 = null,
};

pub fn check(io: std.Io, backing_allocator: std.mem.Allocator, program: zx.ir.Program, sources: []const frontend.project.Source, entry: []const u8, options: Options, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    var generated = try generate(backing_allocator, program);

    defer generated.deinit();

    const proof = @import("generated_publish_verification_proof");
    const Request = std.meta.Child(proof.Input);
    const Evidence = std.meta.Child(@typeInfo(@FieldType(Request, "evidence")).optional.child);

    const input: Request = .{
        .diagnostic = if (generated.value == .diagnostic) generated.value.diagnostic.message else null,
        .output = options.output,
        .solver = options.solver,
        .query = if (generated.value == .query) zx.columns.pointer(@typeInfo(@FieldType(Request, "query")).optional.child, @as(*const Conditions.Query, &generated.value.query)) else null,
        .evidence = if (generated.value == .query) &try encodeEvidence(Evidence, allocator, sources, entry, &program) else null,
    };

    const report = try proof.executeIn(allocator, &input, io);

    try writer.writeVecAll(try allocator.dupe([]const u8, report.fragments));

    return switch (report.failure orelse return report.proved) {
        .Version => error.SolverVersionFailed,
        .Solver => error.SolverFailed,
        .Response => error.InvalidSolverResponse,
        .Incomplete => unreachable,
    };
}

fn encodeEvidence(comptime Evidence: type, allocator: std.mem.Allocator, sources: []const frontend.project.Source, entry: []const u8, program: *const zx.ir.Program) std.mem.Allocator.Error!Evidence {
    return .{
        .sources = try zx.columns.bridge(@FieldType(Evidence, "sources"), allocator, sources),
        .entry = entry,
        .version = program.version,
        .types = try zx.columns.bridge(@FieldType(Evidence, "types"), allocator, program.types),
        .program = try std.json.Stringify.valueAlloc(allocator, program, .{ .whitespace = .indent_2 }),
    };
}

pub const Conditions = struct {
    const ir = zx.ir;
    const expression = Expression;
    const Value = expression.Value;
    const Self = @This();
    const Graph = expression.Graph;
    allocator: std.mem.Allocator,
    scratch: *zx.Arena,
    program: ir.Program,
    reporter: *zx.Reporter,
    input: Value = undefined,
    returns: ContractExecution.ReturnLedger = &.{ .items = &.{} },
    call_depth: usize = 0,
    graph: ?*Graph = null,
    pub const Query = std.meta.Child(workflow.emit.Output);

    pub fn generate(self: *Self, result_allocator: std.mem.Allocator, _: std.mem.Allocator) zx.Error!Query {
        const parameters = try workflow.prepare(self, result_allocator, true);
        const verified = try workflow.execute(self, workflow.verify);

        return (workflow.emit.executeIn(result_allocator, &.{
            .proof = verified.proof.?,
            .inputs = parameters.inputs,
            .declarations = parameters.declarations,
        }) catch |err| return ContractExecution.failure(err)).*;
    }

    pub const hardware_graph = @import("generated_build_hardware_graph");

    pub fn constructGraph(self: *Self, allocator: std.mem.Allocator) zx.Error!hardware_graph.Output {
        const parameters = try workflow.prepare(self, allocator, false);
        const model = try workflow.execute(self, workflow.called);
        const Input = std.meta.Child(hardware_graph.Input);
        const types = zx.columns.borrow(std.meta.Child(@FieldType(Input, "types")), @as(*const zx.ir.TypeTable, &self.program.types));
        const layout = Value.layout(std.meta.Child(@FieldType(Input, "layout")));

        const outcome = hardware_graph.executeIn(allocator, &.{
            .types = &types,
            .layout = &layout,
            .inputs = parameters.inputs,
            .output = @backingInt(self.program.output_type),
            .model = model,
        }) catch |err| return ContractExecution.failure(err);

        if (outcome.diagnostic) |issue| return workflow.reject(self, issue);

        return outcome;
    }
    fn evaluateContract(self: *const Self, clause: ir.Contract, environment: expression.Environment) zx.Error!expression.Evaluation {
        const checkpoint = self.scratch.checkpoint();

        defer self.scratch.rewindRetainingCapacity(checkpoint);

        var view = self.program;
        view.symbols = clause.symbols;
        view.expressions = clause.expressions;

        var evaluator = expression.Evaluator{ .allocator = self.allocator, .scratch = self.scratch, .program = view, .environment = environment, .graph = self.graph.?, .reporter = self.reporter };

        return evaluator.evaluate(clause.predicate);
    }
    pub fn ensureGraph(self: *Self) std.mem.Allocator.Error!void {
        if (self.graph != null) return;

        const graph = try self.allocator.create(Graph);
        graph.* = .{ .allocator = self.allocator, .reporter = self.reporter };
        self.graph = graph;
    }

    pub fn call(self: *Self) zx.Error!expression.Evaluation {
        const outcome = try workflow.execute(self, workflow.called);

        return self.graph.?.materialize(outcome.merged.?, .{ .start = 0, .end = 0 });
    }
    const workflow = struct {
        const verify = @import("generated_verify_symbolic_program");
        const called = @import("generated_call_symbolic_program");
        const emit = @import("generated_emit_symbolic_query");
        const parameters = @import("generated_prepare_symbolic_parameters");
        const Parameters = @typeInfo(@FieldType(std.meta.Child(parameters.Output), "parameters")).optional.child;
        const Parameter = std.meta.Elem(@FieldType(std.meta.Child(Parameters), "rows"));

        fn prepare(conditions: *Conditions, allocator: std.mem.Allocator, proof: bool) zx.Error!Parameters {
            const program: *const zx.ir.Program = &conditions.program;
            const Input = std.meta.Child(parameters.Input);
            const types = zx.columns.borrow(std.meta.Child(@FieldType(Input, "types")), &program.types);

            const prepared = parameters.executeIn(allocator, &.{
                .types = &types,
                .input = @backingInt(program.input_type),
                .type_only = program.type_only,
                .stores = program.stores.count(),
                .proof = proof,
            }) catch |err| return ContractExecution.failure(err);

            if (prepared.diagnostic) |issue| return reject(conditions, issue);

            const plan = prepared.parameters.?;
            const values = try conditions.allocator.alloc(Value, @intCast(plan.size));

            for (plan.rows[1..]) |row| values[@intCast(row.position)] = parameterValue(row, values);

            conditions.input = parameterValue(plan.rows[0], values);

            return plan;
        }
        fn parameterValue(row: Parameter, values: []const Value) Value {
            if (row.symbol) |symbol| return .{ .scalar = symbol };

            const first: usize = @intCast(row.first);

            return .{ .fields = values[first..][0..@intCast(row.fields)] };
        }
        fn execute(conditions: *Conditions, comptime rule: type) zx.Error!rule.Output {
            const program: *const zx.ir.Program = &conditions.program;
            const Input = std.meta.Child(rule.Input);
            const types = zx.columns.borrow(std.meta.Child(@FieldType(Input, "types")), &program.types);
            const merge_types = zx.columns.borrow(std.meta.Child(@FieldType(Input, "merge_types")), &program.types);
            const layout = Value.layout(std.meta.Child(@FieldType(Input, "layout")));
            const block = program.body.block();
            const Control = std.meta.Child(@FieldType(ContractExecution.Scope, "control"));
            const control = zx.columns.borrow(Control, block.control);
            const scope = ContractExecution.scope(conditions, &control, &layout);
            const argument = (expression.Evaluation{ .value = conditions.input }).descriptor(std.meta.Child(@FieldType(Input, "argument")));
            const path: ContractExecution.Path = .{ .path = "true", .violations = &.{} };
            const checkpoint = conditions.scratch.checkpoint();

            defer conditions.scratch.rewindRetainingCapacity(checkpoint);

            var bindings: @FieldType(ContractExecution.Exchange, "bindings") = &.{};

            if (block.len != 0) {
                const slots = try conditions.scratch.allocator().alloc(expression.Binding, program.symbols.count());

                @memset(slots, null);

                slots[0] = zx.columns.pointer(expression.BoundValue, &argument);
                bindings = zx.columns.slice(@TypeOf(bindings), @as(expression.Environment, slots));
            }

            try conditions.ensureGraph();

            var frame = ContractExecution.Frame.init(conditions, &scope);

            const outcome = try ContractExecution.runBlock(rule, conditions, &frame, &bindings, .{
                .types = &types,
                .merge_types = &merge_types,
                .output = @backingInt(program.output_type),
                .layout = &layout,
                .file = program.file_name,
                .body = &.{
                    .scope = &scope,
                    .first = block.first,
                    .count = block.len,
                    .path = path.path,
                    .violations = path.violations,
                },
                .argument = &argument,
            }, &path);

            if (outcome.diagnostic) |issue| return reject(conditions, issue);

            return outcome;
        }
        fn reject(conditions: *Conditions, diagnostic: anytype) zx.Error {
            return conditions.reporter.fail(if (diagnostic.unsupported) .unsupported else .contract, .{ .start = 0, .end = 0 }, diagnostic.message);
        }
    };
};

pub const ContractExecution = struct {
    const terms = Expression;
    const walk = @import("generated_walk_symbolic_block");
    pub const Path = std.meta.Child(@typeInfo(walk.Output).optional.child);
    const BlockRequest = std.meta.Child(walk.Input);
    const BlockInput = std.meta.Child(@typeInfo(@FieldType(BlockRequest, "block")).optional.child);
    const Clauses = std.meta.Child(@typeInfo(@FieldType(BlockRequest, "contracts")).optional.child);
    const Scope = std.meta.Child(@FieldType(BlockInput, "scope"));
    const BlockStore = std.meta.Child(@FieldType(walk.zx_pending, "store_0"));
    const ReturnLedger = std.meta.Child(@FieldType(walk.zx_pending, "store_2"));
    const Exchange = std.meta.Child(BlockStore);
    const Reply = std.meta.Child(@FieldType(Exchange, "result"));

    const Frame = struct {
        scope: *const Scope,
        evaluator: terms.Evaluator,
        fn init(conditions: *Conditions, block_scope: *const Scope) Frame {
            return .{
                .scope = block_scope,
                .evaluator = .{
                    .allocator = conditions.allocator,
                    .scratch = conditions.scratch,
                    .program = conditions.program,
                    .environment = &.{},
                    .graph = conditions.graph.?,
                    .reporter = conditions.reporter,
                    .call_depth = conditions.call_depth,
                },
            };
        }
    };
    const BlockHost = struct {
        conditions: *Conditions,
        frame: ?*Frame,
        temporary: std.mem.Allocator,
        store_0: *BlockStore,
        store_1: *terms.Graph.Definitions,
        store_2: *ReturnLedger,
        pub fn commit(host: *BlockHost, pending: anytype) zx.Error!void {
            if (pending.store_1) |definitions| host.store_1.* = definitions;
            if (pending.store_2) |returns| host.store_2.* = returns;

            const operation = pending.store_0 orelse return;

            const request = operation.request orelse {
                host.store_0.* = operation;

                return;
            };

            const conditions = host.conditions;
            const allocator = host.temporary;
            var bindings = operation.bindings;
            const exchange = try allocator.create(Exchange);
            const reply = try allocator.create(Reply);

            reply.* = operation.result.*;

            switch (request.step) {
                .Evaluate => {
                    const evaluator = &host.frame.?.evaluator;

                    evaluator.environment = zx.columns.slice(terms.Environment, operation.bindings);

                    const value = try evaluator.evaluate(@fromBackingInt(request.row.?));

                    reply.value = try value.view(@TypeOf(reply.value), allocator);
                },
                .Clause => {
                    const clause = conditions.program.contracts.at(request.row.?);
                    const evaluated = try conditions.evaluateContract(clause, zx.columns.slice(terms.Environment, request.environment.?));
                    reply.safe = evaluated.safe;
                    reply.term = evaluated.value.scalar.?;
                },
                .Reject => {
                    const message = request.term orelse return error.InvalidSource;

                    return conditions.reporter.fail(.unsupported, .{ .start = 0, .end = 0 }, message);
                },
                .Child => {
                    const frame = host.frame.?;
                    const path = request.path.?;

                    const continued = try within(conditions, frame.scope, &bindings, request.first.?, request.count.?, &.{
                        .path = path.path,
                        .violations = path.violations,
                    });

                    const published = try allocator.create(std.meta.Child(@TypeOf(reply.path)));
                    published.* = zx.columns.view(std.meta.Child(@TypeOf(reply.path)), &continued);
                    reply.path = published;
                },
            }

            exchange.* = .{ .file = operation.file, .bindings = bindings, .request = null, .result = reply };
            host.store_0.* = exchange;
        }
    };

    fn scope(conditions: *const Conditions, control: @FieldType(Scope, "control"), layout: @FieldType(Scope, "layout")) Scope {
        return .{
            .control = control,
            .contract_kinds = zx.columns.slice(@FieldType(Scope, "contract_kinds"), conditions.program.contracts.kinds),
            .layout = layout,
            .expression_payloads = conditions.program.expressions.payloads,
            .call_arguments = conditions.program.expressions.call_arguments,
        };
    }
    fn within(conditions: *Conditions, block_scope: *const Scope, bindings: *@FieldType(Exchange, "bindings"), first: usize, count: usize, path: *const Path) zx.Error!Path {
        const checkpoint = conditions.scratch.checkpoint();

        defer conditions.scratch.rewindRetainingCapacity(checkpoint);

        var frame = Frame.init(conditions, block_scope);

        const request: BlockRequest = .{ .block = &.{
            .scope = block_scope,
            .path = path.path,
            .violations = path.violations,
            .first = first,
            .count = count,
        }, .contracts = null };

        if (try runBlock(walk, conditions, &frame, bindings, request, path)) |continuation| return continuation;

        return conditions.reporter.fail(.unsupported, .{ .start = 0, .end = 0 }, "verification does not yet model this statement");
    }
    pub fn apply(conditions: *Conditions, mode: @FieldType(Clauses, "mode"), path: *const Path, value: ?terms.Value) zx.Error!Path {
        const kinds = conditions.program.contracts.kinds;

        if (kinds.len == 0) return path.*;

        const Binding = std.meta.Child(@typeInfo(@FieldType(Clauses, "output")).optional.child);
        const input = (terms.Evaluation{ .value = conditions.input }).descriptor(Binding);
        const output = if (value) |symbolic| (terms.Evaluation{ .value = symbolic }).descriptor(Binding) else undefined;

        return (try runBlock(walk, conditions, null, null, .{ .block = null, .contracts = &.{
            .input = &input,
            .output = if (value != null) &output else null,
            .kinds = zx.columns.slice(@FieldType(Clauses, "kinds"), kinds),
            .path = path.path,
            .violations = path.violations,
            .mode = mode,
        } }, path)).?;
    }

    fn runBlock(comptime rule: type, conditions: *Conditions, frame: ?*Frame, bindings: ?*@FieldType(Exchange, "bindings"), input: std.meta.Child(rule.Input), path: *const Path) zx.Error!(if (rule == walk) ?Path else rule.Output) {
        var effects = zx.Arena.initSmall(conditions.scratch.child);
        var buffer: [2048]u8 = undefined;
        var temporary = std.heap.BufferFirstAllocator.init(&buffer, effects.allocator());

        defer effects.deinit();

        var store: BlockStore = &.{
            .file = conditions.program.file_name,
            .bindings = if (bindings) |slots| slots.* else &.{},
            .request = null,
            .result = &.{
                .value = &.{ .text = null, .fields = &.{}, .safe = "true" },
                .path = &.{ .path = path.path, .violations = path.violations },
                .term = "",
                .safe = "true",
            },
        };

        var host: BlockHost = .{
            .conditions = conditions,
            .frame = frame,
            .temporary = temporary.allocator(),
            .store_0 = &store,
            .store_1 = &conditions.graph.?.definitions,
            .store_2 = &conditions.returns,
        };

        const outcome = rule.executeIn(conditions.allocator, &input, &host) catch |err| return failure(err);

        if (bindings) |slots| slots.* = store.bindings;

        return if (comptime rule == walk) (if (outcome) |flow| flow.* else null) else outcome;
    }
    pub fn failure(err: anyerror) zx.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            error.InvalidSource, error.IndexOutOfBounds, error.InvalidUtf8 => error.InvalidSource,
            else => unreachable,
        };
    }
};

pub const Expression = struct {
    const ir = zx.ir;
    const rule = @import("generated_walk_symbolic_expression");
    const Input = std.meta.Child(rule.Input);
    pub const Columns = std.meta.Child(@FieldType(Input, "columns"));
    pub const Types = std.meta.Child(@FieldType(Input, "types"));
    pub const Environment = @FieldType(Input, "environment");
    pub const Binding = std.meta.Elem(Environment);
    pub const BoundValue = @typeInfo(Expression.Binding).optional.child;
    const CallCache = std.meta.Child(@FieldType(rule.zx_pending, "store_1"));
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_2"));
    const Exchange = std.meta.Child(Store);
    const ExchangeResult = std.meta.Child(@FieldType(Exchange, "result"));
    const Memo = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    const Host = struct {
        evaluator: *Evaluator,
        span: zx.Span,
        temporary: std.mem.Allocator,
        store_1: *CallCache,
        store_2: *Store,
        store_3: *Graph.Definitions,
        store_0: *Memo,
        pub fn commit(host: *Host, pending: rule.zx_pending) zx.Error!void {
            if (pending.store_1) |updated| host.store_1.* = updated;
            if (pending.store_3) |updated| host.store_3.* = updated;
            if (pending.store_0) |updated| host.store_0.* = updated;

            const operation = pending.store_2 orelse return;
            const request = operation.request.?;
            const evaluator = host.evaluator;
            const allocator = host.temporary;
            const exchange = try allocator.create(Exchange);
            const result = try allocator.create(ExchangeResult);

            result.* = operation.result.*;

            switch (request.step) {
                .Evaluate => {
                    const value = try evaluator.evaluate(@fromBackingInt(request.row.?));

                    result.value = try value.view(@TypeOf(result.value), allocator);
                },
                .Merged => {
                    const selected = try evaluator.graph.materialize(request.merged.?, host.span);
                    result.value = try selected.view(@TypeOf(result.value), allocator);
                },
                .ExecuteCall => {
                    const value = try executeCallee(evaluator, request.row.?, Evaluation.fromView(request.value.?).value);

                    result.value = try value.view(@TypeOf(result.value), evaluator.graph.allocator);
                },
                .Materialize => {
                    const rows = request.fields.?;
                    const fields = try evaluator.allocator.alloc(Value, rows.len);

                    for (rows) |field| fields[field.index] = Value.borrow(field.text, field.fields);

                    result.value = try (Evaluation{ .value = .{ .fields = fields }, .safe = request.text.? }).view(@TypeOf(result.value), allocator);
                },
            }

            exchange.* = .{ .request = null, .result = result };
            host.store_2.* = exchange;
        }
    };
    fn execute(evaluator: *Evaluator, id: ir.ExprId, span: zx.Span) zx.Error!Evaluation {
        const depth = evaluator.depth;
        evaluator.depth += 1;
        defer evaluator.depth = depth;

        if (evaluator.columns == null) {
            const expressions: *const ir.ExpressionTable = &evaluator.program.expressions;

            evaluator.columns = zx.columns.borrow(Columns, expressions);
        }

        if (evaluator.types == null) {
            const types: *const zx.ir.TypeTable = &evaluator.program.types;

            evaluator.types = zx.columns.borrow(Types, types);
        }

        const type_table: *const ir.TypeTable = &evaluator.program.types;
        const merge_types = zx.columns.borrow(std.meta.Child(@FieldType(Input, "merge_types")), type_table);
        const layout = Value.layout(std.meta.Child(@FieldType(Input, "layout")));
        const Functions = std.meta.Child(@FieldType(Input, "functions"));
        const table = evaluator.program.functions;

        const functions: Functions = .{
            .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), table.expressions),
            .stores = zx.columns.slice(@FieldType(Functions, "stores"), table.stores),
            .native_modules = table.native_modules,
        };

        const input: Input = .{
            .columns = &evaluator.columns.?,
            .types = &evaluator.types.?,
            .merge_types = &merge_types,
            .functions = &functions,
            .id = @backingInt(id),
            .file = evaluator.program.file_name,
            .depth = depth,
            .call_depth = evaluator.call_depth,
            .environment = evaluator.environment,
            .layout = &layout,
        };

        var effects = zx.Arena.initSmall(evaluator.scratch.child);
        var buffer: [2048]u8 = undefined;
        var temporary = std.heap.BufferFirstAllocator.init(&buffer, effects.allocator());

        defer effects.deinit();

        var store: Store = &.{
            .request = null,
            .result = &.{
                .value = &.{ .text = null, .fields = &.{}, .safe = "true" },
            },
        };

        var host: Host = .{
            .evaluator = evaluator,
            .span = span,
            .temporary = temporary.allocator(),
            .store_1 = &evaluator.graph.calls,
            .store_2 = &store,
            .store_3 = &evaluator.graph.definitions,
            .store_0 = &evaluator.memo,
        };

        const outcome = rule.executeIn(evaluator.allocator, &input, &host) catch |err| return ContractExecution.failure(err);

        if (outcome.issue) |issue| {
            const message = issue.message orelse return error.InvalidSource;

            return evaluator.reporter.fail(if (issue.contract) .contract else .unsupported, span, message);
        }

        return Evaluation.fromView(outcome.value);
    }
    pub const Value = struct {
        scalar: ?[]const u8 = null,
        fields: []const Value = &.{},
        pub fn borrow(scalar: ?[]const u8, fields: []const u8) Value {
            if (fields.len == 0) return .{ .scalar = scalar };

            const bytes: []align(@alignOf(Value)) const u8 = @alignCast(fields);

            return .{ .scalar = scalar, .fields = std.mem.bytesAsSlice(Value, bytes) };
        }

        pub fn layout(comptime Layout: type) Layout {
            return .{
                .width = @sizeOf(Value),
                .text = @offsetOf(Value, "scalar"),
                .children = @offsetOf(Value, "fields"),
            };
        }
    };
    pub const Evaluation = struct {
        value: Value,
        safe: []const u8 = "true",
        pub fn fromView(source: anytype) Evaluation {
            return .{ .value = Value.borrow(source.text, source.fields), .safe = source.safe };
        }
        pub fn view(self: Evaluation, comptime View: type, allocator: std.mem.Allocator) std.mem.Allocator.Error!View {
            const result = try allocator.create(std.meta.Child(View));
            result.* = self.descriptor(std.meta.Child(View));

            return result;
        }
        pub fn descriptor(self: Evaluation, comptime View: type) View {
            return .{ .safe = self.safe, .text = self.value.scalar, .fields = std.mem.sliceAsBytes(self.value.fields) };
        }
    };
    pub const Evaluator = struct {
        const Self = @This();
        allocator: std.mem.Allocator,
        scratch: *zx.Arena,
        program: ir.Program,
        environment: Environment,
        reporter: *zx.Reporter,
        graph: *Graph,
        memo: Memo = &.{ .index = &.{ .count = 0, .keys = &.{}, .buckets = &.{} }, .values = &.{} },
        columns: ?Columns = null,
        types: ?Types = null,
        depth: usize = 0,
        call_depth: usize = 0,
        pub fn evaluate(self: *Self, id: ir.ExprId) zx.Error!Evaluation {
            const table = &self.program.expressions;
            const row = @backingInt(id);
            const span: zx.Span = .{ .start = @intCast(table.span_start[row]), .end = @intCast(table.span_end[row]) };

            return execute(self, id, span);
        }
    };
    fn executeCallee(evaluator: *Evaluator, target: u32, argument: Value) zx.Error!Evaluation {
        var program = evaluator.program;

        @import("../library/root.zig").applyEntry(&program, @fromBackingInt(target), false);

        program.stores = .{};
        program.store_mode = evaluator.program.store_mode;
        program.output_ownership = evaluator.program.output_ownership;
        program.type_only = evaluator.program.type_only;

        var conditions = Conditions{
            .allocator = evaluator.allocator,
            .scratch = evaluator.scratch,
            .program = program,
            .reporter = evaluator.reporter,
            .input = argument,
            .graph = evaluator.graph,
            .call_depth = evaluator.call_depth + 1,
        };

        return conditions.call();
    }
    pub const Graph = struct {
        const registration = @import("generated_bind_symbolic_definition");
        const Self = @This();
        pub const Definitions = std.meta.Child(@FieldType(registration.zx_pending, "store_0"));
        allocator: std.mem.Allocator,
        reporter: *zx.Reporter,
        definitions: Definitions = &.{
            .count = 0,
            .names = &.{},
            .expressions = &.{},
            .widths = &.{},
            .files = &.{},
            .starts = &.{},
            .ends = &.{},
            .buckets = &.{},
        },
        calls: CallCache = &.{ .count = 0, .keys = &.{}, .results = &.{}, .buckets = &.{}, .steps = 0 },
        fn materialize(self: *Self, outcome: anytype, span: zx.Span) zx.Error!Evaluation {
            if (outcome.failure) |failure| {
                const message = failure.message orelse return error.InvalidSource;

                return self.reporter.fail(.unsupported, span, message);
            }

            const safe = outcome.name.?;
            const nodes = outcome.nodes.?;

            if (nodes.len == 1) return .{ .value = Value.borrow(nodes[0].text, nodes[0].borrowed orelse &.{}), .safe = safe };

            const values = try self.allocator.alloc(Value, nodes.len);

            for (nodes, values) |node, *value| {
                value.* = if (node.borrowed) |fields| Value.borrow(null, fields) else .{ .scalar = node.text, .fields = values[node.first..node.end] };
            }

            return .{ .value = values[0], .safe = safe };
        }
    };
};
