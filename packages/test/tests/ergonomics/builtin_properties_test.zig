const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "ergonomics_test.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected compile diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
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
        },
    }
}

fn compileZxModules(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) !compiler.zig.ModuleBundle {
    var analysis = try compiler.project.analyze(
        allocator,
        sources,
        .{ .entry = "main.zx", .root_dir = "/project" },
    );

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected module diagnostic ({s}): {s}\n", .{ @tagName(analysis.value.diagnostic.code), analysis.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    return compiler.zig.emitModules(allocator, &analysis);
}

fn expectCompileError(allocator: std.mem.Allocator, source: []const u8, expected_substr: []const u8) !void {
    const result = try compiler.compile(allocator, source, "ergonomics_neg_test.zx");

    defer result.deinit(allocator);

    switch (result) {
        .source => {
            std.debug.print("expected compile error containing '{s}', but compiled cleanly\n", .{expected_substr});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print("diagnostic mismatch: expected '{s}', got '{s}'\n", .{ expected_substr, issue.message });

                return error.TestUnexpectedDiagnostic;
            }
        },
    }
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
        std.debug.print("unexpected rx diagnostic: {s}: {s}\n", .{ inferred.value.diagnostic.path, inferred.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        std.debug.print("invalid rx IR: {s}\n", .{issue.message});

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

fn expectRxError(
    allocator: std.mem.Allocator,
    rx_src: []const u8,
    sources: []const compiler.project.Source,
    expected_substr: []const u8,
) !void {
    var parsed = try rx.parseXml(allocator, rx_src);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = sources,
    });

    defer inferred.deinit();

    switch (inferred.value) {
        .contract => {
            std.debug.print("expected RX error containing '{s}', but inferred cleanly\n", .{expected_substr});

            return error.TestExpectedRxError;
        },
        .diagnostic => |issue| {
            if (std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print("rx diagnostic mismatch: expected '{s}', got '{s}'\n", .{ expected_substr, issue.message });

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
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{ proc.stdout, proc.stderr, generated_code });

        return error.ChildProcessFailed;
    }
}

fn countOccurrences(haystack: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var index: usize = 0;

    while (std.mem.indexOfPos(u8, haystack, index, needle)) |pos| {
        count += 1;
        index = pos + needle.len;
    }

    return count;
}

test "E1: two-tuple .value and .part protocol properties and negative guards" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = { base: u64 }
        \\
        \\export type Output = {
        \\    sum: u64,
        \\    popped: u64,
        \\    len: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const arr: u64[] = []
        \\    const chained = arr.push(in.base).value.push(in.base + 5).value.push(in.base + 10).value
        \\    const pop_res = chained.pop()
        \\    const remaining = pop_res.value
        \\    const sum = remaining.reduce((acc, x) => acc + x, 0).part
        \\
        \\    return {
        \\        sum,
        \\        popped: pop_res.part ?? 0,
        \\        len: remaining.length
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "E1 runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .base = 10 });
        \\    try std.testing.expectEqual(@as(u64, 25), out.sum);
        \\    try std.testing.expectEqual(@as(u64, 20), out.popped);
        \\    try std.testing.expectEqual(@as(u64, 2), out.len);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const neg_three_value =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const tup: [u64, u64, u64] = [1, 2, 3]
        \\
        \\    return tup.value
        \\}
    ;
    const neg_three_part =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const tup: [u64, u64, u64] = [1, 2, 3]
        \\
        \\    return tup.part
        \\}
    ;
    const neg_void_part =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = []
        \\
        \\    return xs.push(1).part
        \\}
    ;

    try expectCompileError(allocator, neg_three_value, "2-tuple");
    try expectCompileError(allocator, neg_three_part, "2-tuple");
    try expectCompileError(allocator, neg_void_part, "expression type does not match its context");
}

test "E2: ordinal properties and .last(n) on lists, strings, tuples, and single evaluation" {
    const allocator = std.testing.allocator;

    const list_src =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = {
        \\    empty_all_null: bool,
        \\    ordinals_ok: bool,
        \\    dyn_last: u64,
        \\    oob_last_zero: bool,
        \\    oob_last_seven: bool,
        \\    str_first: u8,
        \\    str_last: u8,
        \\    str_dyn: u8,
        \\    str_oob: bool,
        \\    tup_sum: u64,
        \\    tup_len: u64,
        \\    tup_dyn_sum: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\
        \\    const empty_all_null = (
        \\        - empty.first.is_null
        \\        - and empty.second.is_null
        \\        - and empty.third.is_null
        \\        - and empty.fourth.is_null
        \\        - and empty.fifth.is_null
        \\        - and empty.sixth.is_null
        \\        - and empty.last.is_null
        \\        - and empty.last(0).is_null
        \\        - and empty.last(1).is_null
        \\    )
        \\
        \\    const xs: u64[] = [10, 20, 30, 40, 50, 60]
        \\
        \\    const ordinals_ok = (
        \\        - (xs.first ?? 0) == 10
        \\        - and (xs.second ?? 0) == 20
        \\        - and (xs.third ?? 0) == 30
        \\        - and (xs.fourth ?? 0) == 40
        \\        - and (xs.fifth ?? 0) == 50
        \\        - and (xs.sixth ?? 0) == 60
        \\        - and (xs.last ?? 0) == 60
        \\    )
        \\
        \\    const s = "abcdef"
        \\    const tup: [u64, u64, u64, u64, u64, u64] = [1, 2, 3, 4, 5, 6]
        \\    const low = tup.first + tup.second + tup.third
        \\    const high = tup.fourth + tup.fifth + tup.sixth + tup.last
        \\
        \\    return {
        \\        empty_all_null,
        \\        ordinals_ok,
        \\        dyn_last: xs.last(in.n) ?? 0,
        \\        oob_last_zero: xs.last(0).is_null,
        \\        oob_last_seven: xs.last(7).is_null,
        \\        str_first: s.first ?? 0,
        \\        str_last: s.last ?? 0,
        \\        str_dyn: s.last(in.n) ?? 0,
        \\        str_oob: "".first.is_null && "".last(1).is_null,
        \\        tup_sum: low + high,
        \\        tup_len: tup.length,
        \\        tup_dyn_sum: tup.last(1) + tup.last(2) + tup.last(6)
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, list_src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "E2 runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .n = 2 });
        \\    try std.testing.expect(out.empty_all_null);
        \\    try std.testing.expect(out.ordinals_ok);
        \\    try std.testing.expectEqual(@as(u64, 50), out.dyn_last);
        \\    try std.testing.expect(out.oob_last_zero);
        \\    try std.testing.expect(out.oob_last_seven);
        \\    try std.testing.expectEqual(@as(u8, 'a'), out.str_first);
        \\    try std.testing.expectEqual(@as(u8, 'f'), out.str_last);
        \\    try std.testing.expectEqual(@as(u8, 'e'), out.str_dyn);
        \\    try std.testing.expect(out.str_oob);
        \\    try std.testing.expectEqual(@as(u64, 27), out.tup_sum);
        \\    try std.testing.expectEqual(@as(u64, 6), out.tup_len);
        \\    try std.testing.expectEqual(@as(u64, 12), out.tup_dyn_sum);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    // Single-evaluation proof with cross-module loop helper calls (not inlined)
    const make_src =
        \\export type Input = { base: u64 }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const init: u64[] = []
        \\
        \\    return loop({ i: 0, xs: init }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.xs = s.xs.push(in.base + s.i).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.xs
        \\    })
        \\}
    ;
    const single_eval_src =
        \\import makeList from "./make"
        \\
        \\export type Input = { base: u64 }
        \\
        \\export type Output = { a: u64, b: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        a: makeList({ base: in.base }).second ?? 0,
        \\        b: makeList({ base: in.base + 10 }).last(2) ?? 0
        \\    }
        \\}
    ;

    var bundle = try compileZxModules(allocator, &.{
        .{ .path = "make.zx", .source = make_src },
        .{ .path = "main.zx", .source = single_eval_src },
    });

    defer bundle.deinit();

    // Slice to executeIn body only; without Scope single-eval, each property would emit 2+ calls (>=4 total).
    const start_idx = std.mem.indexOf(u8, bundle.entry.source, "pub fn executeIn(") orelse 0;
    const end_idx = std.mem.indexOfPos(u8, bundle.entry.source, start_idx, "pub fn execute(") orelse bundle.entry.source.len;
    const execute_in_body = bundle.entry.source[start_idx..end_idx];

    try std.testing.expectEqual(@as(usize, 2), countOccurrences(execute_in_body, ".callValue("));

    const neg_tup_oob =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const t: [u64, u64] = [1, 2]
        \\
        \\    return t.third
        \\}
    ;
    const neg_tup_last_zero =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const t: [u64, u64] = [1, 2]
        \\
        \\    return t.last(0)
        \\}
    ;
    const neg_tup_last_oob =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const t: [u64, u64] = [1, 2]
        \\
        \\    return t.last(3)
        \\}
    ;
    const neg_tup_last_dyn =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const t: [u64, u64] = [1, 2]
        \\
        \\    return t.last(in.n)
        \\}
    ;

    try expectCompileError(allocator, neg_tup_oob, "out of bounds");
    try expectCompileError(allocator, neg_tup_last_zero, "out of bounds");
    try expectCompileError(allocator, neg_tup_last_oob, "out of bounds");
    try expectCompileError(allocator, neg_tup_last_dyn, "positive integer literal");
}

