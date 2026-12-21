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

fn expectValidIr(comptime body: []const u8) !void {
    var result = try analyze(body);

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("unexpected diagnostic ({s}): {s}\n", .{
            @tagName(result.value.diagnostic.code),
            result.value.diagnostic.message,
        });
    }

    try testing.expect(result.value == .ir);
    try testing.expect(try compiler.validateIr(testing.allocator, result.value.ir) == null);
}

fn rejectFull(comptime source: []const u8, code: @FieldType(compiler.Diagnostic, "code"), expected_substr: []const u8) !void {
    var result = try compiler.project.analyze(testing.allocator, &.{
        .{ .path = "main.zx", .source = source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try testing.expect(result.value == .diagnostic);

    const issue = result.value.diagnostic;

    if (issue.code != code) std.debug.print("{s}\n{s}\n", .{ source, issue.message });
    try testing.expectEqual(code, issue.code);

    if (expected_substr.len > 0) {
        try testing.expect(std.mem.indexOf(u8, issue.message, expected_substr) != null);
    }
}

test "loop next block accepts throw and try narrowing with canonical IR" {
    try expectValidIr(
        \\    return loop(in, {
        \\        while: current => current > 0,
        \\        next: current => {
        \\            if (current == 1) {
        \\                throw error.Bad
        \\            }
        \\
        \\            current -= 1
        \\        }
        \\    })
    );

    try expectValidIr(
        \\    return loop({
        \\        i: in,
        \\        steps: 0
        \\    }, {
        \\        while: state => state.steps < 2,
        \\        next: state => {
        \\            const [err, next_val] = try helper(state.i)
        \\
        \\            if (err.is_not_null) {
        \\                throw err
        \\            }
        \\
        \\            state.i = next_val
        \\            state.steps += 1
        \\        },
        \\        return: state => state.i
        \\    })
    );
}

test "walk step block accepts guard if throw and if/else with canonical IR" {
    try expectValidIr(
        \\    const result = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            if (frame.node.is_zero) {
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
    );
}

test "expression-level throw in match, conditional, coalesce, and capacity loop validates cleanly" {
    try expectValidIr(
        \\    const from_match = match in {
        \\        0 => throw error.Zero,
        \\        _ => in
        \\    }
        \\    const left = from_match == 1 ? throw error.One : from_match
        \\    const right = left == 2 ? left : throw error.Two
        \\    const opt: u64? = right == 3 ? null : right
        \\
        \\    return opt ?? throw error.Missing
    );

    var result = try analyze(
        \\    const init_buf: u8[] = Array.withCapacity(in)
        \\
        \\    const out = loop({
        \\        i: 0,
        \\        buf: init_buf
        \\    }, {
        \\        while: state => state.i < in,
        \\        next: state => {
        \\            if (state.i == 3) {
        \\                throw error.Bad
        \\            }
        \\
        \\            state.buf = state.buf.appendAssumeCapacity(1)
        \\            state.i += 1
        \\        },
        \\        return: state => state.buf
        \\    })
        \\
        \\    return out.length
    );

    defer result.deinit();

    try testing.expect(result.value == .ir);
    try testing.expect(try compiler.validateIr(testing.allocator, result.value.ir) == null);

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(testing.allocator);

    for (result.public_functions) |item| {
        if (item.id) |fn_id| try exported.append(testing.allocator, fn_id);
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(
        testing.allocator,
        testing.allocator,
        result.value.ir,
        exported.items,
    );

    defer compiler.loop_copy.deinitWarnings(testing.allocator, conflicts);

    try testing.expectEqual(@as(usize, 0), conflicts.len);
}

test "cursor blocks still reject both statement and expression throw" {
    try rejectFull(
        \\export type Input = u64
        \\
        \\export default function (in: Input): Cursor<u64> {
        \\    if (in.is_zero) {
        \\        throw error.Bad
        \\    }
        \\
        \\    yield in
        \\}
    , .unsupported, "throw is not supported inside cursor blocks");

    try rejectFull(
        \\export type Input = u64
        \\
        \\export default function (in: Input): Cursor<u64> {
        \\    yield (in.is_positive ? in : throw error.Bad)
        \\}
    , .unsupported, "throw is not supported inside cursor blocks");

    try rejectFull(
        \\export type Input = u64
        \\
        \\export default function (in: Input): Cursor<u64> {
        \\    const total = loop(0, {
        \\        while: i => i < in,
        \\        next: i => {
        \\            if (i == 2) {
        \\                throw error.Bad
        \\            }
        \\
        \\            i += 1
        \\        }
        \\    })
        \\
        \\    yield total
        \\}
    , .unsupported, "throw is not supported inside cursor blocks");
}

test "contracts, invalid throw expressions, non-throwing callback if, and unreachable code are rejected" {
    try rejectFull(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output requires(in.is_positive ? true : throw error.Bad) {
        \\    return in
        \\}
    , .contract, "throw");

    try reject("    return in.is_positive ? in : throw 123", .type_mismatch);

    try reject(
        \\    return loop(in, {
        \\        while: current => current > 0,
        \\        next: current => {
        \\            throw error.Bad
        \\            current -= 1
        \\        }
        \\    })
    , .return_path);

    try reject(
        \\    return loop(in, {
        \\        while: current => false,
        \\        next: current => {
        \\            current += 1
        \\        },
        \\        return: current => {
        \\            if (current.is_positive) {
        \\                return current
        \\            }
        \\
        \\            return 0
        \\        }
        \\    })
    , .unsupported);
}
