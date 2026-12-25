const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "m2b_test.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected compile diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            const zcode = try allocator.allocSentinel(u8, code.len, 0);

            @memcpy(zcode, code);
            allocator.free(code);

            var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

            defer ast.deinit(allocator);

            if (ast.errors.len != 0) {
                std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

                return error.TestInvalidEmittedZig;
            }

            return zcode;
        },
    }
}

fn compileVerified(allocator: std.mem.Allocator, source: []const u8) !compiler.Result {
    var out_buf: std.Io.Writer.Allocating = .init(allocator);

    defer out_buf.deinit();

    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    return compiler.compileProjectVerified(allocator, .{
        .io = std.testing.io,
        .sources = &.{.{ .path = "main.zx", .source = source }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &out_buf.writer,
        .type_output = &type_sink.writer,
    });
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;

    var i: usize = 0;

    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) {
            return true;
        }
    }

    return false;
}

fn matchesAnyIgnoreCase(haystack: []const u8, needles: []const []const u8) bool {
    for (needles) |needle| {
        if (containsIgnoreCase(haystack, needle)) return true;
    }

    return false;
}

fn expectCompileError(allocator: std.mem.Allocator, source: []const u8, expected_substrs: []const []const u8) !void {
    const result = try compiler.compile(allocator, source, "m2b_neg_test.zx");

    defer result.deinit(allocator);

    switch (result) {
        .source => {
            std.debug.print("expected compile error matching {any}, but compiled cleanly\n", .{expected_substrs});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (!matchesAnyIgnoreCase(issue.message, expected_substrs)) {
                std.debug.print("diagnostic mismatch: expected one of {any}, got '{s}' ({s})\n", .{ expected_substrs, issue.message, @tagName(issue.code) });

                return error.TestUnexpectedDiagnostic;
            }
        },
    }
}

fn runGeneratedRunner(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(allocator, &.{ dir_path, "runner.zig" });

    defer allocator.free(runner_path);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{ "zig", "test", runner_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{ proc.stdout, proc.stderr, generated_code });

        return error.ChildProcessFailed;
    }
}

