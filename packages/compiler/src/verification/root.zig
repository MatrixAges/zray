const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");

pub fn hasContracts(program: *const zx.ir.Program) bool {
    if (comptime !@import("parser_options").generated_parser) {
        if (program.contracts.count() != 0) return true;

        for (program.functions.contracts) |contracts| {
            if (contracts.count() != 0) return true;
        }

        return false;
    }

    const rule = @import("generated_verification_requirements");
    const Input = std.meta.Child(rule.Input);

    const input: Input = .{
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
        .program = try jsonMember(allocator, program),
    };
}

fn jsonMember(allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error![]const u8 {
    return std.json.Stringify.valueAlloc(allocator, [_]@TypeOf(value){value}, .{ .whitespace = .indent_2 });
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
    violations: []const []const u8 = &.{},
    input: Value = undefined,
    returns: std.ArrayList(Return) = .empty,
    call_depth: usize = 0,
    graph: ?*Graph = null,
    const Return = struct { path: []const u8, value: Value };

    pub const Query = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(workflow.verify.Output), "query")).optional.child);
    pub const Model = struct { inputs: workflow.Bindings, output: expression.Evaluation, definitions: Graph.Definitions };

    pub fn model(self: *Self, port_allocator: std.mem.Allocator) zx.Error!Model {
        return workflow.model(self, port_allocator);
    }

    pub fn generate(self: *Self, result_allocator: std.mem.Allocator, scratch: std.mem.Allocator) zx.Error!Query {
        return workflow.generate(self, result_allocator, scratch);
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
    pub fn boolean(self: *const Self, value: []const u8) zx.Error![]const u8 {
        return self.graph.?.bind(value, .{ .file_name = self.program.file_name, .span = .{ .start = 0, .end = 0 } });
    }
    pub fn ensureGraph(self: *Self) std.mem.Allocator.Error!void {
        if (self.graph != null) return;

        const graph = try self.allocator.create(Graph);
        graph.* = .{ .allocator = self.allocator, .reporter = self.reporter };
        self.graph = graph;
    }

    pub fn call(self: *Self) zx.Error!expression.Evaluation {
        return workflow.call(self);
    }
    const workflow = struct {
        const terms = expression;
        const verify = @import("generated_verify_symbolic_program");
        const hardware = @import("generated_model_symbolic_program");
        const called = @import("generated_call_symbolic_program");
        const Store = std.meta.Child(@FieldType(verify.zx_pending, "store_0"));
        const Operation = std.meta.Child(Store);
        const Parameters = @typeInfo(@FieldType(Operation, "parameters")).optional.child;
        const Parameter = std.meta.Elem(@FieldType(std.meta.Child(Parameters), "rows"));
        const Bindings = @FieldType(std.meta.Child(Parameters), "inputs");
        const unit: terms.Value = .{ .fields = &.{} };

        pub fn generate(conditions: *Conditions, result: std.mem.Allocator, _: std.mem.Allocator) zx.Error!Conditions.Query {
            var runner: Runner = .{ .conditions = conditions };

            return (try runner.admit(verify, result)).query.?.*;
        }
        pub fn model(conditions: *Conditions, result: std.mem.Allocator) zx.Error!Conditions.Model {
            var runner: Runner = .{ .conditions = conditions };
            const outcome = try runner.admit(hardware, result);

            return .{
                .inputs = zx.columns.slice(Bindings, outcome.inputs),
                .output = runner.result,
                .definitions = conditions.graph.?.definitions,
            };
        }
        pub fn call(conditions: *Conditions) zx.Error!terms.Evaluation {
            var runner: Runner = .{ .conditions = conditions };
            var buffer: [512]u8 = undefined;
            var allocator = std.heap.BufferFirstAllocator.init(&buffer, conditions.allocator);
            _ = try runner.admit(called, allocator.allocator());

            return runner.result;
        }
        const Runner = struct {
            conditions: *Conditions,
            continuation: []const u8 = undefined,
            result: terms.Evaluation = undefined,
            store_0: *Store = undefined,
            operation: Operation = undefined,
            definitions: std.meta.Child(@typeInfo(@FieldType(Operation, "definitions")).optional.child) = undefined,
            fn admit(self: *Runner, comptime rule: type, allocator: std.mem.Allocator) zx.Error!rule.Output {
                const conditions = self.conditions;
                const Entry = std.meta.Child(rule.Input);
                const Ports = std.meta.Child(@FieldType(Entry, "types"));
                const table: *const zx.ir.TypeTable = &conditions.program.types;
                const types = zx.columns.borrow(Ports, table);

                const request: Entry = .{
                    .types = &types,
                    .input = @backingInt(conditions.program.input_type),
                    .type_only = conditions.program.type_only,
                    .stores = conditions.program.stores.count(),
                    .output = @backingInt(conditions.program.output_type),
                };

                var store: Store = &.{ .step = .EnsureGraph, .parameters = null, .returned = 0, .definitions = null };
                self.store_0 = &store;
                const outcome = rule.executeIn(allocator, &request, self) catch |err| return ContractExecution.failure(err);

                if (outcome.diagnostic) |diagnostic| return reject(self.conditions, diagnostic);

                return outcome;
            }
            pub fn commit(self: *Runner, pending: anytype) zx.Error!void {
                const operation = pending.store_0 orelse return;
                const conditions = self.conditions;

                switch (operation.step) {
                    .EnsureGraph => try conditions.ensureGraph(),
                    .PublishParameter => try self.publishParameter(operation.parameters.?),
                    .EntryPreconditions, .CallPreconditions => {
                        const prepared = try ContractExecution.apply(conditions, if (operation.step == .CallPreconditions) .Called else .Entry, &.{
                            .path = "true",
                            .violations = conditions.violations,
                        }, null);

                        self.definitions.precondition = prepared.path;
                        self.definitions.precondition_count = conditions.graph.?.definitions.count;
                        conditions.violations = prepared.violations;
                    },
                    .RunBody => self.continuation = try ContractExecution.executeBody(conditions, conditions.program.body.block(), self.definitions.precondition),
                    .CheckUnit => {
                        const checked = try ContractExecution.apply(conditions, .Returned, &.{
                            .path = self.continuation,
                            .violations = conditions.violations,
                        }, unit);

                        conditions.violations = checked.violations;
                    },
                    .AppendUnit => try conditions.returns.append(conditions.allocator, .{ .path = self.continuation, .value = unit }),
                    .Merge => self.result = try ContractExecution.merge(conditions),
                }

                self.operation = .{ .step = operation.step, .parameters = null, .returned = conditions.returns.items.len, .definitions = null };

                if (operation.step == .RunBody or operation.step == .CheckUnit) {
                    self.definitions.table = conditions.graph.?.definitions;
                    self.definitions.violations = conditions.violations;
                    self.operation.definitions = &self.definitions;
                }

                self.store_0.* = &self.operation;
            }
            fn publishParameter(self: *Runner, plan: Parameters) std.mem.Allocator.Error!void {
                const values = try self.conditions.allocator.alloc(terms.Value, @intCast(plan.size));

                for (plan.rows[1..]) |row| values[@intCast(row.position)] = parameterValue(row, values);

                self.conditions.input = parameterValue(plan.rows[0], values);
            }
        };
        fn parameterValue(row: Parameter, values: []const terms.Value) terms.Value {
            if (row.symbol) |symbol| return .{ .scalar = symbol };

            const first: usize = @intCast(row.first);

            return .{ .fields = values[first..][0..@intCast(row.fields)] };
        }
        fn reject(conditions: *Conditions, diagnostic: anytype) zx.Error {
            return conditions.reporter.fail(if (diagnostic.unsupported) .unsupported else .contract, .{ .start = 0, .end = 0 }, diagnostic.message);
        }
    };
};

