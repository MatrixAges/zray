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

fn runGenerated(bundle: compiler.zig.Bundle, runner: []const u8) !void {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "app.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner });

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

test "DX-40: readonly u8[][], u32?[], and string?[] hoist to comptime with zero allocator.dupe" {
    const source =
        \\export type Input = u64
        \\export type Output = {
        \\    words: u8[][],
        \\    nums: u32?[],
        \\    names: string?[],
        \\    seed: u64
        \\}
        \\export default function (in: Input): Output {
        \\    const words: u8[][] = ["self".bytes, "next".bytes]
        \\    const nums: u32?[] = [null, 1, 2]
        \\    const names: string?[] = ["a", null]
        \\    return { words, nums, names, seed: in }
        \\}
    ;

    const bundle = try analyzeAndEmit(std.testing.allocator, source);

    defer bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{bundle.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "allocator.dupe") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "comptime") != null);
    try runGenerated(bundle,
        \\const std = @import("std");
        \\const app = @import("app.zig");
        \\
        \\test "readonly static lists allocate zero heap memory" {
        \\    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
        \\    const out = try app.executeIn(failing.allocator(), 7);
        \\
        \\    try std.testing.expectEqual(@as(u64, 7), out.seed);
        \\
        \\    try std.testing.expectEqual(@as(usize, 2), out.words.len);
        \\    try std.testing.expectEqualStrings("self", out.words[0]);
        \\    try std.testing.expectEqualStrings("next", out.words[1]);
        \\
        \\    try std.testing.expectEqual(@as(usize, 3), out.nums.len);
        \\    try std.testing.expectEqual(@as(?u32, null), out.nums[0]);
        \\    try std.testing.expectEqual(@as(?u32, 1), out.nums[1]);
        \\    try std.testing.expectEqual(@as(?u32, 2), out.nums[2]);
        \\
        \\    try std.testing.expectEqual(@as(usize, 2), out.names.len);
        \\    try std.testing.expect(out.names[0] != null);
        \\    try std.testing.expectEqualStrings("a", out.names[0].?);
        \\    try std.testing.expect(out.names[1] == null);
        \\}
        \\
    );
}

test "DX-40: mutating a u8[][] literal via push works via COW and stays valid when u8[] is also mutated" {
    const source =
        \\export type Input = u8
        \\export type Output = {
        \\    pushed: u8[][],
        \\    readonly_words: u8[][],
        \\    bytes_len: u64
        \\}
        \\export default function (in: Input): Output {
        \\    const base: u8[][] = ["self".bytes, "next".bytes]
        \\    const pushed = base.push("tail".bytes).value
        \\    const readonly_words: u8[][] = ["alpha".bytes, "beta".bytes]
        \\    const extra = "hi".bytes.push(in).value
        \\    return {
        \\        pushed,
        \\        readonly_words,
        \\        bytes_len: extra.length
        \\    }
        \\}
    ;

    const bundle = try analyzeAndEmit(std.testing.allocator, source);

    defer bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("generated Zig:\n{s}\n", .{bundle.source});

    try runGenerated(bundle,
        \\const std = @import("std");
        \\const app = @import("app.zig");
        \\
        \\test "mutated u8[][] literal preserves elements via COW" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try app.executeIn(arena.allocator(), '!');
        \\
        \\    try std.testing.expectEqual(@as(usize, 3), out.pushed.len);
        \\    try std.testing.expectEqualStrings("self", out.pushed[0]);
        \\    try std.testing.expectEqualStrings("next", out.pushed[1]);
        \\    try std.testing.expectEqualStrings("tail", out.pushed[2]);
        \\
        \\    try std.testing.expectEqual(@as(usize, 2), out.readonly_words.len);
        \\    try std.testing.expectEqualStrings("alpha", out.readonly_words[0]);
        \\    try std.testing.expectEqualStrings("beta", out.readonly_words[1]);
        \\    try std.testing.expectEqual(@as(u64, 3), out.bytes_len);
        \\}
        \\
    );
}
