const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "fs2b_test.zx");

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
    const result = try compiler.compile(allocator, source, "fs2b_neg_test.zx");

    defer result.deinit(allocator);

    switch (result) {
        .source => {
            std.debug.print("expected compile error matching {any}, but compiled cleanly\n", .{expected_substrs});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (issue.code == .spacing) {
                std.debug.print("unexpected formatting lint error ({s}) masked semantic negative test: {s}\n", .{ @tagName(issue.code), issue.message });

                return error.TestUnexpectedDiagnostic;
            }

            if (!matchesAnyIgnoreCase(issue.message, expected_substrs)) {
                std.debug.print("diagnostic mismatch: expected one of {any}, got '{s}' ({s})\n", .{ expected_substrs, issue.message, @tagName(issue.code) });

                return error.TestUnexpectedDiagnostic;
            }
        },
    }
}

fn expectRxError(
    allocator: std.mem.Allocator,
    rx_src: []const u8,
    sources: []const compiler.project.Source,
    expected_substrs: []const []const u8,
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
            std.debug.print("expected RX error matching {any}, but inferred cleanly\n", .{expected_substrs});

            return error.TestExpectedRxError;
        },
        .diagnostic => |issue| {
            if (std.mem.eql(u8, issue.code, "spacing")) {
                std.debug.print("unexpected formatting lint error ({s}) masked semantic negative test: {s}\n", .{ issue.code, issue.message });

                return error.TestUnexpectedDiagnostic;
            }

            if (!matchesAnyIgnoreCase(issue.message, expected_substrs)) {
                std.debug.print("rx diagnostic mismatch: expected one of {any}, got '{s}'\n", .{ expected_substrs, issue.message });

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
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{ proc.stdout, proc.stderr, generated_code });

        return error.ChildProcessFailed;
    }
}

fn countOccurrences(haystack: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var index: usize = 0;

    while (std.mem.indexOfPos(u8, haystack, index, needle)) |pos| {
        count += 1;
        index = pos + needle.len;
    }

    return count;
}

