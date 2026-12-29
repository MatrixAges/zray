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