test "M2-b(1): parallelMap numeric small (0, 1) and large (10,000) slices with closures and index" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    items: u64[],
        \\    scale: u64,
        \\    bias: u64
        \\}
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const s = in.scale
        \\    const b = in.bias
        \\
        \\    return in.items.parallelMap((x, i) => x * s + i + b)
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "parallelMap") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "Thread.spawn") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "SyncedAllocator") != null);

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-b numeric empty, single, and 10k items" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    const empty_res = try gen.executeIn(alloc, .{ .items = &.{}, .scale = 3, .bias = 7 });
        \\    try std.testing.expectEqual(@as(usize, 0), empty_res.len);
        \\
        \\    const one_in = [_]u64{ 10 };
        \\    const one_res = try gen.executeIn(alloc, .{ .items = &one_in, .scale = 3, .bias = 7 });
        \\    try std.testing.expectEqual(@as(usize, 1), one_res.len);
        \\    try std.testing.expectEqual(@as(u64, 37), one_res[0]);
        \\
        \\    const large_in = try alloc.alloc(u64, 10000);
        \\    for (large_in, 0..) |*slot, idx| slot.* = @intCast((idx * 17 + 5) % 997);
        \\
        \\    const large_res = try gen.executeIn(alloc, .{ .items = large_in, .scale = 5, .bias = 11 });
        \\    try std.testing.expectEqual(@as(usize, 10000), large_res.len);
        \\    for (large_res, large_in, 0..) |actual, item, idx| {
        \\        const expected = item * 5 + @as(u64, @intCast(idx)) + 11;
        \\        try std.testing.expectEqual(expected, actual);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

test "M2-b(2): allocating structs/strings/nested lists in parallelMap under ArenaAllocator (SyncedAllocator)" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Entry = {
        \\    id: u64,
        \\    label: string,
        \\    pair: u64[]
        \\}
        \\
        \\export type Input = {
        \\    items: u64[],
        \\    tag: string
        \\}
        \\
        \\export type Output = {
        \\    par: Entry[],
        \\    seq: Entry[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const prefix = in.tag
        \\
        \\    const par = in.items.parallelMap((x, i) => ({
        \\        id: i,
        \\        label: `${prefix}:${x}`,
        \\        pair: [x, x + i]
        \\    }))
        \\
        \\    const seq = in.items.map((x, i) => ({
        \\        id: i,
        \\        label: `${prefix}:${x}`,
        \\        pair: [x, x + i]
        \\    })).value
        \\
        \\    return { par, seq }
        \\}
    ;

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    if (verified == .diagnostic) {
        std.debug.print("M2-b(2) unexpected diagnostic ({s}): {s}\n", .{ @tagName(verified.diagnostic.code), verified.diagnostic.message });
    }

    try std.testing.expect(verified == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-b allocating parallelMap matches sequential map" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    const n: usize = 2000;
        \\    const items = try alloc.alloc(u64, n);
        \\    for (items, 0..) |*slot, idx| slot.* = @intCast(idx * 3 + 1);
        \\
        \\    const out = try gen.executeIn(alloc, .{ .items = items, .tag = "row" });
        \\    try std.testing.expectEqual(n, out.par.len);
        \\    try std.testing.expectEqual(n, out.seq.len);
        \\
        \\    for (out.par, out.seq) |p, s| {
        \\        try std.testing.expectEqual(s.id, p.id);
        \\        try std.testing.expectEqualStrings(s.label, p.label);
        \\        try std.testing.expectEqualSlices(u64, s.pair, p.pair);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

test "M2-b(3): fallible callback error propagation joins all workers and returns error" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    items: u64[],
        \\    table: u64[]
        \\}
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const tbl = in.table
        \\
        \\    return in.items.parallelMap(x => tbl[x])
        \\}
    ;

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-b fallible IndexOutOfBounds propagation" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    const tbl = [_]u64{ 10, 20, 30, 40 };
        \\    const ok_items = try alloc.alloc(u64, 512);
        \\    for (ok_items, 0..) |*slot, idx| slot.* = @intCast(idx % 4);
        \\
        \\    const ok_res = try gen.executeIn(alloc, .{ .items = ok_items, .table = &tbl });
        \\    try std.testing.expectEqual(@as(usize, 512), ok_res.len);
        \\    try std.testing.expectEqual(@as(u64, 40), ok_res[3]);
        \\
        \\    const bad_items = try alloc.alloc(u64, 1024);
        \\    for (bad_items, 0..) |*slot, idx| slot.* = @intCast(idx % 4);
        \\    bad_items[600] = 999;
        \\
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{ .items = bad_items, .table = &tbl }));
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

test "M2-b(4): borrowed input slice without captures works with zero ownership-conflict" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.parallelMap(x => x * 3 + 1)
        \\}
    ;

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    if (verified == .diagnostic) {
        std.debug.print("unexpected borrowed-input diagnostic ({s}): {s}\n", .{ @tagName(verified.diagnostic.code), verified.diagnostic.message });
    }

    try std.testing.expect(verified == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-b borrowed input slice" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    const in_vals = [_]u64{ 0, 1, 2, 10, 42 };
        \\    const res = try gen.executeIn(alloc, &in_vals);
        \\    try std.testing.expectEqualSlices(u64, &.{ 1, 4, 7, 31, 127 }, res);
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

test "M2-b(5): zero-overhead gating omits parallelMap and SyncedAllocator when unused" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.map(x => x * 3 + 1).value
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "parallelMap") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, "SyncedAllocator") == null);
}

