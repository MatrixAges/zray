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
    return runRunnerOpts(allocator, generated_code, null, runner_code, false);
}

fn runGeneratedRunnerScrub(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    return runRunnerOpts(allocator, generated_code, null, runner_code, true);
}

fn runRunner(allocator: std.mem.Allocator, generated_code: []const u8, abi: ?[]const u8, runner_code: []const u8) !void {
    return runRunnerOpts(allocator, generated_code, abi, runner_code, false);
}

fn runRunnerOpts(allocator: std.mem.Allocator, generated_code: []const u8, abi: ?[]const u8, runner_code: []const u8, rt_scrub: bool) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    if (abi) |types| {
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "zxc_abi.zig", .data = types });
    }

    var env_map: ?std.process.Environ.Map = if (rt_scrub) blk: {
        var map = try std.process.Environ.createMap(std.testing.environ, allocator);

        errdefer map.deinit();

        try map.put("ZXC_RT_SCRUB", "1");

        break :blk map;
    } else null;

    defer if (env_map) |*em| em.deinit();

    const proc = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .dir = tmp.dir },
        .argv = if (abi != null)
            &.{ "zig", "test", "--dep", "zxc_abi", "-Mroot=runner.zig", "-Mzxc_abi=zxc_abi.zig" }
        else
            &.{ "zig", "test", "runner.zig" },
        .environ_map = if (env_map) |*em| em else null,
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

test "BT-24: nested and multiple parallelMap in one module emit unique worker names and execute cleanly" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = { items: u32[], cols: u32[] }
        \\
        \\export type Results = { sums: u64[], products: u64[], grid: u64[][] }
        \\
        \\export type Output = { par: Results, seq: Results }
        \\
        \\export default function (in: Input): Output {
        \\    const rows = in.items
        \\    const cols = in.cols
        \\
        \\    const sums = in.items.parallelMap((x, i) => x + i)
        \\    const products = in.items.parallelMap((x, i) => x * (i + 1))
        \\    const grid = rows.parallelMap(r => cols.parallelMap((c, j) => r * 1000 + c + j))
        \\
        \\    const seq = {
        \\        sums: in.items.map((x, i) => x + i).value,
        \\        products: in.items.map((x, i) => x * (i + 1)).value,
        \\        grid: rows.map(r => cols.map((c, j) => r * 1000 + c + j).value).value
        \\    }
        \\
        \\    return { par: { sums, products, grid }, seq }
        \\}
    ;

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);

    inline for (.{ "0", "1", "2", "3" }) |suffix| {
        const name = "fn __zx_pm_work_" ++ suffix ++ "(";

        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, verified.source, name));
    }

    try std.testing.expect(std.mem.indexOf(u8, verified.source, "ParallelPool") != null);
    try std.testing.expect(std.mem.indexOf(u8, verified.source, "WorkerSlab") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "nested pool dispatch completes and preserves every row and column" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var items: [67]u32 = undefined;
        \\    var cols: [43]u32 = undefined;
        \\    for (&items, 0..) |*x, i| x.* = @intCast(i * 3 + 1);
        \\    for (&cols, 0..) |*x, j| x.* = @intCast(j * 5 + 2);
        \\
        \\    const out = try gen.execute(&arena, .{ .items = &items, .cols = &cols });
        \\    try std.testing.expectEqual(items.len, out.par.sums.len);
        \\    try std.testing.expectEqual(items.len, out.par.products.len);
        \\    try std.testing.expectEqualSlices(u64, out.seq.sums, out.par.sums);
        \\    try std.testing.expectEqualSlices(u64, out.seq.products, out.par.products);
        \\
        \\    try std.testing.expectEqual(items.len, out.par.grid.len);
        \\    try std.testing.expectEqual(items.len, out.seq.grid.len);
        \\    for (out.seq.grid, out.par.grid) |expected, actual| {
        \\        try std.testing.expectEqual(cols.len, actual.len);
        \\        try std.testing.expectEqualSlices(u64, expected, actual);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

const counting_runner =
    \\const std = @import("std");
    \\const gen = @import("gen.zig");
    \\
    \\const CountingAllocator = struct {
    \\    live_bytes: usize = 0,
    \\    peak_live_bytes: usize = 0,
    \\    alloc_count: usize = 0,
    \\    free_count: usize = 0,
    \\
    \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
    \\        return .{ .ptr = self, .vtable = &.{
    \\            .alloc = alloc,
    \\            .resize = std.mem.Allocator.noResize,
    \\            .remap = std.mem.Allocator.noRemap,
    \\            .free = free,
    \\        } };
    \\    }
    \\
    \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        const ptr = std.testing.allocator.rawAlloc(len, alignment, ra) orelse return null;
    \\
    \\        self.live_bytes += len;
    \\        self.peak_live_bytes = @max(self.peak_live_bytes, self.live_bytes);
    \\        self.alloc_count += 1;
    \\        return ptr;
    \\    }
    \\
    \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ra: usize) void {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        std.testing.allocator.rawFree(buf, alignment, ra);
    \\
    \\        self.live_bytes -= buf.len;
    \\        self.free_count += 1;
    \\    }
    \\};
    \\
