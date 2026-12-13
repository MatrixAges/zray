const std = @import("std");
const compiler = @import("compiler");
const Code = @FieldType(compiler.Diagnostic, "code");

fn expectEffectSet(
    expected: []const []const u8,
    actual: []const []const u8,
) !void {
    if (expected.len != actual.len) {
        std.debug.print("effect count mismatch: expected {d}, got {d}\n", .{ expected.len, actual.len });
        std.debug.print("  expected:", .{});

        for (expected) |item| std.debug.print(" {s}", .{item});

        std.debug.print("\n  actual:", .{});

        for (actual) |item| std.debug.print(" {s}", .{item});

        std.debug.print("\n", .{});
    }

    try std.testing.expectEqual(expected.len, actual.len);

    for (actual, 0..) |item, i| {
        for (actual[i + 1 ..]) |other| {
            try std.testing.expect(!std.mem.eql(u8, item, other));
        }
    }

    for (expected) |want| {
        var found = false;

        for (actual) |got| {
            if (std.mem.eql(u8, want, got)) {
                found = true;

                break;
            }
        }

        if (!found) {
            std.debug.print("missing expected effect '{s}'\n", .{want});
        }

        try std.testing.expect(found);
    }
}

fn expectInferredEffects(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    native_interfaces: []const compiler.project.NativeInterface,
    expected_entry_effects: []const []const u8,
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

    var effects = try compiler.inferEffects(allocator, result.value.ir);

    defer effects.deinit();

    try expectEffectSet(expected_entry_effects, effects.entry);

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

test "S2c std capability hooks: Http, Process, Env, ChildProcess, Blake3, Random, Logger inferred effects" {
    const allocator = std.testing.allocator;

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { Method, useHttp } from "std:http"
        \\
        \\export type Input = string
        \\
        \\export type Output = u16
        \\
        \\export default function (in: Input): Output {
        \\    const http = useHttp()
        \\    const resp = http.request({
        \\        url: in,
        \\        method: Method.Get,
        \\        headers: [],
        \\        body: null,
        \\        max_body_bytes: 1024,
        \\        max_header_bytes: 1024,
        \\        timeout_ms: null,
        \\        max_redirects: null
        \\    })
        \\
        \\    return resp.status
        \\}
        ,
    }}, &.{}, &.{"http"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useProcess } from "std:process"
        \\
        \\export type Input = void
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    const proc = useProcess()
        \\    const dir = proc.cwd()
        \\
        \\    proc.writeStdoutText(dir)
        \\
        \\    return dir
        \\}
        ,
    }}, &.{}, &.{"process"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useEnv } from "std:process"
        \\
        \\export type Input = string
        \\
        \\export type Output = string?
        \\
        \\export default function (in: Input): Output {
        \\    const env = useEnv()
        \\
        \\    return env.getEnv(in)
        \\}
        ,
    }}, &.{}, &.{"env"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useChildProcess } from "std:child_process"
        \\
        \\export type Input = string
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const cp = useChildProcess()
        \\    const res = cp.spawnSync({
        \\        command: in,
        \\        args: [],
        \\        cwd: null,
        \\        env: null,
        \\        max_stdout_bytes: 1024,
        \\        max_stderr_bytes: 1024,
        \\        timeout_ms: null
        \\    })
        \\
        \\    return res.code
        \\}
        ,
    }}, &.{}, &.{"child_process"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { blake3FinalHex, blake3Init, useBlake3 } from "std:crypto/blake3"
        \\
        \\export type Input = string
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const blake = useBlake3()
        \\    const st = blake3Init("".bytes)
        \\    const next = blake.blake3UpdateFile({
        \\        state: st,
        \\        path: in,
        \\        size: 16,
        \\        prefix: null
        \\    })
        \\
        \\    return blake3FinalHex(next)
        \\}
        ,
    }}, &.{}, &.{"blake3"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useRandom } from "std:random"
        \\
        \\export type Input = void
        \\
        \\export type Output = { id: string, bytes: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\    const rng = useRandom()
        \\
        \\    return {
        \\        id: rng.randomUuidV4(),
        \\        bytes: rng.randomBytes(16)
        \\    }
        \\}
        ,
    }}, &.{}, &.{"random"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useLogger } from "std:log"
        \\
        \\export type Input = string
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    const log = useLogger()
        \\
        \\    log.debug(in)
        \\    log.info(in)
        \\    log.warn(in)
        \\    log.error(in)
        \\}
        ,
    }}, &.{}, &.{"log"});
}

