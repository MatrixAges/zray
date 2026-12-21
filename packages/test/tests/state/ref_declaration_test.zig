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
}

fn expectNativeErr(
    allocator: std.mem.Allocator,
    declaration: []const u8,
    expected_code: Code,
    expected_substr: []const u8,
) !void {
    const main_zx =
        \\import db from "zig:db"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return 0
        \\}
        \\
    ;

    var result = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = main_zx }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{
            .specifier = "zig:db",
            .path = "db.d.zx",
            .source = declaration,
            .module = "db",
        }},
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic '{s}', but succeeded\n", .{@tagName(expected_code)});

        return error.TestExpectedDiagnostic;
    }

    try std.testing.expectEqual(expected_code, result.value.diagnostic.code);

    if (std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
        std.debug.print(
            "expected substr '{s}', got '{s}'\n",
            .{ expected_substr, result.value.diagnostic.message },
        );

        return error.TestExpectedDiagnosticMessage;
    }
}

fn expectRxErrWithNative(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources")),
    native_interfaces: []const compiler.project.NativeInterface,
    expected_code: []const u8,
    expected_substr: []const u8,
) !void {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = sources,
        .project = .{
            .entry = "",
            .native_interfaces = native_interfaces,
        },
    });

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

const valid_db_d_zx =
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
    \\    query(io, conn: Connection, sql: string): string
    \\}
    \\
    \\export declare hook useDb(): Db
    \\
;

test "S3a valid owned ref declaration and constructor capability analysis" {
    const allocator = std.testing.allocator;

    const main_zx =
        \\import { close, useDb } from "zig:db"
        \\
        \\export type Input = string
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    const api = useDb()
        \\    const conn = api.connect(in)
        \\    const row = api.query(conn, "select 1")
        \\    close(conn)
        \\
        \\    return row
        \\}
        \\
    ;

    try expectZxOk(
        allocator,
        &.{.{ .path = "main.zx", .source = main_zx }},
        &.{.{
            .specifier = "zig:db",
            .path = "db.d.zx",
            .source = valid_db_d_zx,
            .module = "db",
        }},
    );
}

test "S3a valid borrowed ref declaration without dispose or sync" {
    const allocator = std.testing.allocator;

    const ui_d_zx =
        \\export type Metrics = { width: u64, win: Window }
        \\
        \\export declare ref Window {
        \\    ownership: borrowed
        \\}
        \\
        \\export declare function resize(win: Window, width: u64): Window
        \\
    ;

    const main_zx =
        \\import { resize } from "zig:ui"
        \\import type { Metrics, Window } from "zig:ui"
        \\
        \\export type Input = Window
        \\
        \\export type Output = Metrics
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        width: 800,
        \\        win: resize(in, 800)
        \\    }
        \\}
        \\
    ;

    try expectZxOk(
        allocator,
        &.{.{ .path = "main.zx", .source = main_zx }},
        &.{.{
            .specifier = "zig:ui",
            .path = "ui.d.zx",
            .source = ui_d_zx,
            .module = "ui",
        }},
    );
}

