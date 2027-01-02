const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "m2a_test.zx");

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

fn compileVerified(allocator: std.mem.Allocator, source: []const u8) !compiler.Result {
    var out_buf: std.Io.Writer.Allocating = .init(allocator);

    defer out_buf.deinit();

    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    return compiler.compileProjectVerified(allocator, .{
        .io = std.testing.io,
        .sources = &.{.{ .path = "main.zx", .source = source }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &out_buf.writer,
        .type_output = &type_sink.writer,
    });
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;

    var i: usize = 0;

    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) {
            return true;
        }
    }

    return false;
}

fn matchesAnyIgnoreCase(haystack: []const u8, needles: []const []const u8) bool {
    for (needles) |needle| {
        if (containsIgnoreCase(haystack, needle)) return true;
    }

    return false;
}

fn expectCompileError(allocator: std.mem.Allocator, source: []const u8, expected_substrs: []const []const u8) !void {
    const result = try compiler.compile(allocator, source, "m2a_neg_test.zx");

    defer result.deinit(allocator);

    switch (result) {
        .source => {
            std.debug.print("expected compile error matching {any}, but compiled cleanly\n", .{expected_substrs});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (!matchesAnyIgnoreCase(issue.message, expected_substrs)) {
                std.debug.print("diagnostic mismatch: expected one of {any}, got '{s}' ({s})\n", .{ expected_substrs, issue.message, @tagName(issue.code) });

                return error.TestUnexpectedDiagnostic;
            }
        },
    }
}

