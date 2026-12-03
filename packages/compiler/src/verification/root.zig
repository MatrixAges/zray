const std = @import("std");
const facade_scratch = @import("../backends/facade/scratch.zig");
const zx = @import("zx");
const frontend = @import("frontend");

pub fn hasContracts(program: *const zx.ir.Program) bool {
    return requiresProof(program, false, false);
}

pub fn requiresProof(program: *const zx.ir.Program, skip: bool, force: bool) bool {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "VerificationRequirements", "verification_requirements");
    const Input = std.meta.Child(rule.Input);

    const input: Input = .{
        .skip = skip,
        .force = force,
        .root_count = program.contracts.count(),
        .functions = zx.columns.slice(@FieldType(Input, "functions"), program.functions.contracts),
    };

    var scratch = zx.Arena.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

    defer scratch.deinit();

    return zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;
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

const solver_session = @import("solver/session.zig");

pub fn check(io: std.Io, backing_allocator: std.mem.Allocator, program: zx.ir.Program, sources: []const frontend.project.Source, entry: []const u8, options: Options, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    var generated = try generate(backing_allocator, program);

    defer generated.deinit();

    const proof = @import("generated_publish_verification_proof");
    const Request = std.meta.Child(proof.Input);
    const Evidence = std.meta.Child(@typeInfo(@FieldType(Request, "evidence")).optional.child);
    const Solved = std.meta.Child(@typeInfo(@FieldType(Request, "solved")).optional.child);

    const solved_val: ?Solved = if (generated.value == .query) blk: {
        const q = generated.value.query;
        const out = try solver_session.solve(io, allocator, options.solver, q.feasibility, q.correctness);

        const v: @FieldType(Solved, "verdict") = switch (out.verdict) {
            .proved => .Proved, .counterexample => .Counterexample, .infeasible => .Infeasible, .unknown => .Unknown,
            .version_failed => .VersionFailed, .solver_failed => .SolverFailed, .invalid_response => .InvalidResponse,
        };

        break :blk .{ .verdict = v, .version = out.version, .pre_status = out.pre_status, .status = out.status, .model = out.model };
    } else null;

    const input: Request = .{
        .diagnostic = if (generated.value == .diagnostic) generated.value.diagnostic.message else null,
        .output = options.output,
        .solver = options.solver,
        .query = if (generated.value == .query) zx.columns.pointer(@typeInfo(@FieldType(Request, "query")).optional.child, @as(*const Conditions.Query, &generated.value.query)) else null,
        .evidence = if (generated.value == .query and options.output != null) &try encodeEvidence(Evidence, allocator, sources, entry, &program) else null,
        .solved = if (solved_val) |*s| s else null,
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
    returns: []const ContractExecution.Returned = &.{},
    call_depth: usize = 0,
    graph: ?*Graph = null,
    pub const Query = std.meta.Child(workflow.emit.Output);

    pub fn generate(self: *Self, result_allocator: std.mem.Allocator, _: std.mem.Allocator) zx.Error!Query {
        if (self.program.contracts.count() == 0 and self.program.body.block().len == 1) {
            const b = self.program.body.block();

            if (b.control.statement_kinds[b.first] == .Result) if (b.control.results[b.control.statement_payloads[b.first]]) |eid| {
                if (self.program.expressions.kinds[eid] == .Call and self.program.expressions.kinds[self.program.expressions.extra[self.program.expressions.lhs[eid] + 1]] == .Reference) {
                    const target = self.program.expressions.extra[self.program.expressions.lhs[eid]];

                    if (self.program.functions.contracts[target].count() != 0) @import("../library/root.zig").applyEntry(&self.program, @fromBackingInt(target), false);
                }
            };
        }

        const parameters = try workflow.prepare(self, result_allocator, true);
        const verified = try workflow.execute(self, workflow.verify);

        const decls = if (self.graph.?.extra_decls.items.len == 0) parameters.declarations else blk: {
            const out = try result_allocator.alloc([]const u8, parameters.declarations.len + self.graph.?.extra_decls.items.len);

            @memcpy(out[0..parameters.declarations.len], parameters.declarations);
            @memcpy(out[parameters.declarations.len..], self.graph.?.extra_decls.items);

            break :blk out;
        };

        var query = (workflow.emit.executeIn(result_allocator, &.{
            .proof = verified.proof.?,
            .inputs = parameters.inputs,
            .declarations = decls,
        }) catch |err| return ContractExecution.failure(err)).*;

        if (self.graph.?.extra_assumptions.items.len != 0) {
            if (std.mem.lastIndexOf(u8, query.correctness, "\n(assert ")) |cut| {
                const extra = try std.mem.concat(result_allocator, u8, self.graph.?.extra_assumptions.items);
                query.correctness = try std.mem.concat(result_allocator, u8, &.{ query.correctness[0..cut], extra, query.correctness[cut..] });
            }
        }

        return query;
    }

    pub const hardware_graph = zx.facade.Operation(@import("generated_execution_compiler_facade"), "BuildHardwareGraph", "build_hardware_graph");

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
        const verify = zx.facade.Operation(@import("generated_execution_compiler_facade"), "VerifySymbolicProgram", "verify_symbolic_program");
        const called = zx.facade.Operation(@import("generated_execution_compiler_facade"), "CallSymbolicProgram", "call_symbolic_program");
        const emit = zx.facade.Operation(@import("generated_execution_compiler_facade"), "EmitSymbolicQuery", "emit_symbolic_query");
        const parameters = zx.facade.Operation(@import("generated_execution_compiler_facade"), "PrepareSymbolicParameters", "prepare_symbolic_parameters");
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
            const Entry = std.meta.Child(@FieldType(Input, "entry"));
            const types = zx.columns.borrow(std.meta.Child(@FieldType(Entry, "types")), &program.types);
            const merge_types = zx.columns.borrow(std.meta.Child(@FieldType(Entry, "merge_types")), &program.types);
            const layout = Value.layout(std.meta.Child(@FieldType(Entry, "layout")));
            const block = program.body.block();
            const Control = std.meta.Child(@FieldType(ContractExecution.Scope, "control"));
            const control = zx.columns.borrow(Control, block.control);
            const argument = (expression.Evaluation{ .value = conditions.input }).descriptor(std.meta.Child(@FieldType(Entry, "argument")));
            const scope = ContractExecution.scope(conditions, &control, &layout, &argument);
            const path: ContractExecution.Path = .{ .path = "true", .violations = &.{} };
            const checkpoint = conditions.scratch.checkpoint();

            defer conditions.scratch.rewindRetainingCapacity(checkpoint);

            var bindings: ContractExecution.Bindings = &.{};

            if (block.len != 0) {
                const slots = try conditions.scratch.allocator().alloc(expression.Binding, program.symbols.count());

                @memset(slots, null);

                slots[0] = zx.columns.pointer(expression.BoundValue, &argument);
                bindings = zx.columns.slice(@TypeOf(bindings), @as(expression.Environment, slots));
            }

            try conditions.ensureGraph();

            var frame = ContractExecution.Frame.init(conditions, &scope);

            const outcome = try ContractExecution.runBlock(rule, conditions, &frame, &bindings, .{
                .entry = &.{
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
                },
                .bindings = bindings,
                .returns = conditions.returns,
                .table = conditions.graph.?.definitions,
                .state = null,
                .reply = null,
            });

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
    const walk = zx.facade.Operation(@import("generated_execution_compiler_facade"), "WalkSymbolicBlock", "walk_symbolic_block");
    const BlockRequest = std.meta.Child(walk.Input);
    const BlockInput = std.meta.Child(@FieldType(BlockRequest, "block"));
    const BlockReply = std.meta.Child(@typeInfo(@FieldType(BlockRequest, "reply")).optional.child);
    const Scope = std.meta.Child(@FieldType(BlockInput, "scope"));
    const Bindings = @FieldType(BlockRequest, "bindings");
    const Returned = std.meta.Elem(@FieldType(BlockRequest, "returns"));
    const EvalValue = std.meta.Child(@typeInfo(@FieldType(BlockReply, "value")).optional.child);
    const ClauseReply = std.meta.Child(@typeInfo(@FieldType(BlockReply, "clause")).optional.child);
    const ChildReply = std.meta.Child(@typeInfo(@FieldType(BlockReply, "child")).optional.child);
    pub const Path = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(walk.Output), "path")).optional.child);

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

    fn scope(conditions: *const Conditions, control: @FieldType(Scope, "control"), layout: @FieldType(Scope, "layout"), argument: @FieldType(Scope, "argument")) Scope {
        return .{
            .control = control,
            .contract_kinds = zx.columns.slice(@FieldType(Scope, "contract_kinds"), conditions.program.contracts.kinds),
            .layout = layout,
            .expression_lhs = conditions.program.expressions.lhs,
            .expression_extra = conditions.program.expressions.extra,
            .file = conditions.program.file_name,
            .argument = argument,
        };
    }
    fn within(conditions: *Conditions, block_scope: *const Scope, bindings: *Bindings, first: usize, count: usize, path: *const Path) zx.Error!Path {
        const checkpoint = conditions.scratch.checkpoint();

        defer conditions.scratch.rewindRetainingCapacity(checkpoint);

        var frame = Frame.init(conditions, block_scope);

        const request: BlockRequest = .{
            .block = &.{
                .scope = block_scope,
                .path = path.path,
                .violations = path.violations,
                .first = first,
                .count = count,
            },
            .bindings = bindings.*,
            .returns = conditions.returns,
            .table = conditions.graph.?.definitions,
            .state = null,
            .reply = null,
        };

        if (try runBlock(walk, conditions, &frame, bindings, request)) |continuation| return continuation;

        return conditions.reporter.fail(.unsupported, .{ .start = 0, .end = 0 }, "verification does not yet model this statement");
    }

    fn runBlock(comptime rule: type, conditions: *Conditions, frame: ?*Frame, bindings: ?*Bindings, input: std.meta.Child(rule.Input)) zx.Error!(if (rule == walk) ?Path else rule.Output) {
        var request = input;

        while (true) {
            const outcome = rule.executeIn(conditions.allocator, &request) catch |err| return failure(err);
            conditions.graph.?.definitions = outcome.table;
            conditions.returns = outcome.returns;

            if (bindings) |slots| slots.* = outcome.bindings;

            if (outcome.failure) |issue| {
                const message = issue.message orelse return error.InvalidSource;

                return conditions.reporter.fail(.unsupported, .{ .start = 0, .end = 0 }, message);
            }

            const reply = try conditions.allocator.create(BlockReply);

            if (outcome.evaluate) |eval_req| {
                const evaluator = &frame.?.evaluator;

                evaluator.environment = zx.columns.slice(terms.Environment, eval_req.environment);

                const value = try evaluator.evaluate(@fromBackingInt(eval_req.row));
                const eval_value = try conditions.allocator.create(EvalValue);
                eval_value.* = value.descriptor(EvalValue);
                reply.* = .{ .value = eval_value, .clause = null, .child = null };
            } else if (outcome.clause) |clause_req| {
                const clause = conditions.program.contracts.at(clause_req.row);
                const evaluated = try conditions.evaluateContract(clause, zx.columns.slice(terms.Environment, clause_req.environment));
                const clause_reply = try conditions.allocator.create(ClauseReply);
                clause_reply.* = .{ .safe = evaluated.safe, .term = evaluated.value.scalar.? };
                reply.* = .{ .value = null, .clause = clause_reply, .child = null };
            } else if (outcome.child) |child_req| {
                var child_bindings = outcome.bindings;

                const continued = try within(conditions, frame.?.scope, &child_bindings, child_req.first, child_req.count, &.{
                    .path = child_req.path,
                    .violations = child_req.violations,
                });

                const child_reply = try conditions.allocator.create(ChildReply);
                child_reply.* = .{ .path = continued.path, .violations = continued.violations, .bindings = child_bindings };
                reply.* = .{ .value = null, .clause = null, .child = child_reply };
            } else {
                return if (comptime rule == walk) (if (outcome.path) |flow| flow.* else null) else outcome;
            }

            request.table = conditions.graph.?.definitions;
            request.returns = conditions.returns;
            request.bindings = outcome.bindings;
            request.state = outcome.state;
            request.reply = reply;
        }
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
    const rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "WalkSymbolicExpression", "walk_symbolic_expression");
    const Input = std.meta.Child(rule.Input);
    pub const Columns = std.meta.Child(@FieldType(Input, "columns"));
    pub const Types = std.meta.Child(@FieldType(Input, "types"));
    pub const Environment = @FieldType(Input, "environment");
    pub const Binding = std.meta.Elem(Environment);
    pub const BoundValue = @typeInfo(Expression.Binding).optional.child;
    const CallCache = @FieldType(Input, "calls");
    const Memo = @FieldType(Input, "memo");
    const ReplyValue = std.meta.Child(@typeInfo(@FieldType(Input, "reply")).optional.child);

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
            .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), table.contracts),
            .native_modules = table.native_modules,
        };

        var input: Input = .{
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
            .memo = evaluator.memo,
            .calls = evaluator.graph.calls,
            .definitions = evaluator.graph.definitions,
            .state = null,
            .reply = null,
        };

        while (true) {
            const outcome = rule.executeIn(evaluator.allocator, &input) catch |err| return ContractExecution.failure(err);

            evaluator.memo = outcome.memo;
            evaluator.graph.calls = outcome.calls;
            evaluator.graph.definitions = outcome.definitions;

            if (outcome.issue) |issue| {
                const message = issue.message orelse return error.InvalidSource;

                return evaluator.reporter.fail(if (issue.contract) .contract else .unsupported, span, message);
            }

            if (outcome.value) |value| return Evaluation.fromView(value);

            const reply = try evaluator.allocator.create(ReplyValue);

            if (outcome.evaluate) |row| {
                const value = try evaluator.evaluate(@fromBackingInt(row));

                reply.* = value.descriptor(ReplyValue);
            } else if (outcome.execute_call) |call_req| {
                const value = try executeCallee(evaluator, call_req.target, Evaluation.fromView(call_req.argument).value);

                reply.* = value.descriptor(ReplyValue);
            } else if (outcome.merged) |merged| {
                const selected = try evaluator.graph.materialize(merged, span);
                reply.* = selected.descriptor(ReplyValue);
            } else if (outcome.materialize) |mat| {
                const fields = try evaluator.allocator.alloc(Value, mat.fields.len);

                for (mat.fields) |field| fields[field.index] = Value.borrow(field.text, field.fields);

                reply.* = (Evaluation{ .value = .{ .fields = fields }, .safe = mat.safe }).descriptor(ReplyValue);
            } else unreachable;

            input.memo = evaluator.memo;
            input.calls = evaluator.graph.calls;
            input.definitions = evaluator.graph.definitions;
            input.state = outcome.state;
            input.reply = reply;
        }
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

    pub const empty_memo: Memo = &.{ .index = &.{ .count = 0, .keys = &.{}, .buckets = &.{} }, .values = &.{} };

    pub const Evaluator = struct {
        const Self = @This();
        allocator: std.mem.Allocator,
        scratch: *zx.Arena,
        program: ir.Program,
        environment: Environment,
        reporter: *zx.Reporter,
        graph: *Graph,
        memo: Memo = empty_memo,
        columns: ?Columns = null,
        types: ?Types = null,
        depth: usize = 0,
        call_depth: usize = 0,
        pub fn evaluate(self: *Self, id: ir.ExprId) zx.Error!Evaluation {
            if (try @import("execution/extended.zig").tryEvaluate(self, id)) |res| return res;

            const table = &self.program.expressions;
            const first = @as(usize, @backingInt(id)) * 2;
            const span: zx.Span = .{ .start = @intCast(table.spans[first]), .end = @intCast(table.spans[first + 1]) };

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

        if (program.contracts.count() != 0) return @import("execution/call/modular.zig").apply(&conditions, argument);

        return conditions.call();
    }
    pub const Graph = struct {
        const Self = @This();
        pub const Definitions = @FieldType(Input, "definitions");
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
        extra_decls: std.ArrayListUnmanaged([]const u8) = .empty,
        extra_assumptions: std.ArrayListUnmanaged([]const u8) = .empty,
        skolem_counter: u64 = 0,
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
