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

fn runGeneratedTest(allocator: std.mem.Allocator, code: []const u8, runner_source: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_source });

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

test "bounds soundness: uncoupled boolean conditions keep IndexOutOfBounds (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = {
        \\    totals: u64[],
        \\    back: bool,
        \\    other: bool,
        \\    start: u64,
        \\    stride: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.totals.length < 5120) {
        \\        return 0
        \\    }
        \\
        \\    const size: u64 = in.back ? 1024 : 4096
        \\    const totals = copy(in.totals)
        \\
        \\    const out = loop({ i: in.start, totals }, {
        \\        while: f => f.i < size,
        \\        next: f => {
        \\            const slot = in.other ? 4096 + f.i : f.i
        \\
        \\            f.totals[slot] = 1
        \\            f.i += in.stride
        \\        },
        \\        return: f => f.totals
        \\    })
        \\
        \\    return out[0]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);

    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "uncoupled booleans overrun on mismatched arms" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const totals: [5120]u64 = @splat(0);
        \\
        \\    try std.testing.expectEqual(@as(u64, 1), try gen.executeIn(alloc, .{
        \\        .totals = &totals,
        \\        .back = false,
        \\        .other = false,
        \\        .start = 0,
        \\        .stride = 1,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .totals = &totals,
        \\        .back = false,
        \\        .other = true,
        \\        .start = 2000,
        \\        .stride = 1,
        \\    }));
        \\}
    );
}

test "bounds soundness: inverted boolean polarity keeps IndexOutOfBounds (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = {
        \\    totals: u64[],
        \\    back: bool,
        \\    start: u64,
        \\    stride: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.totals.length < 5120) {
        \\        return 0
        \\    }
        \\
        \\    const size: u64 = in.back ? 4096 : 1024
        \\    const totals = copy(in.totals)
        \\
        \\    const out = loop({ i: in.start, totals }, {
        \\        while: f => f.i < size,
        \\        next: f => {
        \\            const slot = in.back ? 4096 + f.i : f.i
        \\
        \\            f.totals[slot] = 1
        \\            f.i += in.stride
        \\        },
        \\        return: f => f.totals
        \\    })
        \\
        \\    return out[0]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);

    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "inverted boolean polarity overruns when back is true" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const totals: [5120]u64 = @splat(0);
        \\
        \\    try std.testing.expectEqual(@as(u64, 1), try gen.executeIn(alloc, .{
        \\        .totals = &totals,
        \\        .back = false,
        \\        .start = 0,
        \\        .stride = 1,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .totals = &totals,
        \\        .back = true,
        \\        .start = 2000,
        \\        .stride = 1,
        \\    }));
        \\}
    );
}

test "bounds soundness: unmasked branch in multi-branch loop state breaks bitmask invariant (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = {
        \\    totals: u64[],
        \\    steps: u64[],
        \\    init: u64,
        \\    bad_idx: u64,
        \\    limit: u64,
        \\    trigger_bad: bool
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.totals.length < 5120 || in.steps.length < 5120) {
        \\        return 0
        \\    }
        \\
        \\    const i1 = in.init & 4095
        \\    const t1 = in.totals[i1]
        \\
        \\    return loop({
        \\        i1,
        \\        t1,
        \\        steps_left: in.limit,
        \\        acc: 0,
        \\        stop: false
        \\    }, {
        \\        while: f => !f.stop && f.steps_left.is_positive,
        \\        next: f => {
        \\            const total = f.t1
        \\            const step = in.steps[f.i1]
        \\
        \\            f.acc += total + step
        \\            f.steps_left -= 1
        \\
        \\            if (in.trigger_bad) {
        \\                f.i1 = in.bad_idx
        \\            } else if (total == 255) {
        \\                f.stop = true
        \\            } else {
        \\                f.i1 = (f.i1 + 1) & 4095
        \\                f.t1 = in.totals[f.i1]
        \\            }
        \\        },
        \\        return: f => f.acc
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);

    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "unmasked branch in multi-branch loop throws IndexOutOfBounds" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const totals: [5120]u64 = @splat(1);
        \\    const steps: [5120]u64 = @splat(2);
        \\
        \\    try std.testing.expectEqual(@as(u64, 6), try gen.executeIn(alloc, .{
        \\        .totals = &totals,
        \\        .steps = &steps,
        \\        .init = 0,
        \\        .bad_idx = 6000,
        \\        .limit = 2,
        \\        .trigger_bad = false,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .totals = &totals,
        \\        .steps = &steps,
        \\        .init = 0,
        \\        .bad_idx = 6000,
        \\        .limit = 2,
        \\        .trigger_bad = true,
        \\    }));
        \\}
    );
}

