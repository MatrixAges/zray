const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn compileSingle(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    return compileProject(allocator, &.{.{ .path = "main.zx", .source = source }});
}

fn compileProject(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) ![:0]u8 {
    var result = try compiler.analyzeProject(allocator, sources, .{ .entry = "main.zx" });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected diagnostic ({s}) at {d}:{d}: {s}\n",
            .{
                @tagName(result.value.diagnostic.code),
                result.value.diagnostic.span.start,
                result.value.diagnostic.span.end,
                result.value.diagnostic.message,
            },
        );

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("unexpected IR validation diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    const code = try compiler.zig.emit(allocator, result.value.ir);
    const zcode = try allocator.allocSentinel(u8, code.len, 0);

    @memcpy(zcode, code);
    allocator.free(code);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    return zcode;
}

fn compileRx(
    allocator: std.mem.Allocator,
    rx_src: []const u8,
    sources: []const compiler.project.Source,
) ![:0]u8 {
    var parsed = try rx.parseXml(allocator, rx_src);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = sources,
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic ({s}): {s}\n", .{
            inferred.value.diagnostic.code,
            inferred.value.diagnostic.message,
        });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        defer issue.deinit();
        std.debug.print("invalid rx IR ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidRxIr;
    }

    const code = try compiler.zig.emit(allocator, contract.program);
    const zcode = try allocator.allocSentinel(u8, code.len, 0);

    @memcpy(zcode, code);
    allocator.free(code);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid rx zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    return zcode;
}

fn expectCompileError(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected_tag: ?[]const u8,
    expected_substr: []const u8,
) !void {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    switch (result.value) {
        .ir => {
            std.debug.print("expected compile error ('{s}'), but compiled cleanly:\n{s}\n", .{
                expected_substr,
                source,
            });

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (expected_tag) |tag| {
                if (!std.mem.eql(u8, @tagName(issue.code), tag)) {
                    std.debug.print("diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n", .{
                        tag,
                        @tagName(issue.code),
                        issue.message,
                    });

                    return error.TestUnexpectedDiagnosticCode;
                }
            }

            if (expected_substr.len > 0 and std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print("diagnostic message mismatch: expected '{s}', got '{s}'\n", .{
                    expected_substr,
                    issue.message,
                });

                return error.TestUnexpectedDiagnostic;
            }
        },
    }
}

fn runGeneratedRunner(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(allocator, &.{ dir_path, "runner.zig" });

    defer allocator.free(runner_path);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{ "zig", "test", runner_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{
            proc.stdout,
            proc.stderr,
            generated_code,
        });

        return error.ChildProcessFailed;
    }
}

