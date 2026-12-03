const std = @import("std");
const root = @import("../root.zig");
const zx = @import("zx");
const skolem = @import("skolem.zig");
const terms = @import("terms.zig");
const Evaluation = root.Expression.Evaluation;
const max_unroll: usize = 16;

pub fn evalIteration(ev: *root.Expression.Evaluator, row: usize) zx.Error!Evaluation {
    const a = ev.allocator;
    const exprs = &ev.program.expressions;
    const first = exprs.lhs[row];
    const do_while = exprs.rhs[row] != 0;
    const init_ev = try ev.evaluate(@fromBackingInt(exprs.extra[first]));
    const cond_sym = exprs.extra[first + 1];
    const body_sym = exprs.extra[first + 2];
    const cond_expr = exprs.extra[first + 4];
    const body_expr = exprs.extra[first + 5];
    var state = init_ev.value;
    var safe = init_ev.safe;
    var active: []const u8 = "true";
    const saved_env = ev.environment;
    const saved_memo = ev.memo;

    defer { ev.environment = saved_env; ev.memo = saved_memo; }

    const work_env = try a.dupe(root.Expression.Binding, saved_env);

    ev.environment = work_env;

    for (0..max_unroll) |step| {
        if (std.mem.eql(u8, active, "false")) break;

        if (!do_while or step > 0) {
            work_env[cond_sym] = try (Evaluation{ .value = state }).view(root.Expression.BoundValue, a);
            ev.memo = root.Expression.empty_memo;

            const c = try ev.evaluate(@fromBackingInt(cond_expr));

            safe = try skolem.conjoin(a, safe, try skolem.implies(a, active, c.safe));
            active = try skolem.conjoin(a, active, c.value.scalar.?);

            if (std.mem.eql(u8, active, "false")) break;
        }

        work_env[body_sym] = try (Evaluation{ .value = state }).view(root.Expression.BoundValue, a);
        ev.memo = root.Expression.empty_memo;

        const b = try ev.evaluate(@fromBackingInt(body_expr));

        safe = try skolem.conjoin(a, safe, try skolem.implies(a, active, b.safe));
        state = try terms.iteVal(a, active, b.value, state);
    }

    if (!std.mem.eql(u8, active, "false")) {
        work_env[cond_sym] = try (Evaluation{ .value = state }).view(root.Expression.BoundValue, a);
        ev.memo = root.Expression.empty_memo;

        const c_end = try ev.evaluate(@fromBackingInt(cond_expr));

        safe = try skolem.conjoin(a, safe, try skolem.implies(a, active, c_end.safe));
        safe = try skolem.conjoin(a, safe, try std.fmt.allocPrint(a, "(not {s})", .{try skolem.conjoin(a, active, c_end.value.scalar.?)}));
    }

    return .{ .value = state, .safe = safe };
}