;

test "DX-69: ParallelPool uses exact bounded per-slot epochs wakeup and runs small and full batches without leaks" {
    const allocator = std.testing.allocator;

    const verified = try compileVerified(allocator,
        \\export type Input = { items: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.items.parallelMap((x, i) => x * 3 + i)
        \\}
    );

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);

    // Arena size checks also use maxInt. Only a broadcast in the pool is forbidden.
    const code = try allocator.dupeSentinel(u8, verified.source, 0);

    defer allocator.free(code);

    var tree = try std.zig.Ast.parse(allocator, code, .{});

    defer tree.deinit(allocator);

    const pool = for (0..tree.nodes.len) |i| {
        const node: std.zig.Ast.Node.Index = @fromBackingInt(@intCast(i));
        const decl = tree.fullVarDecl(node) orelse continue;

        if (std.mem.eql(u8, tree.tokenSlice(decl.ast.mut_token + 1), "ParallelPool")) {
            break tree.getNodeSource(node);
        }
    } else return error.MissingParallelPool;

    try std.testing.expect(std.mem.indexOf(u8, pool, "epochs: [32]@import(\"std\").atomic.Value(u32)") != null);

    const wake = std.mem.indexOf(u8, pool, "while (wid<=bg)") orelse
        std.mem.indexOf(u8, pool, "while (wid <= bg)") orelse

        return error.MissingBoundedWakeup;

    try std.testing.expect(std.mem.indexOf(u8, pool[wake..], "epochs[wid]") != null);
    try std.testing.expect(std.mem.indexOf(u8, pool, "maxInt") == null);

    try runGeneratedRunner(allocator, verified.source, counting_runner ++
        \\test "alternate partial and full worker sets" {
        \\    var counting: CountingAllocator = .{};
        \\    var items: [32]u64 = undefined;
        \\
        \\    for (0..16) |round| {
        \\        for ([_]usize{ 2, 32 }) |len| {
        \\            for (items[0..len], 0..) |*item, i| item.* = round * 100 + len + i;
        \\
        \\            {
        \\                var arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\                defer arena.deinit();
        \\
        \\                const out = try gen.execute(&arena, .{ .items = items[0..len] });
        \\                try std.testing.expectEqual(len, out.len);
        \\
        \\                for (out, 0..) |value, i| {
        \\                    try std.testing.expectEqual(items[i] * 3 + i, value);
        \\                }
        \\            }
        \\
        \\            try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\            try std.testing.expectEqual(counting.alloc_count, counting.free_count);
        \\        }
        \\    }
        \\
        \\    try std.testing.expect(counting.alloc_count > 0);
        \\}
    );
}

