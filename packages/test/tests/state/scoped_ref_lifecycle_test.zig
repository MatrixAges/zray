const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const stream_d_zx =
    \\export enum Error {
    \\    IoFailure
    \\}
    \\
    \\export declare ref Stream {
    \\    ownership: owned,
    \\    dispose: closeStream,
    \\    sync: false
    \\}
    \\
    \\export declare ref SharedPool {
    \\    ownership: owned,
    \\    dispose: closePool,
    \\    sync: true
    \\}
    \\
    \\export declare ref ViewHandle {
    \\    ownership: borrowed
    \\}
    \\
    \\export declare function openStream(id: u64): Stream
    \\export declare function tryOpenStream(id: u64, fail: bool): Stream throws { IoFailure }
    \\export declare function closeStream(s: Stream): void
    \\export declare function readStream(s: Stream): u64
    \\export declare function openPool(id: u64): SharedPool
    \\export declare function closePool(p: SharedPool): void
    \\export declare function readPool(p: SharedPool, x: u64): u64 concurrent
    \\export declare function readView(v: ViewHandle): u64
    \\
;

const native_ifaces = [_]compiler.project.NativeInterface{.{
    .specifier = "zig:stream",
    .path = "stream.d.zx",
    .source = stream_d_zx,
    .module = "stream",
}};

fn compileZxAndEmit(
    allocator: std.mem.Allocator,
    source: []const u8,
) !compiler.zig.ModuleBundle {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{
            .entry = "main.zx",
            .root_dir = "/project",
            .native_interfaces = &native_ifaces,
        },
    );

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected ZX diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();

        std.debug.print(
            "unexpected validateIr diagnostic ({s}): {s}\n",
            .{ @tagName(issue.code), issue.message },
        );

        return error.TestInvalidIr;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    for (result.public_functions) |item| {
        if (item.id) |fn_id| try exported.append(allocator, fn_id);
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(
        allocator,
        allocator,
        result.value.ir,
        exported.items,
    );

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    if (conflicts.len != 0) {
        for (conflicts) |c| {
            std.debug.print(
                "unexpected ownership conflict: kind={s} reason={s} target={s}\n",
                .{ @tagName(c.kind), @tagName(c.reason), c.target_name },
            );
        }

        return error.TestUnexpectedOwnershipConflict;
    }

    var bundle = try compiler.zig.emitModules(allocator, &result);

    errdefer bundle.deinit();

    try expectValidZigAst(allocator, bundle.types);
    try expectValidZigAst(allocator, bundle.entry.source);

    for (bundle.modules) |mod| {
        try expectValidZigAst(allocator, mod.source);
    }

    return bundle;
}

fn expectValidZigAst(allocator: std.mem.Allocator, code: []const u8) !void {
    const zcode = try allocator.allocSentinel(u8, code.len, 0);

    defer allocator.free(zcode);
    @memcpy(zcode, code);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }
}

fn expectZxRejected(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected_substr: ?[]const u8,
) !void {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{
            .entry = "main.zx",
            .root_dir = "/project",
            .native_interfaces = &native_ifaces,
        },
    );

    defer result.deinit();

    if (result.value == .diagnostic) {
        if (expected_substr) |sub| {
            if (std.mem.indexOf(u8, result.value.diagnostic.message, sub) == null) {
                std.debug.print(
                    "expected substr '{s}', got ({s}): '{s}'\n",
                    .{ sub, @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
                );

                return error.TestExpectedDiagnosticMessage;
            }
        }

        return;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();

        if (expected_substr) |sub| {
            if (std.mem.indexOf(u8, issue.message, sub) == null) {
                std.debug.print("expected validateIr substr '{s}', got '{s}'\n", .{ sub, issue.message });

                return error.TestExpectedDiagnosticMessage;
            }
        }

        return;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    for (result.public_functions) |item| {
        if (item.id) |fn_id| try exported.append(allocator, fn_id);
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(
        allocator,
        allocator,
        result.value.ir,
        exported.items,
    );

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    if (conflicts.len != 0) {
        if (expected_substr == null) return;
    }

    std.debug.print("expected rejection for ZX program, but succeeded:\n{s}\n", .{source});

    return error.TestExpectedRejection;
}

test "SR-1 owned ref emits mutable pointer ABI, deterministic defer, move guard, overwrite cleanup, and parallelMap sync" {
    const allocator = std.testing.allocator;

    const ok_zx =
        \\import {
        \\    closePool,
        \\    closeStream,
        \\    openPool,
        \\    openStream,
        \\    readPool,
        \\    readStream,
        \\    readView,
        \\    tryOpenStream
        \\} from "zig:stream"
        \\
        \\import type { SharedPool, Stream, ViewHandle } from "zig:stream"
        \\
        \\export type Holder = { first: Stream, second?: Stream }
        \\
        \\export type Input = { ids: u64[], view: ViewHandle }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a = openStream(1)
        \\    const b = openStream(2)
        \\    const base = readStream(a) + readStream(b) + readView(in.view)
        \\
        \\    closeStream(b)
        \\
        \\    const first_slot = openStream(3)
        \\
        \\    mut cur = first_slot
        \\
        \\    cur = openStream(4)
        \\
        \\    const after_mut = readStream(first_slot)
        \\    const holder: Holder = { first: openStream(5), second: openStream(6) }
        \\    const holder_sum = readStream(holder.first)
        \\
        \\    const loop_sum = loop({ i: 0, acc: 0, live: openStream(10) }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            const per_iter = openStream(20 + s.i)
        \\
        \\            s.acc += readStream(per_iter) + readStream(s.live)
        \\            s.live = openStream(30 + s.i)
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc + readStream(s.live)
        \\    })
        \\
        \\    const transferred = try! makeFactory(false)
        \\    const fac_val = readStream(transferred)
        \\    const pool: SharedPool = openPool(99)
        \\    const mapped = in.ids.parallelMap(x => readPool(pool, x))
        \\
        \\    closePool(pool)
        \\
        \\    return base + after_mut + holder_sum + loop_sum + fac_val + mapped.length
        \\}
        \\
        \\function makeFactory(fail: bool): Stream {
        \\    const created = tryOpenStream(77, fail)
        \\
        \\    return created
        \\}
        \\
    ;

    var bundle = try compileZxAndEmit(allocator, ok_zx);

    defer bundle.deinit();

    // Owned ref lowers to mutable pointer (*typ_...), borrowed ref to *const typ_....
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "*typ_") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "*const typ_") != null);

    var saw_defer_close = false;
    var saw_live_guard = false;
    const all_entry = bundle.entry.source;

    if (std.mem.indexOf(u8, all_entry, "closeStream") != null and std.mem.indexOf(u8, all_entry, "defer") != null) {
        saw_defer_close = true;
    }

    if (std.mem.indexOf(u8, all_entry, "__zx_ref_live_") != null) {
        saw_live_guard = true;
    }

    for (bundle.modules) |mod| {
        if (std.mem.indexOf(u8, mod.source, "closeStream") != null and std.mem.indexOf(u8, mod.source, "defer") != null) {
            saw_defer_close = true;
        }

        if (std.mem.indexOf(u8, mod.source, "__zx_ref_live_") != null) {
            saw_live_guard = true;
        }
    }

    try std.testing.expect(saw_defer_close);
    try std.testing.expect(saw_live_guard);
}

