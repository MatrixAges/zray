const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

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

fn compileSingle(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    return compileProject(allocator, &.{.{ .path = "main.zx", .source = source }});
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
        std.debug.print("unexpected rx diagnostic ({s}) at {s}:{d}:{d}: {s}\n", .{
            inferred.value.diagnostic.code,
            inferred.value.diagnostic.path,
            inferred.value.diagnostic.location.line,
            inferred.value.diagnostic.location.column,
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

fn expectCompileErrorProject(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    expected_tag: ?[]const u8,
    expected_substr: []const u8,
) !void {
    var result = try compiler.analyzeProject(
        allocator,
        sources,
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    switch (result.value) {
        .ir => {
            std.debug.print("expected compile error ('{s}'), but compiled cleanly\n", .{expected_substr});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (std.mem.eql(u8, @tagName(issue.code), "spacing")) {
                std.debug.print("negative test unexpectedly failed spacing lint ({s})\n", .{issue.message});

                return error.TestUnexpectedDiagnosticCode;
            }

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

fn expectCompileError(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected_tag: ?[]const u8,
    expected_substr: []const u8,
) !void {
    return expectCompileErrorProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        expected_tag,
        expected_substr,
    );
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
            std.debug.print("expected rx compile error ('{s}'), but compiled cleanly\n", .{expected_substr});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (std.mem.eql(u8, issue.code, "spacing")) {
                std.debug.print("rx negative test unexpectedly failed spacing lint ({s})\n", .{issue.message});

                return error.TestUnexpectedDiagnostic;
            }

            if (expected_substr.len > 0 and std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print("rx diagnostic mismatch: expected '{s}', got '{s}' ({s})\n", .{
                    expected_substr,
                    issue.message,
                    issue.code,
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

test "file-private helpers: 1 to 3 params, DAG order independence, and zero ownership conflicts" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    a: u64,
        \\    b: u64,
        \\    c: u64
        \\}
        \\
        \\export type Output = {
        \\    combined: u64,
        \\    tripled: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        combined: computeAll(in.a, in.b, in.c),
        \\        tripled: tripleVal(in.a)
        \\    }
        \\}
        \\
        \\function computeAll(x: u64, y: u64, z: u64): u64 {
        \\    return addScaled(x, y) + z
        \\}
        \\
        \\function tripleVal(v: u64): u64 {
        \\    return addScaled(v, v * 2)
        \\}
        \\
        \\function addScaled(p: u64, q: u64): u64 {
        \\    return p * 10 + q
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "private helper dag execution" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .a = 4, .b = 5, .c = 6 });
        \\    try std.testing.expectEqual(@as(u64, 51), out.combined);
        \\    try std.testing.expectEqual(@as(u64, 48), out.tripled);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "file-private helpers: four and five positional parameters" {
    const allocator = std.testing.allocator;

    const code = try compileSingle(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return sumFive(in, 1, 2, 3, 4)
        \\}
        \\
        \\function sumFive(a: u64, b: u64, c: u64, d: u64, e: u64): u64 {
        \\    return sumFour(a, b, c, d) + e
        \\}
        \\
        \\function sumFour(a: u64, b: u64, c: u64, d: u64): u64 {
        \\    return a + b + c + d
        \\}
    );

    defer allocator.free(code);
}

test "file-private helpers: loop, match, collections, imports, try, constants, and recursive default" {
    const allocator = std.testing.allocator;

    const dep_source =
        \\export const factor: u64 = 3
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in * factor
        \\}
    ;

    const main_source =
        \\import scale from "./dep"
        \\import { factor } from "./dep"
        \\
        \\export const base_offset: u64 = 1
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function mainLoop(in: Input): Output {
        \\    if (in == 0) {
        \\        const bonus = safeBonus([2, 4, 6], 1) ?? 0
        \\
        \\        return base_offset + bonus
        \\    }
        \\
        \\    return 10 + mainLoop(0) + scale(in)
        \\}
        \\
        \\function safeBonus(items: u64[], idx: u64): u64? {
        \\    const chosen = match {
        \\        idx < items.length => items[idx],
        \\        _ => 0
        \\    }
        \\
        \\    const acc = loop({
        \\        pos: 0,
        \\        sum: 0
        \\    }, {
        \\        while: s => s.pos < items.length,
        \\        next: s => {
        \\            s.sum += items[s.pos]
        \\            s.pos += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    if (acc == 0) {
        \\        return null
        \\    }
        \\
        \\    return acc + chosen + factor
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "main.zx", .source = main_source },
        .{ .path = "dep.zx", .source = dep_source },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "rich language features in private helper and recursive default" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const r0 = try gen.executeIn(arena.allocator(), 0);
        \\    const r2 = try gen.executeIn(arena.allocator(), 2);
        \\    // acc = 12, chosen = 4, factor = 3 => safeBonus = 19, base_offset = 1 => mainLoop(0) = 20
        \\    try std.testing.expectEqual(@as(u64, 20), r0);
        \\    // 10 + 20 + scale(2) = 30 + 6 = 36
        \\    try std.testing.expectEqual(@as(u64, 36), r2);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "file-private helpers: zig visibility exports only default and emits private helpers without pub" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return mixTwo(in, 3) + mixTwo(in + 1, 2)
        \\}
        \\
        \\function mixTwo(a: u64, count: u64): u64 {
        \\    return loop({
        \\        i: 0,
        \\        acc: a
        \\    }, {
        \\        while: s => s.i < count,
        \\        next: s => {
        \\            s.acc += s.i + 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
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

    try std.testing.expectEqual(@as(usize, 0), result.public_functions.len);
    try std.testing.expectEqual(@as(u64, 1), result.value.ir.functions.count());

    const code = try compiler.zig.emit(allocator, result.value.ir);

    defer allocator.free(code);

    const has_pub = std.mem.indexOf(u8, code, "pub fn ") != null;
    const has_private_fn = std.mem.count(u8, code, "\nfn ") >= 1;

    if (!has_pub or !has_private_fn) {
        std.debug.print("unexpected emitted visibility (has_pub={}, has_private_fn={}):\n{s}\n", .{
            has_pub,
            has_private_fn,
            code,
        });

        return error.TestUnexpectedVisibility;
    }

    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, code, "pub fn mixTwo"));
}

test "file-private helpers: works inside RX mixed project when called by a zx module" {
    const allocator = std.testing.allocator;

    const rx_src =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="calc" in={$in} />
        \\    <Return value={$ctx.calc} />
        \\</Module>
    ;

    const calc_src =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return stepTwo(in, 5)
        \\}
        \\
        \\function stepTwo(a: u64, b: u64): u64 {
        \\    return stepOne(a) + b
        \\}
        \\
        \\function stepOne(v: u64): u64 {
        \\    return v * 4
        \\}
    ;

    const code = try compileRx(allocator, rx_src, &.{
        .{ .path = "calc.zx", .source = calc_src },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "rx calling zx module with private helpers" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 7);
        \\    try std.testing.expectEqual(@as(u64, 33), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "file-private helpers: SemanticCache reuses unaffected caller and reflects private body edits" {
    const allocator = std.testing.allocator;
    var cache = compiler.project.SemanticCache.init(allocator);

    defer cache.deinit();

    const main_src =
        \\import helper from "./helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in) + 1
        \\}
    ;

    const helper_v1 =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return adjustValue(in, 10)
        \\}
        \\
        \\function adjustValue(v: u64, delta: u64): u64 {
        \\    return v + delta
        \\}
    ;

    const helper_v2 =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return adjustValue(in, 10)
        \\}
        \\
        \\function adjustValue(v: u64, delta: u64): u64 {
        \\    return v * 2 + delta
        \\}
    ;

    var first = try compiler.project.analyzeIncremental(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_v1 },
    }, .{ .entry = "main.zx", .root_dir = "/project" }, &cache);

    defer first.deinit();

    try std.testing.expect(first.value == .ir);
    try std.testing.expectEqual(@as(usize, 0), cache.reused);

    var second = try compiler.project.analyzeIncremental(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_v2 },
    }, .{ .entry = "main.zx", .root_dir = "/project" }, &cache);

    defer second.deinit();

    try std.testing.expect(second.value == .ir);
    try std.testing.expect(cache.reused >= 1);

    const code = try compiler.zig.emit(allocator, second.value.ir);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "semantic cache rebuild preserves edited private helper" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    // adjustValue(3, 10) = 3 * 2 + 10 = 16; main = 16 + 1 = 17
        \\    const out = try gen.executeIn(arena.allocator(), 3);
        \\    try std.testing.expectEqual(@as(u64, 17), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "file-private helpers: formatting reorders pre-default helpers and lint validates naming & style" {
    const allocator = std.testing.allocator;

    const pre_default =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\function preHelper(x: u64): u64 {
        \\    return x + 1
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return preHelper(in)
        \\}
    ;

    const rejected_style = try compiler.checkAndFormatSource(allocator, pre_default, "sample.zx");

    defer rejected_style.deinit(allocator);

    try std.testing.expect(rejected_style == .diagnostic);
    try std.testing.expectEqualStrings("style", @tagName(rejected_style.diagnostic.code));

    const formatted = try compiler.format(allocator, pre_default, "sample.zx");

    defer formatted.deinit(allocator);

    try std.testing.expect(formatted == .source);
    try std.testing.expect(std.mem.indexOf(u8, formatted.source, "export default function") != null);

    const default_pos = std.mem.indexOf(u8, formatted.source, "export default function").?;
    const helper_pos = std.mem.indexOf(u8, formatted.source, "function preHelper").?;

    try std.testing.expect(default_pos < helper_pos);

    const second_fmt = try compiler.checkAndFormatSource(allocator, formatted.source, "sample.zx");

    defer second_fmt.deinit(allocator);

    try std.testing.expect(second_fmt == .source);
    try std.testing.expectEqualStrings(formatted.source, second_fmt.source);

    const bad_fn_name =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return BadHelper(in)
        \\}
        \\
        \\function BadHelper(x: u64): u64 {
        \\    return x + 1
        \\}
    ;

    const bad_name_res = try compiler.checkAndFormatSource(allocator, bad_fn_name, "bad.zx");

    defer bad_name_res.deinit(allocator);

    try std.testing.expect(bad_name_res == .diagnostic);
    try std.testing.expectEqualStrings("naming", @tagName(bad_name_res.diagnostic.code));

    const bad_param_name =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return goodHelper(in)
        \\}
        \\
        \\function goodHelper(badParam: u64): u64 {
        \\    return badParam + 1
        \\}
    ;

    const bad_param_res = try compiler.checkAndFormatSource(allocator, bad_param_name, "bad_param.zx");

    defer bad_param_res.deinit(allocator);

    try std.testing.expect(bad_param_res == .diagnostic);
    try std.testing.expectEqualStrings("naming", @tagName(bad_param_res.diagnostic.code));

    const bad_body_spacing =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return goodHelper(in)
        \\}
        \\
        \\function goodHelper(x: u64): u64 {
        \\    const a = x + 1
        \\    const b = a * 2
        \\
        \\    return b
        \\}
    ;

    const spacing_fmt = try compiler.checkAndFormatSource(allocator, bad_body_spacing, "spacing.zx");

    defer spacing_fmt.deinit(allocator);

    try std.testing.expect(spacing_fmt == .source);
    try std.testing.expect(std.mem.indexOf(u8, spacing_fmt.source, "const a = x + 1\n    const b = a * 2") != null);
}

test "file-private helpers: reject forbidden modifiers, signatures, cycles, unused helpers, and arity mismatches" {
    const allocator = std.testing.allocator;

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export function bad(x: u64): u64 {
        \\    return x
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in)
        \\}
    , "contract", "");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in)
        \\}
        \\
        \\async function bad(x: u64): u64 {
        \\    return x
        \\}
    , "contract", "");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in)
        \\}
        \\
        \\function bad<T>(x: T): T {
        \\    return x
        \\}
    , "contract", "generic");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(1)
        \\}
        \\
        \\function bad(): u64 {
        \\    return 1
        \\}
    , "type_mismatch", "takes no arguments");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(noop())
        \\}
        \\
        \\function noop(): void {
        \\    return
        \\}
        \\
        \\function bad(): u64 {
        \\    return 1
        \\}
    , "type_mismatch", "takes no arguments");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in, 1, 2, 3, 4, 5)
        \\}
        \\
        \\function bad(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64): u64 {
        \\    return a + b + c + d + e + f
        \\}
    , "contract", "at most 5 parameters");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad({ a: in })
        \\}
        \\
        \\function bad({ a }: { a: u64 }): u64 {
        \\    return a
        \\}
    , "contract", "");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in)
        \\}
        \\
        \\function bad($store: u64): u64 {
        \\    return $store
        \\}
    , "contract", "cannot access shared state");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in)
        \\}
        \\
        \\function bad(x: u64): u64 requires: x > 0 {
        \\    return x
        \\}
    , "contract", "contracts");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return rec(in)
        \\}
        \\
        \\function rec(x: u64): u64 {
        \\    return rec(x - 1)
        \\}
    , "contract", "cycle");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return ping(in)
        \\}
        \\
        \\function ping(x: u64): u64 {
        \\    return pong(x)
        \\}
        \\
        \\function pong(y: u64): u64 {
        \\    return ping(y)
        \\}
    , "contract", "cycle");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function mainLoop(in: Input): Output {
        \\    if (in == 0) {
        \\        return 1
        \\    }
        \\
        \\    return caller(in)
        \\}
        \\
        \\function caller(x: u64): u64 {
        \\    return mainLoop(x - 1)
        \\}
    , "contract", "cycle");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
        \\function dead(x: u64): u64 {
        \\    return x + 1
        \\}
    , "contract", "unused private function");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
        \\function deadA(x: u64): u64 {
        \\    return deadB(x)
        \\}
        \\
        \\function deadB(y: u64): u64 {
        \\    return y + 1
        \\}
    , "contract", "unused private function");

    try expectCompileError(allocator,
        \\export type Pair = [u64, u64]
        \\
        \\function dead(x: u64): u64 {
        \\    return x
        \\}
    , "contract", "");

    try expectCompileError(allocator,
        \\export type Input = [u64, u64]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return addPair(in)
        \\}
        \\
        \\function addPair(a: u64, b: u64): u64 {
        \\    return a + b
        \\}
    , null, "");

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return sumPair(in, 2)
        \\}
        \\
        \\function sumPair(pair: [u64, u64]): u64 {
        \\    return pair[0] + pair[1]
        \\}
    , null, "");

    const helper_with_priv =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return secret(in)
        \\}
        \\
        \\function secret(x: u64): u64 {
        \\    return x + 1
        \\}
    ;

    try expectCompileErrorProject(allocator, &.{
        .{
            .path = "main.zx",
            .source =
            \\import { secret } from "./helper"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return secret(in)
            \\}
            ,
        },
        .{ .path = "helper.zx", .source = helper_with_priv },
    }, null, "");

    try expectRxError(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="helper.secret" in={$in} />
        \\    <Return value={$ctx.secret} />
        \\</Module>
    ,
        &.{.{ .path = "helper.zx", .source = helper_with_priv }},
        "",
    );
}

