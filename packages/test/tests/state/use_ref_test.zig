const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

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
    \\export declare ref Pool {
    \\    ownership: owned,
    \\    dispose: closePool,
    \\    sync: true
    \\}
    \\
    \\export declare function close(conn: Connection): void
    \\export declare function closePool(pool: Pool): void
    \\export declare function queryCount(conn: Connection, id: u64): u64
    \\export declare function poolCount(pool: Pool, id: u64): u64 concurrent
    \\
    \\export declare capability Db {
    \\    connect(io, url: string): Connection throws { ConnectionRefused }
    \\    openPool(io, url: string): Pool throws { ConnectionRefused }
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

const db_state_zx =
    \\import { createRef, createState } from "std:state"
    \\import { close, closePool } from "zig:db"
    \\import type { Pool } from "zig:db"
    \\import type { Window } from "zig:ui"
    \\
    \\export const counter = createState({
    \\    name: "counter",
    \\    initialState: { count: 0 }
    \\})
    \\
    \\export const db = createRef({
    \\    init: api => api.connect("postgres://localhost/app"),
    \\    dispose: close
    \\})
    \\
    \\export const pool = createRef<Pool>({
    \\    init: api => api.openPool("postgres://localhost/pool"),
    \\    dispose: closePool
    \\})
    \\
    \\export const host_win = createRef<Window>()
    \\
;

fn inferProject(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
) !rx_analysis.module.Result {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    return rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = sources,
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
    main_rx: []const u8,
    sources: []const ProjectSource,
    expected_code: []const u8,
    expected_substr: []const u8,
) !void {
    var res = try inferProject(allocator, main_rx, sources);

    defer res.deinit();

    if (res.value != .diagnostic) {
        std.debug.print("expected rx diagnostic '{s}', but succeeded\n", .{expected_code});

        return error.TestExpectedDiagnostic;
    }

    if (!std.mem.eql(u8, expected_code, res.value.diagnostic.code)) {
        std.debug.print(
            "expected rx code '{s}', got '{s}': {s}\n",
            .{ expected_code, res.value.diagnostic.code, res.value.diagnostic.message },
        );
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

test "S3b-2a app-level useRef lowers owned/borrowed/sync refs and enforces capability" {
    const allocator = std.testing.allocator;

    const main_ok_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./db.state" as="db" />
        \\    <Call fn="use_conn" in={$in} />
        \\    <Call fn="use_destructured" in={$ctx.use_conn} />
        \\    <Call fn="use_win" in={$ctx.use_destructured} />
        \\    <Call fn="use_state_and_ref" in={$ctx.use_win} />
        \\    <Return value={$ctx.use_state_and_ref} />
        \\</Module>
    ;

    const use_conn_zx =
        \\import { useRef } from "std:state"
        \\import { queryCount } from "zig:db"
        \\
        \\import { db } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const conn = useRef(db)
        \\
        \\    return queryCount(conn.current, in)
        \\}
        \\
    ;

    const use_destructured_zx =
        \\import { useRef } from "std:state"
        \\import { poolCount } from "zig:db"
        \\
        \\import { pool } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const { current } = useRef(pool)
        \\
        \\    return poolCount(current, in)
        \\}
        \\
    ;

    const use_win_zx =
        \\import { useRef } from "std:state"
        \\import { ping } from "zig:ui"
        \\
        \\import { host_win } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const win = useRef(host_win)
        \\
        \\    return ping(win.current) ? in + 1 : in
        \\}
        \\
    ;

    const use_state_and_ref_zx =
        \\import { useRef, useState } from "std:state"
        \\import { queryCount } from "zig:db"
        \\
        \\import { counter, db } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [state_val, set_state] = useState(counter)
        \\
        \\    const conn = useRef(db)
        \\    const next = queryCount(conn.current, state_val.count + in)
        \\
        \\    set_state(draft => {
        \\        draft.count = next
        \\    })
        \\
        \\    return next
        \\}
        \\
    ;

    var res = try inferProject(allocator, main_ok_rx, &.{
        .{ .path = "db.state.zx", .source = db_state_zx },
        .{ .path = "use_conn.zx", .source = use_conn_zx },
        .{ .path = "use_destructured.zx", .source = use_destructured_zx },
        .{ .path = "use_win.zx", .source = use_win_zx },
        .{ .path = "use_state_and_ref.zx", .source = use_state_and_ref_zx },
    });

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print(
            "unexpected useRef diagnostic ({s}): {s}\n",
            .{ res.value.diagnostic.code, res.value.diagnostic.message },
        );
    }

    if (res.value == .diagnostic) {
        std.debug.print("S3b-2b codegen unexpected diag ({s}): {s}\n", .{ res.value.diagnostic.code, res.value.diagnostic.message });
    }

    try std.testing.expect(res.value == .contract);

    const def = res.value.contract.store_definitions[0];

    try std.testing.expect(!def.refs[0].sync);
    try std.testing.expect(def.refs[1].sync);
    try std.testing.expect(!def.refs[2].sync);
    try std.testing.expectEqualStrings("$ref.db.state.zx:db", def.refs[0].identity);

    const fns = res.value.contract.program.functions;
    var found_ref_slot = false;

    for (fns.stores) |st| {
        for (st.paths, st.readable, st.writable) |p, r, w| {
            if (std.mem.eql(u8, p, "$ref.db.state.zx:db")) {
                found_ref_slot = true;

                try std.testing.expect(r);
                try std.testing.expect(w);
            } else if (std.mem.eql(u8, p, "$ref.db.state.zx:pool")) {
                try std.testing.expect(r);
                try std.testing.expect(!w);
            }
        }
    }

    try std.testing.expect(found_ref_slot);

    // Parallel with sync: true Pool succeeds
    const parallel_sync_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./db.state" as="db" />
        \\    <Parallel>
        \\        <Call fn="use_destructured" in={$in} />
        \\        <Call fn="use_destructured_b" in={$in} />
        \\    </Parallel>
        \\    <Return value={$ctx.use_destructured + $ctx.use_destructured_b} />
        \\</Module>
    ;

    var par_res = try inferProject(allocator, parallel_sync_rx, &.{
        .{ .path = "db.state.zx", .source = db_state_zx },
        .{ .path = "use_destructured.zx", .source = use_destructured_zx },
        .{ .path = "use_destructured_b.zx", .source = use_destructured_zx },
    });

    defer par_res.deinit();

    if (par_res.value == .diagnostic) {
        std.debug.print(
            "unexpected parallel sync useRef diagnostic ({s}): {s}\n",
            .{ par_res.value.diagnostic.code, par_res.value.diagnostic.message },
        );
    }

    try std.testing.expect(par_res.value == .contract);
}