test "char literals: escapes, u8 arithmetic, widening, exports, and template brace interpolations" {
    const allocator = std.testing.allocator;

    const source =
        \\export const exp_char: u8 = 'a'
        \\
        \\export const exp_inferred: u8 = 'Z'
        \\
        \\export type Input = u8
        \\
        \\export type Output = {
        \\    digit: u8,
        \\    plus_one: u8,
        \\    widened: u32,
        \\    mixed_add: u32,
        \\    nl: u8,
        \\    cr: u8,
        \\    tab: u8,
        \\    sq: u8,
        \\    dq: u8,
        \\    bs: u8,
        \\    hex: u8,
        \\    nul: u8,
        \\    brace_text: string,
        \\    exp: u8,
        \\    exp_inf: u8,
        \\    local_inf: u8
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const base_u32: u32 = 100
        \\    const w: u32 = 'a'
        \\    const local_inf = 'Z'
        \\    const brace_text = `${'{'}${'a'}${'}'}`
        \\
        \\    return {
        \\        digit: in - '0',
        \\        plus_one: '0' + 1,
        \\        widened: w,
        \\        mixed_add: base_u32 + '0',
        \\        nl: '\n',
        \\        cr: '\r',
        \\        tab: '\t',
        \\        sq: '\'',
        \\        dq: '\"',
        \\        bs: '\\',
        \\        hex: '\x7f',
        \\        nul: '\x00',
        \\        brace_text,
        \\        exp: exp_char,
        \\        exp_inf: exp_inferred,
        \\        local_inf
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "char literal runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), '7');
        \\    try std.testing.expectEqual(@as(u8, 7), out.digit);
        \\    try std.testing.expectEqual(@as(u8, 49), out.plus_one);
        \\    try std.testing.expectEqual(@as(u32, 97), out.widened);
        \\    try std.testing.expectEqual(@as(u32, 148), out.mixed_add);
        \\    try std.testing.expectEqual(@as(u8, 10), out.nl);
        \\    try std.testing.expectEqual(@as(u8, 13), out.cr);
        \\    try std.testing.expectEqual(@as(u8, 9), out.tab);
        \\    try std.testing.expectEqual(@as(u8, 39), out.sq);
        \\    try std.testing.expectEqual(@as(u8, 34), out.dq);
        \\    try std.testing.expectEqual(@as(u8, 92), out.bs);
        \\    try std.testing.expectEqual(@as(u8, 127), out.hex);
        \\    try std.testing.expectEqual(@as(u8, 0), out.nul);
        \\    try std.testing.expectEqualStrings("12397125", out.brace_text);
        \\    try std.testing.expectEqual(@as(u8, 97), out.exp);
        \\    try std.testing.expectEqual(@as(u8, 90), out.exp_inf);
        \\    try std.testing.expectEqual(@as(u8, 90), out.local_inf);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "string -> u8[] zero-copy coercion across call sites" {
    const allocator = std.testing.allocator;

    const helper_zx =
        \\export type Input = u8[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.length == 0 ? 0 : in[0] + in.length
        \\}
    ;

    const main_zx =
        \\import helper from "./helper"
        \\
        \\export type Input = {
        \\    cond: bool,
        \\    text: string
        \\}
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const bs: u8[] = "GET "
        \\    const crlf: u8[] = "\r\n"
        \\    const empty_bs: u8[] = ""
        \\    const as_bytes: u8[] = in.text
        \\    const opt_bytes: u8[]? = in.text
        \\    const maybe_none: u8[]? = null
        \\    const box: { data: u8[] } = { data: in.text }
        \\    const items: u8[][] = ["a", "bc"]
        \\    const typed_list: u8[][] = ["a", "bc"]
        \\    const mixed_list = [as_bytes, "bc"]
        \\    const local_txt = "GET "
        \\    const tern = in.cond ? bs : "no"
        \\    const tern_left = in.cond ? "yes" : as_bytes
        \\    const tern_right = in.cond ? as_bytes : "no"
        \\    const tern_opt_left = in.cond ? "yes" : opt_bytes
        \\    const coalesced_lit = maybe_none ?? ""
        \\    const coalesced_str = opt_bytes ?? in.text
        \\    const a = helper(bs) + helper("GET ") + helper(local_txt) + helper(crlf) + helper(empty_bs)
        \\    const b = helper(as_bytes) + helper(box.data) + items[1].length + typed_list[0].length + mixed_list[1].length + tern.length + tern_left.length + tern_right.length + (tern_opt_left ?? "").length + (opt_bytes ?? "").length + coalesced_lit.length + coalesced_str.length
        \\
        \\    if (a + b > 1000) {
        \\        return bs
        \\    }
        \\
        \\    return in.text
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "helper.zx", .source = helper_zx },
        .{ .path = "main.zx", .source = main_zx },
    });

    defer allocator.free(code);

    // Zero-copy guarantee: static byte literals and string coercion emit @as([]const u8, ...), never fromText.
    try std.testing.expect(std.mem.indexOf(u8, code, "@as([]const u8, \"GET \")") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "fromText") == null);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "byte string and coercion runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const res_false = try gen.executeIn(arena.allocator(), .{ .cond = false, .text = "hello" });
        \\    try std.testing.expectEqualStrings("hello", res_false);
        \\    const res_true = try gen.executeIn(arena.allocator(), .{ .cond = true, .text = "world" });
        \\    try std.testing.expectEqualStrings("world", res_true);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "switch case constants and inclusive range patterns across match, statement switch, and loop switch" {
    const allocator = std.testing.allocator;

    const consts_zx =
        \\export const ascii_zero: u8 = '0'
        \\
        \\export const ascii_nine: u8 = '9'
        \\
        \\export const ascii_a: u8 = 'a'
    ;

    const main_zx =
        \\import { ascii_zero, ascii_nine, ascii_a } from "./consts"
        \\
        \\export const k_four: u64 = 4
        \\
        \\export const const_match: u64 = match 5 {
        \\    0..3 => 10,
        \\    4..9 => 20,
        \\    _ => 30,
        \\}
        \\
        \\export type LoopState = { i: u64, acc: u64 }
        \\
        \\export type Input = {
        \\    b: u8,
        \\    wide: u32,
        \\    signed: i32,
        \\    n: u64
        \\}
        \\
        \\export type Output = {
        \\    matched_b: u8,
        \\    switch_wide: u64,
        \\    switch_signed: i64,
        \\    loop_acc: u64,
        \\    default_first: u64,
        \\    const_res: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const matched_b: u8 = match in.b {
        \\        ascii_zero..ascii_nine => in.b - '0',
        \\        'a'..'f' => in.b - 'a' + 10,
        \\        'A'..'F' => in.b - 'A' + 10,
        \\        '_' => 99,
        \\        _ => 255,
        \\    }
        \\
        \\    // Validate returning switch with ranges and default placed before cases.
        \\    const default_first: u64 = match in.b {
        \\        0..10 => 100,
        \\        _ => 0,
        \\    }
        \\
        \\    const switch_wide = match in.wide {
        \\        'a' => 11,
        \\        ascii_a + 2 => 22,
        \\        100..200 => 33,
        \\        _ => 44,
        \\    }
        \\
        \\    const switch_signed = match in.signed {
        \\        -10..-1 => -1,
        \\        0..0 => 0,
        \\        1..10 => 1,
        \\        _ => 99,
        \\    }
        \\
        \\    const initial: LoopState = { i: in.n, acc: 0 }
        \\
        \\    const loop_state = loop(initial, {
        \\        while: s => s.i > 0,
        \\        next: s => {
        \\            switch (s.i) {
        \\                case 1..3:
        \\                    s.acc += 10
        \\                case k_four:
        \\                    s.acc += 100
        \\                case 5..6:
        \\                    s.acc += 100
        \\                default:
        \\                    s.acc += 1
        \\            }
        \\
        \\            s.i -= 1
        \\        }
        \\    })
        \\
        \\    return {
        \\        matched_b,
        \\        switch_wide,
        \\        switch_signed,
        \\        loop_acc: loop_state.acc,
        \\        default_first,
        \\        const_res: const_match
        \\    }
        \\}
    ;

    // Dedicated test for statement switch side-effects/early return with ranges + constant cases + default-first.
    const stmt_switch_zx =
        \\export const ascii_space: u8 = ' '
        \\
        \\export const ascii_a: u8 = 'a'
        \\
        \\export type Input = { b: u8, wide: u32, signed: i32 }
        \\
        \\export type Output = i64
        \\
        \\export default function (in: Input): Output {
        \\    switch (in.b) {
        \\        default:
        \\        case '0'..'9':
        \\            return 100 + (in.b - '0')
        \\        case ascii_space:
        \\            return 200
        \\        case ascii_a + 1:
        \\            return 300
        \\    }
        \\
        \\    switch (in.wide) {
        \\        case 'Z':
        \\            return 400
        \\        case ascii_space:
        \\            return 500
        \\    }
        \\
        \\    switch (in.signed) {
        \\        case -20..-5:
        \\            return -10
        \\        case -4..0:
        \\            return -1
        \\        default:
        \\            return 999
        \\    }
        \\}
    ;

    // Also validate single evaluation of non-reusable subject expression in match & switch ranges.
    const call_subject_zx =
        \\export type SumState = { i: u64, sum: u64 }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const initial: SumState = { i: 0, sum: 0 }
        \\
        \\    const loop_state = loop(initial, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            s.sum = match in + 5 {
        \\                0..4 => 1,
        \\                5..10 => 2,
        \\                _ => 3,
        \\            }
        \\
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    switch (in * 2) {
        \\        case 0..3:
        \\            return loop_state.sum + 10
        \\        case 4..8:
        \\            return loop_state.sum + 20
        \\        default:
        \\            return loop_state.sum + 30
        \\    }
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "consts.zx", .source = consts_zx },
        .{ .path = "main.zx", .source = main_zx },
    });

    defer allocator.free(code);

    const code2 = try compileSingle(allocator, stmt_switch_zx);

    defer allocator.free(code2);

    const code3 = try compileSingle(allocator, call_subject_zx);

    defer allocator.free(code3);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "ranges and match runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const o1 = try gen.executeIn(alloc, .{ .b = 'f', .wide = 99, .signed = -5, .n = 7 });
        \\    try std.testing.expectEqual(@as(u8, 15), o1.matched_b);
        \\    try std.testing.expectEqual(@as(u64, 22), o1.switch_wide);
        \\    try std.testing.expectEqual(@as(i64, -1), o1.switch_signed);
        \\    try std.testing.expectEqual(@as(u64, 331), o1.loop_acc);
        \\    try std.testing.expectEqual(@as(u64, 20), o1.const_res);
        \\}
    ;

    const runner2 =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "stmt switch ranges and folded constants runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    try std.testing.expectEqual(@as(i64, 107), try gen.executeIn(alloc, .{ .b = '7', .wide = 1, .signed = 5 }));
        \\    try std.testing.expectEqual(@as(i64, 200), try gen.executeIn(alloc, .{ .b = ' ', .wide = 1, .signed = 5 }));
        \\    try std.testing.expectEqual(@as(i64, 300), try gen.executeIn(alloc, .{ .b = 'b', .wide = 1, .signed = 5 }));
        \\    try std.testing.expectEqual(@as(i64, 400), try gen.executeIn(alloc, .{ .b = 'z', .wide = 'Z', .signed = 5 }));
        \\    try std.testing.expectEqual(@as(i64, 500), try gen.executeIn(alloc, .{ .b = 'z', .wide = ' ', .signed = 5 }));
        \\    try std.testing.expectEqual(@as(i64, -10), try gen.executeIn(alloc, .{ .b = 'z', .wide = 999, .signed = -10 }));
        \\    try std.testing.expectEqual(@as(i64, -1), try gen.executeIn(alloc, .{ .b = 'z', .wide = 999, .signed = 0 }));
        \\    try std.testing.expectEqual(@as(i64, 999), try gen.executeIn(alloc, .{ .b = 'z', .wide = 999, .signed = 1 }));
        \\}
    ;

    const runner3 =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "non-reusable range subjects runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    try std.testing.expectEqual(@as(u64, 22), try gen.executeIn(alloc, 3));
        \\    try std.testing.expectEqual(@as(u64, 33), try gen.executeIn(alloc, 6));
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
    try runGeneratedRunner(allocator, code2, runner2);
    try runGeneratedRunner(allocator, code3, runner3);
}

