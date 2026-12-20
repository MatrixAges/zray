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

        if (!found) std.debug.print("missing expected effect '{s}'\n", .{want});

        try std.testing.expect(found);
    }
}

fn expectInferredEffects(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    native_interfaces: []const compiler.project.NativeInterface,
    expected_entry_effects: []const []const u8,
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

    var effects = try compiler.inferEffects(allocator, result.value.ir);

    defer effects.deinit();

    try expectEffectSet(expected_entry_effects, effects.entry);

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
            std.debug.print("expected substr '{s}', got '{s}'\n", .{ sub, result.value.diagnostic.message });

            return error.TestExpectedDiagnosticMessage;
        }
    }
}

fn compileMixedNames(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
) ![][]const u8 {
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

    const contract = result.value.contract;

    try std.testing.expect(try compiler.validateIr(allocator, contract.program) == null);

    const names = try allocator.alloc([]const u8, contract.program.functions.files.len);

    errdefer allocator.free(names);

    for (contract.program.functions.files, 0..) |f, i| {
        names[i] = try allocator.dupe(u8, f);
    }

    const bundle = try compiler.zig.emitBundle(allocator, contract.program);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);

    return names;
}

fn freeNames(allocator: std.mem.Allocator, names: [][]const u8) void {
    for (names) |n| allocator.free(n);

    allocator.free(names);
}

fn expectRxErr(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
    project: ?compiler.project.Options,
    expected_code: []const u8,
    expected_substr: []const u8,
) !void {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var opts: rx_analysis.project.Options = .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = sources,
    };

    if (project) |p| opts.project = p;

    var result = try rx_analysis.project.infer(allocator, opts);

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected rx diagnostic '{s}', but succeeded\n", .{expected_code});

        return error.TestExpectedDiagnostic;
    }

    try std.testing.expectEqualStrings(expected_code, result.value.diagnostic.code);

    if (std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
        std.debug.print(
            "expected rx substr '{s}', got '{s}'\n",
            .{ expected_substr, result.value.diagnostic.message },
        );

        return error.TestExpectedDiagnosticMessage;
    }
}

