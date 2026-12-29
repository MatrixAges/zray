const std = @import("std");
const compiler = @import("compiler");

fn compileBundle(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) !compiler.zig.Bundle {
    var result = try compiler.analyzeProject(allocator, sources, .{ .entry = "main.zx" });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("unexpected IR validation diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    return compiler.zig.emitBundle(allocator, result.value.ir);
}

fn runGeneratedRunner(bundle: compiler.zig.Bundle, checks: []const u8) !void {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = checks });

    const path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .path = path },
        .argv = &.{
            "zig", "test", "--dep", "gen", "-Mroot=runner.zig",
            "--dep", "zxc_abi", "-Mgen=gen.zig", "-Mzxc_abi=types.zig",
        },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("generated runner failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.ChildProcessFailed;
    }
}

fn expectExecution(source: []const u8, checks: []const u8) !void {
    const allocator = std.testing.allocator;
    const bundle = try compileBundle(allocator, &.{.{ .path = "main.zx", .source = source }});

    defer bundle.deinit(allocator);

    try runGeneratedRunner(bundle, checks);
}

test "expression lists: arithmetic folds left, preserves item precedence and coexists with conditions" {
    try expectExecution(
        \\export type Input = bool
        \\
        \\export type Output = { a: u64, b: u64, ready: bool }
        \\
        \\export default function (in: Input): Output {
        \\    const a = (
        \\        - 10
        \\        - sub 3
        \\        - add 2
        \\        - mul 4
        \\        - div 6
        \\        - rem 4
        \\    )
        \\
        \\    const b = (
        \\        - 1
        \\        - add 2 * 3
        \\        - add 4
        \\    )
        \\
        \\    const ready = (
        \\        - in
        \\        - and true
        \\        - or false
        \\        - xor true
        \\        - nand true
        \\        - nor false
        \\    )
        \\
        \\    return { a, b, ready }
        \\}
        \\
    ,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "arithmetic and conditions" {
        \\    for ([_]bool{ false, true }) |input| {
        \\        const out = try gen.executeIn(std.testing.failing_allocator, input);
        \\
        \\        try std.testing.expectEqual(@as(u64, 2), out.a);
        \\        try std.testing.expectEqual(@as(u64, 11), out.b);
        \\        try std.testing.expectEqual(!input, out.ready);
        \\    }
        \\}
    );
}

test "expression lists: wrapping and saturating arithmetic mix with ordinary u8 arithmetic" {
    try expectExecution(
        \\export type Input = { high: u8, low: u8, zero: u8 }
        \\
        \\export type Output = {
        \\    sum: u8,
        \\    diff: u8,
        \\    product: u8,
        \\    saturated: u8
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const sum = (
        \\        - in.high
        \\        - add 1
        \\        - wrap_add 9
        \\    )
        \\
        \\    const diff = (
        \\        - in.zero
        \\        - wrap_sub 1
        \\    )
        \\
        \\    const product = (
        \\        - in.low
        \\        - wrap_mul 100
        \\    )
        \\
        \\    const saturated = (
        \\        - in.low
        \\        - sat_sub 10
        \\    )
        \\
        \\    return {
        \\        sum,
        \\        diff,
        \\        product,
        \\        saturated
        \\    }
        \\}
        \\
    ,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "u8 boundaries" {
        \\    const out = try gen.executeIn(std.testing.failing_allocator, .{ .high = 250, .low = 3, .zero = 0 });
        \\
        \\    try std.testing.expectEqual(@as(u8, 4), out.sum);
        \\    try std.testing.expectEqual(@as(u8, 255), out.diff);
        \\    try std.testing.expectEqual(@as(u8, 44), out.product);
        \\    try std.testing.expectEqual(@as(u8, 0), out.saturated);
        \\}
    );
}

test "expression lists: bitwise masks and shifts fold left" {
    try expectExecution(
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const bits = (
        \\        - in
        \\        - bit_or 0xF0
        \\        - bit_and 0x3C
        \\        - bit_xor 0x0F
        \\        - shl 2
        \\        - shr 1
        \\    )
        \\
        \\    return bits
        \\}
        \\
    ,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "bitwise order" {
        \\    const bits = try gen.executeIn(std.testing.failing_allocator, 0x0F);
        \\    try std.testing.expectEqual(@as(u32, 0x66), bits);
        \\}
    );
}

test "expression lists: coalesce selects the first present optional or fallback" {
    try expectExecution(
        \\export type Input = { first: u64?, second: u64?, fallback: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const value = (
        \\        - in.first
        \\        - coalesce in.second
        \\        - coalesce in.fallback
        \\    )
        \\
        \\    return value
        \\}
        \\
    ,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "optional chain" {
        \\    const allocator = std.testing.failing_allocator;
        \\    const first = try gen.executeIn(allocator, .{ .first = 0, .second = 2, .fallback = 3 });
        \\    const second = try gen.executeIn(allocator, .{ .first = null, .second = 2, .fallback = 3 });
        \\    const fallback = try gen.executeIn(allocator, .{ .first = null, .second = null, .fallback = 3 });
        \\
        \\    try std.testing.expectEqual(@as(u64, 0), first);
        \\    try std.testing.expectEqual(@as(u64, 2), second);
        \\    try std.testing.expectEqual(@as(u64, 3), fallback);
        \\}
    );
}

