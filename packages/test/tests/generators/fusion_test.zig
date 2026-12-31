const std = @import("std");
const compiler = @import("compiler");

fn compileSingle(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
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

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();

        std.debug.print(
            "unexpected IR validation diagnostic ({s}): {s}\n",
            .{ @tagName(issue.code), issue.message },
        );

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

fn expectCompileError(allocator: std.mem.Allocator, source: []const u8, expected_substr: []const u8) !void {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected compile diagnostic containing '{s}', got success\n", .{expected_substr});

        return error.ExpectedCompileDiagnostic;
    }

    if (std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
        std.debug.print(
            "expected diagnostic containing '{s}', got: '{s}'\n",
            .{ expected_substr, result.value.diagnostic.message },
        );

        return error.UnexpectedDiagnosticMessage;
    }
}

test "generator Step 3a pilot 1: straight-line + reduce(init)" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return fixed(in).reduce((acc, v) => acc + v, 0)
        \\}
        \\
        \\function fixed(x: u64): Seq<u64> {
        \\    yield x
        \\    yield x + 10
        \\    yield x + 20
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "fixed reduce" {
        \\    const out = try gen.executeIn(std.testing.allocator, 5);
        \\    try std.testing.expectEqual(@as(u64, 45), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator Step 3a pilot 2: if + loop + collect()" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return evens(in).collect()
        \\}
        \\
        \\function evens(limit: u64): Seq<u64> {
        \\    loop(0, {
        \\        while: cur => cur < limit,
        \\        next: cur => {
        \\            if (cur % 2 == 0) {
        \\                yield cur
        \\            }
        \\
        \\            cur += 1
        \\        }
        \\    })
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "evens collect" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 7);
        \\    try std.testing.expectEqualSlices(u64, &.{ 0, 2, 4, 6 }, out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator Step 3a pilot 3: 2D nested loop + outer capture + loop return" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    grid_sum: u64,
        \\    with_ret: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const grid_sum = pairs(2, 3).reduce((acc, v) => acc + v + in, 0)
        \\    const with_ret = withReturn(3).reduce((acc, v) => acc + v, 0)
        \\
        \\    return {
        \\        grid_sum,
        \\        with_ret
        \\    }
        \\}
        \\
        \\function pairs(rows: u64, cols: u64): Seq<u64> {
        \\    loop(0, {
        \\        while: r => r < rows,
        \\        next: r => {
        \\            loop(0, {
        \\                while: c => c < cols,
        \\                next: c => {
        \\                    yield r * 10 + c
        \\                    c += 1
        \\                }
        \\            })
        \\
        \\            r += 1
        \\        }
        \\    })
        \\}
        \\
        \\function withReturn(n: u64): Seq<u64> {
        \\    const final_i = loop(0, {
        \\        while: i => i < n,
        \\        next: i => {
        \\            yield i
        \\            i += 1
        \\        },
        \\        return: i => i * 100
        \\    })
        \\
        \\    yield final_i
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "2D loop and return" {
        \\    const out = try gen.executeIn(std.testing.allocator, 5);
        \\    try std.testing.expectEqual(@as(u64, 66), out.grid_sum);
        \\    try std.testing.expectEqual(@as(u64, 303), out.with_ret);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator Step 3b: all combinators, stage order sensitivity, and map type projection" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = u64
        \\
        \\export type Pair = {
        \\    k: u64,
        \\    v: u64
        \\}
        \\
        \\export type Output = {
        \\    filter_take: u64[],
        \\    take_filter: u64[],
        \\    filter_enum: u64[],
        \\    enum_filter: u64[],
        \\    mapped_objs: Pair[],
        \\    while_take: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        filter_take: seq(in).filter(x => x % 2 == 0).take(3).collect(),
        \\        take_filter: seq(in).take(3).filter(x => x % 2 == 0).collect(),
        \\        filter_enum: seq(in).filter(x => x > 1).enumerate().map(p => p.first * 100 + p.second).collect(),
        \\        enum_filter: seq(in).enumerate().filter(p => p.second > 1).map(p => p.first * 100 + p.second).collect(),
        \\        mapped_objs: seq(in)
        \\            .map(x => {
        \\                return {
        \\                    k: x + 1,
        \\                    v: x * 10
        \\                }
        \\            })
        \\            .filter(o => o.v >= 20)
        \\            .take(2)
        \\            .enumerate()
        \\            .map(p => {
        \\                return {
        \\                    k: p.first,
        \\                    v: p.second.v + p.second.k
        \\                }
        \\            })
        \\            .collect(),
        \\        while_take: seq(in).takeWhile(x => x < 4).collect()
        \\    }
        \\}
        \\
        \\function seq(limit: u64): Seq<u64> {
        \\    loop(0, {
        \\        while: i => i < limit,
        \\        next: i => {
        \\            yield i
        \\            i += 1
        \\        }
        \\    })
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "combinators and order" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 7);
        \\    try std.testing.expectEqualSlices(u64, &.{ 0, 2, 4 }, out.filter_take);
        \\    try std.testing.expectEqualSlices(u64, &.{ 0, 2 }, out.take_filter);
        \\    try std.testing.expectEqualSlices(u64, &.{ 2, 103, 204, 305, 406 }, out.filter_enum);
        \\    try std.testing.expectEqualSlices(u64, &.{ 202, 303, 404, 505, 606 }, out.enum_filter);
        \\    try std.testing.expectEqual(@as(usize, 2), out.mapped_objs.len);
        \\    try std.testing.expectEqual(@as(u64, 0), out.mapped_objs[0].k);
        \\    try std.testing.expectEqual(@as(u64, 23), out.mapped_objs[0].v);
        \\    try std.testing.expectEqual(@as(u64, 1), out.mapped_objs[1].k);
        \\    try std.testing.expectEqual(@as(u64, 34), out.mapped_objs[1].v);
        \\    try std.testing.expectEqualSlices(u64, &.{ 0, 1, 2, 3 }, out.while_take);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator Step 3b: all terminals, early stop, zero-alloc scalar consumers" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    sum_unseeded: u64?,
        \\    empty_unseeded: u64?,
        \\    zero_take_sum: u64,
        \\    every_lt5: bool,
        \\    every_lt3: bool,
        \\    some_eq3: bool,
        \\    some_eq9: bool,
        \\    found_gt3: u64?,
        \\    found_none: u64?,
        \\    idx_gt3: u64?,
        \\    idx_none: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        sum_unseeded: range(in).reduce((a, b) => a + b),
        \\        empty_unseeded: range(0).reduce((a, b) => a + b),
        \\        zero_take_sum: range(in).take(0).reduce((a, b) => a + b, 42),
        \\        every_lt5: range(in).every(x => x < 10),
        \\        every_lt3: range(in).every(x => x < 3),
        \\        some_eq3: range(in).some(x => x == 3),
        \\        some_eq9: range(in).some(x => x == 99),
        \\        found_gt3: range(in).filter(x => x > 3).find(x => x % 2 == 0),
        \\        found_none: range(in).find(x => x > 99),
        \\        idx_gt3: range(in).map(x => x * 2).findIndex(x => x == 6),
        \\        idx_none: range(in).findIndex(x => x == 99)
        \\    }
        \\}
        \\
        \\function range(n: u64): Seq<u64> {
        \\    loop(0, {
        \\        while: i => i < n,
        \\        next: i => {
        \\            yield i
        \\            i += 1
        \\        }
        \\    })
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\const CountingAllocator = struct {
        \\    allocs: usize = 0,
        \\    inner: std.mem.Allocator,
        \\
        \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        \\        return .{
        \\            .ptr = self,
        \\            .vtable = &.{
        \\                .alloc = allocFn,
        \\                .resize = resizeFn,
        \\                .remap = remapFn,
        \\                .free = freeFn,
        \\            },
        \\        };
        \\    }
        \\
        \\    fn allocFn(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        self.allocs += 1;
        \\        return self.inner.rawAlloc(len, alignment, ret_addr);
        \\    }
        \\
        \\    fn resizeFn(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        return self.inner.rawResize(memory, alignment, new_len, ret_addr);
        \\    }
        \\
        \\    fn remapFn(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        return self.inner.rawRemap(memory, alignment, new_len, ret_addr);
        \\    }
        \\
        \\    fn freeFn(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        return self.inner.rawFree(memory, alignment, ret_addr);
        \\    }
        \\};
        \\
        \\test "terminals and zero allocations" {
        \\    var counting = CountingAllocator{ .inner = std.testing.allocator };
        \\    const out = try gen.executeIn(counting.allocator(), 6);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.allocs);
        \\    try std.testing.expectEqual(@as(?u64, 15), out.sum_unseeded);
        \\    try std.testing.expectEqual(@as(?u64, null), out.empty_unseeded);
        \\    try std.testing.expectEqual(@as(u64, 42), out.zero_take_sum);
        \\    try std.testing.expect(out.every_lt5);
        \\    try std.testing.expect(!out.every_lt3);
        \\    try std.testing.expect(out.some_eq3);
        \\    try std.testing.expect(!out.some_eq9);
        \\    try std.testing.expectEqual(@as(?u64, 4), out.found_gt3);
        \\    try std.testing.expectEqual(@as(?u64, null), out.found_none);
        \\    try std.testing.expectEqual(@as(?u64, 3), out.idx_gt3);
        \\    try std.testing.expectEqual(@as(?u64, null), out.idx_none);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator Step 3b: control flow, scoping, consumer in lambda, multi-level yield ..." {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    items: u64[],
        \\    mode: Mode
        \\}
        \\
        \\export enum Mode {
        \\    Alpha,
        \\    Beta
        \\}
        \\
        \\export type Output = {
        \\    nested_sum: u64,
        \\    shadow_sum: u64,
        \\    per_item: u64[],
        \\    switch_vals: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64 = 100
        \\    const nested_sum = outerGen(in.items.length, 3).map(v => v + x).reduce((a, b) => a + b, 0)
        \\    const shadow_sum = shadowed(4).reduce((a, b) => a + b, 0)
        \\    const per_item = in.items.map(n => subRange(n).filter(v => v % 2 == 1).reduce((a, b) => a + b, 0)).value
        \\    const switch_vals = byMode(in.mode).collect()
        \\
        \\    return {
        \\        nested_sum,
        \\        shadow_sum,
        \\        per_item,
        \\        switch_vals
        \\    }
        \\}
        \\
        \\function subRange(n: u64): Seq<u64> {
        \\    loop(0, {
        \\        while: i => i < n,
        \\        next: i => {
        \\            yield i
        \\            i += 1
        \\        }
        \\    })
        \\}
        \\
        \\function innerGen(base: u64): Seq<u64> {
        \\    yield base
        \\
        \\    yield ...subRange(2)
        \\}
        \\
        \\function outerGen(rows: u64, cols: u64): Seq<u64> {
        \\    loop(0, {
        \\        while: r => r < rows,
        \\        next: r => {
        \\            yield ...innerGen(r * cols)
        \\            r += 1
        \\        }
        \\    })
        \\}
        \\
        \\function shadowed(x: u64): Seq<u64> {
        \\    const inner = x + 1
        \\
        \\    yield inner
        \\    yield x
        \\}
        \\
        \\function byMode(m: Mode): Seq<u64> {
        \\    const v = match m {
        \\        Mode.Alpha => 10,
        \\        _ => 20
        \\    }
        \\
        \\    yield v
        \\
        \\    if (v > 15) {
        \\        yield v + 5
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "yield all and scoping" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{
        \\        .items = &.{ 2, 4, 5 },
        \\        .mode = .Beta,
        \\    });
        \\    // outerGen(3, 3): r=0 -> [0,0,1], r=1 -> [3,0,1], r=2 -> [6,0,1] = 9 items, sum=12 + 9*100 = 912
        \\    try std.testing.expectEqual(@as(u64, 912), out.nested_sum);
        \\    try std.testing.expectEqual(@as(u64, 9), out.shadow_sum);
        \\    try std.testing.expectEqualSlices(u64, &.{ 1, 4, 4 }, out.per_item);
        \\    try std.testing.expectEqualSlices(u64, &.{ 20, 25 }, out.switch_vals);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "generator Step 3b: negative diagnostics" {
    const allocator = std.testing.allocator;

    // 1. Seq<T> escapes without immediate terminal consumer
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s = nums(in)
        \\
        \\    return 0
        \\}
        \\
        \\function nums(n: u64): Seq<u64> {
        \\    yield n
        \\}
        ,
        "Seq<T>",
    );

    // 2. Direct recursion rejected
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return rec(in).reduce((a, b) => a + b, 0)
        \\}
        \\
        \\function rec(n: u64): Seq<u64> {
        \\    yield n
        \\
        \\    yield ...rec(n)
        \\}
        ,
        "generator functions cannot be recursive",
    );

    // 3. Mutual recursion rejected
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return ping(in).reduce((a, b) => a + b, 0)
        \\}
        \\
        \\function ping(n: u64): Seq<u64> {
        \\    yield n
        \\
        \\    yield ...pong(n)
        \\}
        \\
        \\function pong(n: u64): Seq<u64> {
        \\    yield ...ping(n)
        \\}
        ,
        "generator functions cannot be recursive",
    );

    // 4. yield ... element type mismatch
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return outer(in).reduce((a, b) => a + b, 0)
        \\}
        \\
        \\function outer(n: u64): Seq<u64> {
        \\    yield ...texts(n)
        \\}
        \\
        \\function texts(n: u64): Seq<string> {
        \\    yield "hi"
        \\}
        ,
        "element type does not match",
    );

    // 5. yield ... nesting depth > 16
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return g0(in).reduce((a, b) => a + b, 0)
        \\}
        \\
        \\function g0(x: u64): Seq<u64> {
        \\    yield ...g1(x)
        \\}
        \\
        \\function g1(x: u64): Seq<u64> {
        \\    yield ...g2(x)
        \\}
        \\
        \\function g2(x: u64): Seq<u64> {
        \\    yield ...g3(x)
        \\}
        \\
        \\function g3(x: u64): Seq<u64> {
        \\    yield ...g4(x)
        \\}
        \\
        \\function g4(x: u64): Seq<u64> {
        \\    yield ...g5(x)
        \\}
        \\
        \\function g5(x: u64): Seq<u64> {
        \\    yield ...g6(x)
        \\}
        \\
        \\function g6(x: u64): Seq<u64> {
        \\    yield ...g7(x)
        \\}
        \\
        \\function g7(x: u64): Seq<u64> {
        \\    yield ...g8(x)
        \\}
        \\
        \\function g8(x: u64): Seq<u64> {
        \\    yield ...g9(x)
        \\}
        \\
        \\function g9(x: u64): Seq<u64> {
        \\    yield ...g10(x)
        \\}
        \\
        \\function g10(x: u64): Seq<u64> {
        \\    yield ...g11(x)
        \\}
        \\
        \\function g11(x: u64): Seq<u64> {
        \\    yield ...g12(x)
        \\}
        \\
        \\function g12(x: u64): Seq<u64> {
        \\    yield ...g13(x)
        \\}
        \\
        \\function g13(x: u64): Seq<u64> {
        \\    yield ...g14(x)
        \\}
        \\
        \\function g14(x: u64): Seq<u64> {
        \\    yield ...g15(x)
        \\}
        \\
        \\function g15(x: u64): Seq<u64> {
        \\    yield ...g16(x)
        \\}
        \\
        \\function g16(x: u64): Seq<u64> {
        \\    yield ...g17(x)
        \\}
        \\
        \\function g17(x: u64): Seq<u64> {
        \\    yield x
        \\}
        ,
        "nesting depth exceeds limit (16)",
    );

    // 6. return expr rejected in generator
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in).reduce((a, b) => a + b, 0)
        \\}
        \\
        \\function bad(n: u64): Seq<u64> {
        \\    return n
        \\}
        ,
        "cannot return a value",
    );

    // 7. Unknown Seq<T> method & wrong arity
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return nums(in).unknown().reduce((a, b) => a + b, 0)
        \\}
        \\
        \\function nums(n: u64): Seq<u64> {
        \\    yield n
        \\}
        ,
        "unknown Seq<T> method",
    );

    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return nums(in).take().reduce((a, b) => a + b, 0)
        \\}
        \\
        \\function nums(n: u64): Seq<u64> {
        \\    yield n
        \\}
        ,
        "wrong number of arguments",
    );

    // 8. Fusion expansion > 4096
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return h0(in).reduce((a, b) => a + b, 0)
        \\}
        \\
        \\function h0(x: u64): Seq<u64> {
        \\    yield ...h1(x)
        \\    yield ...h1(x)
        \\}
        \\
        \\function h1(x: u64): Seq<u64> {
        \\    yield ...h2(x)
        \\    yield ...h2(x)
        \\}
        \\
        \\function h2(x: u64): Seq<u64> {
        \\    yield ...h3(x)
        \\    yield ...h3(x)
        \\}
        \\
        \\function h3(x: u64): Seq<u64> {
        \\    yield ...h4(x)
        \\    yield ...h4(x)
        \\}
        \\
        \\function h4(x: u64): Seq<u64> {
        \\    yield ...h5(x)
        \\    yield ...h5(x)
        \\}
        \\
        \\function h5(x: u64): Seq<u64> {
        \\    yield ...h6(x)
        \\    yield ...h6(x)
        \\}
        \\
        \\function h6(x: u64): Seq<u64> {
        \\    yield ...h7(x)
        \\    yield ...h7(x)
        \\}
        \\
        \\function h7(x: u64): Seq<u64> {
        \\    yield ...h8(x)
        \\    yield ...h8(x)
        \\}
        \\
        \\function h8(x: u64): Seq<u64> {
        \\    yield ...h9(x)
        \\    yield ...h9(x)
        \\}
        \\
        \\function h9(x: u64): Seq<u64> {
        \\    yield ...h10(x)
        \\    yield ...h10(x)
        \\}
        \\
        \\function h10(x: u64): Seq<u64> {
        \\    yield ...h11(x)
        \\    yield ...h11(x)
        \\}
        \\
        \\function h11(x: u64): Seq<u64> {
        \\    yield ...h12(x)
        \\    yield ...h12(x)
        \\}
        \\
        \\function h12(x: u64): Seq<u64> {
        \\    yield ...h13(x)
        \\    yield ...h13(x)
        \\}
        \\
        \\function h13(x: u64): Seq<u64> {
        \\    yield x
        \\}
        ,
        "exceeds limit (4096)",
    );
}

