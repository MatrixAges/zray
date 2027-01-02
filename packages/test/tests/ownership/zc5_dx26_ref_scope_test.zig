const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn analyzeAndEmit(allocator: std.mem.Allocator, source: []const u8) !compiler.zig.Bundle {
    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = source },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    return try compiler.zig.emitBundle(allocator, analysis.value.ir);
}

const prefix =
    \\export enum Choice { Fast, Cold(u64) }
    \\export type Frame = { items: u64[], a: u64, b: u64, c: u64, d: u64 }
    \\export type Request = { frame: Frame, tag: u64 }
    \\export type Result = { items: u64[], total: u64 }
    \\export type Input = { mode: u64, seed: u64 }
    \\export type Output = u64
    \\export default function (in: Input): Output {
    \\    const seed_list: u64[] = Array.withCapacity(4)
    \\    const base = seed_list.push(in.seed).value
    \\    const grown = base.push(in.seed + 1).value
    \\
;

const suffix =
    \\
    \\}
    \\function score(req: Request): u64 {
    \\    return loop({ i: 0, total: req.frame.a + req.frame.d + req.tag }, {
    \\        while: s => s.i < req.frame.items.length,
    \\        next: s => {
    \\            s.total += req.frame.items[s.i]
    \\            s.i += 1
    \\        },
    \\        return: s => s.total
    \\    })
    \\}
;

const cold = "score({ frame: { items: grown, a: 1, b: 2, c: 3, d: 4 }, tag: 10 })";

fn check(comptime body: []const u8, branch: []const u8, escapes: bool, expected: [2]u64) !void {
    const bundle = try analyzeAndEmit(std.testing.allocator, prefix ++ body ++ suffix);

    defer bundle.deinit(std.testing.allocator);

    try checkBundle(bundle, branch, escapes, expected);
}

fn checkBundle(bundle: compiler.zig.Bundle, branch: []const u8, escapes: bool, expected: [2]u64) !void {
    const allocator = std.testing.allocator;

    errdefer std.debug.print("generated Zig:\n{s}\n", .{bundle.source});

    const start = std.mem.indexOf(u8, bundle.source, "fn executeState(") orelse
        std.mem.indexOf(u8, bundle.source, "fn executeIn(") orelse return error.MissingEntry;

    const entry = bundle.source[start..];
    const end = std.mem.indexOfPos(u8, entry, 1, "\npub fn ") orelse entry.len;
    const function = entry[0..end];
    const slot = std.mem.indexOf(u8, function, "var state_reference_") orelse return error.MissingSlot;
    const decision = std.mem.indexOf(u8, function, branch) orelse return error.MissingBranch;

    const runner = try std.fmt.allocPrint(allocator,
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "evaluate both paths" {{
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try std.testing.expectEqual(@as(u64, {d}), try app.execute(&arena, .{{ .mode = 0, .seed = 3 }}));
        \\    try std.testing.expectEqual(@as(u64, {d}), try app.execute(&arena, .{{ .mode = 1, .seed = 3 }}));
        \\}}
    , .{ expected[0], expected[1] });

    defer allocator.free(runner);

    if (escapes) {
        try std.testing.expect(slot < decision);
        try std.testing.expect(std.mem.indexOf(u8, function[decision..], "var state_reference_") == null);
    } else {
        try std.testing.expect(decision < slot);
        try std.testing.expect(std.mem.indexOf(u8, function[decision..slot], ": {") != null);
        try std.testing.expect(std.mem.indexOf(u8, function[slot..], "break :") != null);
    }

    try runBundleModes(bundle, runner);
}

