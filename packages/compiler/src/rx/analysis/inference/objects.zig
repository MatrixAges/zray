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
    const indexed = @import("rx_options").generated_graph and @typeInfo(@TypeOf(fields)) == .@"struct";
    var buffer: [32]bool = undefined;

    try self.graph.pending.construction_parts.resize(self.graph.pending.allocator, first + fields.len);

    const hints: []const bool = if (indexed and expected != null and fields.len > 1)
        try markHints(self.graph.scratch, fields, &buffer)
    else
        &.{};

    defer if (hints.len > buffer.len) self.graph.scratch.free(hints);

    try inferFields(self, fields, expected, first, hints, indexed);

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

fn inferFields(self: *Expression, fields: anytype, expected: ?Graph.Id, first: usize, hints: []const bool, comptime indexed: bool) zx.Error!void {
    for (0..fields.len) |index| {
        const field = syntax.item(fields, index);
        var hint: ?Graph.Id = null;

        if (!field.spread and expected != null) {
            const final_field = if (indexed) hints.len == 0 or hints[index] else seedHint(fields, index, field.name.text);

            if (final_field) hint = try self.graph.field(expected.?, field.name.text, self.sourceSpan(field.name.span));
        }

        const part: Part = .{
            .name = if (field.spread) null else try self.graph.pending.allocator.dupe(u8, field.name.text),
            .value = try self.infer(field.value, hint),
            .span = self.sourceSpan(field.value.span),
        };

        self.graph.pending.construction_parts.set(first + index, part);

        if (field.spread and self.graph.shape(part.value) == .unknown) {
            try self.graph.unify(part.value, try self.graph.add(.{ .object = .{} }, part.span), part.span);
        }
    }
}

fn markHints(allocator: std.mem.Allocator, fields: anytype, buffer: []bool) std.mem.Allocator.Error![]bool {
    const hints = if (fields.len <= buffer.len) buffer[0..fields.len] else try allocator.alloc(bool, fields.len);
    const context = fields.context;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var scratch_buf: [256]u8 = undefined;
    var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

    const result = @import("generated_object_construction_hints").executeValue(fallback.allocator(), &.{
        .source = context.source,
        .fields = context.storage.expressions.fields,
        .order = context.order.edges[fields.first..][0..fields.len],
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    @memcpy(hints, result);

    return hints;
}

fn seedHint(fields: anytype, index: usize, name: []const u8) bool {
    for (index + 1..fields.len) |later_index| {
        const later = syntax.item(fields, later_index);

        if (later.spread or std.mem.eql(u8, later.name.text, name)) return false;
    }

    return true;
}

pub const Projection = struct {
    const selection = @import("frontend").object_selection;
    const ObjectReadiness = @import("object_closure/seed.zig");
    pub const Selection = struct { source: Graph.Id, result: Graph.Id, keys: []const []const u8, omit: bool, span: zx.Span };
    pub const incomplete_source = "object selection requires a complete source type; declare Args or Input";

    pub fn infer(self: *Expression, expression: anytype, call: anytype, span: zx.Span) zx.Error!Graph.Id {
        const keys = try readKeys(self, expression, span);
        const field = syntax.value(call.callee).field;
        const source = try self.infer(field.target, null);
        const result = try self.graph.add(.{ .object = .{} }, span);

        try self.graph.pending.selections.append(self.graph.pending.allocator, .{
            .source = source,
            .result = result,
            .keys = keys,
            .omit = std.mem.eql(u8, field.name.text, "omit"),
            .span = span,
        });

        return result;
    }
    fn readKeys(self: *Expression, expression: anytype, span: zx.Span) zx.Error![]const []const u8 {
        if (!selection.matches(expression)) return self.graph.reporter.fail(.unsupported, span, @import("../expression.zig").Attribute.ValuePolicy.message);

        var reporter: zx.Reporter = .{};

        return selection.keys(self.graph.pending.allocator, expression, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            const issue = reporter.diagnostic.?;

            return self.graph.reporter.fail(issue.code, self.sourceSpan(issue.span), issue.message);
        };
    }
    pub fn replaySeed(graph: *Graph, final: bool) zx.Error!void {
        const pending = graph.pending.selections.slice();

        for (0..pending.len) |index| {
            const value = pending.get(index);

            if (ObjectReadiness.prove(graph, value.source, .selection, 0)) {
                try @import("selection/seed.zig").apply(graph, value, final);
            } else if (final) return graph.reporter.fail(.type_mismatch, value.span, incomplete_source);
        }
    }
};
