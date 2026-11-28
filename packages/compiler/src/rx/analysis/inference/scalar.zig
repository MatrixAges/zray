const std = @import("std");
const zx = @import("zx");
const seed = @import("scalar/seed.zig");
const enabled = @import("rx_options").generated_graph;
pub const Mask = std.enums.EnumSet(zx.ir.Scalar);
pub const Domain = enum { numeric, signed, floating };
pub const Shape = enum { open, scalar, concrete, structure };
pub const Issue = enum { none, empty, operator, structure };
pub const Form = if (enabled) @FieldType(Value(@import("generated_rx_scalar_operator").Output), "form") else enum { And, Or, Coalesce, Compare, Arithmetic, Not, NegativeLiteral, Negative, Conditional };
pub const Number = struct { allowed: Mask, fallback: zx.ir.Scalar };
pub const Operator = struct { form: Form, allowed: ?Mask = null, use_hint: bool = false };
pub const Restriction = struct { allowed: Mask, issue: Issue };
pub const Constraints = struct { allowed: ?Mask, fallback: ?zx.ir.Scalar };

comptime {
    for (std.enums.values(zx.ir.Scalar)) |scalar| {
        if (Mask.Indexer.indexOf(scalar) != @backingInt(scalar)) @compileError("scalar mask indices must match the shared scalar codes");
    }
}

pub fn domain(kind: Domain) Mask {
    if (!enabled) return seed.domain(kind);

    const entry = @import("generated_rx_scalar_domain");

    return fromBits(call(entry, switch (kind) {
        .numeric => .Numeric,
        .signed => .Signed,
        .floating => .Floating,
    }));
}

pub fn literal(text: []const u8, negative: bool) Number {
    if (!enabled) return seed.literal(text, negative);

    const result = call(@import("generated_rx_scalar_literal"), &.{ .text = text, .negative = negative });

    return .{ .allowed = fromBits(result.allowed), .fallback = @fromBackingInt(@intCast(result.fallback)) };
}

pub fn operator(comptime value: zx.syntax.Operator) Operator {
    if (!enabled) return seed.operator(value);

    const rule = @import("generated_rx_scalar_operator");
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    const result = rule.executeValue(empty.allocator(), switch (value) {
        .coalesce => .Coalesce,
        .add => .Add,
        .subtract => .Subtract,
        .multiply => .Multiply,
        .divide => .Divide,
        .remainder => .Remainder,
        .equal => .Equal,
        .not_equal => .NotEqual,
        .less => .Less,
        .less_equal => .LessEqual,
        .greater => .Greater,
        .greater_equal => .GreaterEqual,
        .logical_and => .LogicalAnd,
        .logical_or => .LogicalOr,
    }) catch unreachable;

    return .{
        .form = result.form,
        .allowed = if (result.allowed) |value_bits| fromBits(value_bits) else null,
        .use_hint = result.use_hint,
    };
}

pub fn default(allowed: ?Mask, fallback: zx.ir.Scalar) ?zx.ir.Scalar {
    if (!enabled) return seed.default(allowed, fallback);

    const result = call(@import("generated_rx_scalar_default"), &.{ .allowed = bits(allowed), .fallback = @backingInt(fallback) });

    return if (result) |value| @fromBackingInt(@intCast(value)) else null;
}

fn bits(value: ?Mask) ?u64 {
    return if (value) |mask| mask.bits.mask else null;
}

fn fromBits(value: u64) Mask {
    return .{ .bits = .{ .mask = @intCast(value) } };
}

fn Value(comptime Output: type) type {
    return if (@typeInfo(Output) == .pointer) @typeInfo(Output).pointer.child else Output;
}

fn call(comptime Entry: type, input: Entry.Input) Value(Entry.Output) {
    const Result = Value(Entry.Output);
    const capacity = if (@typeInfo(Entry.Output) == .pointer) @sizeOf(Result) + @alignOf(Result) else 0;
    var bytes: [capacity]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);
    const result = Entry.executeIn(scratch.allocator(), input) catch unreachable;

    return if (@typeInfo(Entry.Output) == .pointer) result.* else result;
}

const Graph = @import("types.zig");
const restriction = if (enabled) @import("generated_rx_scalar_restriction") else void;
const RestrictionInput = if (enabled) std.meta.Child(restriction.Input) else void;
const RestrictionTarget = if (enabled) std.meta.Child(@FieldType(RestrictionInput, "target")) else void;
pub const RestrictionView = if (enabled) std.meta.Child(@FieldType(RestrictionTarget, "graph")) else void;

pub fn borrowRestriction(graph: *const Graph, parents: []const u32) RestrictionView {
    const rows = graph.nodes.slice();
    const types = &graph.types.items;

    return .{
        .parents = parents,
        .kinds = rows.items(.kind),
        .arguments = rows.items(.argument),
        .allowed = rows.items(.allowed),
        .type_kinds = types.kinds.items,
        .type_arguments = types.first.items,
    };
}

pub fn restrict(graph: *Graph, id: Graph.Id, allowed: Mask, span: zx.Span) zx.Error!void {
    if (!enabled) return seed.restrictGraph(graph, id, allowed, span);

    var scratch = std.heap.FixedBufferAllocator.init(&.{});

    const input: RestrictionInput = .{
        .target = &.{ .graph = &borrowRestriction(graph, graph.parents()), .node = @backingInt(id) },
        .requested = allowed.bits.mask,
    };

    const outcome = zx.columns.invoke(restriction.executeValue, scratch.allocator(), &input) catch unreachable;

    if (outcome.allowed) |mask| graph.nodes.items(.allowed)[outcome.root] = mask;
    if (outcome.changed) graph.revision += 1;
    if (outcome.message) |text| return graph.reporter.fail(.type_mismatch, span, text);
}
