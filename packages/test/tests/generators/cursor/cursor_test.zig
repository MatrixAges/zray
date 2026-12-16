const std = @import("std");
const compiler = @import("compiler");
const allocator = std.testing.allocator;

fn compileSingle(source: []const u8) ![]const u8 {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    if (result.value == .diagnostic) {
        const d = result.value.diagnostic;

        std.debug.print("{s} at {d}: {s}\n", .{ @tagName(d.code), d.span.start, d.message });

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("invalid IR: {s}\n", .{issue.message});

        return error.TestInvalidIr;
    }

    return try compiler.zig.emit(allocator, result.value.ir);
}

fn runGeneratedRunner(source: []const u8, comptime checks: []const u8) !void {
    const generated_code = try compileSingle(source);

    defer allocator.free(generated_code);

    const runner_code = runner ++ "\n" ++ checks;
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

const runner =
    \\const std = @import("std");
    \\const gen = @import("gen.zig");
    \\const expect = std.testing.expect;
    \\
    \\fn check(input: u64, expected: anytype) !void {
    \\    var meter = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    \\    const out = try gen.executeIn(meter.allocator(), input);
    \\
    \\    try std.testing.expectEqual(@as(usize, 0), meter.allocations);
    \\    try expect(!meter.has_induced_failure);
    \\
    \\    if (comptime @TypeOf(out) == u64) {
    \\        try std.testing.expectEqual(@as(u64, expected), out);
    \\    } else {
    \\        try std.testing.expectEqualSlices(?u64, &expected, &.{ out.a, out.b, out.c, out.d, out.e });
    \\    }
    \\}
;

const five_pulls =
    \\export type Input = u64
    \\
    \\export type Output = { a: u64?, b: u64?, c: u64?, d: u64?, e: u64? }
    \\
    \\export default function (in: Input): Output {
    \\    const c0 = three(in)
    \\
    \\    const [c1, a] = c0.next()
    \\    const [c2, b] = c1.next()
    \\    const [c3, c] = c2.next()
    \\    const [c4, d] = c3.next()
    \\    const [c5, e] = c4.next()
    \\
    \\    return { a, b, c, d, e }
    \\}
    \\
    \\
;

test "cursor yields in order and remains exhausted" {
    try runGeneratedRunner(five_pulls ++
        \\function three(start: u64): Cursor<u64> {
        \\    yield start
        \\    yield start + 10
        \\    yield start + 20
        \\}
    ,
        \\test "five pulls" {
        \\    try check(1, [_]?u64{ 1, 11, 21, null, null });
        \\}
    );
}

test "cursor keeps live scalar, record and string across suspensions" {
    try runGeneratedRunner(five_pulls ++
        \\function three(start: u64): Cursor<u64> {
        \\    const dead = start + 99
        \\    const scalar = start + 2
        \\    const row = { left: scalar * 2, right: start + 7 }
        \\    const text = start == 0 ? "a" : "long"
        \\    const unused = { value: dead }
        \\
        \\    yield scalar
        \\    yield row.left + scalar + text.length
        \\    yield row.right + scalar * text.length
        \\}
    ,
        \\test "live locals" {
        \\    try check(0, [_]?u64{ 2, 7, 9, null, null });
        \\    try check(3, [_]?u64{ 5, 19, 30, null, null });
        \\}
    );
}

test "cursor resumes the selected branch and respects bare return" {
    try runGeneratedRunner(five_pulls ++
        \\function three(start: u64): Cursor<u64> {
        \\    if (start == 0) {
        \\        return
        \\    }
        \\
        \\    if (start > 1) {
        \\        yield start
        \\    }
        \\
        \\    if (start % 2 == 0) {
        \\        yield 20
        \\    } else {
        \\        yield 11
        \\    }
        \\
        \\    yield start + 30
        \\}
    ,
        \\test "branches" {
        \\    try check(0, [_]?u64{ null, null, null, null, null });
        \\    try check(1, [_]?u64{ 11, 31, null, null, null });
        \\    try check(2, [_]?u64{ 2, 20, 32, null, null });
        \\}
    );
}

test "cursor resumes filtered range and skips trailing non-yielding iterations" {
    try runGeneratedRunner(five_pulls ++
        \\function three(n: u64): Cursor<u64> {
        \\    loop({ i: 0 }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            if (s.i % 2 == 0) {
        \\                yield s.i
        \\            }
        \\            s.i += 1
        \\        }
        \\    })
        \\}
    ,
        \\test "range" {
        \\    try check(0, [_]?u64{ null, null, null, null, null });
        \\    try check(6, [_]?u64{ 0, 2, 4, null, null });
        \\}
    );
}

