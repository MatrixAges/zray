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
        \\        - empty.first.isNull
        \\        - and empty.second.isNull
        \\        - and empty.third.isNull
        \\        - and empty.fourth.isNull
        \\        - and empty.fifth.isNull
        \\        - and empty.sixth.isNull
        \\        - and empty.last.isNull
        \\        - and empty.last(0).isNull
        \\        - and empty.last(1).isNull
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
        \\        oob_last_zero: xs.last(0).isNull,
        \\        oob_last_seven: xs.last(7).isNull,
        \\        str_first: s.first ?? 0,
        \\        str_last: s.last ?? 0,
        \\        str_dyn: s.last(in.n) ?? 0,
        \\        str_oob: "".first.isNull && "".last(1).isNull,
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
        \\    legacy_pick: { a: u64, b: u64 },
        \\    legacy_omit: { a: u64, b: u64 },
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
        \\        legacy_pick: in.pick(["a", "b"]),
        \\        legacy_omit: in.omit(["c"]),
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
        \\    legacy_pick: { a: u64, b: u64 },
        \\    legacy_omit: { a: u64, b: u64 },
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
        \\        legacy_pick: in.pick(["a", "b"]),
        \\        legacy_omit: in.omit(["c"]),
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
        \\    try std.testing.expectEqual(@as(u64, 1), out.legacy_pick.a);
        \\    try std.testing.expectEqual(@as(u64, 2), out.legacy_omit.b);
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

    try expectCompileError(allocator, neg_dup, "duplicate");
    try expectCompileError(allocator, neg_unknown, "unknown");
    try expectCompileError(allocator, neg_non_lit, "string literal");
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
        \\    const a: u64 = x.isNotNull ? x + 1 : 0
        \\    const b: u64 = !y.isNull ? y + 2 : 0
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
        \\    if (x.isNotNull) {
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
        \\export type UserObj = { isNull: bool }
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
        \\    const u: UserObj = { isNull: true }
        \\    const f_zero: f64? = null
        \\
        \\    const defaults_ok = (
        \\        - in.opt.orZero == 0
        \\        - and f_zero.orZero == 0.0
        \\        - and in.sopt.orEmpty == ""
        \\        - and in.lopt.orEmpty.isEmpty
        \\        - and !in.bopt.orFalse
        \\        - and in.bopt.orTrue
        \\    )
        \\
        \\    const three_odd: i32 = -3
        \\    const zero_i: i64 = 0
        \\
        \\    const num_ok = (
        \\        - zero_i.isZero
        \\        - and in.neg_num.isNotZero
        \\        - and (!in.neg_num.isPositive)
        \\        - and in.neg_num.isNegative
        \\        - and (!in.neg_num.isNonNegative)
        \\        - and in.neg_num.isNonPositive
        \\        - and three_odd.isOdd
        \\        - and (!three_odd.isEven)
        \\        - and (4).isEven
        \\    )
        \\
        \\    const nan_v: f64 = 0.0 / 0.0
        \\
        \\    const nan_ok = (
        \\        - nan_v.isNaN
        \\        - and !nan_v.isNotNaN
        \\        - and in.flt.isNotNaN
        \\        - and in.flt.isPositive
        \\    )
        \\
        \\    const b_hex: u8 = 102
        \\    const b_ws: u8 = 32
        \\    const ascii_zero: u8 = 48
        \\
        \\    const byte_ok = (
        \\        - in.byte.isAscii
        \\        - and b_hex.isHexDigit
        \\        - and b_hex.isAlpha
        \\        - and b_hex.isAlnum
        \\        - and b_hex.isLower
        \\        - and !b_hex.isUpper
        \\        - and !b_hex.isDigit
        \\        - and b_ws.isWhitespace
        \\        - and ascii_zero.isDigit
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
        \\        - m.isNotEmpty
        \\        - and !m.isEmpty
        \\        - and empty_map.isEmpty
        \\        - and s.isNotEmpty
        \\        - and empty_set.isEmpty
        \\    )
        \\
        \\    const empty_list: u64[] = []
        \\    const single_list: u64[] = [9]
        \\
        \\    const seq_ok = (
        \\        - empty_list.isEmpty
        \\        - and !empty_list.isNotEmpty
        \\        - and in.xs.isNotEmpty
        \\        - and single_list.isSingle
        \\        - and !in.xs.isSingle
        \\        - and empty_list.tail.isEmpty
        \\        - and empty_list.init.isEmpty
        \\        - and "".tail.isEmpty
        \\        - and "".init.isEmpty
        \\        - and in.txt.tail == "bc"
        \\        - and in.txt.init == "ab"
        \\    )
        \\
        \\    const consts_ok = (
        \\        - u8.min == 0
        \\        - and u8.max == 255
        \\        - and u8.bitWidth == 8
        \\        - and u8.byteSize == 1
        \\        - and u16.max == 65535
        \\        - and u32.max == 4294967295
        \\        - and i32.max == 2147483647
        \\        - and i64.min < 0
        \\        - and i64.max > 0
        \\        - and f32.bitWidth == 32
        \\        - and f32.byteSize == 4
        \\        - and f64.bitWidth == 64
        \\        - and f64.byteSize == 8
        \\    )
        \\
        \\    const upper_a: u8 = 65
        \\    const lower_a: u8 = 97
        \\
        \\    return {
        \\        defaults_ok,
        \\        shadow_ok: u.isNull,
        \\        num_ok,
        \\        nan_ok,
        \\        sign_i: in.neg_num.sign,
        \\        sign_f: (-5.5).sign,
        \\        byte_ok,
        \\        to_lower: upper_a.toLower,
        \\        to_upper: lower_a.toUpper,
        \\        bool_not: in.flag.not,
        \\        seq_ok,
        \\        tail_len: in.xs.tail.length,
        \\        init_len: in.xs.init.length,
        \\        last_idx: in.xs.lastIndex ?? 99,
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
        \\    return in.x.isNull
        \\}
    ;
    const neg_obj_non_opt =
        \\export type Input = { x: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.isNotNull
        \\}
    ;
    const neg_unsigned_neg =
        \\export type Input = { x: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.x.isNegative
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
        \\    return in.s.orZero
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

test "RX: <If> .isNull/.isNotNull narrowing, variadic pick/omit, builtin properties, and type constants" {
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
        \\    <If on={$in.user.isNotNull && !$in.alt.isNull}>
        \\        <Return
        \\            value={{
        \\                narrowed: $in.user + 1,
        \\                alt_narrowed: $in.alt + 2,
        \\                has_items: $in.items.isNotEmpty,
        \\                first_item: $in.items.first.orZero,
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
        \\            has_items: $in.items.isNotEmpty,
        \\            first_item: $in.items.first.orZero,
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
        \\    <Return value={$in.drop.isNull} />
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

    try expectRxError(allocator, rx_neg_non_opt, &.{.{ .path = "types.zx", .source = types_src }}, "optional type");
    try expectRxError(allocator, rx_neg_tup_oob, &.{.{ .path = "types.zx", .source = types_src }}, "out of bounds");
}