test "BT-24: persistent ParallelPool and WorkerSlab under zx.Arena produce exact output with zero leaks across repeated calls" {
    const allocator = std.testing.allocator;

    // A scalar result keeps the worker allocations inside execute's temporary zx.Arena.
    const src =
        \\export type Input = { items: u64[], tag: string, labels: string[] }
        \\
        \\export type Entry = { id: u64, detail: { label: string, pair: u64[] } }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const tag = in.tag
        \\
        \\    const rows: Entry[] = in.items.parallelMap((x, i) => ({
        \\        id: i,
        \\        detail: { label: `${tag}:${x}`, pair: [x, x + i] }
        \\    }))
        \\
        \\    if (rows.length != in.items.length) {
        \\        return false
        \\    }
        \\
        \\    return rows.every((row, i) => {
        \\        const x = in.items[i]
        \\        const pair = row.detail.pair
        \\        const exact = pair.length == 2 && pair[0] == x && pair[1] == x + i
        \\
        \\        return row.id == i && row.detail.label == in.labels[i] && exact
        \\    })
        \\}
    ;

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);
    try std.testing.expect(std.mem.indexOf(u8, verified.source, "zx_exec_arena.allocator()") != null);
    try std.testing.expect(std.mem.indexOf(u8, verified.source, "WorkerSlab") != null);

    const runner_code = counting_runner ++
        \\test "each execution releases all worker storage" {
        \\    var counting: CountingAllocator = .{};
        \\    var items: [200]u64 = undefined;
        \\    var buffers: [items.len][32]u8 = undefined;
        \\    var labels: [items.len][]const u8 = undefined;
        \\
        \\    for (0..16) |round| {
        \\        const tag: []const u8 = if (round % 2 == 0) "row" else "next";
        \\        for (&items, &buffers, &labels, 0..) |*x, *buf, *label, i| {
        \\            x.* = round * items.len + i * 3 + 1;
        \\            label.* = try std.fmt.bufPrint(buf, "{s}:{d}", .{ tag, x.* });
        \\        }
        \\
        \\        const before = counting.alloc_count;
        \\        {
        \\            var caller_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\            defer caller_arena.deinit();
        \\
        \\            try std.testing.expect(try gen.execute(&caller_arena, .{
        \\                .items = &items,
        \\                .tag = tag,
        \\                .labels = &labels,
        \\            }));
        \\        }
        \\
        \\        try std.testing.expect(counting.alloc_count > before);
        \\        try std.testing.expectEqual(counting.alloc_count, counting.free_count);
        \\        try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\    }
        \\
        \\    try std.testing.expect(counting.peak_live_bytes > 0);
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

test "BT-24: WorkerSlab handles retired-slab Map/Slice growth and frees across 64KiB spill without crashing" {
    const allocator = std.testing.allocator;

    // Keep the rows alive across map growth. Between keys 97 and 385 the rows
    // alone use 54 KiB, forcing the old entry buffer onto a retired slab.
    const src =
        \\export type Input = { chunks: u64[], key_count: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const parts = in.chunks.parallelMap(chunk => summarize(chunk, in.key_count))
        \\
        \\    return parts.reduce((sum, part) => sum + part[0] + part[1], 0).part
        \\}
        \\
        \\function summarize(chunk: u64, key_count: u64): u64[] {
        \\    const counts: Map<string, u64> = Map.empty()
        \\    const rows: u64[][] = []
        \\
        \\    const batch = loop({ i: 0, counts, rows }, {
        \\        while: s => s.i < key_count * 2,
        \\        next: s => {
        \\            const k = s.i % key_count
        \\            const key = `st_${chunk}_${k}`
        \\            const value = s.counts.get(key).or_zero + chunk + k + 1
        \\            const row: u64[] = Array.filled(24, value)
        \\
        \\            s.counts = s.counts.set(key, value).value
        \\            s.rows = s.rows.push(row).value
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    const row_sum = batch.rows.reduce((sum, row) => sum + row[23], 0).part
        \\
        \\    const count_sum = loop({ k: 0, sum: 0 }, {
        \\        while: s => s.k < key_count,
        \\        next: s => {
        \\            const key = `st_${chunk}_${s.k}`
        \\
        \\            s.sum += batch.counts.get(key).or_zero * (s.k + 1)
        \\            s.k += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    return [row_sum, count_sum]
        \\}
    ;

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);
    try std.testing.expect(std.mem.indexOf(u8, verified.source, "zx_exec_arena.allocator()") != null);
    try std.testing.expect(std.mem.indexOf(u8, verified.source, "WorkerSlab") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\const CountingAllocator = struct {
        \\    live_bytes: usize = 0,
        \\    peak_live_bytes: usize = 0,
        \\
        \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &.{
        \\            .alloc = alloc,
        \\            .resize = std.mem.Allocator.noResize,
        \\            .remap = std.mem.Allocator.noRemap,
        \\            .free = free,
        \\        } };
        \\    }
        \\
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        const ptr = std.testing.allocator.rawAlloc(len, alignment, ra) orelse return null;
        \\
        \\        self.live_bytes += len;
        \\        self.peak_live_bytes = @max(self.peak_live_bytes, self.live_bytes);
        \\        return ptr;
        \\    }
        \\
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ra: usize) void {
        \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        \\        std.testing.allocator.rawFree(buf, alignment, ra);
        \\        self.live_bytes -= buf.len;
        \\    }
        \\};
        \\
        \\test "spilled rows and repeated key updates match the scalar checksum" {
        \\    const key_count = 512;
        \\    var chunks: [12]u64 = undefined;
        \\
        \\    for (0..3) |round| {
        \\        var expected: u64 = 0;
        \\        for (&chunks, 0..) |*chunk, i| {
        \\            chunk.* = round * chunks.len + i;
        \\
        \\            for (0..key_count) |k| {
        \\                const first = chunk.* + k + 1;
        \\                const second = first + first;
        \\                expected += first + second + second * (k + 1);
        \\            }
        \\        }
        \\
        \\        var counting: CountingAllocator = .{};
        \\        {
        \\            var caller_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\            defer caller_arena.deinit();
        \\
        \\            const actual = try gen.execute(&caller_arena, .{
        \\                .chunks = &chunks,
        \\                .key_count = key_count,
        \\            });
        \\            try std.testing.expectEqual(expected, actual);
        \\        }
        \\
        \\        try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\        try std.testing.expect(counting.peak_live_bytes > chunks.len * 96 * 1024);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

test "DX-69: eight parallelMap calls share tail pages without overwriting earlier results" {
    const allocator = std.testing.allocator;

    // Returning a scalar puts all eight batches in execute's temporary zx.Arena.
    const verified = try compileVerified(allocator,
        \\export type Input = { items: u64[] }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const batches: u64[][][] = [
        \\        in.items.parallelMap(x => row(x)),
        \\        in.items.parallelMap(x => row(x + 1)),
        \\        in.items.parallelMap(x => row(x + 2)),
        \\        in.items.parallelMap(x => row(x + 3)),
        \\        in.items.parallelMap(x => row(x + 4)),
        \\        in.items.parallelMap(x => row(x + 5)),
        \\        in.items.parallelMap(x => row(x + 6)),
        \\        in.items.parallelMap(x => row(x + 7))
        \\    ]
        \\
        \\    return batches.length == 8 && batches.every((rows, batch) => {
        \\        return rows.length == in.items.length && rows.every((values, i) => {
        \\            const expected = in.items[i] + batch
        \\
        \\            return values.length == 128 && values.every(v => v == expected)
        \\        })
        \\    })
        \\}
        \\
        \\function row(value: u64): u64[] {
        \\    const values: u64[] = Array.filled(128, value)
        \\
        \\    return values
        \\}
    );

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);
    try std.testing.expect(std.mem.indexOf(u8, verified.source, "zx_exec_arena.allocator()") != null);

    const runner_code = counting_runner ++
        \\test "only two worker slots can own pages, even when the arena address repeats" {
        \\    const parallel = (try std.Thread.getCpuCount()) > 1;
        \\
        \\    for (0..8) |round| {
        \\        var counting: CountingAllocator = .{};
        \\        const items = [_]u64{ round * 32, round * 32 + 16 };
        \\
        \\        {
        \\            var caller_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\            defer caller_arena.deinit();
        \\
        \\            try std.testing.expect(try gen.execute(&caller_arena, .{ .items = &items }));
        \\        }
        \\
        \\        try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\        try std.testing.expectEqual(counting.alloc_count, counting.free_count);
        \\
        \\        // Each slot needs at most 16 KiB. Allow two 64 KiB pages and small metadata.
        \\        if (parallel) {
        \\            try std.testing.expect(counting.alloc_count > 0 and counting.alloc_count <= 4);
        \\            try std.testing.expect(counting.peak_live_bytes >= 64 * 1024);
        \\            try std.testing.expect(counting.peak_live_bytes <= 144 * 1024);
        \\        }
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, verified.source, runner_code);
}

test "DX-69: generated parallelMap and WorkerSlab preserve the size and alignment partition" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = { lengths: u64[] }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const rows = in.lengths.parallelMap((length, i) => filledRow(length, i + 1))
        \\
        \\    return rows.length == in.lengths.length && rows.every((row, i) => {
        \\        const expected = i + 1
        \\
        \\        return row.length == in.lengths[i] && row.every(v => v == expected)
        \\    })
        \\}
        \\
        \\function filledRow(length: u64, value: u64): u64[] {
        \\    const row: u64[] = Array.filled(length, value)
        \\
        \\    return row
        \\}
    ;

    var analysis = try compiler.analyzeProject(allocator, &.{.{ .path = "main.zx", .source = source }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);

    const bundle = try compiler.zig.emitBundle(allocator, analysis.value.ir);

    defer bundle.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "zx_exec_arena.allocator()") != null);

    const runner_code = counting_runner ++
        \\const WorkerSlab = gen.zx_abi.zx.WorkerSlab;
        \\const expect = std.testing.expect;
        \\const expectEqual = std.testing.expectEqual;
        \\
        \\test "worker rows below, at and above 16 KiB survive until the final comparison" {
        \\    var counting: CountingAllocator = .{};
        \\    const lengths = [_]u64{ 1024, 2048, 2560, 1024, 2048, 2560 };
        \\
        \\    {
        \\        var caller_arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\        defer caller_arena.deinit();
        \\
        \\        try expect(try gen.execute(&caller_arena, .{ .lengths = &lengths }));
        \\    }
        \\
        \\    try expect(counting.peak_live_bytes >= 2 * 20480);
        \\    try expectEqual(@as(usize, 0), counting.live_bytes);
        \\    try expectEqual(counting.alloc_count, counting.free_count);
        \\}
        \\
        \\test "reset and deinit invalidate a generation even at the same address" {
        \\    var arena = gen.zx_abi.zx.Arena.init(std.testing.allocator);
        \\    const first = arena.ensureSlabGen();
        \\    try expect(first != 0);
        \\    try expectEqual(first, arena.ensureSlabGen());
        \\
        \\    arena.reset(0);
        \\    try expectEqual(@as(u64, 0), arena.slab_gen);
        \\    const second = arena.ensureSlabGen();
        \\    try expect(second != 0 and second != first);
        \\
        \\    arena.deinit();
        \\    try expectEqual(@as(u64, 0), arena.slab_gen);
        \\}
        \\
        \\test "active tail adjusts in place and retired pages only shrink" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var slab: WorkerSlab = .{ .backing = arena.allocator() };
        \\    const alloc = slab.allocator();
        \\    const ptr = alloc.rawAlloc(8192, .@"64", 0) orelse return error.OutOfMemory;
        \\    try expect(ptr == slab.buf.?);
        \\    try expect(!alloc.rawResize(ptr[0..8192], .@"64", 20480, 0));
        \\    try expect(alloc.rawRemap(ptr[0..8192], .@"64", 20480, 0) == null);
        \\    try expectEqual(@as(usize, 8192), slab.pos);
        \\
        \\    try expect(alloc.rawResize(ptr[0..8192], .@"64", 16384, 0));
        \\    try expectEqual(@as(usize, 16384), slab.pos);
        \\    try expect(alloc.rawResize(ptr[0..16384], .@"64", 8192, 0));
        \\    try expectEqual(@as(usize, 8192), slab.pos);
        \\    try expect(alloc.rawRemap(ptr[0..8192], .@"64", 16384, 0) == ptr);
        \\    try expectEqual(@as(usize, 16384), slab.pos);
        \\    try expect(alloc.rawRemap(ptr[0..16384], .@"64", 8192, 0) == ptr);
        \\    try expectEqual(@as(usize, 8192), slab.pos);
        \\
        \\    for (0..4) |_| _ = try alloc.alloc(u8, 16384);
        \\    try expect(slab.buf.? != ptr);
        \\    const pos = slab.pos;
        \\    try expect(!alloc.rawResize(ptr[0..8192], .@"64", 12288, 0));
        \\    try expect(alloc.rawRemap(ptr[0..8192], .@"64", 12288, 0) == null);
        \\    try expect(alloc.rawResize(ptr[0..8192], .@"64", 4096, 0));
        \\    try expect(alloc.rawRemap(ptr[0..4096], .@"64", 2048, 0) == ptr);
        \\    alloc.rawFree(ptr[0..2048], .@"64", 0);
        \\    try expectEqual(pos, slab.pos);
        \\}
        \\
        \\// A fixed buffer makes direct growth deterministic and records forwarded operations.
        \\const Backing = struct {
        \\    buffer: std.heap.FixedBufferAllocator,
        \\    alignment: std.mem.Alignment,
        \\    calls: [4]usize = @splat(0),
        \\
        \\    fn allocator(self: *Backing) std.mem.Allocator {
        \\        return .{ .ptr = self, .vtable = &.{
        \\            .alloc = alloc,
        \\            .resize = resize,
        \\            .remap = remap,
        \\            .free = free,
        \\        } };
        \\    }
        \\
        \\    fn record(ctx: *anyopaque, alignment: std.mem.Alignment, index: usize) std.mem.Allocator {
        \\        const self: *Backing = @ptrCast(@alignCast(ctx));
        \\        std.debug.assert(self.alignment == alignment);
        \\        self.calls[index] += 1;
        \\        return self.buffer.allocator();
        \\    }
        \\
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        \\        return record(ctx, alignment, 0).rawAlloc(len, alignment, ra);
        \\    }
        \\
        \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) bool {
        \\        return record(ctx, alignment, 1).rawResize(buf, alignment, len, ra);
        \\    }
        \\
        \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) ?[*]u8 {
        \\        return record(ctx, alignment, 2).rawRemap(buf, alignment, len, ra);
        \\    }
        \\
        \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ra: usize) void {
        \\        record(ctx, alignment, 3).rawFree(buf, alignment, ra);
        \\    }
        \\};
        \\
        \\test "direct blocks stay direct for large sizes or alignment above 64" {
        \\    var storage: [24576]u8 align(256) = undefined;
        \\
        \\    for ([_]std.mem.Alignment{ .@"64", .fromByteUnits(128), .fromByteUnits(256) }) |alignment| {
        \\        var backing: Backing = .{ .buffer = .init(&storage), .alignment = alignment };
        \\        var slab: WorkerSlab = .{ .backing = backing.allocator() };
        \\        const alloc = slab.allocator();
        \\        const large = alignment == .@"64";
        \\        const initial: usize = if (large) 20480 else 64;
        \\        const grown: usize = if (large) 24576 else 96;
        \\        const shrunk: usize = if (large) 18000 else 32;
        \\        const ptr = alloc.rawAlloc(initial, alignment, 0) orelse return error.OutOfMemory;
        \\        try expect(alignment.check(@intFromPtr(ptr)));
        \\        try expectEqual(initial, backing.buffer.end_index);
        \\
        \\        if (large) {
        \\            try expect(!alloc.rawResize(ptr[0..initial], alignment, 8192, 0));
        \\            try expect(alloc.rawRemap(ptr[0..initial], alignment, 8192, 0) == null);
        \\            try expectEqual(initial, backing.buffer.end_index);
        \\        }
        \\
        \\        try expect(alloc.rawResize(ptr[0..initial], alignment, grown, 0));
        \\        try expectEqual(grown, backing.buffer.end_index);
        \\        try expect(alloc.rawResize(ptr[0..grown], alignment, initial, 0));
        \\        try expectEqual(initial, backing.buffer.end_index);
        \\
        \\        const moved = alloc.rawRemap(ptr[0..initial], alignment, shrunk, 0) orelse return error.RemapFailed;
        \\        try expect(alignment.check(@intFromPtr(moved)));
        \\        try expectEqual(shrunk, backing.buffer.end_index);
        \\        const restored = alloc.rawRemap(moved[0..shrunk], alignment, initial, 0) orelse return error.RemapFailed;
        \\        try expectEqual(initial, backing.buffer.end_index);
        \\        alloc.rawFree(restored[0..initial], alignment, 0);
        \\
        \\        try expectEqual([_]usize{ 1, 2, 2, 1 }, backing.calls);
        \\        try expectEqual(@as(usize, 0), backing.buffer.end_index);
        \\        try expect(slab.buf == null and slab.pos == 0);
        \\    }
        \\}
    ;

    try runRunner(allocator, bundle.source, bundle.types, runner_code);
}