test "SR-1 compile-time rejects use-after-dispose, double-dispose, copy, moving borrowed in, and non-sync parallelMap" {
    const allocator = std.testing.allocator;

    // 1. Use-after-dispose
    try expectZxRejected(
        allocator,
        \\import { closeStream, openStream, readStream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s = openStream(in)
        \\
        \\    closeStream(s)
        \\
        \\    return readStream(s)
        \\}
        \\
    ,
        null,
    );

    // 2. Double-dispose
    try expectZxRejected(
        allocator,
        \\import { closeStream, openStream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s = openStream(in)
        \\
        \\    closeStream(s)
        \\    closeStream(s)
        \\
        \\    return in
        \\}
        \\
    ,
        null,
    );

    // 3. Use-after-move into binding
    try expectZxRejected(
        allocator,
        \\import { openStream, readStream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s1 = openStream(in)
        \\    const s2 = s1
        \\
        \\    return readStream(s1) + readStream(s2)
        \\}
        \\
    ,
        null,
    );

    // 4a. copy(owned_ref)
    try expectZxRejected(
        allocator,
        \\import { openStream, readStream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s = openStream(in)
        \\    const dup = copy(s)
        \\
        \\    return readStream(dup)
        \\}
        \\
    ,
        "cannot be copied",
    );

    // 4b. copy(struct containing owned_ref)
    try expectZxRejected(
        allocator,
        \\import { openStream, readStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Box = { s: Stream, tag: u64 }
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const box: Box = { s: openStream(in), tag: 1 }
        \\    const dup = copy(box)
        \\
        \\    return readStream(dup.s)
        \\}
        \\
    ,
        "cannot be copied",
    );

    // 5a. Disposing borrowed function parameter `in: Stream`
    try expectZxRejected(
        allocator,
        \\import { closeStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = Stream
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    closeStream(in)
        \\
        \\    return 0
        \\}
        \\
    ,
        null,
    );

    // 5b. Returning borrowed function parameter `in: Stream`
    try expectZxRejected(
        allocator,
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = Stream
        \\
        \\export type Output = Stream
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ,
        null,
    );

    // 5c. Assigning borrowed function parameter `in: Stream` into a `mut` slot
    try expectZxRejected(
        allocator,
        \\import { openStream, readStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = Stream
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const slot = openStream(1)
        \\
        \\    mut cur = slot
        \\
        \\    cur = in
        \\
        \\    return readStream(slot)
        \\}
        \\
    ,
        null,
    );

    // 6. Capturing non-sync `owned ref` (`sync: false`) across `parallelMap`
    try expectZxRejected(
        allocator,
        \\import { openStream, readStream } from "zig:stream"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const s = openStream(1)
        \\
        \\    return in.parallelMap(x => readStream(s) + x)
        \\}
        \\
    ,
        "parallelMap",
    );
}

