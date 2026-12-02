const std = @import("std");
const zx = @import("zx");
const expression = @import("../expression.zig");
const entry = @import("generated_rx_check_value_attributes");
const Input = std.meta.Child(entry.Input);
const Slot = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

pub fn run(allocator: std.mem.Allocator, node: anytype, owner: []const u8) std.mem.Allocator.Error!?expression.Diagnostic {
    const tree = node.schemaChildren();
    var item: Slot = &.{ .node = 0, .attribute = 0 };
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var host = struct {
        store_0: *Slot,
        issue: ?expression.Diagnostic = null,
        root: @TypeOf(node),
        owner: []const u8,
        allocator: std.mem.Allocator,
        pub fn commit(self: *@This(), pending: entry.zx_pending) error{ OutOfMemory, InvalidValue }!void {
            const request = pending.store_0 orelse return;
            const syntax = self.root.schemaNode(@intCast(request.node));
            const attribute = syntax.schemaAttribute(@intCast(request.attribute));
            self.issue = try expression.checkAttribute(self.allocator, attribute, self.owner);

            if (self.issue != null) return error.InvalidValue;
        }
    }{ .store_0 = &item, .root = node, .owner = owner, .allocator = allocator };

    entry.executeIn(arena.allocator(), &.{
        .source = tree.source,
        .nodes = zx.columns.slice(@FieldType(Input, "nodes"), tree.nodes),
        .attributes = zx.columns.slice(@FieldType(Input, "attributes"), tree.attributes),
        .first = tree.first,
        .next = tree.next,
        .root = node.index,
    }, &host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        error.InvalidValue => return host.issue,
        else => unreachable,
    };

    return null;
}