test "DX-49(2): parallelMap calling helper that detaches via copy uses zx_scratch_allocator" {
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
        \\        return detachRow(r)
        \\    })
        \\}
        \\
        \\function detachRow(r: Row): Row {
        \\    return {
        \\        total: r.total,
        \\        values: match { r.values.is_empty => [], _ => copy(r.values) }
        \\    }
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
        \\test "detached rows survive scratch rewind under ZXC_RT_SCRUB=1" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const bias: u64 = 13;
        \\    var items: [512]u64 = undefined;
        \\    for (&items, 0..) |*item, i| item.* = i * 5 + 2;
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

    try runGeneratedRunnerScrub(allocator, verified.source, runner_code);
}

test "DX-49(2): parallelMap calling forwarding helper without copy keeps caller arena intact" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = { items: u64[], bias: u64 }
        \\
        \\export type Row = { total: u64, values: u64[] }
        \\
        \\export type Output = Row[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.items.parallelMap(x => forwardRow(buildRow(x, in.bias)))
        \\}
        \\
        \\function forwardRow(r: Row): Row {
        \\    return r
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

    try std.testing.expect(std.mem.indexOf(u8, code, "_ = zx_scratch_allocator;") != null);

    const verified = try compileVerified(allocator, src);

    defer verified.deinit(allocator);

    try std.testing.expect(verified == .source);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "forwarded rows stay on caller arena and remain valid under ZXC_RT_SCRUB=1" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const bias: u64 = 17;
        \\    var items: [512]u64 = undefined;
        \\    for (&items, 0..) |*item, i| item.* = i * 7 + 3;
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

    try runGeneratedRunnerScrub(allocator, verified.source, runner_code);
}