test "S3b-2a rejects unsafe Parallel, missing State, reassignment, nested call, bare ref, and dispose mismatch" {
    const allocator = std.testing.allocator;

    const use_conn_zx =
        \\import { useRef } from "std:state"
        \\import { queryCount } from "zig:db"
        \\
        \\import { db } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const conn = useRef(db)
        \\
        \\    return queryCount(conn.current, in)
        \\}
    ;

    // 1. sync: false ref rejected inside <Parallel>
    try expectInferErr(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./db.state" as="db" />
        \\    <Parallel>
        \\        <Call fn="use_conn" in={$in} />
        \\    </Parallel>
        \\    <Return value={$ctx.use_conn} />
        \\</Module>
    ,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{ .path = "use_conn.zx", .source = use_conn_zx },
        },
        "unsupported",
        "Parallel branches require pure or concurrent functions without writable State capabilities",
    );

    // 1b. sync: false ref function cannot declare concurrent in .d.zx
    var parsed_bad_main = try rx.parseXml(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="noop" in={$in} />
        \\    <Return value={$ctx.noop} />
        \\</Module>
        ,
    );

    defer parsed_bad_main.deinit();

    const unsync_concurrent_d_zx =
        \\export declare ref Connection {
        \\    ownership: owned,
        \\    dispose: close,
        \\    sync: false
        \\}
        \\export declare function close(conn: Connection): void
        \\export declare function badQuery(conn: Connection): u64 concurrent
    ;

    var bad_native = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_bad_main.value.node }},
        .sources = &.{.{
            .path = "noop.zx",
            .source =
            \\import { badQuery } from "zig:bad_db"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in
            \\}
            ,
        }},
        .project = .{
            .entry = "",
            .native_interfaces = &.{.{
                .specifier = "zig:bad_db",
                .path = "bad_db.d.zx",
                .source = unsync_concurrent_d_zx,
                .module = "bad_db",
            }},
        },
    });

    defer bad_native.deinit();

    try std.testing.expect(bad_native.value == .diagnostic);
    try std.testing.expectEqualStrings("capability", bad_native.value.diagnostic.code);

    try std.testing.expect(
        std.mem.indexOf(u8, bad_native.value.diagnostic.message, "host reference accessors cannot declare concurrency") != null,
    );

    // 2. Missing <State> capability boundary in RX module
    try expectInferErr(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="use_conn" in={$in} />
        \\    <Return value={$ctx.use_conn} />
        \\</Module>
    ,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{ .path = "use_conn.zx", .source = use_conn_zx },
        },
        "capability",
        "State slice used by callee is not declared by <State> in this module",
    );

    const simple_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./db.state" as="db" />
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
    ;

    // 3. Reassigning conn.current (both inside loop state update and top-level)
    try expectInferErr(
        allocator,
        simple_rx,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { useRef } from "std:state"
                \\import { queryCount } from "zig:db"
                \\
                \\import { db } from "./db.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const conn = useRef(db)
                \\
                \\    return loop({
                \\        pos: 0
                \\    }, {
                \\        while: c => c.pos < 1,
                \\        next: c => {
                \\            conn.current = conn.current
                \\            c.pos += 1
                \\        },
                \\        return: c => queryCount(conn.current, in + c.pos)
                \\    })
                \\}
                ,
            },
        },
        "contract",
        "Cannot reassign '.current' on an app-level createRef handle",
    );

    try expectInferErr(
        allocator,
        simple_rx,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { useRef } from "std:state"
                \\import { queryCount } from "zig:db"
                \\
                \\import { db } from "./db.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const conn = useRef(db)
                \\
                \\    conn.current = conn.current
                \\
                \\    return queryCount(conn.current, in)
                \\}
                ,
            },
        },
        "contract",
        "Cannot reassign '.current' on an app-level createRef handle",
    );

    // 4. Non-top-level useRef
    try expectInferErr(
        allocator,
        simple_rx,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { useRef } from "std:state"
                \\import { queryCount } from "zig:db"
                \\
                \\import { db } from "./db.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    if (in > 0) {
                \\        const conn = useRef(db)
                \\
                \\        return queryCount(conn.current, in)
                \\    }
                \\
                \\    return 0
                \\}
                ,
            },
        },
        "contract",
        "useRef must be called at the top level of the function",
    );

    // 5. Bare ref value / call
    try expectInferErr(
        allocator,
        simple_rx,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { db } from "./db.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const x = db
                \\
                \\    return in
                \\}
                ,
            },
        },
        "contract",
        "Ref definition cannot be used directly as a value; access it via useRef",
    );

    try expectInferErr(
        allocator,
        simple_rx,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { db } from "./db.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    return db(in)
                \\}
                ,
            },
        },
        "contract",
        "Ref definition cannot be called directly; access it via useRef",
    );

    // 6. Wrong ref type argument vs dispose signature
    try expectInferErr(
        allocator,
        simple_rx,
        &.{
            .{
                .path = "db.state.zx",
                .source =
                \\import { createRef } from "std:state"
                \\import { close } from "zig:db"
                \\import type { Pool } from "zig:db"
                \\export const bad_ref = createRef<Pool>({
                \\    init: api => api.openPool("postgres://localhost/p"),
                \\    dispose: close
                \\})
                ,
            },
            .{
                .path = "bad.zx",
                .source =
                \\import { useRef } from "std:state"
                \\
                \\import { bad_ref } from "./db.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const p = useRef(bad_ref)
                \\
                \\    return in
                \\}
                ,
            },
        },
        "contract",
        "createRef dispose parameter type does not match ref type argument",
    );

    // 7. Invalid useRef argument count / non-ref target
    try expectInferErr(
        allocator,
        simple_rx,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { useRef } from "std:state"
                \\
                \\import { counter } from "./db.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const bad_handle = useRef(counter)
                \\
                \\    return in
                \\}
                ,
            },
        },
        "contract",
        "useRef target must be an imported createRef definition",
    );

    try expectInferErr(
        allocator,
        simple_rx,
        &.{
            .{ .path = "db.state.zx", .source = db_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { useRef } from "std:state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const bad_handle = useRef()
                \\
                \\    return in
                \\}
                ,
            },
        },
        "contract",
        "useRef requires an imported createRef definition or an explicit scalar, enum, or ref type argument, e.g. useRef<u64>(0)",
    );
}

