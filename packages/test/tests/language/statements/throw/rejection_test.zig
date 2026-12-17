const std = @import("std");
const testing = std.testing;
const compiler = @import("compiler");

fn analyze(comptime body: []const u8) !compiler.AnalysisResult {
    const source =
        \\import helper from "./helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\
    ++ body ++ "\n}\n";

    return compiler.project.analyze(testing.allocator, &.{
        .{ .path = "main.zx", .source = source },
        .{ .path = "helper.zx", .source = @embedFile("helper.zx") },
    }, .{ .entry = "main.zx", .root_dir = "/project" });
}

fn reject(comptime body: []const u8, code: @FieldType(compiler.Diagnostic, "code")) !void {
    var result = try analyze(body);

    defer result.deinit();

    try testing.expect(result.value == .diagnostic);

    const issue = result.value.diagnostic;

    if (issue.code != code) std.debug.print("{s}\n{s}\n", .{ body, issue.message });
    try testing.expectEqual(code, issue.code);
    try testing.expectEqual(@as(?usize, 0), issue.source_index);
    try testing.expect(issue.span.start < issue.span.end);
}

test "throw requires an expression" {
    try reject("    throw", .syntax);
}

test "scalar values are not errors" {
    try reject("    throw 123", .type_mismatch);
    try reject("    throw \"str\"", .type_mismatch);
    try reject("    throw true", .type_mismatch);
}

test "nullable capture must be narrowed before rethrow" {
    try reject(
        \\    const [err, _] = try helper(in)
        \\
        \\    throw err
    , .type_mismatch);
}

test "explicit null comparison narrows both the rethrow and the following return" {
    var result = try analyze(
        \\    const [err, val] = try helper(in)
        \\
        \\    if (err != null) {
        \\        throw err
        \\    }
        \\
        \\    return val
    );

    defer result.deinit();

    try testing.expect(result.value == .ir);

    const program = result.value.ir;

    try testing.expect(try compiler.validateIr(testing.allocator, program) == null);

    for (0..program.expressions.count()) |index| {
        const expression = program.expressions.at(index);

        if (expression.value != .capture) continue;

        const tuple = program.typeOf(expression.type_id).tuple;
        const errors = program.typeOf(tuple.at(0)).optional;
        const members = program.typeOf(errors).error_set;

        try testing.expectEqual(@as(usize, 2), members.len);

        for ([_][]const u8{ "Empty", "TooLarge" }) |name| {
            for (members) |member| {
                if (std.mem.eql(u8, name, member)) break;
            } else return error.MissingErrorMember;
        }

        return;
    }

    return error.MissingCapture;
}

test "throw cannot exit a loop next block" {
    try reject(
        \\    return loop(in, {
        \\        while: current => current > 0,
        \\        next: current => {
        \\            throw error.Bad
        \\        }
        \\    })
    , .unsupported);
}

test "throw cannot exit a walk step block" {
    try reject(
        \\    const result = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            if (frame.node == 0) {
        \\                throw error.Bad
        \\            }
        \\
        \\            return {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(frame.node)
        \\            }
        \\        }
        \\    })
        \\
        \\    return result.value
    , .unsupported);
}
