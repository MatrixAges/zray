const std = @import("std");
const compiler = @import("compiler");
const testing = std.testing;
const Source = compiler.project.Source;
const Bundle = compiler.zig.ModuleBundle;
const Inspect = *const fn (*const Bundle) anyerror!void;

// Count requests at the application's allocator boundary. Refusing in-place resizes
// makes linear growth visible even when the backing arena has spare space.
const runner =
    \\const std = @import("std");
    \\const app = @import("application");
    \\const CountingAllocator = std.testing.FailingAllocator;
    \\
    \\pub fn main(init: std.process.Init) !u8 {
    \\    const alloc = init.arena.allocator();
    \\    const args = try init.minimal.args.toSlice(alloc);
    \\    const input = try std.json.parseFromSliceLeaky(app.Input, alloc, args[1], .{ .allocate = .alloc_always });
    \\    const stdout = std.Io.File.stdout();
    \\
    \\    var counter = CountingAllocator.init(alloc, .{ .resize_fail_index = 0 });
    \\    const value = app.executeIn(counter.allocator(), input) catch |err| {
    \\        try stdout.writeStreamingAll(init.io, @errorName(err));
    \\        return 2;
    \\    };
    \\
    \\    const original = try std.json.parseFromSliceLeaky(app.Input, alloc, args[1], .{});
    \\    try std.testing.expectEqualDeep(original, input);
    \\
    \\    const json = try std.json.Stringify.valueAlloc(alloc, .{
    \\        .value = value,
    \\        .allocations = counter.allocations,
    \\    }, .{});
    \\    try stdout.writeStreamingAll(init.io, json);
    \\    return 0;
    \\}
;

fn run(alloc: std.mem.Allocator, dir: std.Io.Dir, argv: []const []const u8, exit_code: u8) ![]const u8 {
    const result = try std.process.run(alloc, testing.io, .{
        .cwd = .{ .dir = dir },
        .argv = argv,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    if (result.term != .exited or result.term.exited != exit_code) {
        std.debug.print("{s} terminated with {any}\n{s}\n{s}\n", .{ argv[0], result.term, result.stdout, result.stderr });

        return error.ChildProcessFailed;
    }

    return result.stdout;
}

fn addModule(alloc: std.mem.Allocator, dir: std.Io.Dir, argv: *std.ArrayList([]const u8), module: @FieldType(Bundle, "entry")) !void {
    const file = try std.fmt.allocPrint(alloc, "{s}.zig", .{module.name});

    try dir.writeFile(testing.io, .{ .sub_path = file, .data = module.source });
    try argv.appendSlice(alloc, &.{ "--dep", "zxc_abi" });

    for (module.imports) |name| {
        try argv.appendSlice(alloc, &.{ "--dep", name });
    }

    try argv.append(alloc, try std.fmt.allocPrint(alloc, "-M{s}={s}", .{ module.name, file }));
}

fn compileProject(sources: []const Source, inspect: ?Inspect) !testing.TmpDir {
    var analysis = try compiler.project.analyze(testing.allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print("{t} at {d}..{d}: {s}\n", .{ d.code, d.span.start, d.span.end, d.message });

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(testing.allocator, analysis.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("invalid IR: {s}\n", .{issue.message});

        return error.TestInvalidIr;
    }

    var bundle = try compiler.zig.emitModules(testing.allocator, &analysis);

    defer bundle.deinit();

    errdefer {
        std.debug.print("--- entry ---\n{s}\n", .{bundle.entry.source});
        for (bundle.modules) |mod| std.debug.print("--- {s} ---\n{s}\n", .{ mod.name, mod.source });
    }

    if (inspect) |check| try check(&bundle);

    var tmp = testing.tmpDir(.{});

    errdefer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "runner.zig", .data = runner });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "zxc_abi.zig", .data = bundle.types });

    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();
    var argv: std.ArrayList([]const u8) = .empty;

    try argv.appendSlice(alloc, &.{
        "zig",               "build-exe",   "-OReleaseSmall", "-femit-bin=runner",
        "--dep",             "application", "--dep",          "zxc_abi",
        "-Mroot=runner.zig",
    });

    try addModule(alloc, tmp.dir, &argv, bundle.entry);
    for (bundle.modules) |mod| try addModule(alloc, tmp.dir, &argv, mod);
    try argv.append(alloc, "-Mzxc_abi=zxc_abi.zig");

    _ = try run(alloc, tmp.dir, argv.items, 0);

    return tmp;
}