test "S3a ref declaration syntax and contract rejections" {
    const allocator = std.testing.allocator;

    // Missing ownership
    try expectNativeErr(
        allocator,
        "export declare ref Connection {\n    sync: false\n}\n",
        .contract,
        "ref declaration requires ownership",
    );

    // Invalid ownership value
    try expectNativeErr(
        allocator,
        "export declare ref Connection {\n    ownership: shared\n}\n",
        .contract,
        "ref ownership must be owned or borrowed",
    );

    // owned missing dispose
    try expectNativeErr(
        allocator,
        "export declare ref Connection {\n    ownership: owned\n}\n",
        .contract,
        "owned ref declaration requires dispose",
    );

    // borrowed specifying dispose
    try expectNativeErr(
        allocator,
        "export declare ref Window {\n    ownership: borrowed,\n    dispose: close\n}\n",
        .contract,
        "borrowed ref declaration cannot specify dispose",
    );

    // Invalid sync
    try expectNativeErr(
        allocator,
        "export declare ref Window {\n    ownership: borrowed,\n    sync: yes\n}\n",
        .syntax,
        "ref sync must be true or false",
    );

    // Duplicate field
    try expectNativeErr(
        allocator,
        "export declare ref Window {\n    ownership: borrowed,\n    ownership: borrowed\n}\n",
        .syntax,
        "duplicate ownership field in ref declaration",
    );

    // Unknown field
    try expectNativeErr(
        allocator,
        "export declare ref Window {\n    ownership: borrowed,\n    extra: true\n}\n",
        .syntax,
        "unknown field in ref declaration",
    );

    // Non-PascalCase ref name
    try expectNativeErr(
        allocator,
        "export declare ref connection {\n    ownership: borrowed\n}\n",
        .naming,
        "PascalCase",
    );

    // Missing dispose function
    try expectNativeErr(
        allocator,
        "export declare ref Connection {\n    ownership: owned,\n    dispose: close\n}\n",
        .contract,
        "ref dispose function must be declared as a top-level native function",
    );

    // Capability method instead of top-level dispose function
    try expectNativeErr(
        allocator,
        \\export declare ref Connection {
        \\    ownership: owned,
        \\    dispose: close
        \\}
        \\export declare capability Db {
        \\    close(conn: Connection): void
        \\}
        \\
    ,
        .contract,
        "ref dispose function must be declared as a top-level native function",
    );

    // Wrong parameter count/type on dispose
    try expectNativeErr(
        allocator,
        \\export declare ref Connection {
        \\    ownership: owned,
        \\    dispose: close
        \\}
        \\export declare function close(conn: Connection, force: bool): void
        \\
    ,
        .contract,
        "ref dispose function must accept exactly one parameter of the ref type",
    );

    // Non-void dispose
    try expectNativeErr(
        allocator,
        \\export declare ref Connection {
        \\    ownership: owned,
        \\    dispose: close
        \\}
        \\export declare function close(conn: Connection): bool
        \\
    ,
        .contract,
        "ref dispose function must return void",
    );

    // Throwing dispose
    try expectNativeErr(
        allocator,
        \\export declare ref Connection {
        \\    ownership: owned,
        \\    dispose: close
        \\}
        \\export declare function close(conn: Connection): void throws { CloseFailed }
        \\
    ,
        .contract,
        "ref dispose function cannot throw",
    );

    // io-requiring dispose
    try expectNativeErr(
        allocator,
        \\export declare ref Connection {
        \\    ownership: owned,
        \\    dispose: close
        \\}
        \\export declare function close(io, conn: Connection): void
        \\
    ,
        .contract,
        "ref dispose function cannot require io or process",
    );

    // Returning borrowed ref without a host ref input still rejected
    try expectNativeErr(
        allocator,
        \\export declare ref Window {
        \\    ownership: borrowed
        \\}
        \\export declare function openWindow(): Window
        \\
    ,
        .ownership,
        "native reference results require a host reference input",
    );
}

test "S3a ref handles cannot be stored in State slices or adapters" {
    const allocator = std.testing.allocator;

    const slice_state_zx =
        \\import { createState } from "std:state"
        \\import type { Window } from "zig:ui"
        \\
        \\export type Holder = {
        \\    win: Window?
        \\}
        \\
        \\const initial: Holder = {
        \\    win: null
        \\}
        \\
        \\export default createState({
        \\    name: "holder",
        \\    initialState: initial
        \\})
        \\
    ;

    const read_zx =
        \\import { useSelector } from "std:state"
        \\
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const present = useSelector(state => state.holder.win.is_not_null)
        \\
        \\    return present
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={void} out={bool} />
        \\    <State from="./holder.state" as="holder" />
        \\    <Call fn="read" in={{}} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    const ui_d_zx =
        \\export declare ref Window {
        \\    ownership: borrowed
        \\}
        \\
        \\export declare function ping(win: Window): bool
        \\
    ;

    try expectRxErrWithNative(
        allocator,
        main_rx,
        &.{
            .{ .path = "holder.state.zx", .source = slice_state_zx },
            .{ .path = "read.zx", .source = read_zx },
        },
        &.{.{
            .specifier = "zig:ui",
            .path = "ui.d.zx",
            .source = ui_d_zx,
            .module = "ui",
        }},
        "ownership",
        "ref handles cannot be stored in State",
    );

    const adapter_state_zx =
        \\import { createAdapter, createState } from "std:state"
        \\import type { Window } from "zig:ui"
        \\
        \\export type Item = {
        \\    id: string,
        \\    win: Window
        \\}
        \\
        \\const adapter = createAdapter<Item>()
        \\
        \\export default createState({
        \\    name: "items",
        \\    initialState: adapter.getInitialState()
        \\})
        \\
    ;

    const read_adapter_zx =
        \\import { useSelector } from "std:state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return useSelector(state => state.items.ids.length)
        \\}
        \\
    ;

    const main_adapter_rx =
        \\<Module>
        \\    <Args in={void} out={u64} />
        \\    <State from="./items.state" as="items" />
        \\    <Call fn="read" in={{}} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    try expectRxErrWithNative(
        allocator,
        main_adapter_rx,
        &.{
            .{ .path = "items.state.zx", .source = adapter_state_zx },
            .{ .path = "read.zx", .source = read_adapter_zx },
        },
        &.{.{
            .specifier = "zig:ui",
            .path = "ui.d.zx",
            .source = ui_d_zx,
            .module = "ui",
        }},
        "ownership",
        "ref handles cannot be stored in State",
    );
}
