const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const Code = @FieldType(compiler.Diagnostic, "code");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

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

fn expectInferredEffectsProgram(
    allocator: std.mem.Allocator,
    program: compiler.ir.Program,
    expected_entry_effects: []const []const u8,
) !void {
    var effects = try compiler.inferEffects(allocator, program);

    defer effects.deinit();

    try expectEffectSet(expected_entry_effects, effects.entry);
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

    try expectInferredEffectsProgram(allocator, result.value.ir, expected_entry_effects);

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

fn expectCompiledEffects(
    allocator: std.mem.Allocator,
    source: []const u8,
    packages: []const compiler.project.Package,
    libraries: []const compiler.project.compiled.Library,
    expected_entry_effects: []const []const u8,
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

    try expectInferredEffectsProgram(allocator, result.value.ir, expected_entry_effects);
}

fn expectRxInferredEffects(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
    expected_entry_effects: []const []const u8,
) !void {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = sources,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected rx diagnostic ({s}): {s}\n",
            .{ result.value.diagnostic.code, result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .contract);
    try std.testing.expect(try compiler.validateIr(allocator, result.value.contract.program) == null);
    try expectInferredEffectsProgram(allocator, result.value.contract.program, expected_entry_effects);

    const bundle = try compiler.zig.emitBundle(allocator, result.value.contract.program);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);
}

const mock_cap_ifaces = &[_]compiler.project.NativeInterface{
    .{
        .specifier = "zig:mock_fs",
        .path = "mock_fs.d.zx",
        .module = "mock_fs",
        .source =
        \\export declare capability Fs {
        \\    readText(allocator, io, args: { path: string, max_bytes: u64 }): string
        \\}
        \\
        \\export declare hook useFs(): Fs
        \\
        ,
    },
    .{
        .specifier = "zig:mock_time",
        .path = "mock_time.d.zx",
        .module = "mock_time",
        .source =
        \\export declare capability Clock {
        \\    monotonicNs(io): u64
        \\}
        \\
        \\export declare hook useClock(): Clock
        \\
        ,
    },
};

test "S2b automatic effect inference: pure, EnumValue, direct std:time, std:fs, unused binding, multi-capability, and contracts" {
    const allocator = std.testing.allocator;

    // Pure function -> []
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1
        \\}
        ,
    }}, &.{}, &.{});

    // Regular non-capability EnumValue -> []
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export enum Color {
        \\    Red,
        \\    Blue
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const color = Color.Red
        \\
        \\    if (color == Color.Red) {
        \\        return in + 1
        \\    }
        \\
        \\    return in
        \\}
        ,
    }}, &.{}, &.{});

    // std:time monotonicNs() -> ["clock"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import clock from "std:time"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + clock.monotonicNs()
        \\}
        ,
    }}, &.{}, &.{"clock"});

    // std:time monotonicNs() with requires/ensures contracts -> ["clock"]
    {
        var contracted = try compiler.project.analyze(allocator, &.{.{
            .path = "main.zx",
            .source =
            \\import clock from "std:time"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output requires(in > 0) ensures(out >= in) {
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
        try expectInferredEffectsProgram(allocator, contracted.value.ir, &.{"clock"});
    }

    // std:fs -> ["fs"], and unused custom capability hook binding -> ["fs"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import fs from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return fs.readText({ path: in, max_bytes: 256 })
        \\}
        ,
    }}, &.{}, &.{"fs"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFs } from "zig:mock_fs"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const fs = useFs()
        \\
        \\    return in + 1
        \\}
        ,
    }}, mock_cap_ifaces, &.{"fs"});

    // Multi-capability -> ["fs", "clock"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import fs from "std:fs"
        \\import clock from "std:time"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const txt = fs.readText({ path: in, max_bytes: 64 })
        \\
        \\    return txt.length + clock.monotonicNs()
        \\}
        ,
    }}, &.{}, &.{ "fs", "clock" });
}