fn expectOwnershipConflict(allocator: std.mem.Allocator, source: []const u8) !void {
    const verified = try compileVerified(allocator, source);

    defer verified.deinit(allocator);

    switch (verified) {
        .source => {
            std.debug.print("expected verified ownership-conflict diagnostic, but compiled cleanly:\n{s}\n", .{source});

            return error.TestExpectedOwnershipConflict;
        },
        .diagnostic => |issue| {
            if (issue.code != .ownership or std.mem.indexOf(u8, issue.message, "ownership-conflict") == null) {
                std.debug.print("expected ownership-conflict diagnostic, got ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

                return error.TestUnexpectedDiagnostic;
            }
        },
    }

    // Defense in depth: raw compiler.compile also refuses to silently copy non-unique AlignedSlice.
    const raw = try compiler.compile(allocator, source, "m2a_raw_neg.zx");

    defer raw.deinit(allocator);

    if (raw == .source) {
        if (std.mem.indexOf(u8, raw.source, "ownership-conflict") == null) {
            std.debug.print("expected raw fallback to contain ownership-conflict, got:\n{s}\n", .{raw.source});

            return error.TestExpectedOwnershipConflict;
        }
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

test "M2-a(1): struct field align(N) emission, @alignOf/@offsetOf/@sizeOf, extern c, optional, legacy 'align' field, and format roundtrip" {
    const allocator = std.testing.allocator;

    const src =
        \\export type PaddedCounter = {
        \\    align(64) value: u64,
        \\    other: u64
        \\}
        \\
        \\export type TwoCacheLines = {
        \\    align(64) a: u64,
        \\    align(64) b: u64
        \\}
        \\
        \\export extern "c" type CSecondAligned = {
        \\    head: u64,
        \\    align(64) tail: u64
        \\}
        \\
        \\export type OptAligned = {
        \\    align(64) x?: u64,
        \\    y: u64
        \\}
        \\
        \\export type LegacyAlignField = {
        \\    align: u64
        \\}
        \\
        \\export type Input = {
        \\    counter: PaddedCounter,
        \\    two: TwoCacheLines,
        \\    csecond: CSecondAligned,
        \\    opt: OptAligned,
        \\    legacy: LegacyAlignField
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return (
        \\        in.counter.value +
        \\        in.counter.other +
        \\        in.two.a +
        \\        in.two.b +
        \\        in.csecond.head +
        \\        in.csecond.tail +
        \\        (in.opt.x ?? 0) +
        \\        in.opt.y +
        \\        in.legacy.align
        \\    )
        \\}
    ;

    const fmt_res = try compiler.format(allocator, src, "m2a_align.zx");

    defer fmt_res.deinit(allocator);

    try std.testing.expect(fmt_res == .source);
    try std.testing.expect(std.mem.indexOf(u8, fmt_res.source, "align(64) value: u64") != null);
    try std.testing.expect(std.mem.indexOf(u8, fmt_res.source, "align(64) a: u64") != null);
    try std.testing.expect(std.mem.indexOf(u8, fmt_res.source, "align(64) tail: u64") != null);
    try std.testing.expect(std.mem.indexOf(u8, fmt_res.source, "align(64) x?: u64") != null);
    try std.testing.expect(std.mem.indexOf(u8, fmt_res.source, "align: u64") != null);

    const fmt_res_2 = try compiler.format(allocator, fmt_res.source, "m2a_align.zx");

    defer fmt_res_2.deinit(allocator);

    try std.testing.expect(fmt_res_2 == .source);
    try std.testing.expectEqualStrings(fmt_res.source, fmt_res_2.source);

    const code = try compileZx(allocator, fmt_res.source);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "value: u64 align(64),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "a: u64 align(64),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "b: u64 align(64),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "extern struct") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "tail: u64 align(64),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "x: ?u64 align(64),") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-a align(N) layout and runtime" {
        \\    try std.testing.expectEqual(@as(usize, 64), @alignOf(gen.PaddedCounter));
        \\    try std.testing.expectEqual(@as(usize, 64), @sizeOf(gen.PaddedCounter));
        \\
        \\    try std.testing.expectEqual(@as(usize, 64), @alignOf(gen.TwoCacheLines));
        \\    try std.testing.expectEqual(@as(usize, 128), @sizeOf(gen.TwoCacheLines));
        \\    const off_a = @offsetOf(gen.TwoCacheLines, "a");
        \\    const off_b = @offsetOf(gen.TwoCacheLines, "b");
        \\    try std.testing.expectEqual(@as(usize, 64), if (off_a > off_b) off_a - off_b else off_b - off_a);
        \\
        \\    try std.testing.expectEqual(@as(usize, 64), @alignOf(gen.CSecondAligned));
        \\    try std.testing.expectEqual(@as(usize, 64), @offsetOf(gen.CSecondAligned, "tail"));
        \\    try std.testing.expectEqual(@as(usize, 128), @sizeOf(gen.CSecondAligned));
        \\
        \\    try std.testing.expectEqual(@as(usize, 64), @alignOf(gen.OptAligned));
        \\
        \\    const total = try gen.executeIn(std.testing.failing_allocator, .{
        \\        .counter = .{ .value = 10, .other = 20 },
        \\        .two = .{ .a = 3, .b = 4 },
        \\        .csecond = .{ .head = 8, .tail = 9 },
        \\        .opt = .{ .x = 5, .y = 6 },
        \\        .legacy = .{ .@"align" = 7 },
        \\    });
        \\
        \\    try std.testing.expectEqual(@as(u64, 72), total);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "M2-a(1) negative: invalid struct field align(N) and unknown modifiers fail at compile time" {
    const allocator = std.testing.allocator;

    try expectCompileError(allocator,
        \\export type BadPow2 = {
        \\    align(3) x: u64
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    , &.{ "align", "power" });

    try expectCompileError(allocator,
        \\export type BadZero = {
        \\    align(0) x: u64
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    , &.{ "align", "power", "positive", "zero" });

    try expectCompileError(allocator,
        \\export type BadMod = {
        \\    foo(64) x: u64
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    , &.{ "modifier", "foo", "align", "expected" });
}

test "M2-a(2): FixedArray<T, N> operations, zero heap allocation, OOB check, toArray(), and nested align(64)" {
    const allocator = std.testing.allocator;

    const zero_alloc_src =
        \\export type PaddedCounter = {
        \\    align(64) value: u64,
        \\    other: u64
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    len: u64,
        \\    first: u64,
        \\    mutated_sum: u64,
        \\    filled_last: u64,
        \\    padded_val: u64,
        \\    loop_lit_val: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const a: FixedArray<u64, 4> = [1, 2, 3, 4]
        \\    const f: FixedArray<u64, 4> = FixedArray.filled(7)
        \\
        \\    const mutated: FixedArray<u64, 4> = loop({ i: 0, arr: a }, {
        \\        while: s => s.i < s.arr.length,
        \\        next: s => {
        \\            s.arr[s.i] = s.arr[s.i] + in
        \\            s.i += 1
        \\        },
        \\        return: s => s.arr
        \\    })
        \\
        \\    const padded: FixedArray<PaddedCounter, 2> = [
        \\        { value: 11, other: 1 },
        \\        { value: 22, other: 2 }
        \\    ]
        \\
        \\    const loop_lit_val = loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            const pair: FixedArray<u64, 2> = [10, 20]
        \\            s.acc += pair[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return {
        \\        len: a.length,
        \\        first: a[0],
        \\        mutated_sum: mutated[0] + mutated[1] + mutated[2] + mutated[3],
        \\        filled_last: f[3],
        \\        padded_val: padded[1].value + padded[0].other,
        \\        loop_lit_val
        \\    }
        \\}
    ;

    const zero_code = try compileZx(allocator, zero_alloc_src);

    defer allocator.free(zero_code);

    try std.testing.expect(std.mem.indexOf(u8, zero_code, "zx_scratch_arena") == null);
    try std.testing.expect(std.mem.indexOf(u8, zero_code, "zx_scratch_allocator") == null);

    const zero_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-a FixedArray zero heap allocation" {
        \\    try std.testing.expectEqual(@as(usize, 64), @alignOf(gen.PaddedCounter));
        \\    const out = try gen.executeIn(std.testing.failing_allocator, 10);
        \\    try std.testing.expectEqual(@as(u64, 4), out.len);
        \\    try std.testing.expectEqual(@as(u64, 1), out.first);
        \\    try std.testing.expectEqual(@as(u64, 50), out.mutated_sum);
        \\    try std.testing.expectEqual(@as(u64, 7), out.filled_last);
        \\    try std.testing.expectEqual(@as(u64, 23), out.padded_val);
        \\    try std.testing.expectEqual(@as(u64, 30), out.loop_lit_val);
        \\}
    ;

    try runGeneratedRunner(allocator, zero_code, zero_runner);

    const oob_and_toarray_src =
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const a: FixedArray<u64, 4> = [10, 20, 30, 40]
        \\    const x = a[in]
        \\    const tail: FixedArray<u64, 1> = [x]
        \\    const arr = a.toArray()
        \\
        \\    return arr.concat(tail.toArray()).value
        \\}
    ;

    const oob_code = try compileZx(allocator, oob_and_toarray_src);

    defer allocator.free(oob_code);

    const oob_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-a FixedArray OOB and toArray" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const ok = try gen.executeIn(arena.allocator(), 2);
        \\    try std.testing.expectEqualSlices(u64, &.{ 10, 20, 30, 40, 30 }, ok);
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), 4));
        \\}
    ;

    try runGeneratedRunner(allocator, oob_code, oob_runner);
}

test "M2-a(2) negative: FixedArray wrong literal length, length 0, and void element fail at compile time" {
    const allocator = std.testing.allocator;

    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: FixedArray<u64, 4> = [1, 2, 3]
        \\
        \\    return a[0] + in
        \\}
    , &.{ "4", "3", "length", "mismatch", "FixedArray" });

    try expectCompileError(allocator,
        \\export type Input = FixedArray<u64, 0>
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.length
        \\}
    , &.{ "0", "FixedArray", "length", "positive" });

    try expectCompileError(allocator,
        \\export type Input = FixedArray<void, 4>
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.length
        \\}
    , &.{ "void", "FixedArray", "element" });
}