test "M2-b(6): negative checks reject capabilities, State access, non-shareable handles, and void callbacks" {
    const allocator = std.testing.allocator;

    // Effectful capability inside parallelMap (via project entry point because of import)
    {
        const cap_zx =
            \\import log from "std:log"
            \\
            \\export type Input = u64[]
            \\
            \\export type Output = u64[]
            \\
            \\export default function (in: Input): Output {
            \\    return in.parallelMap(x => {
            \\        log.info("hi")
            \\        return x
            \\    })
            \\}
        ;
        var out_buf: std.Io.Writer.Allocating = .init(allocator);

        defer out_buf.deinit();

        var type_sink: std.Io.Writer.Discarding = .init(&.{});

        const cap_res = try compiler.compileProjectVerified(allocator, .{
            .io = std.testing.io,
            .sources = &.{
                .{ .path = "main.zx", .source = cap_zx },
            },
            .project = .{ .entry = "main.zx", .root_dir = "/project" },
            .writer = &out_buf.writer,
            .type_output = &type_sink.writer,
        });

        defer cap_res.deinit(allocator);

        if (cap_res != .diagnostic) {
            std.debug.print("M2-b(6) cap_zx compiled cleanly unexpectedly!\n", .{});

            return error.TestExpectedCompileError;
        }

        if (!matchesAnyIgnoreCase(cap_res.diagnostic.message, &.{ "pure", "capability", "parallelMap" })) {
            std.debug.print("M2-b(6) cap_zx diagnostic mismatch: '{s}' ({s})\n", .{ cap_res.diagnostic.message, @tagName(cap_res.diagnostic.code) });

            return error.TestUnexpectedDiagnostic;
        }
    }

    // State access inside parallelMap (via RX project with <State> and useState)
    {
        const counter_state =
            \\import { createState } from "std:state"
            \\
            \\export type Counter = {
            \\    value: u64
            \\}
            \\
            \\export default createState<Counter>({
            \\    name: "counter",
            \\    initialState: { value: 0 },
            \\    reducers: {}
            \\})
        ;
        const worker_zx =
            \\import { useState } from "std:state"
            \\
            \\import counter from "./counter.state"
            \\
            \\export type Input = u64[]
            \\
            \\export type Output = u64[]
            \\
            \\export default function (in: Input): Output {
            \\    return in.parallelMap(x => {
            \\        const [st, _] = useState(counter)
            \\
            \\        return x + st.value
            \\    })
            \\}
        ;
        const main_rx =
            \\<Module>
            \\    <Args in={u64[]} out={u64[]} />
            \\    <State from="./counter.state" as="counter" />
            \\    <Call fn="worker" in={$in} />
            \\    <Return value={$ctx.worker} />
            \\</Module>
        ;
        var parsed = try rx.parseXml(allocator, main_rx);

        defer parsed.deinit();

        try std.testing.expect(parsed.value == .node);

        const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

        var state_res = try rx_analysis.project.infer(allocator, .{
            .entry = "app/main.rx",
            .modules = &.{.{ .path = "app/main.rx", .node = parsed.value.node }},
            .sources = &[_]ProjectSource{
                .{ .path = "app/counter.state.zx", .source = counter_state },
                .{ .path = "app/worker.zx", .source = worker_zx },
            },
        });

        defer state_res.deinit();

        if (state_res.value != .diagnostic) {
            std.debug.print("M2-b(6) state_zx compiled cleanly unexpectedly!\n", .{});

            return error.TestExpectedCompileError;
        }

        if (!matchesAnyIgnoreCase(state_res.value.diagnostic.message, &.{ "pure", "State", "parallelMap", "useState" })) {
            std.debug.print("M2-b(6) state_zx diagnostic mismatch: '{s}' ({s})\n", .{ state_res.value.diagnostic.message, state_res.value.diagnostic.code });

            return error.TestUnexpectedDiagnostic;
        }
    }

    // Non-shareable PageRegion capture inside parallelMap
    try expectCompileError(allocator,
        \\export type Input = u64[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const region = PageRegion.map(4096)
        \\
        \\    region.commit(0, 4096)
        \\
        \\    const out = in.parallelMap(x => {
        \\        const view = region.asAlignedSlice()
        \\
        \\        return view[x]
        \\    })
        \\
        \\    region.release()
        \\
        \\    return out
        \\}
    , &.{ "shareable", "PageRegion", "handle", "parallelMap" });

    // Non-shareable Atomic capture inside parallelMap
    try expectCompileError(allocator,
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const counter: Atomic<u64> = Atomic.init(0)
        \\
        \\    return in.parallelMap(x => x + counter.load(MemoryOrder.Acquire))
        \\}
    , &.{ "shareable", "Atomic", "handle", "parallelMap" });

    // Void return callback
    try expectCompileError(allocator,
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.parallelMap(x => spinLoopHint())
        \\}
    , &.{ "void", "parallelMap" });
}