test "SR-1 RX $ctx owned ref bindings emit LIFO defer disposal when unreturned and guard transfer on Return" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="open_one" in={$in} />
        \\
        \\    <Call fn="open_two" in={$in + 1} />
        \\
        \\    <Call fn="combine" in={{ a: $ctx.open_one, b: $ctx.open_two }} />
        \\
        \\    <Return value={$ctx.combine} />
        \\</Module>
    ;

    const open_one_zx =
        \\import { openStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = Stream
        \\
        \\export default function (in: Input): Output {
        \\    return openStream(in)
        \\}
        \\
    ;

    const combine_zx =
        \\import { readStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = { a: Stream, b: Stream }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return readStream(in.a) + readStream(in.b)
        \\}
        \\
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    const sources = [_]ProjectSource{
        .{ .path = "open_one.zx", .source = open_one_zx },
        .{ .path = "open_two.zx", .source = open_one_zx },
        .{ .path = "combine.zx", .source = combine_zx },
    };

    var res = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &sources,
        .project = .{ .entry = "", .native_interfaces = &native_ifaces },
    });

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print(
            "unexpected RX diagnostic ({s}): {s}\n",
            .{ res.value.diagnostic.code, res.value.diagnostic.message },
        );
    }

    try std.testing.expect(res.value == .contract);

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = res.value.contract.program },
        .nominal_types = res.value.contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    try expectValidZigAst(allocator, bundle.types);
    try expectValidZigAst(allocator, bundle.entry.source);

    for (bundle.modules) |mod| {
        try expectValidZigAst(allocator, mod.source);
    }

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "closeStream") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "defer") != null);
}

const sr2_state_zx =
    \\import { createRef, createState } from "std:state"
    \\import {
    \\    closePool,
    \\    closeStream,
    \\    openPool,
    \\    openStream
    \\} from "zig:stream"
    \\
    \\import type { SharedPool, Stream, ViewHandle } from "zig:stream"
    \\
    \\export const counter = createState({
    \\    name: "counter",
    \\    initialState: { hits: 0 },
    \\    reducers: {
    \\        bump: s => {
    \\            s.hits += 1
    \\        }
    \\    }
    \\})
    \\
    \\export const current_tx = createRef<Stream>({
    \\    dispose: closeStream
    \\})
    \\
    \\export const work_dir = createRef({
    \\    init: (id: u64) => openStream(id),
    \\    dispose: closeStream
    \\})
    \\
    \\export const shared_pool = createRef({
    \\    init: (id: u64) => openPool(id),
    \\    dispose: closePool
    \\})
    \\
    \\export const global_stream = createRef({
    \\    init: () => openStream(900),
    \\    dispose: closeStream
    \\})
    \\
    \\export const host_view = createRef<ViewHandle>()
    \\
;

const RxModSpec = struct { path: []const u8, source: []const u8 };
const InferReturn = @typeInfo(@TypeOf(rx_analysis.project.infer)).@"fn".return_type.?;
const InferResult = @typeInfo(InferReturn).error_union.payload;

const InferredProject = struct {
    allocator: std.mem.Allocator,
    parsed_list: []rx.XmlResult,
    modules: []rx.ModuleSource,
    res: InferResult,
    fn deinit(self: *InferredProject) void {
        self.res.deinit();

        for (self.parsed_list) |*p| p.deinit();

        self.allocator.free(self.parsed_list);
        self.allocator.free(self.modules);
    }
};

fn inferRxProject(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const RxModSpec,
    zx_sources: []const ProjectSource,
) !InferredProject {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);
    var parsed_count: usize = 0;

    errdefer {
        for (parsed_list[0..parsed_count]) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var modules = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    errdefer allocator.free(modules);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.source);
        parsed_count += 1;

        if (parsed_list[i].value != .node) return error.TestInvalidRxXml;

        modules[i] = .{ .path = spec.path, .node = parsed_list[i].value.node };
    }

    const res = try rx_analysis.project.infer(allocator, .{
        .entry = entry,
        .modules = modules,
        .sources = zx_sources,
        .project = .{ .entry = "", .native_interfaces = &native_ifaces },
    });

    return .{
        .allocator = allocator,
        .parsed_list = parsed_list,
        .modules = modules,
        .res = res,
    };
}

fn expectRxProjectRejected(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const RxModSpec,
    zx_sources: []const ProjectSource,
    expected_substr: ?[]const u8,
) !void {
    var wrapped = try inferRxProject(allocator, entry, rx_specs, zx_sources);

    defer wrapped.deinit();

    const res = &wrapped.res;

    if (res.value == .diagnostic) {
        if (expected_substr) |sub| {
            if (std.mem.indexOf(u8, res.value.diagnostic.message, sub) == null) {
                std.debug.print(
                    "expected RX substr '{s}', got ({s}): '{s}'\n",
                    .{ sub, res.value.diagnostic.code, res.value.diagnostic.message },
                );

                return error.TestExpectedDiagnosticMessage;
            }
        }

        return;
    }

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = res.value.contract.program },
        .nominal_types = res.value.contract.nominal_types,
    };

    defer analyzed.deinit();

    if (try compiler.validateIr(allocator, analyzed.value.ir)) |issue| {
        defer issue.deinit();

        if (expected_substr == null) return;
        if (std.mem.indexOf(u8, issue.message, expected_substr.?) != null) return;
    }

    std.debug.print("expected RX project rejection, but succeeded!\n", .{});

    return error.TestExpectedRejection;
}

