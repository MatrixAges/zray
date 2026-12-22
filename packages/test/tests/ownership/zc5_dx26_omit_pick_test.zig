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

const input =
    \\export type Input = {
    \\    heavy: FixedArray<u64, 256>,
    \\    big_keep: FixedArray<u64, 128>,
    \\    tag: u64,
    \\    count: u64
    \\}
    \\export type Kept = Input.Omit("heavy")
    \\
;

const runner =
    \\const std = @import("std");
    \\const app = @import("app.zig");
    \\
    \\test "projection result" {
    \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    \\    defer arena.deinit();
    \\
    \\    var kept: [128]u64 = undefined;
    \\    for (&kept, 0..) |*v, i| v.* = i + 10;
    \\
    \\    const out = try app.executeIn(arena.allocator(), .{
    \\        .heavy = @splat(999),
    \\        .big_keep = kept,
    \\        .tag = 37,
    \\        .count = 5,
    \\    });
    \\
;

const Expected = union(enum) {
    scalars: u64,
    loop: u64,
    value,
};

fn check(comptime source: []const u8, comptime expected: Expected) !void {
    const allocator = std.testing.allocator;
    const bundle = try analyzeAndEmit(allocator, input ++ source);

    defer bundle.deinit(allocator);
    errdefer std.debug.print("{s}\n", .{bundle.source});

    const start = std.mem.indexOf(u8, bundle.source, "fn executeState(") orelse
        std.mem.indexOf(u8, bundle.source, "fn executeIn(") orelse return error.MissingEntry;

    const entry = bundle.source[start..];
    const end = std.mem.indexOf(u8, entry, "\n}") orelse return error.MissingBody;
    const body = entry[0..end];

    try std.testing.expect(std.mem.indexOf(u8, body, ".heavy") == null);

    if (expected == .scalars) {
        try std.testing.expect(std.mem.indexOf(u8, body, ".big_keep") == null);
        try std.testing.expect(std.mem.indexOf(u8, body, ".source =") == null);
        try std.testing.expect(std.mem.indexOf(u8, body, ".tag =") == null);
    } else if (expected == .loop) {
        try std.testing.expect(std.mem.indexOf(u8, body, "while (") == null);
        try std.testing.expect(std.mem.indexOf(u8, bundle.source, "while (") != null);
    }

    const assertions = switch (expected) {
        .scalars, .loop => |value| std.fmt.comptimePrint(
            "    try std.testing.expectEqual(@as(u64, {d}), out);\n",
            .{value},
        ),
        .value =>
            \\    try std.testing.expectEqual(@as(u64, 37), out.tag);
            \\    try std.testing.expectEqual(@as(u64, 5), out.count);
            \\    try std.testing.expect(@TypeOf(out.big_keep) == [128]u64);
            \\    try std.testing.expectEqualSlices(u64, &kept, &out.big_keep);
            \\
        ,
    };

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "app.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner ++ assertions ++ "}\n" });

    const dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir);

    for ([_][]const u8{ "-ODebug", "-OReleaseSafe" }) |mode| {
        const proc = try std.process.run(allocator, std.testing.io, .{
            .cwd = .{ .path = dir },
            .argv = &.{ "zig", "test", mode, "--dep", "zxc_abi", "-Mroot=runner.zig", mode, "-Mzxc_abi=abi.zig" },
            .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
        });

        defer allocator.free(proc.stdout);
        defer allocator.free(proc.stderr);

        if (proc.term != .exited or proc.term.exited != 0) {
            std.debug.print("{s}\n{s}\n{s}\n", .{ mode, proc.stdout, proc.stderr });

            return error.ChildProcessFailed;
        }
    }
}

test "DX-26: omit reads only the two scalar fields" {
    try check(
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return sum(in.omit("heavy"))
        \\}
        \\function sum(arg: Kept): u64 {
        \\    return arg.tag + arg.count
        \\}
    , .{ .scalars = 42 });
}

test "DX-26: nested omit forwards only the selected tag" {
    try check(
        \\export type Wrapper = { emit: u64, source: Kept, extra: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return read({ emit: in.count, source: in.omit("heavy"), extra: 1 })
        \\}
        \\function read(arg: Wrapper): u64 {
        \\    return arg.source.tag
        \\}
    , .{ .scalars = 37 });
}

test "DX-26: spread overrides a projected field without constructing the selection" {
    try check(
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return sum({ ...in.omit("heavy"), tag: 99 })
        \\}
        \\function sum(arg: Kept): u64 {
        \\    return arg.tag + arg.count
        \\}
    , .{ .scalars = 104 });
}

test "DX-26: exported omit retains all kept values" {
    try check(
        \\export type Output = Kept
        \\export default function (in: Input): Output {
        \\    return in.omit("heavy")
        \\}
    , .value);
}

test "DX-26: pick from a computed receiver preserves its binding" {
    try check(
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return sum(getObj(in).pick("tag", "count", "big_keep"))
        \\}
        \\function getObj(arg: Input): Input {
        \\    return arg
        \\}
        \\function sum(arg: Kept): u64 {
        \\    return arg.tag + arg.tag + arg.count
        \\}
    , .{ .scalars = 79 });
}

test "DX-26: returning the nested selection keeps the entire value" {
    try check(
        \\export type Wrapper = { source: Kept, extra: u64 }
        \\export type Output = Kept
        \\export default function (in: Input): Output {
        \\    return unwrap({ source: in.omit("heavy"), extra: 1 })
        \\}
        \\function unwrap(arg: Wrapper): Kept {
        \\    return arg.source
        \\}
    , .value);
}

test "DX-26: non-inlined helper sums the retained array without reading heavy" {
    try check(
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return in.count == 0
        \\        ? sum({ ...in.omit("heavy"), tag: 1 })
        \\        : sum(in.omit("heavy"))
        \\}
        \\function sum(arg: Kept): u64 {
        \\    return loop({ i: 0, total: arg.tag + arg.count }, {
        \\        while: s => s.i < arg.big_keep.length,
        \\        next: s => {
        \\            s.total += arg.big_keep[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    , .{ .loop = 37 + 5 + (10 + 137) * 128 / 2 });
}