test "E3: pick/omit supports both variadic string literals and legacy arrays" {
    const allocator = std.testing.allocator;

    const valid_src =
        \\export type Input = { a: u64, b: u64, c: u64 }
        \\
        \\export type Output = {
        \\    picked: { a: u64, b: u64 },
        \\    omitted: { a: u64, b: u64 },
        \\    all_kept: { a: u64, b: u64, c: u64 },
        \\    zero_picked: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_obj = in.pick()
        \\
        \\    return {
        \\        picked: in.pick("a", "b"),
        \\        omitted: in.omit("c"),
        \\        all_kept: in.omit(),
        \\        zero_picked: empty_obj.a == empty_obj.a ? 0 : 1
        \\    }
        \\}
    ;
    _ = valid_src;

    const clean_src =
        \\export type Input = { a: u64, b: u64, c: u64 }
        \\
        \\export type Output = {
        \\    picked: { a: u64, b: u64 },
        \\    omitted: { a: u64, b: u64 },
        \\    all_kept: { a: u64, b: u64, c: u64 }
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_obj = in.pick()
        \\    const kept = in.omit()
        \\
        \\    return {
        \\        picked: in.pick("a", "b"),
        \\        omitted: in.omit("c"),
        \\        all_kept: kept
        \\    }
        \\}
    ;
    const code = try compileZx(allocator, clean_src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "E3 runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .a = 1, .b = 2, .c = 3 });
        \\    try std.testing.expectEqual(@as(u64, 1), out.picked.a);
        \\    try std.testing.expectEqual(@as(u64, 2), out.picked.b);
        \\    try std.testing.expectEqual(@as(u64, 1), out.omitted.a);
        \\    try std.testing.expectEqual(@as(u64, 2), out.omitted.b);
        \\    try std.testing.expectEqual(@as(u64, 3), out.all_kept.c);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const neg_dup =
        \\export type Input = { a: u64 }
        \\
        \\export type Output = { a: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return in.pick("a", "a")
        \\}
    ;
    const neg_unknown =
        \\export type Input = { a: u64 }
        \\
        \\export type Output = { a: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return in.pick("z")
        \\}
    ;
    const neg_non_lit =
        \\export type Input = { a: u64 }
        \\
        \\export type Output = { a: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return in.pick(1)
        \\}
    ;
    const neg_legacy_pick =
        \\export type Input = { a: u64, b: u64 }
        \\
        \\export type Output = { a: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return in.pick(["a"])
        \\}
    ;
    const neg_legacy_omit =
        \\export type Input = { a: u64, b: u64 }
        \\
        \\export type Output = { a: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return in.omit(["b"])
        \\}
    ;

    try expectCompileError(allocator, neg_dup, "duplicate");
    try expectCompileError(allocator, neg_unknown, "unknown");
    try expectCompileError(allocator, neg_non_lit, "string literal");
    try expectCompileError(allocator, neg_legacy_pick, "string literal");
    try expectCompileError(allocator, neg_legacy_omit, "string literal");
}

test "E4: optional narrowing, defaults, user field shadowing, numeric, bytes, sequences, and type constants" {
    const allocator = std.testing.allocator;

    const narrow_src =
        \\export type Input = { x: u64?, y: u64? }
        \\
        \\export type Output = { a: u64, b: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const x = in.x
        \\    const y = in.y
        \\    const a: u64 = x.is_not_null ? x + 1 : 0
        \\    const b: u64 = !y.is_null ? y + 2 : 0
        \\
        \\    return { a, b }
        \\}
    ;

    const narrow_if_src =
        \\export type Input = { x: u64? }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x = in.x
        \\
        \\    if (x.is_not_null) {
        \\        return x + 10
        \\    }
        \\
        \\    return 0
        \\}
    ;

    const narrow_code = try compileZx(allocator, narrow_src);

    defer allocator.free(narrow_code);

    const narrow_if_code = try compileZx(allocator, narrow_if_src);

    defer allocator.free(narrow_if_code);

    const narrow_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "E4 narrow ternary" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const some_res = try gen.executeIn(arena.allocator(), .{ .x = 5, .y = 6 });
        \\    try std.testing.expectEqual(@as(u64, 6), some_res.a);
        \\    try std.testing.expectEqual(@as(u64, 8), some_res.b);
        \\    const null_res = try gen.executeIn(arena.allocator(), .{ .x = null, .y = null });
        \\    try std.testing.expectEqual(@as(u64, 0), null_res.a);
        \\    try std.testing.expectEqual(@as(u64, 0), null_res.b);
        \\}
    ;

    try runGeneratedRunner(allocator, narrow_code, narrow_runner);

    const narrow_if_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "E4 narrow if" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    try std.testing.expectEqual(@as(u64, 15), try gen.executeIn(arena.allocator(), .{ .x = 5 }));
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(arena.allocator(), .{ .x = null }));
        \\}
    ;

    try runGeneratedRunner(allocator, narrow_if_code, narrow_if_runner);

    const zx_src =
        \\export enum Color { Red, Green, Blue }
        \\
        \\export enum WithCount { One, count, Two }
        \\
        \\export type UserObj = { is_null: bool }
        \\
        \\export type Input = {
        \\    opt: u64?,
        \\    sopt: string?,
        \\    lopt: u64[]?,
        \\    bopt: bool?,
        \\    neg_num: i64,
        \\    flt: f64,
        \\    byte: u8,
        \\    flag: bool,
        \\    xs: u64[],
        \\    txt: string
        \\}
        \\
        \\export type Output = {
        \\    defaults_ok: bool,
        \\    shadow_ok: bool,
        \\    num_ok: bool,
        \\    nan_ok: bool,
        \\    sign_i: i32,
        \\    sign_f: f64,
        \\    byte_ok: bool,
        \\    to_lower: u8,
        \\    to_upper: u8,
        \\    bool_not: bool,
        \\    seq_ok: bool,
        \\    tail_len: u64,
        \\    init_len: u64,
        \\    last_idx: u64,
        \\    map_set_ok: bool,
        \\    consts_ok: bool,
        \\    i32_min_val: i32,
        \\    enum_cnt: u64,
        \\    shadow_member_ok: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const u: UserObj = { is_null: true }
        \\    const f_zero: f64? = null
        \\
        \\    const defaults_ok = (
        \\        - in.opt.or_zero == 0
        \\        - and f_zero.or_zero == 0.0
        \\        - and in.sopt.or_empty == ""
        \\        - and in.lopt.or_empty.is_empty
        \\        - and !in.bopt.or_false
        \\        - and in.bopt.or_true
        \\    )
        \\
        \\    const three_odd: i32 = -3
        \\    const zero_i: i64 = 0
        \\
        \\    const num_ok = (
        \\        - zero_i.is_zero
        \\        - and in.neg_num.is_not_zero
        \\        - and (!in.neg_num.is_positive)
        \\        - and in.neg_num.is_negative
        \\        - and (!in.neg_num.is_non_negative)
        \\        - and in.neg_num.is_non_positive
        \\        - and three_odd.is_odd
        \\        - and (!three_odd.is_even)
        \\        - and (4).is_even
        \\    )
        \\
        \\    const nan_v: f64 = 0.0 / 0.0
        \\
        \\    const nan_ok = (
        \\        - nan_v.is_nan
        \\        - and !nan_v.is_not_nan
        \\        - and in.flt.is_not_nan
        \\        - and in.flt.is_positive
        \\    )
        \\
        \\    const b_hex: u8 = 102
        \\    const b_ws: u8 = 32
        \\    const ascii_zero: u8 = 48
        \\
        \\    const byte_ok = (
        \\        - in.byte.is_ascii
        \\        - and b_hex.is_hex_digit
        \\        - and b_hex.is_alpha
        \\        - and b_hex.is_alnum
        \\        - and b_hex.is_lower
        \\        - and !b_hex.is_upper
        \\        - and !b_hex.is_digit
        \\        - and b_ws.is_whitespace
        \\        - and ascii_zero.is_digit
        \\    )
        \\
        \\    const m0: Map<string, u64> = Map.empty()
        \\    const s0: Set<u64> = Set.empty()
        \\    const m = m0.set("a", 1).value
        \\    const s = s0.add(7).value
        \\    const empty_map: Map<string, u64> = Map.empty()
        \\    const empty_set: Set<u64> = Set.empty()
        \\
        \\    const map_set_ok = (
        \\        - m.is_not_empty
        \\        - and !m.is_empty
        \\        - and empty_map.is_empty
        \\        - and s.is_not_empty
        \\        - and empty_set.is_empty
        \\    )
        \\
        \\    const empty_list: u64[] = []
        \\    const single_list: u64[] = [9]
        \\
        \\    const seq_ok = (
        \\        - empty_list.is_empty
        \\        - and !empty_list.is_not_empty
        \\        - and in.xs.is_not_empty
        \\        - and single_list.is_single
        \\        - and !in.xs.is_single
        \\        - and empty_list.tail.is_empty
        \\        - and empty_list.init.is_empty
        \\        - and "".tail.is_empty
        \\        - and "".init.is_empty
        \\        - and in.txt.tail == "bc"
        \\        - and in.txt.init == "ab"
        \\    )
        \\
        \\    const consts_ok = (
        \\        - u8.min == 0
        \\        - and u8.max == 255
        \\        - and u8.bit_width == 8
        \\        - and u8.byte_size == 1
        \\        - and u16.max == 65535
        \\        - and u32.max == 4294967295
        \\        - and i32.max == 2147483647
        \\        - and i64.min < 0
        \\        - and i64.max > 0
        \\        - and f32.bit_width == 32
        \\        - and f32.byte_size == 4
        \\        - and f64.bit_width == 64
        \\        - and f64.byte_size == 8
        \\    )
        \\
        \\    const upper_a: u8 = 65
        \\    const lower_a: u8 = 97
        \\
        \\    return {
        \\        defaults_ok,
        \\        shadow_ok: u.is_null,
        \\        num_ok,
        \\        nan_ok,
        \\        sign_i: in.neg_num.sign,
        \\        sign_f: (-5.5).sign,
        \\        byte_ok,
        \\        to_lower: upper_a.to_lower,
        \\        to_upper: lower_a.to_upper,
        \\        bool_not: in.flag.not,
        \\        seq_ok,
        \\        tail_len: in.xs.tail.length,
        \\        init_len: in.xs.init.length,
        \\        last_idx: in.xs.last_index ?? 99,
        \\        map_set_ok,
        \\        consts_ok,
        \\        i32_min_val: i32.min,
        \\        enum_cnt: Color.count,
        \\        shadow_member_ok: WithCount.count == WithCount.count
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "E4 runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const xs = [_]u64{ 10, 20, 30 };
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .opt = null,
        \\        .sopt = null,
        \\        .lopt = null,
        \\        .bopt = null,
        \\        .neg_num = -42,
        \\        .flt = 2.5,
        \\        .byte = 'A',
        \\        .flag = true,
        \\        .xs = &xs,
        \\        .txt = "abc",
        \\    });
        \\    try std.testing.expect(out.defaults_ok);
        \\    try std.testing.expect(out.shadow_ok);
        \\    try std.testing.expect(out.num_ok);
        \\    try std.testing.expect(out.nan_ok);
        \\    try std.testing.expectEqual(@as(i32, -1), out.sign_i);
        \\    try std.testing.expectEqual(@as(f64, -1.0), out.sign_f);
        \\    try std.testing.expect(out.byte_ok);
        \\    try std.testing.expectEqual(@as(u8, 'a'), out.to_lower);
        \\    try std.testing.expectEqual(@as(u8, 'A'), out.to_upper);
        \\    try std.testing.expect(!out.bool_not);
        \\    try std.testing.expect(out.seq_ok);
        \\    try std.testing.expectEqual(@as(u64, 2), out.tail_len);
        \\    try std.testing.expectEqual(@as(u64, 2), out.init_len);
        \\    try std.testing.expectEqual(@as(u64, 2), out.last_idx);
        \\    try std.testing.expect(out.map_set_ok);
        \\    try std.testing.expect(out.consts_ok);
        \\    try std.testing.expectEqual(@as(i32, -2147483648), out.i32_min_val);
        \\    try std.testing.expectEqual(@as(u64, 3), out.enum_cnt);
        \\    try std.testing.expect(out.shadow_member_ok);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const neg_non_opt =
        \\export type Input = { x: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.x.is_null
        \\}
    ;
    const neg_obj_non_opt =
        \\export type Input = { x: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.is_not_null
        \\}
    ;
    const neg_unsigned_neg =
        \\export type Input = { x: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.x.is_negative
        \\}
    ;
    const neg_unsigned_sign =
        \\export type Input = { x: u64 }
        \\
        \\export type Output = i32
        \\
        \\export default function (in: Input): Output {
        \\    return in.x.sign
        \\}
    ;
    const neg_str_or_zero =
        \\export type Input = { s: string? }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return in.s.or_zero
        \\}
    ;
    const neg_type_const =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return u8.nope
        \\}
    ;

    try expectCompileError(allocator, neg_non_opt, "optional type");
    try expectCompileError(allocator, neg_obj_non_opt, "optional type");
    try expectCompileError(allocator, neg_unsigned_neg, "signed integer or float");
    try expectCompileError(allocator, neg_unsigned_sign, "signed integer or float");
    try expectCompileError(allocator, neg_str_or_zero, "optional numeric type");
    try expectCompileError(allocator, neg_type_const, "unknown type constant");
}

test "RX: <If> .is_null/.is_not_null narrowing, variadic pick/omit, builtin properties, and type constants" {
    const allocator = std.testing.allocator;

    const types_src =
        \\export enum Color { Red, Green, Blue }
        \\
        \\export type Req = {
        \\    user: u64?,
        \\    alt: u64?,
        \\    items: u64[],
        \\    pair: [u64, bool],
        \\    drop: u64
        \\}
        \\
        \\export type Res = {
        \\    narrowed: u64,
        \\    alt_narrowed: u64,
        \\    has_items: bool,
        \\    first_item: u64,
        \\    pair_v: u64,
        \\    pair_p: bool,
        \\    max_u8: u8,
        \\    colors: u64
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={T.Res} />
        \\
        \\    <If on={$in.user.is_not_null && !$in.alt.is_null}>
        \\        <Return
        \\            value={{
        \\                narrowed: $in.user + 1,
        \\                alt_narrowed: $in.alt + 2,
        \\                has_items: $in.items.is_not_empty,
        \\                first_item: $in.items.first.or_zero,
        \\                pair_v: $in.pair.value,
        \\                pair_p: $in.pair.part,
        \\                max_u8: u8.max,
        \\                colors: T.Color.count
        \\            }}
        \\        />
        \\    </If>
        \\
        \\    <Return
        \\        value={{
        \\            narrowed: 0,
        \\            alt_narrowed: 0,
        \\            has_items: $in.items.is_not_empty,
        \\            first_item: $in.items.first.or_zero,
        \\            pair_v: $in.pair.value,
        \\            pair_p: $in.pair.part,
        \\            max_u8: u8.max,
        \\            colors: T.Color.count
        \\        }}
        \\    />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, main_rx, &.{.{ .path = "types.zx", .source = types_src }});

    defer allocator.free(rx_code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "RX runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const items = [_]u64{ 77, 88 };
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .user = 41,
        \\        .alt = 8,
        \\        .items = &items,
        \\        .pair = .{ 5, true },
        \\        .drop = 999,
        \\    });
        \\    try std.testing.expectEqual(@as(u64, 42), out.narrowed);
        \\    try std.testing.expectEqual(@as(u64, 10), out.alt_narrowed);
        \\    try std.testing.expect(out.has_items);
        \\    try std.testing.expectEqual(@as(u64, 77), out.first_item);
        \\    try std.testing.expectEqual(@as(u64, 5), out.pair_v);
        \\    try std.testing.expect(out.pair_p);
        \\    try std.testing.expectEqual(@as(u8, 255), out.max_u8);
        \\    try std.testing.expectEqual(@as(u64, 3), out.colors);
        \\
        \\    const empty = [_]u64{};
        \\    const fallback = try gen.executeIn(arena.allocator(), .{
        \\        .user = null,
        \\        .alt = 8,
        \\        .items = &empty,
        \\        .pair = .{ 9, false },
        \\        .drop = 0,
        \\    });
        \\    try std.testing.expectEqual(@as(u64, 0), fallback.narrowed);
        \\    try std.testing.expect(!fallback.has_items);
        \\    try std.testing.expectEqual(@as(u64, 0), fallback.first_item);
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, runner_code);

    // Also verify variadic pick and omit in RX
    const sel_rx =
        \\<Module>
        \\    <Args in={{ a: u64, b: u64, c: u64 }} out={{ a: u64, b: u64 }} />
        \\
        \\    <Return value={$in.omit("c").pick("a", "b")} />
        \\</Module>
    ;

    const sel_code = try compileRx(allocator, sel_rx, &.{});

    defer allocator.free(sel_code);

    const sel_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "RX selection runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .a = 11, .b = 22, .c = 33 });
        \\    try std.testing.expectEqual(@as(u64, 11), out.a);
        \\    try std.testing.expectEqual(@as(u64, 22), out.b);
        \\}
    ;

    try runGeneratedRunner(allocator, sel_code, sel_runner);

    // Negative RX checks
    const rx_neg_non_opt =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={bool} />
        \\
        \\    <Return value={$in.drop.is_null} />
        \\</Module>
    ;
    const rx_neg_tup_oob =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={u64} />
        \\
        \\    <Return value={$in.pair.third} />
        \\</Module>
    ;

    const rx_neg_legacy_pick =
        \\<Module>
        \\    <Args in={{ a: u64, b: u64 }} out={{ a: u64 }} />
        \\
        \\    <Return value={$in.pick(["a"])} />
        \\</Module>
    ;

    try expectRxError(allocator, rx_neg_non_opt, &.{.{ .path = "types.zx", .source = types_src }}, "optional type");
    try expectRxError(allocator, rx_neg_tup_oob, &.{.{ .path = "types.zx", .source = types_src }}, "out of bounds");
    try expectRxError(allocator, rx_neg_legacy_pick, &.{}, "string literal");
}