test "SR-2 scoped/parameterized createRef 0B global footprint, nested <Provider ref> monomorphization, Parallel sync/isolation, and TestTier digest" {
    const allocator = std.testing.allocator;

    const begin_tx_zx =
        \\import { openStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = Stream
        \\
        \\export default function (in: Input): Output {
        \\    return openStream(in)
        \\}
        \\
    ;

    const read_both_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { current_tx, work_dir } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const tx = useRef(current_tx)
        \\    const dir = useRef(work_dir)
        \\
        \\    return in + readStream(tx.current) + readStream(dir.current)
        \\}
        \\
    ;

    const read_global_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { global_stream } from "./db.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const g = useRef(global_stream)
        \\
        \\    return readStream(g.current)
        \\}
        \\
    ;

    const read_pool_zx =
        \\import { useRef } from "std:state"
        \\import { readPool } from "zig:stream"
        \\
        \\import { shared_pool } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const p = useRef(shared_pool)
        \\
        \\    return readPool(p.current, in)
        \\}
        \\
    ;

    const read_work_only_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { work_dir } from "./db.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const d = useRef(work_dir)
        \\
        \\    return readStream(d.current)
        \\}
        \\
    ;

    const sub_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="read_both" in={$in} />
        \\
        \\    <Return value={$ctx.read_both} />
        \\</Module>
    ;

    const main_rx_a =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="begin_tx" in={$in} />
        \\
        \\    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
        \\        <Provider ref="./db.state.work_dir" args={$in + 10}>
        \\            <Call module="sub.rx" in={1} />
        \\
        \\            <If on={$in == 99}>
        \\                <Return value={$ctx.sub} />
        \\            </If>
        \\
        \\            <Call fn="read_both" in={$ctx.sub} />
        \\        </Provider>
        \\    </Provider>
        \\
        \\    <Provider ref="./db.state.global_stream">
        \\        <Call fn="read_global" />
        \\    </Provider>
        \\
        \\    <Provider ref="./db.state.shared_pool" args={500}>
        \\        <Parallel>
        \\            <Task name="p1">
        \\                <Provider ref="./db.state.work_dir" args={701}>
        \\                    <Call fn="read_work_only" />
        \\                    <Call fn="read_pool" in={$ctx.read_work_only} />
        \\                    <Return value={$ctx.read_pool} />
        \\                </Provider>
        \\            </Task>
        \\
        \\            <Task name="p2">
        \\                <Provider ref="./db.state.work_dir" args={702}>
        \\                    <Call fn="read_work_only" />
        \\                    <Call fn="read_pool" in={$ctx.read_work_only} />
        \\                    <Return value={$ctx.read_pool} />
        \\                </Provider>
        \\            </Task>
        \\        </Parallel>
        \\    </Provider>
        \\
        \\    <Return value={$ctx.read_both + $ctx.read_global + $ctx.task.p1 + $ctx.task.p2} />
        \\</Module>
    ;

    const zx_sources = [_]ProjectSource{
        .{ .path = "db.state.zx", .source = sr2_state_zx },
        .{ .path = "begin_tx.zx", .source = begin_tx_zx },
        .{ .path = "read_both.zx", .source = read_both_zx },
        .{ .path = "read_global.zx", .source = read_global_zx },
        .{ .path = "read_pool.zx", .source = read_pool_zx },
        .{ .path = "read_work_only.zx", .source = read_work_only_zx },
    };

    var wrapped_a = try inferRxProject(
        allocator,
        "main.rx",
        &.{
            .{ .path = "main.rx", .source = main_rx_a },
            .{ .path = "sub.rx", .source = sub_rx },
        },
        &zx_sources,
    );

    defer wrapped_a.deinit();

    const res_a = &wrapped_a.res;

    if (res_a.value == .diagnostic) {
        std.debug.print(
            "unexpected SR-2 RX diagnostic ({s}): {s}\n",
            .{ res_a.value.diagnostic.code, res_a.value.diagnostic.message },
        );
    }

    try std.testing.expect(res_a.value == .contract);

    // Pure scoped (current_tx), parameterized (work_dir, shared_pool), and locally shadowed (global_stream)
    // must NOT register any global RootCell StoreInitializer (0 bytes global footprint)!
    const inits = try rx_analysis.store.collectLibraryInitializers(
        allocator,
        allocator,
        &res_a.value.contract,
    );

    defer allocator.free(inits);

    try std.testing.expectEqual(@as(usize, 0), inits.len);

    var analyzed_a = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = res_a.value.contract.program },
        .nominal_types = res_a.value.contract.nominal_types,
    };

    defer analyzed_a.deinit();

    var bundle_a = try compiler.zig.emitModules(allocator, &analyzed_a);

    defer bundle_a.deinit();

    try expectValidZigAst(allocator, bundle_a.types);
    try expectValidZigAst(allocator, bundle_a.entry.source);
    for (bundle_a.modules) |mod| try expectValidZigAst(allocator, mod.source);

    // Verify TestTier provider_bindings_digest changes when <Provider ref> args change
    const main_rx_b =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="begin_tx" in={$in} />
        \\
        \\    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
        \\        <Provider ref="./db.state.work_dir" args={$in + 99}>
        \\            <Call module="sub.rx" in={1} />
        \\
        \\            <If on={$in == 99}>
        \\                <Return value={$ctx.sub} />
        \\            </If>
        \\
        \\            <Call fn="read_both" in={$ctx.sub} />
        \\        </Provider>
        \\    </Provider>
        \\
        \\    <Provider ref="./db.state.global_stream">
        \\        <Call fn="read_global" />
        \\    </Provider>
        \\
        \\    <Provider ref="./db.state.shared_pool" args={500}>
        \\        <Parallel>
        \\            <Task name="p1">
        \\                <Provider ref="./db.state.work_dir" args={701}>
        \\                    <Call fn="read_work_only" />
        \\                    <Call fn="read_pool" in={$ctx.read_work_only} />
        \\                    <Return value={$ctx.read_pool} />
        \\                </Provider>
        \\            </Task>
        \\
        \\            <Task name="p2">
        \\                <Provider ref="./db.state.work_dir" args={702}>
        \\                    <Call fn="read_work_only" />
        \\                    <Call fn="read_pool" in={$ctx.read_work_only} />
        \\                    <Return value={$ctx.read_pool} />
        \\                </Provider>
        \\            </Task>
        \\        </Parallel>
        \\    </Provider>
        \\
        \\    <Return value={$ctx.read_both + $ctx.read_global + $ctx.task.p1 + $ctx.task.p2} />
        \\</Module>
    ;

    var wrapped_b = try inferRxProject(
        allocator,
        "main.rx",
        &.{
            .{ .path = "main.rx", .source = main_rx_b },
            .{ .path = "sub.rx", .source = sub_rx },
        },
        &zx_sources,
    );

    defer wrapped_b.deinit();

    const res_b = &wrapped_b.res;

    try std.testing.expect(res_b.value == .contract);

    const tier_a = try compiler.project.test_tier.classify(
        allocator,
        allocator,
        res_a.value.contract.program.functions,
        res_a.value.contract.program.types,
        res_a.value.contract.program.native_modules,
        &res_a.value.contract.program,
        &.{},
        res_a.value.contract.provider_bindings,
        false,
    );

    defer {
        allocator.free(tier_a.transitive_ir_digest);
        allocator.free(tier_a.provider_bindings_digest);

        for (tier_a.capabilities) |c| allocator.free(c);

        allocator.free(tier_a.capabilities);
    }

    const tier_b = try compiler.project.test_tier.classify(
        allocator,
        allocator,
        res_b.value.contract.program.functions,
        res_b.value.contract.program.types,
        res_b.value.contract.program.native_modules,
        &res_b.value.contract.program,
        &.{},
        res_b.value.contract.provider_bindings,
        false,
    );

    defer {
        allocator.free(tier_b.transitive_ir_digest);
        allocator.free(tier_b.provider_bindings_digest);

        for (tier_b.capabilities) |c| allocator.free(c);

        allocator.free(tier_b.capabilities);
    }

    try std.testing.expect(!std.mem.eql(u8, tier_a.provider_bindings_digest, tier_b.provider_bindings_digest));
}