test "M2-a(3): exclusive writable AlignedSlice<T, A> positive, loop update, OOB, and ownership-conflict checks" {
    const allocator = std.testing.allocator;

    const ok_src =
        \\export type Input = {
        \\    write_idx: u64,
        \\    copy_off: u64
        \\}
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: AlignedSlice<u8, 64> = AlignedSlice.alloc(16)
        \\
        \\    buf.fill(9)
        \\    buf.write(in.write_idx, 42)
        \\    buf.copyFrom(in.copy_off, [1, 2, 3])
        \\
        \\    const updated: AlignedSlice<u8, 64> = loop({ i: 0, s: buf }, {
        \\        while: st => st.i < 3,
        \\        next: st => {
        \\            st.s[10 + st.i] = (50 + st.i).trunc_u8
        \\            st.i += 1
        \\        },
        \\        return: st => st.s
        \\    })
        \\
        \\    return copy(updated.asSlice())
        \\}
    ;

    const verified_ok = try compileVerified(allocator, ok_src);

    defer verified_ok.deinit(allocator);

    if (verified_ok == .diagnostic) {
        std.debug.print("M2-a(3) unexpected verified diagnostic ({s}): {s}\n", .{ @tagName(verified_ok.diagnostic.code), verified_ok.diagnostic.message });
    }

    try std.testing.expect(verified_ok == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-a AlignedSlice exclusive writes and OOB" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), .{ .write_idx = 0, .copy_off = 4 });
        \\    try std.testing.expectEqual(@as(usize, 16), out.len);
        \\    try std.testing.expectEqual(@as(u8, 42), out[0]);
        \\    try std.testing.expectEqual(@as(u8, 9), out[1]);
        \\    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, out[4..7]);
        \\    try std.testing.expectEqualSlices(u8, &.{ 50, 51, 52 }, out[10..13]);
        \\    try std.testing.expectEqual(@as(u8, 9), out[15]);
        \\
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{ .write_idx = 16, .copy_off = 4 }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{ .write_idx = 0, .copy_off = 14 }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{ .write_idx = 0, .copy_off = 100 }));
        \\}
    ;

    try runGeneratedRunner(allocator, verified_ok.source, runner_code);

    // Parameter mutation must fail with ownership-conflict
    try expectOwnershipConflict(allocator,
        \\export type Input = AlignedSlice<u8, 64>
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    in.write(0, 1)
        \\
        \\    return in[0]
        \\}
    );

    try expectOwnershipConflict(allocator,
        \\export type Input = AlignedSlice<u8, 64>
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    in.copyFrom(0, [1, 2])
        \\
        \\    return in[0]
        \\}
    );

    try expectOwnershipConflict(allocator,
        \\export type Input = AlignedSlice<u8, 64>
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    in.fill(7)
        \\
        \\    return in[0]
        \\}
    );

    try expectOwnershipConflict(allocator,
        \\export type Input = AlignedSlice<u8, 64>
        \\
        \\export type Output = AlignedSlice<u8, 64>
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, s: in }, {
        \\        while: st => st.i < 1,
        \\        next: st => {
        \\            st.s[0] = 1
        \\            st.i += 1
        \\        },
        \\        return: st => st.s
        \\    })
        \\}
    );

    // Aliased local mutation must fail with ownership-conflict
    try expectOwnershipConflict(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const a: AlignedSlice<u8, 64> = AlignedSlice.alloc(64)
        \\    const b = a
        \\
        \\    a.write(0, in.trunc_u8)
        \\
        \\    return b[0]
        \\}
    );

    // Mutating read-only PageRegion.asAlignedSlice() view must fail with ownership-conflict
    try expectOwnershipConflict(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const region = PageRegion.map(4096)
        \\
        \\    region.commit(0, 4096)
        \\
        \\    const view = region.asAlignedSlice()
        \\
        \\    view.write(0, in.trunc_u8)
        \\
        \\    const out = view[0]
        \\
        \\    region.release()
        \\
        \\    return out
        \\}
    );
}