fn inferRefState(allocator: std.mem.Allocator) !struct { rx_analysis.module.Result, compiler.AnalysisResult } {
    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./db.state" as="db" />
        \\    <Call fn="use_all" in={$in} />
        \\    <Return value={$ctx.use_all} />
        \\</Module>
    ;

    const use_all_zx =
        \\import { useRef, useState } from "std:state"
        \\import { poolCount, queryCount } from "zig:db"
        \\import { ping } from "zig:ui"
        \\
        \\import { counter, db, host_win, pool } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [state_val, set_state] = useState(counter)
        \\
        \\    const conn = useRef(db)
        \\    const p = useRef(pool)
        \\    const win = useRef(host_win)
        \\    const next = queryCount(conn.current, state_val.count + in) + poolCount(p.current, in)
        \\
        \\    set_state(draft => {
        \\        draft.count = next
        \\    })
        \\
        \\    return ping(win.current) ? next + 1 : next
        \\}
    ;

    var res = try inferProject(allocator, main_rx, &.{
        .{ .path = "db.state.zx", .source = db_state_zx },
        .{ .path = "use_all.zx", .source = use_all_zx },
    });

    errdefer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print("S3b-2b codegen unexpected diag ({s}): {s}\n", .{ res.value.diagnostic.code, res.value.diagnostic.message });
    }

    try std.testing.expect(res.value == .contract);

    return .{ res, .{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = res.value.contract.program },
        .nominal_types = res.value.contract.nominal_types,
    } };
}

