const std = @import("std");
const layouts = @import("native_resource_abi").layouts.@"zig:native_resource_host";
const BuiltinLayout = layouts.Builtin;
const Builtin = @import("native_resource_abi").native.@"zig:native_resource_host".Builtin;

pub fn scanBuiltins(allocator: std.mem.Allocator, content: []const u8) error{ InvalidNativeSource, OutOfMemory }![]const Builtin {
    // The bundle reader owns a zero-terminated buffer and the Store retains its slice.
    const source = content.ptr[0..content.len :0];
    var tree = try std.zig.Ast.parse(allocator, source, .{});

    defer tree.deinit(allocator);

    if (tree.errors.len != 0) return error.InvalidNativeSource;

    var items: std.ArrayList(BuiltinLayout) = .empty;

    errdefer items.deinit(allocator);

    var node_index: usize = 0;

    while (node_index < tree.nodes.len) : (node_index += 1) {
        const node: std.zig.Ast.Node.Index = @fromBackingInt(@intCast(node_index));
        var buffer: [2]std.zig.Ast.Node.Index = undefined;
        const arguments = tree.builtinCallParams(&buffer, node) orelse continue;

        const literal = if (arguments.len == 1 and tree.nodeTag(arguments[0]) == .string_literal)
            try viewLiteral(allocator, tree.tokenSlice(tree.nodeMainToken(arguments[0])))
        else
            null;

        try items.append(allocator, .{
            .name = tree.tokenSlice(tree.nodeMainToken(node)),
            .arguments = arguments.len,
            .literal = literal,
        });
    }

    const values = try items.toOwnedSlice(allocator);
    const ptrs = try allocator.alloc(Builtin, values.len);

    for (values, ptrs) |*value, *slot| {
        slot.* = value;
    }

    return ptrs;
}

fn viewLiteral(allocator: std.mem.Allocator, raw: []const u8) std.mem.Allocator.Error!*const layouts.Literal {
    const result = try allocator.create(layouts.Literal);

    result.* = .{ .raw = raw, .decoded = null, .invalid = false };

    if (std.mem.indexOfScalar(u8, raw, '\\') != null) {
        const decoded = std.zig.string_literal.parseAlloc(allocator, raw) catch |err| switch (err) {
            error.InvalidLiteral => {
                result.invalid = true;

                return result;
            },
            error.OutOfMemory => return error.OutOfMemory,
        };

        result.decoded = decoded;
    }

    return result;
}
