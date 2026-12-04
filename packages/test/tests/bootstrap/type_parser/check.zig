const std = @import("std");
const zx = @import("zx");
const lexer = @import("lexer");
const plain = @import("plain");
const template = @import("template");
const compare = @import("tree_compare.zig");

pub fn check(source: []const u8, start: u64, depth: u64) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var reporter = zx.Reporter{};
    const actual = try plain.execute(&arena, &.{ .source = source, .start = start, .depth = depth });
    const other = try template.execute(&arena, &.{ .source = source, .start = start, .depth = depth });

    try sameOutput(actual, other);

    const lexed = lexer.lex(arena.allocator(), source, &reporter) catch |err| switch (err) {
        error.InvalidSource => {
            try std.testing.expectEqual(.Done, actual.control.phase);
            try std.testing.expectEqual(@as(usize, 0), actual.tree.nodes.len);
            try std.testing.expectEqual(@as(usize, 0), actual.frames.len);
            try sameDiagnostic(reporter.diagnostic orelse return error.MissingLexicalDiagnostic, actual.control.diagnostic);

            return;
        },
        else => return err,
    };

    try std.testing.expectEqual(.Done, actual.control.phase);
    try std.testing.expect(actual.control.index <= lexed.tokens.len);

    if (actual.control.diagnostic.message.len != 0) {
        try std.testing.expect(actual.control.diagnostic.code.len != 0);
        try std.testing.expect(actual.control.diagnostic.start <= actual.control.diagnostic.end);
        try std.testing.expect(actual.control.diagnostic.end <= source.len);
    } else {
        try std.testing.expectEqualStrings("", actual.control.diagnostic.code);
        try std.testing.expectEqualStrings("", actual.control.diagnostic.message);
        try std.testing.expectEqual(@as(u64, 0), actual.control.diagnostic.start);
        try std.testing.expectEqual(@as(u64, 0), actual.control.diagnostic.end);
        try std.testing.expectEqual(@as(usize, 0), actual.frames.len);
        try std.testing.expect(actual.control.index > start);
        try compare.validate(source, actual, actual.control.result);
    }
}

fn sameOutput(first: anytype, second: anytype) !void {
    try std.testing.expectEqualStrings(@tagName(first.control.phase), @tagName(second.control.phase));
    try std.testing.expectEqual(first.control.index, second.control.index);
    try std.testing.expectEqual(first.control.result, second.control.result);
    try std.testing.expectEqualStrings(first.control.diagnostic.code, second.control.diagnostic.code);
    try std.testing.expectEqualStrings(first.control.diagnostic.message, second.control.diagnostic.message);
    try std.testing.expectEqual(first.control.diagnostic.start, second.control.diagnostic.start);
    try std.testing.expectEqual(first.control.diagnostic.end, second.control.diagnostic.end);
    try std.testing.expectEqual(first.frames.len, second.frames.len);
    try std.testing.expectEqual(first.tree.nodes.len, second.tree.nodes.len);
    try std.testing.expectEqual(first.tree.extra_data.len, second.tree.extra_data.len);
    try std.testing.expectEqual(first.tree.fields.len, second.tree.fields.len);
}

fn sameDiagnostic(expected: zx.Diagnostic, actual: anytype) !void {
    try std.testing.expectEqualStrings(@tagName(expected.code), actual.code);
    try std.testing.expectEqualStrings(expected.message, actual.message);
    try std.testing.expectEqual(expected.span.start, actual.start);
    try std.testing.expectEqual(expected.span.end, actual.end);
}