test "char literals and string .bytes in RX attributes" {
    const allocator = std.testing.allocator;

    const classify_zx =
        \\export type Input = { ch: u8, bs: u8[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.ch + in.bs.length
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="classify" in={{ ch: 'a', bs: "GET ".bytes }} />
        \\
        \\    <Return value={$ctx.classify + $in} />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, main_rx, &.{
        .{ .path = "classify.zx", .source = classify_zx },
    });

    defer allocator.free(rx_code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "rx char and byte string runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    try std.testing.expectEqual(@as(u64, 106), try gen.executeIn(arena.allocator(), 5));
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, runner);
}

test "negative diagnostics for C2 literals, coercion, and range patterns" {
    const allocator = std.testing.allocator;

    // 1. Char literal errors
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8\n\nexport default function (in: Input): Output { return '' }\n", null, "empty character literal");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8\n\nexport default function (in: Input): Output { return 'ab' }\n", null, "single character");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8\n\nexport default function (in: Input): Output { return '中' }\n", null, "ASCII");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8\n\nexport default function (in: Input): Output { return '\\x80' }\n", null, "ASCII");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8\n\nexport default function (in: Input): Output { return '\\q' }\n", null, "escape");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8\n\nexport default function (in: Input): Output { return 'a }", null, "unterminated character");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8\n\nexport default function (in: Input): Output { const x = -'a'\n\n return 'a' }\n", "type_mismatch", "negation requires a signed integer or float");
    // 2. Retired byte string literal syntax rejected
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8[]\n\nexport default function (in: Input): Output { return b\"hello\" }\n", "syntax", "");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8[]\n\nexport default function (in: Input): Output { return b\"\" }\n", "syntax", "");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u8[]\n\nexport default function (in: Input): Output { const s = b\"GET \"\n\n return s }\n", "syntax", "");
    // 3. Reverse u8[] -> string coercion forbidden
    try expectCompileError(allocator, "export type Input = u8[]\n\nexport type Output = string\n\nexport default function (in: Input): Output { return in }\n", "type_mismatch", "");
    try expectCompileError(allocator, "export type Input = u8[]\n\nexport type Output = string\n\nexport default function (in: Input): Output { const s: string = in\n\n return s }\n", "type_mismatch", "");
    // 4. Range pattern errors (reversed, overlap, non-constant, non-integer, subjectless, expression-position)
    try expectCompileError(allocator, "export type Input = u8\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return match in { 'z'..'a' => 1, _ => 0 } }\n", null, "lower bound");
    try expectCompileError(allocator, "export type Input = i32\n\nexport type Output = u64\n\nexport default function (in: Input): Output { switch (in) { case -1..-5: return 1\n default: return 0 } }\n", null, "lower bound");
    try expectCompileError(allocator, "export type Input = u8\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return match in { 'a'..'f' => 1, 'd'..'z' => 2, _ => 0 } }\n", "name", "duplicate pattern");
    try expectCompileError(allocator, "export type Input = u8\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return match in { '0'..'9' => 1, '5' => 2, _ => 0 } }\n", "name", "duplicate pattern");
    try expectCompileError(allocator, "export type Input = u8\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return match in { '5' => 1, '0'..'9' => 2, _ => 0 } }\n", "name", "duplicate pattern");
    try expectCompileError(allocator, "export type Input = u8\n\nexport type Output = u64\n\nexport default function (in: Input): Output { switch (in) { case '0'..'9': return 1\n case '5': return 2\n default: return 0 } }\n", "name", "duplicate pattern");
    try expectCompileError(allocator, "export type Input = u8\n\nexport type Output = u64\n\nexport default function (in: Input): Output { switch (in) { case '5': return 1\n case '0'..'9': return 2\n default: return 0 } }\n", "name", "duplicate pattern");
    try expectCompileError(allocator, "export type Input = u8\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return match in { '0'..in => 1, _ => 0 } }\n", "type_mismatch", "compile-time integer constants");
    try expectCompileError(allocator, "export type Input = string\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return match in { 1..5 => 1, _ => 0 } }\n", "type_mismatch", "integer match subject");
    try expectCompileError(allocator, "export type Input = bool\n\nexport type Output = u64\n\nexport default function (in: Input): Output { switch (in) { case true..false: return 1 } }\n", "type_mismatch", "integer switch subject");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return match { 1..5 => 1, _ => 0 } }\n", "type_mismatch", "match subject");
    try expectCompileError(allocator, "export type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input): Output { const x = 1..5\n\n return x }\n", null, "");
}

