const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const Code = @FieldType(compiler.Diagnostic, "code");

fn expectZxOk(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    native_interfaces: []const compiler.project.NativeInterface,
) !void {
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = native_interfaces,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, result.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(allocator, result.value.ir);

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
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = native_interfaces,
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic '{s}', but succeeded\n", .{@tagName(expected_code)});

        return error.TestExpectedDiagnostic;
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

fn expectRxErr(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources")),
    expected_code: []const u8,
    expected_substr: ?[]const u8,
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

    if (result.value != .diagnostic) {
        std.debug.print("expected rx diagnostic '{s}', but succeeded\n", .{expected_code});

        return error.TestExpectedDiagnostic;
    }

    try std.testing.expectEqualStrings(expected_code, result.value.diagnostic.code);

    if (expected_substr) |sub| {
        if (std.mem.indexOf(u8, result.value.diagnostic.message, sub) == null) {
            std.debug.print(
                "expected rx substr '{s}', got '{s}'\n",
                .{ sub, result.value.diagnostic.message },
            );

            return error.TestExpectedDiagnosticMessage;
        }
    }
}

const mock_clock_decl =
    \\export declare capability MockClock {
    \\    monotonicNs(io): u64
    \\}
    \\
    \\export declare hook useClock(): MockClock
    \\
;

const mock_clock_ifaces = &[_]compiler.project.NativeInterface{.{
    .specifier = "zig:mock_time",
    .path = "mock_time.d.zx",
    .source = mock_clock_decl,
    .module = "mock_time",
}};

const mock_fs_decl =
    \\export declare capability MockFs {
    \\    writeText(io, args: { path: string, text: string }): void,
    \\    readText(allocator, io, args: { path: string, max_bytes: u64 }): string
    \\}
    \\
    \\export declare hook useFs(): MockFs
    \\
;

const mock_fs_ifaces = &[_]compiler.project.NativeInterface{.{
    .specifier = "zig:mock_fs",
    .path = "mock_fs.d.zx",
    .source = mock_fs_decl,
    .module = "mock_fs",
}};

test "S2a capability hooks: direct std:time, custom useFs helper passing, custom use* hook, and custom .d.zx" {
    const allocator = std.testing.allocator;

    const clock_main =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = { mono: u64, unix: i64 }
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        mono: clock.monotonicNs(),
        \\        unix: clock.nowUnixNs()
        \\    }
        \\}
        \\
    ;

    try expectZxOk(allocator, &.{.{ .path = "main.zx", .source = clock_main }}, &.{});

    const fs_helper_zx =
        \\import type { MockFs as Fs } from "zig:mock_fs"
        \\
        \\export type Input = { fs: Fs, path: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    in.fs.writeText({ path: in.path, text: "hello capability" })
        \\
        \\    return in.fs.readText({ path: in.path, max_bytes: 1024 })
        \\}
        \\
    ;

    const fs_main_zx =
        \\import { useFs } from "zig:mock_fs"
        \\
        \\import writeAndRead from "./helper"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    const fs = useFs()
        \\
        \\    return writeAndRead({ fs, path: in })
        \\}
        \\
    ;

    try expectZxOk(allocator, &.{
        .{ .path = "helper.zx", .source = fs_helper_zx },
        .{ .path = "main.zx", .source = fs_main_zx },
    }, mock_fs_ifaces);

    const custom_private_hook_zx =
        \\import { useClock } from "zig:mock_time"
        \\
        \\import type { MockClock as Clock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const clock = useMyClock(0)
        \\
        \\    return clock.monotonicNs()
        \\}
        \\
        \\function useMyClock(seed: u64): Clock {
        \\    return useClock()
        \\}
        \\
    ;

    try expectZxOk(allocator, &.{.{ .path = "main.zx", .source = custom_private_hook_zx }}, mock_clock_ifaces);

    const db_decl =
        \\export declare capability Db {
        \\    query(io, sql: string): string
        \\}
        \\
        \\export declare hook useDb(): Db
        \\
    ;

    const db_main =
        \\import { useDb } from "zig:db"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    const db = useDb()
        \\
        \\    return db.query(in)
        \\}
        \\
    ;

    try expectZxOk(allocator, &.{.{ .path = "main.zx", .source = db_main }}, &.{.{
        .specifier = "zig:db",
        .path = "db.d.zx",
        .source = db_decl,
        .module = "db",
    }});
}

test "S2a mixed RX module combines State and direct std:time / std:fs" {
    const allocator = std.testing.allocator;

    const state_zx =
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

    const handler_zx =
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
        \\
        \\    fs.writeText({ path: in, text: "rx+caps" })
        \\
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

    const main_rx =
        \\<Module>
        \\    <Args in={string} out={{ count: u64, ts: u64, content: string }} />
        \\    <State from="log" as="l" />
        \\    <Call fn="handler" in={$in} />
        \\    <Return value={$ctx.handler} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "log.state.zx", .source = state_zx },
            .{ .path = "handler.zx", .source = handler_zx },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected rx cap diagnostic ({s}): {s}\n",
            .{ result.value.diagnostic.code, result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .contract);
    try std.testing.expect(try compiler.validateIr(allocator, result.value.contract.program) == null);

    const bundle = try compiler.zig.emitBundle(allocator, result.value.contract.program);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);
}

