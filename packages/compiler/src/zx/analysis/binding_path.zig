const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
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

pub fn valid(name: []const u8) bool {
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return zx.facade.Operation(@import("generated_frontend_modules_facade"), "BindingPathValid", "binding_path_valid").executeIn(scratch.allocator(), name) catch |err| switch (err) {
        error.InvalidUtf8 => false,
        else => unreachable,
    };
}

pub fn overlaps(left: []const u8, right: []const u8) bool {
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return zx.facade.Operation(@import("generated_frontend_modules_facade"), "BindingPathOverlaps", "binding_path_overlaps").executeIn(scratch.allocator(), &.{ .left = left, .right = right }) catch unreachable;
}

/// Identifiers and contiguous field paths borrow or format the parsed expression source.
pub fn view(allocator: std.mem.Allocator, expression: anytype) std.mem.Allocator.Error!?Path {
    if (comptime @TypeOf(expression) != *const zx.ast.Expression) {
        const context = expression.context;

        return writeIndexed(allocator, context.source, context.storage.expressions.nodes, expression.index, false);
    }

    const value = syntax.value(expression);

    if (value == .identifier) return .{ .text = value.identifier.text };

    const len = pathLength(expression) orelse return null;
    const result = try allocator.alloc(u8, len);

    writePath(expression, result);

    return .{ .text = result, .allocated = true };
}

fn pathLength(expression: *const zx.ast.Expression) ?usize {
    const value = syntax.value(expression);

    return switch (value) {
        .identifier => |name| name.text.len,
        .field => |field| (pathLength(field.target) orelse return null) + 1 + field.name.text.len,
        else => null,
    };
}

fn writePath(expression: *const zx.ast.Expression, output: []u8) void {
    const value = syntax.value(expression);

    if (value == .identifier) {
        @memcpy(output, value.identifier.text);

        return;
    }

    const name = value.field.name.text;
    const separator = output.len - name.len - 1;

    writePath(value.field.target, output[0..separator]);

    output[separator] = '.';

    @memcpy(output[separator + 1 ..], name);
}

pub fn renderIndexed(allocator: std.mem.Allocator, source: []const u8, nodes: IndexedNodes, index: u64, length: u64) std.mem.Allocator.Error!Path {
    _ = length;

    return (try writeIndexed(allocator, source, nodes, index, true)).?;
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