fn expectProjectCompileError(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    expected_tag: ?[]const u8,
) !void {
    var result = try compiler.analyzeProject(allocator, sources, .{ .entry = "main.zx" });

    defer result.deinit();

    switch (result.value) {
        .ir => {
            std.debug.print("expected project compile error, but compiled cleanly\n", .{});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (expected_tag) |tag| {
                if (!std.mem.eql(u8, @tagName(issue.code), tag)) {
                    std.debug.print("diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n", .{
                        tag,
                        @tagName(issue.code),
                        issue.message,
                    });

                    return error.TestUnexpectedDiagnosticCode;
                }
            }
        },
    }
}

test "hexadecimal literals: widths, signs, floats, methods, and RX props" {
    const allocator = std.testing.allocator;

    const source =
        \\export const hex_const: u32 = 0xdead_beef
        \\
        \\export type Input = void
        \\
        \\export type Output = {
        \\    zero: u64,
        \\    upper: u8,
        \\    mixed: u8,
        \\    dead_beef: u32,
        \\    max_u64: u64,
        \\    one_e_plus: u64,
        \\    one_e: u64,
        \\    long_zero: u64,
        \\    min_i32: i32,
        \\    min_i64: i64,
        \\    flt32: f32,
        \\    flt64: f64,
        \\    is_zero: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const flt32: f32 = 0x10
        \\    const flt64: f64 = 0x100_0000
        \\
        \\    return {
        \\        zero: 0x0,
        \\        upper: 0xFF,
        \\        mixed: 0Xff,
        \\        dead_beef: hex_const,
        \\        max_u64: 0xFFFF_FFFF_FFFF_FFFF,
        \\        one_e_plus: 0x1e + 1,
        \\        one_e: 0x1e,
        \\        long_zero: 0x0000_0000_0000_0000_0001,
        \\        min_i32: -0x8000_0000,
        \\        min_i64: -0x8000_0000_0000_0000,
        \\        flt32,
        \\        flt64,
        \\        is_zero: 0xff.is_zero
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "hex literals runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), {});
        \\    try std.testing.expectEqual(@as(u64, 0), out.zero);
        \\    try std.testing.expectEqual(@as(u8, 255), out.upper);
        \\    try std.testing.expectEqual(@as(u8, 255), out.mixed);
        \\    try std.testing.expectEqual(@as(u32, 0xdead_beef), out.dead_beef);
        \\    try std.testing.expectEqual(@as(u64, 0xFFFF_FFFF_FFFF_FFFF), out.max_u64);
        \\    try std.testing.expectEqual(@as(u64, 31), out.one_e_plus);
        \\    try std.testing.expectEqual(@as(u64, 30), out.one_e);
        \\    try std.testing.expectEqual(@as(u64, 1), out.long_zero);
        \\    try std.testing.expectEqual(@as(i32, -0x8000_0000), out.min_i32);
        \\    try std.testing.expectEqual(@as(i64, -0x8000_0000_0000_0000), out.min_i64);
        \\    try std.testing.expectEqual(@as(f32, 16.0), out.flt32);
        \\    try std.testing.expectEqual(@as(f64, 16777216.0), out.flt64);
        \\    try std.testing.expect(!out.is_zero);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);

    const check_zx =
        \\export type Input = { value: u32 }
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in.value ^ 0x0000_ffff
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u32} out={u32} />
        \\
        \\    <Call fn="check" in={{ value: 0xdead_beef }} />
        \\
        \\    <Return value={$ctx.check + $in} />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, main_rx, &.{
        .{ .path = "check.zx", .source = check_zx },
    });

    defer allocator.free(rx_code);

    const rx_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "rx hex literal prop runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    try std.testing.expectEqual(@as(u32, (0xdead_beef ^ 0x0000_ffff) + 1), try gen.executeIn(arena.allocator(), 1));
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, rx_runner);
}

