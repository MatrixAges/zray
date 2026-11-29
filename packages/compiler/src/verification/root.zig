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

const ProofWriter = struct {
    const rule = @import("generated_publish_verification_proof");
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    writer: *std.Io.Writer,
    store_0: *Store,
    pub fn commit(self: *ProofWriter, pending: rule.zx_pending) std.Io.Writer.Error!void {
        const fragment = pending.store_0 orelse return;

        try self.writer.writeAll(fragment.bytes);

        self.store_0.* = fragment;
    }
};

pub fn check(io: std.Io, backing_allocator: std.mem.Allocator, program: zx.ir.Program, sources: []const frontend.project.Source, entry: []const u8, options: Options, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    var generated = try generate(backing_allocator, program);

    defer generated.deinit();

    const proof = ProofWriter.rule;

    const query = switch (generated.value) {
        .query => |query| query,
        .diagnostic => Conditions.Query{ .feasibility = "", .correctness = "", .inputs = &.{} },
    };

    const symbols = zx.memory.borrowTextColumn("symbol", query.inputs);
    const paths = zx.memory.borrowTextColumn("path", query.inputs);
    const Request = std.meta.Child(proof.Input);
    const EvidenceInput = std.meta.Child(@FieldType(Request, "evidence"));

    const evidence = if (generated.value == .query)
        try encodeEvidence(EvidenceInput, allocator, sources, entry, query.inputs, &program)
    else
        EvidenceInput{ .sources = "", .entry = "", .version = "", .types = "", .inputs = "", .program = "" };

    const input: Request = .{
        .diagnostic = if (generated.value == .diagnostic) generated.value.diagnostic.message else null,
        .output = options.output,
        .solver = options.solver,
        .feasibility = query.feasibility,
        .correctness = query.correctness,
        .bindings = &.{ .symbols = @ptrCast(&symbols), .paths = @ptrCast(&paths), .count = query.inputs.len },
        .evidence = &evidence,
    };

    var fragment: ProofWriter.Store = &.{ .bytes = &.{} };
    var effects: ProofWriter = .{ .writer = writer, .store_0 = &fragment };
    const report = try proof.executeIn(allocator, &input, &effects, io);

    return switch (report.failure orelse return report.proved) {
        .Version => error.SolverVersionFailed,
        .Solver => error.SolverFailed,
        .Response => error.InvalidSolverResponse,
        .Incomplete => unreachable,
    };
}

const Template = struct { path: []const u8, source: []const u8 };
const Span = struct { end: u64, start: u64 };

const Origin = struct {
    expanded: *const Span,
    path: []const u8,
    reference: *const Span,
    source: []const u8,
};

const Source = struct {
    original: ?[]const u8,
    path: []const u8,
    source: []const u8,
    template_origins: []const *const Origin,
    templates: []const *const Template,
};

const Binding = struct { path: []const u8, symbol: []const u8, type_id: u32 };

fn encodeEvidence(comptime Evidence: type, allocator: std.mem.Allocator, sources: []const frontend.project.Source, entry: []const u8, inputs: []const Conditions.Input, program: *const zx.ir.Program) std.mem.Allocator.Error!Evidence {
    const source_rows = try zx.columns.bridge([]const *const Source, allocator, sources);
    const input_rows = try bindingRows([]const *const Binding, allocator, inputs);

    return .{
        .sources = try jsonMember(allocator, source_rows),
        .entry = try jsonMember(allocator, entry),
        .version = try jsonMember(allocator, program.version),
        .types = try jsonMember(allocator, &program.types),
        .inputs = try jsonMember(allocator, input_rows),
        .program = try jsonMember(allocator, program),
    };
}

