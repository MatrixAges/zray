const std = @import("std");
const compiler = @import("compiler");

fn compileResultToZig(allocator: std.mem.Allocator, result: compiler.Result) ![:0]u8 {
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

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "fs2c_test.zx");

    return compileResultToZig(allocator, result);
}

fn compileProjectWithHost(
    allocator: std.mem.Allocator,
    source: []const u8,
    declaration: []const u8,
) ![:0]u8 {
    var result = try compiler.analyzeProject(allocator, &.{.{ .path = "main.zx", .source = source }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{
            .specifier = "zig:host",
            .path = "host.d.zx",
            .source = declaration,
            .module = "host",
        }},
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("unexpected compile diagnostic ({s}): {s}\n", .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    const bundle = try compiler.zig.emitBundle(allocator, result.value.ir);

    defer bundle.deinit(allocator);

    const zcode = try allocator.allocSentinel(u8, bundle.source.len, 0);

    @memcpy(zcode, bundle.source);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    return zcode;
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
    const result = try compiler.compile(allocator, source, "fs2c_neg_test.zx");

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

fn expectProjectCompileError(
    allocator: std.mem.Allocator,
    source: []const u8,
    declaration: []const u8,
    expected_substrs: []const []const u8,
) !void {
    const result = try compiler.compileProject(allocator, &.{.{ .path = "main.zx", .source = source }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{
            .specifier = "zig:host",
            .path = "host.d.zx",
            .source = declaration,
            .module = "host",
        }},
    });

    defer result.deinit(allocator);

    switch (result) {
        .source => {
            std.debug.print("expected project compile error matching {any}, but compiled cleanly\n", .{expected_substrs});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (!matchesAnyIgnoreCase(issue.message, expected_substrs)) {
                std.debug.print("project diagnostic mismatch: expected one of {any}, got '{s}' ({s})\n", .{ expected_substrs, issue.message, @tagName(issue.code) });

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

test "FS-2c runtime: scalar 0-param, 1-param, multi-param export extern c fn and function with linker symbols" {
    const allocator = std.testing.allocator;

    const src =
        \\export extern "c" fn constant_answer(): i32 {
        \\    return 42
        \\}
        \\
        \\export extern "c" fn mix_one(x: u32): u32 {
        \\    return (x +% 7) ^ (x << 1)
        \\}
        \\
        \\export extern "c" fn add_wrap(a: i64, b: i64): i64 {
        \\    return a +% b
        \\}
        \\
        \\export extern "c" function sum_range(n: i32): i32 {
        \\    const zero: i32 = 0
        \\
        \\    return loop({ i: zero, acc: zero }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.acc = s.acc +% s.i
        \\            s.i = s.i +% 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\export extern "c" fn noop_void(x: i32): void {
        \\    const ignored = x +% 1
        \\
        \\    return
        \\}
        \\
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\comptime {
        \\    _ = gen;
        \\}
        \\
        \\extern "c" fn constant_answer() callconv(.c) i32;
        \\extern "c" fn mix_one(x: u32) callconv(.c) u32;
        \\extern "c" fn add_wrap(a: i64, b: i64) callconv(.c) i64;
        \\extern "c" fn sum_range(n: i32) callconv(.c) i32;
        \\extern "c" fn noop_void(x: i32) callconv(.c) void;
        \\
        \\test "FS-2c scalar ABI and linker symbols" {
        \\    try std.testing.expectEqual(std.builtin.CallingConvention.c, @typeInfo(@TypeOf(gen.constant_answer)).@"fn".attrs.@"callconv");
        \\    try std.testing.expectEqual(std.builtin.CallingConvention.c, @typeInfo(@TypeOf(gen.mix_one)).@"fn".attrs.@"callconv");
        \\    try std.testing.expectEqual(std.builtin.CallingConvention.c, @typeInfo(@TypeOf(gen.add_wrap)).@"fn".attrs.@"callconv");
        \\    try std.testing.expectEqual(std.builtin.CallingConvention.c, @typeInfo(@TypeOf(gen.sum_range)).@"fn".attrs.@"callconv");
        \\    try std.testing.expectEqual(std.builtin.CallingConvention.c, @typeInfo(@TypeOf(gen.noop_void)).@"fn".attrs.@"callconv");
        \\
        \\    try std.testing.expectEqual(@as(i32, 42), gen.constant_answer());
        \\    try std.testing.expectEqual(@as(i32, 42), constant_answer());
        \\
        \\    try std.testing.expectEqual(@as(u32, (10 +% 7) ^ (10 << 1)), gen.mix_one(10));
        \\    try std.testing.expectEqual(@as(u32, (10 +% 7) ^ (10 << 1)), mix_one(10));
        \\
        \\    try std.testing.expectEqual(@as(i64, 30), gen.add_wrap(12, 18));
        \\    try std.testing.expectEqual(@as(i64, 30), add_wrap(12, 18));
        \\
        \\    try std.testing.expectEqual(@as(i32, 45), gen.sum_range(10));
        \\    try std.testing.expectEqual(@as(i32, 45), sum_range(10));
        \\
        \\    gen.noop_void(5);
        \\    noop_void(9);
        \\}
        \\
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "FS-2c runtime: extern c struct preserves declaration order and extern c enum uses c_int" {
    const allocator = std.testing.allocator;

    const src =
        \\export extern "c" type Pair = {
        \\    second: i64,
        \\    first: u8,
        \\    third: i32
        \\}
        \\
        \\export extern "c" enum Status {
        \\    Ok,
        \\    Invalid,
        \\    Overflow
        \\}
        \\
        \\export extern "c" fn make_pair(first: u8, second: i64, third: i32): Pair {
        \\    return { first: first, third: third, second: second }
        \\}
        \\
        \\export extern "c" fn transform_pair(p: Pair): Pair {
        \\    return {
        \\        first: p.first +% 1,
        \\        third: p.third +% 2,
        \\        second: p.second +% 3
        \\    }
        \\}
        \\
        \\export extern "c" fn classify_pair(p: Pair): Status {
        \\    if (p.third < 0) {
        \\        return Status.Invalid
        \\    }
        \\
        \\    if (p.second > 100) {
        \\        return Status.Overflow
        \\    }
        \\
        \\    return Status.Ok
        \\}
        \\
        \\export extern "c" fn status_to_code(s: Status): i32 {
        \\    return match s {
        \\        Status.Ok => 0,
        \\        Status.Invalid => 1,
        \\        Status.Overflow => 2,
        \\        _ => -1
        \\    }
        \\}
        \\
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2c extern struct layout and c_int enum ABI" {
        \\    try std.testing.expectEqual(std.builtin.Type.ContainerLayout.@"extern", @typeInfo(gen.Pair).@"struct".layout);
        \\    try std.testing.expectEqual(@as(usize, 0), @offsetOf(gen.Pair, "second"));
        \\    try std.testing.expectEqual(@as(usize, 8), @offsetOf(gen.Pair, "first"));
        \\    try std.testing.expectEqual(@as(usize, 12), @offsetOf(gen.Pair, "third"));
        \\
        \\    try std.testing.expectEqual(c_int, @typeInfo(gen.Status).@"enum".tag_type);
        \\
        \\    const p = gen.make_pair(7, 99, 3);
        \\    try std.testing.expectEqual(@as(u8, 7), p.first);
        \\    try std.testing.expectEqual(@as(i64, 99), p.second);
        \\    try std.testing.expectEqual(@as(i32, 3), p.third);
        \\
        \\    const p2 = gen.transform_pair(p);
        \\    try std.testing.expectEqual(@as(u8, 8), p2.first);
        \\    try std.testing.expectEqual(@as(i64, 102), p2.second);
        \\    try std.testing.expectEqual(@as(i32, 5), p2.third);
        \\
        \\    try std.testing.expectEqual(gen.Status.Ok, gen.classify_pair(p));
        \\    try std.testing.expectEqual(gen.Status.Overflow, gen.classify_pair(p2));
        \\    try std.testing.expectEqual(gen.Status.Invalid, gen.classify_pair(.{ .second = 0, .first = 1, .third = -1 }));
        \\
        \\    try std.testing.expectEqual(@as(i32, 0), gen.status_to_code(gen.Status.Ok));
        \\    try std.testing.expectEqual(@as(i32, 1), gen.status_to_code(gen.Status.Invalid));
        \\    try std.testing.expectEqual(@as(i32, 2), gen.status_to_code(gen.Status.Overflow));
        \\}
        \\
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "FS-2c runtime: try error-to-status mapping and coexisting default export module" {
    const allocator = std.testing.allocator;

    const src =
        \\export extern "c" enum Status {
        \\    Ok,
        \\    Invalid,
        \\    Overflow
        \\}
        \\
        \\export type Input = i64
        \\
        \\export type Output = i64
        \\
        \\export extern "c" fn safe_add(a: i64, b: i64): Status {
        \\    const [err, val] = try checkedAdd(a, b)
        \\
        \\    if (err.is_not_null) {
        \\        return Status.Invalid
        \\    }
        \\
        \\    if (val > 1000) {
        \\        return Status.Overflow
        \\    }
        \\
        \\    return Status.Ok
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return helperDouble(in)
        \\}
        \\
        \\function checkedAdd(a: i64, b: i64): i64 {
        \\    if (a < 0) {
        \\        throw error.Bad
        \\    }
        \\
        \\    return a + b
        \\}
        \\
        \\function helperDouble(x: i64): i64 {
        \\    return x +% x
        \\}
        \\
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2c try error mapping and coexisting default export" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    try std.testing.expectEqual(@as(i64, 42), try gen.execute(&arena, 21));
        \\    try std.testing.expectEqual(gen.Status.Ok, gen.safe_add(10, 20));
        \\    try std.testing.expectEqual(gen.Status.Invalid, gen.safe_add(-1, 20));
        \\    try std.testing.expectEqual(gen.Status.Overflow, gen.safe_add(900, 200));
        \\}
        \\
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "FS-2c runtime: C-ABI-only module calling private helpers" {
    const allocator = std.testing.allocator;

    const src =
        \\export extern "c" fn compute(x: i32): i32 {
        \\    return shiftMix(x)
        \\}
        \\
        \\function triple(x: i32): i32 {
        \\    return x +% x +% x
        \\}
        \\
        \\function shiftMix(x: i32): i32 {
        \\    return triple(x) +% 1
        \\}
        \\
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "FS-2c C-ABI-only module with private helpers" {
        \\    try std.testing.expectEqual(@as(i32, 31), gen.compute(10));
        \\}
        \\
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "FS-2c positive: S3 ref handles passed and owned ref returned across C-ABI boundary" {
    const allocator = std.testing.allocator;

    const decl =
        \\export declare ref OwnedHandle {
        \\    ownership: owned,
        \\    sync: false,
        \\    dispose: closeHandle
        \\}
        \\
        \\export declare ref BorrowedHandle {
        \\    ownership: borrowed,
        \\    sync: false
        \\}
        \\
        \\export declare function closeHandle(h: OwnedHandle): void
        \\
    ;

    const src =
        \\import type { OwnedHandle, BorrowedHandle } from "zig:host"
        \\
        \\export extern "c" fn take_borrowed(h: BorrowedHandle): i32 {
        \\    return 1
        \\}
        \\
        \\export extern "c" fn roundtrip_owned(h: OwnedHandle): OwnedHandle {
        \\    return h
        \\}
        \\
    ;

    const code = try compileProjectWithHost(allocator, src, decl);

    defer allocator.free(code);
}

test "FS-2c negative: managed string, list, optional, non-extern types, and void param rejected" {
    const allocator = std.testing.allocator;

    try expectCompileError(allocator,
        \\export extern "c" fn bad(s: string): i32 {
        \\    return 0
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "string" });

    try expectCompileError(allocator,
        \\export extern "c" fn bad(): string {
        \\    return "nope"
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "string" });

    try expectCompileError(allocator,
        \\export extern "c" fn bad(xs: u8[]): i32 {
        \\    return 0
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "list", "slice" });

    try expectCompileError(allocator,
        \\export extern "c" fn bad(): i32[] {
        \\    return []
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "list", "slice" });

    try expectCompileError(allocator,
        \\export extern "c" fn bad(x: i32?): i32 {
        \\    return 0
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "optional" });

    try expectCompileError(allocator,
        \\export extern "c" fn bad(): i32? {
        \\    return null
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "optional" });

    try expectCompileError(allocator,
        \\export type Plain = { a: i32, b: i64 }
        \\
        \\export extern "c" fn bad(p: Plain): i32 {
        \\    return p.a
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern" });

    try expectCompileError(allocator,
        \\export enum PlainEnum { A, B }
        \\
        \\export extern "c" fn bad(e: PlainEnum): i32 {
        \\    return 0
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern" });

    try expectCompileError(allocator,
        \\export extern "c" fn bad(x: void): i32 {
        \\    return 0
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "void" });
}

test "FS-2c negative: throws, throw, unhandled checked overflow, and duplicate symbol rejected" {
    const allocator = std.testing.allocator;

    try expectCompileError(allocator,
        \\export extern "c" fn bad(a: i32): i32 throws { Invalid } {
        \\    return a
        \\}
        \\
    , &.{ "throws", "infallible", "c-abi", "c abi", "extern" });

    try expectCompileError(allocator,
        \\export extern "c" fn bad(a: i32): i32 {
        \\    throw error.Boom
        \\}
        \\
    , &.{ "throw", "infallible", "c-abi", "c abi", "extern" });

    try expectCompileError(allocator,
        \\export extern "c" fn bad(a: i32): i32 {
        \\    return fallible(a)
        \\}
        \\
        \\function fallible(a: i32): i32 {
        \\    if (a < 0) {
        \\        throw error.Boom
        \\    }
        \\
        \\    return a +% 1
        \\}
        \\
    , &.{ "unhandled", "infallible", "error", "c-abi", "c abi", "extern" });

    try expectCompileError(allocator,
        \\export extern "c" fn dup(a: i32): i32 {
        \\    return a
        \\}
        \\
        \\export extern "c" fn dup(b: i32): i32 {
        \\    return b
        \\}
        \\
    , &.{ "duplicate", "dup" });
}

test "FS-2c negative: returning borrowed ref rejected" {
    const allocator = std.testing.allocator;

    const decl =
        \\export declare ref BorrowedHandle {
        \\    ownership: borrowed,
        \\    sync: false
        \\}
        \\
    ;

    try expectProjectCompileError(allocator,
        \\import type { BorrowedHandle } from "zig:host"
        \\
        \\export extern "c" fn bad(h: BorrowedHandle): BorrowedHandle {
        \\    return h
        \\}
        \\
    , decl, &.{"borrowed ref"});
}

test "FS-2c negative: invalid calling convention, non-struct extern type, tagged enum, and non-C-ABI field" {
    const allocator = std.testing.allocator;

    try expectCompileError(allocator,
        \\export extern "rust" fn bad(a: i32): i32 {
        \\    return a
        \\}
        \\
    , &.{ "rust", "calling convention", "extern" });

    try expectCompileError(allocator,
        \\export extern "c" type X = i32
        \\
    , &.{ "struct", "object", "extern", "c-abi", "c abi" });

    try expectCompileError(allocator,
        \\export extern "c" enum E {
        \\    A: i32
        \\}
        \\
    , &.{ "payload", "tagged", "enum", "extern", "c-abi", "c abi" });

    try expectCompileError(allocator,
        \\export extern "c" type BadStruct = {
        \\    label: string,
        \\    count: i32
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "string", "field" });

    try expectCompileError(allocator,
        \\export extern "c" type BadListStruct = {
        \\    bytes: u8[]
        \\}
        \\
    , &.{ "c-abi", "c abi", "extern", "list", "field", "slice" });
}
