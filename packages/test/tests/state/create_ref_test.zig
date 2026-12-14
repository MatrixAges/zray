const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

const db_d_zx =
    \\export enum Error {
    \\    ConnectionRefused
    \\}
    \\
    \\export declare ref Connection {
    \\    ownership: owned,
    \\    dispose: close,
    \\    sync: false
    \\}
    \\
    \\export declare function close(conn: Connection): void
    \\
    \\export declare capability Db {
    \\    connect(io, url: string): Connection throws { ConnectionRefused }
    \\}
    \\
    \\export declare hook useDb(): Db
    \\
;

const ui_d_zx =
    \\export declare ref Window {
    \\    ownership: borrowed
    \\}
    \\
    \\export declare function ping(win: Window): bool
    \\
;

const dummy_read_zx =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in
    \\}
    \\
;

const simple_main_rx =
    \\<Module>
    \\    <Args in={u64} out={u64} />
    \\    <State from="./db.state" as="db" />
    \\    <Call fn="read" in={$in} />
    \\    <Return value={$ctx.read} />
    \\</Module>
;

fn inferWithState(
    allocator: std.mem.Allocator,
    state_source: []const u8,
) !rx_analysis.module.Result {
    var parsed_main = try rx.parseXml(allocator, simple_main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    return rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "db.state.zx", .source = state_source },
            .{ .path = "read.zx", .source = dummy_read_zx },
        },
        .project = .{
            .entry = "",
            .native_interfaces = &.{
                .{
                    .specifier = "zig:db",
                    .path = "db.d.zx",
                    .source = db_d_zx,
                    .module = "db",
                },
                .{
                    .specifier = "zig:ui",
                    .path = "ui.d.zx",
                    .source = ui_d_zx,
                    .module = "ui",
                },
            },
        },
    });
}

fn expectInferErr(
    allocator: std.mem.Allocator,
    state_source: []const u8,
    expected_code: []const u8,
    expected_substr: []const u8,
) !void {
    var res = try inferWithState(allocator, state_source);

    defer res.deinit();

    if (res.value != .diagnostic) {
        std.debug.print("expected rx diagnostic '{s}', but succeeded\n", .{expected_code});

        return error.TestExpectedDiagnostic;
    }

    try std.testing.expectEqualStrings(expected_code, res.value.diagnostic.code);

    if (std.mem.indexOf(u8, res.value.diagnostic.message, expected_substr) == null) {
        std.debug.print(
            "expected rx substr '{s}', got '{s}'\n",
            .{ expected_substr, res.value.diagnostic.message },
        );

        return error.TestExpectedDiagnosticMessage;
    }
}

fn expectAnalyzeErr(
    allocator: std.mem.Allocator,
    state_source: []const u8,
    expected_code: []const u8,
    expected_substr: []const u8,
) !void {
    var res = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "db.state.zx",
        .source = state_source,
    });

    defer res.deinit();

    if (res.value != .diagnostic) {
        std.debug.print("expected analyze diagnostic '{s}', but succeeded\n", .{expected_code});

        return error.TestExpectedDiagnostic;
    }

    try std.testing.expectEqualStrings(expected_code, res.value.diagnostic.code);

    if (std.mem.indexOf(u8, res.value.diagnostic.message, expected_substr) == null) {
        std.debug.print(
            "expected analyze substr '{s}', got '{s}'\n",
            .{ expected_substr, res.value.diagnostic.message },
        );

        return error.TestExpectedDiagnosticMessage;
    }
}