test "Wave B: integer, bool, and float builtin unary properties, boundaries, and single-eval" {
    const allocator = std.testing.allocator;

    const int_bool_src =
        \\export type Input = {
        \\    b: u8,
        \\    s: u16,
        \\    u: u32,
        \\    w: u64,
        \\    si: i32,
        \\    sw: i64,
        \\    flag: bool
        \\}
        \\
        \\export type Output = {
        \\    to_f64_u: f64,
        \\    to_f64_i: f64,
        \\    try_u8?: u8,
        \\    try_u16?: u16,
        \\    try_u32?: u32,
        \\    abs_i32: u32,
        \\    abs_i64: u64,
        \\    clz_u8: u8,
        \\    ctz_u32: u8,
        \\    pop_u64: u8,
        \\    swap_u16: u16,
        \\    swap_u32: u32,
        \\    swap_u64: u64,
        \\    pow2: bool,
        \\    bool_u8: u8,
        \\    bool_u64: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        to_f64_u: in.u.to_f64,
        \\        to_f64_i: in.si.to_f64,
        \\        try_u8: in.w.try_u8,
        \\        try_u16: in.si.try_u16,
        \\        try_u32: in.sw.try_u32,
        \\        abs_i32: in.si.abs,
        \\        abs_i64: in.sw.abs,
        \\        clz_u8: in.b.leading_zeros,
        \\        ctz_u32: in.u.trailing_zeros,
        \\        pop_u64: in.w.ones_count,
        \\        swap_u16: in.s.byte_swap,
        \\        swap_u32: in.u.byte_swap,
        \\        swap_u64: in.w.byte_swap,
        \\        pow2: in.w.is_power_of_two,
        \\        bool_u8: in.flag.to_u8,
        \\        bool_u64: in.flag.to_u64
        \\    }
        \\}
    ;

    const int_bool_code = try compileZx(allocator, int_bool_src);

    defer allocator.free(int_bool_code);

    const int_bool_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "Wave B int/bool runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out1 = try gen.executeIn(arena.allocator(), .{
        \\        .b = 0b0001_0000,
        \\        .s = 0x1234,
        \\        .u = 0x12345678,
        \\        .w = 64,
        \\        .si = std.math.minInt(i32),
        \\        .sw = std.math.minInt(i64),
        \\        .flag = true,
        \\    });
        \\    try std.testing.expectEqual(@as(f64, @floatFromInt(@as(u32, 0x12345678))), out1.to_f64_u);
        \\    try std.testing.expectEqual(@as(f64, @floatFromInt(std.math.minInt(i32))), out1.to_f64_i);
        \\    try std.testing.expectEqual(@as(?u8, 64), out1.try_u8);
        \\    try std.testing.expectEqual(@as(?u16, null), out1.try_u16);
        \\    try std.testing.expectEqual(@as(?u32, null), out1.try_u32);
        \\    try std.testing.expectEqual(@as(u32, 2147483648), out1.abs_i32);
        \\    try std.testing.expectEqual(@as(u64, 9223372036854775808), out1.abs_i64);
        \\    try std.testing.expectEqual(@as(u8, 3), out1.clz_u8);
        \\    try std.testing.expectEqual(@as(u8, 3), out1.ctz_u32);
        \\    try std.testing.expectEqual(@as(u8, 1), out1.pop_u64);
        \\    try std.testing.expectEqual(@as(u16, 0x3412), out1.swap_u16);
        \\    try std.testing.expectEqual(@as(u32, 0x78563412), out1.swap_u32);
        \\    try std.testing.expectEqual(@byteSwap(@as(u64, 64)), out1.swap_u64);
        \\    try std.testing.expect(out1.pow2);
        \\    try std.testing.expectEqual(@as(u8, 1), out1.bool_u8);
        \\    try std.testing.expectEqual(@as(u64, 1), out1.bool_u64);
        \\
        \\    const out2 = try gen.executeIn(arena.allocator(), .{
        \\        .b = 0,
        \\        .s = 0,
        \\        .u = 0,
        \\        .w = 0,
        \\        .si = 42,
        \\        .sw = 12345,
        \\        .flag = false,
        \\    });
        \\    try std.testing.expect(!out2.pow2);
        \\    try std.testing.expectEqual(@as(?u8, 0), out2.try_u8);
        \\    try std.testing.expectEqual(@as(?u16, 42), out2.try_u16);
        \\    try std.testing.expectEqual(@as(?u32, 12345), out2.try_u32);
        \\    try std.testing.expectEqual(@as(u8, 0), out2.bool_u8);
        \\    try std.testing.expectEqual(@as(u64, 0), out2.bool_u64);
        \\
        \\    const out3 = try gen.executeIn(arena.allocator(), .{
        \\        .b = 255,
        \\        .s = 65535,
        \\        .u = 3,
        \\        .w = std.math.maxInt(u64),
        \\        .si = -1,
        \\        .sw = std.math.maxInt(i64),
        \\        .flag = false,
        \\    });
        \\    try std.testing.expectEqual(@as(?u8, null), out3.try_u8);
        \\    try std.testing.expectEqual(@as(?u32, null), out3.try_u32);
        \\    try std.testing.expectEqual(@as(u8, 64), out3.pop_u64);
        \\    try std.testing.expect(!out3.pow2);
        \\}
    ;

    try runGeneratedRunner(allocator, int_bool_code, int_bool_runner);

    const float_src =
        \\export type Input = { f32v: f32, f64v: f64 }
        \\
        \\export type Output = {
        \\    fin: bool,
        \\    inf: bool,
        \\    is_int: bool,
        \\    abs_v: f64,
        \\    fl: f64,
        \\    ce: f64,
        \\    ro: f64,
        \\    tr: f64,
        \\    fr: f64,
        \\    sq: f64,
        \\    widen32: f64,
        \\    narrow64: f32,
        \\    bits32: u32,
        \\    bits64: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        fin: in.f64v.is_finite,
        \\        inf: in.f64v.is_infinite,
        \\        is_int: in.f64v.is_integer,
        \\        abs_v: in.f64v.abs,
        \\        fl: in.f64v.floor,
        \\        ce: in.f64v.ceil,
        \\        ro: in.f64v.round,
        \\        tr: in.f64v.trunc,
        \\        fr: in.f64v.fract,
        \\        sq: in.f64v.abs.sqrt,
        \\        widen32: in.f32v.to_f64,
        \\        narrow64: in.f64v.to_f32,
        \\        bits32: in.f32v.bits,
        \\        bits64: in.f64v.bits
        \\    }
        \\}
    ;

    const float_code = try compileZx(allocator, float_src);

    defer allocator.free(float_code);

    const float_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "Wave B float runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out1 = try gen.executeIn(arena.allocator(), .{ .f32v = 1.5, .f64v = -2.25 });
        \\    try std.testing.expect(out1.fin);
        \\    try std.testing.expect(!out1.inf);
        \\    try std.testing.expect(!out1.is_int);
        \\    try std.testing.expectEqual(@as(f64, 2.25), out1.abs_v);
        \\    try std.testing.expectEqual(@as(f64, -3.0), out1.fl);
        \\    try std.testing.expectEqual(@as(f64, -2.0), out1.ce);
        \\    try std.testing.expectEqual(@as(f64, -2.0), out1.ro);
        \\    try std.testing.expectEqual(@as(f64, -2.0), out1.tr);
        \\    try std.testing.expectEqual(@as(f64, -0.25), out1.fr);
        \\    try std.testing.expectEqual(@as(f64, 1.5), out1.sq);
        \\    try std.testing.expectEqual(@as(f64, 1.5), out1.widen32);
        \\    try std.testing.expectEqual(@as(f32, -2.25), out1.narrow64);
        \\    try std.testing.expectEqual(@as(u32, @bitCast(@as(f32, 1.5))), out1.bits32);
        \\    try std.testing.expectEqual(@as(u64, @bitCast(@as(f64, -2.25))), out1.bits64);
        \\
        \\    const out_int = try gen.executeIn(arena.allocator(), .{ .f32v = 0.0, .f64v = 4.0 });
        \\    try std.testing.expect(out_int.is_int);
        \\    try std.testing.expectEqual(@as(f64, 0.0), out_int.fr);
        \\
        \\    const out_inf = try gen.executeIn(arena.allocator(), .{ .f32v = 0.0, .f64v = std.math.inf(f64) });
        \\    try std.testing.expect(!out_inf.fin);
        \\    try std.testing.expect(out_inf.inf);
        \\    try std.testing.expect(!out_inf.is_int);
        \\
        \\    const out_nan = try gen.executeIn(arena.allocator(), .{ .f32v = 0.0, .f64v = std.math.nan(f64) });
        \\    try std.testing.expect(!out_nan.fin);
        \\    try std.testing.expect(!out_nan.inf);
        \\    try std.testing.expect(!out_nan.is_int);
        \\}
    ;

    try runGeneratedRunner(allocator, float_code, float_runner);

    // Verify .is_integer and .fract evaluate non-trivial calls once (via non-inlined f64[] helper or IR/Zig check)
    const make_f_src =
        \\export type Input = { step: u64 }
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: 0.25 }, {
        \\        while: s => s.i < in.step,
        \\        next: s => {
        \\            s.acc += 1.0
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;
    const single_eval_f_src =
        \\import makeFloat from "./make"
        \\
        \\export type Input = { step: u64 }
        \\
        \\export type Output = { whole: bool, rem: f64 }
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        whole: makeFloat({ step: in.step }).is_integer,
        \\        rem: makeFloat({ step: in.step }).fract
        \\    }
        \\}
    ;

    var bundle = try compileZxModules(allocator, &.{
        .{ .path = "make.zx", .source = make_f_src },
        .{ .path = "main.zx", .source = single_eval_f_src },
    });

    defer bundle.deinit();

    const start_idx = std.mem.indexOf(u8, bundle.entry.source, "pub fn executeIn(") orelse 0;
    const end_idx = std.mem.indexOfPos(u8, bundle.entry.source, start_idx, "pub fn execute(") orelse bundle.entry.source.len;
    const execute_in_body = bundle.entry.source[start_idx..end_idx];
    const direct_calls = countOccurrences(execute_in_body, ".executeIn(");
    const wrapped_calls = countOccurrences(execute_in_body, ".callValue(");
    const module_calls = countOccurrences(execute_in_body, ").call(");
    const scalar_loops = countOccurrences(execute_in_body, "while (");

    if (direct_calls + wrapped_calls + module_calls != 2 and scalar_loops != 2) {
        std.debug.print("unexpected single-eval body:\n{s}\n", .{execute_in_body});

        return error.TestExpectedEqual;
    }
}

test "Wave B: string bytes/trim/blank, enum/union/error metadata, and negative type guards" {
    const allocator = std.testing.allocator;
    const fail_decl = "export declare function checkVal(flag: bool): u64 throws { EmptyValue }\n";

    const str_meta_src =
        \\import fail from "zig:fail"
        \\
        \\export enum Color { Red, Green, Blue }
        \\
        \\export enum Shape { Circle(u64), Dot }
        \\
        \\export type Input = {
        \\    text: string,
        \\    color: Color,
        \\    shape: Shape,
        \\    fail: bool
        \\}
        \\
        \\export type Output = {
        \\    bytes: u8[],
        \\    tr: string,
        \\    ts: string,
        \\    te: string,
        \\    blank: bool,
        \\    not_blank: bool,
        \\    ord: u32,
        \\    cname: string,
        \\    tag: string,
        \\    err_name: string
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const [err, _] = try fail.checkVal(in.fail)
        \\
        \\    return {
        \\        bytes: in.text.bytes,
        \\        tr: in.text.trimmed,
        \\        ts: in.text.trimmed_start,
        \\        te: in.text.trimmed_end,
        \\        blank: in.text.is_blank,
        \\        not_blank: in.text.is_not_blank,
        \\        ord: in.color.ordinal,
        \\        cname: in.color.name,
        \\        tag: in.shape.tag_name,
        \\        err_name: err.is_not_null ? err.name : ""
        \\    }
        \\}
    ;

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = str_meta_src },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{
            .specifier = "zig:fail",
            .path = "fail.d.zx",
            .source = fail_decl,
            .module = "fail",
        }},
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected module diagnostic ({s}): {s}\n", .{
            @tagName(analysis.value.diagnostic.code),
            analysis.value.diagnostic.message,
        });

        return error.TestUnexpectedCompileFailure;
    }

    var bundle = try compiler.zig.emitModules(allocator, &analysis);

    defer bundle.deinit();

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "@errorName(") != null);

    const meta_zcode = try allocator.allocSentinel(u8, bundle.entry.source.len, 0);

    defer allocator.free(meta_zcode);
    @memcpy(meta_zcode, bundle.entry.source);

    var meta_ast = try std.zig.Ast.parse(allocator, meta_zcode, .{ .mode = .zig });

    defer meta_ast.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), meta_ast.errors.len);

    // Check single-file string/enum/union metadata at runtime via runGeneratedRunner
    const single_src =
        \\export enum Color { Red, Green, Blue }
        \\
        \\export enum Shape { Circle(u64), Dot }
        \\
        \\export type Input = { text: string, color: Color, shape: Shape }
        \\
        \\export type Output = {
        \\    bytes: u8[],
        \\    tr: string,
        \\    ts: string,
        \\    te: string,
        \\    blank: bool,
        \\    not_blank: bool,
        \\    ord: u32,
        \\    cname: string,
        \\    tag: string
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        bytes: in.text.bytes,
        \\        tr: in.text.trimmed,
        \\        ts: in.text.trimmed_start,
        \\        te: in.text.trimmed_end,
        \\        blank: in.text.is_blank,
        \\        not_blank: in.text.is_not_blank,
        \\        ord: in.color.ordinal,
        \\        cname: in.color.name,
        \\        tag: in.shape.tag_name
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, single_src);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "Wave B string/enum/union runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const raw = "  hi \t\n";
        \\    const out1 = try gen.executeIn(arena.allocator(), .{
        \\        .text = raw,
        \\        .color = .Blue,
        \\        .shape = .{ .Circle = 99 },
        \\    });
        \\    try std.testing.expectEqual(@intFromPtr(raw.ptr), @intFromPtr(out1.bytes.ptr));
        \\    try std.testing.expectEqual(raw.len, out1.bytes.len);
        \\    try std.testing.expectEqualStrings("hi", out1.tr);
        \\    try std.testing.expectEqualStrings("hi \t\n", out1.ts);
        \\    try std.testing.expectEqualStrings("  hi", out1.te);
        \\    try std.testing.expect(@intFromPtr(out1.tr.ptr) == @intFromPtr(raw.ptr) + 2);
        \\    try std.testing.expect(!out1.blank);
        \\    try std.testing.expect(out1.not_blank);
        \\    try std.testing.expectEqual(@as(u32, 2), out1.ord);
        \\    try std.testing.expectEqualStrings("Blue", out1.cname);
        \\    try std.testing.expectEqualStrings("Circle", out1.tag);
        \\
        \\    const out2 = try gen.executeIn(arena.allocator(), .{
        \\        .text = " \r\n\t ",
        \\        .color = .Red,
        \\        .shape = .Dot,
        \\    });
        \\    try std.testing.expectEqualStrings("", out2.tr);
        \\    try std.testing.expect(out2.blank);
        \\    try std.testing.expect(!out2.not_blank);
        \\    try std.testing.expectEqual(@as(u32, 0), out2.ord);
        \\    try std.testing.expectEqualStrings("Red", out2.cname);
        \\    try std.testing.expectEqualStrings("Dot", out2.tag);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);

    // Negative guards
    const neg_unsigned_abs =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in.abs
        \\}
    ;
    const neg_signed_clz =
        \\export type Input = i32
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    return in.leading_zeros
        \\}
    ;
    const neg_signed_pow2 =
        \\export type Input = i32
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.is_power_of_two
        \\}
    ;
    const neg_u8_bswap =
        \\export type Input = u8
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    return in.byte_swap
        \\}
    ;
    const neg_try_same_u8 =
        \\export type Input = u8
        \\
        \\export type Output = u8?
        \\
        \\export default function (in: Input): Output {
        \\    return in.try_u8
        \\}
    ;
    const neg_try_same_u16 =
        \\export type Input = u16
        \\
        \\export type Output = u16?
        \\
        \\export default function (in: Input): Output {
        \\    return in.try_u16
        \\}
    ;
    const neg_try_same_u32 =
        \\export type Input = u32
        \\
        \\export type Output = u32?
        \\
        \\export default function (in: Input): Output {
        \\    return in.try_u32
        \\}
    ;
    const neg_list_bytes =
        \\export type Input = u64[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.bytes
        \\}
    ;

    try expectCompileError(allocator, neg_unsigned_abs, "signed");
    try expectCompileError(allocator, neg_signed_clz, "unsigned");
    try expectCompileError(allocator, neg_signed_pow2, "unsigned");
    try expectCompileError(allocator, neg_u8_bswap, "byte_swap");
    try expectCompileError(allocator, neg_try_same_u8, "wider or signed");
    try expectCompileError(allocator, neg_try_same_u16, "wider or signed");
    try expectCompileError(allocator, neg_try_same_u32, "wider or signed");
    try expectCompileError(allocator, neg_list_bytes, "field access requires an object");
}

