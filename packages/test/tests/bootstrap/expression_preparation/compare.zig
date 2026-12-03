const std = @import("std");
const zx = @import("zx");
const lexer = @import("lexer");
const program = @import("program");

pub fn check(source: []const u8, interpolation_count: ?usize) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const actual = try program.execute(&arena, source);

    try std.testing.expectEqualStrings(source, actual.source);
    try stream(arena.allocator(), source, 0, actual.lexical.lexed);
    if (interpolation_count) |count| try std.testing.expectEqual(count, actual.lexical.interpolations.len);

    for (actual.lexical.interpolations) |interpolation| {
        try stream(arena.allocator(), source[interpolation.span.start..interpolation.span.end], interpolation.span.start, interpolation.lexed);
    }
}

fn stream(allocator: std.mem.Allocator, source: []const u8, base: u64, actual: anytype) !void {
    var reporter = zx.Reporter{};

    const lexed = lexer.lex(allocator, source, &reporter) catch |err| switch (err) {
        error.InvalidSource => {
            try std.testing.expectEqual(@as(usize, 0), actual.tokens.len);
            try std.testing.expect(actual.diagnostic.message.len != 0);

            return;
        },
        else => return err,
    };

    try std.testing.expectEqualStrings("", actual.diagnostic.message);
    try std.testing.expectEqual(lexed.tokens.len, actual.tokens.len);

    for (lexed.tokens, actual.tokens) |expected, got| {
        try std.testing.expectEqual(base + expected.span.start, got.span.start);
        try std.testing.expectEqual(base + expected.span.end, got.span.end);
    }
}