test "SR-2 statically rejects uncovered scoped useRef, $ctx reuse after Provider takeover, useEffect dangling capture, outer Parallel non-sync sharing, and invalid Provider ref attributes" {
    const allocator = std.testing.allocator;

    const begin_tx_zx =
        \\import { openStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = Stream
        \\
        \\export default function (in: Input): Output {
        \\    return openStream(in)
        \\}
        \\
    ;

    const use_tx_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { current_tx } from "./db.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const tx = useRef(current_tx)
        \\
        \\    return readStream(tx.current)
        \\}
        \\
    ;

    const use_work_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { work_dir } from "./db.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const d = useRef(work_dir)
        \\
        \\    return readStream(d.current)
        \\}
        \\
    ;

    const read_raw_zx =
        \\import { readStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = Stream
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return readStream(in)
        \\}
        \\
    ;

    const bad_effect_zx =
        \\import { useEffect, useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { current_tx } from "./db.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const tx = useRef(current_tx)
        \\
        \\    useEffect(() => {
        \\        const leaked = readStream(tx.current)
        \\    })
        \\
        \\    return 1
        \\}
        \\
    ;

    const base_zx = [_]ProjectSource{
        .{ .path = "db.state.zx", .source = sr2_state_zx },
        .{ .path = "begin_tx.zx", .source = begin_tx_zx },
        .{ .path = "use_tx.zx", .source = use_tx_zx },
        .{ .path = "use_work.zx", .source = use_work_zx },
        .{ .path = "read_raw.zx", .source = read_raw_zx },
        .{ .path = "bad_effect.zx", .source = bad_effect_zx },
    };

    // 1. Uncovered pure scoped useRef
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="use_tx" />
            \\    <Return value={$ctx.use_tx} />
            \\</Module>
            ,
        }},
        &base_zx,
        "requires an enclosing <Provider ref",
    );

    // 2. Uncovered parameterized useRef
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="use_work" />
            \\    <Return value={$ctx.use_work} />
            \\</Module>
            ,
        }},
        &base_zx,
        "requires an enclosing <Provider ref",
    );

    // 3. Reusing $ctx.begin_tx after <Provider ref="..." value={$ctx.begin_tx}> took ownership
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="begin_tx" in={$in} />
            \\    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            \\        <Call fn="use_tx" />
            \\    </Provider>
            \\    <Call fn="read_raw" in={$ctx.begin_tx} />
            \\    <Return value={$ctx.read_raw} />
            \\</Module>
            ,
        }},
        &base_zx,
        "consumed",
    );

    // 4. useEffect inside <Provider ref="..."> capturing that scoped ref
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="begin_tx" in={$in} />
            \\    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            \\        <Call fn="bad_effect" />
            \\    </Provider>
            \\    <Return value={$ctx.bad_effect} />
            \\</Module>
            ,
        }},
        &base_zx,
        "useEffect inside <Provider ref",
    );

    // 5. Outer <Provider ref="..."> with sync: false shared across <Parallel>
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Provider ref="./db.state.work_dir" args={$in}>
            \\        <Parallel>
            \\            <Task name="a">
            \\                <Call fn="use_work" />
            \\                <Return value={$ctx.use_work} />
            \\            </Task>
            \\            <Task name="b">
            \\                <Call fn="use_work" />
            \\                <Return value={$ctx.use_work} />
            \\            </Task>
            \\        </Parallel>
            \\    </Provider>
            \\    <Return value={$ctx.task.a + $ctx.task.b} />
            \\</Module>
            ,
        }},
        &base_zx,
        "requires sync: true",
    );

    // 6a. Pure scoped createRef without value attribute on <Provider ref="...">
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Provider ref="./db.state.current_tx">
            \\        <Call fn="use_tx" />
            \\    </Provider>
            \\    <Return value={$ctx.use_tx} />
            \\</Module>
            ,
        }},
        &base_zx,
        "scoped createRef without init requires a value attribute",
    );

    // 6b. Specifying both value and args on <Provider ref="...">
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="begin_tx" in={$in} />
            \\    <Provider ref="./db.state.work_dir" value={$ctx.begin_tx} args={1}>
            \\        <Call fn="use_work" />
            \\    </Provider>
            \\    <Return value={$ctx.use_work} />
            \\</Module>
            ,
        }},
        &base_zx,
        "cannot specify both value and args",
    );

    // 6c. Mixing ref with capability on <Provider>
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Provider ref="./db.state.global_stream" capability="fs">
            \\        <Call fn="use_tx" />
            \\    </Provider>
            \\    <Return value={$ctx.use_tx} />
            \\</Module>
            ,
        }},
        &base_zx,
        "cannot mix ref",
    );

    // 6d. Non-void <Call fn="..." /> without in inside <Provider ref="..."> is still rejected
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="begin_tx" in={$in} />
            \\    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            \\        <Call fn="read_raw" />
            \\    </Provider>
            \\    <Return value={$ctx.read_raw} />
            \\</Module>
            ,
        }},
        &base_zx,
        "Call.fn needs in or a preceding output in the same sequence",
    );
}

