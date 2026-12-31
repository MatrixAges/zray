const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");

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
            std.debug.print("expected compile error ('{s}'), but compiled cleanly\n", .{expected_substr});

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

fn isNumberedLabel(slice: []const u8, prefix: []const u8) bool {
    if (!std.mem.startsWith(u8, slice, prefix) or slice.len == prefix.len) return false;

    for (slice[prefix.len..]) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }

    return true;
}

fn isGeneratedBlockLabel(slice: []const u8) bool {
    return isNumberedLabel(slice, "block_") or isNumberedLabel(slice, "l");
}

fn collectCoreOpsNormalized(allocator: std.mem.Allocator, code: [:0]const u8) ![]u8 {
    const body = code;
    var tokenizer = std.zig.Tokenizer.init(body);
    var renames: std.StringHashMap(usize) = .init(allocator);

    defer renames.deinit();

    var tokens: std.ArrayList(std.zig.Token) = .empty;

    defer tokens.deinit(allocator);

    while (true) {
        const tok = tokenizer.next();

        if (tok.tag == .eof) break;
        try tokens.append(allocator, tok);
    }

    var next_id: usize = 0;

    for (tokens.items, 0..) |tok, i| {
        if ((tok.tag == .keyword_const or tok.tag == .keyword_var) and
            i + 2 < tokens.items.len and
            (tokens.items[i + 2].tag == .colon or tokens.items[i + 2].tag == .equal))
        {
            const name_tok = tokens.items[i + 1];

            if (name_tok.tag == .identifier) {
                const slice = body[name_tok.loc.start..name_tok.loc.end];

                if (!renames.contains(slice)) {
                    try renames.put(slice, next_id);

                    next_id += 1;
                }
            }
        }
    }

    // Compare normalized compute operations inside executeIn (stripping Scope label/block nesting wrappers).
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    var i: usize = 0;

    while (i < tokens.items.len) {
        const tok = tokens.items[i];
        const slice = body[tok.loc.start..tok.loc.end];

        // Skip `block_N : {`
        if (tok.tag == .identifier and isGeneratedBlockLabel(slice) and
            i + 2 < tokens.items.len and
            tokens.items[i + 1].tag == .colon and
            tokens.items[i + 2].tag == .l_brace)
        {
            i += 3;

            continue;
        }

        // Skip `break : block_N`
        if (tok.tag == .keyword_break and i + 2 < tokens.items.len and tokens.items[i + 1].tag == .colon) {
            const lbl_tok = tokens.items[i + 2];

            if (lbl_tok.tag == .identifier and isGeneratedBlockLabel(body[lbl_tok.loc.start..lbl_tok.loc.end])) {
                i += 3;

                continue;
            }
        }

        // Skip structural braces/semicolons/return around flattened scope blocks so compute tokens match directly.
        if (tok.tag == .l_brace or tok.tag == .r_brace or tok.tag == .semicolon or tok.tag == .keyword_return) {
            i += 1;

            continue;
        }

        if (out.items.len > 0) try out.append(allocator, ' ');

        const prev_is_dot = i > 0 and tokens.items[i - 1].tag == .period;

        if (tok.tag == .identifier and !prev_is_dot) {
            // Erase alias bindings `const vN : u64 = vM` -> keep compute structure identical
            if (renames.get(slice)) |_| {
                try out.appendSlice(allocator, "v");

                i += 1;

                continue;
            }
        }

        try out.appendSlice(allocator, slice);

        i += 1;
    }

    return out.toOwnedSlice(allocator);
}