test "M2-a(4): writable PageRegion, intoAlignedSlice() ownership transfer, OOB, and use-after-move" {
    const allocator = std.testing.allocator;

    const ok_src =
        \\export type Input = {
        \\    set_off: u64,
        \\    write_off: u64
        \\}
        \\
        \\export type Output = {
        \\    b0: u8,
        \\    b1: u8,
        \\    b2: u8,
        \\    b3: u8,
        \\    owned_b10: u8
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const r1 = PageRegion.map(4096)
        \\
        \\    r1.commit(0, 4096)
        \\    r1.setByte(in.set_off, 0xAB)
        \\    r1.write(in.write_off, [1, 2, 3])
        \\
        \\    const view = r1.asAlignedSlice()
        \\    const b0 = view[0]
        \\    const b1 = view[1]
        \\    const b2 = view[2]
        \\    const b3 = view[3]
        \\
        \\    r1.release()
        \\
        \\    const r2 = PageRegion.map(4096)
        \\
        \\    r2.commit(0, 4096)
        \\
        \\    const owned = r2.intoAlignedSlice()
        \\
        \\    owned.write(10, 77)
        \\
        \\    const owned_b10 = owned[10]
        \\
        \\    return { b0, b1, b2, b3, owned_b10 }
        \\}
    ;

    const verified_ok = try compileVerified(allocator, ok_src);

    defer verified_ok.deinit(allocator);

    if (verified_ok == .diagnostic) {
        std.debug.print("M2-a(4) unexpected verified diagnostic ({s}): {s}\n", .{ @tagName(verified_ok.diagnostic.code), verified_ok.diagnostic.message });
    }

    try std.testing.expect(verified_ok == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-a PageRegion write/setByte/intoAlignedSlice" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), .{ .set_off = 0, .write_off = 1 });
        \\    try std.testing.expectEqual(@as(u8, 0xAB), out.b0);
        \\    try std.testing.expectEqual(@as(u8, 1), out.b1);
        \\    try std.testing.expectEqual(@as(u8, 2), out.b2);
        \\    try std.testing.expectEqual(@as(u8, 3), out.b3);
        \\    try std.testing.expectEqual(@as(u8, 77), out.owned_b10);
        \\
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{ .set_off = 4096, .write_off = 1 }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{ .set_off = 0, .write_off = 4095 }));
        \\}
    ;

    try runGeneratedRunner(allocator, verified_ok.source, runner_code);

    // Using region after intoAlignedSlice() must fail with use-after-move
    try expectCompileError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const region = PageRegion.map(4096)
        \\
        \\    region.commit(0, 4096)
        \\
        \\    const owned = region.intoAlignedSlice()
        \\
        \\    region.release()
        \\
        \\    return owned[in]
        \\}
    , &.{ "moved", "consumed", "released", "ownership", "affine", "already" });
}