test "S2b automatic effect inference: capability Input records, transitive privates, cross-module, bare std, and .d.zx" {
    const allocator = std.testing.allocator;

    const helper_zx =
        \\import type { Fs } from "zig:mock_fs"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return in.fs.readText({ path: in.path, max_bytes: 128 })
        \\}
        \\
    ;

    const caller_zx =
        \\import { useFs } from "zig:mock_fs"
        \\
        \\import readHelper from "./helper"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    const fs = useFs()
        \\
        \\    return readHelper({ fs, path: in })
        \\}
        \\
    ;

    // Cross-module { fs: Fs } helper -> ["fs"]
    try expectInferredEffects(allocator, &.{
        .{ .path = "helper.zx", .source = helper_zx },
        .{ .path = "main.zx", .source = caller_zx },
    }, mock_cap_ifaces, &.{"fs"});

    // Unused capability Input record -> ["fs"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import type { Fs } from "std:fs"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.path.length
        \\}
        ,
    }}, &.{}, &.{"fs"});

    // Transitive private function -> ["clock"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\import type { Clock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return useLocalClock(1).monotonicNs()
        \\}
        \\
        \\function useLocalClock(seed: u64): Clock {
        \\    return useClock()
        \\}
        ,
    }}, mock_cap_ifaces, &.{"clock"});

    // std:process Process -> ["process"], Env -> ["env"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import process from "std:process"
        \\
        \\export type Input = void
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return process.cwd()
        \\}
        ,
    }}, &.{}, &.{"process"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import env from "std:process"
        \\
        \\export type Input = string
        \\
        \\export type Output = string?
        \\
        \\export default function (in: Input): Output {
        \\    return env.getEnv(in)
        \\}
        ,
    }}, &.{}, &.{"env"});

    // .d.zx capability + bare io + pure function -> ["io", "db"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { pureAdd, readLen, useDb } from "zig:ext"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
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
        \\    ping(io): u64
        \\}
        \\
        \\export declare hook useDb(): Db
        \\
        \\export declare function pureAdd(x: u64): u64
        \\
        \\export declare function readLen(io, path: string): u64
        ,
    }}, &.{ "io", "db" });
}

test "S2b automatic effect inference: RX State and useState infer state effect" {
    const allocator = std.testing.allocator;

    const log_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type LogState = { count: u64, last_ts: u64 }
        \\
        \\export const log = createState<LogState>({
        \\    name: "log",
        \\    initialState: { count: 0, last_ts: 0 }
        \\})
        \\
    ;

    const state_only_zx =
        \\import { useState } from "std:state"
        \\
        \\import { log } from "./log.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [st, set_st] = useState(log)
        \\
        \\    set_st(d => {
        \\        d.count += 1
        \\        d.last_ts = in
        \\    })
        \\
        \\    return st.count + 1
        \\}
        \\
    ;

    try expectRxInferredEffects(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <State from="log" as="l" />
        \\
        \\    <Call fn="reader" in={$in} />
        \\
        \\    <Return value={$ctx.reader} />
        \\</Module>
        \\
        ,
        &.{
            .{ .path = "log.state.zx", .source = log_state_zx },
            .{ .path = "reader.zx", .source = state_only_zx },
        },
        &.{"state"},
    );

    const mixed_zx =
        \\import fs from "std:fs"
        \\import { useState } from "std:state"
        \\import clock from "std:time"
        \\
        \\import { log } from "./log.state"
        \\
        \\export type Input = string
        \\
        \\export type Output = { count: u64, ts: u64, content: string }
        \\
        \\export default function (in: Input): Output {
        \\    const [st, set_st] = useState(log)
        \\
        \\    const ts = clock.monotonicNs()
        \\    const content = fs.readText({ path: in, max_bytes: 256 })
        \\
        \\    set_st(d => {
        \\        d.count += 1
        \\        d.last_ts = ts
        \\    })
        \\
        \\    return { count: st.count + 1, ts, content }
        \\}
        \\
    ;

    try expectRxInferredEffects(
        allocator,
        \\<Module>
        \\    <Args in={string} out={{ count: u64, ts: u64, content: string }} />
        \\
        \\    <State from="log" as="l" />
        \\
        \\    <Call fn="mixed" in={$in} />
        \\
        \\    <Return value={$ctx.mixed} />
        \\</Module>
        \\
        ,
        &.{
            .{ .path = "log.state.zx", .source = log_state_zx },
            .{ .path = "mixed.zx", .source = mixed_zx },
        },
        &.{ "state", "clock", "fs" },
    );
}

