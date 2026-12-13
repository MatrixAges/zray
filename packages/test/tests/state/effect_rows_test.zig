const std = @import("std");
const compiler = @import("compiler");
const Code = @FieldType(compiler.Diagnostic, "code");

fn expectZxOk(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    native_interfaces: []const compiler.project.NativeInterface,
) !void {
    var result = compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = native_interfaces,
    }) catch |err| {
        std.debug.print("analyze ok check error: {s}\n", .{@errorName(err)});

        return err;
    };

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .ir);

    if (try compiler.validateIr(allocator, result.value.ir)) |ir_err| {
        std.debug.print("unexpected IR error ({s}): {s}\n", .{ @tagName(ir_err.code), ir_err.message });

        return error.TestUnexpectedIrError;
    }

    const bundle = compiler.zig.emitBundle(allocator, result.value.ir) catch |err| {
        std.debug.print("emitBundle error: {s}\n", .{@errorName(err)});

        return err;
    };

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);
}

fn expectZxErr(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    native_interfaces: []const compiler.project.NativeInterface,
    expected_code: Code,
    expected_substr: ?[]const u8,
) !void {
    var result = compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = native_interfaces,
    }) catch |err| {
        std.debug.print("analyze err check error: {s}\n", .{@errorName(err)});

        return err;
    };

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic '{s}', but succeeded\n", .{@tagName(expected_code)});

        return error.TestExpectedDiagnostic;
    }

    if (result.value.diagnostic.code != expected_code) {
        std.debug.print(
            "expected code '{s}', got '{s}': {s}\n",
            .{ @tagName(expected_code), @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );
    }

    try std.testing.expectEqual(expected_code, result.value.diagnostic.code);

    if (expected_substr) |sub| {
        if (std.mem.indexOf(u8, result.value.diagnostic.message, sub) == null) {
            std.debug.print(
                "expected substr '{s}', got '{s}'\n",
                .{ sub, result.value.diagnostic.message },
            );

            return error.TestExpectedDiagnosticMessage;
        }
    }
}

fn expectCompiledOk(
    allocator: std.mem.Allocator,
    source: []const u8,
    packages: []const compiler.project.Package,
    libraries: []const compiler.project.compiled.Library,
) !void {
    var result = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = source }}, .{
        .entry = "main.zx",
        .root_dir = "/consumer",
        .packages = packages,
        .compiled_libraries = libraries,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected compiled diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .ir);

    if (try compiler.validateIr(allocator, result.value.ir)) |ir_err| {
        std.debug.print("unexpected IR error ({s}): {s}\n", .{ @tagName(ir_err.code), ir_err.message });

        return error.TestUnexpectedIrError;
    }
}

fn expectCompiledErr(
    allocator: std.mem.Allocator,
    source: []const u8,
    packages: []const compiler.project.Package,
    libraries: []const compiler.project.compiled.Library,
    expected_code: Code,
    expected_substr: []const u8,
) !void {
    var result = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = source }}, .{
        .entry = "main.zx",
        .root_dir = "/consumer",
        .packages = packages,
        .compiled_libraries = libraries,
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected compiled diagnostic '{s}', but succeeded\n", .{@tagName(expected_code)});

        return error.TestExpectedDiagnostic;
    }

    if (result.value.diagnostic.code != expected_code) {
        std.debug.print(
            "expected code '{s}', got '{s}': {s}\n",
            .{ @tagName(expected_code), @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );
    }

    try std.testing.expectEqual(expected_code, result.value.diagnostic.code);
    try std.testing.expect(std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) != null);
}

test "S2b .d.zx uses declarations: valid, duplicate, and io/process contradictions" {
    const allocator = std.testing.allocator;

    try expectZxOk(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { pureAdd, readLen, useDb } from "zig:ext"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { io, db } {
        \\    const db = useDb()
        \\    const a = pureAdd(1)
        \\    const b = readLen(in)
        \\
        \\    return a + b + db.ping()
        \\}
        ,
    }}, &.{.{
        .specifier = "zig:ext",
        .path = "ext.d.zx",
        .module = "ext",
        .source =
        \\export declare capability Db {
        \\    ping(io): u64 uses { io }
        \\}
        \\
        \\export declare hook useDb(): Db uses { clock }
        \\
        \\export declare function pureAdd(x: u64): u64 uses {}
        \\
        \\export declare function readLen(io, path: string): u64 uses { io }
        ,
    }});

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import native from "zig:ext"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return native.readLen(in)
        \\}
        ,
    }}, &.{.{
        .specifier = "zig:ext",
        .path = "ext.d.zx",
        .module = "ext",
        .source = "export declare function readLen(io, path: string): u64 uses { io, io }\n",
    }}, .name, "duplicate effect");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import native from "zig:ext"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return native.readLen(in)
        \\}
        ,
    }}, &.{.{
        .specifier = "zig:ext",
        .path = "ext.d.zx",
        .module = "ext",
        .source = "export declare function readLen(io, path: string): u64 uses {}\n",
    }}, .capability, "io");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import native from "zig:ext"
        \\
        \\export type Input = string
        \\
        \\export type Output = string?
        \\
        \\export default function (in: Input): Output {
        \\    return native.readEnv(in)
        \\}
        ,
    }}, &.{.{
        .specifier = "zig:ext",
        .path = "ext.d.zx",
        .module = "ext",
        .source = "export declare function readEnv(process, key: string): string? uses { io }\n",
    }}, .capability, "process");
}

