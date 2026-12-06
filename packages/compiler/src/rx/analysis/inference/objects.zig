const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
const Graph = @import("types.zig");
const Expression = @import("expression.zig");

pub const Part = struct { name: ?[]const u8, value: Graph.Id, span: zx.Span };

pub const Object = struct {
    result: Graph.Id,
    first: u64,
    count: u64,
    span: zx.Span,
    pub fn part(self: Object, graph: *const Graph, index: usize) Part {
        return graph.pending.construction_parts.get(@as(usize, @intCast(self.first)) + index);
    }
};

pub fn infer(self: *Expression, fields: anytype, expected: ?Graph.Id, span: zx.Span) zx.Error!Graph.Id {
    const first = self.graph.pending.construction_parts.len;

    try self.graph.pending.construction_parts.resize(self.graph.pending.allocator, first + fields.len);

    var arena = std.heap.ArenaAllocator.init(self.graph.scratch);

    defer arena.deinit();

    var scratch_buf: [256]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

    const hints: []const bool = if (expected != null and fields.len > 1)
        try markHints(scratch.allocator(), fields)
    else
        &.{};

    for (0..fields.len) |index| {
        const field = syntax.item(fields, index);

        const hint = if (!field.spread and expected != null and (hints.len == 0 or hints[index]))
            try self.graph.field(expected.?, field.name.text, self.sourceSpan(field.name.span))

        else
            null;

        const part: Part = .{
            .name = if (field.spread) null else try self.graph.pending.allocator.dupe(u8, field.name.text),
            .value = try self.infer(field.value, hint),
            .span = self.sourceSpan(field.value.span),
        };

        self.graph.pending.construction_parts.set(first + index, part);

        if (field.spread and self.graph.nodes.items(.kind)[@backingInt(self.graph.root(part.value))] == .Unknown) {
            try self.graph.unify(part.value, try self.graph.add(.{ .object = .{} }, part.span), part.span);
        }
    }

    const result = try self.graph.add(.{ .object = .{} }, span);

    if (expected) |target| try self.graph.expect(result, target, span);

    try self.graph.pending.constructions.append(self.graph.pending.allocator, .{
        .result = result,
        .first = first,
        .count = fields.len,
        .span = span,
    });

    return result;
}

fn markHints(allocator: std.mem.Allocator, fields: anytype) std.mem.Allocator.Error![]const bool {
    const context = fields.context;

    return zx.facade.Operation(@import("generated_rx_analysis_facade"), "ObjectConstructionHints", "object_construction_hints").executeCanonical(allocator, .{
        .source = context.source,
        .fields = context.storage.expressions.fields,
        .order = context.storage.expressions.extra_data[fields.first..][0..fields.len],
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}

pub const Projection = struct {
    pub const Selection = struct { source: Graph.Id, result: Graph.Id, keys: []const []const u8, omit: bool, span: zx.Span };

    pub fn infer(self: *Expression, expression: anytype, call: anytype, span: zx.Span) zx.Error!Graph.Id {
        if (!expression.isObjectSelection()) return self.graph.reporter.fail(.unsupported, span, @import("../expression.zig").Attribute.ValuePolicy.message);

        const keys = try expression.selection(self.graph.pending.allocator, 0, true);

        if (keys.issue) |issue| return self.graph.reporter.fail(issue.code, self.sourceSpan(issue.span), issue.message);

        const field = syntax.value(call.callee).field;
        const source = try self.infer(field.target, null);
        const result = try self.graph.add(.{ .object = .{} }, span);

        try self.graph.pending.selections.append(self.graph.pending.allocator, .{
            .source = source,
            .result = result,
            .keys = keys.names,
            .omit = std.mem.eql(u8, field.name.text, "omit"),
            .span = span,
        });

        return result;
    }
};