test "DX-14(1): overlapping AlignedSlice.copyFrom handles forward and backward overlap safely" {
    const allocator = std.testing.allocator;

    const ok_src =
        \\export type Input = {
        \\    right_off: u64,
        \\    left_off: u64
        \\}
        \\
        \\export type Output = {
        \\    right_shifted: u8[],
        \\    left_shifted: u8[],
        \\    same_range: u8[],
        \\    empty_copy: u8[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const a: AlignedSlice<u8, 64> = AlignedSlice.alloc(8)
        \\
        \\    a.copyFrom(0, [1, 2, 3, 4, 5, 6, 7, 8])
        \\    a.copyFrom(in.right_off, a.asSlice().slice(0, 4))
        \\
        \\    const b: AlignedSlice<u8, 64> = AlignedSlice.alloc(8)
        \\
        \\    b.copyFrom(0, [1, 2, 3, 4, 5, 6, 7, 8])
        \\    b.copyFrom(in.left_off, b.asSlice().slice(2, 6))
        \\
        \\    const c: AlignedSlice<u8, 64> = AlignedSlice.alloc(8)
        \\
        \\    c.copyFrom(0, [1, 2, 3, 4, 5, 6, 7, 8])
        \\    c.copyFrom(in.right_off, c.asSlice().slice(2, 6))
        \\
        \\    const d: AlignedSlice<u8, 64> = AlignedSlice.alloc(8)
        \\
        \\    d.copyFrom(0, [1, 2, 3, 4, 5, 6, 7, 8])
        \\    d.copyFrom(8, d.asSlice().slice(0, 0))
        \\
        \\    return {
        \\        right_shifted: copy(a.asSlice()),
        \\        left_shifted: copy(b.asSlice()),
        \\        same_range: copy(c.asSlice()),
        \\        empty_copy: copy(d.asSlice())
        \\    }
        \\}
    ;

    const verified_ok = try compileVerified(allocator, ok_src);

    defer verified_ok.deinit(allocator);

    if (verified_ok == .diagnostic) {
        std.debug.print("DX-14(1) unexpected verified diagnostic ({s}): {s}\n", .{ @tagName(verified_ok.diagnostic.code), verified_ok.diagnostic.message });
    }

    try std.testing.expect(verified_ok == .source);
    try std.testing.expect(std.mem.indexOf(u8, verified_ok.source, "copyForwards") != null);
    try std.testing.expect(std.mem.indexOf(u8, verified_ok.source, "copyBackwards") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "DX-14 overlapping AlignedSlice.copyFrom" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), .{ .right_off = 2, .left_off = 0 });
        \\    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 1, 2, 3, 4, 7, 8 }, out.right_shifted);
        \\    try std.testing.expectEqualSlices(u8, &.{ 3, 4, 5, 6, 5, 6, 7, 8 }, out.left_shifted);
        \\    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5, 6, 7, 8 }, out.same_range);
        \\    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5, 6, 7, 8 }, out.empty_copy);
        \\}
    ;

    try runGeneratedRunner(allocator, verified_ok.source, runner_code);
}

