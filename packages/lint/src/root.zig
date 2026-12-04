const std = @import("std");
const zx = @import("zx");
pub const source = @import("source.zig");

pub const configuration = struct {
    pub const json = struct {
        pub fn format(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
            const parsed = try std.json.parseFromSlice(std.json.Value, allocator, text, .{ .allocate = .alloc_always, .parse_numbers = false });

            defer parsed.deinit();

            const formatted = try std.json.Stringify.valueAlloc(allocator, parsed.value, .{ .whitespace = .indent_4 });

            defer allocator.free(formatted);

            return std.fmt.allocPrint(allocator, "{s}\n", .{formatted});
        }
    };
};

pub fn checkReadableExpression(text: ?[]const u8, expression: anytype) ?zx.Diagnostic {
    if (comptime @typeInfo(@TypeOf(expression)) == .@"struct") return source.checkIndexedExpression(text.?, expression);

    std.debug.assert(expression.value == .string);

    return null;
}

pub const nested_rx_conditional = "nested conditional values are not allowed in RX; use If or Switch, or move the decision to ZX and use Call.fn";