test "file-private helpers: zero-parameter pure functions execution, throwing, and rejections" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Pair = {
        \\    tag: u64,
        \\    ok: bool
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    sum: u64,
        \\    tag: u64,
        \\    ok: bool,
        \\    bytes_len: u64,
        \\    caught: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    noop()
        \\
        \\    const pair = makePair()
        \\    const bytes = defaultBytes()
        \\
        \\    const [err, _] = try alwaysFail()
        \\
        \\    return {
        \\        sum: in + chainedBase(),
        \\        tag: pair.tag,
        \\        ok: pair.ok,
        \\        bytes_len: bytes.length,
        \\        caught: err.is_not_null
        \\    }
        \\}
        \\
        \\function baseSeed(): u64 {
        \\    return 40
        \\}
        \\
        \\function chainedBase(): u64 {
        \\    return baseSeed() + 2
        \\}
        \\
        \\function makePair(): Pair {
        \\    return {
        \\        tag: 7,
        \\        ok: true
        \\    }
        \\}
        \\
        \\function defaultBytes(): u8[] {
        \\    return [1, 2, 3]
        \\}
        \\
        \\function noop(): void {
        \\    return
        \\}
        \\
        \\function alwaysFail(): u64 {
        \\    throw error.ZeroParamBoom
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "zero-parameter private pure helpers" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 5);
        \\    try std.testing.expectEqual(@as(u64, 47), out.sum);
        \\    try std.testing.expectEqual(@as(u64, 7), out.tag);
        \\    try std.testing.expect(out.ok);
        \\    try std.testing.expectEqual(@as(u64, 3), out.bytes_len);
        \\    try std.testing.expect(out.caught);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
        \\function unusedZero(): u64 {
        \\    return 1
        \\}
    , "contract", "unused private function");

    try expectCompileError(allocator,
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return nowZero()
        \\}
        \\
        \\function nowZero(): u64 {
        \\    return clock.monotonicNs()
        \\}
    , "contract", "private pure functions cannot perform capability effects");
}