test "Wave B: RX builtin unary property inference and codegen" {
    const allocator = std.testing.allocator;

    const types_src =
        \\export enum Color { Red, Green, Blue }
        \\
        \\export enum Mode { Fast(u64), Idle }
        \\
        \\export type Req = {
        \\    text: string,
        \\    count: u64,
        \\    color: Color,
        \\    mode: Mode,
        \\    val: u64,
        \\    flag: bool,
        \\    f: f64,
        \\    s_val: i32,
        \\    u_val: u32,
        \\    b_val: u8
        \\}
        \\
        \\export type Res = {
        \\    trimmed: string,
        \\    bytes: u8[],
        \\    ord: u32,
        \\    cname: string,
        \\    tag: string,
        \\    small?: u8,
        \\    flag_u8: u8,
        \\    floored: f64,
        \\    bits: u64
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={T.Res} />
        \\
        \\    <If on={$in.text.is_not_blank && $in.count.is_power_of_two}>
        \\        <Return
        \\            value={{
        \\                trimmed: $in.text.trimmed,
        \\                bytes: $in.text.bytes,
        \\                ord: $in.color.ordinal,
        \\                cname: $in.color.name,
        \\                tag: $in.mode.tag_name,
        \\                small: $in.val.try_u8,
        \\                flag_u8: $in.flag.to_u8,
        \\                floored: $in.f.floor,
        \\                bits: $in.f.bits
        \\            }}
        \\        />
        \\    </If>
        \\
        \\    <Return
        \\        value={{
        \\            trimmed: "",
        \\            bytes: "".bytes,
        \\            ord: $in.color.ordinal,
        \\            cname: $in.color.name,
        \\            tag: $in.mode.tag_name,
        \\            small: $in.val.try_u8,
        \\            flag_u8: $in.flag.to_u8,
        \\            floored: 0.0,
        \\            bits: 0
        \\        }}
        \\    />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, main_rx, &.{.{ .path = "types.zx", .source = types_src }});

    defer allocator.free(rx_code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "Wave B RX runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .text = "  abc ",
        \\        .count = 8,
        \\        .color = .Green,
        \\        .mode = .{ .Fast = 3 },
        \\        .val = 200,
        \\        .flag = true,
        \\        .f = 3.75,
        \\        .s_val = -1,
        \\        .u_val = 2,
        \\        .b_val = 4,
        \\    });
        \\    try std.testing.expectEqualStrings("abc", out.trimmed);
        \\    try std.testing.expectEqualStrings("  abc ", out.bytes);
        \\    try std.testing.expectEqual(@as(u32, 1), out.ord);
        \\    try std.testing.expectEqualStrings("Green", out.cname);
        \\    try std.testing.expectEqualStrings("Fast", out.tag);
        \\    try std.testing.expectEqual(@as(?u8, 200), out.small);
        \\    try std.testing.expectEqual(@as(u8, 1), out.flag_u8);
        \\    try std.testing.expectEqual(@as(f64, 3.0), out.floored);
        \\    try std.testing.expectEqual(@as(u64, @bitCast(@as(f64, 3.75))), out.bits);
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, runner_code);

    const rx_neg_clz =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={u8} />
        \\
        \\    <Return value={$in.s_val.leading_zeros} />
        \\</Module>
    ;
    const rx_neg_abs =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={u32} />
        \\
        \\    <Return value={$in.u_val.abs} />
        \\</Module>
    ;
    const rx_neg_bswap =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={u8} />
        \\
        \\    <Return value={$in.b_val.byte_swap} />
        \\</Module>
    ;
    const rx_neg_try =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={u8?} />
        \\
        \\    <Return value={$in.b_val.try_u8} />
        \\</Module>
    ;

    try expectRxError(allocator, rx_neg_clz, &.{.{ .path = "types.zx", .source = types_src }}, "unsigned");
    try expectRxError(allocator, rx_neg_abs, &.{.{ .path = "types.zx", .source = types_src }}, "signed");
    try expectRxError(allocator, rx_neg_bswap, &.{.{ .path = "types.zx", .source = types_src }}, "byte_swap");
    try expectRxError(allocator, rx_neg_try, &.{.{ .path = "types.zx", .source = types_src }}, "wider or signed");
}

test "Wave 276: StringBytes wraps literal, byte-string, string .bytes and coercion as borrowed zx.Slice(u8) when growth-wrapped" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = {
        \\    s: string,
        \\    n: u64
        \\}
        \\
        \\export type Output = {
        \\    lit_push: u8[],
        \\    bstr_push: u8[],
        \\    str_push: u8[],
        \\    read_bytes: u64,
        \\    coerced_lit: u64,
        \\    coerced_str: u64,
        \\    grown: u8[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const seed: u8[] = []
        \\
        \\    const grown = loop({
        \\        i: 0,
        \\        xs: seed
        \\    }, {
        \\        while: st => st.i < in.n,
        \\        next: st => {
        \\            st.xs = st.xs.push(65)[0]
        \\            st.i += 1
        \\        },
        \\        return: st => st.xs
        \\    })
        \\
        \\    const world_bytes: u8[] = "world"
        \\    const lit_push = copy("hello".bytes).push(33).value
        \\    const bstr_push = copy(world_bytes).push(33).value
        \\    const str_push = copy(in.s.bytes).push(63).value
        \\    const rb_lit = "hello".bytes
        \\    const rb_bstr: u8[] = "world"
        \\    const rb_str = in.s.bytes
        \\    const read_bytes = rb_lit.length + rb_bstr.length + rb_str.length
        \\    const c_lit: u8[] = "abc"
        \\    const c_str: u8[] = in.s
        \\    const coerced_lit = c_lit.length
        \\    const coerced_str = c_str.length
        \\
        \\    return {
        \\        lit_push,
        \\        bstr_push,
        \\        str_push,
        \\        read_bytes,
        \\        coerced_lit,
        \\        coerced_str,
        \\        grown
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "fromSlice") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "StringBytes growth-wrapped runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .s = "hi", .n = 3 });
        \\    try std.testing.expectEqualStrings("hello!", out.lit_push);
        \\    try std.testing.expectEqualStrings("world!", out.bstr_push);
        \\    try std.testing.expectEqualStrings("hi?", out.str_push);
        \\    try std.testing.expectEqual(@as(u64, 12), out.read_bytes);
        \\    try std.testing.expectEqual(@as(u64, 3), out.coerced_lit);
        \\    try std.testing.expectEqual(@as(u64, 2), out.coerced_str);
        \\    try std.testing.expectEqualStrings("AAA", out.grown);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    var bundle = try compileZxModules(allocator, &.{
        .{
            .path = "main.zx",
            .source =
            \\import bytes from "std:bytes"
            \\
            \\export type Input = string
            \\
            \\export type Output = bool
            \\
            \\export default function (in: Input): Output {
            \\    const xs: u8[] = []
            \\    const pushed = xs.push(65).value
            \\
            \\    return bytes.equals(in.bytes, "ok".bytes) && pushed.length == 1
            \\}
            ,
        },
    });

    bundle.deinit();
}

test "RX: eager index resolution with builtin shortcut properties" {
    const allocator = std.testing.allocator;

    const types_src =
        \\export type Inner = {
        \\    opt?: u64,
        \\    arr: u32?[],
        \\    text: string,
        \\    idx: u64
        \\}
        \\
        \\export type Out = {
        \\    has_tail: bool,
        \\    has_opt: bool,
        \\    opt_or_zero: u64,
        \\    elem_not_null: bool,
        \\    elem_is_null: bool,
        \\    elem_or_zero: u32,
        \\    first_nonzero: bool
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={[T.Inner, u64[]?]} out={T.Out} />
        \\
        \\    <Return
        \\        value={{
        \\            has_tail: $in[1].is_not_null,
        \\            has_opt: $in[0].opt.is_not_null,
        \\            opt_or_zero: $in[0].opt.or_zero,
        \\            elem_not_null: $in[0].arr[$in[0].idx].is_not_null,
        \\            elem_is_null: $in[0].arr[$in[0].idx].is_null,
        \\            elem_or_zero: $in[0].arr[$in[0].idx].or_zero,
        \\            first_nonzero: $in[0].text[0].is_not_zero
        \\        }}
        \\    />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, main_rx, &.{.{ .path = "types.zx", .source = types_src }});

    defer allocator.free(rx_code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "RX eager index runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const arr = [_]?u32{ 11, null };
        \\    const tail = [_]u64{ 42 };
        \\
        \\    const present = try gen.executeIn(arena.allocator(), .{
        \\        .{
        \\            .opt = 99,
        \\            .arr = &arr,
        \\            .text = "A",
        \\            .idx = 0,
        \\        },
        \\        &tail,
        \\    });
        \\    try std.testing.expect(present.has_tail);
        \\    try std.testing.expect(present.has_opt);
        \\    try std.testing.expectEqual(@as(u64, 99), present.opt_or_zero);
        \\    try std.testing.expect(present.elem_not_null);
        \\    try std.testing.expect(!present.elem_is_null);
        \\    try std.testing.expectEqual(@as(u32, 11), present.elem_or_zero);
        \\    try std.testing.expect(present.first_nonzero);
        \\
        \\    const absent = try gen.executeIn(arena.allocator(), .{
        \\        .{
        \\            .opt = null,
        \\            .arr = &arr,
        \\            .text = "\x00",
        \\            .idx = 1,
        \\        },
        \\        null,
        \\    });
        \\    try std.testing.expect(!absent.has_tail);
        \\    try std.testing.expect(!absent.has_opt);
        \\    try std.testing.expectEqual(@as(u64, 0), absent.opt_or_zero);
        \\    try std.testing.expect(!absent.elem_not_null);
        \\    try std.testing.expect(absent.elem_is_null);
        \\    try std.testing.expectEqual(@as(u32, 0), absent.elem_or_zero);
        \\    try std.testing.expect(!absent.first_nonzero);
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, runner_code);

    const neg_oob =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={[T.Inner, u64[]?]} out={u64} />
        \\
        \\    <Return value={$in[5]} />
        \\</Module>
    ;

    try expectRxError(allocator, neg_oob, &.{.{ .path = "types.zx", .source = types_src }}, "out of bounds");
}

test "FS-2a: u64.to_f64_bits and u32.to_f32_bits roundtrip and negative type checks" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    b32: u32,
        \\    b64: u64
        \\}
        \\
        \\export type Output = {
        \\    f32v: f32,
        \\    f64v: f64,
        \\    rt32: u32,
        \\    rt64: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const f32v = in.b32.to_f32_bits
        \\    const f64v = in.b64.to_f64_bits
        \\
        \\    return {
        \\        f32v,
        \\        f64v,
        \\        rt32: f32v.bits,
        \\        rt64: f64v.bits
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "to_f32_bits and to_f64_bits runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const cases64 = [_]u64{
        \\        @bitCast(@as(f64, 0.0)),
        \\        @bitCast(@as(f64, -0.0)),
        \\        @bitCast(std.math.inf(f64)),
        \\        @bitCast(-std.math.inf(f64)),
        \\        0x7ff8000000000001,
        \\        1,
        \\        @bitCast(@as(f64, 1.5)),
        \\        @bitCast(@as(f64, -42.25)),
        \\    };
        \\    const cases32 = [_]u32{
        \\        @bitCast(@as(f32, 0.0)),
        \\        @bitCast(@as(f32, -0.0)),
        \\        @bitCast(std.math.inf(f32)),
        \\        @bitCast(-std.math.inf(f32)),
        \\        0x7fc00001,
        \\        1,
        \\        @bitCast(@as(f32, 1.5)),
        \\        @bitCast(@as(f32, -42.25)),
        \\    };
        \\
        \\    for (cases32, cases64) |b32, b64| {
        \\        const out = try gen.executeIn(arena.allocator(), .{ .b32 = b32, .b64 = b64 });
        \\        try std.testing.expectEqual(b32, out.rt32);
        \\        try std.testing.expectEqual(b64, out.rt64);
        \\        try std.testing.expectEqual(b32, @as(u32, @bitCast(out.f32v)));
        \\        try std.testing.expectEqual(b64, @as(u64, @bitCast(out.f64v)));
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const neg_u32_f64 =
        \\export type Input = u32
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return in.to_f64_bits
        \\}
    ;

    const neg_u64_f32 =
        \\export type Input = u64
        \\
        \\export type Output = f32
        \\
        \\export default function (in: Input): Output {
        \\    return in.to_f32_bits
        \\}
    ;

    const neg_i64_f64 =
        \\export type Input = i64
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return in.to_f64_bits
        \\}
    ;

    const neg_f64_f64 =
        \\export type Input = f64
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return in.to_f64_bits
        \\}
    ;

    try expectCompileError(allocator, neg_u32_f64, ".to_f64_bits requires u64");
    try expectCompileError(allocator, neg_u64_f32, ".to_f32_bits requires u32");
    try expectCompileError(allocator, neg_i64_f64, ".to_f64_bits requires u64");
    try expectCompileError(allocator, neg_f64_f64, ".to_f64_bits requires u64");
}

test "FS-2a: u8[].unsafe_utf8_string allowed in std/src/ and rejected outside" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = u8[]
        \\
        \\export type Output = {
        \\    borrowed: string,
        \\    dynamic: string
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const buf0: u8[] = Array.withCapacity(8)
        \\    const buf1 = buf0.push(65).value
        \\    const buf2 = buf1.push(66).value
        \\
        \\    return {
        \\        borrowed: in.unsafe_utf8_string,
        \\        dynamic: buf2.unsafe_utf8_string
        \\    }
        \\}
    ;

    const result = try compiler.compile(allocator, src, "std/src/unsafe_utf8_test.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected compile diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |raw| {
            const zcode = try allocator.allocSentinel(u8, raw.len, 0);

            defer allocator.free(zcode);
            @memcpy(zcode, raw);
            allocator.free(raw);

            var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

            defer ast.deinit(allocator);

            try std.testing.expectEqual(@as(usize, 0), ast.errors.len);

            const runner_code =
                \\const std = @import("std");
                \\const gen = @import("gen.zig");
                \\
                \\test "unsafe_utf8_string runtime" {
                \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
                \\    defer arena.deinit();
                \\    const input = "hello";
                \\    const out = try gen.executeIn(arena.allocator(), input);
                \\    try std.testing.expectEqualStrings("hello", out.borrowed);
                \\    try std.testing.expectEqual(@intFromPtr(input.ptr), @intFromPtr(out.borrowed.ptr));
                \\    try std.testing.expectEqualStrings("AB", out.dynamic);
                \\}
            ;

            try runGeneratedRunner(allocator, zcode, runner_code);
        },
    }

    const neg = try compiler.compile(allocator, src, "app/src/unsafe_utf8_test.zx");

    defer neg.deinit(allocator);

    switch (neg) {
        .source => return error.TestExpectedCompileError,
        .diagnostic => |issue| {
            try std.testing.expectEqual(.capability, issue.code);
            try std.testing.expect(std.mem.indexOf(u8, issue.message, "std/src/") != null);
        },
    }
}