test "negative diagnostics for hexadecimal literals" {
    const allocator = std.testing.allocator;

    for ([_][]const u8{ "0x", "0X", "0xG", "0x.5" }) |tok| {
        const src = try std.fmt.allocPrint(allocator, "export type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer allocator.free(src);

        try expectCompileError(allocator, src, "lexical", "hexadecimal");
    }

    for ([_][]const u8{ "0x_1", "0x_", "0x0__0", "0x0_", "0_x1" }) |tok| {
        const src = try std.fmt.allocPrint(allocator, "export type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer allocator.free(src);

        try expectCompileError(allocator, src, "lexical", "digit separators");
    }

    for ([_][]const u8{ "0x1G", "0x1.5", "00x1", "10x1" }) |tok| {
        const src = try std.fmt.allocPrint(allocator, "export type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer allocator.free(src);

        try expectCompileError(allocator, src, "syntax", "");
    }

    try expectCompileError(allocator, "export type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return 0x1_0000_0000_0000_0000 }\n", "type_mismatch", "outside the supported range");
    try expectCompileError(allocator, "export type Input = void\n\nexport type Output = u8\n\nexport default function (in: Input): Output { return 0x100 }\n", "type_mismatch", "does not fit");
    try expectCompileError(allocator, "export type Input = void\n\nexport type Output = f64\n\nexport default function (in: Input): Output { return 0x1_0000_0000_0000_0001 }\n", "type_mismatch", "exactly");
}

test "top-level constant arrays: scalar tables, enums, empty, hex, folded, conditional, alias, barrel, RX, and .rodata" {
    const allocator = std.testing.allocator;

    const data_zx =
        \\export enum Color {
        \\    Red,
        \\    Green,
        \\    Blue
        \\}
        \\
        \\export const base_scale: u32 = 4
        \\
        \\export const flag_pick: bool = true
        \\
        \\export const u8_lut: u8[] = [0x00, 0x11, 0x22, 0xff]
        \\
        \\export const u16_lut: u16[] = [0x0100, 0xffff]
        \\
        \\export const u32_lut: u32[] = [1 + 2, base_scale * 4]
        \\
        \\export const u64_lut: u64[] = [0x10, 0xFFFF_FFFF_FFFF_FFFF]
        \\
        \\export const i32_lut: i32[] = [-0x8000_0000, -1, 42]
        \\
        \\export const i64_lut: i64[] = [-0x8000_0000_0000_0000, 0x7fff_ffff_ffff_ffff]
        \\
        \\export const f32_lut: f32[] = [0x10, 1.5]
        \\
        \\export const f64_lut: f64[] = [0x100_0000, -2.25]
        \\
        \\export const bool_lut: bool[] = [true, false, true]
        \\
        \\export const str_lut: string[] = ["alpha", "beta"]
        \\
        \\export const color_lut: Color[] = [Color.Red, Color.Green, Color.Blue]
        \\
        \\export const empty_u8: u8[] = []
        \\
        \\export const empty_str: string[] = []
        \\
        \\export const cond_lut: u8[] = flag_pick ? [1, 2] : [3, 4]
        \\
        \\export const match_lut: u8[] = match base_scale {
        \\    4 => [10, 20],
        \\    _ => [30, 40],
        \\}
        \\
        \\export const alias_u8: u8[] = u8_lut
    ;

    const index_zx =
        \\export {
        \\    Color,
        \\    u8_lut,
        \\    u16_lut,
        \\    u32_lut,
        \\    u64_lut,
        \\    i32_lut,
        \\    i64_lut,
        \\    f32_lut,
        \\    f64_lut,
        \\    bool_lut,
        \\    str_lut,
        \\    color_lut,
        \\    empty_u8,
        \\    empty_str,
        \\    cond_lut,
        \\    match_lut,
        \\    alias_u8
        \\} from "./data"
    ;

    const main_zx =
        \\import {
        \\    Color,
        \\    u8_lut,
        \\    u16_lut,
        \\    u32_lut,
        \\    u64_lut,
        \\    i32_lut,
        \\    i64_lut,
        \\    f32_lut,
        \\    f64_lut,
        \\    bool_lut,
        \\    str_lut,
        \\    color_lut,
        \\    empty_u8,
        \\    empty_str,
        \\    cond_lut,
        \\    match_lut,
        \\    alias_u8
        \\} from "./tables"
        \\
        \\export type Input = u8
        \\
        \\export type Output = {
        \\    b: u8,
        \\    alias_b: u8,
        \\    v16: u16,
        \\    v32: u32,
        \\    v64: u64,
        \\    vi32: i32,
        \\    vi64: i64,
        \\    vf32: f32,
        \\    vf64: f64,
        \\    vb: bool,
        \\    vs: string,
        \\    vc: bool,
        \\    empty_len: u64,
        \\    cond_v: u8,
        \\    match_v: u8
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const idx: u64 = in & 3
        \\
        \\    return {
        \\        b: u8_lut[idx],
        \\        alias_b: alias_u8[idx],
        \\        v16: u16_lut[1],
        \\        v32: u32_lut[1],
        \\        v64: u64_lut[1],
        \\        vi32: i32_lut[0],
        \\        vi64: i64_lut[0],
        \\        vf32: f32_lut[0],
        \\        vf64: f64_lut[1],
        \\        vb: bool_lut[1],
        \\        vs: str_lut[0],
        \\        vc: color_lut[2] == Color.Blue,
        \\        empty_len: empty_u8.length + empty_str.length,
        \\        cond_v: cond_lut[1],
        \\        match_v: match_lut[0]
        \\    }
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "tables/data.zx", .source = data_zx },
        .{ .path = "tables/index.zx", .source = index_zx },
        .{ .path = "main.zx", .source = main_zx },
    });

    defer allocator.free(code);

    // .rodata static slice emission with zero runtime allocation
    try std.testing.expect(std.mem.indexOf(u8, code, "[_]") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "comptime") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "ArrayList") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, "fromText") == null);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "constant arrays runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 2);
        \\    try std.testing.expectEqual(@as(u8, 0x22), out.b);
        \\    try std.testing.expectEqual(@as(u8, 0x22), out.alias_b);
        \\    try std.testing.expectEqual(@as(u16, 0xffff), out.v16);
        \\    try std.testing.expectEqual(@as(u32, 16), out.v32);
        \\    try std.testing.expectEqual(@as(u64, 0xFFFF_FFFF_FFFF_FFFF), out.v64);
        \\    try std.testing.expectEqual(@as(i32, -0x8000_0000), out.vi32);
        \\    try std.testing.expectEqual(@as(i64, -0x8000_0000_0000_0000), out.vi64);
        \\    try std.testing.expectEqual(@as(f32, 16.0), out.vf32);
        \\    try std.testing.expectEqual(@as(f64, -2.25), out.vf64);
        \\    try std.testing.expect(!out.vb);
        \\    try std.testing.expectEqualStrings("alpha", out.vs);
        \\    try std.testing.expect(out.vc);
        \\    try std.testing.expectEqual(@as(u64, 0), out.empty_len);
        \\    try std.testing.expectEqual(@as(u8, 2), out.cond_v);
        \\    try std.testing.expectEqual(@as(u8, 10), out.match_v);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);

    // RX consuming ZX helper backed by imported constant array
    const lookup_zx =
        \\import { u8_lut } from "./tables"
        \\
        \\export type Input = { idx: u8, bias: u32 }
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return u8_lut[in.idx & 3] + in.bias
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u8} out={u32} />
        \\
        \\    <Call fn="lookup" in={{ idx: $in, bias: 0x0100 }} />
        \\
        \\    <Return value={$ctx.lookup} />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, main_rx, &.{
        .{ .path = "tables/data.zx", .source = data_zx },
        .{ .path = "tables/index.zx", .source = index_zx },
        .{ .path = "lookup.zx", .source = lookup_zx },
    });

    defer allocator.free(rx_code);

    const rx_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "rx with imported constant array runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    try std.testing.expectEqual(@as(u32, 0x0100 + 0xff), try gen.executeIn(arena.allocator(), 3));
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, rx_runner);
}