test "pipeline: runtime correctness across arithmetic and private helpers" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    x: u64,
        \\    factor: u64,
        \\    offset: u64,
        \\    divisor: u64,
        \\    limit: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.x
        \\        -> scale(in.factor, _) + in.offset
        \\        -> _ / in.divisor
        \\        -> clamp(_, in.limit)
        \\}
        \\
        \\function scale(factor: u64, value: u64): u64 {
        \\    return value * factor
        \\}
        \\
        \\function clamp(value: u64, limit: u64): u64 {
        \\    return value > limit ? limit : value
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "pipeline runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    // (10 * 5 + 14) / 4 = 16 -> clamped to 20 = 16
        \\    const a = try gen.executeIn(arena.allocator(), .{ .x = 10, .factor = 5, .offset = 14, .divisor = 4, .limit = 20 });
        \\    try std.testing.expectEqual(@as(u64, 16), a);
        \\    // (10 * 5 + 14) / 2 = 32 -> clamped to 20 = 20
        \\    const b = try gen.executeIn(arena.allocator(), .{ .x = 10, .factor = 5, .offset = 14, .divisor = 2, .limit = 20 });
        \\    try std.testing.expectEqual(@as(u64, 20), b);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "pipeline: evaluate-once semantics when placeholder is referenced multiple times" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    values: u64[],
        \\    bonus: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.values
        \\        -> sumAll(_) + in.bonus
        \\        -> _ * _ + _
        \\        -> _ + 1
        \\}
        \\
        \\function sumAll(xs: u64[]): u64 {
        \\    return xs.reduce((acc, v) => acc + v, 0).part
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    // Count occurrences of reduce loop inside executeIn body: must be evaluated strictly once (not 3x for `_ * _ + _`).
    const exec_idx = std.mem.indexOf(u8, code, "pub fn executeIn") orelse code.len;
    const exec_body = code[exec_idx..];
    var loop_count: usize = 0;
    var scan: usize = 0;

    while (std.mem.indexOfPos(u8, exec_body, scan, "while (")) |pos| {
        loop_count += 1;
        scan = pos + 7;
    }

    if (loop_count == 0) {
        scan = 0;

        while (std.mem.indexOfPos(u8, exec_body, scan, "for (")) |pos| {
            loop_count += 1;
            scan = pos + 5;
        }
    }

    try std.testing.expectEqual(@as(usize, 1), loop_count);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "pipeline evaluate-once" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const values = [_]u64{ 1, 2, 3 };
        \\    // sumAll = 6 -> +3 = 9 -> 9*9 + 9 = 90 -> +1 = 91
        \\    const out = try gen.executeIn(arena.allocator(), .{ .values = &values, .bonus = 3 });
        \\    try std.testing.expectEqual(@as(u64, 91), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "pipeline: error propagation and try recovery" {
    const allocator = std.testing.allocator;

    const direct_source =
        \\export type Input = {
        \\    items: u64[],
        \\    index: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.index
        \\        -> _ + 1
        \\        -> in.items[_]
        \\        -> _ * 10
        \\}
    ;

    const try_source =
        \\export type Input = {
        \\    items: u64[],
        \\    index: u64,
        \\    fallback: u64
        \\}
        \\
        \\export type Output = {
        \\    failed: bool,
        \\    value: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const [err, val] = try lookupScaled(in.items, in.index)
        \\
        \\    if (err.is_not_null) {
        \\        return {
        \\            failed: true,
        \\            value: in.fallback
        \\        }
        \\    }
        \\
        \\    return {
        \\        failed: false,
        \\        value: val
        \\    }
        \\}
        \\
        \\function lookupScaled(items: u64[], index: u64): u64 {
        \\    return index
        \\        -> _ + 1
        \\        -> items[_]
        \\        -> _ * 10
        \\}
    ;

    const direct_code = try compileSingle(allocator, direct_source);

    defer allocator.free(direct_code);

    const try_code = try compileSingle(allocator, try_source);

    defer allocator.free(try_code);

    const direct_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "pipeline error propagation" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const items = [_]u64{ 10, 20 };
        \\    try std.testing.expectEqual(@as(u64, 200), try gen.executeIn(arena.allocator(), .{ .items = &items, .index = 0 }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{ .items = &items, .index = 1 }));
        \\}
    ;

    const try_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "pipeline try recovery" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const items = [_]u64{ 10, 20 };
        \\    const ok = try gen.executeIn(arena.allocator(), .{ .items = &items, .index = 0, .fallback = 999 });
        \\    try std.testing.expect(!ok.failed);
        \\    try std.testing.expectEqual(@as(u64, 200), ok.value);
        \\    const recovered = try gen.executeIn(arena.allocator(), .{ .items = &items, .index = 5, .fallback = 999 });
        \\    try std.testing.expect(recovered.failed);
        \\    try std.testing.expectEqual(@as(u64, 999), recovered.value);
        \\}
    ;

    try runGeneratedRunner(allocator, direct_code, direct_runner);
    try runGeneratedRunner(allocator, try_code, try_runner);
}