test "lint hints at a nested throw after a loop error flag without blocking" {
    const source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const res = loop({
        \\        i: 0,
        \\        err: 0
        \\    }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            if (s.i == 1) {
        \\                s.err = 1
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s
        \\    })
        \\
        \\    if (res.err.is_not_zero) {
        \\        if (in > 1) {
        \\            throw error.Bad
        \\        }
        \\    }
        \\
        \\    return res.i
        \\}
        \\
    ;

    try expectLintHint(source, "hint[prefer-loop-throw]", 1);
}

fn expectLintHint(source: []const u8, hint: []const u8, expected: usize) !void {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "nested.zx", .data = source });

    const path = try tmp.dir.realPathFileAlloc(io, "nested.zx", allocator);

    defer allocator.free(path);

    const result = try std.process.run(allocator, io, .{
        .argv = &.{ "../cli/zig-out/bin/zxc", "lint", path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });

    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    try std.testing.expect(result.term == .exited and result.term.exited == 0);

    const count = std.mem.count(u8, result.stdout, hint) + std.mem.count(u8, result.stderr, hint);

    try std.testing.expectEqual(expected, count);
}

const mark_source =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const words: u64[] = Array.filled(in + 1, 0)
    \\
    \\    return loop({
    \\        words,
    \\        i: 0
    \\    }, {
    \\        while: s => s.i < in,
    \\        next: s => {
    \\            s.words = bump(s.words, 0, 2)
    \\
    \\            if (s.i.is_even) {
    \\                s.words = mark(s.words, 0, 3)
    \\            }
    \\
    \\            s.words = mark(s.words, in + 1, 99)
    \\            s.i += 1
    \\        },
    \\        return: s => s.words[0]
    \\    })
    \\}
    \\
    \\function bump(words: u64[], idx: u64, val: u64): u64[] {
    \\    return words.with(idx, words[idx] + val)
    \\}
    \\
    \\function mark(words: u64[], idx: u64, val: u64): u64[] {
    \\    if (idx >= words.length) {
    \\        return words
    \\    }
    \\
    \\    return words.with(idx, words[idx] + val)
    \\}
    \\