fn runBundleModes(bundle: compiler.zig.Bundle, runner: []const u8) !void {
    const allocator = std.testing.allocator;

    errdefer std.debug.print("generated Zig:\n{s}\n", .{bundle.source});

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "app.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });

    for ([_][]const u8{ "-ODebug", "-OReleaseSafe" }) |mode| {
        const child = try std.process.run(allocator, std.testing.io, .{
            .cwd = .{ .path = dir_path },
            .argv = &.{
                "zig", "test",  mode,      "--dep",                 "application", "-Mroot=runner.zig",
                mode,  "--dep", "zxc_abi", "-Mapplication=app.zig", mode,          "-Mzxc_abi=types.zig",
            },
            .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
        });

        defer allocator.free(child.stdout);
        defer allocator.free(child.stderr);

        if (child.term != .exited or child.term.exited != 0) {
            std.debug.print("{s}\n", .{child.stderr});

            return error.ChildProcessFailed;
        }
    }
}

fn analyzeRxAndEmit(
    allocator: std.mem.Allocator,
    rx_src: []const u8,
    sources: []const compiler.project.Source,
) !compiler.zig.Bundle {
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
        std.debug.print("unexpected rx diagnostic: {s}\n", .{inferred.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, inferred.value.contract.program) == null);

    return try compiler.zig.emitBundle(allocator, inferred.value.contract.program);
}

test "DX-26 match scopes the result and fallback separately" {
    try check("return match in.mode { 0 => " ++ cold ++ ", _ => " ++ cold ++ " + 1 }", "if (", false, .{ 22, 23 });
}

test "DX-26 subjectless match scopes the fallback after a fast path" {
    try check("return match { in.mode == 0 => in.seed, _ => " ++ cold ++ " }", "if (", false, .{ 3, 22 });
}

test "DX-26 union match keeps the temporary inside the payload arm" {
    try check(
        "const choice: Choice = in.mode == 0 ? Choice.Cold(in.seed) : Choice.Fast\n" ++
            "return match choice { Choice.Cold(v) => " ++ cold ++ " + v, _ => in.seed }",
        "switch (",
        false,
        .{ 25, 3 },
    );
}

test "DX-26 conditional scopes the cold call" {
    try check("return in.mode == 0 ? " ++ cold ++ " : in.seed", "if (", false, .{ 22, 3 });
}

test "DX-26 conditional scopes the false branch independently" {
    try check("return in.mode == 0 ? in.seed : " ++ cold, "if (", false, .{ 3, 22 });
}

test "DX-26 a borrowed field survives until the consumer after the conditional" {
    try check(
        \\const req: Request = in.mode == 0
        \\    ? { frame: { items: grown, a: 1, b: 2, c: 3, d: 4 }, tag: 10 }
        \\    : { frame: { items: grown, a: 5, b: 6, c: 7, d: 8 }, tag: 20 }
        \\return score(req)
    , "if (", true, .{ 22, 40 });
}

test "DX-26 a slice-bearing value result keeps the temporary inside the match arm" {
    try check(
        "const result: Result = match in.mode {\n" ++
            "    0 => { items: [in.seed + 1], total: in.seed },\n" ++
            "    _ => { items: grown, total: " ++ cold ++ " }\n" ++
            "}\n" ++
            "return result.total + result.items[0]",
        "if (",
        false,
        .{ 7, 25 },
    );
}

test "DX-51: both scalar record slots outlive the match arms that construct them" {
    const bundle = try analyzeAndEmit(std.testing.allocator,
        \\export type BigScalar = {
        \\    a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64
        \\}
        \\export type Request = { big: BigScalar, tag: u64 }
        \\export type Input = { mode: u64, seed: u64 }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const req: Request = match in.mode {
        \\        0 => {
        \\            big: { a: in.seed, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8 },
        \\            tag: 10
        \\        },
        \\        _ => {
        \\            big: { a: 9, b: 8, c: 7, d: 6, e: 5, f: 4, g: 3, h: in.seed },
        \\            tag: 20
        \\        }
        \\    }
        \\
        \\    const values: u64[] = Array.withCapacity(2)
        \\    const pair = values.push(req.big.a).value.push(req.big.h).value
        \\
        \\    return req.tag + pair[0] * 100 + pair[1]
        \\}
    );

    defer bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "big: *const ") != null);
    try checkBundle(bundle, "if (", true, .{ 318, 923 });
}