test "top-level constant arrays: library publish and decode roundtrip" {
    const allocator = std.testing.allocator;

    const consts_zx =
        \\export enum Color {
        \\    Red,
        \\    Green,
        \\    Blue
        \\}
        \\
        \\export const u8_lut: u8[] = [0x01, 0x02, 0x04, 0x08]
        \\
        \\export const str_lut: string[] = ["zero", "one"]
        \\
        \\export const color_lut: Color[] = [Color.Red, Color.Blue]
        \\
        \\export const empty_lut: u8[] = []
        \\
        \\export const alias_lut: u8[] = u8_lut
    ;

    const consumer_zx =
        \\import { Color, u8_lut, str_lut, color_lut, empty_lut, alias_lut } from "sample/consts"
        \\
        \\export type Input = u64
        \\
        \\export type Output = { sum: u8, text: string, is_blue: bool, empty_len: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const idx = in & 3
        \\
        \\    return {
        \\        sum: u8_lut[idx] + alias_lut[idx],
        \\        text: str_lut[in & 1],
        \\        is_blue: color_lut[1] == Color.Blue,
        \\        empty_len: empty_lut.length
        \\    }
        \\}
    ;

    var result = block: {
        var analyzed = try compiler.project.analyze(
            allocator,
            &.{.{ .path = "consts.zx", .source = consts_zx }},
            .{ .entry = "consts.zx", .root_dir = "/lib" },
        );

        defer analyzed.deinit();

        try std.testing.expect(analyzed.value == .ir);

        var linked = try compiler.library.link(allocator, &.{.{ .name = "consts", .analysis = &analyzed }});

        defer linked.deinit();

        const bytes = try compiler.library.codec.encode(allocator, &linked);

        defer allocator.free(bytes);

        var decoded = try compiler.library.codec.decode(allocator, bytes);

        defer decoded.deinit();
        @memset(bytes, 0);

        try std.testing.expectEqual(@as(usize, 1), decoded.exports.len);
        try std.testing.expectEqual(@as(usize, 5), decoded.exports[0].constants.len);

        const pkg = compiler.project.Package{
            .specifier = "sample/consts",
            .compiled = .{ .instance = "sample@1", .artifact = "sample.zxlib", .name = "consts" },
        };

        const dep = compiler.project.compiled.Library{
            .instance = "sample@1",
            .artifact = "sample.zxlib",
            .program = decoded.program,
            .exports = decoded.exports,
            .nominal_types = decoded.nominal_types,
        };

        break :block try compiler.project.analyze(
            allocator,
            &.{.{ .path = "main.zx", .source = consumer_zx }},
            .{
                .entry = "main.zx",
                .root_dir = "/consumer",
                .packages = &.{pkg},
                .compiled_libraries = &.{dep},
            },
        );
    };

    defer result.deinit();

    try std.testing.expect(result.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, result.value.ir) == null);

    var bundle = try compiler.zig.emitModules(allocator, &result);

    defer bundle.deinit();

    try std.testing.expect(bundle.entry.source.len > 0);
}

test "negative diagnostics for top-level constant arrays" {
    const allocator = std.testing.allocator;

    // Nested arrays (non-empty and empty)
    try expectCompileError(allocator, "export const bad: u8[][] = [[1]]\n", null, "");
    try expectCompileError(allocator, "export const bad: u8[][] = []\n", null, "");
    // Struct arrays (empty and non-empty)
    try expectCompileError(allocator, "export type Pair = { a: u64 }\n\nexport const bad: Pair[] = []\n", null, "");
    try expectCompileError(allocator, "export type Pair = { a: u64 }\n\nexport const bad: Pair[] = [{ a: 1 }]\n", null, "");
    // Optional and void element arrays
    try expectCompileError(allocator, "export const bad: u8?[] = []\n", null, "");
    try expectCompileError(allocator, "export const bad: void[] = []\n", "type_mismatch", "");
    // Non-finite float item
    try expectCompileError(allocator, "export const bad: f64[] = [1.0 / 0.0]\n", null, "");

    // Non-closed expression in array
    try expectProjectCompileError(allocator, &.{
        .{ .path = "helper.zx", .source = "export type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return 1 }\n" },
        .{ .path = "main.zx", .source = "import helper from \"./helper\"\n\nexport const bad: u64[] = [helper()]\n" },
    }, null);

    // Array arithmetic
    try expectCompileError(allocator, "export const bad: u64[] = [1] + [2]\n", null, "");
    // Out-of-range item
    try expectCompileError(allocator, "export const bad: u8[] = [0x100]\n", "type_mismatch", "");

    // Immutability / ownership conflict: direct element assignment fails in frontend, and in-place append fails in codegen/uniqueness
    try expectCompileError(
        allocator,
        "export const table: u8[] = [1, 2]\n\nexport type Input = void\n\nexport type Output = u8\n\nexport default function (in: Input): Output {\n    table[0] = 9\n\n    return table[0]\n}\n",
        "ownership",
        "",
    );

    {
        const append_src =
            \\export const table: u8[] = [1, 2]
            \\
            \\export type Input = void
            \\
            \\export type Output = u8[]
            \\
            \\export default function (in: Input): Output {
            \\    return table.appendAssumeCapacity(3)
            \\}
        ;
        var append_res = try compiler.analyzeProject(
            allocator,
            &.{.{ .path = "main.zx", .source = append_src }},
            .{ .entry = "main.zx" },
        );

        defer append_res.deinit();

        try std.testing.expect(append_res.value == .ir);

        if (compiler.zig.emit(allocator, append_res.value.ir)) |emitted_code| {
            defer allocator.free(emitted_code);

            try std.testing.expect(std.mem.indexOf(u8, emitted_code, "@compileError") != null);
            try std.testing.expect(std.mem.indexOf(u8, emitted_code, "ownership-conflict") != null);
        } else |_| {}
    }
}