test "split State keeps owned ref IO capability and prunes unreachable ABI types" {
    const allocator = std.testing.allocator;
    var res, var analyzed = try inferRefState(allocator);

    defer res.deinit();
    defer analyzed.deinit();

    const contract = &res.value.contract;
    const scratch = analyzed.arena.allocator();
    const marker = "unreachable_state_dead_marker";
    var types: compiler.ir.TypeStorage = .{};

    try types.appendDelta(scratch, contract.program.types);
    try types.append(scratch, .{ .object = .{ .names = &.{marker}, .types = &.{@backingInt(contract.program.input_type)}, .len = 1 } });

    analyzed.value.ir.types = types.view();

    const initializers = try rx_analysis.store.collectInitializers(scratch, contract.store_definitions, &contract.program, &.{});
    const patched = try scratch.dupe(@TypeOf(initializers[0]), initializers);
    const programs = try scratch.alloc(compiler.ir.Program, patched.len);

    for (patched, programs) |*init, *program| {
        program.* = init.program.*;
        program.types = types.view();
        init.program = program;
    }

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    try std.testing.expect(std.mem.indexOf(u8, bundle.types, marker) == null);
    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = patched });
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, marker) == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "#capability") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "count") != null);

    for (bundle.store_initializers) |init| {
        if (init.ref_kind == 1 and init.init_io and init.dispose_module.len != 0) break;
    } else return error.MissingOwnedIoInitializer;
}

test "S3b-2b codegen emits Refs, init, ensureRef, disposeRefs, readRefSlot, ref_sync_lock, and requires_io" {
    const allocator = std.testing.allocator;
    var res, var analyzed = try inferRefState(allocator);

    defer res.deinit();
    defer analyzed.deinit();

    const contract = &res.value.contract;
    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(allocator, contract.store_definitions, &contract.program, &.{});

    defer allocator.free(initializers);

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    var state_src: ?[]const u8 = null;
    var dispose_count: usize = 0;

    for (bundle.modules) |mod| {
        if (std.mem.eql(u8, mod.name, "zxc_state")) state_src = mod.source;
        if (std.mem.startsWith(u8, mod.name, "ini_") and std.mem.indexOf(u8, mod.source, "fn execute(") != null) dispose_count += 1;
    }

    const src = state_src orelse return error.MissingState;

    for ([_][]const u8{
        "pub const Refs = struct",
        "pub fn init(",
        "fn ensureRef_",
        "fn disposeRefs(",
        "const dispose_",
        "pub fn readRefSlot(",
        "ref_sync_lock",
        "pub const requires_io = true",
    }) |needle| {
        if (std.mem.indexOf(u8, src, needle) == null) {
            std.debug.print("missing '{s}' in generated zxc_state.zig:\n{s}\n", .{ needle, src });

            return error.MissingRefRuntimeSymbol;
        }
    }

    try std.testing.expect(dispose_count >= 4);
}

