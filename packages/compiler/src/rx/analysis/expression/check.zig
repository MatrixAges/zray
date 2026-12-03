const std = @import("std");
const zx = @import("zx");
const expression = @import("../expression.zig");
const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCheckValueAttributes", "rx_check_value_attributes");
const Input = std.meta.Child(entry.Input);

pub fn run(allocator: std.mem.Allocator, node: anytype, owner: []const u8) std.mem.Allocator.Error!?expression.Diagnostic {
    const tree = node.schemaChildren();
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const items = entry.executeIn(arena.allocator(), &.{
        .source = tree.source,
        .nodes = zx.columns.slice(@FieldType(Input, "nodes"), tree.nodes),
        .attributes = zx.columns.slice(@FieldType(Input, "attributes"), tree.attributes),
        .first = tree.first,
        .next = tree.next,
        .root = node.index,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    for (items) |request| {
        const syntax = node.schemaNode(@intCast(request.node));
        const attribute = syntax.schemaAttribute(@intCast(request.attribute));

        if (try expression.checkAttribute(allocator, attribute, owner)) |issue| return issue;
    }

    return null;
}