test "bounds check elimination for LessConst scaled index on export const table" {
    const allocator = std.testing.allocator;

    const lut_zx =
        \\export const pairs: u64[] = [0x10, 0x11, 0x20, 0x21, 0x30, 0x31, 0x40, 0x41]
    ;

    const main_zx =
        \\import { pairs } from "./lut.const"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const q = in -% 10
        \\
        \\    if (q >= 4) {
        \\        return 0
        \\    }
        \\
        \\    const table = pairs
        \\    const idx = q * 2
        \\
        \\    return table[idx] + table[idx + 1] + table[2 * q] + table[1 + idx]
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "lut.const.zx", .source = lut_zx },
        .{ .path = "main.zx", .source = main_zx },
    });

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, "zxc_standard.index") == null);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "bounds check elimination for LessConst scaled index runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(alloc, 9));
        \\    try std.testing.expectEqual(@as(u64, 66), try gen.executeIn(alloc, 10));
        \\    try std.testing.expectEqual(@as(u64, 258), try gen.executeIn(alloc, 13));
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(alloc, 14));
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);

    const unsafe_main_zx =
        \\import { pairs } from "./lut.const"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const q = in -% 10
        \\
        \\    if (q >= 5) {
        \\        return 0
        \\    }
        \\
        \\    const table = pairs
        \\    const idx = q * 2
        \\
        \\    return table[idx] + table[idx + 1] + table[2 * q] + table[1 + idx]
        \\}
    ;

    const unsafe_code = try compileProject(allocator, &.{
        .{ .path = "lut.const.zx", .source = lut_zx },
        .{ .path = "main.zx", .source = unsafe_main_zx },
    });

    defer allocator.free(unsafe_code);

    try std.testing.expect(std.mem.indexOf(u8, unsafe_code, "IndexOutOfBounds") != null);
}

test "binary and octal literals: widths, signs, floats, const arrays, methods, and RX props" {
    const allocator = std.testing.allocator;

    const source =
        \\export const bin_table: u8[] = [0b0000_0001, 0B1010_0101, 0b1111_1111]
        \\
        \\export const oct_table: u16[] = [0o0, 0o755, 0O177777]
        \\
        \\export type Input = void
        \\
        \\export type Output = {
        \\    b_zero: u64,
        \\    b_byte: u8,
        \\    b_upper: u8,
        \\    b_max_u64: u64,
        \\    b_min_i32: i32,
        \\    b_min_i64: i64,
        \\    b_long_zero: u64,
        \\    o_zero: u64,
        \\    o_mode: u16,
        \\    o_upper: u16,
        \\    o_max_u64: u64,
        \\    o_min_i32: i32,
        \\    o_min_i64: i64,
        \\    f32_bin: f32,
        \\    f32_oct_neg: f32,
        \\    f64_bin: f64,
        \\    f64_oct: f64,
        \\    b_zero_prop: bool,
        \\    o_zero_prop: bool,
        \\    tbl_sum: u32
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const f32_bin: f32 = 0b1_0000_0000_0000_0000_0000_0000
        \\    const f32_oct_neg: f32 = -0o755
        \\    const f64_bin: f64 = 0b10_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000
        \\    const f64_oct: f64 = 0o400000000000000000
        \\
        \\    return {
        \\        b_zero: 0b0,
        \\        b_byte: 0b1010_0101,
        \\        b_upper: 0B1111_0000,
        \\        b_max_u64: 0b1111_1111_1111_1111_1111_1111_1111_1111_1111_1111_1111_1111_1111_1111_1111_1111,
        \\        b_min_i32: -0b1000_0000_0000_0000_0000_0000_0000_0000,
        \\        b_min_i64: -0b1000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000,
        \\        b_long_zero: 0b0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0001,
        \\        o_zero: 0o0,
        \\        o_mode: 0o755,
        \\        o_upper: 0O06_44,
        \\        o_max_u64: 0o177777_777777_777777_7777,
        \\        o_min_i32: -0o20000000000,
        \\        o_min_i64: -0o1000000000000000000000,
        \\        f32_bin,
        \\        f32_oct_neg,
        \\        f64_bin,
        \\        f64_oct,
        \\        b_zero_prop: 0b0.is_zero,
        \\        o_zero_prop: 0o755.is_zero,
        \\        tbl_sum: bin_table[1] + oct_table[1]
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "binary and octal literals runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), {});
        \\    try std.testing.expectEqual(@as(u64, 0), out.b_zero);
        \\    try std.testing.expectEqual(@as(u8, 0b1010_0101), out.b_byte);
        \\    try std.testing.expectEqual(@as(u8, 0b1111_0000), out.b_upper);
        \\    try std.testing.expectEqual(@as(u64, std.math.maxInt(u64)), out.b_max_u64);
        \\    try std.testing.expectEqual(@as(i32, std.math.minInt(i32)), out.b_min_i32);
        \\    try std.testing.expectEqual(@as(i64, std.math.minInt(i64)), out.b_min_i64);
        \\    try std.testing.expectEqual(@as(u64, 1), out.b_long_zero);
        \\    try std.testing.expectEqual(@as(u64, 0), out.o_zero);
        \\    try std.testing.expectEqual(@as(u16, 0o755), out.o_mode);
        \\    try std.testing.expectEqual(@as(u16, 0o644), out.o_upper);
        \\    try std.testing.expectEqual(@as(u64, std.math.maxInt(u64)), out.o_max_u64);
        \\    try std.testing.expectEqual(@as(i32, std.math.minInt(i32)), out.o_min_i32);
        \\    try std.testing.expectEqual(@as(i64, std.math.minInt(i64)), out.o_min_i64);
        \\    try std.testing.expectEqual(@as(f32, 16777216.0), out.f32_bin);
        \\    try std.testing.expectEqual(@as(f32, -493.0), out.f32_oct_neg);
        \\    try std.testing.expectEqual(@as(f64, 9007199254740992.0), out.f64_bin);
        \\    try std.testing.expectEqual(@as(f64, 9007199254740992.0), out.f64_oct);
        \\    try std.testing.expect(out.b_zero_prop);
        \\    try std.testing.expect(!out.o_zero_prop);
        \\    try std.testing.expectEqual(@as(u32, 0b1010_0101 + 0o755), out.tbl_sum);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);

    const check_zx =
        \\export type Input = { mask: u8, mode: u16 }
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in.mask + in.mode
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u32} out={u32} />
        \\
        \\    <Call fn="check" in={{ mask: 0b1010_0101, mode: 0o755 }} />
        \\
        \\    <Return value={$ctx.check + $in} />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, main_rx, &.{
        .{ .path = "check.zx", .source = check_zx },
    });

    defer allocator.free(rx_code);

    const rx_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "rx binary and octal literal props runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    try std.testing.expectEqual(@as(u32, 0b1010_0101 + 0o755 + 7), try gen.executeIn(arena.allocator(), 7));
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, rx_runner);
}