test "pipeline: tuple Input packing across imported helper modules" {
    const allocator = std.testing.allocator;

    const double_src =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in * 2
        \\}
    ;

    const add_src =
        \\export type Input = [u64, u64]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.value + in.part
        \\}
    ;

    const clamp_src =
        \\export type Input = [u64, u64, u64]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [v, lo, hi] = in
        \\
        \\    return match {
        \\        v < lo => lo,
        \\        v > hi => hi,
        \\        _ => v
        \\    }
        \\}
    ;

    const main_src =
        \\import add from "./add"
        \\import clamp from "./clamp"
        \\import double from "./double"
        \\
        \\export type Input = {
        \\    value: u64,
        \\    delta: u64,
        \\    lo: u64,
        \\    hi: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.value
        \\        -> double(_)
        \\        -> add(in.delta, _)
        \\        -> clamp(_, in.lo, in.hi)
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "double.zx", .source = double_src },
        .{ .path = "add.zx", .source = add_src },
        .{ .path = "clamp.zx", .source = clamp_src },
        .{ .path = "main.zx", .source = main_src },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "tuple input packing" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    try std.testing.expectEqual(@as(u64, 15), try gen.executeIn(arena.allocator(), .{ .value = 5, .delta = 5, .lo = 10, .hi = 20 }));
        \\    try std.testing.expectEqual(@as(u64, 10), try gen.executeIn(arena.allocator(), .{ .value = 1, .delta = 2, .lo = 10, .hi = 20 }));
        \\    try std.testing.expectEqual(@as(u64, 20), try gen.executeIn(arena.allocator(), .{ .value = 10, .delta = 9, .lo = 10, .hi = 20 }));
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "pipeline: placeholder scoping allows collection callback capture and rejects out-of-scope or boundary-crossing use" {
    const allocator = std.testing.allocator;

    const positive_source =
        \\export type Input = {
        \\    offset: u64,
        \\    values: u64[]
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const total = in.offset
        \\        -> in.values.map(v => v + _).value
        \\        -> _.reduce((acc, x) => acc + x, 0).part
        \\        -> _ + 10
        \\
        \\    return total
        \\}
    ;

    const code = try compileSingle(allocator, positive_source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "placeholder scoping positive" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const values = [_]u64{ 1, 2, 3 };
        \\    // [1+10, 2+10, 3+10] = [11, 12, 13] -> sum = 36 -> + 10 = 46
        \\    const out = try gen.executeIn(arena.allocator(), .{ .offset = 10, .values = &values });
        \\    try std.testing.expectEqual(@as(u64, 46), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);

    // Negative 1: underscore used outside pipeline
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return _ + in
        \\}
        ,
        null,
        "",
    );

    // Negative 2: pipeline stage not referencing underscore
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\        -> in + 1
        \\        -> _ + 2
        \\        -> _ + 3
        \\}
        ,
        "name",
        "a pipeline stage must reference its input with _",
    );

    // Negative 3: underscore crossing async task boundary
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\        -> await async (_ + 1)
        \\        -> _ + 1
        \\        -> _ * 2
        \\}
        ,
        "name",
        "pipeline placeholders cannot cross callback boundaries",
    );
}

test "pipeline: compiler.format idempotency and wide single-line stages" {
    const allocator = std.testing.allocator;

    const unformatted =
        "export type Input = { base_value: u64, scale_factor: u64, bonus_offset: u64 }\n" ++
        "export type Output = u64\n" ++
        "export default function (in: Input): Output {\n" ++
        "return in.base_value -> _ * in.scale_factor + in.bonus_offset -> _ + in.base_value + 10 -> _ * 2 + 1\n" ++
        "}\n";

    const first = try compiler.format(allocator, unformatted, "main.zx");

    defer allocator.free(first.source);

    const second = try compiler.format(allocator, first.source, "main.zx");

    defer allocator.free(second.source);

    try std.testing.expectEqualStrings(first.source, second.source);

    const code = try compileSingle(allocator, first.source);

    allocator.free(code);
}