fn compileSingle(source: []const u8, inspect: ?Inspect) !testing.TmpDir {
    return compileProject(&.{.{ .path = "main.zx", .source = source }}, inspect);
}

fn expectRun(dir: std.Io.Dir, input: []const u8, expected: anytype, max_allocations: ?usize) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();
    const argv = &[_][]const u8{ "./runner", input };

    if (comptime @typeInfo(@TypeOf(expected)) == .error_set) {
        return testing.expectEqualStrings(@errorName(expected), try run(alloc, dir, argv, 2));
    }

    const Result = struct { value: @TypeOf(expected), allocations: usize };
    const json = try run(alloc, dir, argv, 0);

    errdefer std.debug.print("runner output: {s}\n", .{json});

    const result = try std.json.parseFromSliceLeaky(Result, alloc, json, .{});

    try testing.expectEqualDeep(expected, result.value);
    if (max_allocations) |limit| try testing.expect(result.allocations <= limit);
}

fn contains(text: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, text, needle) != null;
}

// The printer may parenthesize field receivers, callees and dereferences.
fn compact(alloc: std.mem.Allocator, source: []const u8) ![]const u8 {
    const buf = try alloc.alloc(u8, source.len);
    var n: usize = 0;

    for (source) |c| {
        if (c == '(' or c == ')' or c == ' ' or c == '\t') continue;

        buf[n] = c;
        n += 1;
    }

    return buf[0..n];
}

fn sliceParameter(source: []const u8, types: []const u8) ?usize {
    var offset: usize = 0;

    while (std.mem.indexOfPos(u8, source, offset, ":*")) |param| {
        offset = param + 2;

        const end = std.mem.indexOfScalar(u8, source[offset..], ',') orelse break;
        const pointer = source[offset..][0..end];
        const name = if (std.mem.startsWith(u8, pointer, "zx_abi.")) pointer["zx_abi.".len..] else pointer;

        if (std.mem.eql(u8, name, "zx.Sliceu64")) return param;

        var declarations = std.mem.splitSequence(u8, types, "pubconst");

        _ = declarations.next();

        while (declarations.next()) |decl| {
            if (!std.mem.startsWith(u8, decl, name)) continue;

            const rhs = decl[name.len..];

            if (std.mem.startsWith(u8, rhs, "=zx.Sliceu64;") or
                std.mem.startsWith(u8, rhs, "=zx_abi.zx.Sliceu64;")) return param;
        }
    }

    return null;
}

fn expectPointerResult(bundle: *const Bundle, result: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const types = try compact(arena.allocator(), bundle.types);

    for (bundle.modules) |mod| {
        var lines = std.mem.splitScalar(u8, try compact(arena.allocator(), mod.source), '\n');

        while (lines.next()) |line| {
            if (!contains(line, "fncall") or sliceParameter(line, types) == null or !contains(line, ":*u64")) continue;

            const bang = std.mem.lastIndexOfScalar(u8, line, '!') orelse continue;

            if (std.mem.eql(u8, std.mem.trimEnd(u8, line[bang + 1 ..], "{"), result)) return;
        }
    }

    return error.MissingMutPointerSignature;
}

fn checkPrivate(bundle: *const Bundle) !void {
    try expectPointerResult(bundle, "u32");
    try expectPointerResult(bundle, "u64");
}

fn checkExport(bundle: *const Bundle) !void {
    try expectPointerResult(bundle, "u32");
}

const Nodes = struct { nodes: []const u64, rng: u64, last_id: u32 };