test "SR-2b self-closing <Provider ref> applies module-wide and disposes at enclosing block exit" {
    const allocator = std.testing.allocator;

    const begin_tx_zx =
        \\import { openStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = Stream
        \\
        \\export default function (in: Input): Output {
        \\    return openStream(in)
        \\}
        \\
    ;

    const read_both_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { current_tx, work_dir } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const tx = useRef(current_tx)
        \\    const dir = useRef(work_dir)
        \\
        \\    return in + readStream(tx.current) + readStream(dir.current)
        \\}
        \\
    ;

    const read_global_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { global_stream } from "./db.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const g = useRef(global_stream)
        \\
        \\    return readStream(g.current)
        \\}
        \\
    ;

    const read_pool_zx =
        \\import { useRef } from "std:state"
        \\import { readPool } from "zig:stream"
        \\
        \\import { shared_pool } from "./db.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const p = useRef(shared_pool)
        \\
        \\    return readPool(p.current, in)
        \\}
        \\
    ;

    const read_work_only_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { work_dir } from "./db.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const d = useRef(work_dir)
        \\
        \\    return readStream(d.current)
        \\}
        \\
    ;

    const touch_work_zx =
        \\import { useRef } from "std:state"
        \\import { readStream } from "zig:stream"
        \\
        \\import { work_dir } from "./db.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    const d = useRef(work_dir)
        \\    const id = readStream(d.current)
        \\
        \\    if (id > 0) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const read_raw_zx =
        \\import { readStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = Stream
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return readStream(in)
        \\}
        \\
    ;

    const zx_sources = [_]ProjectSource{
        .{ .path = "db.state.zx", .source = sr2_state_zx },
        .{ .path = "begin_tx.zx", .source = begin_tx_zx },
        .{ .path = "read_both.zx", .source = read_both_zx },
        .{ .path = "read_global.zx", .source = read_global_zx },
        .{ .path = "read_pool.zx", .source = read_pool_zx },
        .{ .path = "read_work_only.zx", .source = read_work_only_zx },
        .{ .path = "touch_work.zx", .source = touch_work_zx },
        .{ .path = "read_raw.zx", .source = read_raw_zx },
    };

    // 1. Module-top self-closing <Provider ref> applying across direct calls, sub-module, If/Else,
    //    Parallel (sync: true), and mid-module value takeover before read_both.
    const sub_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="read_work_only" />
        \\    <Call fn="read_pool" in={$in + $ctx.read_work_only} />
        \\
        \\    <Return value={$ctx.read_pool} />
        \\</Module>
    ;

    const main_rx_1 =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Provider ref="./db.state.work_dir" args={$in + 10} />
        \\    <Provider ref="./db.state.global_stream" />
        \\    <Provider ref="./db.state.shared_pool" args={500} />
        \\
        \\    <Call module="sub.rx" in={1} />
        \\
        \\    <If on={$in == 99}>
        \\        <Task name="branch_w" out={$ctx.read_work_only}>
        \\            <Call fn="read_work_only" />
        \\        </Task>
        \\        <Else>
        \\            <Task name="branch_g" out={$ctx.read_global}>
        \\                <Call fn="read_global" />
        \\            </Task>
        \\        </Else>
        \\    </If>
        \\
        \\    <Parallel>
        \\        <Task name="p1">
        \\            <Provider ref="./db.state.work_dir" args={701} />
        \\            <Call fn="read_work_only" />
        \\            <Call fn="read_pool" in={$ctx.read_work_only} />
        \\            <Return value={$ctx.read_pool} />
        \\        </Task>
        \\
        \\        <Task name="p2">
        \\            <Provider ref="./db.state.work_dir" args={702} />
        \\            <Call fn="read_work_only" />
        \\            <Call fn="read_pool" in={$ctx.read_work_only} />
        \\            <Return value={$ctx.read_pool} />
        \\        </Task>
        \\    </Parallel>
        \\
        \\    <Call fn="read_work_only" />
        \\    <Call fn="read_global" />
        \\
        \\    <Call fn="begin_tx" in={$in} />
        \\    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx} />
        \\    <Call fn="read_both" in={$ctx.sub} />
        \\
        \\    <Return value={$ctx.read_work_only + $ctx.read_global + $ctx.read_both + $ctx.task.p1 + $ctx.task.p2} />
        \\</Module>
    ;

    var wrapped_1 = try inferRxProject(
        allocator,
        "main.rx",
        &.{
            .{ .path = "main.rx", .source = main_rx_1 },
            .{ .path = "sub.rx", .source = sub_rx },
        },
        &zx_sources,
    );

    defer wrapped_1.deinit();

    const res_1 = &wrapped_1.res;

    if (res_1.value == .diagnostic) {
        std.debug.print(
            "unexpected SR-2b RX diagnostic ({s}): {s}\n",
            .{ res_1.value.diagnostic.code, res_1.value.diagnostic.message },
        );
    }

    try std.testing.expect(res_1.value == .contract);

    const inits = try rx_analysis.store.collectLibraryInitializers(
        allocator,
        allocator,
        &res_1.value.contract,
    );

    defer allocator.free(inits);

    try std.testing.expectEqual(@as(usize, 0), inits.len);

    var analyzed_1 = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = res_1.value.contract.program },
        .nominal_types = res_1.value.contract.nominal_types,
    };

    defer analyzed_1.deinit();

    var bundle_1 = try compiler.zig.emitModules(allocator, &analyzed_1);

    defer bundle_1.deinit();

    try expectValidZigAst(allocator, bundle_1.types);
    try expectValidZigAst(allocator, bundle_1.entry.source);
    for (bundle_1.modules) |mod| try expectValidZigAst(allocator, mod.source);

    // 2. Self-closing <Provider ref> nested inside an outer wrapping <Provider ref>
    const main_rx_2 =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Provider ref="./db.state.global_stream">
        \\        <Provider ref="./db.state.work_dir" args={10} />
        \\
        \\        <Call fn="read_global" />
        \\        <Call fn="read_work_only" />
        \\    </Provider>
        \\
        \\    <Return value={$ctx.read_global + $ctx.read_work_only} />
        \\</Module>
    ;

    var wrapped_2 = try inferRxProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .source = main_rx_2 }},
        &zx_sources,
    );

    defer wrapped_2.deinit();

    const res_2 = &wrapped_2.res;

    if (res_2.value == .diagnostic) {
        std.debug.print(
            "unexpected SR-2b nested RX diagnostic ({s}): {s}\n",
            .{ res_2.value.diagnostic.code, res_2.value.diagnostic.message },
        );
    }

    try std.testing.expect(res_2.value == .contract);

    var analyzed_2 = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = res_2.value.contract.program },
        .nominal_types = res_2.value.contract.nominal_types,
    };

    defer analyzed_2.deinit();

    var bundle_2 = try compiler.zig.emitModules(allocator, &analyzed_2);

    defer bundle_2.deinit();

    try expectValidZigAst(allocator, bundle_2.types);
    try expectValidZigAst(allocator, bundle_2.entry.source);
    for (bundle_2.modules) |mod| try expectValidZigAst(allocator, mod.source);

    // 3. void-output <Module> with self-closing <Provider ref> and implicit void return
    const main_rx_3 =
        \\<Module>
        \\    <Args in={u64} out={void} />
        \\
        \\    <Provider ref="./db.state.work_dir" args={$in} />
        \\
        \\    <Call fn="touch_work" />
        \\</Module>
    ;

    var wrapped_3 = try inferRxProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .source = main_rx_3 }},
        &zx_sources,
    );

    defer wrapped_3.deinit();

    const res_3 = &wrapped_3.res;

    if (res_3.value == .diagnostic) {
        std.debug.print(
            "unexpected SR-2b void RX diagnostic ({s}): {s}\n",
            .{ res_3.value.diagnostic.code, res_3.value.diagnostic.message },
        );
    }

    try std.testing.expect(res_3.value == .contract);

    var analyzed_3 = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = res_3.value.contract.program },
        .nominal_types = res_3.value.contract.nominal_types,
    };

    defer analyzed_3.deinit();

    var bundle_3 = try compiler.zig.emitModules(allocator, &analyzed_3);

    defer bundle_3.deinit();

    try expectValidZigAst(allocator, bundle_3.types);
    try expectValidZigAst(allocator, bundle_3.entry.source);
    for (bundle_3.modules) |mod| try expectValidZigAst(allocator, mod.source);

    // 4. Rejection A: reusing $ctx.begin_tx after self-closing <Provider ref value=...> took ownership
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <Call fn="begin_tx" in={$in} />
            \\    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx} />
            \\    <Call fn="read_raw" in={$ctx.begin_tx} />
            \\    <Return value={$ctx.read_raw} />
            \\</Module>
            ,
        }},
        &zx_sources,
        "consumed",
    );

    // 5. Rejection B: self-closing <Provider ref> inside <If> then-branch does not leak into <Else>
    try expectRxProjectRejected(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .source =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <If on={$in > 0}>
            \\        <Provider ref="./db.state.work_dir" args={$in} />
            \\        <Call fn="read_work_only" />
            \\        <Return value={$ctx.read_work_only} />
            \\        <Else>
            \\            <Call fn="read_work_only" />
            \\            <Return value={$ctx.read_work_only} />
            \\        </Else>
            \\    </If>
            \\</Module>
            ,
        }},
        &zx_sources,
        "requires an enclosing <Provider ref",
    );
}