test "FS-2b runtime: Atomic<u32>, Atomic<u64>, Atomic<i64>, Atomic<bool> operations and emitted Zig" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    seed_u32: u32,
        \\    seed_u64: u64,
        \\    seed_i64: i64,
        \\    seed_bool: bool
        \\}
        \\
        \\export type Output = {
        \\    u32_init: u32,
        \\    u32_add_prev: u32,
        \\    u32_sub_prev: u32,
        \\    u32_or_prev: u32,
        \\    u32_and_prev: u32,
        \\    u32_xor_prev: u32,
        \\    u32_cas_hit: u32?,
        \\    u32_cas_miss: u32?,
        \\    u32_cas_weak_miss: u32?,
        \\    u32_cas_weak_hit_ok: bool,
        \\    u32_final: u32,
        \\    u64_add_prev: u64,
        \\    u64_sub_prev: u64,
        \\    u64_final: u64,
        \\    i64_add_prev: i64,
        \\    i64_sub_prev: i64,
        \\    i64_final: i64,
        \\    bool_before: bool,
        \\    bool_after: bool,
        \\    bool_cas_hit: bool?,
        \\    bool_cas_miss: bool?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const a32: Atomic<u32> = Atomic.init(in.seed_u32)
        \\    const u32_init = a32.load(MemoryOrder.Acquire)
        \\
        \\    a32.store(16, MemoryOrder.Release)
        \\
        \\    const u32_add_prev = a32.fetchAdd(4, MemoryOrder.AcqRel)
        \\    const u32_sub_prev = a32.fetchSub(5, MemoryOrder.Monotonic)
        \\    const u32_or_prev = a32.fetchOr(16, MemoryOrder.SeqCst)
        \\    const u32_and_prev = a32.fetchAnd(27, MemoryOrder.AcqRel)
        \\    const u32_xor_prev = a32.fetchXor(3, MemoryOrder.Monotonic)
        \\    const u32_cas_hit = a32.compareExchangeStrong(24, 42, MemoryOrder.SeqCst, MemoryOrder.Acquire)
        \\    const u32_cas_miss = a32.compareExchangeStrong(24, 99, MemoryOrder.AcqRel, MemoryOrder.Monotonic)
        \\    const u32_cas_weak_miss = a32.compareExchangeWeak(1, 99, MemoryOrder.AcqRel, MemoryOrder.Acquire)
        \\
        \\    const u32_cas_weak_hit_ok = loop({ done: false, attempts: 0 }, {
        \\        while: s => !s.done && s.attempts < 64,
        \\        next: s => {
        \\            const r = a32.compareExchangeWeak(42, 55, MemoryOrder.AcqRel, MemoryOrder.Acquire)
        \\
        \\            if (r.is_null) {
        \\                s.done = true
        \\            }
        \\
        \\            s.attempts += 1
        \\        },
        \\        return: s => s.done
        \\    })
        \\
        \\    const u32_final = a32.load(MemoryOrder.SeqCst)
        \\
        \\    const a64: Atomic<u64> = Atomic.init(in.seed_u64)
        \\
        \\    a64.store(1000, MemoryOrder.Monotonic)
        \\
        \\    const u64_add_prev = a64.fetchAdd(234, MemoryOrder.SeqCst)
        \\    const u64_sub_prev = a64.fetchSub(34, MemoryOrder.Monotonic)
        \\    const u64_final = a64.load(MemoryOrder.Acquire)
        \\
        \\    const ai64: Atomic<i64> = Atomic.init(in.seed_i64)
        \\    const i64_add_prev = ai64.fetchAdd(12, MemoryOrder.AcqRel)
        \\    const i64_sub_prev = ai64.fetchSub(10, MemoryOrder.SeqCst)
        \\
        \\    ai64.store(-42, MemoryOrder.Release)
        \\
        \\    const i64_final = ai64.load(MemoryOrder.Monotonic)
        \\
        \\    const ab: Atomic<bool> = Atomic.init(in.seed_bool)
        \\    const bool_before = ab.load(MemoryOrder.Acquire)
        \\
        \\    ab.store(true, MemoryOrder.SeqCst)
        \\
        \\    const bool_after = ab.load(MemoryOrder.Monotonic)
        \\    const bool_cas_hit = ab.compareExchangeStrong(true, false, MemoryOrder.SeqCst, MemoryOrder.Acquire)
        \\    const bool_cas_miss = ab.compareExchangeStrong(true, true, MemoryOrder.Acquire, MemoryOrder.Monotonic)
        \\
        \\    return {
        \\        u32_init,
        \\        u32_add_prev,
        \\        u32_sub_prev,
        \\        u32_or_prev,
        \\        u32_and_prev,
        \\        u32_xor_prev,
        \\        u32_cas_hit,
        \\        u32_cas_miss,
        \\        u32_cas_weak_miss,
        \\        u32_cas_weak_hit_ok,
        \\        u32_final,
        \\        u64_add_prev,
        \\        u64_sub_prev,
        \\        u64_final,
        \\        i64_add_prev,
        \\        i64_sub_prev,
        \\        i64_final,
        \\        bool_before,
        \\        bool_after,
        \\        bool_cas_hit,
        \\        bool_cas_miss
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "@atomicLoad") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@atomicStore") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@atomicRmw") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@cmpxchgWeak") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@cmpxchgStrong") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "memory.write") == null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2b atomic runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .seed_u32 = 10,
        \\        .seed_u64 = 100,
        \\        .seed_i64 = -5,
        \\        .seed_bool = false,
        \\    });
        \\
        \\    try std.testing.expectEqual(@as(u32, 10), out.u32_init);
        \\    try std.testing.expectEqual(@as(u32, 16), out.u32_add_prev);
        \\    try std.testing.expectEqual(@as(u32, 20), out.u32_sub_prev);
        \\    try std.testing.expectEqual(@as(u32, 15), out.u32_or_prev);
        \\    try std.testing.expectEqual(@as(u32, 31), out.u32_and_prev);
        \\    try std.testing.expectEqual(@as(u32, 27), out.u32_xor_prev);
        \\    try std.testing.expectEqual(@as(?u32, null), out.u32_cas_hit);
        \\    try std.testing.expectEqual(@as(?u32, 42), out.u32_cas_miss);
        \\    try std.testing.expectEqual(@as(?u32, 42), out.u32_cas_weak_miss);
        \\    try std.testing.expect(out.u32_cas_weak_hit_ok);
        \\    try std.testing.expectEqual(@as(u32, 55), out.u32_final);
        \\
        \\    try std.testing.expectEqual(@as(u64, 1000), out.u64_add_prev);
        \\    try std.testing.expectEqual(@as(u64, 1234), out.u64_sub_prev);
        \\    try std.testing.expectEqual(@as(u64, 1200), out.u64_final);
        \\
        \\    try std.testing.expectEqual(@as(i64, -5), out.i64_add_prev);
        \\    try std.testing.expectEqual(@as(i64, 7), out.i64_sub_prev);
        \\    try std.testing.expectEqual(@as(i64, -42), out.i64_final);
        \\
        \\    try std.testing.expect(!out.bool_before);
        \\    try std.testing.expect(out.bool_after);
        \\    try std.testing.expectEqual(@as(?bool, null), out.bool_cas_hit);
        \\    try std.testing.expectEqual(@as(?bool, false), out.bool_cas_miss);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "FS-2b runtime: multi-threaded Atomic<u32> contention across 4 threads" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = Atomic<u32>
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return in.fetchAdd(1, MemoryOrder.AcqRel)
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "@atomicRmw") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "memory.write") == null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\const Worker = struct {
        \\    counter: *std.atomic.Value(u32),
        \\
        \\    fn run(self: *Worker) void {
        \\        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\        defer arena.deinit();
        \\
        \\        var i: u32 = 0;
        \\        while (i < 10_000) : (i += 1) {
        \\            _ = gen.executeIn(arena.allocator(), self.counter) catch unreachable;
        \\        }
        \\    }
        \\};
        \\
        \\test "FS-2b atomic contention" {
        \\    var counter = std.atomic.Value(u32).init(0);
        \\    var workers: [4]Worker = .{
        \\        .{ .counter = &counter },
        \\        .{ .counter = &counter },
        \\        .{ .counter = &counter },
        \\        .{ .counter = &counter },
        \\    };
        \\    var threads: [4]std.Thread = undefined;
        \\
        \\    for (&threads, &workers) |*t, *w| {
        \\        t.* = try std.Thread.spawn(.{}, Worker.run, .{w});
        \\    }
        \\    for (threads) |t| {
        \\        t.join();
        \\    }
        \\
        \\    try std.testing.expectEqual(@as(u32, 40_000), counter.load(.acquire));
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "FS-2b runtime: spinLoopHint standalone and inside spin-wait loop" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    spinLoopHint()
        \\
        \\    const flag: Atomic<u32> = Atomic.init(0)
        \\    const init_val: u32 = 0
        \\
        \\    return loop({ i: 0, val: init_val }, {
        \\        while: s => s.val == 0 && s.i < in,
        \\        next: s => {
        \\            spinLoopHint()
        \\
        \\            if (s.i + 1 >= in) {
        \\                flag.store(7, MemoryOrder.Release)
        \\            }
        \\
        \\            s.val = flag.load(MemoryOrder.Acquire)
        \\            s.i += 1
        \\        },
        \\        return: s => s.val
        \\    })
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    try std.testing.expect(countOccurrences(code, "spinLoopHint()") >= 2);
    try std.testing.expect(std.mem.indexOf(u8, code, "memory.write") == null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2b spinLoopHint runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    try std.testing.expectEqual(@as(u32, 7), try gen.executeIn(arena.allocator(), 4));
        \\    try std.testing.expectEqual(@as(u32, 7), try gen.executeIn(arena.allocator(), 1));
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "FS-2b runtime: AlignedSlice<u8, 64> and AlignedSlice<u32, 16> allocation, alignment, and indexing" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    n8: u64,
        \\    n32: u64
        \\}
        \\
        \\export type Output = {
        \\    u8_len: u64,
        \\    u8_length: u64,
        \\    u8_first: u8,
        \\    u8_last: u8,
        \\    u8_slice: u8[],
        \\    u32_len: u64,
        \\    u32_length: u64,
        \\    u32_first: u32,
        \\    u32_last: u32,
        \\    u32_slice: u32[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const s8: AlignedSlice<u8, 64> = AlignedSlice.alloc(in.n8)
        \\    const s32: AlignedSlice<u32, 16> = AlignedSlice.alloc(in.n32)
        \\
        \\    return {
        \\        u8_len: s8.len,
        \\        u8_length: s8.length,
        \\        u8_first: s8[0],
        \\        u8_last: s8[in.n8 - 1],
        \\        u8_slice: s8.asSlice(),
        \\        u32_len: s32.len,
        \\        u32_length: s32.length,
        \\        u32_first: s32[0],
        \\        u32_last: s32[in.n32 - 1],
        \\        u32_slice: s32.asSlice()
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "align(64)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "align(16)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "memory.write") == null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2b AlignedSlice runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .n8 = 128,
        \\        .n32 = 16,
        \\    });
        \\
        \\    try std.testing.expectEqual(@as(u64, 128), out.u8_len);
        \\    try std.testing.expectEqual(@as(u64, 128), out.u8_length);
        \\    try std.testing.expectEqual(@as(u8, 0), out.u8_first);
        \\    try std.testing.expectEqual(@as(u8, 0), out.u8_last);
        \\    try std.testing.expectEqual(@as(usize, 128), out.u8_slice.len);
        \\    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(out.u8_slice.ptr) % 64);
        \\    for (out.u8_slice) |byte| {
        \\        try std.testing.expectEqual(@as(u8, 0), byte);
        \\    }
        \\
        \\    try std.testing.expectEqual(@as(u64, 16), out.u32_len);
        \\    try std.testing.expectEqual(@as(u64, 16), out.u32_length);
        \\    try std.testing.expectEqual(@as(u32, 0), out.u32_first);
        \\    try std.testing.expectEqual(@as(u32, 0), out.u32_last);
        \\    try std.testing.expectEqual(@as(usize, 16), out.u32_slice.len);
        \\    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(out.u32_slice.ptr) % 16);
        \\    for (out.u32_slice) |word| {
        \\        try std.testing.expectEqual(@as(u32, 0), word);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "FS-2b runtime: PageRegion map, commit, asAlignedSlice, release, zero-size, and out-of-bounds commit" {
    const allocator = std.testing.allocator;

    const lifecycle_src =
        \\export type Input = {
        \\    size: u64,
        \\    commit_offset: u64,
        \\    commit_len: u64
        \\}
        \\
        \\export type Output = {
        \\    len: u64,
        \\    length: u64,
        \\    all_zero: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const region: PageRegion = PageRegion.map(in.size)
        \\    const len = region.len
        \\    const length = region.length
        \\
        \\    region.commit(in.commit_offset, in.commit_len)
        \\
        \\    const view = region.asAlignedSlice()
        \\
        \\    const all_zero = loop({ i: 0, ok: true }, {
        \\        while: s => s.i < view.len && s.ok,
        \\        next: s => {
        \\            if (view[s.i] != 0) {
        \\                s.ok = false
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.ok
        \\    })
        \\
        \\    region.release()
        \\
        \\    return {
        \\        len,
        \\        length,
        \\        all_zero
        \\    }
        \\}
    ;

    const lifecycle_code = try compileZx(allocator, lifecycle_src);

    defer allocator.free(lifecycle_code);

    try std.testing.expect(std.mem.indexOf(u8, lifecycle_code, "align(4096)") != null);
    try std.testing.expect(std.mem.indexOf(u8, lifecycle_code, "memory.write") == null);

    const lifecycle_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2b PageRegion lifecycle runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const ok = try gen.executeIn(arena.allocator(), .{
        \\        .size = 4096,
        \\        .commit_offset = 0,
        \\        .commit_len = 4096,
        \\    });
        \\    try std.testing.expectEqual(@as(u64, 4096), ok.len);
        \\    try std.testing.expectEqual(@as(u64, 4096), ok.length);
        \\    try std.testing.expect(ok.all_zero);
        \\
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(arena.allocator(), .{
        \\        .size = 4096,
        \\        .commit_offset = 4096,
        \\        .commit_len = 16,
        \\    }));
        \\}
    ;

    try runGeneratedRunner(allocator, lifecycle_code, lifecycle_runner);

    const zero_src =
        \\export type Input = void
        \\
        \\export type Output = {
        \\    len: u64,
        \\    length: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const region: PageRegion = PageRegion.map(0)
        \\    const len = region.len
        \\    const length = region.length
        \\
        \\    region.release()
        \\
        \\    return {
        \\        len,
        \\        length
        \\    }
        \\}
    ;

    const zero_code = try compileZx(allocator, zero_src);

    defer allocator.free(zero_code);

    const zero_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2b PageRegion zero-size runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try gen.executeIn(arena.allocator(), {});
        \\    try std.testing.expectEqual(@as(u64, 0), out.len);
        \\    try std.testing.expectEqual(@as(u64, 0), out.length);
        \\}
    ;

    try runGeneratedRunner(allocator, zero_code, zero_runner);

    const align_src =
        \\export type Input = void
        \\
        \\export type Output = AlignedSlice<u8, 4096>
        \\
        \\export default function (in: Input): Output {
        \\    const region: PageRegion = PageRegion.map(4096)
        \\
        \\    region.commit(0, 4096)
        \\
        \\    return region.asAlignedSlice()
        \\}
    ;

    const align_code = try compileZx(allocator, align_src);

    defer allocator.free(align_code);

    const align_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2b PageRegion alignment runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const view = try gen.executeIn(arena.allocator(), {});
        \\    try std.testing.expectEqual(@as(usize, 4096), view.len);
        \\    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(view.ptr) % 4096);
        \\    for (view) |byte| {
        \\        try std.testing.expectEqual(@as(u8, 0), byte);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, align_code, align_runner);
}