test "FS-2a: string.sameStorage and u8[].sameStorage runtime and negative checks" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    s1: string,
        \\    s2: string,
        \\    b1: u8[],
        \\    b2: u8[]
        \\}
        \\
        \\export type Output = {
        \\    same_str: bool,
        \\    same_str_self: bool,
        \\    same_bytes: bool,
        \\    same_bytes_slice: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        same_str: in.s1.sameStorage(in.s2),
        \\        same_str_self: in.s1.sameStorage(in.s1),
        \\        same_bytes: in.b1.sameStorage(in.b2),
        \\        same_bytes_slice: in.b1.slice(0, 0).sameStorage(in.b1.slice(0, 0))
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "sameStorage runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var buf1 = [_]u8{ 'a', 'b', 'c' };
        \\    var buf2 = [_]u8{ 'a', 'b', 'c' };
        \\
        \\    const same = try gen.executeIn(arena.allocator(), .{
        \\        .s1 = buf1[0..],
        \\        .s2 = buf1[0..],
        \\        .b1 = buf1[0..],
        \\        .b2 = buf1[0..],
        \\    });
        \\    try std.testing.expect(same.same_str);
        \\    try std.testing.expect(same.same_str_self);
        \\    try std.testing.expect(same.same_bytes);
        \\    try std.testing.expect(same.same_bytes_slice);
        \\
        \\    const diff = try gen.executeIn(arena.allocator(), .{
        \\        .s1 = buf1[0..],
        \\        .s2 = buf2[0..],
        \\        .b1 = buf1[0..],
        \\        .b2 = buf2[0..],
        \\    });
        \\    try std.testing.expect(!diff.same_str);
        \\    try std.testing.expect(diff.same_str_self);
        \\    try std.testing.expect(!diff.same_bytes);
        \\    try std.testing.expect(diff.same_bytes_slice);
        \\
        \\    const empty_same = try gen.executeIn(arena.allocator(), .{
        \\        .s1 = buf1[0..0],
        \\        .s2 = buf1[0..0],
        \\        .b1 = buf1[0..0],
        \\        .b2 = buf1[0..0],
        \\    });
        \\    try std.testing.expect(empty_same.same_str);
        \\    try std.testing.expect(empty_same.same_bytes);
        \\    try std.testing.expect(empty_same.same_bytes_slice);
        \\
        \\    const empty_diff = try gen.executeIn(arena.allocator(), .{
        \\        .s1 = buf1[0..0],
        \\        .s2 = buf2[0..0],
        \\        .b1 = buf1[0..0],
        \\        .b2 = buf2[0..0],
        \\    });
        \\    try std.testing.expect(!empty_diff.same_str);
        \\    try std.testing.expect(!empty_diff.same_bytes);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const neg_mismatch =
        \\export type Input = {
        \\    s: string,
        \\    b: u8[]
        \\}
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.s.sameStorage(in.b)
        \\}
    ;

    const neg_arity0 =
        \\export type Input = string
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.sameStorage()
        \\}
    ;

    const neg_arity2 =
        \\export type Input = {
        \\    a: string,
        \\    b: string
        \\}
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.a.sameStorage(in.b, in.a)
        \\}
    ;

    try expectCompileError(allocator, neg_mismatch, "sameStorage");
    try expectCompileError(allocator, neg_arity0, "list operation argument count mismatch");
    try expectCompileError(allocator, neg_arity2, "list operation argument count mismatch");
}

test "M6-4: symmetric integer conversions (toF32, tryU64/I32/I64, truncU8/16/32) and negative guards" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    b: u8,
        \\    s: u16,
        \\    u: u32,
        \\    w: u64,
        \\    si: i32,
        \\    sw: i64
        \\}
        \\
        \\export type Output = {
        \\    f_b: f32,
        \\    f_s: f32,
        \\    f_u: f32,
        \\    f_w: f32,
        \\    f_si: f32,
        \\    f_sw: f32,
        \\    u64_from_si?: u64,
        \\    u64_from_sw?: u64,
        \\    i32_from_u?: i32,
        \\    i32_from_w?: i32,
        \\    i32_from_sw?: i32,
        \\    i64_from_w?: i64,
        \\    t8_s: u8,
        \\    t8_u: u8,
        \\    t8_w: u8,
        \\    t8_si: u8,
        \\    t8_sw: u8,
        \\    t16_u: u16,
        \\    t16_w: u16,
        \\    t16_si: u16,
        \\    t16_sw: u16,
        \\    t32_w: u32,
        \\    t32_sw: u32
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        f_b: in.b.to_f32,
        \\        f_s: in.s.to_f32,
        \\        f_u: in.u.to_f32,
        \\        f_w: in.w.to_f32,
        \\        f_si: in.si.to_f32,
        \\        f_sw: in.sw.to_f32,
        \\        u64_from_si: in.si.try_u64,
        \\        u64_from_sw: in.sw.try_u64,
        \\        i32_from_u: in.u.try_i32,
        \\        i32_from_w: in.w.try_i32,
        \\        i32_from_sw: in.sw.try_i32,
        \\        i64_from_w: in.w.try_i64,
        \\        t8_s: in.s.trunc_u8,
        \\        t8_u: in.u.trunc_u8,
        \\        t8_w: in.w.trunc_u8,
        \\        t8_si: in.si.trunc_u8,
        \\        t8_sw: in.sw.trunc_u8,
        \\        t16_u: in.u.trunc_u16,
        \\        t16_w: in.w.trunc_u16,
        \\        t16_si: in.si.trunc_u16,
        \\        t16_sw: in.sw.trunc_u16,
        \\        t32_w: in.w.trunc_u32,
        \\        t32_sw: in.sw.trunc_u32
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M6-4 integer conversions runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const out1 = try gen.executeIn(arena.allocator(), .{
        \\        .b = 42,
        \\        .s = 0x1234,
        \\        .u = 0x7fffffff,
        \\        .w = 0x1122334455667788,
        \\        .si = -1,
        \\        .sw = -256,
        \\    });
        \\    try std.testing.expectEqual(@as(f32, 42.0), out1.f_b);
        \\    try std.testing.expectEqual(@as(f32, @floatFromInt(@as(u16, 0x1234))), out1.f_s);
        \\    try std.testing.expectEqual(@as(f32, @floatFromInt(@as(u32, 0x7fffffff))), out1.f_u);
        \\    try std.testing.expectEqual(@as(f32, @floatFromInt(@as(u64, 0x1122334455667788))), out1.f_w);
        \\    try std.testing.expectEqual(@as(f32, -1.0), out1.f_si);
        \\    try std.testing.expectEqual(@as(f32, -256.0), out1.f_sw);
        \\    try std.testing.expectEqual(@as(?u64, null), out1.u64_from_si);
        \\    try std.testing.expectEqual(@as(?u64, null), out1.u64_from_sw);
        \\    try std.testing.expectEqual(@as(?i32, std.math.maxInt(i32)), out1.i32_from_u);
        \\    try std.testing.expectEqual(@as(?i32, null), out1.i32_from_w);
        \\    try std.testing.expectEqual(@as(?i32, -256), out1.i32_from_sw);
        \\    try std.testing.expectEqual(@as(?i64, 0x1122334455667788), out1.i64_from_w);
        \\    try std.testing.expectEqual(@as(u8, 0x34), out1.t8_s);
        \\    try std.testing.expectEqual(@as(u8, 0xff), out1.t8_u);
        \\    try std.testing.expectEqual(@as(u8, 0x88), out1.t8_w);
        \\    try std.testing.expectEqual(@as(u8, 0xff), out1.t8_si);
        \\    try std.testing.expectEqual(@as(u8, 0x00), out1.t8_sw);
        \\    try std.testing.expectEqual(@as(u16, 0xffff), out1.t16_u);
        \\    try std.testing.expectEqual(@as(u16, 0x7788), out1.t16_w);
        \\    try std.testing.expectEqual(@as(u16, 0xffff), out1.t16_si);
        \\    try std.testing.expectEqual(@as(u16, 0xff00), out1.t16_sw);
        \\    try std.testing.expectEqual(@as(u32, 0x55667788), out1.t32_w);
        \\    try std.testing.expectEqual(@as(u32, 0xffffff00), out1.t32_sw);
        \\
        \\    const out2 = try gen.executeIn(arena.allocator(), .{
        \\        .b = 0,
        \\        .s = 0,
        \\        .u = 0x80000000,
        \\        .w = @as(u64, @intCast(std.math.maxInt(i64))) + 1,
        \\        .si = 1234,
        \\        .sw = -2147483649,
        \\    });
        \\    try std.testing.expectEqual(@as(?u64, 1234), out2.u64_from_si);
        \\    try std.testing.expectEqual(@as(?u64, null), out2.u64_from_sw);
        \\    try std.testing.expectEqual(@as(?i32, null), out2.i32_from_u);
        \\    try std.testing.expectEqual(@as(?i32, null), out2.i32_from_w);
        \\    try std.testing.expectEqual(@as(?i32, null), out2.i32_from_sw);
        \\    try std.testing.expectEqual(@as(?i64, null), out2.i64_from_w);
        \\
        \\    const out3 = try gen.executeIn(arena.allocator(), .{
        \\        .b = 255,
        \\        .s = 65535,
        \\        .u = 0,
        \\        .w = 2147483647,
        \\        .si = std.math.minInt(i32),
        \\        .sw = std.math.maxInt(i64),
        \\    });
        \\    try std.testing.expectEqual(@as(?u64, null), out3.u64_from_si);
        \\    try std.testing.expectEqual(@as(?u64, @intCast(std.math.maxInt(i64))), out3.u64_from_sw);
        \\    try std.testing.expectEqual(@as(?i32, 0), out3.i32_from_u);
        \\    try std.testing.expectEqual(@as(?i32, std.math.maxInt(i32)), out3.i32_from_w);
        \\    try std.testing.expectEqual(@as(?i32, null), out3.i32_from_sw);
        \\    try std.testing.expectEqual(@as(?i64, 2147483647), out3.i64_from_w);
        \\    try std.testing.expectEqual(@as(u8, 0x00), out3.t8_si);
        \\    try std.testing.expectEqual(@as(u16, 0x0000), out3.t16_si);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const neg_u64_try_u64 =
        \\export type Input = u64
        \\
        \\export type Output = u64?
        \\
        \\export default function (in: Input): Output { return in.try_u64 }
    ;
    const neg_u32_try_u64 =
        \\export type Input = u32
        \\
        \\export type Output = u64?
        \\
        \\export default function (in: Input): Output { return in.try_u64 }
    ;
    const neg_u16_try_i32 =
        \\export type Input = u16
        \\
        \\export type Output = i32?
        \\
        \\export default function (in: Input): Output { return in.try_i32 }
    ;
    const neg_i32_try_i32 =
        \\export type Input = i32
        \\
        \\export type Output = i32?
        \\
        \\export default function (in: Input): Output { return in.try_i32 }
    ;
    const neg_u32_try_i64 =
        \\export type Input = u32
        \\
        \\export type Output = i64?
        \\
        \\export default function (in: Input): Output { return in.try_i64 }
    ;
    const neg_i64_try_i64 =
        \\export type Input = i64
        \\
        \\export type Output = i64?
        \\
        \\export default function (in: Input): Output { return in.try_i64 }
    ;
    const neg_u8_trunc_u8 =
        \\export type Input = u8
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output { return in.trunc_u8 }
    ;
    const neg_u16_trunc_u16 =
        \\export type Input = u16
        \\
        \\export type Output = u16
        \\
        \\export default function (in: Input): Output { return in.trunc_u16 }
    ;
    const neg_u32_trunc_u32 =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output { return in.trunc_u32 }
    ;
    const neg_i32_trunc_u32 =
        \\export type Input = i32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output { return in.trunc_u32 }
    ;

    try expectCompileError(allocator, neg_u64_try_u64, "wider or signed");
    try expectCompileError(allocator, neg_u32_try_u64, "wider or signed");
    try expectCompileError(allocator, neg_u16_try_i32, "wider or signed");
    try expectCompileError(allocator, neg_i32_try_i32, "wider or signed");
    try expectCompileError(allocator, neg_u32_try_i64, "wider or signed");
    try expectCompileError(allocator, neg_i64_try_i64, "wider or signed");
    try expectCompileError(allocator, neg_u8_trunc_u8, "wider integer");
    try expectCompileError(allocator, neg_u16_trunc_u16, "wider integer");
    try expectCompileError(allocator, neg_u32_trunc_u32, "wider integer");
    try expectCompileError(allocator, neg_i32_trunc_u32, "wider integer");
}