test "MVS-3: private mut calls update loop fields and exclusive locals with scalar returns" {
    var tmp = try compileSingle(
        \\export type Input = { count: u64, budget: u64 }
        \\export type Output = { nodes: u64[], rng: u64, last_id: u32 }
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: u64[] = []
        \\    const zero_id: u32 = 0
        \\
        \\    const res = loop({ i: 0, nodes: init_nodes, rng: 1, last_id: zero_id }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.last_id = buildNode(mut s.nodes, mut s.rng, in.budget)
        \\            s.i += 1
        \\        },
        \\        return: s => ({ nodes: s.nodes, rng: s.rng, last_id: s.last_id })
        \\    })
        \\
        \\    const local_nodes: u64[] = [10, 20]
        \\    const local_rng: u64 = 7
        \\    const extra = bumpBoth(mut local_nodes, mut local_rng)
        \\    bumpSeed(mut local_rng)
        \\
        \\    return {
        \\        nodes: res.nodes.concat(local_nodes).value,
        \\        rng: res.rng + local_rng + extra,
        \\        last_id: res.last_id
        \\    }
        \\}
        \\
        \\function buildNode(mut nodes: u64[], mut rng: u64, budget: u64): u32 {
        \\    rng = rng * 3 +% 1
        \\    const id = nodes.length.trunc_u32
        \\    nodes = nodes.push(rng + budget).value
        \\
        \\    return id
        \\}
        \\
        \\function bumpBoth(mut nodes: u64[], mut rng: u64): u64 {
        \\    nodes = nodes.push(rng).value
        \\    rng += 1
        \\
        \\    return rng
        \\}
        \\
        \\function bumpSeed(mut seed: u64): void {
        \\    seed += 2
        \\}
    , checkPrivate);

    defer tmp.cleanup();

    try expectRun(tmp.dir, "{\"count\":3,\"budget\":4}", Nodes{
        .nodes = &.{ 8, 17, 44, 10, 20, 7 },
        .rng = 58,
        .last_id = 2,
    }, null);
}

test "MVS-3: exported mut calls through a direct import and a barrel" {
    const step =
        \\export default function step(mut nodes: u64[], mut rng: u64): u32 {
        \\    rng = rng +% 3
        \\    const id = nodes.length.trunc_u32
        \\    nodes = nodes.push(rng).value
        \\
        \\    return id
        \\}
    ;

    var tmp = try compileProject(&.{
        .{ .path = "step.zx", .source = step },
        .{ .path = "mod/step.zx", .source = step },
        .{ .path = "mod/index.zx", .source = "export { default as step } from \"./step\"" },
        .{ .path = "main.zx", .source =
        \\import direct from "./step"
        \\import { step } from "./mod"
        \\
        \\export type Input = u64
        \\export type Output = { nodes: u64[], rng: u64, id: u32 }
        \\
        \\export default function (in: Input): Output {
        \\    const nodes: u64[] = []
        \\    const rng = in + 1
        \\    const first = direct(mut nodes, mut rng)
        \\    const second = step(mut nodes, mut rng)
        \\
        \\    return { nodes, rng, id: first + second }
        \\}
        },
    }, checkExport);

    defer tmp.cleanup();

    const Result = struct { nodes: []const u64, rng: u64, id: u32 };

    try expectRun(tmp.dir, "5", Result{ .nodes = &.{ 9, 12 }, .rng = 12, .id = 1 }, null);
}

fn checkForwarding(bundle: *const Bundle) !void {
    try checkExport(bundle);

    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const types = try compact(arena.allocator(), bundle.types);

    for (bundle.modules) |mod| {
        const source = try compact(arena.allocator(), mod.source);
        const param = sliceParameter(source, types) orelse continue;
        const start = std.mem.lastIndexOfScalar(u8, source[0..param], ',') orelse continue;
        const name = source[start + 1 .. param];
        const address = try std.fmt.allocPrint(arena.allocator(), "&{s}.*", .{name});

        try testing.expect(!contains(source, address));

        // Both leaf calls take the same pointer, with the current rng passed by value.
        const argument = try std.fmt.allocPrint(arena.allocator(), ",{s},", .{name});
        var calls: usize = 0;
        var lines = std.mem.splitScalar(u8, source[param..], '\n');

        while (lines.next()) |line| {
            if (contains(line, ".call") and contains(line, argument)) calls += 1;
        }

        if (calls == 2) return;
    }

    return error.MissingDirectMutForwarding;
}