test "S2a negative tests: Rules of Hooks and non-use* import alias" {
    const allocator = std.testing.allocator;

    // Hook inside if
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = bool
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in) {
        \\        const c = useClock()
        \\
        \\        return c.monotonicNs()
        \\    }
        \\
        \\    return 0
        \\}
        ,
    }}, mock_clock_ifaces, .contract, "top level");

    // Hook inside loop
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: in }, {
        \\        while: cur => cur.i < 1,
        \\        next: cur => {
        \\            const c = useClock()
        \\
        \\            cur.acc = c.monotonicNs()
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.acc
        \\    })
        \\}
        ,
    }}, mock_clock_ifaces, .contract, "top level");

    // Hook inside .map
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs = [in].map(_ => useClock().monotonicNs())
        \\
        \\    return xs[0]
        \\}
        ,
    }}, mock_clock_ifaces, .contract, "top level");

    // Hook inside non-use* private helper
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return readNow(0)
        \\}
        \\
        \\function readNow(seed: u64): u64 {
        \\    const c = useClock()
        \\
        \\    return c.monotonicNs()
        \\}
        ,
    }}, mock_clock_ifaces, .contract, "handlers or custom use* hooks");

    // Hook imported with non-use* alias (rejected by modules/binding with .module)
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock as getClock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = getClock()
        \\
        \\    return c.monotonicNs()
        \\}
        ,
    }}, mock_clock_ifaces, .module, "hook import alias");
}

test "S2a negative tests: second-class capability escapes, containers, State, and forbidden ops" {
    const allocator = std.testing.allocator;

    // Capability escaping via Output (direct and object-wrapped)
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\import type { MockClock as Clock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = Clock
        \\
        \\export default function (in: Input): Output {
        \\    return useClock()
        \\}
        ,
    }}, mock_clock_ifaces, .capability, "Output");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\import type { MockClock as Clock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = { clock: Clock }
        \\
        \\export default function (in: Input): Output {
        \\    return { clock: useClock() }
        \\}
        ,
    }}, mock_clock_ifaces, .capability, "Output");

    // Capability inside List<Clock> and Clock?
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs = [useClock()]
        \\
        \\    return xs.length
        \\}
        ,
    }}, mock_clock_ifaces, .capability, "collections");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\import type { MockClock as Clock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c: Clock? = useClock()
        \\
        \\    return c.is_null ? 0 : 1
        \\}
        ,
    }}, mock_clock_ifaces, .capability, "collections");

    // Capability in .state.zx
    const bad_state_zx =
        \\import { createState } from "std:state"
        \\
        \\import type { Clock } from "std:time"
        \\
        \\export type Bad = { clock: Clock, count: u64 }
        \\
        \\export const bad = createState<Bad>({
        \\    name: "bad",
        \\    initialState: { clock: null, count: 0 }
        \\})
        \\
    ;
    const noop_zx =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output { return in }
        \\
    ;
    try expectRxErr(allocator, "<Module><State from='bad' as='b' /><Call fn='noop' in={0} /><Return value={$ctx.noop} /></Module>", &.{
        .{ .path = "bad.state.zx", .source = bad_state_zx },
        .{ .path = "noop.zx", .source = noop_zx },
    }, "capability", "State");

    // Clock.capability and value-import { Clock }
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = Clock.capability
        \\
        \\    return c.monotonicNs()
        \\}
        ,
    }}, &.{}, .capability, "import type");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = Clock.capability
        \\
        \\    return c.monotonicNs()
        \\}
        ,
    }}, &.{}, .capability, null);

    // clock.ordinal, clock == clock, switch (clock)
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const c = useClock()
        \\
        \\    return c.ordinal
        \\}
        ,
    }}, mock_clock_ifaces, .capability, null);

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const a = useClock()
        \\    const b = useClock()
        \\
        \\    return a == b
        \\}
        ,
    }}, mock_clock_ifaces, .capability, "compared");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = useClock()
        \\
        \\    switch (c) {
        \\        default: return 0
        \\    }
        \\}
        ,
    }}, mock_clock_ifaces, .capability, "switched");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = useClock()
        \\
        \\    return match c {
        \\        _ => 0
        \\    }
        \\}
        ,
    }}, mock_clock_ifaces, .capability, "matched");

    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import type { Clock } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m: Map<string, Clock> = Map.empty()
        \\
        \\    return m.size
        \\}
        ,
    }}, &.{}, .capability, "collections");

    // Direct import of __zx_cap_Clock__monotonicNs (rejected by modules/binding with .module)
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { __zx_cap_Clock__monotonicNs } from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return __zx_cap_Clock__monotonicNs()
        \\}
        ,
    }}, &.{}, .module, "capability methods cannot be imported directly");

    // Unknown capability method
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { useClock } from "zig:mock_time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = useClock()
        \\
        \\    return c.doesNotExist()
        \\}
        ,
    }}, mock_clock_ifaces, .name, "unknown capability method");
}
