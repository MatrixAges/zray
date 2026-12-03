const std = @import("std");
const root = @import("../root.zig");
const zx = @import("zx");
const skolem = @import("skolem.zig");
const terms = @import("terms.zig");
const Value = root.Expression.Value;
const Evaluation = root.Expression.Evaluation;

pub fn evalUnionMatch(ev: *root.Expression.Evaluator, row: usize) zx.Error!Evaluation {
    const a = ev.allocator;
    const exprs = &ev.program.expressions;
    const first = exprs.lhs[row];
    const count = exprs.rhs[row];
    const subj = try ev.evaluate(@fromBackingInt(exprs.extra[first]));
    const tag = subj.value.fields[0].scalar.?;
    const tag_w = skolem.enumWidth(ev.program.types.second[exprs.types[exprs.extra[first]]]);
    var safe = subj.safe;
    var acc: ?Value = null;
    var fb_safe: ?[]const u8 = null;
    var any_arm: []const u8 = "false";
    const saved_env = ev.environment;
    const saved_memo = ev.memo;

    defer { ev.environment = saved_env; ev.memo = saved_memo; }

    if (exprs.extra[first + 1] != std.math.maxInt(u32)) {
        const fb = try ev.evaluate(@fromBackingInt(exprs.extra[first + 1]));

        acc = fb.value;
        fb_safe = fb.safe;
    }

    var idx: usize = count;

    while (idx > 0) {
        idx -= 1;
        const v = exprs.extra[first + 2 + idx];
        const cap = exprs.extra[first + 2 + count + idx];
        const cond = try std.fmt.allocPrint(a, "(= {s} {s})", .{ tag, try skolem.bvLit(a, v, tag_w) });

        any_arm = if (std.mem.eql(u8, any_arm, "false")) cond else try std.fmt.allocPrint(a, "(or {s} {s})", .{ cond, any_arm });
        ev.environment = saved_env;

        if (cap != std.math.maxInt(u32)) {
            const next_env = try a.dupe(root.Expression.Binding, saved_env);

            next_env[cap] = try (Evaluation{ .value = subj.value.fields[1 + v] }).view(root.Expression.BoundValue, a);
            ev.environment = next_env;
            ev.memo = root.Expression.empty_memo;
        }

        const arm = try ev.evaluate(@fromBackingInt(exprs.extra[first + 2 + 2 * count + idx]));

        safe = try skolem.conjoin(a, safe, try skolem.implies(a, cond, arm.safe));
        acc = if (acc) |prev| try terms.iteVal(a, cond, arm.value, prev) else arm.value;
    }

    if (fb_safe) |fs| safe = try skolem.conjoin(a, safe, try skolem.implies(a, try std.fmt.allocPrint(a, "(not {s})", .{any_arm}), fs));

    return .{ .value = acc.?, .safe = safe };
}
