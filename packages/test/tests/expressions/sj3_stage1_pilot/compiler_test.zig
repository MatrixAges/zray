const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const testing = std.testing;

fn compileVerified(source: []const u8) !compiler.Result {
    var sink: std.Io.Writer.Discarding = .init(&.{});

    return compiler.compileProjectVerified(testing.allocator, .{
        .io = testing.io,
        .sources = &.{.{ .path = "external.zx", .source = source }},
        .project = .{ .entry = "external.zx", .root_dir = "/project" },
        .writer = &sink.writer,
    });
}

test "scalar input and output allow a unique local buffer" {
    const result = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(2)
        \\    const first = buf.appendAssumeCapacity(in)
        \\    const both = first.appendAssumeCapacity(0)
        \\    const prefix = both.assumeCapacitySlice(1)
        \\
        \\    return prefix[0]
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "ownership-conflict") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
}

test "a retained alias prevents writing into spare capacity" {
    const result = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = { before: u8[], after: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = Array.withCapacity(in + 2)
        \\    const before = buf.appendAssumeCapacity(1)
        \\    const after = buf.appendAssumeCapacity(2)
        \\
        \\    return { before, after }
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .diagnostic);
    try testing.expectEqual(.ownership, result.diagnostic.code);
    try testing.expect(std.mem.indexOf(u8, result.diagnostic.message, "error[ownership-conflict]") != null);
}

test "trusted UTF-8 is restricted by both analyzer and lint" {
    const source =
        \\import encoding from "std:encoding"
        \\
        \\export type Input = u8[]
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return encoding.trustValidatedUtf8Slice(in)
        \\}
    ;

    const sources = [_]compiler.project.Source{.{ .path = "external.zx", .source = source }};

    var analysis = try compiler.project.analyze(testing.allocator, &sources, .{
        .entry = "external.zx",
        .root_dir = "/project",
    });

    defer analysis.deinit();

    try testing.expect(analysis.value == .diagnostic);
    try testing.expect(std.mem.indexOf(u8, analysis.value.diagnostic.message, "internal to std/src/") != null);

    inline for (.{ "external.zx", "std/src/json/internal.zx" }, .{ true, false }) |path, restricted| {
        var policy = try lint.source.analyzePolicy(testing.allocator, path, source);

        defer policy.deinit();

        try testing.expect(policy.parsed);

        for (policy.items) |item| {
            if (std.mem.startsWith(u8, item.text, "trustValidatedUtf8Slice")) {
                try testing.expect(restricted);

                break;
            }
        } else try testing.expect(!restricted);
    }
}
