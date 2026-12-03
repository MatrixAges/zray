const std = @import("std");
const root = @import("../../root.zig");
const zx = @import("zx");
const skolem = @import("../skolem.zig");
const terms = @import("../terms.zig");
const Value = root.Expression.Value;
const Evaluation = root.Expression.Evaluation;

pub fn apply(conditions: *root.Conditions, argument: Value) zx.Error!Evaluation {
    const a = conditions.allocator;
    const arg_desc = try (Evaluation{ .value = argument }).view(root.Expression.BoundValue, a);
    var req_safe: []const u8 = "true";
    var req_pred: []const u8 = "true";
    const count = conditions.program.contracts.count();

    for (0..count) |i| {
        const clause = conditions.program.contracts.at(i);

        if (clause.kind != .requires) continue;

        const env: [1]root.Expression.Binding = .{arg_desc};
        const ev = try evalClause(conditions, clause, &env);
        req_safe = try skolem.conjoin(a, req_safe, ev.safe);
        req_pred = try skolem.conjoin(a, req_pred, ev.value.scalar.?);
    }

    const ret = terms.freshSkolem(a, conditions.graph.?, &conditions.program.types, @backingInt(conditions.program.output_type)) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return conditions.reporter.fail(.unsupported, .{ .start = 0, .end = 0 }, "modular contract return type is not supported");
    };

    const ret_desc = try (Evaluation{ .value = ret }).view(root.Expression.BoundValue, a);
    var ens_pred: []const u8 = "true";

    for (0..count) |i| {
        const clause = conditions.program.contracts.at(i);

        if (clause.kind != .ensures) continue;

        const env: [2]root.Expression.Binding = .{ arg_desc, ret_desc };
        const ev = try evalClause(conditions, clause, &env);

        ens_pred = try skolem.conjoin(a, ens_pred, try skolem.conjoin(a, ev.safe, ev.value.scalar.?));
    }

    const axiom = try skolem.implies(a, req_pred, ens_pred);

    if (!std.mem.eql(u8, axiom, "true")) {
        try conditions.graph.?.extra_assumptions.append(a, try std.fmt.allocPrint(a, "\n(assert {s})", .{axiom}));
    }

    return .{ .value = ret, .safe = try skolem.conjoin(a, req_safe, req_pred) };
}

fn evalClause(conditions: *const root.Conditions, clause: zx.ir.Contract, env: root.Expression.Environment) zx.Error!Evaluation {
    var view = conditions.program;
    view.symbols = clause.symbols;
    view.expressions = clause.expressions;
    var ev = root.Expression.Evaluator{ .allocator = conditions.allocator, .scratch = conditions.scratch, .program = view, .environment = env, .graph = conditions.graph.?, .reporter = conditions.reporter };

    return ev.evaluate(clause.predicate);
}