test "AR-8: TaggedUnion match binds subject by address without copying union" {
    const allocator = std.testing.allocator;

    const types_zx =
        \\export type Frame = { items: u64[], a: u64, b: u64, c: u64, d: u64 }
        \\
        \\export enum Choice { Fast, Cold(Frame), Warm({ frame: Frame, tag: u64 }) }
    ;
    const score_zx =
        \\import type { Frame } from "./types"
        \\
        \\export type Input = Frame
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.a + in.b + in.c + in.d + in.items.length
        \\}
    ;
    const main_rx =
        \\<Module>
        \\    <Type from="types" as="T" />
        \\
        \\    <Args in={T.Choice} out={u64} />
        \\
        \\    <Switch on={$in}>
        \\        <Case value={T.Choice.Fast}>
        \\            <Return value={1} />
        \\        </Case>
        \\
        \\        <Case value={T.Choice.Cold}>
        \\            <Call fn="score" in={$in.Cold} />
        \\
        \\            <Return value={$ctx.score + 10} />
        \\        </Case>
        \\
        \\        <Case value={T.Choice.Warm}>
        \\            <Call fn="score" in={$in.Warm.frame} />
        \\
        \\            <Return value={$ctx.score + $in.Warm.tag} />
        \\        </Case>
        \\    </Switch>
        \\</Module>
    ;

    const bundle = try analyzeRxAndEmit(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "score.zx", .source = score_zx },
    });

    defer bundle.deinit(allocator);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{bundle.source});

    const start = std.mem.indexOf(u8, bundle.source, "fn executeState(") orelse
        std.mem.indexOf(u8, bundle.source, "fn executeIn(") orelse return error.MissingEntry;

    const entry = bundle.source[start..];
    const end = std.mem.indexOfPos(u8, entry, 1, "\npub fn ") orelse entry.len;
    const function = entry[0..end];
    const borrow_pos = std.mem.indexOf(u8, function, "= &in") orelse return error.MissingPointerBorrow;
    const switch_pos = std.mem.indexOf(u8, function, "switch (") orelse return error.MissingSwitch;

    try std.testing.expect(borrow_pos < switch_pos);

    const brace_pos = std.mem.indexOfPos(u8, function, switch_pos, "{") orelse return error.MissingSwitchBrace;

    try std.testing.expect(std.mem.indexOf(u8, function[switch_pos..brace_pos], ".*") != null);
    try std.testing.expect(std.mem.indexOf(u8, function, "= in.*;") == null);
    try std.testing.expect(std.mem.indexOf(u8, function, "= in;") == null);

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "tagged union switch borrows subject by pointer" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const items = [_]u64{ 7, 8, 9 };
        \\    const frame: @FieldType(app.Input, "Cold") = .{ .items = &items, .a = 1, .b = 2, .c = 3, .d = 4 };
        \\
        \\    try std.testing.expectEqual(@as(u64, 1), try app.execute(&arena, .Fast));
        \\    try std.testing.expectEqual(@as(u64, 23), try app.execute(&arena, .{ .Cold = frame }));
        \\    try std.testing.expectEqual(@as(u64, 63), try app.execute(&arena, .{ .Warm = .{ .frame = frame, .tag = 50 } }));
        \\}
    ;

    try runBundleModes(bundle, runner);
}

