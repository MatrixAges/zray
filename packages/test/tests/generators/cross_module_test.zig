const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn compileProjectSources(allocator: std.mem.Allocator, sources: []const compiler.project.Source, entry: []const u8) ![:0]u8 {
    var result = try compiler.analyzeProject(
        allocator,
        sources,
        .{ .entry = entry },
    );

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

        std.debug.print(
            "unexpected IR validation diagnostic ({s}): {s}\n",
            .{ @tagName(issue.code), issue.message },
        );

        return error.TestInvalidIr;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    for (result.public_functions) |item| {
        if (item.id) |fn_id| try exported.append(allocator, fn_id);
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(
        allocator,
        allocator,
        result.value.ir,
        exported.items,
    );

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    if (conflicts.len != 0) {
        std.debug.print("unexpected ownership conflicts ({d}):\n", .{conflicts.len});

        for (conflicts) |c| {
            std.debug.print("  kind={s} reason={s} target={s}\n", .{ @tagName(c.kind), @tagName(c.reason), c.target_name });
        }

        return error.TestUnexpectedOwnershipConflict;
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

test "generator G1b-2 pilot: cross-module evens.zx consumed in main.zx" {
    const allocator = std.testing.allocator;

    const evens_src =
        \\export type Input = {
        \\    limit: u64
        \\}
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    loop({
        \\        index: 0
        \\    }, {
        \\        while: state => state.index < in.limit,
        \\        next: state => {
        \\            yield state.index * 2
        \\            state.index += 1
        \\        }
        \\    })
        \\}
    ;

    const main_src =
        \\import evens from "./evens"
        \\
        \\export type Input = {
        \\    limit: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const total = evens({
        \\        limit: in.limit
        \\    })
        \\        .filter(value => value % 3 != 0)
        \\        .take(4)
        \\        .reduce((sum, value) => sum + value, 0)
        \\
        \\    return total
        \\}
    ;

    const code = try compileProjectSources(
        allocator,
        &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "evens.zx", .source = evens_src },
        },
        "main.zx",
    );

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "cross-module evens" {
        \\    // evens(10) -> 0,2,4,6,8,10,12... filter(%3 != 0) -> 2,4,8,10,14... take(4) -> 2+4+8+10 = 24
        \\    const out = try gen.executeIn(std.testing.allocator, .{ .limit = 10 });
        \\    try std.testing.expectEqual(@as(u64, 24), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

fn expectProjectError(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    entry: []const u8,
    expected_substr: []const u8,
) !void {
    var result = try compiler.analyzeProject(
        allocator,
        sources,
        .{ .entry = entry },
    );

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected compile diagnostic containing '{s}', but compiled cleanly\n", .{expected_substr});

        return error.TestExpectedCompileError;
    }

    if (std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
        std.debug.print(
            "expected diagnostic containing '{s}', got ({s}): {s}\n",
            .{ expected_substr, @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );

        return error.TestUnexpectedDiagnosticMessage;
    }
}

test "generator G1b-2: private helper/generator, in shadowing, capture, and zero-alloc scalar consumer" {
    const allocator = std.testing.allocator;

    const series_src =
        \\export type Input = {
        \\    limit: u64
        \\}
        \\
        \\export const scale: u64 = 10
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    loop({
        \\        i: 0
        \\    }, {
        \\        while: st => st.i < in.limit,
        \\        next: st => {
        \\            yield ...inner(st.i * 2)
        \\            st.i += 1
        \\        }
        \\    })
        \\}
        \\
        \\function bump(v: u64): u64 {
        \\    return v + scale
        \\}
        \\
        \\function inner(n: u64): Seq<u64> {
        \\    yield bump(n)
        \\    yield bump(n + 1)
        \\}
    ;

    const main_src =
        \\import series from "./series"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return series({
        \\        limit: 2
        \\    })
        \\        .map(x => x + in)
        \\        .reduce((a, b) => a + b, 0)
        \\}
    ;

    const code = try compileProjectSources(
        allocator,
        &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "series.zx", .source = series_src },
        },
        "main.zx",
    );

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "shadowing capture zero-alloc" {
        \\    var failing = std.testing.FailingAllocator.init(std.heap.page_allocator, .{ .fail_index = 0 });
        \\    // i=0 -> inner(0)->10,11; i=1 -> inner(2)->12,13; +3 each -> 13+14+15+16 = 58
        \\    const out = try gen.executeIn(failing.allocator(), 3);
        \\    try std.testing.expectEqual(@as(u64, 58), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator G1b-2: multi-hop forwarding with exported enum/constants and caller side imports" {
    const allocator = std.testing.allocator;

    const leaf_src =
        \\export enum Mode {
        \\    Fast,
        \\    Slow
        \\}
        \\
        \\export type Input = {
        \\    n: u64,
        \\    mode: Mode
        \\}
        \\
        \\export const base: u64 = 100
        \\
        \\export const offset: u64 = 5
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield step(in.n, in.mode)
        \\    yield step(in.n + 1, in.mode)
        \\}
        \\
        \\function step(x: u64, m: Mode): u64 {
        \\    return match m {
        \\        Mode.Fast => x + base,
        \\        _ => x + offset
        \\    }
        \\}
    ;

    const mid_src =
        \\import leaf from "./leaf"
        \\import { base, Mode } from "./leaf"
        \\
        \\export type Input = {
        \\    n: u64,
        \\    mode: Mode
        \\}
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield base
        \\
        \\    yield ...leaf({
        \\        n: in.n,
        \\        mode: in.mode
        \\    })
        \\}
    ;

    const main_src =
        \\import { base, Mode } from "./leaf"
        \\import mid from "./mid"
        \\
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    sum: u64,
        \\    collected: u64[],
        \\    base: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const sum = mid({
        \\        n: in,
        \\        mode: Mode.Slow
        \\    }).reduce((a, b) => a + b, 0)
        \\
        \\    const collected = mid({
        \\        n: in,
        \\        mode: Mode.Fast
        \\    }).collect()
        \\
        \\    return {
        \\        sum,
        \\        collected,
        \\        base
        \\    }
        \\}
    ;

    const code = try compileProjectSources(
        allocator,
        &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "mid.zx", .source = mid_src },
            .{ .path = "leaf.zx", .source = leaf_src },
        },
        "main.zx",
    );

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "multi-hop forwarding" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 7);
        \\    // Slow: 100 + (7+5) + (8+5) = 125
        \\    try std.testing.expectEqual(@as(u64, 125), out.sum);
        \\    // Fast: [100, 107, 108]
        \\    try std.testing.expectEqualSlices(u64, &.{ 100, 107, 108 }, out.collected);
        \\    try std.testing.expectEqual(@as(u64, 100), out.base);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator G1b-2: exported generator importing helper function and types" {
    const allocator = std.testing.allocator;

    const math_src =
        \\export type Pair = {
        \\    a: u64,
        \\    b: u64
        \\}
        \\
        \\export type Input = Pair
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.a * 10 + in.b
        \\}
    ;

    const gen_src =
        \\import combine from "./math"
        \\
        \\import type { Pair } from "./math"
        \\
        \\export type Input = Pair
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield combine(in)
        \\
        \\    yield combine({
        \\        a: in.b,
        \\        b: in.a
        \\    })
        \\}
    ;

    const main_src =
        \\import gen from "./gen"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return gen({
        \\        a: in,
        \\        b: in + 1
        \\    }).collect()
        \\}
    ;

    const code = try compileProjectSources(
        allocator,
        &.{
            .{ .path = "main.zx", .source = main_src },
            .{ .path = "gen.zx", .source = gen_src },
            .{ .path = "math.zx", .source = math_src },
        },
        "main.zx",
    );

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "imported helper inside generator" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 3);
        \\    try std.testing.expectEqualSlices(u64, &.{ 34, 43 }, out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator G1b-2: negative diagnostics across modules" {
    const allocator = std.testing.allocator;

    const ok_gen =
        \\export type Input = u64
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield in
        \\}
    ;

    // 1. Seq<T> escapes without terminal consumer
    try expectProjectError(
        allocator,
        &.{
            .{ .path = "main.zx", .source =
                \\import ok from "./ok"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const s = ok(in)
                \\
                \\    return 0
                \\}
            },
            .{ .path = "ok.zx", .source = ok_gen },
        },
        "main.zx",
        "Seq<T>",
    );

    // 2. Standalone generator module validates yield type even without consumer
    try expectProjectError(
        allocator,
        &.{
            .{ .path = "bad_gen.zx", .source =
                \\export type Input = u64
                \\
                \\export default function (in: Input): Seq<u64> {
                \\    yield "bad"
                \\}
            },
        },
        "bad_gen.zx",
        "type",
    );

    // 3. Exported generator cannot return expression
    try expectProjectError(
        allocator,
        &.{
            .{ .path = "bad_gen.zx", .source =
                \\export type Input = u64
                \\
                \\export default function (in: Input): Seq<u64> {
                \\    yield in
                \\
                \\    return in
                \\}
            },
        },
        "bad_gen.zx",
        "return",
    );

    // 4. Re-exporting generator module rejected
    try expectProjectError(
        allocator,
        &.{
            .{ .path = "main.zx", .source =
                \\import re from "./re"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    return re(in).reduce((a, b) => a + b, 0)
                \\}
            },
            .{ .path = "re.zx", .source =
                \\export { default } from "./ok"
            },
            .{ .path = "ok.zx", .source = ok_gen },
        },
        "main.zx",
        "generator",
    );

    // 5. Cross-module yield ... element type mismatch
    try expectProjectError(
        allocator,
        &.{
            .{ .path = "main.zx", .source =
                \\import outer from "./outer"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64[]
                \\
                \\export default function (in: Input): Output {
                \\    return outer(in).collect()
                \\}
            },
            .{ .path = "outer.zx", .source =
                \\import bad from "./str_gen"
                \\
                \\export type Input = u64
                \\
                \\export default function (in: Input): Seq<u64> {
                \\    yield ...bad(in)
                \\}
            },
            .{ .path = "str_gen.zx", .source =
                \\export type Input = u64
                \\
                \\export default function (in: Input): Seq<string> {
                \\    yield "hello"
                \\}
            },
        },
        "main.zx",
        "element",
    );
}