fn expectDiagnostic(comptime items: []const u8, comptime code: anytype) !void {
    const source =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const b = in\n\n" ++
        "    const x: u64 = (\n" ++
        "        - " ++ items ++ "\n" ++
        "    )\n\n" ++
        "    return x\n" ++
        "}\n";

    var result = try compiler.analyzeProject(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();
    errdefer std.debug.print("unexpected result for:\n{s}\n", .{source});

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(code, result.value.diagnostic.code);
}

test "expression lists: reject mixed connector families during parsing" {
    inline for (.{
        "in\n        - and b\n        - add b",
        "in\n        - add b\n        - bit_and b",
        "in\n        - bit_or b\n        - coalesce b",
        "in\n        - coalesce b\n        - and b",
        "in\n        - wrap_add b\n        - shl b",
    }) |items| {
        try expectDiagnostic(items, .syntax);
    }
}

test "expression lists: reject symbolic connectors during parsing" {
    inline for (.{ "+", "-", "*", "&", "|", "??" }) |symbol| {
        try expectDiagnostic("in\n        - " ++ symbol ++ " b", .syntax);
    }
}

test "expression lists: incompatible addition reports a type mismatch" {
    try expectDiagnostic("\"hello\"\n        - add 1", .type_mismatch);
}

test "expression lists: format and checkAndFormatSource agree on stable bullet indentation" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = u64
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\ const total = (
        \\ - in
        \\       - add 2 * 3
        \\   - sub 1
        \\ )
        \\ return total
        \\}
        \\
    ;

    const expected =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const total = (
        \\        - in
        \\        - add 2 * 3
        \\        - sub 1
        \\    )
        \\
        \\    return total
        \\}
        \\
    ;

    const first = try compiler.format(allocator, source, "main.zx");

    defer first.deinit(allocator);

    try std.testing.expect(first == .source);
    try std.testing.expectEqualStrings(expected, first.source);

    const second = try compiler.format(allocator, first.source, "main.zx");

    defer second.deinit(allocator);

    try std.testing.expect(second == .source);
    try std.testing.expectEqualStrings(first.source, second.source);

    const checked = try compiler.checkAndFormatSource(allocator, source, "main.zx");

    defer checked.deinit(allocator);

    try std.testing.expect(checked == .source);
    try std.testing.expectEqualStrings(expected, checked.source);
}

fn expectListStyle(comptime header: []const u8, comptime items: []const u8, expected: ?[]const u8) !void {
    const source = header ++
        "\n\nexport default function (in: Input): Output {\n" ++
        "    const value = (\n" ++ items ++ "\n    )\n\n" ++
        "    return value\n" ++
        "}\n";

    var result = try compiler.analyzeProject(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();
    errdefer std.debug.print("unexpected analysis result for:\n{s}\n", .{source});

    if (expected) |message| {
        try std.testing.expect(result.value == .diagnostic);

        const diagnostic = result.value.diagnostic;

        errdefer std.debug.print("{s}: {s}\n", .{ @tagName(diagnostic.code), diagnostic.message });

        try std.testing.expectEqual(.style, diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, diagnostic.message, message) != null);
    } else {
        try std.testing.expect(result.value == .ir);
    }
}

const numeric_header = "export type Input = u64\n\nexport type Output = u64";

test "EX-3: expression lists require two or more single-line items" {
    try expectListStyle(numeric_header, "        - in", "at least two items");
    try expectListStyle(numeric_header,
        \\        - in
        \\        - add match in {
        \\            1 => 2,
        \\            _ => 3
        \\        }
    , "must stay on one line");
}

test "EX-3: expression lists reject direct and indirect nesting" {
    try expectListStyle(numeric_header,
        \\        - in
        \\        - add (
        \\            - in
        \\            - add 1
        \\        )
    , "cannot be nested");

    try expectListStyle(numeric_header,
        \\        - in
        \\        - add in + (
        \\            - in
        \\            - add 1
        \\        )
    , "cannot be nested");
}

test "EX-3: condition and expression lists cannot contain each other" {
    const header = "export type Input = { flag: bool?, ready: bool }\n\nexport type Output = bool";

    try expectListStyle(header,
        \\        - in.flag
        \\        - coalesce (
        \\            - in.ready
        \\            - and true
        \\        )
    , "cannot be nested");

    try expectListStyle(header,
        \\        - in.ready
        \\        - and (
        \\            - in.flag
        \\            - coalesce true
        \\        )
    , "cannot be nested");
}

