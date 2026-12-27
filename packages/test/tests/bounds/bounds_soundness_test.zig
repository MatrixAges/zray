const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "bounds_soundness.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected compile diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            defer allocator.free(code);

            return validateZig(allocator, code);
        },
    }
}

fn compileProject(allocator: std.mem.Allocator, sources: []const compiler.project.Source, entry: []const u8) ![:0]u8 {
    var out_buf: std.Io.Writer.Allocating = .init(allocator);

    defer out_buf.deinit();

    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    const result = try compiler.compileProjectVerified(allocator, .{
        .io = std.testing.io,
        .sources = sources,
        .project = .{ .entry = entry, .root_dir = "/project" },
        .writer = &out_buf.writer,
        .type_output = &type_sink.writer,
    });

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected project compile diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            defer allocator.free(code);

            return validateZig(allocator, code);
        },
    }
}

fn validateZig(allocator: std.mem.Allocator, code: []const u8) ![:0]u8 {
    const zcode = try allocator.allocSentinel(u8, code.len, 0);

    errdefer allocator.free(zcode);
    @memcpy(zcode, code);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    return zcode;
}

test "bounds soundness: conditional end beyond the slice throws on a 20-byte input" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = u8[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return finish(in, 0)
        \\}
        \\
        \\function finish(raw: u8[], start: u64): u64 {
        \\    const end = raw.length == 20 ? 21 : raw.length
        \\
        \\    return loop({ pos: start, sum: 0 }, {
        \\        while: s => s.pos < end,
        \\        next: s => {
        \\            s.sum += raw[s.pos]
        \\            s.pos += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = code });

    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "runner.zig",
        .data =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "only the longer conditional end overruns" {
        \\    const alloc = std.testing.allocator;
        \\    const bytes: [20]u8 = @splat(1);
        \\
        \\    try std.testing.expectEqual(@as(u64, 19), try gen.executeIn(alloc, bytes[0..19]));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, &bytes));
        \\}
        ,
    });

    const path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(path);

    const result = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .path = path },
        .argv = &.{ "zig", "test", "runner.zig" },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    if (result.term != .exited or result.term.exited != 0) {
        std.debug.print("generated bounds test failed:\n{s}\n{s}\n", .{ result.stdout, result.stderr });

        return error.ChildProcessFailed;
    }
}

test "bounds soundness: off-by-one loop s.i <= in.xs.length keeps IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i <= in.xs.length,
        \\        next: s => {
        \\            s.sum += in.xs[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
}

test "bounds soundness: loop push mutation breaks length invariance for external index" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[], idx: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.idx >= in.xs.length) {
        \\        return 0
        \\    }
        \\
        \\    const out = loop({ i: 0, xs: copy(in.xs), acc: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.xs = s.xs.push(0).value
        \\            s.acc += s.xs[in.idx]
        \\            s.i += 1
        \\        },
        \\        return: s => s.xs
        \\    })
        \\
        \\    return out[in.idx]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
}

test "bounds soundness: passing a literal slice to a mut helper invalidates its length" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [1, 2, 3]
        \\
        \\    shrink(mut xs)
        \\
        \\    return xs[2]
        \\}
        \\
        \\function shrink(mut a: u64[]): void {
        \\    a = []
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
}

test "bounds soundness: a void mut call can shrink a loop field before indexing" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, xs: [1, 2, 3], acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            shrink(mut s.xs)
        \\            s.acc += s.xs[2]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\function shrink(mut a: u64[]): void {
        \\    a = []
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
}

test "bounds soundness: wrapping arithmetic loop counter s.i +% 1 keeps IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.i = s.i +% 1
        \\            s.sum += in.xs[s.i]
        \\        },
        \\        return: s => s.sum
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
}

test "bounds soundness: exported entry function indexing in[x & 1023] on unconstrained input keeps IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u32[], x: u64 }
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs[in.x & 1023]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
}

test "bounds soundness: private helper with mixed static and dynamic call sites intersects conservatively" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = { dyn: u32[], x: u64, pick_static: bool }
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const zero: u32 = 0
        \\    const fixed: u32[] = Array.filled(1024, zero)
        \\
        \\    if (in.pick_static) {
        \\        return readMasked(fixed, in.x)
        \\    }
        \\
        \\    return readMasked(in.dyn, in.x)
        \\}
        \\
        \\function readMasked(xs: u32[], x: u64): u32 {
        \\    return xs[x & 1023]
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
}

test "bounds soundness: insufficient guard length and unmasked loop step keep IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const short_guard = try compileZx(allocator,
        \\export type Input = { a: u16[], raw: u64 }
        \\
        \\export type Output = u16
        \\
        \\export default function (in: Input): Output {
        \\    if (in.a.length < 285) {
        \\        return 0
        \\    }
        \\
        \\    const slot = in.raw < 29 ? in.raw : 28
        \\
        \\    return in.a[257 + slot]
        \\}
    );

    defer allocator.free(short_guard);

    try std.testing.expect(std.mem.indexOf(u8, short_guard, "IndexOutOfBounds") != null);

    const unmasked_slot = try compileZx(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const table = Array.filled(16, in)
        \\
        \\    const p = loop({ step: 0, slot: in & 15 }, {
        \\        while: s => s.step < 4,
        \\        next: s => {
        \\            s.slot = s.slot + 1
        \\            s.step += 1
        \\        },
        \\        return: s => ({ slot: s.slot })
        \\    })
        \\
        \\    return table[p.slot]
        \\}
    );

    defer allocator.free(unmasked_slot);

    try std.testing.expect(std.mem.indexOf(u8, unmasked_slot, "IndexOutOfBounds") != null);
}

test "bounds soundness: only unconditional unit-stride wrapping additions can reduce" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[], ys: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const checked = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.sum = s.sum + in.xs[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const stride = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.sum = s.sum +% in.xs[s.i]
        \\            s.i += 2
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const filtered = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            if (in.xs[s.i].is_even) {
        \\                s.sum = s.sum +% in.xs[s.i]
        \\            }
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const product = loop({ i: 0, sum: 1 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.sum = s.sum *% in.xs[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const parity = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.sum = s.sum ^ in.xs[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const other = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.sum = s.sum +% in.ys[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const shifted = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.i += 1
        \\            s.sum = s.sum +% in.xs[s.i]
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    return checked ^ stride ^ filtered ^ product ^ parity ^ other ^ shifted
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "@reduce(.Add") == null);
}