test "M6-4: float tryU8..tryI64 exact bounds, NaN/Inf, single-evaluation, and RX inference" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = { f32v: f32, f64v: f64 }
        \\
        \\export type Output = {
        \\    u8_32?: u8,
        \\    u16_32?: u16,
        \\    u32_32?: u32,
        \\    u64_32?: u64,
        \\    i32_32?: i32,
        \\    i64_32?: i64,
        \\    u8_64?: u8,
        \\    u16_64?: u16,
        \\    u32_64?: u32,
        \\    u64_64?: u64,
        \\    i32_64?: i32,
        \\    i64_64?: i64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        u8_32: in.f32v.try_u8,
        \\        u16_32: in.f32v.try_u16,
        \\        u32_32: in.f32v.try_u32,
        \\        u64_32: in.f32v.try_u64,
        \\        i32_32: in.f32v.try_i32,
        \\        i64_32: in.f32v.try_i64,
        \\        u8_64: in.f64v.try_u8,
        \\        u16_64: in.f64v.try_u16,
        \\        u32_64: in.f64v.try_u32,
        \\        u64_64: in.f64v.try_u64,
        \\        i32_64: in.f64v.try_i32,
        \\        i64_64: in.f64v.try_i64
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M6-4 float tryInt runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    // -0.0 maps to 0 for both unsigned and signed
        \\    const neg_zero = try gen.executeIn(arena.allocator(), .{ .f32v = -0.0, .f64v = -0.0 });
        \\    try std.testing.expectEqual(@as(?u8, 0), neg_zero.u8_32);
        \\    try std.testing.expectEqual(@as(?u16, 0), neg_zero.u16_32);
        \\    try std.testing.expectEqual(@as(?u32, 0), neg_zero.u32_32);
        \\    try std.testing.expectEqual(@as(?u64, 0), neg_zero.u64_32);
        \\    try std.testing.expectEqual(@as(?i32, 0), neg_zero.i32_32);
        \\    try std.testing.expectEqual(@as(?i64, 0), neg_zero.i64_32);
        \\    try std.testing.expectEqual(@as(?u8, 0), neg_zero.u8_64);
        \\    try std.testing.expectEqual(@as(?u64, 0), neg_zero.u64_64);
        \\    try std.testing.expectEqual(@as(?i64, 0), neg_zero.i64_64);
        \\
        \\    // -0.5 is rejected for unsigned, truncates to 0 for signed
        \\    const neg_half = try gen.executeIn(arena.allocator(), .{ .f32v = -0.5, .f64v = -0.5 });
        \\    try std.testing.expectEqual(@as(?u8, null), neg_half.u8_32);
        \\    try std.testing.expectEqual(@as(?u16, null), neg_half.u16_32);
        \\    try std.testing.expectEqual(@as(?u32, null), neg_half.u32_32);
        \\    try std.testing.expectEqual(@as(?u64, null), neg_half.u64_32);
        \\    try std.testing.expectEqual(@as(?i32, 0), neg_half.i32_32);
        \\    try std.testing.expectEqual(@as(?i64, 0), neg_half.i64_32);
        \\    try std.testing.expectEqual(@as(?u8, null), neg_half.u8_64);
        \\    try std.testing.expectEqual(@as(?u64, null), neg_half.u64_64);
        \\    try std.testing.expectEqual(@as(?i32, 0), neg_half.i32_64);
        \\    try std.testing.expectEqual(@as(?i64, 0), neg_half.i64_64);
        \\
        \\    // 255.9 -> 255 for u8, 256.0 -> null for u8 and 256 for wider
        \\    const u8_hi = try gen.executeIn(arena.allocator(), .{ .f32v = 255.9, .f64v = 255.9 });
        \\    try std.testing.expectEqual(@as(?u8, 255), u8_hi.u8_32);
        \\    try std.testing.expectEqual(@as(?u8, 255), u8_hi.u8_64);
        \\    try std.testing.expectEqual(@as(?i32, 255), u8_hi.i32_64);
        \\
        \\    const u8_oob = try gen.executeIn(arena.allocator(), .{ .f32v = 256.0, .f64v = 256.0 });
        \\    try std.testing.expectEqual(@as(?u8, null), u8_oob.u8_32);
        \\    try std.testing.expectEqual(@as(?u8, null), u8_oob.u8_64);
        \\    try std.testing.expectEqual(@as(?u16, 256), u8_oob.u16_32);
        \\    try std.testing.expectEqual(@as(?u16, 256), u8_oob.u16_64);
        \\
        \\    // u16 / u32 / i32 exact boundaries
        \\    const u16_edge = try gen.executeIn(arena.allocator(), .{ .f32v = 65536.0, .f64v = 65535.9 });
        \\    try std.testing.expectEqual(@as(?u16, null), u16_edge.u16_32);
        \\    try std.testing.expectEqual(@as(?u16, 65535), u16_edge.u16_64);
        \\
        \\    const i32_lo_ok = try gen.executeIn(arena.allocator(), .{ .f32v = -2147483648.0, .f64v = -2147483648.9 });
        \\    try std.testing.expectEqual(@as(?i32, std.math.minInt(i32)), i32_lo_ok.i32_32);
        \\    try std.testing.expectEqual(@as(?i32, std.math.minInt(i32)), i32_lo_ok.i32_64);
        \\    try std.testing.expectEqual(@as(?u32, null), i32_lo_ok.u32_64);
        \\
        \\    const i32_bounds = try gen.executeIn(arena.allocator(), .{ .f32v = 2147483648.0, .f64v = -2147483649.0 });
        \\    try std.testing.expectEqual(@as(?i32, null), i32_bounds.i32_32);
        \\    try std.testing.expectEqual(@as(?u32, 2147483648), i32_bounds.u32_32);
        \\    try std.testing.expectEqual(@as(?i32, null), i32_bounds.i32_64);
        \\    try std.testing.expectEqual(@as(?i64, -2147483649), i32_bounds.i64_64);
        \\
        \\    const u32_edge = try gen.executeIn(arena.allocator(), .{ .f32v = 4294967296.0, .f64v = 4294967295.9 });
        \\    try std.testing.expectEqual(@as(?u32, null), u32_edge.u32_32);
        \\    try std.testing.expectEqual(@as(?u64, 4294967296), u32_edge.u64_32);
        \\    try std.testing.expectEqual(@as(?u32, 4294967295), u32_edge.u32_64);
        \\
        \\    // i64 / u64 exact 2^63 and 2^64 boundaries (zero UB!)
        \\    const max_below_2p64_f32: f32 = 18446742974197923840.0; // 2^64 - 2^40
        \\    const max_below_2p64_f64: f64 = 18446744073709549568.0; // 2^64 - 2048
        \\    const u64_ok = try gen.executeIn(arena.allocator(), .{ .f32v = max_below_2p64_f32, .f64v = max_below_2p64_f64 });
        \\    try std.testing.expectEqual(@as(?u64, 18446742974197923840), u64_ok.u64_32);
        \\    try std.testing.expectEqual(@as(?u64, 18446744073709549568), u64_ok.u64_64);
        \\    try std.testing.expectEqual(@as(?i64, null), u64_ok.i64_32);
        \\    try std.testing.expectEqual(@as(?i64, null), u64_ok.i64_64);
        \\
        \\    const two_p64 = try gen.executeIn(arena.allocator(), .{ .f32v = 18446744073709551616.0, .f64v = 18446744073709551616.0 });
        \\    try std.testing.expectEqual(@as(?u64, null), two_p64.u64_32);
        \\    try std.testing.expectEqual(@as(?u64, null), two_p64.u64_64);
        \\
        \\    const i64_lo = try gen.executeIn(arena.allocator(), .{ .f32v = -9223372036854775808.0, .f64v = -9223372036854775808.0 });
        \\    try std.testing.expectEqual(@as(?i64, std.math.minInt(i64)), i64_lo.i64_32);
        \\    try std.testing.expectEqual(@as(?i64, std.math.minInt(i64)), i64_lo.i64_64);
        \\
        \\    const i64_hi = try gen.executeIn(arena.allocator(), .{ .f32v = 9223372036854775808.0, .f64v = 9223372036854774784.0 });
        \\    try std.testing.expectEqual(@as(?i64, null), i64_hi.i64_32);
        \\    try std.testing.expectEqual(@as(?i64, 9223372036854774784), i64_hi.i64_64);
        \\
        \\    // NaN and +/-Inf return null for all integer targets
        \\    const specials32 = [_]f32{ std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32) };
        \\    const specials64 = [_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) };
        \\    for (specials32, specials64) |v32, v64| {
        \\        const sp = try gen.executeIn(arena.allocator(), .{ .f32v = v32, .f64v = v64 });
        \\        try std.testing.expectEqual(@as(?u8, null), sp.u8_32);
        \\        try std.testing.expectEqual(@as(?u16, null), sp.u16_32);
        \\        try std.testing.expectEqual(@as(?u32, null), sp.u32_32);
        \\        try std.testing.expectEqual(@as(?u64, null), sp.u64_32);
        \\        try std.testing.expectEqual(@as(?i32, null), sp.i32_32);
        \\        try std.testing.expectEqual(@as(?i64, null), sp.i64_32);
        \\        try std.testing.expectEqual(@as(?u8, null), sp.u8_64);
        \\        try std.testing.expectEqual(@as(?u16, null), sp.u16_64);
        \\        try std.testing.expectEqual(@as(?u32, null), sp.u32_64);
        \\        try std.testing.expectEqual(@as(?u64, null), sp.u64_64);
        \\        try std.testing.expectEqual(@as(?i32, null), sp.i32_64);
        \\        try std.testing.expectEqual(@as(?i64, null), sp.i64_64);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    // Single-evaluation proof for FloatTryInt
    const make_f_src =
        \\export type Input = { step: u64 }
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: 1.5 }, {
        \\        while: s => s.i < in.step,
        \\        next: s => {
        \\            s.acc += 2.0
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;
    const single_eval_src =
        \\import makeFloat from "./make"
        \\
        \\export type Input = { step: u64 }
        \\
        \\export type Output = { a?: u8, b?: i64 }
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        a: makeFloat({ step: in.step }).try_u8,
        \\        b: makeFloat({ step: in.step }).try_i64
        \\    }
        \\}
    ;

    var bundle = try compileZxModules(allocator, &.{
        .{ .path = "make.zx", .source = make_f_src },
        .{ .path = "main.zx", .source = single_eval_src },
    });

    defer bundle.deinit();

    const start_idx = std.mem.indexOf(u8, bundle.entry.source, "pub fn executeIn(") orelse 0;
    const end_idx = std.mem.indexOfPos(u8, bundle.entry.source, start_idx, "pub fn execute(") orelse bundle.entry.source.len;
    const execute_in_body = bundle.entry.source[start_idx..end_idx];
    const direct_calls = countOccurrences(execute_in_body, ".executeIn(");
    const wrapped_calls = countOccurrences(execute_in_body, ".callValue(");
    const module_calls = countOccurrences(execute_in_body, ").call(");
    const scalar_loops = countOccurrences(execute_in_body, "while (");

    if (direct_calls + wrapped_calls + module_calls != 2 and scalar_loops != 2) {
        std.debug.print("unexpected single-eval FloatTryInt body:\n{s}\n", .{execute_in_body});

        return error.TestExpectedEqual;
    }

    // RX inference + runtime for M6-4
    const rx_types =
        \\export type Req = {
        \\    w: u64,
        \\    si: i32,
        \\    sw: i64,
        \\    f32v: f32,
        \\    f64v: f64,
        \\    b: u8
        \\}
        \\
        \\export type Res = {
        \\    f32_from_w: f32,
        \\    u64_opt?: u64,
        \\    i32_opt?: i32,
        \\    i64_opt?: i64,
        \\    t8: u8,
        \\    t16: u16,
        \\    t32: u32,
        \\    ft_u8?: u8,
        \\    ft_i64?: i64
        \\}
    ;
    const rx_src =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={T.Res} />
        \\
        \\    <Return
        \\        value={{
        \\            f32_from_w: $in.w.to_f32,
        \\            u64_opt: $in.si.try_u64,
        \\            i32_opt: $in.sw.try_i32,
        \\            i64_opt: $in.w.try_i64,
        \\            t8: $in.si.trunc_u8,
        \\            t16: $in.w.trunc_u16,
        \\            t32: $in.sw.trunc_u32,
        \\            ft_u8: $in.f32v.try_u8,
        \\            ft_i64: $in.f64v.try_i64
        \\        }}
        \\    />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, rx_src, &.{.{ .path = "types.zx", .source = rx_types }});

    defer allocator.free(rx_code);

    const rx_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M6-4 RX runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .w = 0x12345,
        \\        .si = -1,
        \\        .sw = -42,
        \\        .f32v = 19.9,
        \\        .f64v = -100.75,
        \\        .b = 7,
        \\    });
        \\    try std.testing.expectEqual(@as(f32, @floatFromInt(@as(u64, 0x12345))), out.f32_from_w);
        \\    try std.testing.expectEqual(@as(?u64, null), out.u64_opt);
        \\    try std.testing.expectEqual(@as(?i32, -42), out.i32_opt);
        \\    try std.testing.expectEqual(@as(?i64, 0x12345), out.i64_opt);
        \\    try std.testing.expectEqual(@as(u8, 0xff), out.t8);
        \\    try std.testing.expectEqual(@as(u16, 0x2345), out.t16);
        \\    try std.testing.expectEqual(@as(u32, @bitCast(@as(i32, -42))), out.t32);
        \\    try std.testing.expectEqual(@as(?u8, 19), out.ft_u8);
        \\    try std.testing.expectEqual(@as(?i64, -100), out.ft_i64);
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, rx_runner);

    const rx_neg_try_u64 =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Req} out={u64?} />
        \\    <Return value={$in.w.try_u64} />
        \\</Module>
    ;
    const rx_neg_trunc_u8 =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Req} out={u8} />
        \\    <Return value={$in.b.trunc_u8} />
        \\</Module>
    ;
    const rx_neg_trunc_u32 =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\    <Args in={T.Req} out={u32} />
        \\    <Return value={$in.si.trunc_u32} />
        \\</Module>
    ;

    try expectRxError(allocator, rx_neg_try_u64, &.{.{ .path = "types.zx", .source = rx_types }}, "wider or signed");
    try expectRxError(allocator, rx_neg_trunc_u8, &.{.{ .path = "types.zx", .source = rx_types }}, "wider integer");
    try expectRxError(allocator, rx_neg_trunc_u32, &.{.{ .path = "types.zx", .source = rx_types }}, "wider integer");
}