test "S2c std hook aliasing: useFileSystem passes, badFs and userFs fail" {
    const allocator = std.testing.allocator;

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs as useFileSystem } from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return useFileSystem().readText({ path: in, max_bytes: 256 })
        \\}
        ,
    }}, &.{}, &.{"fs"});

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs as badFs } from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return badFs().readText({ path: in, max_bytes: 256 })
        \\}
        ,
    }}, &.{}, .module, "hook import alias");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs as userFs } from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return userFs().readText({ path: in, max_bytes: 256 })
        \\}
        ,
    }}, &.{}, .contract, "starting with 'use'");
}

test "S2c cross-module custom use* hooks: capability & record returns, effect rows, and Rules of Hooks" {
    const allocator = std.testing.allocator;

    const use_my_clock_zx =
        \\import { useClock } from "std:time"
        \\
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = Clock
        \\
        \\export default function (in: Input): Output {
        \\    return useClock()
        \\}
        \\
    ;

    const use_fs_clock_zx =
        \\import { useFs } from "std:fs"
        \\import { useClock } from "std:time"
        \\
        \\import type { Fs } from "std:fs"
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = { fs: Fs, clock: Clock }
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        fs: useFs(),
        \\        clock: useClock()
        \\    }
        \\}
        \\
    ;

    // 1. Custom use* module returning Clock consumed without std:time import
    try expectInferredEffects(allocator, &.{
        .{ .path = "use_my_clock.zx", .source = use_my_clock_zx },
        .{
            .path = "main.zx",
            .source =
            \\import useMyClock from "./use_my_clock"
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return useMyClock().monotonicNs()
            \\}
            ,
        },
    }, &.{}, &.{"clock"});

    // 2. Custom use* module returning { fs: Fs, clock: Clock } via destructuring and field access
    try expectInferredEffects(allocator, &.{
        .{ .path = "use_fs_clock.zx", .source = use_fs_clock_zx },
        .{
            .path = "main.zx",
            .source =
            \\import useFsClock from "./use_fs_clock"
            \\
            \\export type Input = string
            \\
            \\export type Output = { text: string, ts: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const { fs, clock } = useFsClock()
            \\
            \\    return {
            \\        text: fs.readText({ path: in, max_bytes: 256 }),
            \\        ts: clock.monotonicNs()
            \\    }
            \\}
            ,
        },
    }, &.{}, &.{ "fs", "clock" });

    try expectInferredEffects(allocator, &.{
        .{ .path = "use_fs_clock.zx", .source = use_fs_clock_zx },
        .{
            .path = "main.zx",
            .source =
            \\import useFsClock from "./use_fs_clock"
            \\
            \\export type Input = string
            \\
            \\export type Output = { text: string, ts: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const caps = useFsClock()
            \\
            \\    return {
            \\        text: caps.fs.readText({ path: in, max_bytes: 256 }),
            \\        ts: caps.clock.monotonicNs()
            \\    }
            \\}
            ,
        },
    }, &.{}, &.{ "fs", "clock" });

    // 3. Named default export custom hook in non-use* file succeeds
    try expectInferredEffects(allocator, &.{
        .{
            .path = "helper.zx",
            .source =
            \\import { useClock } from "std:time"
            \\
            \\import type { Clock } from "std:time"
            \\
            \\export type Input = void
            \\
            \\export type Output = Clock
            \\
            \\export default function useNamedClock(in: Input): Output {
            \\    return useClock()
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import useNamedClock from "./helper"
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return useNamedClock().monotonicNs()
            \\}
            ,
        },
    }, &.{}, &.{"clock"});

    // Non-use* module returning Clock fails
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = Clock
        \\
        \\export default function (in: Input): Output {
        \\    return useClock()
        \\}
        ,
    }}, &.{}, .capability, "Output");

    // Custom hook returning Clock? or Clock[] fails
    try expectZxErr(allocator, &.{.{
        .path = "use_opt_clock.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = Clock?
        \\
        \\export default function (in: Input): Output {
        \\    return useClock()
        \\}
        ,
    }, .{
        .path = "main.zx",
        .source =
        \\import useOptClock from "./use_opt_clock"
        \\
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return useOptClock().isNotNull
        \\}
        ,
    }}, &.{}, .capability, "collections");

    try expectZxErr(allocator, &.{.{
        .path = "use_list_clock.zx",
        .source =
        \\import { useClock } from "std:time"
        \\
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = Clock[]
        \\
        \\export default function (in: Input): Output {
        \\    return [useClock()]
        \\}
        ,
    }, .{
        .path = "main.zx",
        .source =
        \\import useListClock from "./use_list_clock"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return useListClock().length
        \\}
        ,
    }}, &.{}, .capability, "collections");

    // 4. Cross-module Rules of Hooks
    try expectZxErr(allocator, &.{
        .{ .path = "use_fs_clock.zx", .source = use_fs_clock_zx },
        .{
            .path = "main.zx",
            .source =
            \\import badHook from "./use_fs_clock"
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return badHook().clock.monotonicNs()
            \\}
            ,
        },
    }, &.{}, .contract, "starting with 'use'");

    try expectZxErr(allocator, &.{
        .{ .path = "use_fs_clock.zx", .source = use_fs_clock_zx },
        .{
            .path = "main.zx",
            .source =
            \\import useFsClock from "./use_fs_clock"
            \\
            \\export type Input = bool
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    if (in) {
            \\        return useFsClock().clock.monotonicNs()
            \\    }
            \\
            \\    return 0
            \\}
            ,
        },
    }, &.{}, .contract, "top level");

    try expectZxErr(allocator, &.{
        .{ .path = "use_fs_clock.zx", .source = use_fs_clock_zx },
        .{
            .path = "main.zx",
            .source =
            \\import useFsClock from "./use_fs_clock"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return loop({ i: 0, acc: in }, {
            \\        while: cur => cur.i < 1,
            \\        next: cur => {
            \\            cur.acc = useFsClock().clock.monotonicNs()
            \\            cur.i += 1
            \\        },
            \\        return: cur => cur.acc
            \\    })
            \\}
            ,
        },
    }, &.{}, .contract, "top level");

    try expectZxErr(allocator, &.{
        .{ .path = "use_fs_clock.zx", .source = use_fs_clock_zx },
        .{
            .path = "main.zx",
            .source =
            \\import useFsClock from "./use_fs_clock"
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return readHelper(0)
            \\}
            \\
            \\function readHelper(seed: u64): u64 {
            \\    return useFsClock().clock.monotonicNs()
            \\}
            ,
        },
    }, &.{}, .contract, "handlers or custom use* hooks");

    const use_timestamp_zx =
        \\import { useClock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return useClock().monotonicNs()
        \\}
        \\
    ;

    try expectZxErr(allocator, &.{
        .{ .path = "use_timestamp.zx", .source = use_timestamp_zx },
        .{
            .path = "main.zx",
            .source =
            \\import useTimestamp from "./use_timestamp"
            \\
            \\export type Input = bool
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    if (in) {
            \\        return useTimestamp()
            \\    }
            \\
            \\    return 0
            \\}
            ,
        },
    }, &.{}, .contract, "top level");

    // Non-use* pure-value helper module can still be called conditionally
    try expectInferredEffects(allocator, &.{
        .{ .path = "clock_lib.zx", .source = use_timestamp_zx },
        .{
            .path = "main.zx",
            .source =
            \\import readClock from "./clock_lib"
            \\
            \\export type Input = bool
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    if (in) {
            \\        return readClock()
            \\    }
            \\
            \\    return 0
            \\}
            ,
        },
    }, &.{}, &.{"clock"});
}