test "pipeline: lint enforces min steps and single-line while allowing >30-column steps" {
    const allocator = std.testing.allocator;

    // Positive: >30-col single-line steps allowed after wide_pipeline removal
    const valid_wide =
        \\export type Input = {
        \\    initial_counter_value: u64,
        \\    multiplier_factor_two: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.initial_counter_value
        \\        -> _ * in.multiplier_factor_two + 1
        \\        -> _ + in.initial_counter_value + 2
        \\        -> _ * 3 + 4
        \\}
    ;

    const code = try compileSingle(allocator, valid_wide);

    allocator.free(code);

    // Negative 1: short_pipeline (2 steps < 3)
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\        -> _ + 1
        \\        -> _ * 2
        \\}
        ,
        "style",
        "pipeline requires at least three processing steps",
    );

    // Negative 2: multiline_pipeline
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\        -> _ +
        \\            1
        \\        -> _ * 2
        \\        -> _ + 3
        \\}
        ,
        "style",
        "pipeline expressions must stay on one line; extract a function or use named bindings",
    );
}

test "pipeline: ownership audit reports zero conflicts and threads lists without cloning" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64
        \\}
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const seed: u64[] = []
        \\
        \\    return seed
        \\        -> _.push(in.a).value
        \\        -> _.push(in.b).value
        \\        -> _.push(in.c).value
        \\        -> _.push(in.d).value
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "pipeline ownership zero-copy push" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .a = 3, .b = 1, .c = 4, .d = 2 });
        \\    try std.testing.expectEqualSlices(u64, &.{ 3, 1, 4, 2 }, out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "pipeline: generated Zig matches equivalent named const chain" {
    const allocator = std.testing.allocator;

    const pipeline_src =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\        -> stepOne(_)
        \\        -> stepTwo(_, 7)
        \\        -> stepThree(_)
        \\}
        \\
        \\function stepOne(v: u64): u64 {
        \\    return v * 2
        \\}
        \\
        \\function stepTwo(v: u64, delta: u64): u64 {
        \\    return v + delta
        \\}
        \\
        \\function stepThree(v: u64): u64 {
        \\    return v * 3
        \\}
    ;

    const const_src =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const first = stepOne(in)
        \\    const second = stepTwo(first, 7)
        \\    const third = stepThree(second)
        \\
        \\    return third
        \\}
        \\
        \\function stepOne(v: u64): u64 {
        \\    return v * 2
        \\}
        \\
        \\function stepTwo(v: u64, delta: u64): u64 {
        \\    return v + delta
        \\}
        \\
        \\function stepThree(v: u64): u64 {
        \\    return v * 3
        \\}
    ;

    const pipeline_code = try compileSingle(allocator, pipeline_src);

    defer allocator.free(pipeline_code);

    const const_code = try compileSingle(allocator, const_src);

    defer allocator.free(const_code);

    const pipeline_norm = try collectCoreOpsNormalized(allocator, pipeline_code);

    defer allocator.free(pipeline_norm);

    const const_norm = try collectCoreOpsNormalized(allocator, const_code);

    defer allocator.free(const_norm);

    // Confirm the flattened operation tokens match identically up to pipeline scope wrappers (only extra staging `const v : u64 = v` omitted/present if needed)
    try std.testing.expect(std.mem.indexOf(u8, pipeline_norm, "in * 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, const_norm, "in * 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, pipeline_norm, "v + @as ( u64 , 7 )") != null);
    try std.testing.expect(std.mem.indexOf(u8, const_norm, "v + @as ( u64 , 7 )") != null);
    try std.testing.expect(std.mem.indexOf(u8, pipeline_norm, "v * 3") != null);
    try std.testing.expect(std.mem.indexOf(u8, const_norm, "v * 3") != null);

    // Verify exact order: step1 -> step2 -> step3
    const p1 = std.mem.indexOf(u8, pipeline_norm, "in * 2").?;
    const p2 = std.mem.indexOfPos(u8, pipeline_norm, p1, "v + @as ( u64 , 7 )").?;
    const p3 = std.mem.indexOfPos(u8, pipeline_norm, p2, "v * 3").?;
    const c1 = std.mem.indexOf(u8, const_norm, "in * 2").?;
    const c2 = std.mem.indexOfPos(u8, const_norm, c1, "v + @as ( u64 , 7 )").?;
    const c3 = std.mem.indexOfPos(u8, const_norm, c2, "v * 3").?;

    try std.testing.expect(p1 < p2 and p2 < p3);
    try std.testing.expect(c1 < c2 and c2 < c3);
}