test "string and char null/hex escapes: runtime values and InvalidUtf8 diagnostics" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = void
        \\
        \\export type Output = {
        \\    s_nul: string,
        \\    s_x00: string,
        \\    s_mix: string,
        \\    s_utf8: string,
        \\    s_tpl: string,
        \\    as_bytes: u8[],
        \\    ch_nul: u8
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const as_bytes: u8[] = "\x00\x41\0"
        \\
        \\    return {
        \\        s_nul: "\0",
        \\        s_x00: "\x00",
        \\        s_mix: "\x41\0\x7f",
        \\        s_utf8: "\xc3\xa9",
        \\        s_tpl: `a${"\0"}b${"\x41"}`,
        \\        as_bytes,
        \\        ch_nul: '\0'
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "string null and hex escape runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), {});
        \\    try std.testing.expectEqualSlices(u8, &.{ 0 }, out.s_nul);
        \\    try std.testing.expectEqualSlices(u8, &.{ 0 }, out.s_x00);
        \\    try std.testing.expectEqualSlices(u8, &.{ 0x41, 0, 0x7f }, out.s_mix);
        \\    try std.testing.expectEqualStrings("é", out.s_utf8);
        \\    try std.testing.expectEqualSlices(u8, &.{ 'a', 0, 'b', 'A' }, out.s_tpl);
        \\    try std.testing.expectEqualSlices(u8, &.{ 0, 'A', 0 }, out.as_bytes);
        \\    try std.testing.expectEqual(@as(u8, 0), out.ch_nul);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);

    // Invalid UTF-8 string escapes must produce clean lexical diagnostics across all callers
    for ([_][]const u8{ "\"\\x80\"", "\"\\xff\"", "\"\\xc0\\xaf\"", "\"\\xed\\xa0\\x80\"" }) |lit| {
        const expr_src = try std.fmt.allocPrint(allocator, "export type Input = void\n\nexport type Output = string\n\nexport default function (in: Input): Output {{ return {s} }}\n", .{lit});

        defer allocator.free(expr_src);

        try expectCompileError(allocator, expr_src, "lexical", "valid UTF-8");
    }

    try expectCompileError(
        allocator,
        "export type Input = { a: u64 }\n\nexport type Output = { a: u64 }\n\nexport default function (in: Input): Output { return in.pick(\"\\x80\") }\n",
        "lexical",
        "valid UTF-8",
    );

    try expectCompileError(
        allocator,
        "export type Base = { a: u64 }\n\nexport type Bad = Base.Pick(\"\\x80\")\n\nexport type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output { return 0 }\n",
        "lexical",
        "valid UTF-8",
    );

    // Reject C-octal and malformed hex string escapes
    for ([_][]const u8{ "\"\\08\"", "\"\\052\"", "\"\\x\"", "\"\\x4\"", "\"\\xG0\"", "\"\\x4G\"", "\"\\X41\"" }) |lit| {
        const bad_esc = try std.fmt.allocPrint(allocator, "export type Input = void\n\nexport type Output = string\n\nexport default function (in: Input): Output {{ return {s} }}\n", .{lit});

        defer allocator.free(bad_esc);

        try expectCompileError(allocator, bad_esc, "lexical", "unsupported string escape");
    }

    // Reject malformed / overflowing / inexact binary and octal literals
    for ([_][]const u8{ "0b", "0B", "0b2", "0b.5" }) |tok| {
        const src = try std.fmt.allocPrint(allocator, "export type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer allocator.free(src);

        try expectCompileError(allocator, src, "lexical", "binary");
    }

    for ([_][]const u8{ "0o", "0O", "0o8", "0o.5" }) |tok| {
        const src = try std.fmt.allocPrint(allocator, "export type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer allocator.free(src);

        try expectCompileError(allocator, src, "lexical", "octal");
    }

    try expectCompileError(allocator, "export type Input = void\n\nexport type Output = f32\n\nexport default function (in: Input): Output { return 0b1_0000_0000_0000_0000_0000_0001 }\n", "type_mismatch", "exactly");
    try expectCompileError(allocator, "export type Input = void\n\nexport type Output = f64\n\nexport default function (in: Input): Output { return 0o400000000000000001 }\n", "type_mismatch", "exactly");
}