test "FS-2b negative: invalid Atomic<T> element types" {
    const allocator = std.testing.allocator;

    const neg_f64 =
        \\export type Input = void
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<f64> = Atomic.init(1.0)
        \\
        \\    return a.load(MemoryOrder.Monotonic)
        \\}
    ;

    const neg_string =
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<string> = Atomic.init(in)
        \\
        \\    return a.load(MemoryOrder.Monotonic)
        \\}
    ;

    const neg_bytes =
        \\export type Input = u8[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u8[]> = Atomic.init(in)
        \\
        \\    return a.load(MemoryOrder.Monotonic)
        \\}
    ;

    try expectCompileError(allocator, neg_f64, &.{ "atomic", "integer", "scalar", "element" });
    try expectCompileError(allocator, neg_string, &.{ "atomic", "integer", "scalar", "element" });
    try expectCompileError(allocator, neg_bytes, &.{ "atomic", "integer", "scalar", "element" });
}

test "FS-2b negative: invalid MemoryOrder combinations and runtime order" {
    const allocator = std.testing.allocator;

    const neg_load_release =
        \\export type Input = void
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    return a.load(MemoryOrder.Release)
        \\}
    ;

    const neg_load_acqrel =
        \\export type Input = void
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    return a.load(MemoryOrder.AcqRel)
        \\}
    ;

    const neg_store_acquire =
        \\export type Input = void
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    a.store(1, MemoryOrder.Acquire)
        \\}
    ;

    const neg_store_acqrel =
        \\export type Input = void
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    a.store(1, MemoryOrder.AcqRel)
        \\}
    ;

    const neg_rmw_unordered =
        \\export type Input = void
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    return a.fetchAdd(1, MemoryOrder.Unordered)
        \\}
    ;

    const neg_bool_fetch_add =
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<bool> = Atomic.init(false)
        \\
        \\    return a.fetchAdd(true, MemoryOrder.Monotonic)
        \\}
    ;

    const neg_cmpxchg_fail_stronger_mono_acq =
        \\export type Input = void
        \\
        \\export type Output = u32?
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    return a.compareExchangeStrong(0, 1, MemoryOrder.Monotonic, MemoryOrder.Acquire)
        \\}
    ;

    const neg_cmpxchg_weak_fail_stronger_rel_acq =
        \\export type Input = void
        \\
        \\export type Output = u32?
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    return a.compareExchangeWeak(0, 1, MemoryOrder.Release, MemoryOrder.Acquire)
        \\}
    ;

    const neg_cmpxchg_fail_release =
        \\export type Input = void
        \\
        \\export type Output = u32?
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    return a.compareExchangeStrong(0, 1, MemoryOrder.SeqCst, MemoryOrder.Release)
        \\}
    ;

    const neg_cmpxchg_ok_unordered =
        \\export type Input = void
        \\
        \\export type Output = u32?
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    return a.compareExchangeStrong(0, 1, MemoryOrder.Unordered, MemoryOrder.Monotonic)
        \\}
    ;

    const neg_runtime_order =
        \\export type Input = MemoryOrder
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    return a.load(in)
        \\}
    ;

    const order_needles = &.{ "memoryorder", "memory order", "order", "ordering" };

    try expectCompileError(allocator, neg_load_release, order_needles);
    try expectCompileError(allocator, neg_load_acqrel, order_needles);
    try expectCompileError(allocator, neg_store_acquire, order_needles);
    try expectCompileError(allocator, neg_store_acqrel, order_needles);
    try expectCompileError(allocator, neg_rmw_unordered, order_needles);
    try expectCompileError(allocator, neg_bool_fetch_add, &.{ "integer", "bool", "fetchadd", "atomic" });
    try expectCompileError(allocator, neg_cmpxchg_fail_stronger_mono_acq, order_needles);
    try expectCompileError(allocator, neg_cmpxchg_weak_fail_stronger_rel_acq, order_needles);
    try expectCompileError(allocator, neg_cmpxchg_fail_release, order_needles);
    try expectCompileError(allocator, neg_cmpxchg_ok_unordered, order_needles);
    try expectCompileError(allocator, neg_runtime_order, &.{ "constant", "literal", "memoryorder", "order" });
}