fn jsonMember(allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error![]const u8 {
    const nested = try std.json.Stringify.valueAlloc(allocator, [_]@TypeOf(value){value}, .{ .whitespace = .indent_2 });

    // Keep the indentation of a nested value while dropping the array delimiters.
    return nested["[\n  ".len .. nested.len - "\n]".len];
}

fn bindingRows(comptime Rows: type, allocator: std.mem.Allocator, inputs: []const Conditions.Input) std.mem.Allocator.Error!Rows {
    const Row = std.meta.Child(std.meta.Elem(Rows));
    const values = try allocator.alloc(Row, inputs.len);
    const pointers = try allocator.alloc(*const Row, inputs.len);

    for (inputs, values, pointers) |input, *row, *pointer| {
        row.* = .{
            .symbol = input.symbol,
            .path = input.path,
            .type_id = @backingInt(input.type_id),
        };

        pointer.* = row;
    }

    return pointers;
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

    pub const Input = struct { symbol: []const u8, path: []const u8, type_id: ir.TypeId };
    pub const Query = struct { feasibility: []const u8, correctness: []const u8, inputs: []const Input };
    pub const Model = struct { inputs: workflow.Bindings, output: expression.Evaluation, definitions: Graph.Definitions.Slice };

    pub fn model(self: *Self, port_allocator: std.mem.Allocator) zx.Error!Model {
        return workflow.model(self, port_allocator);
    }
    pub fn generate(self: *Self, result_allocator: std.mem.Allocator, scratch: std.mem.Allocator) zx.Error!Query {
        return workflow.generate(self, result_allocator, scratch);
    }
    pub fn evaluateContract(self: *const Self, clause: ir.Contract, output: ?Value) zx.Error!expression.Evaluation {
        const checkpoint = self.scratch.checkpoint();

        defer self.scratch.rewindRetainingCapacity(checkpoint);

        const allocator = self.scratch.allocator();
        const environment = try allocator.alloc(expression.Binding, clause.symbols.count());

        @memset(environment, null);

        const input = expression.Evaluation{ .value = self.input };

        environment[0] = try input.view(expression.BoundValue, allocator);

        if (clause.kind == .ensures) {
            if (output) |value| environment[1] = try (expression.Evaluation{ .value = value }).view(expression.BoundValue, allocator);
        }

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
        const query = @import("generated_verification_query");
        const Store = std.meta.Child(@FieldType(verify.zx_pending, "store_0"));
        const Operation = std.meta.Child(Store);
        const Parameters = @typeInfo(@FieldType(Operation, "parameters")).optional.child;
        const Parameter = std.meta.Elem(@FieldType(std.meta.Child(Parameters), "rows"));
        const Bindings = @FieldType(std.meta.Child(Parameters), "inputs");
        const unit: terms.Value = .{ .fields = &.{} };

        pub fn generate(conditions: *Conditions, result: std.mem.Allocator, temporary: std.mem.Allocator) zx.Error!Conditions.Query {
            var runner: Runner = .{ .conditions = conditions };

            try runner.admit(verify, result);

            var scratch = std.heap.ArenaAllocator.init(temporary);

            defer scratch.deinit();

            const definitions = conditions.graph.?.definitions.slice();

            const input: std.meta.Child(query.Input) = .{
                .declarations = runner.declarations,
                .precondition = runner.precondition,
                .violations = conditions.violations,
                .names = definitions.items(.name),
                .expressions = definitions.items(.expression),
                .widths = definitions.items(.width),
                .precondition_count = runner.prefix,
            };

            const assembled = query.executeIn(scratch.allocator(), &input) catch |err| return switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
                else => unreachable,
            };

            const feasibility = try result.dupe(u8, assembled.feasibility);

            errdefer result.free(feasibility);

            const inputs = try result.alloc(Conditions.Input, runner.inputs.len);

            for (inputs, runner.inputs) |*input_row, binding| {
                input_row.* = .{ .symbol = binding.symbol, .path = binding.path, .type_id = @fromBackingInt(binding.type_id) };
            }

            return .{
                .feasibility = feasibility,
                .correctness = try result.dupe(u8, assembled.correctness),
                .inputs = inputs,
            };
        }
        pub fn model(conditions: *Conditions, result: std.mem.Allocator) zx.Error!Conditions.Model {
            var runner: Runner = .{ .conditions = conditions };

            defer runner.release();

            try runner.admit(hardware, result);

            return .{
                .inputs = runner.inputs,
                .output = runner.result,
                .definitions = conditions.graph.?.definitions.slice(),
            };
        }
        pub fn call(conditions: *Conditions) zx.Error!terms.Evaluation {
            var runner: Runner = .{ .conditions = conditions };

            defer runner.release();

            try runner.callProgram();

            return runner.result;
        }
        const Runner = struct {
            conditions: *Conditions,
            checkpoint: ?zx.Arena.Checkpoint = null,
            precondition: []const u8 = undefined,
            prefix: usize = undefined,
            continuation: []const u8 = undefined,
            result: terms.Evaluation = undefined,
            declarations: []const []const u8 = &.{},
            inputs: Bindings = &.{},
            store_0: *Store = undefined,
            operation: Operation = undefined,
            fn release(self: *const Runner) void {
                if (self.checkpoint) |checkpoint| self.conditions.scratch.rewindRetainingCapacity(checkpoint);
            }
            fn admit(self: *Runner, comptime rule: type, allocator: std.mem.Allocator) zx.Error!void {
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

                try self.execute(rule, allocator, &request);
            }
            fn callProgram(self: *Runner) zx.Error!void {
                const program = &self.conditions.program;

                const input: std.meta.Child(called.Input) = .{
                    .kinds = program.types.kinds,
                    .first = program.types.first,
                    .type_id = @backingInt(program.output_type),
                };

                var buffer: [512]u8 = undefined;
                var allocator = std.heap.BufferFirstAllocator.init(&buffer, self.conditions.allocator);

                try self.execute(called, allocator.allocator(), &input);
            }
            fn execute(self: *Runner, comptime rule: type, allocator: std.mem.Allocator, input: rule.Input) zx.Error!void {
                var store: Store = &.{ .step = .EnsureGraph, .parameters = null, .returned = 0 };
                self.store_0 = &store;
                const outcome = rule.executeIn(allocator, input, self) catch |err| return ContractExecution.failure(err);

                if (outcome.diagnostic) |diagnostic| return reject(self.conditions, diagnostic);
            }
            pub fn commit(self: *Runner, pending: anytype) zx.Error!void {
                const operation = pending.store_0 orelse return;
                const conditions = self.conditions;

                switch (operation.step) {
                    .EnsureGraph => try conditions.ensureGraph(),
                    .BeginCall => self.checkpoint = conditions.scratch.checkpoint(),
                    .PublishParameter => try self.publishParameter(operation.parameters.?),
                    .EntryPreconditions, .CallPreconditions => {
                        const prepared = try ContractExecution.apply(conditions, if (operation.step == .CallPreconditions) .Called else .Entry, &.{
                            .path = "true",
                            .violations = conditions.violations,
                        }, null);

                        self.precondition = prepared.path;
                        conditions.violations = prepared.violations;
                        self.prefix = conditions.graph.?.definitions.len;
                    },
                    .RunBody => self.continuation = try ContractExecution.executeBody(conditions, conditions.program.body.block(), self.precondition),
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

                self.operation = .{ .step = operation.step, .parameters = null, .returned = conditions.returns.items.len };
                self.store_0.* = &self.operation;
            }
            fn publishParameter(self: *Runner, plan: Parameters) std.mem.Allocator.Error!void {
                const values = try self.conditions.allocator.alloc(terms.Value, @intCast(plan.size));

                for (plan.rows[1..]) |row| values[@intCast(row.position)] = parameterValue(row, values);

                self.conditions.input = parameterValue(plan.rows[0], values);
                self.declarations = plan.declarations;
                self.inputs = plan.inputs;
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

    const Bindings = struct {
        slots: []terms.Binding,
        values: []std.meta.Child(terms.BoundValue),
        fn bind(self: Bindings, symbol: u32, value: terms.Value) void {
            const descriptor = &self.values[symbol];

            descriptor.* = (terms.Evaluation{ .value = value }).descriptor(@TypeOf(descriptor.*));
            self.slots[symbol] = descriptor;
        }
    };
    const Frame = struct {
        scope: *const Scope,
        evaluator: terms.Evaluator,
        bindings: Bindings,
    };
    const BlockHost = struct {
        conditions: *Conditions,
        frame: ?*Frame,
        temporary: std.mem.Allocator,
        store_0: *BlockStore,
        pub fn commit(host: *BlockHost, pending: walk.zx_pending) zx.Error!void {
            const operation = pending.store_0 orelse return;
            const request = operation.request.?;
            const conditions = host.conditions;
            const allocator = host.temporary;

            switch (request.step) {
                .Bind => {
                    host.frame.?.bindings.bind(request.row.?, terms.Evaluation.fromView(request.value.?).value);

                    return;
                },
                .Return => {
                    const value = terms.Evaluation.fromView(request.value.?).value;

                    try conditions.returns.append(conditions.allocator, .{ .path = request.path.?.path, .value = value });

                    return;
                },
                else => {},
            }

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
                    const output = if (request.value) |value| terms.Evaluation.fromView(value).value else null;
                    const evaluated = try conditions.evaluateContract(clause, output);
                    reply.safe = evaluated.safe;
                    reply.term = evaluated.value.scalar.?;
                },
                .Boolean => reply.term = try conditions.boolean(request.term.?),
                .Child => {
                    const frame = host.frame.?;
                    const path = request.path.?;

                    const continued = try within(conditions, frame.scope, frame.bindings, request.first.?, request.count.?, &.{
                        .path = path.path,
                        .violations = path.violations,
                    });

                    const published = try allocator.create(std.meta.Child(@TypeOf(reply.path)));

                    published.* = .{ .path = continued.path, .violations = continued.violations };
                    reply.path = published;
                },
                .Bind, .Return => unreachable,
            }

            exchange.* = .{ .bindings = operation.bindings, .request = null, .result = reply };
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

        const bindings: Bindings = .{
            .slots = try allocator.alloc(terms.Binding, count),
            .values = try allocator.alloc(std.meta.Child(terms.BoundValue), count),
        };

        @memset(bindings.slots, null);
        bindings.bind(0, conditions.input);

        const outcome = try within(conditions, &scope, bindings, statements.first, statements.len, &.{
            .path = path,
            .violations = conditions.violations,
        });

        conditions.violations = outcome.violations;

        return outcome.path;
    }
    fn within(conditions: *Conditions, scope: *const Scope, bindings: Bindings, first: usize, count: usize, path: *const Path) zx.Error!Path {
        const checkpoint = conditions.scratch.checkpoint();

        defer conditions.scratch.rewindRetainingCapacity(checkpoint);

        var frame: Frame = .{
            .scope = scope,
            .bindings = bindings,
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

        if (try runBlock(conditions, &frame, request, path)) |continuation| return continuation;

        return conditions.reporter.fail(.unsupported, .{ .start = 0, .end = 0 }, "verification does not yet model this statement");
    }

    pub fn apply(conditions: *Conditions, mode: @FieldType(Clauses, "mode"), path: *const Path, value: ?terms.Value) zx.Error!Path {
        const kinds = conditions.program.contracts.kinds;

        if (kinds.len == 0) return path.*;

        const Output = std.meta.Child(@typeInfo(@FieldType(Clauses, "output")).optional.child);
        const output = if (value) |symbolic| (terms.Evaluation{ .value = symbolic }).descriptor(Output) else undefined;

        return (try runBlock(conditions, null, .{ .block = null, .contracts = &.{
            .output = if (value != null) &output else null,
            .kinds = zx.columns.slice(@FieldType(Clauses, "kinds"), kinds),
            .path = path.path,
            .violations = path.violations,
            .mode = mode,
        } }, path)).?;
    }
    fn runBlock(conditions: *Conditions, frame: ?*Frame, input: BlockRequest, path: *const Path) zx.Error!?Path {
        var effects = zx.Arena.initSmall(conditions.scratch.child);
        var buffer: [2048]u8 = undefined;
        var temporary = std.heap.BufferFirstAllocator.init(&buffer, effects.allocator());

        defer effects.deinit();

        const bindings: terms.Environment = if (frame) |scope| scope.bindings.slots else &.{};

        var store: BlockStore = &.{
            .bindings = zx.columns.slice(@FieldType(Exchange, "bindings"), bindings),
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

        return if (continuation) |next| .{ .path = next.path, .violations = next.violations } else null;
    }
    pub fn failure(err: anyerror) zx.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            error.InvalidSource, error.IndexOutOfBounds => error.InvalidSource,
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
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
    const Exchange = std.meta.Child(Store);
    const ExchangeResult = std.meta.Child(@FieldType(Exchange, "result"));

    const Host = struct {
        evaluator: *Evaluator,
        target: ir.TypeId,
        span: zx.Span,
        temporary: std.mem.Allocator,
        store_0: *Store,
        pub fn commit(host: *Host, pending: anytype) zx.Error!void {
            const operation = pending.store_0 orelse return;
            const request = operation.request.?;
            const evaluator = host.evaluator;

            if (request.step == .Advance) {
                evaluator.graph.steps = @intCast(request.steps.?);

                return;
            }

            const allocator = host.temporary;
            const exchange = try allocator.create(Exchange);
            const result = try allocator.create(ExchangeResult);
            result.* = operation.result.*;
            result.key = null;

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
                .FindCall => switch (try evaluator.graph.calls.lookup(evaluator.allocator, request.probe.?)) {
                    .hit => |value| result.value = try value.view(@TypeOf(result.value), allocator),
                    .miss => |key| {
                        const stored = try allocator.create(std.meta.Child(@typeInfo(@TypeOf(result.key)).optional.child));
                        stored.* = .{ .target = key.target, .start = key.start, .length = key.length, .digest = key.digest };
                        result.key = stored;
                    },
                },
                .ExecuteCall => {
                    const value = try executeCallee(evaluator, request.row.?, Evaluation.fromView(request.value.?).value);

                    result.value = try value.view(@TypeOf(result.value), allocator);
                },
                .PublishCall => {
                    const key = request.key.?;

                    try evaluator.graph.calls.publish(evaluator.allocator, .{
                        .target = key.target,
                        .start = @intCast(key.start),
                        .length = @intCast(key.length),
                        .digest = key.digest,
                    }, Evaluation.fromView(request.value.?));
                },
                .Advance => unreachable,
            }

            exchange.* = .{ .request = null, .result = result };
            host.store_0.* = exchange;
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
            .steps = evaluator.graph.steps,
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
                .key = null,
            },
        };

        var host: Host = .{
            .evaluator = evaluator,
            .target = target,
            .span = span,
            .temporary = temporary.allocator(),
            .store_0 = &store,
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
        const function = evaluator.program.functions.at(target);
        var program = evaluator.program;
        program.input_type = function.input_type;
        program.output_type = function.output_type;
        program.symbols = function.symbols;
        program.expressions = function.expressions;
        program.body = function.body;
        program.contracts = function.contracts;
        program.stores = .{};
        program.file_name = function.file_name;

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
        pub const Definition = struct { name: []const u8, expression: []const u8, width: u16, origin: Self.Origin };
        pub const Definitions = std.MultiArrayList(Definition);
        allocator: std.mem.Allocator,
        reporter: *zx.Reporter,
        definitions: Definitions = .empty,
        index: []u64 = &.{},
        calls: CallCache = .{},
        steps: usize = 0,
        pub fn bind(self: *Self, expression: []const u8, origin: Self.Origin) zx.Error![]const u8 {
            return self.bindTyped(expression, origin, null);
        }
        fn bindTyped(self: *Self, expression: []const u8, origin: Self.Origin, type_width: ?*const TypeWidth) zx.Error![]const u8 {
            const rows = self.definitions.slice();

            const input: Registration = .{
                .expression = expression,
                .type_width = type_width,
                .lookup = &.{
                    .keys = rows.items(.expression),
                    .key = expression,
                    .widths = rows.items(.width),
                    .buckets = @ptrCast(&self.index),
                    .capacity = self.index.len,
                },
                .origin = &.{
                    .count = rows.len,
                    .file = origin.file_name,
                    .previous = if (rows.len == 0) null else rows.items(.origin)[rows.len - 1].file_name,
                },
                .names = rows.items(.name),
            };

            const plan = registration.executeIn(self.allocator, &input) catch |err| return failure(err);

            if (plan.failure) |rejected| {
                if (rejected.message) |message| return self.reporter.fail(.unsupported, origin.span, message);

                return error.InvalidSource;
            }

            if (plan.definition) |definition| {
                try self.definitions.ensureUnusedCapacity(self.allocator, 1);

                const owned_buckets = if (definition.resized) try self.allocator.dupe(u64, definition.buckets) else null;

                self.definitions.appendAssumeCapacity(.{
                    .name = definition.name,
                    .expression = expression,
                    .width = definition.width,
                    .origin = .{ .file_name = definition.file, .span = origin.span },
                });

                if (owned_buckets) |next| {
                    self.allocator.free(self.index);

                    self.index = next;
                } else {
                    self.index[@intCast(definition.slot)] = definition.value;
                }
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
                .steps = null,
            };

            const plan = zx.columns.invoke(selection.executeIn, allocator, &input) catch |err| return failure(err);
            const targets = try allocator.alloc([]Value, plan.steps.len);
            var result: Value = undefined;

            for (plan.steps, targets) |operation, *destination| {
                const place = operation.destination;
                const target = if (place.parent) |parent| &targets[@intCast(parent)][@intCast(place.member)] else &result;
                destination.* = &.{};

                target.* = switch (operation.action) {
                    .Text => text: {
                        const term = if (operation.transient.?) try self.allocator.dupe(u8, operation.text.?) else operation.text.?;

                        break :text try self.retain(program, @fromBackingInt(operation.type_id), .{ .scalar = term }, span);
                    },
                    .Reuse => @as(*const Value, @ptrCast(@alignCast(operation.source.?.ptr))).*,
                    .Allocate => fields: {
                        const items = try self.allocator.alloc(Value, @intCast(operation.count));

                        destination.* = items;

                        break :fields .{ .fields = items };
                    },
                };
            }

            if (!plan.valid) return error.InvalidSource;

            return result;
        }
        fn Lookup(comptime Key: type) type {
            return union(enum) { hit: Evaluation, miss: Key };
        }
        fn equalTerms(left_target: u32, left_terms: []const []const u8, right_target: u32, right_terms: []const []const u8) bool {
            const equal = @import("generated_verification_call_equal");

            const input: std.meta.Child(equal.Input) = .{
                .left = &.{ .target = left_target, .terms = left_terms },
                .right = &.{ .target = right_target, .terms = right_terms },
            };

            var empty = std.heap.FixedBufferAllocator.init(&.{});

            return zx.columns.invoke(equal.executeValue, empty.allocator(), &input) catch unreachable;
        }
        const CallCache = struct {
            const Allocator = std.mem.Allocator;
            pub const Key = struct { target: u32, start: usize, length: usize, digest: u64 };

            const Context = struct {
                leaves: []const []const u8,
                pub fn hash(_: Context, key: Key) u64 {
                    return key.digest;
                }
                pub fn eql(self: Context, left: Key, right: Key) bool {
                    return equalTerms(left.target, self.leaves[left.start..][0..left.length], right.target, self.leaves[right.start..][0..right.length]);
                }
            };
            const ProbeKey = struct { target: u32, terms: []const []const u8, digest: u64 };

            const ProbeContext = struct {
                leaves: []const []const u8,
                pub fn hash(_: ProbeContext, key: ProbeKey) u64 {
                    return key.digest;
                }
                pub fn eql(self: ProbeContext, probe: ProbeKey, stored: Key) bool {
                    return equalTerms(probe.target, probe.terms, stored.target, self.leaves[stored.start..][0..stored.length]);
                }
            };
            rows: std.HashMapUnmanaged(Key, Evaluation, Context, std.hash_map.default_max_load_percentage) = .empty,
            leaves: std.ArrayList([]const u8) = .empty,
            pub fn lookup(self: *CallCache, allocator: Allocator, key: anytype) Allocator.Error!Lookup(Key) {
                if (self.rows.getAdapted(
                    ProbeKey{ .target = key.target, .terms = key.terms, .digest = key.digest },
                    ProbeContext{ .leaves = self.leaves.items },
                )) |value| {
                    return .{ .hit = value };
                }

                // Offsets survive pool growth while a nested call evaluates this miss.
                const start = self.leaves.items.len;

                try self.leaves.appendSlice(allocator, key.terms);

                return .{ .miss = .{ .target = key.target, .start = start, .length = key.terms.len, .digest = key.digest } };
            }
            pub fn publish(self: *CallCache, allocator: Allocator, key: Key, result: Evaluation) Allocator.Error!void {
                try self.rows.putContext(allocator, key, result, .{ .leaves = self.leaves.items });
            }
        };
    };
};