test "DX-129: 12-branch sequential yield generator with reduce push produces zero ownership conflicts" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = u64
        \\
        \\export type Output = string[]
        \\
        \\export default function (in: Input): Output {
        \\    const init: string[] = []
        \\
        \\    return iterBits(in).reduce((acc, name) => acc.push(name).value, init)
        \\}
        \\
        \\function iterBits(bits: u64): Seq<string> {
        \\    if ((bits & 1).is_not_zero) {
        \\        yield "e0"
        \\    }
        \\
        \\    if ((bits & 2).is_not_zero) {
        \\        yield "e1"
        \\    }
        \\
        \\    if ((bits & 4).is_not_zero) {
        \\        yield "e2"
        \\    }
        \\
        \\    if ((bits & 8).is_not_zero) {
        \\        yield "e3"
        \\    }
        \\
        \\    if ((bits & 16).is_not_zero) {
        \\        yield "e4"
        \\    }
        \\
        \\    if ((bits & 32).is_not_zero) {
        \\        yield "e5"
        \\    }
        \\
        \\    if ((bits & 64).is_not_zero) {
        \\        yield "e6"
        \\    }
        \\
        \\    if ((bits & 128).is_not_zero) {
        \\        yield "e7"
        \\    }
        \\
        \\    if ((bits & 256).is_not_zero) {
        \\        yield "e8"
        \\    }
        \\
        \\    if ((bits & 512).is_not_zero) {
        \\        yield "e9"
        \\    }
        \\
        \\    if ((bits & 1024).is_not_zero) {
        \\        yield "e10"
        \\    }
        \\
        \\    if ((bits & 2048).is_not_zero) {
        \\        yield "e11"
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "dx129 12-branch reduce" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 0b1010_0000_0101);
        \\    const expected = [_][]const u8{ "e0", "e2", "e9", "e11" };
        \\    try std.testing.expectEqual(expected.len, out.len);
        \\    for (expected, out) |exp, got| {
        \\        try std.testing.expectEqualStrings(exp, got);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}