test "MVS-3: Scale A forwards both spellings and nested projected fields" {
    var tmp = try compileSingle(
        \\export type NodeItem = { count: u64, items: u64[] }
        \\export type Input = { slot: u64, value: u64 }
        \\export type Output = { leaves: u64[], rng: u64, id: u32, node: NodeItem }
        \\
        \\export default function (in: Input): Output {
        \\    const leaves: u64[] = []
        \\    const rng: u64 = 1
        \\    const id = buildNode(mut leaves, mut rng, in.value)
        \\
        \\    const nodes: NodeItem[] = [{ count: 0, items: [1] }]
        \\    const updated = loop({ i: 0, nodes }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            mut node = s.nodes[in.slot]
        \\
        \\            bumpNode(node, in.value)
        \\            appendItem(node.items, in.value)
        \\            s.i += 1
        \\        },
        \\        return: s => s.nodes[in.slot]
        \\    })
        \\
        \\    return { leaves, rng, id, node: updated }
        \\}
        \\
        \\function buildNode(mut nodes: u64[], mut rng: u64, budget: u64): u32 {
        \\    rng += budget
        \\    const first = appendLeaf(nodes, rng)
        \\    const second = appendLeaf(mut nodes, rng)
        \\
        \\    return first + second
        \\}
        \\
        \\function appendLeaf(mut nodes: u64[], rng: u64): u32 {
        \\    const id = nodes.length.trunc_u32
        \\    nodes = nodes.push(rng).value
        \\
        \\    return id
        \\}
        \\
        \\function bumpNode(mut node: NodeItem, delta: u64): void {
        \\    node.count += delta
        \\}
        \\
        \\function appendItem(mut items: u64[], val: u64): void {
        \\    items = items.push(val).value
        \\}
    , checkForwarding);

    defer tmp.cleanup();

    const Result = struct {
        leaves: []const u64,
        rng: u64,
        id: u32,
        node: struct { count: u64, items: []const u64 },
    };

    try expectRun(tmp.dir, "{\"slot\":0,\"value\":7}", Result{
        .leaves = &.{ 8, 8 },
        .rng = 8,
        .id = 1,
        .node = .{ .count = 14, .items = &.{ 1, 7, 7 } },
    }, null);
}

fn checkMapSlots(bundle: *const Bundle) !void {
    try testing.expect(contains(bundle.types, "fn getOrPutDefaultEntry("));
    try testing.expect(contains(bundle.types, "fn getOrPutDefaultPtr("));

    const entry = bundle.entry.source;

    try testing.expect(contains(entry, ".getOrPutDefaultEntry("));
    try testing.expect(contains(entry, ".getOrPutDefaultPtr("));
    try testing.expect(!contains(entry, ".set("));
}

test "MVS-3: Map slots survive rehash, grow buckets and release the borrow before size and get" {
    var tmp = try compileSingle(
        \\export type Input = { keys: string[], rounds: u64 }
        \\export type Output = { acc: u64, bucket: u64[], count: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const empty: Map<string, u64[]> = Map.empty()
        \\    const limit = in.keys.length * in.rounds
        \\
        \\    const result = loop({ i: 0, m: empty, acc: 0 }, {
        \\        while: s => s.i < limit,
        \\        next: s => {
        \\            const k = in.keys[s.i % in.keys.length]
        \\            const val = s.i + 1
        \\            mut bucket = s.m.get(k) ?? []
        \\
        \\            bucket = bucket.push(val).value
        \\            bucket[0] = bucket[0] +% val
        \\
        \\            s.acc += s.m.size
        \\            s.i += 1
        \\        },
        \\        return: s => ({ acc: s.acc, bucket: s.m.get("a").or_empty })
        \\    })
        \\
        \\    const counts: Map<string, u64> = Map.empty()
        \\    const count = loop({ i: 0, m: counts }, {
        \\        while: s => s.i < limit,
        \\        next: s => {
        \\            const k = in.keys[s.i % in.keys.length]
        \\            mut cnt = s.m.get(k) ?? 0
        \\
        \\            cnt += 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.m.get("a").or_zero
        \\    })
        \\
        \\    return { acc: result.acc, bucket: result.bucket, count }
        \\}
    , checkMapSlots);

    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();
    var keys: [120][]const u8 = undefined;
    keys[0] = "a";

    for (keys[1..], 1..) |*key, i| key.* = try std.fmt.allocPrint(alloc, "key-{d}", .{i});

    const input = try std.json.Stringify.valueAlloc(alloc, .{ .keys = &keys, .rounds = 16 }, .{});
    const Result = struct { acc: u64, bucket: []const u64, count: u64 };

    // The first pass sees sizes 1..120. Every later update sees all 120 keys.
    try expectRun(tmp.dir, input, Result{
        .acc = 120 * 121 / 2 + 15 * 120 * 120,
        .bucket = &.{ 14417, 121, 241, 361, 481, 601, 721, 841, 961, 1081, 1201, 1321, 1441, 1561, 1681, 1801 },
        .count = 16,
    }, null);
}

fn checkProjection(bundle: *const Bundle) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const entry = try compact(arena.allocator(), bundle.entry.source);
    const guard = std.mem.indexOf(u8, entry, ".cap==0") orelse return error.MissingReadOnlyGuard;
    const promotion = std.mem.indexOfPos(u8, entry, guard, ".reserveExclusive") orelse return error.MissingPromotion;

    try testing.expect(contains(entry[promotion..], ".ptr["));
}