;

test "repeated private slice updates reuse the initial allocation across branches and early returns" {
    const allocator = std.testing.allocator;
    const code = try compileSingle(allocator, mark_source);

    defer allocator.free(code);

    const fn_start = std.mem.indexOf(u8, code, "pub fn executeIn") orelse return error.TestUnexpectedResult;
    const fn_code = code[fn_start..];

    try std.testing.expect(std.mem.indexOf(u8, fn_code, ".dupe(") == null);
    try std.testing.expect(std.mem.indexOf(u8, fn_code, ".duplicate(") == null);

    try runGeneratedRunner(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "only the initial words buffer may allocate" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var limited = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = 1 });
        \\
        \\    const result = try gen.executeIn(limited.allocator(), 64);
        \\
        \\    try std.testing.expectEqual(@as(u64, 224), result);
        \\    try std.testing.expect(!limited.has_induced_failure);
        \\    try std.testing.expectEqual(@as(usize, 1), limited.alloc_index);
        \\}
    );
}

const cuts_source =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const cuts: u64[] = Array.filled(in + 1, 0)
    \\
    \\    return loop({
    \\        cuts,
    \\        i: 0
    \\    }, {
    \\        while: s => s.i < in,
    \\        next: s => {
    \\            s.cuts = insertCut(s.cuts, s.i + 1)
    \\            s.i += 1
    \\        },
    \\        return: s => s.cuts[in]
    \\    })
    \\}
    \\
    \\function insertCut(cuts: u64[], value: u64): u64[] {
    \\    return loop({
    \\        cuts,
    \\        i: 0
    \\    }, {
    \\        while: t => t.i < t.cuts.length,
    \\        next: t => {
    \\            t.cuts = t.cuts.with(t.i, t.cuts[t.i] + value)
    \\            t.i += 1
    \\        },
    \\        return: t => t.cuts
    \\    })
    \\}
    \\
