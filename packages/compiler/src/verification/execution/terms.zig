const std = @import("std");
const root = @import("../root.zig");
const zx = @import("zx");
const skolem = @import("skolem.zig");
const Value = root.Expression.Value;

pub fn iteVal(a: std.mem.Allocator, cond: []const u8, yes: Value, no: Value) std.mem.Allocator.Error!Value {
    if (std.mem.eql(u8, cond, "true")) return yes;
    if (std.mem.eql(u8, cond, "false")) return no;
    if (yes.scalar) |ys| return if (std.mem.eql(u8, ys, no.scalar.?)) yes else .{ .scalar = try std.fmt.allocPrint(a, "(ite {s} {s} {s})", .{ cond, ys, no.scalar.? }) };
    if (yes.fields.len == 0) return yes;

    const out = try a.alloc(Value, yes.fields.len);

    for (yes.fields, no.fields, 0..) |yf, nf, i| out[i] = try iteVal(a, cond, yf, nf);

    return .{ .fields = out };
}

pub fn eqVal(a: std.mem.Allocator, lhs: Value, rhs: Value) std.mem.Allocator.Error![]const u8 {
    if (lhs.scalar) |ls| return std.fmt.allocPrint(a, "(= {s} {s})", .{ ls, rhs.scalar.? });

    var acc: []const u8 = "true";

    for (lhs.fields, rhs.fields) |lf, rf| acc = try skolem.conjoin(a, acc, try eqVal(a, lf, rf));

    return acc;
}

pub fn freshSkolem(a: std.mem.Allocator, graph: *root.Expression.Graph, types: *const zx.ir.TypeTable, tid: u32) zx.Error!Value {
    const k = types.kinds[tid];

    if (k == 0) return if (types.first[tid] == 0) .{} else emitLeaf(a, graph, skolem.scalarWidth(types.first[tid]) orelse return error.InvalidSource, 0);
    if (k == 7) return emitLeaf(a, graph, skolem.enumWidth(types.second[tid]), types.second[tid]);

    if (k == 2) {
        const fs = try a.alloc(Value, 2);

        fs[0] = try emitLeaf(a, graph, 0, 0);
        fs[1] = try freshSkolem(a, graph, types, types.first[tid]);

        return .{ .fields = fs };
    }

    if (k == 1 or k == 4 or k == 9) {
        const n = types.second[tid];
        const off: usize = if (k == 9) 1 else 0;
        const fs = try a.alloc(Value, n + off);

        if (k == 9) fs[0] = try emitLeaf(a, graph, skolem.enumWidth(n), n);

        const src = if (k == 4) types.children else types.field_types;

        for (0..n) |i| fs[i + off] = try freshSkolem(a, graph, types, src[types.first[tid] + i]);

        return .{ .fields = fs };
    }

    return error.InvalidSource;
}

fn emitLeaf(a: std.mem.Allocator, graph: *root.Expression.Graph, width: u64, members: u64) std.mem.Allocator.Error!Value {
    const name = try std.fmt.allocPrint(a, "__call_ret_{d}", .{graph.skolem_counter});

    graph.skolem_counter += 1;

    try graph.extra_decls.append(a, if (width == 0) try std.fmt.allocPrint(a, "(declare-fun {s} () Bool)", .{name}) else try std.fmt.allocPrint(a, "(declare-fun {s} () (_ BitVec {d}))", .{ name, width }));
    if (members > 0) try graph.extra_decls.append(a, try std.fmt.allocPrint(a, "(assert (bvule {s} (_ bv{d} {d})))", .{ name, members - 1, width }));

    return .{ .scalar = name };
}
