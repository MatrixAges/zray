const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const expression = @import("execution/expression.zig");
const Value = expression.Value;
const Self = @This();
const Graph = @import("graph.zig");
const execution = @import("execution/context.zig");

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
pub const Model = struct { inputs: []const Input, output: expression.Evaluation, definitions: Graph.Definitions.Slice };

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
    return self.graph.?.bind(value, 0, .{ .file_name = self.program.file_name, .span = .{ .start = 0, .end = 0 } });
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
    const Conditions = Self;
    const terms = expression;
    const verify = @import("generated_verify_symbolic_program");
    const hardware = @import("generated_model_symbolic_program");
    const called = @import("generated_call_symbolic_program");
    const query = @import("generated_verification_query");
    const Admission = std.meta.Child(verify.Output);
    const Parameters = @typeInfo(@FieldType(Admission, "parameters")).optional.child;
    const Parameter = std.meta.Elem(@FieldType(std.meta.Child(Parameters), "rows"));
    const unit: terms.Value = .{ .fields = &.{} };

    pub fn generate(conditions: *Conditions, result: std.mem.Allocator, temporary: std.mem.Allocator) zx.Error!Conditions.Query {
        var runner: Runner = .{ .conditions = conditions, .result_allocator = result };

        try runner.admit(verify, false);
        try runner.admit(verify, true);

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

        return .{
            .feasibility = feasibility,
            .correctness = try result.dupe(u8, assembled.correctness),
            .inputs = runner.inputs,
        };
    }
    pub fn model(conditions: *Conditions, result: std.mem.Allocator) zx.Error!Conditions.Model {
        var runner: Runner = .{ .conditions = conditions, .result_allocator = result };

        defer runner.release();

        try runner.admit(hardware, false);

        return .{
            .inputs = runner.inputs,
            .output = runner.result,
            .definitions = conditions.graph.?.definitions.slice(),
        };
    }
    pub fn call(conditions: *Conditions) zx.Error!terms.Evaluation {
        var runner: Runner = .{ .conditions = conditions };

        defer runner.release();

        try runner.callPlan(null);

        return runner.result;
    }

    const Runner = struct {
        conditions: *Conditions,
        result_allocator: std.mem.Allocator = undefined,
        checkpoint: ?zx.Arena.Checkpoint = null,
        precondition: []const u8 = undefined,
        prefix: usize = undefined,
        continuation: []const u8 = undefined,
        result: terms.Evaluation = undefined,
        declarations: []const []const u8 = &.{},
        inputs: []const Conditions.Input = &.{},
        fn release(self: *const Runner) void {
            if (self.checkpoint) |checkpoint| self.conditions.scratch.rewindRetainingCapacity(checkpoint);
        }
        fn admit(self: *Runner, comptime rule: type, graph_ready: bool) zx.Error!void {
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
                .graph_ready = graph_ready,
            };

            const plan = rule.executeIn(self.result_allocator, &request) catch |err| return execution.failure(err);

            if (plan.diagnostic) |diagnostic| return reject(conditions, diagnostic);
            try self.run(plan.steps, plan.parameters);
        }
        fn callPlan(self: *Runner, returned: ?u64) zx.Error!void {
            const conditions = self.conditions;
            const CallInput = std.meta.Child(called.Input);

            const input: CallInput = .{
                .output = &.{
                    .kinds = conditions.program.types.kinds,
                    .first = conditions.program.types.first,
                    .type_id = @backingInt(conditions.program.output_type),
                },
                .returned = returned,
            };

            var buffer: [512]u8 = undefined;
            var allocator = std.heap.BufferFirstAllocator.init(&buffer, conditions.allocator);
            const plan = called.executeIn(allocator.allocator(), &input) catch |err| return execution.failure(err);

            if (plan.diagnostic) |diagnostic| return reject(conditions, diagnostic);
            try self.run(plan.steps, null);
        }
        fn run(self: *Runner, steps: anytype, parameters: ?Parameters) zx.Error!void {
            const conditions = self.conditions;

            for (steps) |step| switch (step) {
                .EnsureGraph => try conditions.ensureGraph(),
                .BeginCall => self.checkpoint = conditions.scratch.checkpoint(),
                .PublishParameter => try self.publishParameter(parameters.?),
                .EntryPreconditions, .CallPreconditions => {
                    const prepared = try execution.apply(conditions, if (step == .CallPreconditions) .Called else .Entry, &.{
                        .path = "true",
                        .violations = conditions.violations,
                    }, null);

                    self.precondition = prepared.path;
                    conditions.violations = prepared.violations;
                    self.prefix = conditions.graph.?.definitions.len;
                },
                .RunBody => self.continuation = try runBody(conditions, self.precondition),
                .CheckUnit => {
                    const checked = try execution.apply(conditions, .Returned, &.{
                        .path = self.continuation,
                        .violations = conditions.violations,
                    }, unit);

                    conditions.violations = checked.violations;
                },
                .AppendUnit => try conditions.returns.append(conditions.allocator, .{ .path = self.continuation, .value = unit }),
                .Resolve => try self.callPlan(conditions.returns.items.len),
                .Merge => self.result = try execution.merge(conditions),
            };
        }
        fn publishParameter(self: *Runner, plan: Parameters) std.mem.Allocator.Error!void {
            const values = try self.conditions.allocator.alloc(terms.Value, @intCast(plan.size));

            for (plan.rows[1..]) |row| values[@intCast(row.position)] = parameterValue(row, values);

            const inputs = try self.result_allocator.alloc(Conditions.Input, plan.inputs.len);

            for (inputs, plan.inputs) |*input, row| {
                input.* = .{ .symbol = row.symbol, .path = row.path, .type_id = @fromBackingInt(row.type_id) };
            }

            self.conditions.input = parameterValue(plan.rows[0], values);
            self.declarations = plan.declarations;
            self.inputs = inputs;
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
    fn runBody(conditions: *Conditions, path: []const u8) zx.Error![]const u8 {
        return @import("execution/block.zig").execute(conditions, conditions.program.body.block(), path);
    }
};