fn validAlignObjectLabel(label: []const u8) bool {
    const kinds = [_]u8{
        @backingInt(compiler.ir.TypeTable.Rows.Kind.scalar),
        @backingInt(compiler.ir.TypeTable.Rows.Kind.object),
    };

    const first = [_]u32{ @backingInt(compiler.ir.Scalar.u64), 0 };
    const second = [_]u32{ 0, 2 };
    const labels = [_][]const u8{ "", label };
    const field_types = [_]u32{ 0, 0 };
    const field_names = [_][]const u8{ "a", "b" };

    const table: compiler.ir.TypeTable = .{
        .kinds = &kinds,
        .first = &first,
        .second = &second,
        .labels = &labels,
        .field_types = &field_types,
        .field_names = &field_names,
    };

    return table.validStructure();
}

test "DX-14(3): TypeTable align label validation" {
    try std.testing.expect(validAlignObjectLabel("align:0=64"));
    try std.testing.expect(validAlignObjectLabel("align:0=16,1=64"));
    try std.testing.expect(validAlignObjectLabel("extern:c:Foo|align:0=64"));
    try std.testing.expect(validAlignObjectLabel("extern:c:Foo"));
    try std.testing.expect(!validAlignObjectLabel("align:"));
    try std.testing.expect(!validAlignObjectLabel("align:0=3"));
    try std.testing.expect(!validAlignObjectLabel("align:0=0"));
    try std.testing.expect(!validAlignObjectLabel("align:2=64"));
    try std.testing.expect(!validAlignObjectLabel("align:0=64,"));
    try std.testing.expect(!validAlignObjectLabel("align:0=64,bad"));
    try std.testing.expect(!validAlignObjectLabel("extern:c:|align:0=64"));
    try std.testing.expect(!validAlignObjectLabel("extern:c:Foo|align:0=5"));
}

test "DX-14(4): conservative ownership-conflict rejection on subscript AlignedSlice mutation" {
    const allocator = std.testing.allocator;

    try expectOwnershipConflict(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const arr: AlignedSlice<u8, 64>[] = [AlignedSlice.alloc(8)]
        \\
        \\    arr[0].write(0, in.trunc_u8)
        \\
        \\    return arr[0][0]
        \\}
    );

    try expectOwnershipConflict(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const arr: AlignedSlice<u8, 64>[] = [AlignedSlice.alloc(8)]
        \\
        \\    arr[0].copyFrom(0, [1, in.trunc_u8])
        \\
        \\    return arr[0][0]
        \\}
    );
}