fn expectProjectPurityError(allocator: std.mem.Allocator, helper_source: []const u8, main_source: []const u8) !void {
    var out_buf: std.Io.Writer.Allocating = .init(allocator);

    defer out_buf.deinit();

    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    const res = try compiler.compileProjectVerified(allocator, .{
        .io = std.testing.io,
        .sources = &.{
            .{ .path = "main.zx", .source = main_source },
            .{ .path = "helper.zx", .source = helper_source },
        },
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &out_buf.writer,
        .type_output = &type_sink.writer,
    });

    defer res.deinit(allocator);

    switch (res) {
        .source => {
            std.debug.print("expected indirect purity error, but compiled cleanly:\n--- helper.zx ---\n{s}\n--- main.zx ---\n{s}\n", .{ helper_source, main_source });

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (issue.code != .contract or std.mem.indexOf(u8, issue.message, "parallelMap callback must be pure") == null) {
                std.debug.print("indirect purity diagnostic mismatch: '{s}' ({s})\n", .{ issue.message, @tagName(issue.code) });

                return error.TestUnexpectedDiagnostic;
            }
        },
    }
}

test "M2-b(7): indirect helper calls to Atomic.init, PageRegion.write/intoAlignedSlice, and task are rejected inside parallelMap" {
    const allocator = std.testing.allocator;

    // 1. helper calls Atomic.init(0) and returns u64 (not Atomic<u64>, so only has_effect catches it)
    try expectProjectPurityError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const counter: Atomic<u64> = Atomic.init(0)
        \\
        \\    return in
        \\}
    ,
        \\import helper from "./helper"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.parallelMap(x => helper(x))
        \\}
        ,
    );

    // 2. helper maps PageRegion, calls region.write / region.intoAlignedSlice, returns u8
    try expectProjectPurityError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const region = PageRegion.map(4096)
        \\
        \\    region.commit(0, 4096)
        \\    region.write(0, [1, 2, 3])
        \\
        \\    const owned = region.intoAlignedSlice()
        \\
        \\    return owned[in % 4]
        \\}
    ,
        \\import helper from "./helper"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.parallelMap(x => helper(x))
        \\}
        ,
    );

    // 3. helper calls PageRegion.asAlignedSlice and returns u8
    try expectProjectPurityError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const region = PageRegion.map(4096)
        \\
        \\    region.commit(0, 4096)
        \\
        \\    const view = region.asAlignedSlice()
        \\    const out = view[in % 4]
        \\
        \\    region.release()
        \\
        \\    return out
        \\}
    ,
        \\import helper from "./helper"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.parallelMap(x => helper(x))
        \\}
        ,
    );

    // 4. helper uses async/await (task) and returns u64
    try expectProjectPurityError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const work = async (in + 1)
        \\
        \\    return await work
        \\}
    ,
        \\import helper from "./helper"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.parallelMap(x => helper(x))
        \\}
        ,
    );
}