fn compileRxProject(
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
        std.debug.print("unexpected rx diagnostic: {s}: {s}\n", .{
            inferred.value.diagnostic.path,
            inferred.value.diagnostic.message,
        });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        defer issue.deinit();
        std.debug.print("invalid rx IR: {s}\n", .{issue.message});

        return error.TestInvalidRxIr;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    if (contract.entry_function) |entry_id| try exported.append(allocator, entry_id);

    for (contract.public_functions) |item| {
        if (item.id) |fn_id| try exported.append(allocator, fn_id);
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(
        allocator,
        allocator,
        contract.program,
        exported.items,
    );

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    if (conflicts.len != 0) {
        std.debug.print("unexpected rx ownership conflicts ({d}):\n", .{conflicts.len});

        for (conflicts) |c| {
            std.debug.print("  kind={s} reason={s} target={s}\n", .{ @tagName(c.kind), @tagName(c.reason), c.target_name });
        }

        return error.TestUnexpectedOwnershipConflict;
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

fn expectRxProjectError(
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
                std.debug.print(
                    "expected RX error containing '{s}', got ({s}): {s}\n",
                    .{ expected_substr, issue.code, issue.message },
                );

                return error.TestUnexpectedDiagnosticMessage;
            }
        },
    }
}

test "generator G1b-3: RX mixed project calls ZX consumer of cross-module Seq<T> generators with zero allocs" {
    const allocator = std.testing.allocator;

    const mid_src =
        \\export enum Mode {
        \\    Even,
        \\    Shifted
        \\}
        \\
        \\export type Result = {
        \\    total: u64,
        \\    tag: Mode
        \\}
        \\
        \\export type Input = {
        \\    limit: u64,
        \\    mode: Mode
        \\}
        \\
        \\export const base: u64 = 100
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    loop({
        \\        i: 0
        \\    }, {
        \\        while: st => st.i < in.limit,
        \\        next: st => {
        \\            const v = match in.mode {
        \\                Mode.Even => st.i * 2,
        \\                _ => st.i + base
        \\            }
        \\
        \\            yield v
        \\            st.i += 1
        \\        }
        \\    })
        \\}
    ;

    const evens_src =
        \\import { Mode, base } from "./mid"
        \\import mid from "./mid"
        \\
        \\export type Input = {
        \\    limit: u64,
        \\    mode: Mode
        \\}
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield base
        \\
        \\    yield ...inner(in.limit, in.mode)
        \\}
        \\
        \\function helper(v: u64): u64 {
        \\    return v + 1
        \\}
        \\
        \\function inner(limit: u64, mode: Mode): Seq<u64> {
        \\    yield helper(base)
        \\
        \\    yield ...mid({
        \\        limit,
        \\        mode
        \\    })
        \\}
    ;

    const sum_src =
        \\import evens from "./evens"
        \\import { Mode } from "./mid"
        \\
        \\import type { Result } from "./mid"
        \\
        \\export type Input = {
        \\    limit: u64,
        \\    mode: Mode
        \\}
        \\
        \\export type Output = Result
        \\
        \\export default function (in: Input): Output {
        \\    const total = evens({
        \\        limit: in.limit,
        \\        mode: in.mode
        \\    }).reduce((a, b) => a + b, 0)
        \\
        \\    return {
        \\        total,
        \\        tag: in.mode
        \\    }
        \\}
    ;

    const rx_src =
        \\<Module>
        \\    <Type from="./mid" as="Mid" />
        \\
        \\    <Args in={u64} out={Mid.Result} />
        \\
        \\    <Call
        \\        fn="sum"
        \\        in={{
        \\            limit: $in,
        \\            mode: Mid.Mode.Even
        \\        }}
        \\    />
        \\
        \\    <Return value={$ctx.sum} />
        \\</Module>
    ;

    const code = try compileRxProject(
        allocator,
        rx_src,
        &.{
            .{ .path = "mid.zx", .source = mid_src },
            .{ .path = "evens.zx", .source = evens_src },
            .{ .path = "sum.zx", .source = sum_src },
        },
    );

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "rx mixed cross-module generators" {
        \\    var failing = std.testing.FailingAllocator.init(std.heap.page_allocator, .{ .fail_index = 0 });
        \\    // evens(3, Even): base(100) + helper(base)(101) + mid(0, 2, 4) = 207
        \\    const out = try gen.executeValue(failing.allocator(), 3);
        \\    try std.testing.expectEqual(@as(u64, 207), out.total);
        \\    try std.testing.expect(out.tag == .Even);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator G1b-3: RX direct Call to exported generator module is rejected" {
    const allocator = std.testing.allocator;

    const evens_src =
        \\export type Input = u64
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield in
        \\}
    ;

    const rx_src =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="evens" in={$in} />
        \\
        \\    <Return value={$ctx.evens} />
        \\</Module>
    ;

    try expectRxProjectError(
        allocator,
        rx_src,
        &.{.{ .path = "evens.zx", .source = evens_src }},
        "executable ZX module",
    );
}
