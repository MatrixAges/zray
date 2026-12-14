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
        "Parallel branches require pure or concurrent functions without writable Store capabilities",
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
        "syntax",
        "",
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
        "useRef expects one imported createRef argument",
    );
}

test "S3b-2b codegen emits Refs, init, ensureRef, disposeRefs, readRefSlot, ref_sync_lock, and requires_io" {
    const allocator = std.testing.allocator;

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

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print("S3b-2b codegen unexpected diag ({s}): {s}\n", .{ res.value.diagnostic.code, res.value.diagnostic.message });
    }

    try std.testing.expect(res.value == .contract);

    const contract = res.value.contract;

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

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
