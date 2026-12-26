const std = @import("std");
const compiler = @import("compiler");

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

    if (escapes) {
        try std.testing.expect(slot < decision);
        try std.testing.expect(std.mem.indexOf(u8, function[decision..], "var state_reference_") == null);
    } else {
        try std.testing.expect(decision < slot);
        try std.testing.expect(std.mem.indexOf(u8, function[decision..slot], ": {") != null);
        try std.testing.expect(std.mem.indexOf(u8, function[slot..], "break :") != null);
    }

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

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