test "M6-5: u8[] == u8[] and != across borrowed, literals, zx.Slice(u8), optionals, includes, RX, and negative guards" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    a: u8[],
        \\    b: u8[],
        \\    text: string,
        \\    oa?: u8[],
        \\    ob?: u8[],
        \\    rows: u8[][],
        \\    needle: u8[]
        \\}
        \\
        \\export type Output = {
        \\    eq_ab: bool,
        \\    ne_ab: bool,
        \\    eq_bytes: bool,
        \\    eq_lit_bytes: bool,
        \\    eq_empty: bool,
        \\    ne_empty_lit: bool,
        \\    dyn_eq_dyn: bool,
        \\    dyn_ne_dyn: bool,
        \\    dyn_eq_borrowed: bool,
        \\    borrowed_eq_dyn: bool,
        \\    dyn_eq_str_bytes: bool,
        \\    opt_eq: bool,
        \\    opt_ne: bool,
        \\    has_needle: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const lit: u8[] = [65, 66]
        \\    const empty: u8[] = []
        \\    const d1_0: u8[] = Array.withCapacity(8)
        \\    const d1 = d1_0.push(65).value.push(66).value
        \\    const d2_0: u8[] = Array.withCapacity(8)
        \\    const d2 = d2_0.push(65).value.push(66).value
        \\    const d3_0: u8[] = Array.withCapacity(8)
        \\    const d3 = d3_0.push(65).value.push(67).value
        \\
        \\    return {
        \\        eq_ab: in.a == in.b,
        \\        ne_ab: in.a != in.b,
        \\        eq_bytes: in.a == in.text.bytes,
        \\        eq_lit_bytes: in.a == lit,
        \\        eq_empty: empty == in.b,
        \\        ne_empty_lit: empty != lit,
        \\        dyn_eq_dyn: d1 == d2,
        \\        dyn_ne_dyn: d1 != d3,
        \\        dyn_eq_borrowed: d1 == in.a,
        \\        borrowed_eq_dyn: in.a == d1,
        \\        dyn_eq_str_bytes: d1 == "AB".bytes,
        \\        opt_eq: in.oa == in.ob,
        \\        opt_ne: in.oa != in.ob,
        \\        has_needle: in.rows.includes(in.needle)
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M6-5 byte slice equality runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const rows = [_][]const u8{ "AB", "CD", "" };
        \\    const out1 = try gen.executeIn(arena.allocator(), .{
        \\        .a = "AB",
        \\        .b = "AB",
        \\        .text = "AB",
        \\        .oa = "xy",
        \\        .ob = "xy",
        \\        .rows = &rows,
        \\        .needle = "CD",
        \\    });
        \\    try std.testing.expect(out1.eq_ab);
        \\    try std.testing.expect(!out1.ne_ab);
        \\    try std.testing.expect(out1.eq_bytes);
        \\    try std.testing.expect(out1.eq_lit_bytes);
        \\    try std.testing.expect(!out1.eq_empty);
        \\    try std.testing.expect(out1.ne_empty_lit);
        \\    try std.testing.expect(out1.dyn_eq_dyn);
        \\    try std.testing.expect(out1.dyn_ne_dyn);
        \\    try std.testing.expect(out1.dyn_eq_borrowed);
        \\    try std.testing.expect(out1.borrowed_eq_dyn);
        \\    try std.testing.expect(out1.dyn_eq_str_bytes);
        \\    try std.testing.expect(out1.opt_eq);
        \\    try std.testing.expect(!out1.opt_ne);
        \\    try std.testing.expect(out1.has_needle);
        \\
        \\    const out2 = try gen.executeIn(arena.allocator(), .{
        \\        .a = "ZZ",
        \\        .b = "",
        \\        .text = "AB",
        \\        .oa = null,
        \\        .ob = null,
        \\        .rows = &rows,
        \\        .needle = "NOPE",
        \\    });
        \\    try std.testing.expect(!out2.eq_ab);
        \\    try std.testing.expect(out2.ne_ab);
        \\    try std.testing.expect(!out2.eq_bytes);
        \\    try std.testing.expect(!out2.eq_lit_bytes);
        \\    try std.testing.expect(out2.eq_empty);
        \\    try std.testing.expect(!out2.dyn_eq_borrowed);
        \\    try std.testing.expect(!out2.borrowed_eq_dyn);
        \\    try std.testing.expect(out2.opt_eq);
        \\    try std.testing.expect(!out2.opt_ne);
        \\    try std.testing.expect(!out2.has_needle);
        \\
        \\    const out3 = try gen.executeIn(arena.allocator(), .{
        \\        .a = "AB",
        \\        .b = "AC",
        \\        .text = "AB",
        \\        .oa = "x",
        \\        .ob = null,
        \\        .rows = &rows,
        \\        .needle = "",
        \\    });
        \\    try std.testing.expect(!out3.opt_eq);
        \\    try std.testing.expect(out3.opt_ne);
        \\    try std.testing.expect(out3.has_needle);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    // RX byte slice equality
    const rx_src =
        \\<Module>
        \\    <Args
        \\        in={{ a: u8[], b: u8[], oa?: u8[], ob?: u8[] }}
        \\        out={{ eq: bool, ne: bool, opt_eq: bool }}
        \\    />
        \\
        \\    <Return
        \\        value={{
        \\            eq: $in.a == $in.b,
        \\            ne: $in.a != $in.b,
        \\            opt_eq: $in.oa == $in.ob
        \\        }}
        \\    />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, rx_src, &.{});

    defer allocator.free(rx_code);

    const rx_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M6-5 RX byte slice equality runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const same = try gen.executeIn(arena.allocator(), .{ .a = "hi", .b = "hi", .oa = "z", .ob = "z" });
        \\    try std.testing.expect(same.eq);
        \\    try std.testing.expect(!same.ne);
        \\    try std.testing.expect(same.opt_eq);
        \\    const diff = try gen.executeIn(arena.allocator(), .{ .a = "hi", .b = "no", .oa = "z", .ob = null });
        \\    try std.testing.expect(!diff.eq);
        \\    try std.testing.expect(diff.ne);
        \\    try std.testing.expect(!diff.opt_eq);
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, rx_runner);

    // Negative compile checks
    const neg_u64_list =
        \\export type Input = { a: u64[], b: u64[] }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output { return in.a == in.b }
    ;
    const neg_str_vs_u8 =
        \\export type Input = { a: u8[], s: string }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output { return in.s == in.a }
    ;
    const neg_const_u8_list_eq =
        \\export const a: u8[] = [1]
        \\
        \\export const b: u8[] = [2]
        \\
        \\export const eq: bool = a == b
        \\
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output { return eq }
    ;
    const neg_const_untyped_list_eq =
        \\export const eq: bool = [1] == [2]
        \\
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output { return eq }
    ;

    try expectCompileError(allocator, neg_u64_list, "operator is not supported for these operand types");
    try expectCompileError(allocator, neg_str_vs_u8, "expression type does not match its context");
    try expectCompileError(allocator, neg_const_u8_list_eq, "closed scalar");
    try expectCompileError(allocator, neg_const_untyped_list_eq, "operator is not supported");
}

test "BP-1: all 67 snake_case builtin properties compile and execute" {
    const allocator = std.testing.allocator;

    const src =
        \\export enum Mode { Fast(u64), Idle }
        \\
        \\export type UserObjSnake = { is_null: bool }
        \\
        \\export type Input = {
        \\    opt_present?: u64,
        \\    opt_absent?: u64,
        \\    opt_str_absent?: string,
        \\    opt_bool_absent?: bool,
        \\    list: u64[],
        \\    padded: string,
        \\    blank: string,
        \\    u8_val: u8,
        \\    u16_pow2: u16,
        \\    u32_val: u32,
        \\    u64_val: u64,
        \\    i32_neg: i32,
        \\    i32_pos: i32,
        \\    i64_val: i64,
        \\    f64_int: f64,
        \\    f64_inf: f64,
        \\    f64_nan: f64,
        \\    flag: bool,
        \\    bits32: u32,
        \\    bits64: u64,
        \\    ch_upper: u8,
        \\    ch_lower: u8,
        \\    ch_digit: u8,
        \\    ch_hex: u8,
        \\    ch_ws: u8,
        \\    mode: Mode
        \\}
        \\
        \\export type Output = {
        \\    opt_ok: bool,
        \\    opt_or_zero: u64,
        \\    opt_or_empty: string,
        \\    opt_or_false: bool,
        \\    opt_or_true: bool,
        \\    narrow_ternary: u64,
        \\    narrow_if: u64,
        \\    seq_empty: bool,
        \\    seq_not_empty: bool,
        \\    seq_single: bool,
        \\    seq_last_idx?: u64,
        \\    trim_start: string,
        \\    trim_end: string,
        \\    str_blank: bool,
        \\    str_not_blank: bool,
        \\    num_ok: bool,
        \\    flt_ok: bool,
        \\    pow2: bool,
        \\    clz: u8,
        \\    ctz: u8,
        \\    ones: u8,
        \\    bswap: u16,
        \\    bit_rev: u8,
        \\    bool_u8: u8,
        \\    bool_u64: u64,
        \\    int_f32: f32,
        \\    int_f64: f64,
        \\    from_f32_bits: f32,
        \\    from_f64_bits: f64,
        \\    try_u8?: u8,
        \\    try_u16?: u16,
        \\    try_u32?: u32,
        \\    try_u64?: u64,
        \\    try_i32?: i32,
        \\    try_i64?: i64,
        \\    trunc_u8: u8,
        \\    trunc_u16: u16,
        \\    trunc_u32: u32,
        \\    ascii_ok: bool,
        \\    lowered: u8,
        \\    uppered: u8,
        \\    tag: string,
        \\    vec_max: u32,
        \\    vec_min: u32,
        \\    vec_add: u32,
        \\    vec_or: u32,
        \\    vec_and: u32,
        \\    type_consts_ok: bool,
        \\    shadow_ok: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_list: u64[] = []
        \\    const single_list: u64[] = [9]
        \\    const zero_u: u32 = 0
        \\    const vec: Vec<u32, 4> = [1, 3, 5, 7]
        \\    const user_obj: UserObjSnake = { is_null: true }
        \\
        \\    const opt_present_null = in.opt_present.is_null
        \\    const opt_present_not_null = in.opt_present.is_not_null
        \\    const opt_absent_null = in.opt_absent.is_null
        \\    const opt_absent_not_null = in.opt_absent.is_not_null
        \\
        \\    const opt_ok = (
        \\        - !opt_present_null
        \\        - and opt_present_not_null
        \\        - and opt_absent_null
        \\        - and !opt_absent_not_null
        \\    )
        \\
        \\    const num_ok = (
        \\        - zero_u.is_zero
        \\        - and in.u32_val.is_not_zero
        \\        - and in.u32_val.is_positive
        \\        - and in.i32_neg.is_negative
        \\        - and in.i32_pos.is_non_negative
        \\        - and in.i32_neg.is_non_positive
        \\        - and in.u16_pow2.is_even
        \\        - and in.u32_val.is_odd
        \\    )
        \\
        \\    const flt_ok = (
        \\        - in.f64_nan.is_nan
        \\        - and in.f64_int.is_not_nan
        \\        - and in.f64_int.is_finite
        \\        - and in.f64_inf.is_infinite
        \\        - and in.f64_int.is_integer
        \\    )
        \\
        \\    const ascii_ok = (
        \\        - in.ch_upper.is_ascii
        \\        - and in.ch_digit.is_digit
        \\        - and in.ch_hex.is_hex_digit
        \\        - and in.ch_upper.is_alpha
        \\        - and in.ch_digit.is_alnum
        \\        - and in.ch_upper.is_upper
        \\        - and in.ch_lower.is_lower
        \\        - and in.ch_ws.is_whitespace
        \\    )
        \\
        \\    const type_consts_ok = (
        \\        - u8.bit_width == 8
        \\        - and u8.byte_size == 1
        \\        - and u64.bit_width == 64
        \\        - and u64.byte_size == 8
        \\        - and f32.bit_width == 32
        \\        - and f64.byte_size == 8
        \\    )
        \\
        \\    return {
        \\        opt_ok,
        \\        opt_or_zero: in.opt_absent.or_zero,
        \\        opt_or_empty: in.opt_str_absent.or_empty,
        \\        opt_or_false: in.opt_bool_absent.or_false,
        \\        opt_or_true: in.opt_bool_absent.or_true,
        \\        narrow_ternary: in.opt_present.is_not_null ? in.opt_present + 1 : 0,
        \\        narrow_if: narrowIf(in.opt_present),
        \\        seq_empty: empty_list.is_empty,
        \\        seq_not_empty: in.list.is_not_empty,
        \\        seq_single: single_list.is_single,
        \\        seq_last_idx: in.list.last_index,
        \\        trim_start: in.padded.trimmed_start,
        \\        trim_end: in.padded.trimmed_end,
        \\        str_blank: in.blank.is_blank,
        \\        str_not_blank: in.padded.is_not_blank,
        \\        num_ok,
        \\        flt_ok,
        \\        pow2: in.u16_pow2.is_power_of_two,
        \\        clz: in.u16_pow2.leading_zeros,
        \\        ctz: in.u16_pow2.trailing_zeros,
        \\        ones: in.u32_val.ones_count,
        \\        bswap: in.u16_pow2.byte_swap,
        \\        bit_rev: in.u8_val.bit_reverse,
        \\        bool_u8: in.flag.to_u8,
        \\        bool_u64: in.flag.to_u64,
        \\        int_f32: in.u32_val.to_f32,
        \\        int_f64: in.u32_val.to_f64,
        \\        from_f32_bits: in.bits32.to_f32_bits,
        \\        from_f64_bits: in.bits64.to_f64_bits,
        \\        try_u8: in.u16_pow2.try_u8,
        \\        try_u16: in.u32_val.try_u16,
        \\        try_u32: in.u64_val.try_u32,
        \\        try_u64: in.i32_neg.try_u64,
        \\        try_i32: in.i64_val.try_i32,
        \\        try_i64: in.u64_val.try_i64,
        \\        trunc_u8: in.u16_pow2.trunc_u8,
        \\        trunc_u16: in.u64_val.trunc_u16,
        \\        trunc_u32: in.u64_val.trunc_u32,
        \\        ascii_ok,
        \\        lowered: in.ch_upper.to_lower,
        \\        uppered: in.ch_lower.to_upper,
        \\        tag: in.mode.tag_name,
        \\        vec_max: vec.reduce_max,
        \\        vec_min: vec.reduce_min,
        \\        vec_add: vec.reduce_add,
        \\        vec_or: vec.reduce_or,
        \\        vec_and: vec.reduce_and,
        \\        type_consts_ok,
        \\        shadow_ok: user_obj.is_null
        \\    }
        \\}
        \\
        \\function narrowIf(x: u64?): u64 {
        \\    if (x.is_not_null) {
        \\        return x + 2
        \\    }
        \\
        \\    return 0
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "BP-1 all snake_case properties runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const list = [_]u64{ 10, 20, 30 };
        \\    const bits32: u32 = @bitCast(@as(f32, 1.5));
        \\    const bits64: u64 = @bitCast(@as(f64, -42.25));
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .opt_present = 41,
        \\        .opt_absent = null,
        \\        .opt_str_absent = null,
        \\        .opt_bool_absent = null,
        \\        .list = &list,
        \\        .padded = "  hi  ",
        \\        .blank = " \t\n",
        \\        .u8_val = 0b10110000,
        \\        .u16_pow2 = 0x0100,
        \\        .u32_val = 5,
        \\        .u64_val = 0x12345,
        \\        .i32_neg = -7,
        \\        .i32_pos = 0,
        \\        .i64_val = -42,
        \\        .f64_int = 3.0,
        \\        .f64_inf = std.math.inf(f64),
        \\        .f64_nan = std.math.nan(f64),
        \\        .flag = true,
        \\        .bits32 = bits32,
        \\        .bits64 = bits64,
        \\        .ch_upper = 'A',
        \\        .ch_lower = 'z',
        \\        .ch_digit = '7',
        \\        .ch_hex = 'f',
        \\        .ch_ws = ' ',
        \\        .mode = .{ .Fast = 9 },
        \\    });
        \\    try std.testing.expect(out.opt_ok);
        \\    try std.testing.expectEqual(@as(u64, 0), out.opt_or_zero);
        \\    try std.testing.expectEqualStrings("", out.opt_or_empty);
        \\    try std.testing.expect(!out.opt_or_false);
        \\    try std.testing.expect(out.opt_or_true);
        \\    try std.testing.expectEqual(@as(u64, 42), out.narrow_ternary);
        \\    try std.testing.expectEqual(@as(u64, 43), out.narrow_if);
        \\    try std.testing.expect(out.seq_empty);
        \\    try std.testing.expect(out.seq_not_empty);
        \\    try std.testing.expect(out.seq_single);
        \\    try std.testing.expectEqual(@as(?u64, 2), out.seq_last_idx);
        \\    try std.testing.expectEqualStrings("hi  ", out.trim_start);
        \\    try std.testing.expectEqualStrings("  hi", out.trim_end);
        \\    try std.testing.expect(out.str_blank);
        \\    try std.testing.expect(out.str_not_blank);
        \\    try std.testing.expect(out.num_ok);
        \\    try std.testing.expect(out.flt_ok);
        \\    try std.testing.expect(out.pow2);
        \\    try std.testing.expectEqual(@as(u8, 7), out.clz);
        \\    try std.testing.expectEqual(@as(u8, 8), out.ctz);
        \\    try std.testing.expectEqual(@as(u8, 2), out.ones);
        \\    try std.testing.expectEqual(@as(u16, @byteSwap(@as(u16, 0x0100))), out.bswap);
        \\    try std.testing.expectEqual(@as(u8, @bitReverse(@as(u8, 0b10110000))), out.bit_rev);
        \\    try std.testing.expectEqual(@as(u8, 1), out.bool_u8);
        \\    try std.testing.expectEqual(@as(u64, 1), out.bool_u64);
        \\    try std.testing.expectEqual(@as(f32, 5.0), out.int_f32);
        \\    try std.testing.expectEqual(@as(f64, 5.0), out.int_f64);
        \\    try std.testing.expectEqual(bits32, @as(u32, @bitCast(out.from_f32_bits)));
        \\    try std.testing.expectEqual(bits64, @as(u64, @bitCast(out.from_f64_bits)));
        \\    try std.testing.expectEqual(@as(?u8, null), out.try_u8);
        \\    try std.testing.expectEqual(@as(?u16, 5), out.try_u16);
        \\    try std.testing.expectEqual(@as(?u32, 0x12345), out.try_u32);
        \\    try std.testing.expectEqual(@as(?u64, null), out.try_u64);
        \\    try std.testing.expectEqual(@as(?i32, -42), out.try_i32);
        \\    try std.testing.expectEqual(@as(?i64, 0x12345), out.try_i64);
        \\    try std.testing.expectEqual(@as(u8, 0), out.trunc_u8);
        \\    try std.testing.expectEqual(@as(u16, 0x2345), out.trunc_u16);
        \\    try std.testing.expectEqual(@as(u32, 0x12345), out.trunc_u32);
        \\    try std.testing.expect(out.ascii_ok);
        \\    try std.testing.expectEqual(@as(u8, 'a'), out.lowered);
        \\    try std.testing.expectEqual(@as(u8, 'Z'), out.uppered);
        \\    try std.testing.expectEqualStrings("Fast", out.tag);
        \\    try std.testing.expectEqual(@as(u32, 7), out.vec_max);
        \\    try std.testing.expectEqual(@as(u32, 1), out.vec_min);
        \\    try std.testing.expectEqual(@as(u32, 16), out.vec_add);
        \\    try std.testing.expectEqual(@as(u32, 7), out.vec_or);
        \\    try std.testing.expectEqual(@as(u32, 1), out.vec_and);
        \\    try std.testing.expect(out.type_consts_ok);
        \\    try std.testing.expect(out.shadow_ok);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const unsafe_src =
        \\export type Input = u8[]
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return in.unsafe_utf8_string
        \\}
    ;

    const unsafe_res = try compiler.compile(allocator, unsafe_src, "std/src/bp1_unsafe_utf8.zx");

    switch (unsafe_res) {
        .diagnostic => |issue| {
            defer unsafe_res.deinit(allocator);
            std.debug.print("unexpected compile diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |raw| {
            const zcode = try allocator.allocSentinel(u8, raw.len, 0);

            defer allocator.free(zcode);
            @memcpy(zcode, raw);
            allocator.free(raw);

            var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

            defer ast.deinit(allocator);

            try std.testing.expectEqual(@as(usize, 0), ast.errors.len);

            const unsafe_runner =
                \\const std = @import("std");
                \\const gen = @import("gen.zig");
                \\
                \\test "BP-1 unsafe_utf8_string runtime" {
                \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
                \\    defer arena.deinit();
                \\    const input = "hello";
                \\    const out = try gen.executeIn(arena.allocator(), input);
                \\    try std.testing.expectEqualStrings("hello", out);
                \\    try std.testing.expectEqual(@intFromPtr(input.ptr), @intFromPtr(out.ptr));
                \\}
            ;

            try runGeneratedRunner(allocator, zcode, unsafe_runner);
        },
    }

    const unsafe_neg = try compiler.compile(allocator, unsafe_src, "app/src/bp1_unsafe_utf8.zx");

    defer unsafe_neg.deinit(allocator);

    switch (unsafe_neg) {
        .source => return error.TestExpectedCompileError,
        .diagnostic => |issue| {
            try std.testing.expectEqual(.capability, issue.code);
            try std.testing.expect(std.mem.indexOf(u8, issue.message, "std/src/") != null);
        },
    }
}