test "S2b compiled library (.zxcir) propagates inferred direct capability and { fs: Fs } effect rows" {
    const allocator = std.testing.allocator;

    const clock_lib_zx =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return clock.monotonicNs()
        \\}
        \\
    ;

    const fs_direct_zx =
        \\import fs from "std:fs"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return fs.readText({ path: in, max_bytes: 256 })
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
        \\export default function (in: Input): Output {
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

    var fs_direct_res = try compiler.project.analyze(allocator, &.{.{ .path = "fs_direct.zx", .source = fs_direct_zx }}, .{
        .entry = "fs_direct.zx",
        .root_dir = "/lib",
    });

    defer fs_direct_res.deinit();

    try std.testing.expect(fs_direct_res.value == .ir);

    var fs_res = try compiler.project.analyze(allocator, &.{.{ .path = "fs_reader.zx", .source = fs_reader_zx }}, .{
        .entry = "fs_reader.zx",
        .root_dir = "/lib",
    });

    defer fs_res.deinit();

    try std.testing.expect(fs_res.value == .ir);

    var linked = try compiler.library.link(allocator, &.{
        .{ .name = "clock_lib", .analysis = &clock_res },
        .{ .name = "fs_direct", .analysis = &fs_direct_res },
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
        .{ .specifier = "caplib/fs_direct", .compiled = .{ .instance = "caplib@1", .artifact = "caplib.zxcir", .name = "fs_direct" } },
        .{ .specifier = "caplib/fs", .compiled = .{ .instance = "caplib@1", .artifact = "caplib.zxcir", .name = "fs_reader" } },
    };

    const clock_consumer_src =
        \\import readClock from "caplib/clock"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return readClock()
        \\}
        \\
    ;

    const fs_consumer_src =
        \\import readFile from "caplib/fs_direct"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return readFile(in)
        \\}
        \\
    ;

    const fs_pass_src =
        \\import type { Fs } from "std:fs"
        \\
        \\import readFile from "caplib/fs"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return readFile(in)
        \\}
        \\
    ;

    const combined_src =
        \\import readClock from "caplib/clock"
        \\import readFile from "caplib/fs_direct"
        \\
        \\export type Input = string
        \\
        \\export type Output = { ts: u64, text: string }
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        ts: readClock(),
        \\        text: readFile(in)
        \\    }
        \\}
        \\
    ;

    try expectCompiledEffects(allocator, clock_consumer_src, &packages, &.{dep}, &.{"clock"});
    try expectCompiledEffects(allocator, fs_consumer_src, &packages, &.{dep}, &.{"fs"});
    try expectCompiledEffects(allocator, fs_pass_src, &packages, &.{dep}, &.{"fs"});
    try expectCompiledEffects(allocator, combined_src, &packages, &.{dep}, &.{ "clock", "fs" });
}

test "S2b uses { ... } syntax is rejected in ZX default/private functions and .d.zx declarations" {
    const allocator = std.testing.allocator;

    // 1. ZX default export function
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output uses { clock } {
        \\    return clock.monotonicNs()
        \\}
        ,
    }}, &.{}, .syntax, null);

    // 2. ZX private function
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
        \\function helper(seed: u64): u64 uses {} {
        \\    return seed + 1
        \\}
        ,
    }}, &.{}, .syntax, null);

    // 3. .d.zx bare functions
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
        .source = "export declare function readLen(io, path: string): u64 uses { io }\n",
    }}, .syntax, null);

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import native from "zig:ext"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return native.pureAdd(in)
        \\}
        ,
    }}, &.{.{
        .specifier = "zig:ext",
        .path = "ext.d.zx",
        .module = "ext",
        .source = "export declare function pureAdd(x: u64): u64 uses {}\n",
    }}, .syntax, null);

    // 4. .d.zx capability methods
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFoo } from "zig:ext"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return useFoo().bar()
        \\}
        ,
    }}, &.{.{
        .specifier = "zig:ext",
        .path = "ext.d.zx",
        .module = "ext",
        .source =
        \\export declare capability Foo {
        \\    bar(io): u64 uses { io }
        \\}
        \\
        \\export declare hook useFoo(): Foo
        ,
    }}, .syntax, null);

    // 5. .d.zx hooks
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useFoo } from "zig:ext"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return useFoo().bar()
        \\}
        ,
    }}, &.{.{
        .specifier = "zig:ext",
        .path = "ext.d.zx",
        .module = "ext",
        .source =
        \\export declare capability Foo {
        \\    bar(io): u64
        \\}
        \\
        \\export declare hook useFoo(): Foo uses { foo }
        ,
    }}, .syntax, null);
}
