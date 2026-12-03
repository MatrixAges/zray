const std = @import("std");
const root = @import("../root.zig");
const zx = @import("zx");
const Value = root.Expression.Value;

pub fn conjoin(a: std.mem.Allocator, lhs: []const u8, rhs: []const u8) ![]const u8 {
    if (std.mem.eql(u8, lhs, "true")) return rhs;
    if (std.mem.eql(u8, rhs, "true")) return lhs;
    if (std.mem.eql(u8, lhs, "false") or std.mem.eql(u8, rhs, "false")) return "false";

    return std.fmt.allocPrint(a, "(and {s} {s})", .{ lhs, rhs });
}

pub fn implies(a: std.mem.Allocator, cond: []const u8, body: []const u8) ![]const u8 {
    if (std.mem.eql(u8, body, "true") or std.mem.eql(u8, cond, "false")) return "true";
    if (std.mem.eql(u8, cond, "true")) return body;

    return std.fmt.allocPrint(a, "(=> {s} {s})", .{ cond, body });
}

pub fn enumWidth(count: u64) u64 { return if (count <= 1) 1 else @as(u64, 64) - @clz(count - 1); }
pub fn scalarWidth(tag: u32) ?u64 { return switch (tag) { 1 => 0, 2 => 8, 3 => 16, 4, 6 => 32, 5, 7 => 64, else => null }; }

pub fn bvLit(a: std.mem.Allocator, val: u64, width: u64) ![]const u8 {
    return if (width == 0) (if (val != 0) "true" else "false") else std.fmt.allocPrint(a, "(_ bv{d} {d})", .{ val, width });
}

pub fn defaultVal(a: std.mem.Allocator, types: *const zx.ir.TypeTable, tid: u32) std.mem.Allocator.Error!Value {
    const k = types.kinds[tid];

    if (k == 0) return if (types.first[tid] == 0) .{} else .{ .scalar = try bvLit(a, 0, scalarWidth(types.first[tid]) orelse return .{}) };
    if (k == 7) return .{ .scalar = try bvLit(a, 0, enumWidth(types.second[tid])) };

    if (k == 2) {
        const fs = try a.alloc(Value, 2);

        fs[0] = .{ .scalar = "false" };
        fs[1] = try defaultVal(a, types, types.first[tid]);

        return .{ .fields = fs };
    }

    if (k == 1 or k == 4) {
        const n = types.second[tid];
        const fs = try a.alloc(Value, n);
        const src = if (k == 1) types.field_types else types.children;

        for (0..n) |i| fs[i] = try defaultVal(a, types, src[types.first[tid] + i]);

        return .{ .fields = fs };
    }

    if (k == 9) {
        const n = types.second[tid];
        const fs = try a.alloc(Value, n + 1);

        fs[0] = .{ .scalar = try bvLit(a, 0, enumWidth(n)) };

        for (0..n) |i| fs[i + 1] = try defaultVal(a, types, types.field_types[types.first[tid] + i]);

        return .{ .fields = fs };
    }

    return .{};
}