test "S3b-2c local atomic useRef<T>: scalar/enum, conditional/loop/lambda, per-Call sites, and Parallel" {
    const allocator = std.testing.allocator;

    const types_zx =
        \\export enum Mode {
        \\    Idle,
        \\    Active
        \\}
        \\
    ;

    const counter_zx =
        \\import { useRef } from "std:state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const hits = useRef<u64>(10)
        \\    const next = hits.current + in
        \\
        \\    hits.current = next
        \\
        \\    return hits.current
        \\}
    ;

    const modes_zx =
        \\import { useRef } from "std:state"
        \\
        \\import { Mode } from "./types"
        \\
        \\export type Input = bool
        \\
        \\export type Output = {
        \\    flag: bool,
        \\    mode: Mode
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const flag = useRef<bool>(false)
        \\    const mode = useRef<Mode>(Mode.Idle)
        \\
        \\    if (in) {
        \\        flag.current = true
        \\        mode.current = Mode.Active
        \\    } else {
        \\        switch (mode.current) {
        \\            case Mode.Active: mode.current = Mode.Idle
        \\            default: flag.current = false
        \\        }
        \\    }
        \\
        \\    return {
        \\        flag: flag.current,
        \\        mode: mode.current
        \\    }
        \\}
    ;

    const loop_and_state_zx =
        \\import { useRef, useState } from "std:state"
        \\
        \\import { counter } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [st, set_st] = useState(counter)
        \\
        \\    const hits = useRef<u64>(0)
        \\
        \\    hits.current = hits.current + in
        \\
        \\    const total = loop({
        \\        pos: 0,
        \\        acc: st.count
        \\    }, {
        \\        while: c => c.pos < 2,
        \\        next: c => {
        \\            c.acc += hits.current
        \\            c.pos += 1
        \\        },
        \\        return: c => c.acc
        \\    })
        \\
        \\    set_st(draft => {
        \\        draft.count = hits.current + total
        \\    })
        \\
        \\    return total
        \\}
    ;

    // 1. Two Call sites in zero-State RX app + Parallel zero-conflict branches
    const zero_state_rx =
        \\<Module>
        \\    <Args in={u64} out={{ a: u64, b: u64, flag: bool, mode: u8 }} />
        \\    <Parallel>
        \\        <Task name="first">
        \\            <Call fn="counter" in={$in} />
        \\            <Return value={$ctx.counter} />
        \\        </Task>
        \\        <Task name="second">
        \\            <Call fn="counter" in={$in + 1} />
        \\            <Return value={$ctx.counter} />
        \\        </Task>
        \\    </Parallel>
        \\    <Call fn="modes" in={true} />
        \\    <Return value={{ a: $ctx.task.first, b: $ctx.task.second, flag: $ctx.modes.flag, mode: 0 }} />
        \\</Module>
    ;

    var res = try inferProject(allocator, zero_state_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.zx", .source = counter_zx },
        .{ .path = "modes.zx", .source = modes_zx },
    });

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print("S3b-2c unexpected diag ({s}): {s}\n", .{ res.value.diagnostic.code, res.value.diagnostic.message });
    }

    try std.testing.expect(res.value == .contract);

    const contract = res.value.contract;

    try std.testing.expectEqual(@as(usize, 1), contract.store_definitions.len);
    try std.testing.expectEqual(@as(usize, 0), contract.store_definitions[0].objects.len);

    const initializers = try rx_analysis.store.collectInitializers(allocator, contract.store_definitions, &contract.program, &.{});

    defer allocator.free(initializers);

    var lref_count: usize = 0;

    for (initializers) |ini| if (std.mem.startsWith(u8, ini.identity, "$lref.")) {
        try std.testing.expectEqual(@as(u8, 3), ini.ref_kind);

        lref_count += 1;
    };

    try std.testing.expectEqual(@as(usize, 4), lref_count);

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    var state_src: ?[]const u8 = null;

    for (bundle.modules) |mod| if (std.mem.eql(u8, mod.name, "zxc_state")) {
        state_src = mod.source;
    };

    const src = state_src orelse return error.MissingState;

    for ([_][]const u8{
        "std.atomic.Value(",
        "pub fn atomicRefSlot(",
    }) |needle| {
        if (std.mem.indexOf(u8, src, needle) == null) {
            std.debug.print("missing '{s}' in generated zxc_state.zig:\n{s}\n", .{ needle, src });

            return error.MissingAtomicRefSymbol;
        }
    }

    // 2. Loop & lambda read alongside useState
    const mixed_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./db.state" as="db" />
        \\    <Call fn="loop_state" in={$in} />
        \\    <Return value={$ctx.loop_state} />
        \\</Module>
    ;

    var res2 = try inferProject(allocator, mixed_rx, &.{
        .{ .path = "db.state.zx", .source = db_state_zx },
        .{ .path = "loop_state.zx", .source = loop_and_state_zx },
    });

    defer res2.deinit();

    if (res2.value == .diagnostic) {
        std.debug.print("S3b-2c loop_state diag ({s}): {s}\n", .{ res2.value.diagnostic.code, res2.value.diagnostic.message });
    }

    try std.testing.expect(res2.value == .contract);
}