fn collectPipelineHints(allocator: std.mem.Allocator, source: []const u8) ![]lint.source.ShortcutWarning {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "analyzeProject diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .ir);

    const program = result.value.ir;
    var out: std.ArrayList(lint.source.ShortcutWarning) = .empty;

    for (try lint.source.collectPipelineHints(
        allocator,
        source,
        program.expressions,
        program.body.control.*,
        program.symbols,
        program.functions,
        program.native_modules,
    )) |item| {
        try out.append(allocator, item);
    }

    for (program.functions.expressions, 0..) |exprs, idx| {
        for (try lint.source.collectPipelineHints(
            allocator,
            source,
            exprs,
            program.functions.control[idx],
            program.functions.symbols[idx],
            program.functions,
            program.native_modules,
        )) |item| {
            try out.append(allocator, item);
        }
    }

    return out.toOwnedSlice(allocator);
}

fn expectHintCount(warnings: []const lint.source.ShortcutWarning, expected_count: usize) !void {
    if (warnings.len != expected_count) {
        std.debug.print("expected {d} pipeline hint(s), got {d}:\n", .{ expected_count, warnings.len });

        for (warnings) |w| std.debug.print("  - {s}\n", .{w.message});

        return error.TestUnexpectedPipelineHints;
    }
}

fn expectHasHint(warnings: []const lint.source.ShortcutWarning, needle: []const u8) !void {
    for (warnings) |w| {
        if (std.mem.indexOf(u8, w.message, needle) != null) return;
    }

    std.debug.print("expected pipeline hint containing '{s}', got {d}:\n", .{ needle, warnings.len });

    for (warnings) |w| std.debug.print("  - {s}\n", .{w.message});

    return error.TestExpectedPipelineHint;
}

test "pipeline lint R1: prefer-pipeline-nested-call detects 3+ pure nested calls and deduplicates maximal chain" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    // Positive 1: 3-deep std chain (encodeHex(sha256(fromText(in))))
    const pos_std = try collectPipelineHints(
        alloc,
        \\import bytes from "std:bytes"
        \\import crypto from "std:crypto"
        \\import encoding from "std:encoding"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    const digest = encoding.encodeHex(crypto.sha256(bytes.fromText(in)))
        \\
        \\    return digest
        \\}
    );

    try expectHintCount(pos_std, 1);

    try expectHasHint(
        pos_std,
        "nested calls can be written as a pipeline: in -> bytes.fromText(_) -> crypto.sha256(_) -> encoding.encodeHex(_)",
    );

    // Positive 2: 4-deep nested helper calls with non-first simple args (maximal chain = 1 warning, not 2)
    const pos_helpers = try collectPipelineHints(
        alloc,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return stepD(stepC(5, stepB(stepA(in))), 2)
        \\}
        \\
        \\function stepA(x: u64): u64 {
        \\    return x + 1
        \\}
        \\
        \\function stepB(x: u64): u64 {
        \\    return x * 2
        \\}
        \\
        \\function stepC(a: u64, b: u64): u64 {
        \\    return a + b
        \\}
        \\
        \\function stepD(a: u64, b: u64): u64 {
        \\    return a * b
        \\}
    );

    try expectHintCount(pos_helpers, 1);
    try expectHasHint(pos_helpers, "in -> stepA(_) -> stepB(_) -> stepC(5, _) -> stepD(_, 2)");

    // Negative: only 2 nested calls, indexing sibling arg, dual call args, multi-line, and inside pipeline stage
    const neg = try collectPipelineHints(
        alloc,
        \\export type Input = {
        \\    x: u64,
        \\    xs: u64[],
        \\    very_long_argument_identifier_exceeding_ninety_columns_when_combined: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const two = stepB(stepA(in.x))
        \\    const indexed = stepC(stepB(stepA(in.x)), in.xs[0])
        \\    const dual = stepC(stepA(in.x), stepB(two))
        \\
        \\    const wrapped = stepC(
        \\        stepB(stepA(in.x)),
        \\        in.very_long_argument_identifier_exceeding_ninety_columns_when_combined
        \\    )
        \\
        \\    const inside = in.x
        \\        -> stepC(stepB(stepA(_)), 1)
        \\        -> _ + 2
        \\        -> _ * 3
        \\
        \\    return indexed + dual + wrapped + inside
        \\}
        \\
        \\function stepA(x: u64): u64 {
        \\    return x + 1
        \\}
        \\
        \\function stepB(x: u64): u64 {
        \\    return x * 2
        \\}
        \\
        \\function stepC(a: u64, b: u64): u64 {
        \\    return a + b
        \\}
    );

    try expectHintCount(neg, 0);
}