test "SR-2b unused owned ref move binding emits valid Zig without unmutated __zx_ref_live_ guard" {
    const allocator = std.testing.allocator;

    const src =
        \\import { openStream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s = openStream(in)
        \\
        \\    if (in > 0) {
        \\        const moved = s
        \\    }
        \\
        \\    return in
        \\}
        \\
    ;

    var bundle = try compileZxAndEmit(allocator, src);

    defer bundle.deinit();

    const emitted = bundle.entry.source;
    const prefix = "var __zx_ref_live_";
    var cursor: usize = 0;

    while (std.mem.indexOfPos(u8, emitted, cursor, prefix)) |pos| {
        const name_start = pos + 4;
        var name_end = name_start;

        while (name_end < emitted.len) : (name_end += 1) {
            const ch = emitted[name_end];

            if (!std.ascii.isAlphanumeric(ch) and ch != '_') break;
        }

        const guard_name = emitted[name_start..name_end];
        const assign = try std.fmt.allocPrint(allocator, "{s} = false", .{guard_name});

        defer allocator.free(assign);

        if (std.mem.indexOf(u8, emitted, assign) == null) {
            std.debug.print("unmutated guard {s} in:\n{s}\n", .{ guard_name, emitted });

            return error.TestExpectedMutatedLiveGuard;
        }

        cursor = name_end;
    }
}