test "BP-1: RX <If> .is_null/.is_not_null narrowing and snake_case builtin property inference" {
    const allocator = std.testing.allocator;

    const types_src =
        \\export enum Mode { Fast(u64), Idle }
        \\
        \\export type UserObjSnake = { is_null: bool }
        \\
        \\export type Req = {
        \\    opt?: u64,
        \\    alt?: u64,
        \\    opt_num?: u64,
        \\    opt_str?: string,
        \\    opt_flag?: bool,
        \\    items: u64[],
        \\    num: u32,
        \\    ch: u8,
        \\    mode: Mode,
        \\    user_obj: UserObjSnake
        \\}
        \\
        \\export type Res = {
        \\    narrowed: u64,
        \\    alt_narrowed: u64,
        \\    items_empty: bool,
        \\    items_not_empty: bool,
        \\    opt_zero: u64,
        \\    opt_empty: string,
        \\    opt_false: bool,
        \\    opt_true: bool,
        \\    is_zero: bool,
        \\    is_pos: bool,
        \\    is_ascii: bool,
        \\    tag: string,
        \\    u8_bits: u64,
        \\    u64_bytes: u64,
        \\    shadow_ok: bool
        \\}
    ;

    const main_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Req} out={T.Res} />
        \\
        \\    <If on={$in.opt.is_not_null && !$in.alt.is_null}>
        \\        <Return
        \\            value={{
        \\                narrowed: $in.opt + 1,
        \\                alt_narrowed: $in.alt + 2,
        \\                items_empty: $in.items.is_empty,
        \\                items_not_empty: $in.items.is_not_empty,
        \\                opt_zero: $in.opt_num.or_zero,
        \\                opt_empty: $in.opt_str.or_empty,
        \\                opt_false: $in.opt_flag.or_false,
        \\                opt_true: $in.opt_flag.or_true,
        \\                is_zero: $in.num.is_zero,
        \\                is_pos: $in.num.is_positive,
        \\                is_ascii: $in.ch.is_ascii,
        \\                tag: $in.mode.tag_name,
        \\                u8_bits: u8.bit_width,
        \\                u64_bytes: u64.byte_size,
        \\                shadow_ok: $in.user_obj.is_null
        \\            }}
        \\        />
        \\    </If>
        \\
        \\    <Return
        \\        value={{
        \\            narrowed: 0,
        \\            alt_narrowed: 0,
        \\            items_empty: $in.items.is_empty,
        \\            items_not_empty: $in.items.is_not_empty,
        \\            opt_zero: $in.opt_num.or_zero,
        \\            opt_empty: $in.opt_str.or_empty,
        \\            opt_false: $in.opt_flag.or_false,
        \\            opt_true: $in.opt_flag.or_true,
        \\            is_zero: $in.num.is_zero,
        \\            is_pos: $in.num.is_positive,
        \\            is_ascii: $in.ch.is_ascii,
        \\            tag: $in.mode.tag_name,
        \\            u8_bits: u8.bit_width,
        \\            u64_bytes: u64.byte_size,
        \\            shadow_ok: $in.user_obj.is_null
        \\        }}
        \\    />
        \\</Module>
    ;

    const rx_code = try compileRx(allocator, main_rx, &.{.{ .path = "types.zx", .source = types_src }});

    defer allocator.free(rx_code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "BP-1 RX snake_case runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const items = [_]u64{ 1, 2 };
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .opt = 41,
        \\        .alt = 8,
        \\        .opt_num = 41,
        \\        .opt_str = null,
        \\        .opt_flag = null,
        \\        .items = &items,
        \\        .num = 5,
        \\        .ch = 'A',
        \\        .mode = .{ .Fast = 3 },
        \\        .user_obj = .{ .is_null = true },
        \\    });
        \\    try std.testing.expectEqual(@as(u64, 42), out.narrowed);
        \\    try std.testing.expectEqual(@as(u64, 10), out.alt_narrowed);
        \\    try std.testing.expect(!out.items_empty);
        \\    try std.testing.expect(out.items_not_empty);
        \\    try std.testing.expectEqual(@as(u64, 41), out.opt_zero);
        \\    try std.testing.expectEqualStrings("", out.opt_empty);
        \\    try std.testing.expect(!out.opt_false);
        \\    try std.testing.expect(out.opt_true);
        \\    try std.testing.expect(!out.is_zero);
        \\    try std.testing.expect(out.is_pos);
        \\    try std.testing.expect(out.is_ascii);
        \\    try std.testing.expectEqualStrings("Fast", out.tag);
        \\    try std.testing.expectEqual(@as(u64, 8), out.u8_bits);
        \\    try std.testing.expectEqual(@as(u64, 8), out.u64_bytes);
        \\    try std.testing.expect(out.shadow_ok);
        \\
        \\    const empty = [_]u64{};
        \\    const fallback = try gen.executeIn(arena.allocator(), .{
        \\        .opt = null,
        \\        .alt = 8,
        \\        .opt_num = null,
        \\        .opt_str = "ok",
        \\        .opt_flag = false,
        \\        .items = &empty,
        \\        .num = 0,
        \\        .ch = 200,
        \\        .mode = .Idle,
        \\        .user_obj = .{ .is_null = false },
        \\    });
        \\    try std.testing.expectEqual(@as(u64, 0), fallback.narrowed);
        \\    try std.testing.expectEqual(@as(u64, 0), fallback.alt_narrowed);
        \\    try std.testing.expect(fallback.items_empty);
        \\    try std.testing.expect(!fallback.items_not_empty);
        \\    try std.testing.expectEqual(@as(u64, 0), fallback.opt_zero);
        \\    try std.testing.expectEqualStrings("ok", fallback.opt_empty);
        \\    try std.testing.expect(!fallback.opt_false);
        \\    try std.testing.expect(!fallback.opt_true);
        \\    try std.testing.expect(fallback.is_zero);
        \\    try std.testing.expect(!fallback.is_pos);
        \\    try std.testing.expect(!fallback.is_ascii);
        \\    try std.testing.expectEqualStrings("Idle", fallback.tag);
        \\    try std.testing.expect(!fallback.shadow_ok);
        \\}
    ;

    try runGeneratedRunner(allocator, rx_code, runner_code);
}

test "BP-4: legacy camelCase builtin properties are rejected across all 9 categories and RX" {
    const allocator = std.testing.allocator;

    const legacy_zx_cases = [_][]const u8{
        "export type Input = u64?\nexport type Output = bool\nexport default function (in: Input): Output { return in.isNull }\n",
        "export type Input = u64?\nexport type Output = bool\nexport default function (in: Input): Output { return in.isNotNull }\n",
        "export type Input = u64?\nexport type Output = u64\nexport default function (in: Input): Output { return in.orZero }\n",
        "export type Input = u64[]\nexport type Output = bool\nexport default function (in: Input): Output { return in.isEmpty }\n",
        "export type Input = u64[]\nexport type Output = u64?\nexport default function (in: Input): Output { return in.lastIndex }\n",
        "export type Input = string\nexport type Output = string\nexport default function (in: Input): Output { return in.trimmedStart }\n",
        "export type Input = u64\nexport type Output = bool\nexport default function (in: Input): Output { return in.isZero }\n",
        "export type Input = f64\nexport type Output = bool\nexport default function (in: Input): Output { return in.isFinite }\n",
        "export type Input = u64\nexport type Output = bool\nexport default function (in: Input): Output { return in.isPowerOfTwo }\n",
        "export type Input = u16\nexport type Output = u16\nexport default function (in: Input): Output { return in.byteSwap }\n",
        "export type Input = u8\nexport type Output = u8\nexport default function (in: Input): Output { return in.bitReverse }\n",
        "export type Input = bool\nexport type Output = u8\nexport default function (in: Input): Output { return in.toU8 }\n",
        "export type Input = u64\nexport type Output = f64\nexport default function (in: Input): Output { return in.toF64Bits }\n",
        "export type Input = u32\nexport type Output = u8?\nexport default function (in: Input): Output { return in.tryU8 }\n",
        "export type Input = u32\nexport type Output = u8\nexport default function (in: Input): Output { return in.truncU8 }\n",
        "export type Input = u8\nexport type Output = bool\nexport default function (in: Input): Output { return in.isAscii }\n",
        "export type Input = u8\nexport type Output = u8\nexport default function (in: Input): Output { return in.toLower }\n",
        "export enum Mode { Fast(u64), Idle }\nexport type Input = Mode\nexport type Output = string\nexport default function (in: Input): Output { return in.tagName }\n",
        "export type Input = void\nexport type Output = u32\nexport default function (in: Input): Output { const v: Vec<u32, 4> = [1, 2, 3, 4]\n return v.reduceMax }\n",
        "export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output { return u8.bitWidth }\n",
        "export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output { return u64.byteSize }\n",
    };

    for (legacy_zx_cases) |src| {
        const res = try compiler.compile(allocator, src, "bp4_legacy_reject.zx");

        defer res.deinit(allocator);

        if (res != .diagnostic) {
            std.debug.print("expected legacy camelCase property to fail compilation:\n{s}\n", .{src});

            return error.TestExpectedCompileError;
        }
    }

    const legacy_rx_types =
        \\export type Req = { opt?: u64, items: u64[] }
        \\export type Res = bool
    ;

    const legacy_rx_cases = [_][]const u8{
        "<Module><Type from=\"types\" as=\"T\" /><Args in={T.Req} out={T.Res} /><Return value={$in.opt.isNotNull} /></Module>",
        "<Module><Type from=\"types\" as=\"T\" /><Args in={T.Req} out={T.Res} /><Return value={$in.items.isEmpty} /></Module>",
    };

    for (legacy_rx_cases) |rx_src| {
        var parsed = try rx.parseXml(allocator, rx_src);

        defer parsed.deinit();

        try std.testing.expect(parsed.value == .node);

        var inferred = try rx_analysis.project.infer(allocator, .{
            .entry = "main.rx",
            .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
            .sources = &.{.{ .path = "types.zx", .source = legacy_rx_types }},
        });

        defer inferred.deinit();

        if (inferred.value != .diagnostic) {
            std.debug.print("expected legacy camelCase RX property to fail inference:\n{s}\n", .{rx_src});

            return error.TestExpectedRxError;
        }
    }
}