test "cursor resumes sequential and nested loops" {
    try runGeneratedRunner(five_pulls ++
        \\function three(n: u64): Cursor<u64> {
        \\    loop(0, {
        \\        while: i => i < n,
        \\        next: i => {
        \\            yield i
        \\            i += 1
        \\        }
        \\    })
        \\
        \\    loop(0, {
        \\        while: i => i < 2,
        \\        next: i => {
        \\            loop(0, {
        \\                while: j => j <= i,
        \\                next: j => {
        \\                    yield 10 + i * 10 + j
        \\                    j += 1
        \\                }
        \\            })
        \\            i += 1
        \\        }
        \\    })
        \\}
    ,
        \\test "loop transitions" {
        \\    try check(1, [_]?u64{ 0, 10, 20, 21, null });
        \\    try check(0, [_]?u64{ 10, 20, 21, null, null });
        \\}
    );
}

test "bounded consumer stops an infinite cursor" {
    try runGeneratedRunner(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const result = loop({ c: stream(1), i: 0, sum: 0 }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            const [next_cursor, value] = s.c.next()
        \\            s.c = next_cursor
        \\            s.sum += value ?? 0
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    return result.sum
        \\}
        \\
        \\function stream(start: u64): Cursor<u64> {
        \\    loop({ i: start }, {
        \\        while: s => true,
        \\        next: s => {
        \\            yield s.i
        \\            s.i += 1
        \\        }
        \\    })
        \\}
    ,
        \\test "finite prefix" {
        \\    try check(0, 0);
        \\    try check(1, 1);
        \\    try check(100, 5050);
        \\}
    );
}

// Each item is one nonzero digit, so the packed result preserves order and length.
const streams_head =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const a = odds(in)
    \\    const b = evens(6)
    \\
    \\    const [left, x] = a.next()
    \\    const [right, y] = b.next()
    \\
    \\    const result = loop({ left, right, x, y, digits: 0 }, {
    \\
;

const streams_tail = "\n\n" ++
    \\function odds(n: u64): Cursor<u64> {
    \\    loop(1, {
    \\        while: i => i <= n,
    \\        next: i => {
    \\            yield i
    \\            i += 2
    \\        }
    \\    })
    \\}
    \\
    \\function evens(n: u64): Cursor<u64> {
    \\    loop(2, {
    \\        while: i => i <= n,
    \\        next: i => {
    \\            yield i
    \\            i += 2
    \\        }
    \\    })
    \\}
;

test "ordered merge advances only the smaller head and drains either tail" {
    try runGeneratedRunner(streams_head ++
        \\        while: s => s.x != null || s.y != null,
        \\        next: s => {
        \\            const take_left = s.y == null || (s.x != null && (s.x ?? 0) <= (s.y ?? 0))
        \\            if (take_left) {
        \\                s.digits = s.digits * 10 + (s.x ?? 0)
        \\                const [cursor, head] = s.left.next()
        \\                s.left = cursor
        \\                s.x = head
        \\            } else {
        \\                s.digits = s.digits * 10 + (s.y ?? 0)
        \\                const [cursor, head] = s.right.next()
        \\                s.right = cursor
        \\                s.y = head
        \\            }
        \\        }
        \\    })
        \\
        \\    return result.digits
        \\}
    ++ streams_tail,
        \\test "merge baseline" {
        \\    for (0..10) |n| {
        \\        var digits: u64 = 0;
        \\        for (1..10) |i| {
        \\            if (i <= (if (i % 2 == 0) @as(usize, 6) else n)) {
        \\                digits = digits * 10 + i;
        \\            }
        \\        }
        \\        try check(n, digits);
        \\    }
        \\}
    );
}

test "zip advances both cursors until the shorter one ends" {
    try runGeneratedRunner(streams_head ++
        \\        while: s => s.x != null && s.y != null,
        \\        next: s => {
        \\            s.digits = s.digits * 100 + (s.x ?? 0) * 10 + (s.y ?? 0)
        \\            const [l, lx] = s.left.next()
        \\            const [r, ry] = s.right.next()
        \\            s.left = l
        \\            s.right = r
        \\            s.x = lx
        \\            s.y = ry
        \\        }
        \\    })
        \\
        \\    return result.digits
        \\}
    ++ streams_tail,
        \\test "zip baseline" {
        \\    for (0..10) |n| {
        \\        var digits: u64 = 0;
        \\        var i: u64 = 1;
        \\        while (i <= n and i + 1 <= 6) : (i += 2) {
        \\            digits = digits * 100 + i * 10 + i + 1;
        \\        }
        \\        try check(n, digits);
        \\    }
        \\}
    );
}

const Code = @FieldType(compiler.Diagnostic, "code");