test "EX-3: expression lists allow long member paths through column 90" {
    const header =
        \\export type Settings = {
        \\    optional_mask: u64?,
        \\    default_permissions_mask_for_unrecognized_workspace_members: u64
        \\}
        \\
        \\export type Input = { settings: Settings }
        \\
        \\export type Output = u64
    ;

    const last = "        - coalesce in.settings.default_permissions_mask_for_unrecognized_workspace_members";

    try std.testing.expectEqual(90, last.len);
    try expectListStyle(header, "        - in.settings.optional_mask\n" ++ last, null);
    try expectListStyle(header,
        \\        - in.settings.default_permissions_mask_for_unrecognized_workspace_members
        \\        - bit_or in.settings.default_permissions_mask_for_unrecognized_workspace_members
    , null);
}

test "EX-3: expression lists reject wide items at every position in a right-folded coalesce" {
    const header =
        \\export type Settings = {
        \\    temporary_optional_permissions_mask_for_unrecognized_workspace_members: u64?,
        \\    optional_permissions_mask_for_unrecognized_workspace_members: u64?,
        \\    default_permissions_mask_for_unrecognized_workspace_visitors: u64
        \\}
        \\
        \\export type Input = { settings: Settings, first: u64?, second: u64?, fallback: u64 }
        \\
        \\export type Output = u64
    ;

    try expectListStyle(header,
        \\        - in.settings.temporary_optional_permissions_mask_for_unrecognized_workspace_members
        \\        - coalesce in.second
        \\        - coalesce in.fallback
    , "90 columns");

    try expectListStyle(header,
        \\        - in.first
        \\        - coalesce in.settings.optional_permissions_mask_for_unrecognized_workspace_members
        \\        - coalesce in.fallback
    , "90 columns");

    try expectListStyle(header,
        \\        - in.first
        \\        - coalesce in.second
        \\        - coalesce in.settings.default_permissions_mask_for_unrecognized_workspace_visitors
    , "90 columns");
}

fn expectExprSyntax(comptime header: []const u8, comptime expr: []const u8, expected: ?[]const u8) !void {
    const source = header ++
        "\n\nexport default function (in: Input): Output {\n" ++
        "    return " ++ expr ++ "\n" ++
        "}\n";

    var result = try compiler.analyzeProject(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();
    errdefer std.debug.print("unexpected analysis result for:\n{s}\n", .{source});

    if (expected) |message| {
        try std.testing.expect(result.value == .diagnostic);

        const diagnostic = result.value.diagnostic;

        errdefer std.debug.print("{s}: {s}\n", .{ @tagName(diagnostic.code), diagnostic.message });

        try std.testing.expectEqual(.syntax, diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, diagnostic.message, message) != null);
    } else {
        try std.testing.expect(result.value == .ir);
    }
}

test "CL-1: parser rejects unparenthesized &&/|| mixes and preserves ?? mix error" {
    const bool_header =
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = bool
    ;

    const mixed_logical_msg = "&& cannot be mixed with || without parentheses";

    try expectExprSyntax(bool_header, "in.a || in.b && in.c", mixed_logical_msg);
    try expectExprSyntax(bool_header, "in.a && in.b || in.c", mixed_logical_msg);
    try expectExprSyntax(bool_header,
        \\(
        \\        - in.a
        \\        - and in.a || in.b && in.c
        \\    )
    , mixed_logical_msg);

    try expectExprSyntax(bool_header, "in.a || (in.b && in.c)", null);
    try expectExprSyntax(bool_header, "(in.a && in.b) || in.c", null);
    try expectExprSyntax(bool_header,
        \\(
        \\        - in.a
        \\        - and in.b
        \\        - or in.c
        \\    )
    , null);

    const coalesce_header =
        \\export type Input = { a: bool?, b: bool, c: bool }
        \\
        \\export type Output = bool
    ;

    const mixed_coalesce_msg = "?? cannot be mixed with && or || without parentheses";

    try expectExprSyntax(coalesce_header, "in.a ?? in.b && in.c", mixed_coalesce_msg);
    try expectExprSyntax(coalesce_header, "in.a ?? in.b || in.c", mixed_coalesce_msg);
    try expectExprSyntax(coalesce_header, "in.b && in.a ?? in.c", mixed_coalesce_msg);
    try expectExprSyntax(coalesce_header, "in.b || in.a ?? in.c", mixed_coalesce_msg);
}

test "CL-1: condition items allow 31-60 columns and reject >60 columns or multiline items" {
    const header =
        \\export type Input = {
        \\    ready: bool,
        \\    mode: u64,
        \\    first_condition_flag_under_sixty_cols: bool,
        \\    second_condition_flag_under_sixty_cols: bool,
        \\    condition_flag_exceeding_sixty_columns_for_condition_list_item: bool
        \\}
        \\
        \\export type Output = bool
    ;

    try expectListStyle(header,
        \\        - in.first_condition_flag_under_sixty_cols
        \\        - and in.second_condition_flag_under_sixty_cols
    , null);

    try expectListStyle(header,
        \\        - in.ready
        \\        - and in.condition_flag_exceeding_sixty_columns_for_condition_list_item
    , "condition items must fit in 60 columns; flatten into separate named bindings");

    try expectListStyle(header,
        \\        - in.ready
        \\        - and match in.mode {
        \\            1 => true,
        \\            _ => false
        \\        }
    , "condition items must stay on one line; flatten into separate named bindings");
}