test "bounds soundness: push in one if/else arm breaks loop length invariance (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { arr: u64[], idx: u64, shrink: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.arr.length < 286 || in.idx >= in.arr.length) {
        \\        return 0
        \\    }
        \\
        \\    const out = loop({ i: 0, arr: copy(in.arr) }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            if (in.shrink) {
        \\                s.arr = s.arr.pop().value
        \\            } else {
        \\                s.arr[0] = 1
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.arr
        \\    })
        \\
        \\    return out[in.idx]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);

    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "shrinking one branch invalidates guarded index" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const arr: [286]u64 = @splat(7);
        \\
        \\    try std.testing.expectEqual(@as(u64, 7), try gen.executeIn(alloc, .{
        \\        .arr = &arr,
        \\        .idx = 285,
        \\        .shrink = false,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .arr = &arr,
        \\        .idx = 285,
        \\        .shrink = true,
        \\    }));
        \\}
    );
}

test "bounds soundness: mut helper resize between repeated same-index accesses invalidates checked-access fact (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = { xs: u64[], idx: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const arr = copy(in.xs)
        \\    const x = arr[in.idx]
        \\
        \\    shrink(mut arr)
        \\
        \\    const y = arr[in.idx]
        \\
        \\    return x + y
        \\}
        \\
        \\function shrink(mut a: u64[]): void {
        \\    a = a.pop().value
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);

    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "mut resize between repeated accesses throws on second index" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const xs = [_]u64{ 10, 20 };
        \\
        \\    try std.testing.expectEqual(@as(u64, 20), try gen.executeIn(alloc, .{
        \\        .xs = &xs,
        \\        .idx = 0,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .xs = &xs,
        \\        .idx = 1,
        \\    }));
        \\}
    );
}

test "bounds soundness: object literal indexing retains IndexOutOfBounds on Vec and slice" {
    const allocator = std.testing.allocator;

    const vec_code = try compileZx(allocator,
        \\export type Input = { seed: u8, index: u64 }
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const v: Vec<u8, 16> = Vec.splat(in.seed)
        \\    const obj = { lane: v[in.index], fixed: v[15] }
        \\
        \\    return obj.lane
        \\}
    );

    defer allocator.free(vec_code);

    try std.testing.expect(std.mem.indexOf(u8, vec_code, "IndexOutOfBounds") != null);
    try runGeneratedTest(allocator, vec_code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "vec object literal runtime index retains IndexOutOfBounds" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    try std.testing.expectEqual(@as(u8, 42), try gen.executeIn(alloc, .{
        \\        .seed = 42,
        \\        .index = 3,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .seed = 42,
        \\        .index = 16,
        \\    }));
        \\}
    );

    const slice_code = try compileZx(allocator,
        \\export type Input = { data: u8[], index: u64 }
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const obj = { a: in.data[in.index], b: 1 }
        \\
        \\    return obj.a
        \\}
    );

    defer allocator.free(slice_code);

    try std.testing.expect(std.mem.indexOf(u8, slice_code, "IndexOutOfBounds") != null);

    try runGeneratedTest(allocator, slice_code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "slice object literal runtime index retains IndexOutOfBounds" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const data = [_]u8{ 10, 20 };
        \\
        \\    try std.testing.expectEqual(@as(u8, 20), try gen.executeIn(alloc, .{
        \\        .data = &data,
        \\        .index = 1,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .data = &data,
        \\        .index = 2,
        \\    }));
        \\}
    );
}