fn reject(source: []const u8, expected: []const Code) !void {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();
    errdefer std.debug.print("expected {any} for:\n{s}\n", .{ expected, source });

    if (result.value != .diagnostic) return error.TestExpectedCompileError;

    const d = result.value.diagnostic;

    if (std.mem.indexOfScalar(Code, expected, d.code) == null) {
        std.debug.print("got {s}: {s}\n", .{ @tagName(d.code), d.message });

        return error.TestUnexpectedDiagnostic;
    }
}

const single = "\n\n" ++
    \\function one(x: u64): Cursor<u64> {
    \\    yield x
    \\}
;

const consumer =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const c = one(in)
    \\
;

test "cursor ownership forbids copying, double consumption and use after move" {
    try reject(consumer ++
        \\    const duplicate = copy(c)
        \\
        \\    return in
        \\}
    ++ single, &.{.ownership});

    try reject(consumer ++ "\n" ++
        \\    const [a, x] = c.next()
        \\    const [b, y] = c.next()
        \\
        \\    return (x ?? 0) + (y ?? 0)
        \\}
    ++ single, &.{.ownership});

    try reject(consumer ++
        \\    const c2 = c
        \\
        \\    const [a, x] = c.next()
        \\
        \\    return x ?? 0
        \\}
    ++ single, &.{.ownership});
}

test "cursor ownership forbids repeated callback and asynchronous capture" {
    try reject(
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const c = one(in.length)
        \\
        \\    return in.map(v => {
        \\        const [a, x] = c.next()
        \\
        \\        return x ?? v
        \\    }).value
        \\}
    ++ single, &.{.ownership});

    try reject(consumer ++
        \\    const work = async c.next()
        \\
        \\    return in
        \\}
    ++ single, &.{.ownership});
}

const pull = "\n" ++
    \\    const [a, x] = c.next()
    \\
    \\    return x ?? 0
    \\}
    \\
    \\
;

test "direct and mutual recursion are rejected without delegation" {
    try reject(consumer ++ pull ++
        \\function one(x: u64): Cursor<u64> {
        \\    const child = one(x)
        \\
        \\    yield x
        \\}
    , &.{.contract});

    try reject(consumer ++ pull ++
        \\function one(x: u64): Cursor<u64> {
        \\    const child = two(x)
        \\
        \\    yield x
        \\}
        \\
        \\function two(x: u64): Cursor<u64> {
        \\    const child = one(x)
        \\
        \\    yield x
        \\}
    , &.{.contract});
}

test "cursor yield syntax and unidirectional contracts" {
    try reject(consumer ++ pull ++
        \\function one(x: u64): Cursor<u64> {
        \\    yield* x
        \\}
    , &.{.syntax});

    try reject(consumer ++ pull ++
        \\function* one(x: u64): Cursor<u64> {
        \\    yield x
        \\}
    , &.{.contract});

    try reject(consumer ++ pull ++
        \\function one(n: u64): Cursor<u64> {
        \\    const x = yield 1
        \\
        \\    yield n
        \\}
    , &.{.contract});

    try reject(consumer ++ pull ++
        \\function sub(x: u64): Cursor<u64> {
        \\    yield x
        \\}
        \\
        \\function one(x: u64): Cursor<u64> {
        \\    yield ...sub(x)
        \\}
    , &.{ .unsupported, .contract });

    try reject(consumer ++ pull ++
        \\function one(x: u64): Cursor<u64> {
        \\    yield x
        \\
        \\    return 42
        \\}
    , &.{.return_path});
}

test "cursor cannot escape through direct or aliased public output" {
    try reject(
        \\export type Input = u64
        \\
        \\export default function (in: Input): Cursor<u64> {
        \\    yield in
        \\}
    , &.{.contract});

    try reject(
        \\export type Input = u64
        \\
        \\export type Output = Cursor<u64>
        \\
        \\export default function (in: Input): Output {
        \\    yield in
        \\}
    , &.{.contract});
}

test "cursor type arity and method diagnostics" {
    try reject(consumer ++ pull ++
        \\function one(x: u64): Cursor<u64, bool> {
        \\    yield x
        \\
        \\    return true
        \\}
    , &.{.unsupported});

    try reject(consumer ++ pull ++
        \\function one(x: u64): Cursor<u64, bool, u64, u8> {
        \\    yield x
        \\}
    , &.{.type_mismatch});

    try reject(consumer ++ "\n" ++
        \\    const [a, x] = c.unknown()
        \\
        \\    return x ?? 0
        \\}
    ++ single, &.{.type_mismatch});

    try reject(consumer ++ "\n" ++
        \\    const [a, x] = c.next(1)
        \\
        \\    return x ?? 0
        \\}
    ++ single, &.{.type_mismatch});
}