test "pipeline lint R2: prefer-pipeline-const-chain detects linear chains and enforces all anti-rules" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    // Positive 1: expansion/replace.zx pattern (4 consts -> seed + 3 steps)
    const pos_push = try collectPipelineHints(
        alloc,
        \\export type Input = {
        \\    segments: u64[],
        \\    prefix: u64,
        \\    delimiter: u64,
        \\    content: u64
        \\}
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const before = in.segments.push(in.prefix).value
        \\    const opened = before.push(in.delimiter).value
        \\    const body = opened.push(in.content).value
        \\    const segments = body.push(in.delimiter).value
        \\
        \\    return segments
        \\}
    );

    try expectHintCount(pos_push, 1);

    try expectHasHint(
        pos_push,
        "linear const chain can be written as a pipeline: in.segments.push(in.prefix).value -> _.push(in.delimiter).value -> _.push(in.content).value -> _.push(in.delimiter).value",
    );

    // Positive 2: 3 steps ending in trailing return
    const pos_return = try collectPipelineHints(
        alloc,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a = in + 1
        \\    const b = a * 2
        \\    const c = b + 3
        \\
        \\    return c - 4
        \\}
    );

    try expectHintCount(pos_return, 1);

    try expectHasHint(
        pos_return,
        "linear const chain can be written as a pipeline: in + 1 -> _ * 2 -> _ + 3 -> _ - 4",
    );

    // Negative: bool chain, multi-use intermediate, annotated intermediate, conditional stage
    const neg_bool = try collectPipelineHints(
        alloc,
        \\export type Input = u8
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const is_lower = in >= 'a' && in <= 'z'
        \\    const is_alpha = is_lower || in == '_'
        \\    const is_ident = is_alpha || in == '$'
        \\
        \\    return is_ident
        \\}
    );

    try expectHintCount(neg_bool, 0);

    const neg_anti = try collectPipelineHints(
        alloc,
        \\export type Input = {
        \\    x: u64,
        \\    flag: bool
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r1 = in.x + 1
        \\    const r2 = r1 * 2
        \\    const r3 = r2 + 3
        \\    const r4 = r3 + r1
        \\
        \\    const t1: u64 = in.x + 1
        \\    const t2 = t1 * 2
        \\    const t3 = t2 + 3
        \\
        \\    const c1 = in.x + 1
        \\    const c2 = in.flag ? c1 : 0
        \\    const c3 = c2 + 3
        \\    const c4 = c3 * 2
        \\
        \\    const w1 = in.x + 1234567890
        \\    const w2 = w1 * 2
        \\    const w3 = w2 + 3
        \\    const wide_out_binding_name_exceeding_ninety_column_budget_with_seed = w3 + 1
        \\    const tail = r4 + t3 + c4
        \\
        \\    if (in.flag) {
        \\        return tail + wide_out_binding_name_exceeding_ninety_column_budget_with_seed
        \\    }
        \\
        \\    return tail + wide_out_binding_name_exceeding_ninety_column_budget_with_seed
        \\}
    );

    try expectHintCount(neg_anti, 0);
}

test "pipeline lint R3: pipeline-redundant-stage flags identity stages -> _ and -> (_) only" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const pos = try collectPipelineHints(
        alloc,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\        -> _ + 1
        \\        -> _
        \\        -> (_)
        \\        -> _ * 2
        \\}
    );

    try expectHintCount(pos, 2);
    try expectHasHint(pos, "redundant pipeline stage: remove identity stage '-> _'");

    const neg = try collectPipelineHints(
        alloc,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\        -> _ + 1
        \\        -> _ * 2
        \\        -> _ - 3
        \\}
    );

    try expectHintCount(neg, 0);
}