test "AR-8: nested struct spread borrows source via pointer in initial binding" {
    const allocator = std.testing.allocator;

    const bundle = try analyzeAndEmit(allocator,
        \\export type Frame = { items: u64[], a: u64, b: u64, c: u64, d: u64 }
        \\
        \\export type Input = { frame: Frame, tag: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return updateFrame(in)
        \\}
        \\
        \\function updateFrame(req: Input): u64 {
        \\    const updated: Frame = { ...req.frame, a: req.tag + 1 }
        \\
        \\    return updated.a + updated.b + updated.c + updated.d + updated.items.length
        \\}
    );

    defer bundle.deinit(allocator);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{bundle.source});

    const fn_start = std.mem.indexOf(u8, bundle.source, "fn executeState(") orelse
        std.mem.indexOf(u8, bundle.source, "fn executeIn(") orelse return error.MissingEntry;

    const fn_rest = bundle.source[fn_start..];
    const fn_end = std.mem.indexOfPos(u8, fn_rest, 1, "\npub fn ") orelse fn_rest.len;
    const function = fn_rest[0..fn_end];

    try std.testing.expect(std.mem.indexOf(u8, function, "= &in.frame") != null);
    try std.testing.expect(std.mem.indexOf(u8, function, "= in.*.frame;") == null);
    try std.testing.expect(std.mem.indexOf(u8, function, "= in.frame;") == null);

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "nested struct spread borrows source via pointer" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const items = [_]u64{ 7, 8, 9 };
        \\    const frame: @FieldType(app.Input, "frame") = .{ .items = &items, .a = 10, .b = 2, .c = 3, .d = 4 };
        \\
        \\    try std.testing.expectEqual(@as(u64, 112), try app.execute(&arena, .{ .frame = frame, .tag = 99 }));
        \\}
    ;

    try runBundleModes(bundle, runner);
}

test "AR-8: wide struct spread update block borrows source via pointer" {
    const allocator = std.testing.allocator;

    const bundle = try analyzeAndEmit(allocator,
        \\export type Frame = {
        \\    items: u64[],
        \\    a: u64,
        \\    b: u64,
        \\    c: u64,
        \\    d: u64,
        \\    e: u64,
        \\    f: u64,
        \\    g: u64,
        \\    h: u64,
        \\    i: u64
        \\}
        \\
        \\export type Input = { frame: Frame, tag: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const updated: Frame = { ...in.frame, a: in.tag + 1 }
        \\    const low = updated.a + updated.b + updated.c + updated.d + updated.e
        \\    const high = updated.f + updated.g + updated.h + updated.i + updated.items.length
        \\
        \\    return low + high
        \\}
    );

    defer bundle.deinit(allocator);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{bundle.source});

    const fn_start = std.mem.indexOf(u8, bundle.source, "fn executeState(") orelse
        std.mem.indexOf(u8, bundle.source, "fn executeIn(") orelse return error.MissingEntry;

    const fn_rest = bundle.source[fn_start..];
    const fn_end = std.mem.indexOfPos(u8, fn_rest, 1, "\npub fn ") orelse fn_rest.len;
    const function = fn_rest[0..fn_end];

    try std.testing.expect(std.mem.indexOf(u8, function, "= &in.frame") != null);
    try std.testing.expect(std.mem.indexOf(u8, function, "= in.*.frame;") == null);
    try std.testing.expect(std.mem.indexOf(u8, function, "= in.frame;") == null);

    const runner =
        \\const std = @import("std");
        \\const app = @import("application");
        \\
        \\test "wide struct spread borrows source via pointer" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const items = [_]u64{ 7, 8, 9 };
        \\    const frame: @FieldType(app.Input, "frame") = .{
        \\        .items = &items,
        \\        .a = 10,
        \\        .b = 2,
        \\        .c = 3,
        \\        .d = 4,
        \\        .e = 5,
        \\        .f = 6,
        \\        .g = 7,
        \\        .h = 8,
        \\        .i = 9,
        \\    };
        \\
        \\    try std.testing.expectEqual(@as(u64, 147), try app.execute(&arena, .{ .frame = frame, .tag = 99 }));
        \\}
    ;

    try runBundleModes(bundle, runner);
}