test "S2-rev Wave 1: direct namespace, named, aliased, re-exported capability imports and exact effect rows" {
    const allocator = std.testing.allocator;

    // 1. std:process argv() -> ["process"] vs getEnv() -> ["env"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import proc from "std:process"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return proc.argv().length
        \\}
        ,
    }}, &.{}, &.{"process"});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { getEnv } from "std:process"
        \\
        \\export type Input = void
        \\export type Output = string?
        \\
        \\export default function (in: Input): Output {
        \\    return getEnv("HOME")
        \\}
        ,
    }}, &.{}, &.{"env"});

    // 2. std:crypto/blake3 pure blake3Init/blake3FinalHex -> [] vs blake3UpdateFile -> ["blake3"]
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import blake3 from "std:crypto/blake3"
        \\import encoding from "std:encoding"
        \\
        \\export type Input = string
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const st = blake3.blake3Init(encoding.encodeUtf8(in))
        \\    return blake3.blake3FinalHex(st)
        \\}
        ,
    }}, &.{}, &.{});

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import { blake3FinalHex, blake3Init, blake3UpdateFile } from "std:crypto/blake3"
        \\
        \\export type Input = string
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const st0 = blake3Init([])
        \\    const st1 = blake3UpdateFile({ state: st0, path: in, size: 64 })
        \\    return blake3FinalHex(st1)
        \\}
        ,
    }}, &.{}, &.{"blake3"});

    // 3. std:log, std:random, std:http, std:child_process, std:fs named/aliased + re-exports
    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import cp from "std:child_process"
        \\import { readText as loadText } from "std:fs"
        \\import http from "std:http"
        \\import { Method } from "std:http"
        \\import log from "std:log"
        \\import { randomUuidV4 } from "std:random"
        \\
        \\export type Input = bool
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    log.info("direct")
        \\    const id = randomUuidV4()
        \\
        \\    if (in) {
        \\        const _req = http.request({
        \\            url: "http://127.0.0.1:1",
        \\            method: Method.Get,
        \\            headers: [],
        \\            max_body_bytes: 1024,
        \\            max_header_bytes: 1024
        \\        })
        \\        const _cp = cp.spawnSync({
        \\            command: "true",
        \\            args: [],
        \\            max_stdout_bytes: 1024,
        \\            max_stderr_bytes: 1024
        \\        })
        \\
        \\        return loadText({ path: id, max_bytes: 32 })
        \\    }
        \\
        \\    return id
        \\}
        ,
    }}, &.{}, &.{ "log", "random", "http", "child_process", "fs" });

    // 4. Barrel re-exports (`export *` + `export { readText }`) and ordinary exported helper in if/loop
    try expectInferredEffects(allocator, &.{
        .{
            .path = "barrel.zx",
            .source =
            \\export { readText } from "std:fs"
            \\export * from "std:time"
            ,
        },
        .{
            .path = "helper.zx",
            .source =
            \\import { monotonicNs, readText } from "./barrel"
            \\
            \\export type Input = { enable: bool, path: string }
            \\export type Output = { ticks: u64, text: string }
            \\
            \\export default function (in: Input): Output {
            \\    const out = loop({ pos: 0, ticks: 0 }, {
            \\        while: s => s.pos < 2,
            \\        next: s => {
            \\            if (in.enable) {
            \\                s.ticks += monotonicNs()
            \\            }
            \\            s.pos += 1
            \\        },
            \\        return: s => s.ticks
            \\    })
            \\    const text = in.enable ? readText({ path: in.path, max_bytes: 64 }) : ""
            \\    return { ticks: out, text }
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import runHelper from "./helper"
            \\
            \\export type Input = string
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return runHelper({ enable: true, path: in }).ticks
            \\}
            ,
        },
    }, &.{}, &.{ "clock", "fs" });

    // 5. Removed parameterless std capability hooks are rejected cleanly
    const removed_hooks = [_]struct {
        hook: []const u8,
        specifier: []const u8,
    }{
        .{ .hook = "useFs", .specifier = "std:fs" },
        .{ .hook = "useClock", .specifier = "std:time" },
        .{ .hook = "useHttp", .specifier = "std:http" },
        .{ .hook = "useProcess", .specifier = "std:process" },
        .{ .hook = "useEnv", .specifier = "std:process" },
        .{ .hook = "useChildProcess", .specifier = "std:child_process" },
        .{ .hook = "useRandom", .specifier = "std:random" },
        .{ .hook = "useLogger", .specifier = "std:log" },
        .{ .hook = "useBlake3", .specifier = "std:crypto/blake3" },
    };

    for (removed_hooks) |case| {
        const src = try std.fmt.allocPrint(
            allocator,
            \\import {{ {s} }} from "{s}"
            \\
            \\export type Input = void
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {{
            \\    const _ = {s}()
            \\    return 0
            \\}}
            \\
        ,
            .{ case.hook, case.specifier, case.hook },
        );

        defer allocator.free(src);

        try expectZxErr(allocator, &.{.{
            .path = "main.zx",
            .source = src,
        }}, &.{}, .module, "the imported name is not exported by the module");
    }
}

test "S2-rev Wave 1: compiled .zxcir library propagates direct capability effect rows" {
    const allocator = std.testing.allocator;

    const lib_clock_zx =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return clock.monotonicNs()
        \\}
    ;

    var lib_res = try compiler.project.analyze(allocator, &.{.{ .path = "lib_clock.zx", .source = lib_clock_zx }}, .{
        .entry = "lib_clock.zx",
        .root_dir = "/lib",
    });

    defer lib_res.deinit();

    try std.testing.expect(lib_res.value == .ir);

    var linked = try compiler.library.link(allocator, &.{
        .{ .name = "lib_clock", .analysis = &lib_res },
    });

    defer linked.deinit();

    const dep = compiler.project.compiled.Library{
        .instance = "directlib@1",
        .artifact = "directlib.zxcir",
        .program = linked.program,
        .exports = linked.exports,
        .nominal_types = linked.nominal_types,
    };

    const packages = [_]compiler.project.Package{
        .{ .specifier = "directlib/clock", .compiled = .{ .instance = "directlib@1", .artifact = "directlib.zxcir", .name = "lib_clock" } },
    };

    var consumer = try compiler.project.analyze(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import readClock from "directlib/clock"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return readClock()
        \\}
        ,
    }}, .{
        .entry = "main.zx",
        .root_dir = "/app",
        .packages = &packages,
        .compiled_libraries = &.{dep},
    });

    defer consumer.deinit();

    try std.testing.expect(consumer.value == .ir);

    var eff = try compiler.inferEffects(allocator, consumer.value.ir);

    defer eff.deinit();

    try expectEffectSet(&.{"clock"}, eff.entry);
}