test "S2b ZX uses clauses: pure, useClock, useFs, unused hook, multi-capability, contracts, and duplicates" {
    const allocator = std.testing.allocator;

    // Pure function with uses {}
    try expectZxOk(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses {} {
        \\    return in + 1
        \\}
        ,
    }}, &.{});

    // useClock() pass with uses { clock }, plus uses + requires/ensures check, fail with uses {} and uses { fs }
    try expectZxOk(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { clock } {
        \\    const clock = useClock()
        \\
        \\    return in + clock.monotonicNs()
        \\}
        ,
    }}, &.{});

    {
        var contracted = try compiler.project.analyze(allocator, &.{.{
            .path = "main.zx",
            .source =
            \\import { useClock } from "std:time"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output uses { clock } requires(in > 0) ensures(out >= in) {
            \\    const clock = useClock()
            \\
            \\    return in + clock.monotonicNs()
            \\}
            ,
        }}, .{
            .entry = "main.zx",
            .root_dir = "/project",
        });

        defer contracted.deinit();

        try std.testing.expect(contracted.value == .ir);
        try std.testing.expect(try compiler.validateIr(allocator, contracted.value.ir) == null);
    }

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses {} requires(in > 0) {
        \\    return in + useClock().monotonicNs()
        \\}
        ,
    }}, &.{}, .capability, "undeclared effect 'clock'");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses {} {
        \\    return useClock().monotonicNs()
        \\}
        ,
    }}, &.{}, .capability, "undeclared effect 'clock'");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { fs } {
        \\    return useClock().monotonicNs()
        \\}
        ,
    }}, &.{}, .capability, "undeclared effect 'clock'");

    // useFs() pass and fail, including unused binding under uses {}
    try expectZxOk(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs } from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses { fs } {
        \\    const fs = useFs()
        \\
        \\    return fs.readText({ path: in, max_bytes: 256 })
        \\}
        ,
    }}, &.{});

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs } from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses {} {
        \\    const fs = useFs()
        \\
        \\    return fs.readText({ path: in, max_bytes: 256 })
        \\}
        ,
    }}, &.{}, .capability, "undeclared effect 'fs'");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs } from "std:fs"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses {} {
        \\    const fs = useFs()
        \\
        \\    return in + 1
        \\}
        ,
    }}, &.{}, .capability, "undeclared effect 'fs'");

    // Multi-capability uses { fs, clock }
    try expectZxOk(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs } from "std:fs"
        \\import { useClock } from "std:time"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { fs, clock } {
        \\    const fs = useFs()
        \\    const clock = useClock()
        \\    const txt = fs.readText({ path: in, max_bytes: 64 })
        \\
        \\    return txt.length + clock.monotonicNs()
        \\}
        ,
    }}, &.{});

    // Duplicate effect in uses clause
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs } from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses { fs, fs } {
        \\    return useFs().readText({ path: in, max_bytes: 64 })
        \\}
        ,
    }}, &.{}, .name, "duplicate effect");
}