test "AR-6: AlignedSlice disjoint subscript accesses allow in-place writes while overlapping or unguarded indices fail" {
    const allocator = std.testing.allocator;

    const lit_src =
        \\export type Input = {
        \\    v: u8
        \\}
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const arr: AlignedSlice<u8, 64>[] = [
        \\        AlignedSlice.alloc(8),
        \\        AlignedSlice.alloc(8)
        \\    ]
        \\
        \\    arr[1].fill(in.v)
        \\    arr[0].write(0, 42)
        \\
        \\    return arr[1][0]
        \\}
    ;

    const lit_res = try compileVerified(allocator, lit_src);

    defer lit_res.deinit(allocator);

    if (lit_res == .diagnostic) {
        std.debug.print("AR-6 literal diagnostic ({s}): {s}\n", .{ @tagName(lit_res.diagnostic.code), lit_res.diagnostic.message });
    }

    try std.testing.expect(lit_res == .source);

    try runGeneratedRunner(allocator, lit_res.source,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "AR-6 literal disjoint subscripts" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .v = 17 });
        \\    try std.testing.expectEqual(@as(u8, 17), out);
        \\}
    );

    const off_src =
        \\export type Input = {
        \\    i: u64
        \\}
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const arr: AlignedSlice<u8, 64>[] = [
        \\        AlignedSlice.alloc(8),
        \\        AlignedSlice.alloc(8),
        \\        AlignedSlice.alloc(8)
        \\    ]
        \\
        \\    if (in.i >= 2) {
        \\        return 0
        \\    }
        \\
        \\    arr[in.i + 1].fill(19)
        \\    arr[in.i].write(0, 42)
        \\
        \\    return arr[in.i + 1][0]
        \\}
    ;

    const off_res = try compileVerified(allocator, off_src);

    defer off_res.deinit(allocator);

    if (off_res == .diagnostic) {
        std.debug.print("AR-6 offset diagnostic ({s}): {s}\n", .{ @tagName(off_res.diagnostic.code), off_res.diagnostic.message });
    }

    try std.testing.expect(off_res == .source);

    try runGeneratedRunner(allocator, off_res.source,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "AR-6 checked offset disjoint subscripts" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .i = 0 });
        \\    try std.testing.expectEqual(@as(u8, 19), out);
        \\}
    );

    const branch_src =
        \\export type Input = {
        \\    i: u64,
        \\    j: u64
        \\}
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const arr: AlignedSlice<u8, 64>[] = [
        \\        AlignedSlice.alloc(8),
        \\        AlignedSlice.alloc(8)
        \\    ]
        \\
        \\    if (in.i >= 2 || in.j >= 2) {
        \\        return 0
        \\    }
        \\
        \\    if (in.i < in.j) {
        \\        arr[in.j].fill(33)
        \\        arr[in.i].write(0, 42)
        \\
        \\        return arr[in.j][0]
        \\    }
        \\
        \\    return 0
        \\}
    ;

    const branch_res = try compileVerified(allocator, branch_src);

    defer branch_res.deinit(allocator);

    if (branch_res == .diagnostic) {
        std.debug.print("AR-6 branch diagnostic ({s}): {s}\n", .{ @tagName(branch_res.diagnostic.code), branch_res.diagnostic.message });
    }

    try std.testing.expect(branch_res == .source);

    try runGeneratedRunner(allocator, branch_res.source,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "AR-6 branch-guarded disjoint subscripts" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .i = 0, .j = 1 });
        \\    try std.testing.expectEqual(@as(u8, 33), out);
        \\}
    );

    try expectOwnershipConflict(allocator,
        \\export type Input = {
        \\    i: u64,
        \\    j: u64
        \\}
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const arr: AlignedSlice<u8, 64>[] = [
        \\        AlignedSlice.alloc(8),
        \\        AlignedSlice.alloc(8)
        \\    ]
        \\
        \\    if (in.i >= 2 || in.j >= 2) {
        \\        return 0
        \\    }
        \\
        \\    arr[in.i].write(0, 42)
        \\
        \\    return arr[in.j][0]
        \\}
    );

    try expectOwnershipConflict(allocator,
        \\export type Output = u8
        \\
        \\export default function (): Output {
        \\    const a: AlignedSlice<u8, 64> = AlignedSlice.alloc(8)
        \\    const arr: AlignedSlice<u8, 64>[] = [a, a]
        \\
        \\    arr[0].write(0, 1)
        \\
        \\    return arr[1][0]
        \\}
    );
}