test "S2-rev Wave 1: Provider static replacement over direct and cross-helper calls, log/logger alias, partial fs mock, and errors" {
    const allocator = std.testing.allocator;

    const mock_mono =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return 42
        \\}
    ;
    const mock_unix =
        \\export type Input = void
        \\
        \\export type Output = i64
        \\
        \\export default function (in: Input): Output {
        \\    return 100
        \\}
    ;
    const mock_sleep =
        \\export type Input = u64
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {}
    ;
    const mock_clock =
        \\export { default as monotonicNs } from "./mock_mono"
        \\export { default as sleepMs } from "./mock_sleep"
        \\export { default as nowUnixNs } from "./mock_unix"
    ;
    const mock_read_text =
        \\export type Input = { path: string, max_bytes: u64 }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return "mocked-fs"
        \\}
    ;
    const mock_fs_partial =
        \\export { default as readText } from "./mock_read_text"
    ;
    const mock_log_info =
        \\export type Input = string
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {}
    ;
    const mock_log =
        \\export { default as info } from "./mock_log_info"
    ;
    const mock_get_env =
        \\export type Input = string
        \\
        \\export type Output = string?
        \\
        \\export default function (in: Input): Output {
        \\    return "mock-env"
        \\}
    ;
    const mock_env =
        \\export { default as getEnv } from "./mock_get_env"
    ;

    const entry_direct_zx =
        \\import fs from "std:fs"
        \\import log from "std:log"
        \\import proc from "std:process"
        \\import clock from "std:time"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    log.info("hi")
        \\
        \\    const mono_t = clock.monotonicNs()
        \\    const env_v = proc.getEnv("K") ?? ""
        \\    const arg_v = proc.argv()
        \\    const bump: u64 = mono_t > 0 ? env_v.length + arg_v.length : 0
        \\
        \\    return fs.readText({ path: in, max_bytes: bump + 16 })
        \\}
    ;
    const pure_math_zx =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1
        \\}
    ;

    const base_sources = [_]ProjectSource{
        .{ .path = "mock_mono.zx", .source = mock_mono },
        .{ .path = "mock_unix.zx", .source = mock_unix },
        .{ .path = "mock_sleep.zx", .source = mock_sleep },
        .{ .path = "mock_clock.zx", .source = mock_clock },
        .{ .path = "mock_read_text.zx", .source = mock_read_text },
        .{ .path = "mock_fs_partial.zx", .source = mock_fs_partial },
        .{ .path = "mock_log_info.zx", .source = mock_log_info },
        .{ .path = "mock_log.zx", .source = mock_log },
        .{ .path = "mock_get_env.zx", .source = mock_get_env },
        .{ .path = "mock_env.zx", .source = mock_env },
        .{ .path = "entry_direct.zx", .source = entry_direct_zx },
        .{ .path = "pure_math.zx", .source = pure_math_zx },
    };

    // Accepts clock, partial fs mock, log, logger alias, and env independently of process, without cloning pure_math
    for ([_][]const u8{ "log", "logger" }) |log_cap_name| {
        const main_rx = if (std.mem.eql(u8, log_cap_name, "log"))
            \\<Module>
            \\    <Provider capability="clock" with="mock_clock" />
            \\    <Provider capability="fs" with="mock_fs_partial" />
            \\    <Provider capability="log" with="mock_log" />
            \\    <Provider capability="env" with="mock_env" />
            \\    <Call fn="entry_direct" in={"x"} />
            \\    <Call fn="pure_math" in={1} />
            \\    <Return value={$ctx.entry_direct} />
            \\</Module>
        else
            \\<Module>
            \\    <Provider capability="logger" with="mock_log" />
            \\    <Call fn="entry_direct" in={"x"} />
            \\    <Call fn="pure_math" in={1} />
            \\    <Return value={$ctx.entry_direct} />
            \\</Module>
        ;
        const names = try compileMixedNames(allocator, main_rx, &base_sources);

        defer freeNames(allocator, names);

        var entry_clones: usize = 0;
        var pure_clones: usize = 0;

        for (names) |n| {
            if (std.mem.indexOf(u8, n, "entry_direct.zx::__cap_") != null) entry_clones += 1;
            if (std.mem.indexOf(u8, n, "pure_math.zx::__cap_") != null) pure_clones += 1;
        }

        try std.testing.expect(entry_clones >= 1);
        try std.testing.expectEqual(@as(usize, 0), pure_clones);
    }

    // Missing actually-called fs method is still rejected
    try expectRxErr(
        allocator,
        \\<Module>
        \\    <Provider capability="fs" with="mock_log" />
        \\    <Call fn="entry_direct" in={"x"} />
        \\    <Return value={$ctx.entry_direct} />
        \\</Module>
    ,
        &base_sources,
        null,
        "capability",
        "missing method 'readText'",
    );

    // Signature mismatch on provided method is still rejected
    try expectRxErr(
        allocator,
        \\<Module>
        \\    <Provider capability="fs" with="bad_sig_fs" />
        \\    <Call fn="entry_direct" in={"x"} />
        \\    <Return value={$ctx.entry_direct} />
        \\</Module>
    ,
        &(base_sources ++ [_]ProjectSource{
            .{
                .path = "bad_read_text.zx",
                .source = "export type Input = void\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n    return 1\n}\n",
            },
            .{
                .path = "bad_sig_fs.zx",
                .source = "export { default as readText } from \"./bad_read_text\"\n",
            },
        }),
        null,
        "type_mismatch",
        "incompatible type signature",
    );
}