test "FS-2b negative: Atomic purity in private helper and RX <State> updater" {
    const allocator = std.testing.allocator;

    const neg_private_read =
        \\export type Input = u32
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    return readAtomic(in)
        \\}
        \\
        \\function readAtomic(x: u32): u32 {
        \\    const a: Atomic<u32> = Atomic.init(x)
        \\
        \\    return a.load(MemoryOrder.Acquire)
        \\}
    ;

    const neg_private_write =
        \\export type Input = u32
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    writeAtomic(in)
        \\}
        \\
        \\function writeAtomic(x: u32): void {
        \\    const a: Atomic<u32> = Atomic.init(0)
        \\
        \\    a.store(x, MemoryOrder.Release)
        \\}
    ;

    const purity_needles = &.{ "pure", "effect", "atomic", "helper" };

    try expectCompileError(allocator, neg_private_read, purity_needles);
    try expectCompileError(allocator, neg_private_write, purity_needles);

    const counter_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Counter = { value: u32 }
        \\
        \\export const counter = createState<Counter>({
        \\    name: "counter",
        \\    initialState: { value: 0 },
        \\    reducers: {}
        \\})
    ;

    const reducer_needles = &.{ "reducer", "updater", "pure", "effect" };

    try expectRxError(
        allocator,
        \\<Module>
        \\    <Args in={u32} out={u32} />
        \\    <State from="./counter.state" as="c" />
        \\    <Call fn="bad_upd_read" in={$in} />
        \\    <Return value={$ctx.bad_upd_read} />
        \\</Module>
    ,
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{
                .path = "bad_upd_read.zx",
                .source =
                \\import { useState } from "std:state"
                \\
                \\import { counter } from "./counter.state"
                \\
                \\export type Input = u32
                \\
                \\export type Output = u32
                \\
                \\export default function (in: Input): Output {
                \\    const [st, set_st] = useState(counter)
                \\
                \\    set_st(d => {
                \\        const flag: Atomic<u32> = Atomic.init(in)
                \\        d.value = flag.load(MemoryOrder.Acquire)
                \\    })
                \\
                \\    return st.value
                \\}
                ,
            },
        },
        reducer_needles,
    );

    try expectRxError(
        allocator,
        \\<Module>
        \\    <Args in={u32} out={u32} />
        \\    <State from="./counter.state" as="c" />
        \\    <Call fn="bad_upd_write" in={$in} />
        \\    <Return value={$ctx.bad_upd_write} />
        \\</Module>
    ,
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{
                .path = "bad_upd_write.zx",
                .source =
                \\import { useState } from "std:state"
                \\
                \\import { counter } from "./counter.state"
                \\
                \\export type Input = u32
                \\
                \\export type Output = u32
                \\
                \\export default function (in: Input): Output {
                \\    const [st, set_st] = useState(counter)
                \\
                \\    set_st(d => {
                \\        const flag: Atomic<u32> = Atomic.init(0)
                \\        flag.store(in, MemoryOrder.Release)
                \\        d.value = in
                \\    })
                \\
                \\    return st.value
                \\}
                ,
            },
        },
        reducer_needles,
    );
}

