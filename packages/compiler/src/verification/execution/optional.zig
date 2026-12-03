const std = @import("std");
const root = @import("../root.zig");
const zx = @import("zx");
const skolem = @import("skolem.zig");
const terms = @import("terms.zig");
const Value = root.Expression.Value;
const Evaluation = root.Expression.Evaluation;

pub fn tryBinary(ev: *root.Expression.Evaluator, row: usize) zx.Error!?Evaluation {
    const a = ev.allocator;
    const exprs = &ev.program.expressions;
    const lid = exprs.extra[exprs.lhs[row]];

    if (ev.program.types.kinds[exprs.types[lid]] != 2) return null;

    const op = exprs.rhs[row];
    const l = try ev.evaluate(@fromBackingInt(lid));
    const r = try ev.evaluate(@fromBackingInt(exprs.extra[exprs.lhs[row] + 1]));
    const l_some = l.value.fields[0].scalar.?;

    if (op == 0) {
        const guard = try std.fmt.allocPrint(a, "(or {s} {s})", .{ l_some, r.safe });

        return .{ .value = try terms.iteVal(a, l_some, l.value.fields[1], r.value), .safe = try skolem.conjoin(a, l.safe, guard) };
    }

    if (op == 6 or op == 7) {
        const r_some = r.value.fields[0].scalar.?;
        const both_none = try std.fmt.allocPrint(a, "(and (not {s}) (not {s}))", .{ l_some, r_some });
        const both_some = try std.fmt.allocPrint(a, "(and {s} {s} {s})", .{ l_some, r_some, try terms.eqVal(a, l.value.fields[1], r.value.fields[1]) });
        const eq = try std.fmt.allocPrint(a, "(or {s} {s})", .{ both_none, both_some });

        return .{ .value = .{ .scalar = if (op == 6) eq else try std.fmt.allocPrint(a, "(not {s})", .{eq}) }, .safe = try skolem.conjoin(a, l.safe, r.safe) };
    }

    return null;
}

pub fn evalUnionValue(ev: *root.Expression.Evaluator, row: usize) zx.Error!Evaluation {
    const a = ev.allocator;
    const exprs = &ev.program.expressions;
    const types = &ev.program.types;
    const tid = exprs.types[row];
    const variant = exprs.lhs[row];
    const count = types.second[tid];
    const fields = try a.alloc(Value, count + 1);
    fields[0] = .{ .scalar = try skolem.bvLit(a, variant, skolem.enumWidth(count)) };

    var safe: []const u8 = "true";

    for (0..count) |i| {
        if (i == variant and exprs.rhs[row] != std.math.maxInt(u32)) {
            const pv = try ev.evaluate(@fromBackingInt(exprs.rhs[row]));

            fields[i + 1] = pv.value;
            safe = pv.safe;
        } else fields[i + 1] = try skolem.defaultVal(a, types, types.field_types[types.first[tid] + i]);
    }

    return .{ .value = .{ .fields = fields }, .safe = safe };
}