test "S2-rev Wave 1: createRef direct init and pure contexts reject capability calls" {
    const allocator = std.testing.allocator;

    const db_d_zx =
        \\export enum Error {
        \\    ConnectionRefused
        \\}
        \\export declare ref Connection {
        \\    ownership: owned,
        \\    dispose: close,
        \\    sync: false
        \\}
        \\export declare function close(conn: Connection): void
        \\export declare capability Db {
        \\    connect(io, url: string): Connection throws { ConnectionRefused }
        \\}
        \\export declare hook useDb(): Db
    ;

    const dummy_read_zx =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    ;

    // 1. createRef direct init with namespace and named capability imports
    for ([_][]const u8{
        \\import { createRef } from "std:state"
        \\import dbApi from "zig:db"
        \\import { close } from "zig:db"
        \\
        \\export const db = createRef({
        \\    init: () => dbApi.connect("pg://local"),
        \\    dispose: close
        \\})
        ,
        \\import { createRef } from "std:state"
        \\import { close, connect } from "zig:db"
        \\
        \\export const db = createRef({
        \\    init: () => connect("pg://local"),
        \\    dispose: close
        \\})
        ,
        \\import { createRef } from "std:state"
        \\import { close } from "zig:db"
        \\
        \\export const db = createRef({
        \\    init: api => api.connect("pg://local"),
        \\    dispose: close
        \\})
        ,
    }) |state_src| {
        var parsed = try rx.parseXml(
            allocator,
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <State from="./db.state" as="db" />
            \\    <Call fn="read" in={$in} />
            \\    <Return value={$ctx.read} />
            \\</Module>
            ,
        );

        defer parsed.deinit();

        var res = try rx_analysis.project.infer(allocator, .{
            .entry = "main.rx",
            .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
            .sources = &.{
                .{ .path = "db.state.zx", .source = state_src },
                .{ .path = "read.zx", .source = dummy_read_zx },
            },
            .project = .{
                .entry = "",
                .native_interfaces = &.{.{
                    .specifier = "zig:db",
                    .path = "db.d.zx",
                    .source = db_d_zx,
                    .module = "db",
                }},
            },
        });

        defer res.deinit();

        if (res.value == .diagnostic) {
            std.debug.print("createRef unexpected diag ({s}): {s}\n", .{ res.value.diagnostic.code, res.value.diagnostic.message });
        }

        try std.testing.expect(res.value == .contract);
    }

    const eff_helper_zx =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return clock.monotonicNs()
        \\}
    ;

    const pure_helper_zx =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1
        \\}
    ;

    // 2. Private pure function rejects direct capability call & transitive effectful helper, while use* private hook accepts
    try expectZxErr(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(0)
        \\}
        \\
        \\function helper(x: u64): u64 {
        \\    return clock.monotonicNs() + x
        \\}
        ,
    }}, &.{}, .contract, "private pure functions cannot perform capability effects");

    try expectZxErr(allocator, &.{
        .{ .path = "eff.zx", .source = eff_helper_zx },
        .{
            .path = "main.zx",
            .source =
            \\import eff from "./eff"
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return helper(0)
            \\}
            \\
            \\function helper(x: u64): u64 {
            \\    return eff() + x
            \\}
            ,
        },
    }, &.{}, .contract, "private pure functions cannot perform capability effects");

    try expectInferredEffects(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import clock from "std:time"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return useMyClock(0)
        \\}
        \\
        \\function useMyClock(x: u64): u64 {
        \\    return clock.monotonicNs() + x
        \\}
        ,
    }}, &.{}, &.{"clock"});

    // 3. setState updater rejects direct capability & effectful helper, accepts pure helper
    const counter_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export const counter = createState({
        \\    name: "counter",
        \\    initialState: { value: 0 },
        \\    reducers: {}
        \\})
    ;

    try expectRxErr(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./counter.state" as="c" />
        \\    <Call fn="bad_upd" in={$in} />
        \\    <Return value={$ctx.bad_upd} />
        \\</Module>
    ,
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{
                .path = "bad_upd.zx",
                .source =
                \\import { useState } from "std:state"
                \\import clock from "std:time"
                \\
                \\import { counter } from "./counter.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const [st, set_st] = useState(counter)
                \\
                \\    set_st(d => {
                \\        d.value = clock.monotonicNs()
                \\    })
                \\
                \\    return st.value
                \\}
                ,
            },
        },
        null,
        "contract",
        "reducers and updaters must be pure and cannot perform capability effects",
    );

    try expectRxErr(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./counter.state" as="c" />
        \\    <Call fn="bad_upd_helper" in={$in} />
        \\    <Return value={$ctx.bad_upd_helper} />
        \\</Module>
    ,
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "eff.zx", .source = eff_helper_zx },
            .{
                .path = "bad_upd_helper.zx",
                .source =
                \\import { useState } from "std:state"
                \\
                \\import { counter } from "./counter.state"
                \\import eff from "./eff"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const [st, set_st] = useState(counter)
                \\
                \\    set_st(d => {
                \\        d.value = eff()
                \\    })
                \\
                \\    return st.value
                \\}
                ,
            },
        },
        null,
        "contract",
        "reducers and updaters must be pure and cannot perform capability effects",
    );

    const pure_names = try compileMixedNames(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./counter.state" as="c" />
        \\    <Call fn="good_upd" in={$in} />
        \\    <Return value={$ctx.good_upd} />
        \\</Module>
    ,
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "pure_helper.zx", .source = pure_helper_zx },
            .{
                .path = "good_upd.zx",
                .source =
                \\import { useState } from "std:state"
                \\
                \\import { counter } from "./counter.state"
                \\import pureAdd from "./pure_helper"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const [st, set_st] = useState(counter)
                \\
                \\    set_st(d => {
                \\        d.value = pureAdd(d.value)
                \\    })
                \\
                \\    return st.value
                \\}
                ,
            },
        },
    );

    freeNames(allocator, pure_names);

    // 4. createState reducer & createSelector reject capability calls
    try expectRxErr(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./bad_red.state" as="c" />
        \\    <Call fn="read" in={$in} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ,
        &.{
            .{
                .path = "bad_red.state.zx",
                .source =
                \\import { createState } from "std:state"
                \\import clock from "std:time"
                \\
                \\export const bad = createState({
                \\    name: "bad",
                \\    initialState: { v: 0 },
                \\    reducers: {
                \\        tick: s => {
                \\            s.v = clock.monotonicNs()
                \\        }
                \\    }
                \\})
                ,
            },
            .{ .path = "read.zx", .source = dummy_read_zx },
        },
        null,
        "name",
        "unknown value",
    );

    try expectRxErr(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./bad_sel.state" as="c" />
        \\    <Call fn="read" in={$in} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ,
        &.{
            .{
                .path = "bad_sel.state.zx",
                .source =
                \\import { createSelector, createState } from "std:state"
                \\import clock from "std:time"
                \\
                \\export const good = createState({
                \\    name: "good",
                \\    initialState: { v: 0 },
                \\    reducers: {}
                \\})
                \\export const bad_sel = createSelector(good, s => s.v + clock.monotonicNs())
                ,
            },
            .{ .path = "read.zx", .source = dummy_read_zx },
        },
        null,
        "name",
        "unknown value",
    );

    // 5. Raw __zx_cap_* named import still rejected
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
}