;

test "private slice parameter feeds an inner loop without leaking its storage" {
    const allocator = std.testing.allocator;
    const code = try compileSingle(allocator, cuts_source);

    defer allocator.free(code);

    const fn_start = std.mem.indexOf(u8, code, "pub fn executeIn") orelse return error.TestUnexpectedResult;
    const fn_code = code[fn_start..];

    try std.testing.expect(std.mem.indexOf(u8, fn_code, ".dupe(") == null);
    try std.testing.expect(std.mem.indexOf(u8, fn_code, ".duplicate(") == null);
    try std.testing.expect(std.mem.indexOf(u8, fn_code, "reserveExclusive") == null);

    try runGeneratedRunner(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "nested slice updates" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var limited = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = 1 });
        \\
        \\    const result = try gen.executeIn(limited.allocator(), 8);
        \\
        \\    try std.testing.expectEqual(@as(u64, 36), result);
        \\    try std.testing.expect(!limited.has_induced_failure);
        \\    try std.testing.expectEqual(@as(usize, 1), limited.alloc_index);
        \\}
    );
}

test "borrowed slice hint distinguishes loop state writeback from borrowed and discarded updates" {
    const hint = "hint[borrowed-param-cow-copy]";

    try expectLintHint(mark_source, hint, 0);
    try expectLintHint(cuts_source, hint, 0);

    const source =
        \\export type Input = {
        \\    xs: u64[]
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = Array.filled(in.xs.length, 0)
        \\
        \\    return loop({
        \\        xs,
        \\        i: 0,
        \\        total: 0
        \\    }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.xs = mark(s.i, in.xs)
        \\            s.xs = adjust(s.xs, s.i)
        \\            s.total += mark(s.i, s.xs)[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
        \\
        \\function adjust(words: u64[], idx: u64): u64[] {
        \\    return words.with(idx, increment(words[idx]))
        \\}
        \\
        \\function increment(value: u64): u64 {
        \\    return value + 1
        \\}
        \\
        \\function mark(idx: u64, words: u64[]): u64[] {
        \\    return words.with(idx, 1)
        \\}
        \\
    ;

    try expectLintHint(source, hint, 3);
}