pub const ContractExecution = struct {
    const terms = Expression;
    pub const Path = struct { path: []const u8, violations: []const []const u8 };
    const walk = @import("generated_walk_symbolic_block");
    const BlockRequest = std.meta.Child(walk.Input);
    const BlockInput = std.meta.Child(@typeInfo(@FieldType(BlockRequest, "block")).optional.child);
    const Clauses = std.meta.Child(@typeInfo(@FieldType(BlockRequest, "contracts")).optional.child);
    const Scope = std.meta.Child(@FieldType(BlockInput, "scope"));
    const BlockStore = std.meta.Child(@FieldType(walk.zx_pending, "store_0"));
    const Exchange = std.meta.Child(BlockStore);
    const Reply = std.meta.Child(@FieldType(Exchange, "result"));

    const Frame = struct {
        scope: *const Scope,
        evaluator: terms.Evaluator,
    };
    const BlockHost = struct {
        conditions: *Conditions,
        frame: ?*Frame,
        temporary: std.mem.Allocator,
        store_0: *BlockStore,
        pub fn commit(host: *BlockHost, pending: walk.zx_pending) zx.Error!void {
            const operation = pending.store_0 orelse return;

            const request = operation.request orelse {
                host.store_0.* = operation;

                return;
            };

            const conditions = host.conditions;
            const allocator = host.temporary;

            if (request.step == .Return) {
                const value = terms.Evaluation.fromView(request.value.?).value;

                return conditions.returns.append(conditions.allocator, .{ .path = request.path.?.path, .value = value });
            }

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
                .Boolean => reply.term = try conditions.boolean(request.term.?),
                .Child => {
                    const frame = host.frame.?;
                    const path = request.path.?;

                    const continued = try within(conditions, frame.scope, &bindings, request.first.?, request.count.?, &.{
                        .path = path.path,
                        .violations = path.violations,
                    });

                    const published = try allocator.create(std.meta.Child(@TypeOf(reply.path)));

                    published.* = .{ .path = continued.path, .violations = continued.violations };
                    reply.path = published;
                },
                .Return => unreachable,
            }

            exchange.* = .{ .bindings = bindings, .request = null, .result = reply };
            host.store_0.* = exchange;
        }
    };
    fn executeBody(conditions: *Conditions, statements: zx.ir.Block, path: []const u8) zx.Error![]const u8 {
        if (statements.len == 0) return path;

        const table: *const zx.ir.ControlTable = statements.control;
        const control = zx.columns.borrow(std.meta.Child(@FieldType(Scope, "control")), table);
        const layout = terms.Value.layout(std.meta.Child(@FieldType(Scope, "layout")));

        const scope: Scope = .{
            .control = &control,
            .contract_kinds = zx.columns.slice(@FieldType(Scope, "contract_kinds"), conditions.program.contracts.kinds),
            .layout = &layout,
            .expression_payloads = conditions.program.expressions.payloads,
            .call_arguments = conditions.program.expressions.call_arguments,
        };

        const checkpoint = conditions.scratch.checkpoint();

        defer conditions.scratch.rewindRetainingCapacity(checkpoint);

        const allocator = conditions.scratch.allocator();
        const count = conditions.program.symbols.count();
        const slots = try allocator.alloc(terms.Binding, count);

        @memset(slots, null);

        const initial = (terms.Evaluation{ .value = conditions.input }).descriptor(std.meta.Child(terms.BoundValue));
        slots[0] = &initial;

        var bindings = zx.columns.slice(@FieldType(Exchange, "bindings"), @as(terms.Environment, slots));

        const outcome = try within(conditions, &scope, &bindings, statements.first, statements.len, &.{
            .path = path,
            .violations = conditions.violations,
        });

        conditions.violations = outcome.violations;

        return outcome.path;
    }
    fn within(conditions: *Conditions, scope: *const Scope, bindings: *@FieldType(Exchange, "bindings"), first: usize, count: usize, path: *const Path) zx.Error!Path {
        const checkpoint = conditions.scratch.checkpoint();

        defer conditions.scratch.rewindRetainingCapacity(checkpoint);

        var frame: Frame = .{
            .scope = scope,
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

        const request: BlockRequest = .{ .block = &.{
            .scope = scope,
            .path = path.path,
            .violations = path.violations,
            .first = first,
            .count = count,
        }, .contracts = null };

        if (try runBlock(conditions, &frame, bindings, request, path)) |continuation| return continuation;

        return conditions.reporter.fail(.unsupported, .{ .start = 0, .end = 0 }, "verification does not yet model this statement");
    }

    pub fn apply(conditions: *Conditions, mode: @FieldType(Clauses, "mode"), path: *const Path, value: ?terms.Value) zx.Error!Path {
        const kinds = conditions.program.contracts.kinds;

        if (kinds.len == 0) return path.*;

        const Binding = std.meta.Child(@typeInfo(@FieldType(Clauses, "output")).optional.child);
        const input = (terms.Evaluation{ .value = conditions.input }).descriptor(Binding);
        const output = if (value) |symbolic| (terms.Evaluation{ .value = symbolic }).descriptor(Binding) else undefined;

        return (try runBlock(conditions, null, null, .{ .block = null, .contracts = &.{
            .input = &input,
            .output = if (value != null) &output else null,
            .kinds = zx.columns.slice(@FieldType(Clauses, "kinds"), kinds),
            .path = path.path,
            .violations = path.violations,
            .mode = mode,
        } }, path)).?;
    }
    fn runBlock(conditions: *Conditions, frame: ?*Frame, bindings: ?*@FieldType(Exchange, "bindings"), input: BlockRequest, path: *const Path) zx.Error!?Path {
        var effects = zx.Arena.initSmall(conditions.scratch.child);
        var buffer: [2048]u8 = undefined;
        var temporary = std.heap.BufferFirstAllocator.init(&buffer, effects.allocator());

        defer effects.deinit();

        var store: BlockStore = &.{
            .bindings = if (bindings) |slots| slots.* else &.{},
            .request = null,
            .result = &.{
                .value = &.{ .text = null, .fields = &.{}, .safe = "true" },
                .path = &.{ .path = path.path, .violations = path.violations },
                .term = "",
                .safe = "true",
            },
        };

        var host: BlockHost = .{ .conditions = conditions, .frame = frame, .temporary = temporary.allocator(), .store_0 = &store };
        const continuation = walk.executeIn(conditions.allocator, &input, &host) catch |err| return failure(err);

        if (bindings) |slots| slots.* = store.bindings;

        return if (continuation) |next| .{ .path = next.path, .violations = next.violations } else null;
    }
    pub fn failure(err: anyerror) zx.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            error.InvalidSource, error.IndexOutOfBounds, error.InvalidUtf8 => error.InvalidSource,
            else => unreachable,
        };
    }

    const merge_entry = @import("generated_merge_symbolic_returns");
    const MergeStore = std.meta.Child(@FieldType(merge_entry.zx_pending, "store_0"));
    const MergeSelection = std.meta.Child(MergeStore);
    const merge_span: zx.Span = .{ .start = 0, .end = 0 };

    const MergeHost = struct {
        conditions: *const Conditions,
        temporary: std.mem.Allocator,
        store_0: *MergeStore,
        pub fn commit(host: *MergeHost, pending: anytype) zx.Error!void {
            const state = pending.store_0 orelse return;
            const operation = state.operation.?;
            const conditions = host.conditions;
            const next = try host.temporary.create(MergeSelection);
            next.* = state.*;
            next.operation = null;

            switch (operation.step) {
                .Select => {
                    const returned = &conditions.returns.items[@intCast(operation.row.?)];
                    const previous = terms.Evaluation.fromView(state.value).value;
                    const selected = try conditions.graph.?.select(conditions.program, conditions.program.output_type, returned.path, returned.value, previous, merge_span);
                    next.value = try (terms.Evaluation{ .value = selected }).view(@TypeOf(next.value), host.temporary);
                    next.term = returned.path;
                },
                .Boolean => next.term = try conditions.boolean(operation.term.?),
            }

            host.store_0.* = next;
        }
    };
    pub fn merge(conditions: *const Conditions) zx.Error!terms.Evaluation {
        const initial = conditions.returns.items[0].value;

        var store: MergeStore = &.{
            .operation = null,
            .value = &.{ .text = initial.scalar, .fields = std.mem.sliceAsBytes(initial.fields), .safe = "true" },
            .term = "",
        };

        var effects = zx.Arena.initSmall(conditions.scratch.child);
        var buffer: [2048]u8 = undefined;
        var temporary = std.heap.BufferFirstAllocator.init(&buffer, effects.allocator());

        defer effects.deinit();

        var host: MergeHost = .{ .conditions = conditions, .temporary = temporary.allocator(), .store_0 = &store };

        const input: std.meta.Child(merge_entry.Input) = .{
            .returns = conditions.returns.items.len,
            .violations = conditions.violations,
        };

        const safe = merge_entry.executeIn(conditions.allocator, &input, &host) catch |err| return failure(err);

        return .{ .value = terms.Evaluation.fromView(store.value).value, .safe = safe };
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
    const CallCache = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_1"));
    const Exchange = std.meta.Child(Store);
    const ExchangeResult = std.meta.Child(@FieldType(Exchange, "result"));

    const Host = struct {
        evaluator: *Evaluator,
        target: ir.TypeId,
        span: zx.Span,
        temporary: std.mem.Allocator,
        store_0: *CallCache,
        store_1: *Store,
        pub fn commit(host: *Host, pending: rule.zx_pending) zx.Error!void {
            if (pending.store_0) |updated| host.store_0.* = updated;

            const operation = pending.store_1 orelse return;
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
                .Bind => result.text = try evaluator.boolean(request.text.?, host.span),
                .Select => {
                    const yes = Evaluation.fromView(request.yes.?);
                    const no = Evaluation.fromView(request.no.?);
                    const selected = try evaluator.graph.select(evaluator.program, host.target, request.text.?, yes.value, no.value, host.span);
                    result.value = try (Evaluation{ .value = selected }).view(@TypeOf(result.value), allocator);
                },
                .Retain => {
                    const value = try evaluator.retainAt(host.target, host.span, .{
                        .value = Evaluation.fromView(request.value.?).value,
                        .safe = request.text.?,
                    });

                    result.value = try value.view(@TypeOf(result.value), allocator);
                },
                .ExecuteCall => {
                    const value = try executeCallee(evaluator, request.row.?, Evaluation.fromView(request.value.?).value);

                    result.value = try value.view(@TypeOf(result.value), evaluator.graph.allocator);
                },
            }

            exchange.* = .{ .request = null, .result = result };
            host.store_1.* = exchange;
        }
    };
    pub fn execute(evaluator: *Evaluator, id: ir.ExprId, target: ir.TypeId, span: zx.Span) zx.Error!Evaluation {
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
            .functions = &functions,
            .id = @backingInt(id),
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
                .text = "",
                .value = &.{ .text = null, .fields = &.{}, .safe = "true" },
            },
        };

        var host: Host = .{
            .evaluator = evaluator,
            .target = target,
            .span = span,
            .temporary = temporary.allocator(),
            .store_0 = &evaluator.graph.calls,
            .store_1 = &store,
        };

        const outcome = rule.executeIn(evaluator.allocator, &input, &host) catch |err| return ContractExecution.failure(err);

        if (outcome.diagnostic) |message| return evaluator.reporter.fail(.unsupported, span, message);
        if (outcome.contract) |message| return evaluator.reporter.fail(.contract, span, message);

        if (outcome.fields) |rows| {
            const fields = try evaluator.allocator.alloc(Value, rows.len);

            for (rows) |field| fields[field.index] = Value.borrow(field.text, field.fields);

            return .{ .value = .{ .fields = fields }, .safe = outcome.safe orelse "true" };
        }

        if (outcome.value) |source| {
            var evaluated = Evaluation.fromView(source);

            if (outcome.safe) |safe| evaluated.safe = safe;

            return evaluated;
        }

        return .{ .value = .{ .scalar = outcome.scalar }, .safe = outcome.safe orelse "true" };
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
        cache: std.AutoHashMapUnmanaged(ir.ExprId, Evaluation) = .empty,
        columns: ?Columns = null,
        types: ?Types = null,
        depth: usize = 0,
        call_depth: usize = 0,
        pub fn evaluate(self: *Self, id: ir.ExprId) zx.Error!Evaluation {
            if (self.cache.get(id)) |result| return result;

            const table = &self.program.expressions;
            const row = @backingInt(id);
            const target: ir.TypeId = @fromBackingInt(table.types[row]);
            const span: zx.Span = .{ .start = @intCast(table.span_start[row]), .end = @intCast(table.span_end[row]) };
            const result = try self.retainAt(target, span, try execute(self, id, target, span));

            try self.cache.put(self.scratch.allocator(), id, result);

            return result;
        }
        pub fn retainAt(self: *Self, target: ir.TypeId, span: zx.Span, result: Evaluation) zx.Error!Evaluation {
            return .{
                .value = try self.graph.retain(self.program, target, result.value, span),
                .safe = try self.boolean(result.safe, span),
            };
        }
        pub fn boolean(self: *Self, value: []const u8, span: zx.Span) zx.Error![]const u8 {
            return self.graph.bind(value, .{ .file_name = self.program.file_name, .span = span });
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
        const failure = ContractExecution.failure;
        const registration = @import("generated_bind_symbolic_definition");
        const selection = @import("generated_select_symbolic_value");
        const Self = @This();
        const Registration = std.meta.Child(registration.Input);
        const TypeWidth = std.meta.Child(@typeInfo(@FieldType(Registration, "type_width")).optional.child);
        pub const Origin = struct { file_name: []const u8, span: zx.Span };
        pub const Definitions = std.meta.Child(@FieldType(registration.zx_pending, "store_0"));

        const DefinitionHost = struct {
            store_0: *Definitions,
            pub fn commit(self: *@This(), pending: registration.zx_pending) error{}!void {
                if (pending.store_0) |next| self.store_0.* = next;
            }
        };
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
        pub fn bind(self: *Self, expression: []const u8, origin: Self.Origin) zx.Error![]const u8 {
            return self.bindTyped(expression, origin, null);
        }
        fn bindTyped(self: *Self, expression: []const u8, origin: Self.Origin, type_width: ?*const TypeWidth) zx.Error![]const u8 {
            var host: DefinitionHost = .{ .store_0 = &self.definitions };

            const plan = registration.executeIn(self.allocator, &.{
                .expression = expression,
                .type_width = type_width,
                .file = origin.file_name,
                .start = origin.span.start,
                .end = origin.span.end,
            }, &host) catch |err| return failure(err);

            if (plan.failure) |rejected| {
                if (rejected.message) |message| return self.reporter.fail(.unsupported, origin.span, message);

                return error.InvalidSource;
            }

            return plan.name.?;
        }
        /// Every composite is assembled from evaluations whose scalar leaves are already bound.
        pub fn retain(self: *Self, program: zx.ir.Program, type_id: zx.ir.TypeId, input: Value, span: zx.Span) zx.Error!Value {
            const text = input.scalar orelse return input;
            const index = @backingInt(type_id);

            const width: TypeWidth = .{
                .kind = program.types.kinds[index],
                .first = program.types.first[index],
                .second = program.types.second[index],
            };

            return .{ .scalar = try self.bindTyped(text, .{ .file_name = program.file_name, .span = span }, &width) };
        }
        pub fn select(self: *Self, program: zx.ir.Program, type_id: zx.ir.TypeId, condition: []const u8, yes: Value, no: Value, span: zx.Span) zx.Error!Value {
            const Request = std.meta.Child(selection.Input);
            const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Request, "types")), program.types);
            const layout = Value.layout(std.meta.Child(@FieldType(Request, "layout")));
            var arena = std.heap.ArenaAllocator.init(self.allocator);
            var buffer: [std.heap.page_size_min]u8 = undefined;
            var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

            defer arena.deinit();

            const allocator = scratch.allocator();

            const input: Request = .{
                .types = &types,
                .type_id = @backingInt(type_id),
                .condition = condition,
                .yes = std.mem.asBytes(&yes),
                .no = std.mem.asBytes(&no),
                .layout = &layout,
                .destination = null,
                .plan = null,
            };

            const plan = zx.columns.invoke(selection.executeIn, allocator, &input) catch |err| return failure(err);
            const targets = try self.allocator.alloc(Value, @intCast(plan.size - 1));
            var result: Value = undefined;

            for (plan.steps) |operation| {
                const target = if (operation.destination == 0) &result else &targets[operation.destination - 1];

                target.* = switch (operation.action) {
                    .Text => text: {
                        const term = if (operation.transient.?) try self.allocator.dupe(u8, operation.text.?) else operation.text.?;

                        break :text try self.retain(program, @fromBackingInt(operation.type_id), .{ .scalar = term }, span);
                    },
                    .Reuse => Value.borrow(null, operation.source.?),
                    .Allocate => .{ .fields = targets[operation.first - 1 .. operation.end - 1] },
                };
            }

            if (!plan.valid) return error.InvalidSource;

            return result;
        }
    };
};