test "MVS-3: nested literal projections promote read-only slices, copy isolates input and bounds errors propagate" {
    var tmp = try compileSingle(
        \\export type Row = { items: u64[] }
        \\export type Input = { items: u64[], out_of_bounds: bool }
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.out_of_bounds) {
        \\        const nodes: Row[] = [{ items: [1] }]
        \\
        \\        return loop({ i: 0, nodes }, {
        \\            while: s => s.i < 1,
        \\            next: s => {
        \\                mut node = s.nodes[99]
        \\                node.items = [2]
        \\                s.i += 1
        \\            },
        \\            return: s => s.i
        \\        })
        \\    }
        \\
        \\    const grid: Row[] = [{ items: [1, 2] }]
        \\    mut row = grid[0]
        \\    mut cell = row.items[1]
        \\
        \\    cell += 1
        \\
        \\    const cloned = copy(in.items)
        \\    mut first = cloned[0]
        \\    first += 10
        \\
        \\    if (cloned[0] != in.items[0] + 10) {
        \\        throw error.BadCopy
        \\    }
        \\
        \\    return grid[0].items[1]
        \\}
    , checkProjection);

    defer tmp.cleanup();

    try expectRun(tmp.dir, "{\"items\":[7,8],\"out_of_bounds\":false}", @as(u64, 3), null);
    try expectRun(tmp.dir, "{\"items\":[7,8],\"out_of_bounds\":true}", error.IndexOutOfBounds, null);
}

test "MVS-3: one mutable tuple is distinct from two parameters with a mutable first argument" {
    var tmp = try compileSingle(
        \\export type Input = u64
        \\export type Output = { left: u64, right: u64, swapped: u64, a: u64, bumped: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const pair: [u64, u64] = [in, 9]
        \\    const swapped = swapPair(mut pair)
        \\
        \\    const a: u64 = in + 1
        \\    const bumped = bumpFirst(mut a, pair.value)
        \\
        \\    return {
        \\        left: pair.value,
        \\        right: pair.part,
        \\        swapped,
        \\        a,
        \\        bumped
        \\    }
        \\}
        \\
        \\function swapPair(mut pair: [u64, u64]): u64 {
        \\    pair = [pair.part, pair.value]
        \\
        \\    return pair.value * 10 + pair.part
        \\}
        \\
        \\function bumpFirst(mut a: u64, b: u64): u64 {
        \\    a += b
        \\
        \\    return a * 2
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct { left: u64, right: u64, swapped: u64, a: u64, bumped: u64 };

    try expectRun(tmp.dir, "4", Result{ .left = 9, .right = 4, .swapped = 94, .a = 14, .bumped = 28 }, null);
}

test "MVS-3: CountingAllocator bounds geometric growth of a mut slice and one Map bucket" {
    var tmp = try compileSingle(
        \\export type Input = { count: u64, bucket: bool }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    if (in.bucket) {
        \\        const empty: Map<string, u64[]> = Map.empty()
        \\        const k = "same"
        \\
        \\        return loop({ i: 0, m: empty }, {
        \\            while: s => s.i < in.count,
        \\            next: s => {
        \\                mut bucket = s.m.get(k) ?? []
        \\                bucket = bucket.push(s.i).value
        \\                s.i += 1
        \\            },
        \\            return: s => s.m.get(k).or_empty
        \\        })
        \\    }
        \\
        \\    const nodes: u64[] = []
        \\
        \\    return loop({ i: 0, nodes }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            appendOne(mut s.nodes, s.i)
        \\            s.i += 1
        \\        },
        \\        return: s => s.nodes
        \\    })
        \\}
        \\
        \\function appendOne(mut nodes: u64[], i: u64): void {
        \\    nodes = nodes.push(i).value
        \\}
    , null);

    defer tmp.cleanup();

    var values: [64]u64 = undefined;

    for (&values, 0..) |*value, i| value.* = i;
    try expectRun(tmp.dir, "{\"count\":64,\"bucket\":false}", values, 10);
    try expectRun(tmp.dir, "{\"count\":64,\"bucket\":true}", values, 12);
}