test "FS-2b negative: invalid AlignedSlice alignments" {
    const allocator = std.testing.allocator;

    const neg_align_0 =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s: AlignedSlice<u8, 0> = AlignedSlice.alloc(8)
        \\
        \\    return s.len
        \\}
    ;

    const neg_align_3 =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s: AlignedSlice<u8, 3> = AlignedSlice.alloc(8)
        \\
        \\    return s.len
        \\}
    ;

    const neg_align_48 =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s: AlignedSlice<u8, 48> = AlignedSlice.alloc(8)
        \\
        \\    return s.len
        \\}
    ;

    const align_needles = &.{ "alignment", "power of two", "power-of-two", "align" };

    try expectCompileError(allocator, neg_align_0, align_needles);
    try expectCompileError(allocator, neg_align_3, align_needles);
    try expectCompileError(allocator, neg_align_48, align_needles);
}

test "FS-2b negative: affine PageRegion, non-copyable Atomic/PageRegion, and spinLoopHint arity" {
    const allocator = std.testing.allocator;

    const neg_use_after_release_len =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const region: PageRegion = PageRegion.map(4096)
        \\
        \\    region.release()
        \\
        \\    return region.len
        \\}
    ;

    const neg_use_after_release_commit =
        \\export type Input = void
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    const region: PageRegion = PageRegion.map(4096)
        \\
        \\    region.release()
        \\    region.commit(0, 16)
        \\}
    ;

    const neg_double_release =
        \\export type Input = void
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    const region: PageRegion = PageRegion.map(4096)
        \\
        \\    region.release()
        \\    region.release()
        \\}
    ;

    const neg_copy_region =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const region: PageRegion = PageRegion.map(4096)
        \\    const dup = copy(region)
        \\
        \\    region.release()
        \\
        \\    return dup.len
        \\}
    ;

    const neg_copy_atomic =
        \\export type Input = void
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const a: Atomic<u32> = Atomic.init(1)
        \\    const dup = copy(a)
        \\
        \\    return dup.load(MemoryOrder.Monotonic)
        \\}
    ;

    const neg_use_after_move_helper =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const region: PageRegion = PageRegion.map(4096)
        \\    const first = consume(region)
        \\
        \\    return first + region.len
        \\}
        \\
        \\function consume(region: PageRegion): u64 {
        \\    return region.len
        \\}
    ;

    const neg_spin_arity =
        \\export type Input = void
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    spinLoopHint(1)
        \\}
    ;

    const affine_needles = &.{ "moved", "consumed", "released", "ownership", "affine", "already" };
    const copy_needles = &.{ "copy", "non-copyable", "affine", "ownership", "atomic", "pageregion" };

    try expectCompileError(allocator, neg_use_after_release_len, affine_needles);
    try expectCompileError(allocator, neg_use_after_release_commit, affine_needles);
    try expectCompileError(allocator, neg_double_release, affine_needles);
    try expectCompileError(allocator, neg_copy_region, copy_needles);
    try expectCompileError(allocator, neg_copy_atomic, copy_needles);
    try expectCompileError(allocator, neg_use_after_move_helper, affine_needles);
    try expectCompileError(allocator, neg_spin_arity, &.{ "argument", "arity", "spinloophint", "expected" });
}