test "S2b ZX transitive { fs: Fs } helpers, private functions, and bare std:fs / std:process" {
    const allocator = std.testing.allocator;

    const helper_ok =
        \\import type { Fs } from "std:fs"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses { fs } {
        \\    return in.fs.readText({ path: in.path, max_bytes: 128 })
        \\}
        \\
    ;

    const helper_bad =
        \\import type { Fs } from "std:fs"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses {} {
        \\    return in.fs.readText({ path: in.path, max_bytes: 128 })
        \\}
        \\
    ;

    const caller_ok =
        \\import { useFs } from "std:fs"
        \\
        \\import readHelper from "./helper"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses { fs } {
        \\    const fs = useFs()
        \\
        \\    return readHelper({ fs, path: in })
        \\}
        \\
    ;

    const caller_bad =
        \\import type { Fs } from "std:fs"
        \\
        \\import readHelper from "./helper"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses {} {
        \\    return readHelper(in)
        \\}
        \\
    ;

    try expectZxOk(allocator, &.{
        .{ .path = "helper.zx", .source = helper_ok },
        .{ .path = "main.zx", .source = caller_ok },
    }, &.{});

    try expectZxErr(allocator, &.{
        .{ .path = "helper.zx", .source = helper_bad },
        .{ .path = "main.zx", .source = caller_ok },
    }, &.{}, .capability, "undeclared effect 'fs'");

    try expectZxErr(allocator, &.{
        .{ .path = "helper.zx", .source = helper_ok },
        .{ .path = "main.zx", .source = caller_bad },
    }, &.{}, .capability, "undeclared effect 'fs'");

    // Private function uses { clock } pass and uses {} fail
    try expectZxOk(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { clock } {
        \\    return useLocalClock(1).monotonicNs()
        \\}
        \\
        \\function useLocalClock(seed: u64): Clock uses { clock } {
        \\    return useClock()
        \\}
        ,
    }}, &.{});

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { clock } {
        \\    return useLocalClock(1).monotonicNs()
        \\}
        \\
        \\function useLocalClock(seed: u64): Clock uses {} {
        \\    return useClock()
        \\}
        ,
    }}, &.{}, .capability, "undeclared effect 'clock'");

    // Bare std:fs -> io, std:process -> process
    try expectZxOk(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import fs from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses { io } {
        \\    return fs.readText({ path: in, max_bytes: 64 })
        \\}
        ,
    }}, &.{});

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import fs from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses {} {
        \\    return fs.readText({ path: in, max_bytes: 64 })
        \\}
        ,
    }}, &.{}, .capability, "undeclared effect 'io'");

    try expectZxOk(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import process from "std:process"
        \\
        \\export type Input = string
        \\
        \\export type Output = string?
        \\
        \\export default function (in: Input): Output uses { process } {
        \\    return process.getEnv(in)
        \\}
        ,
    }}, &.{});

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import process from "std:process"
        \\
        \\export type Input = string
        \\
        \\export type Output = string?
        \\
        \\export default function (in: Input): Output uses {} {
        \\    return process.getEnv(in)
        \\}
        ,
    }}, &.{}, .capability, "undeclared effect 'process'");
}

test "S2b compiled library (.zxcir) propagates useClock and { fs: Fs } effect rows" {
    const allocator = std.testing.allocator;

    const clock_lib_zx =
        \\import { useClock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { clock } {
        \\    return useClock().monotonicNs()
        \\}
        \\
    ;

    const fs_reader_zx =
        \\import type { Fs } from "std:fs"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses { fs } {
        \\    return in.fs.readText({ path: in.path, max_bytes: 256 })
        \\}
        \\
    ;

    var clock_res = try compiler.project.analyze(allocator, &.{.{ .path = "clock_lib.zx", .source = clock_lib_zx }}, .{
        .entry = "clock_lib.zx",
        .root_dir = "/lib",
    });

    defer clock_res.deinit();

    try std.testing.expect(clock_res.value == .ir);

    var fs_res = try compiler.project.analyze(allocator, &.{.{ .path = "fs_reader.zx", .source = fs_reader_zx }}, .{
        .entry = "fs_reader.zx",
        .root_dir = "/lib",
    });

    defer fs_res.deinit();

    try std.testing.expect(fs_res.value == .ir);

    var linked = try compiler.library.link(allocator, &.{
        .{ .name = "clock_lib", .analysis = &clock_res },
        .{ .name = "fs_reader", .analysis = &fs_res },
    });

    defer linked.deinit();

    const dep = compiler.project.compiled.Library{
        .instance = "caplib@1",
        .artifact = "caplib.zxcir",
        .program = linked.program,
        .exports = linked.exports,
        .nominal_types = linked.nominal_types,
    };

    const packages = [_]compiler.project.Package{
        .{ .specifier = "caplib/clock", .compiled = .{ .instance = "caplib@1", .artifact = "caplib.zxcir", .name = "clock_lib" } },
        .{ .specifier = "caplib/fs", .compiled = .{ .instance = "caplib@1", .artifact = "caplib.zxcir", .name = "fs_reader" } },
    };

    const clock_ok_src =
        \\import readClock from "caplib/clock"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { clock } {
        \\    return readClock()
        \\}
        \\
    ;

    const clock_bad_src =
        \\import readClock from "caplib/clock"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses {} {
        \\    return readClock()
        \\}
        \\
    ;

    const fs_ok_src =
        \\import { useFs } from "std:fs"
        \\
        \\import readFile from "caplib/fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses { fs } {
        \\    const fs = useFs()
        \\
        \\    return readFile({ fs, path: in })
        \\}
        \\
    ;

    const fs_pass_bad_src =
        \\import type { Fs } from "std:fs"
        \\
        \\import readFile from "caplib/fs"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output uses {} {
        \\    return readFile(in)
        \\}
        \\
    ;

    try expectCompiledOk(allocator, clock_ok_src, &packages, &.{dep});
    try expectCompiledErr(allocator, clock_bad_src, &packages, &.{dep}, .capability, "undeclared effect 'clock'");
    try expectCompiledOk(allocator, fs_ok_src, &packages, &.{dep});
    try expectCompiledErr(allocator, fs_pass_bad_src, &packages, &.{dep}, .capability, "undeclared effect 'fs'");
}