test "S3b-2c local atomic useRef<T>: invalid usage diagnostics" {
    const allocator = std.testing.allocator;

    const simple_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="./db.state" as="db" />
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
    ;

    const bare_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
    ;

    const err_cases = [_]struct {
        rx: []const u8,
        bad_zx: []const u8,
        code: []const u8,
        needle: []const u8,
    }{
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const h = useRef(0)
            \\
            \\    return in
            \\}
            ,
            .code = "contract",
            .needle = "useRef requires an imported createRef definition or an explicit scalar, enum, or ref type argument, e.g. useRef<u64>(0)",
        },
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const xs = useRef<u64[]>([])
            \\
            \\    return in
            \\}
            ,
            .code = "contract",
            .needle = "Local useRef<T> only supports scalar, enum, or ref types; use State for composite data",
        },
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const s = useRef<string>("")
            \\
            \\    return in
            \\}
            ,
            .code = "contract",
            .needle = "Local useRef<T> does not support void or string; use State for strings or composite data",
        },
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Pair = { x: u64 }
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const p = useRef<Pair>({ x: 0 })
            \\
            \\    return p.current.x + in
            \\}
            ,
            .code = "contract",
            .needle = "Local useRef<T> only supports pure scalar, enum, or ref initializers",
        },
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const { current } = useRef<u64>(0)
            \\
            \\    return current + in
            \\}
            ,
            .code = "contract",
            .needle = "Local useRef<T>(initial) must be bound to a const identifier, e.g. const ref = useRef<u64>(0)",
        },
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    if (in > 0) {
            \\        const r = useRef<u64>(0)
            \\
            \\        return r.current
            \\    }
            \\
            \\    return 0
            \\}
            ,
            .code = "contract",
            .needle = "useRef must be called at the top level of the function",
        },
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const r = useRef<u64>(0)
            \\
            \\    return r
            \\}
            ,
            .code = "contract",
            .needle = "Local useRef handle cannot escape; access it only via '.current'",
        },
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const r = useRef<u64>(0)
            \\
            \\    return r.other
            \\}
            ,
            .code = "contract",
            .needle = "Local useRef only exposes '.current'",
        },
        .{
            .rx = bare_rx,
            .bad_zx =
            \\import { useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const r = useRef<u64>(0)
            \\
            \\    return loop({ pos: 0 }, {
            \\        while: c => c.pos < 1,
            \\        next: c => {
            \\            r.current = c.pos
            \\            c.pos += 1
            \\        },
            \\        return: c => r.current + in + c.pos
            \\    })
            \\}
            ,
            .code = "capability",
            .needle = "Local useRef '.current' cannot be assigned inside a lambda or loop callback",
        },
        .{
            .rx = simple_rx,
            .bad_zx =
            \\import { useRef, useState } from "std:state"
            \\
            \\import { counter } from "./db.state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [st, set_st] = useState(counter)
            \\
            \\    const r = useRef<u64>(0)
            \\
            \\    set_st(draft => {
            \\        r.current = in
            \\        draft.count += in
            \\    })
            \\
            \\    return st.count
            \\}
            ,
            .code = "capability",
            .needle = "Local useRef '.current' cannot be assigned inside a lambda or loop callback",
        },
    };

    for (err_cases) |tc| {
        try expectInferErr(
            allocator,
            tc.rx,
            &.{
                .{ .path = "db.state.zx", .source = db_state_zx },
                .{ .path = "bad.zx", .source = tc.bad_zx },
            },
            tc.code,
            tc.needle,
        );
    }
}
