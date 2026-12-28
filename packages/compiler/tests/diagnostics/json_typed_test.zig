const std = @import("std");
const compiler = @import("compiler");

fn analyzeDiagnostic(source: []const u8, expected_substr: []const u8) !void {
    var analysis = try compiler.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .diagnostic);

    if (std.mem.indexOf(u8, analysis.value.diagnostic.message, expected_substr) == null) {
        std.debug.print(
            "expected diagnostic containing '{s}', got '{s}'\n",
            .{ expected_substr, analysis.value.diagnostic.message },
        );

        return error.UnexpectedDiagnosticMessage;
    }
}

test "json.decode requires a target type annotation" {
    try analyzeDiagnostic(
        \\import json from "std:json"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const v = json.decode(in)
        \\
        \\    return 0
        \\}
    , "json.decode requires a target type annotation");
}

test "json.tryDecode requires an optional target type" {
    try analyzeDiagnostic(
        \\import json from "std:json"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const v: u64 = json.tryDecode(in)
        \\
        \\    return v
        \\}
    , "json.tryDecode requires an optional target type T?");
}

test "json.decode rejects non-string and non-byte-slice input argument" {
    try analyzeDiagnostic(
        \\import json from "std:json"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const v: u64 = json.decode(in)
        \\
        \\    return v
        \\}
    , "json.decode input argument must be string or u8[]");
}

test "json.decode rejects Map with non-string key type" {
    try analyzeDiagnostic(
        \\import json from "std:json"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m: Map<u64, string> = json.decode(in)
        \\
        \\    return m.length
        \\}
    , "Map key must be string");
}

test "json.encodePretty rejects missing value, unknown field, and non-numeric indent" {
    try analyzeDiagnostic(
        \\import json from "std:json"
        \\
        \\export type Input = u64
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return json.encodePretty({ indent: 4 })
        \\}
    , "requires a 'value' field");

    try analyzeDiagnostic(
        \\import json from "std:json"
        \\
        \\export type Input = u64
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return json.encodePretty({ value: in, extra: 1 })
        \\}
    , "json.encodePretty unknown options field");

    try analyzeDiagnostic(
        \\import json from "std:json"
        \\
        \\export type Input = u64
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return json.encodePretty({ value: in, indent: "4" })
        \\}
    , "'indent' field must have type");
}