test "M2-b(8): AlignedSlice mutations are rejected directly and indirectly inside parallelMap while read-only access succeeds" {
    const allocator = std.testing.allocator;

    // 1. Direct AlignedSlice.write on captured AlignedSlice inside parallelMap
    try expectCompileError(allocator,
        \\export type Input = {
        \\    items: u64[],
        \\    buf: AlignedSlice<u8, 64>
        \\}
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf = in.buf
        \\
        \\    return in.items.parallelMap(x => {
        \\        buf.write(x % buf.length, 1)
        \\
        \\        return buf[x % buf.length]
        \\    })
        \\}
    , &.{"parallelMap callback must be pure"});

    // 2. Direct AlignedSlice.fill on captured AlignedSlice inside parallelMap
    try expectCompileError(allocator,
        \\export type Input = {
        \\    items: u64[],
        \\    buf: AlignedSlice<u8, 64>
        \\}
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf = in.buf
        \\
        \\    return in.items.parallelMap(x => {
        \\        buf.fill(9)
        \\
        \\        return buf[x % buf.length]
        \\    })
        \\}
    , &.{"parallelMap callback must be pure"});

    // 3. Direct AlignedSlice.copyFrom on captured AlignedSlice inside parallelMap
    try expectCompileError(allocator,
        \\export type Input = {
        \\    items: u64[],
        \\    buf: AlignedSlice<u8, 64>
        \\}
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf = in.buf
        \\
        \\    return in.items.parallelMap(x => {
        \\        buf.copyFrom(0, [1, 2])
        \\
        \\        return buf[x % buf.length]
        \\    })
        \\}
    , &.{"parallelMap callback must be pure"});

    // 4. Indirect call to a private helper performing AlignedSlice.write
    try expectCompileError(allocator,
        \\export type Input = u64[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.parallelMap(x => writeScratch(x))
        \\}
        \\
        \\function writeScratch(x: u64): u8 {
        \\    const buf: AlignedSlice<u8, 64> = AlignedSlice.alloc(8)
        \\
        \\    buf.write(x % buf.length, 7)
        \\
        \\    return buf[x % buf.length]
        \\}
    , &.{"parallelMap callback must be pure"});

    // 5. Indirect call to an imported helper performing AlignedSlice.write
    try expectProjectPurityError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const buf: AlignedSlice<u8, 64> = AlignedSlice.alloc(8)
        \\
        \\    buf.write(in % buf.length, 7)
        \\
        \\    return buf[in % buf.length]
        \\}
    ,
        \\import helper from "./helper"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.parallelMap(x => helper(x))
        \\}
        ,
    );

    // 6. Read-only access (indexing and .length) on a captured AlignedSlice succeeds
    const read_only_src =
        \\export type Input = u64[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: AlignedSlice<u8, 64> = AlignedSlice.alloc(16)
        \\
        \\    buf.fill(7)
        \\    buf.write(0, 42)
        \\    buf.write(3, 99)
        \\
        \\    return in.parallelMap(x => buf[x % buf.length])
        \\}
    ;

    const verified = try compileVerified(allocator, read_only_src);

    defer verified.deinit(allocator);

    if (verified == .diagnostic) {
        std.debug.print("M2-b(8) read-only AlignedSlice unexpected diagnostic ({s}): {s}\n", .{ @tagName(verified.diagnostic.code), verified.diagnostic.message });
    }

    try std.testing.expect(verified == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "M2-b read-only AlignedSlice capture" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    const items = try alloc.alloc(u64, 512);
        \\    for (items, 0..) |*slot, idx| slot.* = @intCast(idx);
        \\
        \\    const out = try gen.executeIn(alloc, items);
        \\    try std.testing.expectEqual(@as(usize, 512), out.len);
        \\    for (out, 0..) |byte, idx| {
        \\        const expected: u8 = switch (idx % 16) {
        \\            0 => 42,
        \\            3 => 99,
        \\            else => 7,
        \\        };
        \\        try std.testing.expectEqual(expected, byte);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

test "M2-b(9): parallelMap block lambda copying from pure helper uses zx_scratch_allocator" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = { items: u64[], bias: u64 }
        \\
        \\export type Row = { total: u64, values: u64[] }
        \\
        \\export type Output = Row[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.items.parallelMap(x => {
        \\        const r = buildRow(x, in.bias)
        \\
        \\        return {
        \\            total: r.total,
        \\            values: match { r.values.is_empty => [], _ => copy(r.values) }
        \\        }
        \\    })
        \\}
        \\
        \\function buildRow(x: u64, bias: u64): Row {
        \\    const values: u64[] = Array.filled(4 + (x % 5), x)
        \\
        \\    return loop({ values, total: 0, i: 0 }, {
        \\        while: s => s.i < s.values.length,
        \\        next: s => {
        \\            const value = s.values[s.i] + bias + s.i
        \\
        \\            s.values[s.i] = value
        \\            s.total += value
        \\            s.i += 1
        \\        },
        \\        return: s => s.pick("total", "values")
        \\    })
        \\}
    ;

    const code = try compileZx(allocator, src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "zx_scratch_allocator") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "_ = zx_scratch_allocator;") == null);

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "copied rows match sequential results after scratch reuse" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const bias: u64 = 11;
        \\    var items: [512]u64 = undefined;
        \\    for (&items, 0..) |*item, i| item.* = i * 3 + 1;
        \\
        \\    const rows = try gen.executeIn(arena.allocator(), .{ .items = &items, .bias = bias });
        \\    try std.testing.expectEqual(items.len, rows.len);
        \\
        \\    for (items, rows) |x, row| {
        \\        try std.testing.expectEqual(4 + x % 5, row.values.len);
        \\
        \\        var total: u64 = 0;
        \\        for (row.values, 0..) |value, i| {
        \\            const expected = x + bias + i;
        \\            try std.testing.expectEqual(expected, value);
        \\            total += expected;
        \\        }
        \\
        \\        try std.testing.expectEqual(total, row.total);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}