test "bounds soundness: match arm isolation retains IndexOutOfBounds across arms" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { flag: u64, data: u8[], i: u64 }
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    return match in.flag {
        \\        0 => in.data[in.i],
        \\        _ => in.data[in.i]
        \\    }
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "match arm does not inherit bounds fact from sibling arm" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const data = [_]u8{ 11, 22 };
        \\
        \\    try std.testing.expectEqual(@as(u8, 11), try gen.executeIn(alloc, .{
        \\        .flag = 0,
        \\        .data = &data,
        \\        .i = 0,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .flag = 1,
        \\        .data = &data,
        \\        .i = data.len,
        \\    }));
        \\}
    );
}

test "bounds soundness: map transform callback does not prove post-map indexing" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { items: u64[], data: u8[], i: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const mapped = in.items.map(x => in.data[in.i] + x).value
        \\
        \\    return mapped.length + in.data[in.i]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "empty map callback leaves post-map indexing checked" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const items = [_]u64{1};
        \\    const data = [_]u8{ 10, 20 };
        \\
        \\    try std.testing.expectEqual(@as(u64, 11), try gen.executeIn(alloc, .{
        \\        .items = &items,
        \\        .data = &data,
        \\        .i = 0,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .items = &.{},
        \\        .data = &data,
        \\        .i = data.len,
        \\    }));
        \\}
    );
}

test "bounds soundness: coalesce short-circuit does not prove post-coalesce indexing" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { opt?: u8, data: u8[], i: u64 }
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const head: u8 = in.opt ?? in.data[in.i]
        \\
        \\    return head + in.data[in.i]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "coalesce short-circuit leaves post-coalesce indexing checked" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const data = [_]u8{ 5, 9 };
        \\
        \\    try std.testing.expectEqual(@as(u8, 10), try gen.executeIn(alloc, .{
        \\        .opt = null,
        \\        .data = &data,
        \\        .i = 0,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .opt = 7,
        \\        .data = &data,
        \\        .i = data.len,
        \\    }));
        \\}
    );
}

test "bounds soundness: aliased non-static list literal preserves original element across mutating loop helper" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Item = { x: u64, y: u64 }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: Item[] = [{ x: in, y: 2 }, { x: in + 1, y: 3 }]
        \\    const b = bump(a)
        \\
        \\    return a[0].x * 100 + b[0].x
        \\}
        \\
        \\function bump(items: Item[]): Item[] {
        \\    return loop({ i: 0, xs: items }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.xs[0].x += 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.xs
        \\    })
        \\}
    );

    defer allocator.free(code);

    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "aliased non-static list literal keeps original element uncorrupted" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    try std.testing.expectEqual(@as(u64, 710), try gen.executeIn(alloc, 7));
        \\    try std.testing.expectEqual(@as(u64, 1215), try gen.executeIn(alloc, 12));
        \\}
    );
}

test "bounds soundness: scalar entry reading helper-returned non-static list after loop preserves original list" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Item = { x: u64, y: u64 }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a = makeItems(in)
        \\
        \\    const b = loop({ i: 0, xs: copy(a) }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.xs[0].x += 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.xs
        \\    })
        \\
        \\    return a[0].x * 100 + b[0].x
        \\}
        \\
        \\function makeItems(seed: u64): Item[] {
        \\    return [{ x: seed, y: 2 }, { x: seed + 1, y: 3 }]
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "helper-returned non-static list still read after loop is not mutated" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    try std.testing.expectEqual(@as(u64, 710), try gen.executeIn(alloc, 7));
        \\    try std.testing.expectEqual(@as(u64, 1215), try gen.executeIn(alloc, 12));
        \\}
    );
}
