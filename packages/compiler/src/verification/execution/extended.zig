const std = @import("std");
const root = @import("../root.zig");
const zx = @import("zx");
const skolem = @import("skolem.zig");
const unions = @import("unions.zig");
const iteration = @import("iteration.zig");
const optional = @import("optional.zig");
const Evaluation = root.Expression.Evaluation;

pub fn tryEvaluate(ev: *root.Expression.Evaluator, id: zx.ir.ExprId) zx.Error!?Evaluation {
    const row: usize = @backingInt(id);
    const exprs = &ev.program.expressions;
    const tag = exprs.kinds[row];

    if (tag == .None) return .{ .value = try skolem.defaultVal(ev.allocator, &ev.program.types, exprs.types[row]) };

    if (tag == .Some) {
        const inner = try ev.evaluate(@fromBackingInt(exprs.lhs[row]));
        const fs = try ev.allocator.dupe(root.Expression.Value, &.{ .{ .scalar = "true" }, inner.value });

        return .{ .value = .{ .fields = fs }, .safe = inner.safe };
    }

    if (tag == .OptionalValue) {
        const opt = try ev.evaluate(@fromBackingInt(exprs.lhs[row]));

        return .{ .value = opt.value.fields[1], .safe = try skolem.conjoin(ev.allocator, opt.safe, opt.value.fields[0].scalar.?) };
    }

    if (tag == .Scope) return try evalScope(ev, row);
    if (tag == .Iteration) return try iteration.evalIteration(ev, row);
    if (tag == .UnionValue) return try optional.evalUnionValue(ev, row);
    if (tag == .UnionMatch) return try unions.evalUnionMatch(ev, row);
    if (tag == .Binary) return try optional.tryBinary(ev, row);

    return null;
}

fn evalScope(ev: *root.Expression.Evaluator, row: usize) zx.Error!Evaluation {
    const a = ev.allocator;
    const exprs = &ev.program.expressions;
    const first = exprs.lhs[row];
    const count = exprs.rhs[row];
    const saved_env = ev.environment;
    const saved_memo = ev.memo;

    defer { ev.environment = saved_env; ev.memo = saved_memo; }
    const env = try a.dupe(root.Expression.Binding, saved_env);
    ev.environment = env;

    var safe: []const u8 = "true";

    for (0..count) |i| {
        ev.memo = root.Expression.empty_memo;

        const v = try ev.evaluate(@fromBackingInt(exprs.extra[first + 1 + count + i]));

        safe = try skolem.conjoin(a, safe, v.safe);

        if (exprs.extra[first + 1 + i] != std.math.maxInt(u32)) env[exprs.extra[first + 1 + i]] = try v.view(root.Expression.BoundValue, a);
    }

    ev.memo = root.Expression.empty_memo;

    const res = try ev.evaluate(@fromBackingInt(exprs.extra[first]));

    return .{ .value = res.value, .safe = try skolem.conjoin(a, safe, res.safe) };
}
