const std = @import("std");
const zx = @import("zx");
const Graph = @import("../../types.zig");
const merge = @import("../../unify/seed.zig").merge;
const missing_message = @import("../fields.zig").missing_message;

pub fn combine(graph: *Graph, left: Graph.Fields.View, right: Graph.Fields.View, span: zx.Span, depth: usize) zx.Error!Graph.Fields.View {
    if (left.len == 0) return right;
    if (right.len == 0) return left;

    var arena = std.heap.ArenaAllocator.init(graph.scratch);
    var buffer: [std.heap.page_size_min / 16]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const allocator = scratch.allocator();
    const names = left.names();
    const values = left.values();
    var additions: std.ArrayList(Graph.Field) = .empty;

    for (right.names(), right.values()) |name, value| {
        if (memberPosition(names, name)) |position| {
            try merge(graph, values[position], value, span, depth);
        } else {
            try additions.append(allocator, .{ .name = name, .value = value });
        }
    }

    if (additions.items.len == 0) return left;

    const result = try Graph.Fields.init(&graph.field_buffers, graph.allocator, left.len + additions.items.len);

    left.copyTo(result);

    for (additions.items, left.len..) |field, index| result.set(index, field.name, field.value);

    return result.view();
}

pub fn applyKnown(graph: *Graph, inferred: Graph.Fields.View, known: zx.ir.TypeFields, span: zx.Span, depth: usize) zx.Error!void {
    const names = known.names[0..known.len];

    for (inferred.names(), inferred.values()) |name, field| {
        const index = memberPosition(names, name) orelse return graph.reporter.fail(.type_mismatch, span, missing_message);
        const value = try graph.known(known.at(index).type_id, span);

        try merge(graph, field, value, span, depth);
    }
}

fn memberPosition(names: []const []const u8, key: []const u8) ?usize {
    for (names, 0..) |name, index| {
        if (std.mem.eql(u8, name, key)) return index;
    }

    return null;
}
