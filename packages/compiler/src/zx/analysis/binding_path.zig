const std = @import("std");
const zx = @import("zx");
const write_rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "BindingPathWrite", "binding_path_write", .{ .wrap_out = true });
pub const IndexedNodes = @FieldType(std.meta.Child(write_rule.Input), "nodes");

pub const Path = struct {
    text: []const u8,
    allocated: bool = false,
    pub fn release(self: Path, allocator: std.mem.Allocator) void {
        if (self.allocated) allocator.free(self.text);
    }
    pub fn rooted(self: Path, name: []const u8) bool {
        return name.len <= self.text.len and overlaps(name, self.text);
    }
};

pub fn overlaps(left: []const u8, right: []const u8) bool {
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return zx.facade.Operation(@import("generated_frontend_modules_facade"), "BindingPathOverlaps", "binding_path_overlaps").executeIn(scratch.allocator(), &.{ .left = left, .right = right }) catch unreachable;
}

/// Identifiers and contiguous field paths borrow or format the parsed expression source.
pub fn view(allocator: std.mem.Allocator, expression: anytype) std.mem.Allocator.Error!?Path {
    if (comptime @TypeOf(expression) == *const zx.ast.Expression) unreachable;

    const context = expression.context;

    return writeIndexed(allocator, context.source, context.storage.expressions.nodes, expression.index, false);
}

fn writeIndexed(allocator: std.mem.Allocator, source: []const u8, nodes: IndexedNodes, index: u64, force_render: bool) std.mem.Allocator.Error!?Path {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const input: std.meta.Child(write_rule.Input) = .{
        .source = source,
        .nodes = nodes,
        .node = index,
        .force_render = force_render,
    };

    const rendered = (zx.columns.invoke(write_rule.executeIn, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.InvalidRange => return error.OutOfMemory,
        else => unreachable,
    }) orelse return null;

    if (rendered.borrowed) return .{ .text = rendered.text };

    return .{ .text = try allocator.dupe(u8, rendered.text), .allocated = true };
}