test "S3b-1 createRef parses and resolves owned and borrowed refs in state.zx" {
    const allocator = std.testing.allocator;

    const mixed_state_zx =
        \\import { createRef, createRef as makeRef } from "std:state"
        \\import { close } from "zig:db"
        \\import type { Connection, Db } from "zig:db"
        \\import type { Window } from "zig:ui"
        \\
        \\export const db = createRef({
        \\    init: api => api.connect("postgres://localhost/app"),
        \\    dispose: close
        \\})
        \\
        \\export const db_typed = makeRef<Connection>({
        \\    init: (api: Db) => {
        \\        return api.connect("postgres://localhost/typed")
        \\    },
        \\    dispose: close
        \\})
        \\
        \\export const win = createRef<Window>()
        \\
    ;

    var res = try inferWithState(allocator, mixed_state_zx);

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print(
            "unexpected createRef diagnostic ({s}): {s}\n",
            .{ res.value.diagnostic.code, res.value.diagnostic.message },
        );
    }

    try std.testing.expect(res.value == .contract);

    const def = res.value.contract.store_definitions[0];

    try std.testing.expectEqual(@as(usize, 3), def.refs.len);
    try std.testing.expectEqualStrings("db", def.refs[0].name);
    try std.testing.expectEqualStrings("db", def.refs[0].export_name.?);
    try std.testing.expect(!def.refs[0].is_default);
    try std.testing.expect(def.refs[0].owned);
    try std.testing.expect(!def.refs[0].sync);
    try std.testing.expect(def.refs[0].value_type != null);
    try std.testing.expectEqual(def.refs[1].value_type, def.refs[0].value_type);
    try std.testing.expect(def.refs[0].dispose_fn_id != null);
    try std.testing.expectEqualStrings("api", def.refs[0].init_param.?);
    try std.testing.expect(!def.refs[0].init_is_block);
    try std.testing.expectEqualStrings("api.connect(\"postgres://localhost/app\")", def.refs[0].init_body_source.?);
    try std.testing.expectEqualStrings("close", def.refs[0].dispose_local.?);
    try std.testing.expectEqualStrings("zig:db", def.refs[0].dispose_source.?);
    try std.testing.expectEqualStrings("close", def.refs[0].dispose_export.?);
    try std.testing.expectEqualStrings("db_typed", def.refs[1].name);
    try std.testing.expect(def.refs[1].owned);
    try std.testing.expect(def.refs[1].value_type != null);
    try std.testing.expectEqualStrings("api", def.refs[1].init_param.?);
    try std.testing.expect(def.refs[1].init_param_type != null);
    try std.testing.expect(def.refs[1].init_is_block);
    try std.testing.expectEqualStrings("win", def.refs[2].name);
    try std.testing.expect(!def.refs[2].owned);
    try std.testing.expect(def.refs[2].value_type != null);
    try std.testing.expect(def.refs[2].init_param == null);
    try std.testing.expect(def.refs[2].dispose_local == null);

    const default_borrowed =
        \\import { createRef } from "std:state"
        \\import type { Window } from "zig:ui"
        \\
        \\export default createRef<Window>()
        \\
    ;

    var default_res = try inferWithState(allocator, default_borrowed);

    defer default_res.deinit();

    if (default_res.value == .diagnostic) {
        std.debug.print(
            "unexpected default createRef diagnostic ({s}): {s}\n",
            .{ default_res.value.diagnostic.code, default_res.value.diagnostic.message },
        );
    }

    try std.testing.expect(default_res.value == .contract);

    const def2 = default_res.value.contract.store_definitions[0];

    try std.testing.expectEqual(@as(usize, 1), def2.refs.len);
    try std.testing.expectEqualStrings("default", def2.refs[0].name);
    try std.testing.expect(def2.refs[0].is_default);
    try std.testing.expect(!def2.refs[0].owned);
}

test "S3b-1 createRef rejects invalid imports, options, ownership, dispose, and duplicate names" {
    const allocator = std.testing.allocator;

    // Not imported from std:state
    try expectAnalyzeErr(
        allocator,
        \\import type { Window } from "zig:ui"
        \\export const win = createRef<Window>()
        \\
    ,
        "contract",
        "createRef must be imported from \"std:state\"",
    );

    // Empty createRef() without <T>
    try expectAnalyzeErr(
        allocator,
        \\import { createRef } from "std:state"
        \\export const win = createRef()
        \\
    ,
        "contract",
        "createRef() without options requires an explicit borrowed ref type argument <T>",
    );

    // Non-ref type argument
    try expectAnalyzeErr(
        allocator,
        \\import { createRef } from "std:state"
        \\export const num = createRef<u64>()
        \\
    ,
        "contract",
        "createRef type argument must be a ref type",
    );

    // Owned ref without options
    try expectInferErr(
        allocator,
        \\import { createRef } from "std:state"
        \\import type { Connection } from "zig:db"
        \\export const db = createRef<Connection>()
        \\
    ,
        "contract",
        "owned ref requires init and dispose options in createRef",
    );

    // Borrowed ref with options
    try expectInferErr(
        allocator,
        \\import { createRef } from "std:state"
        \\import { close } from "zig:db"
        \\import type { Window } from "zig:ui"
        \\export const win = createRef<Window>({ init: () => 1, dispose: close })
        \\
    ,
        "contract",
        "borrowed ref cannot specify init or dispose in createRef",
    );

    // Missing init
    try expectAnalyzeErr(
        allocator,
        \\import { createRef } from "std:state"
        \\import { close } from "zig:db"
        \\export const db = createRef({ dispose: close })
        \\
    ,
        "contract",
        "createRef options require init",
    );

    // Missing dispose
    try expectAnalyzeErr(
        allocator,
        \\import { createRef } from "std:state"
        \\export const db = createRef({ init: api => api.connect("x") })
        \\
    ,
        "contract",
        "owned createRef requires dispose",
    );

    // Unknown field
    try expectAnalyzeErr(
        allocator,
        \\import { createRef } from "std:state"
        \\export const db = createRef({ extra: 1 })
        \\
    ,
        "syntax",
        "unknown field in createRef options",
    );

    // Unimported dispose identifier
    try expectInferErr(
        allocator,
        \\import { createRef } from "std:state"
        \\export const db = createRef({ init: api => api.connect("x"), dispose: close })
        \\
    ,
        "contract",
        "createRef dispose must reference an imported native dispose function",
    );

    // Duplicate export name with context
    try expectAnalyzeErr(
        allocator,
        \\import { createContext, createRef } from "std:state"
        \\export const dup = createContext<u64>(0)
        \\export const dup = createRef<u64>()
        \\
    ,
        "name",
        "duplicate state module export name",
    );
}
