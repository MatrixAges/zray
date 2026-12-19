const std = @import("std");
const zx = @import("zx");
pub const source = @import("source.zig");
const format_config_json_op = zx.facade.Operation(@import("lint_cli_facade"), "FormatConfigJson", "format_config_json");

pub const configuration = struct {
    pub const json = struct {
        pub fn format(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            const res = format_config_json_op.executeCanonical(arena.allocator(), .{
                .source = text,
            }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            switch (res.status) {
                .Ok => {},
                .DuplicateField => return error.DuplicateField,
                .UnexpectedEndOfInput => return error.UnexpectedEndOfInput,
                .SyntaxError => return error.SyntaxError,
            }

            return allocator.dupe(u8, res.output);
        }
    };
};

pub fn checkReadableExpression(text: ?[]const u8, expression: anytype) ?zx.Diagnostic {
    if (comptime @typeInfo(@TypeOf(expression)) == .@"struct") return source.checkIndexedExpression(text.?, expression);

    std.debug.assert(expression.value == .string);

    return null;
}

pub const nested_rx_conditional = "nested conditional values are not allowed in RX; use If or Switch, or move the decision to ZX and use Call.fn";