test "DX-127 owned ref return from discarded mut call statement auto-disposes at statement end" {
    const allocator = std.testing.allocator;

    const src =
        \\import { openStream } from "zig:stream"
        \\
        \\import type { Stream } from "zig:stream"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const count: u64 = 0
        \\
        \\    swapAndOpen(mut count, in)
        \\
        \\    if (in > 0) {
        \\        swapAndOpen(mut count, in + 1)
        \\    }
        \\
        \\    const loop_count = loop({ i: 0, count }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            swapAndOpen(mut s.count, s.i)
        \\            s.i += 1
        \\        },
        \\        return: s => s.count
        \\    })
        \\
        \\    return loop_count
        \\}
        \\
        \\function swapAndOpen(mut counter: u64, id: u64): Stream {
        \\    counter += 1
        \\
        \\    return openStream(id)
        \\}
        \\
    ;

    var bundle = try compileZxAndEmit(allocator, src);

    defer bundle.deinit();

    var close_count: usize = 0;
    var raw_discard_call_count: usize = 0;
    var idx: usize = 0;

    while (idx <= bundle.modules.len) : (idx += 1) {
        const emitted = if (idx == 0) bundle.entry.source else bundle.modules[idx - 1].source;
        const needle = "closeStream(";
        var cursor: usize = 0;

        while (std.mem.indexOfPos(u8, emitted, cursor, needle)) |pos| {
            close_count += 1;
            cursor = pos + needle.len;
        }

        if (std.mem.indexOf(u8, emitted, "_ = try @import(") != null) {
            raw_discard_call_count += 1;
        }
    }

    if (close_count != 3 or raw_discard_call_count != 0) {
        std.debug.print(
            "expected 3 closeStream calls and 0 raw discarded calls (close_count={d}, raw_discard_call_count={d})\n--- entry ---\n{s}\n",
            .{ close_count, raw_discard_call_count, bundle.entry.source },
        );

        for (bundle.modules) |mod| {
            std.debug.print("--- {s} ---\n{s}\n", .{ mod.name, mod.source });
        }

        return error.TestExpectedDiscardDispose;
    }
}
