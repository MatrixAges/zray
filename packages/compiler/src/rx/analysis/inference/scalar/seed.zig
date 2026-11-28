const std = @import("std");
const zx = @import("zx");
const rules = @import("../scalar.zig");
const Mask = rules.Mask;

pub fn domain(kind: rules.Domain) Mask {
    return switch (kind) {
        .numeric => Mask.initMany(&.{ .u8, .u16, .u32, .u64, .i32, .i64, .f32, .f64 }),
        .signed => Mask.initMany(&.{ .i32, .i64, .f32, .f64 }),
        .floating => Mask.initMany(&.{ .f32, .f64 }),
    };
}

pub fn literal(text: []const u8, negative: bool) rules.Number {
    const floating = std.mem.indexOfAny(u8, text, ".eE") != null;

    return .{
        .allowed = domain(if (floating) .floating else if (negative) .signed else .numeric),
        .fallback = if (floating) .f64 else if (negative) .i64 else .u64,
    };
}

pub fn operator(value: zx.syntax.Operator) rules.Operator {
    return switch (value) {
        .logical_and => .{ .form = .And },
        .logical_or => .{ .form = .Or },
        .coalesce => .{ .form = .Coalesce, .use_hint = true },
        .equal, .not_equal => .{ .form = .Compare },
        .less, .less_equal, .greater, .greater_equal => .{ .form = .Compare, .allowed = domain(.numeric) },
        else => .{ .form = .Arithmetic, .allowed = domain(.numeric), .use_hint = true },
    };
}

pub fn restrict(previous: ?Mask, requested: Mask, shape: rules.Shape, scalar: ?zx.ir.Scalar) rules.Restriction {
    const allowed = if (previous) |value| value.intersectWith(requested) else requested;

    const issue: rules.Issue = if (allowed.count() == 0) .empty else switch (shape) {
        .open => .none,
        .scalar => if (allowed.contains(scalar.?)) .none else .operator,
        .concrete => .operator,
        .structure => .structure,
    };

    return .{ .allowed = allowed, .issue = issue };
}

pub fn combine(left: rules.Constraints, right: rules.Constraints) rules.Constraints {
    const allowed = if (left.allowed) |value| if (right.allowed) |other| value.intersectWith(other) else value else right.allowed;
    const fallback = if (left.fallback == null) right.fallback else if (right.fallback == null) left.fallback else if (left.fallback == .f64 or right.fallback == .f64) .f64 else if (left.fallback == .i64 or right.fallback == .i64) .i64 else left.fallback;

    return .{ .allowed = allowed, .fallback = fallback };
}

pub fn default(allowed: ?Mask, fallback: zx.ir.Scalar) ?zx.ir.Scalar {
    const mask = allowed orelse return fallback;

    if (mask.contains(fallback)) return fallback;

    for ([_]zx.ir.Scalar{ .i64, .f64, .i32, .f32, .u64, .u32, .u16, .u8 }) |candidate| {
        if (mask.contains(candidate)) return candidate;
    }

    return null;
}

const Graph = @import("../types.zig");
const Nodes = @import("../nodes.zig");

pub fn restrictGraph(graph: *Graph, id: Graph.Id, allowed: rules.Mask, span: zx.Span) zx.Error!void {
    const index = @backingInt(graph.root(id));
    const current = graph.shapeAt(index);
    const rows = graph.nodes.slice();

    const scalar: ?zx.ir.Scalar = if (current == .known) switch (graph.types.get(current.known)) {
        .scalar => |value| value,
        else => null,
    } else null;

    const shape: rules.Shape = switch (current) {
        .unknown => .open,
        .known => if (scalar != null) .scalar else .concrete,
        else => .structure,
    };

    const merged = restrict(Nodes.allowed(rows, index), allowed, shape, scalar);

    if (merged.issue != .none) return failure(graph, merged.issue, span);

    const bits: u16 = @intCast(merged.allowed.bits.mask);
    const previous = &rows.items(.allowed)[index];

    if (previous.* == null or previous.*.? != bits) graph.revision += 1;

    previous.* = bits;
}

fn failure(graph: *const Graph, issue: rules.Issue, span: zx.Span) zx.Error {
    return graph.reporter.fail(.type_mismatch, span, switch (issue) {
        .empty => "incompatible inferred scalar requirements",
        .operator => "inferred type does not satisfy the operator",
        .structure => "the operator requires a scalar value",
        .none => unreachable,
    });
}
