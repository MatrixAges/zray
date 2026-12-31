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

    return compileBundle(&bundle, inspect);
}

fn compileBundle(bundle: *const Bundle, inspect: ?Inspect) !testing.TmpDir {
    errdefer {
        std.debug.print("--- entry ---\n{s}\n", .{bundle.entry.source});
        for (bundle.modules) |mod| std.debug.print("--- {s} ---\n{s}\n", .{ mod.name, mod.source });
    }

    if (inspect) |check| try check(bundle);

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

fn checkGuardedMutation(bundle: *const Bundle) !void {
    var promotions: usize = 0;

    for (bundle.modules) |mod| {
        try testing.expect(!contains(mod.source, "IndexOutOfBounds"));

        promotions += std.mem.count(u8, mod.source, "reserveExclusive");
    }

    try testing.expect(promotions >= 2);
}

test "guarded masked projections and mut writes skip bounds checks and promote literal storage" {
    var tmp = try compileSingle(
        \\export type Slot = { tag: u64, sum: u64 }
        \\export type Cache = { fslots: Slot[] }
        \\export type Input = { count: u64, hash: u64 }
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return accumulate(in.count, in.hash)
        \\}
        \\
        \\function accumulate(count: u64, h: u64): u64[] {
        \\    const empty: Slot = { tag: 1, sum: 0 }
        \\    const cache: Cache = { fslots: Array.filled(count, empty) }
        \\
        \\    if (cache.fslots.length < 32) {
        \\        throw error.Bad
        \\    }
        \\
        \\    const arr: u64[] = [
        \\        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        \\        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        \\    ]
        \\
        \\    return loop({ i: 0, cache, arr }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            mut slot = s.cache.fslots[(h >> 17) & 31]
        \\
        \\            slot.sum += s.i + 1
        \\            const val = slot.sum
        \\
        \\            put(mut s.arr, h, val)
        \\            s.i += 1
        \\        },
        \\        return: s => s.arr
        \\    })
        \\}
        \\
        \\function put(mut arr: u64[], h: u64, val: u64): void {
        \\    if (arr.length < 32) {
        \\        throw error.Bad
        \\    }
        \\
        \\    arr[(h >> 17) & 31] = val
        \\}
    , checkGuardedMutation);

    defer tmp.cleanup();

    var expected: [32]u64 = @splat(0);
    expected[31] = 6;

    try expectRun(tmp.dir, "{\"count\":32,\"hash\":4063232}", expected, null);
    try expectRun(tmp.dir, "{\"count\":31,\"hash\":4063232}", error.Bad, null);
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

fn checkMutNotInlined(bundle: *const Bundle) !void {
    var saw_mut_module = false;

    for (bundle.modules) |mod| {
        if (contains(mod.source, "*zx_abi.val_")) {
            saw_mut_module = true;

            try testing.expect(!contains(mod.source, "pub inline fn callValue("));
        }
    }

    try testing.expect(saw_mut_module);
}

test "MVS-6: mut helpers are not force-inlined and chain nested slice pushes cleanly" {
    var tmp = try compileSingle(
        \\export type Ctx = { tags: u8[], offsets: u32[], names: string[] }
        \\export type Input = { count: u64, label: string }
        \\export type Output = Ctx
        \\
        \\export default function (in: Input): Output {
        \\    const ctx: Ctx = { tags: [], offsets: [], names: [] }
        \\
        \\    emitPair(mut ctx, 0, in.label, "tail")
        \\    emitPair(mut ctx, 20, "next", in.label)
        \\
        \\    return loop({ i: 0, ctx }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            emitPair(mut s.ctx, (s.i.trunc_u32 + 2) * 20, in.label, "loop")
        \\            s.i += 1
        \\        },
        \\        return: s => s.ctx
        \\    })
        \\}
        \\
        \\function emitPair(mut ctx: Ctx, base: u32, first: string, second: string): void {
        \\    pushField(mut ctx, 1, base, first)
        \\    pushField(mut ctx, 2, base + 10, second)
        \\}
        \\
        \\function pushField(mut ctx: Ctx, tag: u8, off: u32, name: string): void {
        \\    pushTag(mut ctx, tag)
        \\    ctx.offsets = ctx.offsets.push(off).value
        \\    ctx.names = ctx.names.push(name).value
        \\}
        \\
        \\function pushTag(mut ctx: Ctx, tag: u8): void {
        \\    ctx.tags = ctx.tags.push(tag).value
        \\}
    , checkMutNotInlined);

    defer tmp.cleanup();

    const Result = struct {
        tags: []const u8,
        offsets: []const u32,
        names: []const []const u8,
    };

    try expectRun(tmp.dir, "{\"count\":1,\"label\":\"head\"}", Result{
        .tags = &.{ 1, 2, 1, 2, 1, 2 },
        .offsets = &.{ 0, 10, 20, 30, 40, 50 },
        .names = &.{ "head", "tail", "next", "head", "head", "loop" },
    }, null);
}

test "MVS-6: mutating a struct with string[] or u8[][] field does not inject OutOfMemory into read-only readers" {
    var tmp = try compileSingle(
        \\export type Builder = { items: string[], rows: u8[][], total: u64 }
        \\export type Input = { tags: string[], rows: u8[][], label: string, count: u64 }
        \\export type Output = { first_byte: u8, row_byte: u8, read: string, total: u64, items: string[] }
        \\
        \\export default function (in: Input): Output {
        \\    const first_byte = firstTagByte(in.tags, 0)
        \\    const row_byte = firstRowByte(in.rows, 0)
        \\    const read = readTag(in.tags, 0)
        \\    const init: Builder = { items: [], rows: [], total: 0 }
        \\
        \\    const built = loop({ i: 0, b: init }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            appendLabel(mut s.b, in.label)
        \\            s.i += 1
        \\        },
        \\        return: s => s.b
        \\    })
        \\
        \\    return {
        \\        first_byte,
        \\        row_byte,
        \\        read,
        \\        total: built.total,
        \\        items: built.items
        \\    }
        \\}
        \\
        \\function firstTagByte(tags: string[], idx: u64): u8 {
        \\    return tags[idx].bytes[0]
        \\}
        \\
        \\function firstRowByte(rows: u8[][], idx: u64): u8 {
        \\    return rows[idx][0]
        \\}
        \\
        \\function readTag(tags: string[], idx: u64): string {
        \\    return tags[idx]
        \\}
        \\
        \\function appendLabel(mut b: Builder, label: string): void {
        \\    b.items = b.items.push(label).value
        \\    b.rows = b.rows.push(label.bytes).value
        \\    b.total += b.items.length
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct {
        first_byte: u8,
        row_byte: u8,
        read: []const u8,
        total: u64,
        items: []const []const u8,
    };

    try expectRun(tmp.dir, "{\"tags\":[\"alpha\",\"beta\"],\"rows\":[[66],[67]],\"label\":\"tag\",\"count\":3}", Result{
        .first_byte = 'a',
        .row_byte = 66,
        .read = "alpha",
        .total = 6,
        .items = &.{ "tag", "tag", "tag" },
    }, null);

    try expectRun(tmp.dir, "{\"tags\":[],\"rows\":[[66]],\"label\":\"tag\",\"count\":1}", error.IndexOutOfBounds, null);
    try expectRun(tmp.dir, "{\"tags\":[\"alpha\"],\"rows\":[],\"label\":\"tag\",\"count\":1}", error.IndexOutOfBounds, null);
}

test "MVS-6: wide mut struct (>7 fields) duplicated in output and stored in list literal compiles cleanly" {
    var tmp = try compileSingle(
        \\export type Wide = {
        \\    f0: u32[],
        \\    f1: u32[],
        \\    f2: u32[],
        \\    f3: u32[],
        \\    f4: u32[],
        \\    f5: u32[],
        \\    f6: u32[],
        \\    f7: u32[],
        \\    f8: u32[],
        \\    f9: u32[]
        \\}
        \\
        \\export type Input = { x: u32, y: u32 }
        \\
        \\export type Output = { first: Wide, second: Wide, count: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const w1: Wide = {
        \\        f0: [],
        \\        f1: [],
        \\        f2: [],
        \\        f3: [],
        \\        f4: [],
        \\        f5: [],
        \\        f6: [],
        \\        f7: [],
        \\        f8: [],
        \\        f9: []
        \\    }
        \\    const w2: Wide = {
        \\        f0: [1],
        \\        f1: [],
        \\        f2: [],
        \\        f3: [],
        \\        f4: [],
        \\        f5: [],
        \\        f6: [],
        \\        f7: [],
        \\        f8: [],
        \\        f9: []
        \\    }
        \\
        \\    bumpWide(mut w1, in.x, in.y)
        \\    bumpWide(mut w2, in.x + 1, in.y + 1)
        \\
        \\    const rows: Wide[] = [w1, w2]
        \\
        \\    return {
        \\        first: w1,
        \\        second: w2,
        \\        count: rows.length + rows[0].f0.length
        \\    }
        \\}
        \\
        \\function bumpWide(mut w: Wide, x: u32, y: u32): void {
        \\    w.f0 = w.f0.push(x).value
        \\    w.f4 = w.f4.push(y).value
        \\    w.f9 = w.f9.push(x + y).value
        \\}
    , null);

    defer tmp.cleanup();

    const WideResult = struct {
        f0: []const u32,
        f1: []const u32,
        f2: []const u32,
        f3: []const u32,
        f4: []const u32,
        f5: []const u32,
        f6: []const u32,
        f7: []const u32,
        f8: []const u32,
        f9: []const u32,
    };

    const Result = struct {
        first: WideResult,
        second: WideResult,
        count: u64,
    };

    try expectRun(tmp.dir, "{\"x\":10,\"y\":20}", Result{
        .first = .{
            .f0 = &.{10},
            .f1 = &.{},
            .f2 = &.{},
            .f3 = &.{},
            .f4 = &.{20},
            .f5 = &.{},
            .f6 = &.{},
            .f7 = &.{},
            .f8 = &.{},
            .f9 = &.{30},
        },
        .second = .{
            .f0 = &.{ 1, 11 },
            .f1 = &.{},
            .f2 = &.{},
            .f3 = &.{},
            .f4 = &.{21},
            .f5 = &.{},
            .f6 = &.{},
            .f7 = &.{},
            .f8 = &.{},
            .f9 = &.{32},
        },
        .count = 3,
    }, null);
}

test "MVS-6: internal hidden u8[][] and u32[][] in mut builder do not inject OutOfMemory into frozen read-only readers" {
    var tmp = try compileSingle(
        \\export type FrozenAst = {
        \\    rows: u8[][],
        \\    nums: u32[][],
        \\    opt_rows: (u8[][]?)[],
        \\    f0: u32[],
        \\    f1: u32[],
        \\    f2: u32[],
        \\    f3: u32[],
        \\    f4: u32[],
        \\    f5: u32[]
        \\}
        \\
        \\export type Builder = { rows: u8[][], nums: u32[][], total: u64 }
        \\export type Input = { count: u64, label: string, idx: u64, oob: bool }
        \\export type Output = { byte: u8, num: u32, opt_len: u64, built_len: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const init: Builder = { rows: [], nums: [], total: 0 }
        \\    const built = loop({ i: 0, b: init }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            appendRows(mut s.b, in.label, s.i.trunc_u32)
        \\            s.i += 1
        \\        },
        \\        return: s => s.b
        \\    })
        \\
        \\    const ast: FrozenAst = {
        \\        rows: [in.label.bytes, "zx".bytes],
        \\        nums: [[11, 22], [33]],
        \\        opt_rows: [["ok".bytes, "hi".bytes], null],
        \\        f0: [],
        \\        f1: [],
        \\        f2: [],
        \\        f3: [],
        \\        f4: [],
        \\        f5: []
        \\    }
        \\
        \\    const pair = readAstPair(ast, in.oob ? 99 : in.idx)
        \\    const opt_len = readOptRowLen(ast, in.idx)
        \\
        \\    return {
        \\        byte: pair.byte,
        \\        num: pair.num,
        \\        opt_len,
        \\        built_len: built.rows.length
        \\    }
        \\}
        \\
        \\function appendRows(mut b: Builder, label: string, n: u32): void {
        \\    b.rows = b.rows.push(label.bytes).value
        \\    b.nums = b.nums.push([n]).value
        \\    b.total += 1
        \\}
        \\
        \\function readAstPair(ast: FrozenAst, idx: u64): { byte: u8, num: u32 } {
        \\    const rows = ast.rows
        \\    const nums = ast.nums
        \\
        \\    return { byte: rows[idx][0], num: nums[idx][0] }
        \\}
        \\
        \\function readOptRowLen(ast: FrozenAst, idx: u64): u64 {
        \\    const opt = ast.opt_rows[idx] ?? []
        \\
        \\    return opt.length
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct {
        byte: u8,
        num: u32,
        opt_len: u64,
        built_len: u64,
    };

    try expectRun(tmp.dir, "{\"count\":3,\"label\":\"hi\",\"idx\":0,\"oob\":false}", Result{
        .byte = 'h',
        .num = 11,
        .opt_len = 2,
        .built_len = 3,
    }, null);

    try expectRun(tmp.dir, "{\"count\":3,\"label\":\"hi\",\"idx\":1,\"oob\":false}", Result{
        .byte = 'z',
        .num = 33,
        .opt_len = 0,
        .built_len = 3,
    }, null);

    try expectRun(tmp.dir, "{\"count\":3,\"label\":\"hi\",\"idx\":0,\"oob\":true}", error.IndexOutOfBounds, null);
}

test "MVS-6: mut indexing into nested u8[][] promotes inner slice in place with bounded allocations" {
    var tmp = try compileSingle(
        \\export type Input = { count: u64, slot: u64, seed: u8 }
        \\export type Output = { first: u8[], second: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\    const grid: u8[][] = [[in.seed], [9]]
        \\    const res = loop({ i: 0, grid }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            pushByte(mut s.grid[in.slot], (in.seed +% s.i.trunc_u8))
        \\            s.i += 1
        \\        },
        \\        return: s => s.grid
        \\    })
        \\
        \\    return { first: res[0], second: res[1] }
        \\}
        \\
        \\function pushByte(mut row: u8[], val: u8): void {
        \\    row = row.push(val).value
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct {
        first: []const u8,
        second: []const u8,
    };

    var expected_first: [33]u8 = undefined;

    expected_first[0] = 5;

    for (0..32) |i| expected_first[i + 1] = 5 +% @as(u8, @intCast(i));

    try expectRun(tmp.dir, "{\"count\":32,\"slot\":0,\"seed\":5}", Result{
        .first = &expected_first,
        .second = &.{9},
    }, 16);

    var expected_second: [33]u8 = undefined;

    expected_second[0] = 9;

    for (0..32) |i| expected_second[i + 1] = 5 +% @as(u8, @intCast(i));

    try expectRun(tmp.dir, "{\"count\":32,\"slot\":1,\"seed\":5}", Result{
        .first = &.{5},
        .second = &expected_second,
    }, 16);
}

fn checkNoScratchListLiteralToMut(bundle: *const Bundle) !void {
    if (contains(bundle.entry.source, ".dupe(u32")) {
        try testing.expect(!contains(bundle.entry.source, "zx_scratch_allocator.dupe(u32"));
    }

    for (bundle.modules) |mod| {
        if (contains(mod.source, ".dupe(u32")) {
            try testing.expect(!contains(mod.source, "zx_scratch_allocator.dupe(u32"));
        }
    }
}

test "MVS-6: fresh slice passed to mut helper returning scalar does not dangle in scratch arena" {
    var tmp = try compileSingle(
        \\export type Ctx = { args: u32[][], names: string[] }
        \\export type Input = { labels: string[], parts: string[] }
        \\export type Output = { roots: u32[], arg_count: u64, first_arg: u32, name_count: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const init_ctx: Ctx = { args: [], names: [] }
        \\    const init_roots: u32[] = []
        \\
        \\    const built = loop({ i: 0, ctx: init_ctx, roots: init_roots }, {
        \\        while: s => s.i < in.labels.length,
        \\        next: s => {
        \\            const root = emitPair(mut s.ctx, in.labels[s.i], in.parts)
        \\
        \\            s.roots = s.roots.push(root).value
        \\            s.i += 1
        \\        },
        \\        return: s => ({ ctx: s.ctx, roots: s.roots })
        \\    })
        \\
        \\    return {
        \\        roots: built.roots,
        \\        arg_count: built.ctx.args.length,
        \\        first_arg: built.ctx.args[0][0],
        \\        name_count: built.ctx.names.length
        \\    }
        \\}
        \\
        \\function pushArgs(mut ctx: Ctx, args: u32[]): u32 {
        \\    ctx.args = ctx.args.push(args).value
        \\
        \\    return args[0]
        \\}
        \\
        \\function emitPair(mut ctx: Ctx, label: string, parts: string[]): u32 {
        \\    const id = ctx.names.length.trunc_u32
        \\
        \\    ctx.names = ctx.names.push(label).value
        \\
        \\    const root = pushArgs(ctx, [id])
        \\    const empty_items: string[] = []
        \\
        \\    const added = loop({ i: 0, items: empty_items }, {
        \\        while: s => s.i < parts.length,
        \\        next: s => {
        \\            s.items = s.items.push(parts[s.i]).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.items
        \\    })
        \\
        \\    ctx.names = ctx.names.concat(added).value
        \\
        \\    return root
        \\}
    , checkNoScratchListLiteralToMut);

    defer tmp.cleanup();

    const Result = struct {
        roots: []const u32,
        arg_count: u64,
        first_arg: u32,
        name_count: u64,
    };

    try expectRun(tmp.dir, "{\"labels\":[\"alpha\",\"beta\",\"gamma\"],\"parts\":[\"p1\",\"p2\"]}", Result{
        .roots = &.{ 0, 3, 6 },
        .arg_count = 3,
        .first_arg = 0,
        .name_count = 9,
    }, null);
}

test "DX-65: entry whose only growth is MutProject map get-or-put compiles and runs" {
    var tmp = try compileSingle(
        \\export type Input = { keys: string[] }
        \\export type Output = { unique: u64, total_a: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const m: Map<string, u64> = Map.empty()
        \\
        \\    return loop({ i: 0, m }, {
        \\        while: s => s.i < in.keys.length,
        \\        next: s => {
        \\            mut cnt = s.m.get(in.keys[s.i]) ?? 0
        \\
        \\            cnt += 1
        \\            s.i += 1
        \\        },
        \\        return: s => ({ unique: s.m.size, total_a: s.m.get("a").or_zero })
        \\    })
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct {
        unique: u64,
        total_a: u64,
    };

    try expectRun(tmp.dir, "{\"keys\":[]}", Result{
        .unique = 0,
        .total_a = 0,
    }, null);

    try expectRun(tmp.dir, "{\"keys\":[\"a\",\"b\",\"a\",\"c\",\"a\",\"b\"]}", Result{
        .unique = 3,
        .total_a = 3,
    }, null);

    try expectRun(
        tmp.dir,
        "{\"keys\":[\"a\",\"b\",\"c\",\"d\",\"e\",\"f\",\"g\",\"h\",\"i\",\"j\",\"k\",\"l\",\"m\",\"n\",\"o\",\"p\",\"q\",\"a\"]}",
        Result{
            .unique = 17,
            .total_a = 2,
        },
        null,
    );
}

test "DX-66: public port u8[][] indexed via mut copy preserves ABI and does not inject OutOfMemory into read-only helper" {
    var tmp = try compileSingle(
        \\export type Input = { grid: u8[][], slot: u64, extra: u8 }
        \\export type Output = { read_byte: u8, updated: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\    const first = readFirstByte(in.grid, in.slot)
        \\    const copied = copy(in.grid)
        \\
        \\    const built = loop({ i: 0, g: copied }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            pushByte(mut s.g[in.slot], in.extra)
        \\            s.i += 1
        \\        },
        \\        return: s => s.g
        \\    })
        \\
        \\    return { read_byte: first, updated: built[in.slot] }
        \\}
        \\
        \\function readFirstByte(grid: u8[][], idx: u64): u8 {
        \\    return grid[idx][0]
        \\}
        \\
        \\function pushByte(mut row: u8[], val: u8): void {
        \\    row = row.push(val).value
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct {
        read_byte: u8,
        updated: []const u8,
    };

    try expectRun(tmp.dir, "{\"grid\":[[10,20],[30]],\"slot\":1,\"extra\":99}", Result{
        .read_byte = 30,
        .updated = &.{ 30, 99, 99 },
    }, null);

    try expectRun(tmp.dir, "{\"grid\":[[10,20],[30]],\"slot\":0,\"extra\":7}", Result{
        .read_byte = 10,
        .updated = &.{ 10, 20, 7, 7 },
    }, null);

    try expectRun(tmp.dir, "{\"grid\":[[10,20],[30]],\"slot\":5,\"extra\":99}", error.IndexOutOfBounds, null);
}

fn checkWorkerTableViews(bundle: *const Bundle) !void {
    const allocator = testing.allocator;
    const source = try allocator.dupeSentinel(u8, bundle.entry.source, 0);

    defer allocator.free(source);

    var tree = try std.zig.Ast.parse(allocator, source, .{});

    defer tree.deinit(allocator);

    try testing.expectEqual(@as(usize, 0), tree.errors.len);

    var saw_worker = false;
    var saw_merge = false;
    var saw_view = false;

    // The private builder allocates the slots once. Neither boundary should rebuild them.
    for (0..tree.nodes.len) |i| {
        const node: std.zig.Ast.Node.Index = @fromBackingInt(@intCast(i));
        const function = tree.nodeTag(node) == .fn_decl;

        if (!function and tree.fullWhile(node) == null) continue;

        const body = tree.getNodeSource(node);

        if (function) {
            if (!contains(body, "fn __zx_pm_work_")) continue;

            saw_worker = true;
        } else {
            if (!contains(body, ".slots")) continue;

            saw_merge = true;
        }

        try testing.expect(!contains(body, ".alloc("));
        try testing.expect(!contains(body, ".dupe("));
        try testing.expect(!contains(body, "|element_"));

        saw_view = saw_view or contains(body, ".view(") or contains(body, ".fromSlice(");
    }

    try testing.expect(saw_worker);
    try testing.expect(saw_merge);
    try testing.expect(saw_view);
}

test "indexed POD slots cross parallelMap and merge without per-element conversions" {
    var tmp = try compileSingle(
        \\export type Entry = { w0: u64, min: i32, max: i32, sum: i64, count: u64 }
        \\export type Table = { slots: Entry[], names: u8[], used: u32[] }
        \\export type Input = { chunks: i64[][] }
        \\export type Output = { sum: i64, count: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const tables = in.chunks.parallelMap((chunk, i) => summarize(chunk, i.trunc_u32))
        \\    const zero: i64 = 0
        \\
        \\    return loop({ i: 0, sum: zero, count: 0 }, {
        \\        while: s => s.i < tables.length,
        \\        next: s => {
        \\            const wt = tables[s.i]
        \\            const slot = wt.slots[wt.used[0]]
        \\
        \\            s.sum += slot.sum
        \\            s.count += slot.count
        \\            s.i += 1
        \\        },
        \\        return: s => s.pick("sum", "count")
        \\    })
        \\}
        \\
        \\function summarize(chunk: i64[], index: u32): Table {
        \\    const idx: u32 = index % 2
        \\    const empty: Entry = { w0: 0, min: 0, max: 0, sum: 0, count: 0 }
        \\    const wt: Table = { slots: Array.filled(2, empty), names: "ab", used: [idx] }
        \\
        \\    return loop({ i: 0, wt }, {
        \\        while: s => s.i < chunk.length,
        \\        next: s => {
        \\            mut slot = s.wt.slots[idx]
        \\
        \\            slot.sum += chunk[s.i]
        \\            slot.count += 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.wt
        \\    })
        \\}
    , checkWorkerTableViews);

    defer tmp.cleanup();

    const Result = struct { sum: i64, count: u64 };

    try expectRun(tmp.dir, "{\"chunks\":[[7,-2],[11],[],[-5,3,4]]}", Result{
        .sum = 18,
        .count = 6,
    }, null);
}

test "indexed mut preserves nested list storage and unboxed scalar fields" {
    var tmp = try compileSingle(
        \\export type Bucket = { items: u64[], count: u64 }
        \\export type Inner = { x: u64 }
        \\export type Outer = { inner: Inner, y: u64 }
        \\export type Input = { idx: u64, value: u64 }
        \\export type Output = { items: u64[], count: u64, x: u64, y: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const buckets: Bucket[] = [{ items: [1], count: 1 }, { items: [2, 3], count: 2 }]
        \\    const rows: Outer[] = [{ inner: { x: 4 }, y: 5 }, { inner: { x: 6 }, y: 7 }]
        \\
        \\    mut bucket = buckets[in.idx]
        \\    bucket.items = bucket.items.push(in.value).value
        \\    bucket.count += 1
        \\
        \\    mut row = rows[in.idx]
        \\    row.inner.x += in.value
        \\    row.y += 1
        \\
        \\    return {
        \\        items: buckets[in.idx].items,
        \\        count: buckets[in.idx].count,
        \\        x: rows[in.idx].inner.x,
        \\        y: rows[in.idx].y
        \\    }
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct { items: []const u64, count: u64, x: u64, y: u64 };

    try expectRun(tmp.dir, "{\"idx\":1,\"value\":10}", Result{
        .items = &.{ 2, 3, 10 },
        .count = 3,
        .x = 16,
        .y = 8,
    }, null);
}

test "DX-75: conditional loop update followed by a mutable nested projection" {
    var tmp = try compileSingle(
        \\export type ReadCursor = { pos: u64 }
        \\export type Input = u8[]
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ cursor: { pos: 0 }, total: 0 }, {
        \\        while: s => s.cursor.pos < in.length,
        \\        next: s => {
        \\            if (in[s.cursor.pos] == 1) {
        \\                s.cursor.pos += 1
        \\                s.total += readByte(in, mut s.cursor)
        \\            } else {
        \\                s.cursor.pos += 1
        \\            }
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
        \\
        \\function readByte(raw: u8[], mut cursor: ReadCursor): u64 {
        \\    const byte = raw[cursor.pos]
        \\
        \\    cursor.pos += 1
        \\
        \\    return byte
        \\}
    , null);

    defer tmp.cleanup();

    try expectRun(tmp.dir, "[0,1,7,1,4,0]", @as(u64, 11), 0);
    try expectRun(tmp.dir, "[1,1,0]", @as(u64, 1), 0);
    try expectRun(tmp.dir, "[1]", error.IndexOutOfBounds, null);
}

fn checkMutSliceLoops(bundle: *const Bundle) !void {
    var loops: usize = 0;

    for (bundle.modules) |mod| {
        const source = try testing.allocator.dupeSentinel(u8, mod.source, 0);

        defer testing.allocator.free(source);

        var tree = try std.zig.Ast.parse(testing.allocator, source, .{});

        defer tree.deinit(testing.allocator);

        try testing.expectEqual(@as(usize, 0), tree.errors.len);

        for (0..tree.nodes.len) |i| {
            const node: std.zig.Ast.Node.Index = @fromBackingInt(@intCast(i));

            if (tree.fullWhile(node) == null) continue;

            const body = tree.getNodeSource(node);

            for ([_][]const u8{ ".alloc(", ".rawAlloc(", ".dupe(", ".clone(", "@memcpy(", "mem.copy" }) |op| {
                try testing.expect(!contains(body, op));
            }

            // A borrowed slice can still require a guarded promotion when cap is zero.
            if (contains(body, ".duplicate(") or contains(body, ".copySlice(")) {
                try testing.expect(contains(body, ".cap") and contains(body, "@constCast("));
            }

            loops += 1;
        }
    }

    try testing.expect(loops > 0);
}

fn compileMutLoop(source: []const u8) !testing.TmpDir {
    var sink: std.Io.Writer.Discarding = .init(&.{});

    var result = try compiler.compileProjectModulesVerified(testing.allocator, .{
        .io = testing.io,
        .sources = &.{.{ .path = "main.zx", .source = source }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &sink.writer,
    });

    defer result.deinit();

    if (result == .diagnostic) {
        std.debug.print("{s}\n", .{result.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    return compileBundle(&result.bundle, checkMutSliceLoops);
}

test "DX-75: a discarded loop writes through a single mutable slice parameter" {
    const prefix =
        \\export type Input = u64
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const table: u32[] = Array.filled(in, 3)
        \\
        \\    fill(mut table)
        \\
        \\    return table[0] * 100 + table[in - 1]
        \\}
        \\
        \\function fill(mut table: u32[]): void {
        \\    loop({ i: 0, table }, {
        \\        while: s => s.i < s.table.length,
        \\        next: s => {
        \\
    ;
    const suffix =
        \\
        \\            s.i += 1
        \\        }
        \\    })
        \\}
    ;

    for ([_][]const u8{
        prefix ++ "            s.table[s.i] = s.i.trunc_u32 + 5" ++ suffix,
        prefix ++ "            put(mut s.table, s.i)" ++ suffix ++
            \\
            \\
            \\function put(mut table: u32[], i: u64): void {
            \\    table[i] = i.trunc_u32 + 5
            \\}
        ,
    }) |source| {
        var tmp = try compileMutLoop(source);

        defer tmp.cleanup();

        try expectRun(tmp.dir, "1", @as(u32, 505), 1);
        try expectRun(tmp.dir, "32", @as(u32, 536), 1);
    }
}

test "DX-75: a discarded loop writes one unpacked mutable slice and forwards the other" {
    var tmp = try compileMutLoop(
        \\export type Input = u64
        \\
        \\export type Output = { first: u32, last: u32 }
        \\
        \\export default function (in: Input): Output {
        \\    const a: u32[] = Array.filled(in, 2)
        \\    const b: u32[] = Array.filled(in, 9)
        \\
        \\    fill(mut a, mut b)
        \\
        \\    return { first: a[0] + b[0], last: a[in - 1] + b[in - 1] }
        \\}
        \\
        \\function fill(mut a: u32[], mut b: u32[]): void {
        \\    loop({ i: 0, a, b }, {
        \\        while: s => s.i < s.a.length,
        \\        next: s => {
        \\            s.a[s.i] = s.i.trunc_u32 + 4
        \\            put(mut s.b, s.i, s.a[s.i])
        \\            s.i += 1
        \\        }
        \\    })
        \\}
        \\
        \\function put(mut table: u32[], i: u64, value: u32): void {
        \\    table[i] = value * 3
        \\}
    );

    defer tmp.cleanup();

    const Result = struct { first: u32, last: u32 };

    try expectRun(tmp.dir, "1", Result{ .first = 16, .last = 16 }, 2);
    try expectRun(tmp.dir, "32", Result{ .first = 16, .last = 140 }, 2);
}

fn expectLoopConflict(source: []const u8, witness: []const u8) !void {
    var sink: std.Io.Writer.Discarding = .init(&.{});

    var result = try compiler.compileProjectModulesVerified(testing.allocator, .{
        .io = testing.io,
        .sources = &.{.{ .path = "main.zx", .source = source }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &sink.writer,
    });

    defer result.deinit();

    if (result != .diagnostic) {
        std.debug.print("expectLoopConflict: expected diagnostic, got bundle\n", .{});

        return error.TestUnexpectedResult;
    }

    errdefer std.debug.print("expectLoopConflict: code={t}, msg={s}\n", .{ result.diagnostic.code, result.diagnostic.message });

    try testing.expectEqual(.ownership, result.diagnostic.code);
    try testing.expect(contains(result.diagnostic.message, "error[ownership-conflict]"));
    try testing.expect(contains(result.diagnostic.message, witness));
}

test "DX-75: a live snapshot prevents a mutable slice from entering a writing loop exclusively" {
    const prefix =
        \\export type Input = u64
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const table: u32[] = Array.filled(in, 7)
        \\
        \\    return overwrite(mut table)
        \\}
        \\
        \\function overwrite(mut table: u32[]): u32 {
        \\    const snap = table
        \\
        \\    loop({ i: 0, table }, {
        \\        while: s => s.i < s.table.length,
        \\        next: s => {
        \\
    ;
    const suffix =
        \\
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    return snap[0]
        \\}
    ;

    for ([_][]const u8{
        prefix ++ "            s.table[s.i] = 1" ++ suffix,
        prefix ++ "            put(mut s.table, s.i)" ++ suffix ++
            \\
            \\
            \\function put(mut table: u32[], i: u64): void {
            \\    table[i] = 1
            \\}
        ,
    }) |source| {
        try expectLoopConflict(source, "snap");
    }
}

test "DX-75: discarded slice growth would leave the mutable caller with an obsolete buffer" {
    try expectLoopConflict(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const table: u32[] = Array.filled(in, 7)
        \\
        \\    grow(mut table)
        \\
        \\    return table.length
        \\}
        \\
        \\function grow(mut table: u32[]): void {
        \\    loop({ i: 0, table }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.table = s.table.push(1).value
        \\            s.i += 1
        \\        }
        \\    })
        \\}
    , "list.push");
}

fn expectOwnershipError(source: []const u8, witness: []const u8) !void {
    var sink: std.Io.Writer.Discarding = .init(&.{});

    var result = try compiler.compileProjectModulesVerified(testing.allocator, .{
        .io = testing.io,
        .sources = &.{.{ .path = "main.zx", .source = source }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &sink.writer,
    });

    defer result.deinit();

    try testing.expect(result == .diagnostic);
    try testing.expectEqual(.ownership, result.diagnostic.code);
    try testing.expect(contains(result.diagnostic.message, witness));
}

test "DX-79: readonly input slice forwarded into mut loop state and rebound via field MutWrite compiles without copy or conflict" {
    var tmp = try compileMutLoop(
        \\export type Alias = { id: u64, val: u64 }
        \\
        \\export type StepState = { aliases: Alias[], opt_aliases?: Alias[], total: u64 }
        \\
        \\export type Input = { aliases: Alias[], next: Alias[], opt?: Alias[] }
        \\
        \\export type Output = { total: u64, len: u64, opt_len: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, total: 0, len: 0, opt_len: 0 }, {
        \\        while: k => k.i < 2,
        \\        next: k => {
        \\            const out = outerWrapper(in.aliases, in.next, in.opt)
        \\
        \\            k.total += out.total
        \\            k.len = out.len
        \\            k.opt_len = out.opt_len
        \\            k.i += 1
        \\        },
        \\        return: k => ({ total: k.total, len: k.len, opt_len: k.opt_len })
        \\    })
        \\}
        \\
        \\function outerWrapper(aliases: Alias[], next: Alias[], opt: Alias[]?): Output {
        \\    return innerRunner(aliases, next, opt)
        \\}
        \\
        \\function innerRunner(aliases: Alias[], next: Alias[], opt: Alias[]?): Output {
        \\    const init_state: StepState = { aliases, opt_aliases: opt, total: 0 }
        \\
        \\    const res = loop({ i: 0, st: init_state }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            step(mut s.st, next)
        \\            s.i += 1
        \\        },
        \\        return: s => s.st
        \\    })
        \\
        \\    return {
        \\        total: res.total,
        \\        len: res.aliases.length,
        \\        opt_len: res.opt_aliases.or_empty.length
        \\    }
        \\}
        \\
        \\function step(mut st: StepState, next: Alias[]): void {
        \\    const head = st.aliases.first
        \\
        \\    if (head.is_not_null) {
        \\        st.total += head.val
        \\    }
        \\
        \\    st.aliases = next
        \\    st.opt_aliases = next
        \\}
    );

    defer tmp.cleanup();

    const Result = struct { total: u64, len: u64, opt_len: u64 };

    try expectRun(
        tmp.dir,
        "{\"aliases\":[{\"id\":1,\"val\":10}],\"next\":[{\"id\":2,\"val\":25},{\"id\":3,\"val\":5}],\"opt\":null}",
        Result{ .total = 70, .len = 2, .opt_len = 2 },
        0,
    );
}

test "DX-79: readonly fallback slice bound into ctx alongside mut state while step rebinds s.opt_aliases" {
    var tmp = try compileMutLoop(
        \\export type Alias = { id: u64, val: u64 }
        \\
        \\export type StepState = { i: u64, opt_aliases?: Alias[], sum: u64 }
        \\
        \\export type Ctx = { aliases: Alias[], extra: u64 }
        \\
        \\export type Input = { aliases: Alias[], next: Alias[] }
        \\
        \\export type Output = { sum: u64, len: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return run(in.aliases, in.next)
        \\}
        \\
        \\function run(aliases: Alias[], next: Alias[]): Output {
        \\    const empty_opt: Alias[]? = null
        \\    const init_state: StepState = { i: 0, opt_aliases: empty_opt, sum: 0 }
        \\
        \\    return loop(init_state, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            const cur = s.opt_aliases ?? aliases
        \\            const ctx: Ctx = { aliases: cur, extra: s.i }
        \\
        \\            step(ctx, mut s, next)
        \\            s.i += 1
        \\        },
        \\        return: s => ({ sum: s.sum, len: s.opt_aliases.or_empty.length })
        \\    })
        \\}
        \\
        \\function step(ctx: Ctx, mut s: StepState, next: Alias[]): void {
        \\    const head = ctx.aliases.first
        \\
        \\    if (head.is_not_null) {
        \\        s.sum += head.val + ctx.extra
        \\    }
        \\
        \\    s.opt_aliases = next
        \\}
    );

    defer tmp.cleanup();

    const Result = struct { sum: u64, len: u64 };

    try expectRun(
        tmp.dir,
        "{\"aliases\":[{\"id\":1,\"val\":10}],\"next\":[{\"id\":2,\"val\":25},{\"id\":3,\"val\":5}]}",
        Result{ .sum = 36, .len = 2 },
        0,
    );
}

test "DX-79: struct rebinds readonly sibling field while indexed write mutates owned sibling field" {
    var tmp = try compileMutLoop(
        \\export type Pair = { ro: u64[], owned: u64[] }
        \\
        \\export type Input = { ro: u64[], other: u64[] }
        \\
        \\export type Output = { ro: u64[], owned: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    return run(in.ro, in.other)
        \\}
        \\
        \\function run(ro: u64[], other: u64[]): Output {
        \\    const owned: u64[] = Array.filled(2, 1)
        \\    const init: Pair = { ro, owned }
        \\
        \\    return loop({ i: 0, pair: init }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            step(mut s.pair, other)
        \\            s.i += 1
        \\        },
        \\        return: s => s.pair
        \\    })
        \\}
        \\
        \\function step(mut s: Pair, other: u64[]): void {
        \\    if (s.owned.is_empty) {
        \\        throw error.Empty
        \\    }
        \\
        \\    s.ro = other
        \\    s.owned[0] = 99
        \\}
    );

    defer tmp.cleanup();

    const Result = struct { ro: []const u64, owned: []const u64 };

    try expectRun(
        tmp.dir,
        "{\"ro\":[10,20],\"other\":[30,40,50]}",
        Result{ .ro = &.{ 30, 40, 50 }, .owned = &.{ 99, 1 } },
        1,
    );
}

test "DX-79 negative: genuine slice push, indexed write, and MutProject write on forwarded readonly input still fail with ownership-conflict" {
    try expectLoopConflict(
        \\export type Alias = { id: u64 }
        \\
        \\export type State = { aliases: Alias[] }
        \\
        \\export type Input = { aliases: Alias[], extra: Alias }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: k => k.i < 2,
        \\        next: k => {
        \\            k.acc += run(in.aliases, in.extra)
        \\            k.i += 1
        \\        },
        \\        return: k => k.acc
        \\    })
        \\}
        \\
        \\function run(aliases: Alias[], extra: Alias): u64 {
        \\    return loop({ i: 0, st: { aliases } }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            step(mut s.st, extra)
        \\            s.i += 1
        \\        },
        \\        return: s => s.st.aliases.length
        \\    })
        \\}
        \\
        \\function step(mut s: State, extra: Alias): void {
        \\    s.aliases = s.aliases.push(extra).value
        \\}
    , "captured from outside the enclosing loop");

    try expectLoopConflict(
        \\export type State = { xs: u64[] }
        \\
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: k => k.i < 2,
        \\        next: k => {
        \\            k.acc += run(in.xs)
        \\            k.i += 1
        \\        },
        \\        return: k => k.acc
        \\    })
        \\}
        \\
        \\function run(xs: u64[]): u64 {
        \\    return loop({ i: 0, st: { xs } }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            step(mut s.st)
        \\            s.i += 1
        \\        },
        \\        return: s => s.st.xs.length
        \\    })
        \\}
        \\
        \\function step(mut s: State): void {
        \\    if (s.xs.is_empty) {
        \\        return
        \\    }
        \\
        \\    s.xs[0] = 99
        \\}
    , "captured from outside the enclosing loop");

    try expectLoopConflict(
        \\export type Row = { val: u64 }
        \\
        \\export type State = { rows: Row[] }
        \\
        \\export type Input = { rows: Row[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: k => k.i < 2,
        \\        next: k => {
        \\            k.acc += run(in.rows)
        \\            k.i += 1
        \\        },
        \\        return: k => k.acc
        \\    })
        \\}
        \\
        \\function run(rows: Row[]): u64 {
        \\    return loop({ i: 0, st: { rows } }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            step(mut s.st)
        \\            s.i += 1
        \\        },
        \\        return: s => s.st.rows.length
        \\    })
        \\}
        \\
        \\function step(mut s: State): void {
        \\    if (s.rows.is_empty) {
        \\        return
        \\    }
        \\
        \\    mut row = s.rows[0]
        \\
        \\    row.val = 1
        \\}
    , "captured from outside the enclosing loop");
}

test "DX-79 negative: overlapping live borrow across mut step fails with ownership diagnostic" {
    try expectOwnershipError(
        \\export type Alias = { id: u64 }
        \\
        \\export type StepState = { aliases: Alias[], total: u64 }
        \\
        \\export type Input = { aliases: Alias[], next: Alias[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const st: StepState = { aliases: in.aliases, total: 0 }
        \\    const snap = st.aliases
        \\
        \\    step(mut st, in.next)
        \\
        \\    return snap.length
        \\}
        \\
        \\function step(mut st: StepState, next: Alias[]): void {
        \\    st.aliases = next
        \\    st.total += 1
        \\}
    , "overlapping access");

    try expectOwnershipError(
        \\export type Alias = { id: u64 }
        \\
        \\export type StepState = { i: u64, opt_aliases?: Alias[], total: u64 }
        \\
        \\export type Input = { aliases: Alias[], next: Alias[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty_opt: Alias[]? = null
        \\    const init_state: StepState = { i: 0, opt_aliases: empty_opt, total: 0 }
        \\
        \\    return loop(init_state, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            step(s.opt_aliases ?? in.aliases, mut s, in.next)
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
        \\
        \\function step(cur: Alias[], mut s: StepState, next: Alias[]): void {
        \\    s.total += cur.length
        \\    s.opt_aliases = next
        \\}
    , "overlapping access");
}

test "DX-86: nested synchronous loops directly mutate and Scale-A forward outer mut slices and projections without extra allocations" {
    var tmp = try compileMutLoop(
        \\export type Input = u64
        \\
        \\export type Output = { first: u32, last: u32 }
        \\
        \\export default function (in: Input): Output {
        \\    const a: u32[] = Array.filled(in, 2)
        \\    const b: u32[] = Array.filled(in, 0)
        \\
        \\    fillDirect(mut a, mut b, 1)
        \\
        \\    return { first: a[0] + b[0], last: a[in - 1] + b[in - 1] }
        \\}
        \\
        \\function fillDirect(mut a: u32[], mut b: u32[], base_inc: u32): void {
        \\    loop({ pass: 0 }, {
        \\        while: p => p.pass < 2,
        \\        next: p => {
        \\            loop({ i: 0 }, {
        \\                while: s => s.i < a.length,
        \\                next: s => {
        \\                    a[s.i] += s.i.trunc_u32 + base_inc
        \\                    writeScaled(b, s.i, a[s.i])
        \\                    s.i += 1
        \\                }
        \\            })
        \\
        \\            p.pass += 1
        \\        }
        \\    })
        \\
        \\    mut head = b[0]
        \\
        \\    loop({ k: 0 }, {
        \\        while: t => t.k < 3,
        \\        next: t => {
        \\            head += 1
        \\            t.k += 1
        \\        }
        \\    })
        \\}
        \\
        \\function writeScaled(mut table: u32[], i: u64, value: u32): void {
        \\    table[i] = value * 2
        \\}
    );

    defer tmp.cleanup();

    const Result = struct { first: u32, last: u32 };

    try expectRun(tmp.dir, "1", Result{ .first = 15, .last = 15 }, 2);
    try expectRun(tmp.dir, "32", Result{ .first = 15, .last = 198 }, 2);
}

fn checkNoReserveExclusive(bundle: *const Bundle) !void {
    try testing.expect(!contains(bundle.entry.source, "reserveExclusive"));

    for (bundle.modules) |mod| {
        try testing.expect(!contains(mod.source, "reserveExclusive"));
    }
}

test "KIT-6K: 5-level mut call chain, loop return captured slices, field-SROA loop reassignment, and dead sibling callers emit zero reserveExclusive" {
    var tmp = try compileProject(&.{
        .{
            .path = "box/model.zx",
            .source =
            \\export type Box = { a: u32[], b: u32[], total: u64 }
            ,
        },
        .{
            .path = "box/step5.zx",
            .source =
            \\import type { Box } from "./model"
            \\
            \\export default function step5(mut bx: Box, v: u32): void {
            \\    bx.a[0] += v
            \\    bx.b[0] += v * 2
            \\}
            ,
        },
        .{
            .path = "box/dead_caller.zx",
            .source =
            \\import step5 from "./step5"
            \\import type { Box } from "./model"
            \\
            \\export default function unusedDeadCaller(mut bx: Box): void {
            \\    step5(bx, 99)
            \\}
            ,
        },
        .{
            .path = "box/index.zx",
            .source =
            \\export { default as step5 } from "./step5"
            \\export { default as unusedDeadCaller } from "./dead_caller"
            \\export type { Box } from "./model"
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import { step5 } from "./box"
            \\import type { Box } from "./box"
            \\
            \\export type Input = { n: u64, delta: u32 }
            \\
            \\export type Output = Box
            \\
            \\export default function (in: Input): Output {
            \\    const bx = makeBox(in.n)
            \\
            \\    growBox(mut bx)
            \\    step1(mut bx, in.delta)
            \\
            \\    return bx
            \\}
            \\
            \\function makeBox(n: u64): Box {
            \\    const a0: u32[] = Array.filled(n, 0)
            \\    const b: u32[] = Array.filled(n, 2)
            \\
            \\    return loop({ i: 0, a: a0 }, {
            \\        while: s => s.i < n,
            \\        next: s => {
            \\            s.a[s.i] = s.i.trunc_u32
            \\            s.i += 1
            \\        },
            \\        return: s => ({ a: s.a, b, total: n })
            \\    })
            \\}
            \\
            \\function growBox(mut bx: Box): void {
            \\    const next_a: u32[] = Array.filled(bx.a.length * 2, 0)
            \\
            \\    bx.a = loop({ i: 0, buf: next_a }, {
            \\        while: s => s.i < bx.a.length,
            \\        next: s => {
            \\            s.buf[s.i] = bx.a[s.i]
            \\            s.i += 1
            \\        },
            \\        return: s => s.buf
            \\    })
            \\}
            \\
            \\function step1(mut bx: Box, v: u32): void {
            \\    step2(bx, v)
            \\}
            \\
            \\function step2(mut bx: Box, v: u32): void {
            \\    step3(bx, v)
            \\}
            \\
            \\function step3(mut bx: Box, v: u32): void {
            \\    step4(bx, v)
            \\}
            \\
            \\function step4(mut bx: Box, v: u32): void {
            \\    step5(bx, v)
            \\}
            ,
        },
    }, checkNoReserveExclusive);

    defer tmp.cleanup();

    const Result = struct {
        a: []const u32,
        b: []const u32,
        total: u64,
    };

    try expectRun(tmp.dir, "{\"n\":4,\"delta\":5}", Result{
        .a = &.{ 5, 1, 2, 3, 0, 0, 0, 0 },
        .b = &.{ 12, 2, 2, 2 },
        .total = 4,
    }, null);
}

test "KIT-6L: MutBind local structs passed to mut helpers and local mut slices in pure functions emit zero reserveExclusive" {
    var tmp = try compileProject(&.{
        .{
            .path = "pool/model.zx",
            .source =
            \\export type Pool = { vals: u32[], rc: u32[] }
            ,
        },
        .{
            .path = "pool/create.zx",
            .source =
            \\import type { Pool } from "./model"
            \\
            \\export default function createPool(): Pool {
            \\    return { vals: [], rc: [] }
            \\}
            ,
        },
        .{
            .path = "pool/bump.zx",
            .source =
            \\import type { Pool } from "./model"
            \\
            \\export default function bumpPool(mut p: Pool, x: u32): void {
            \\    p.vals = p.vals.push(x).value
            \\    p.rc = p.rc.push(1).value
            \\    p.vals[0] += 1
            \\    p.rc[0] += 1
            \\}
            ,
        },
        .{
            .path = "pool/run.zx",
            .source =
            \\import bumpPool from "./bump"
            \\import createPool from "./create"
            \\
            \\export default function run(n: u64, x: u32): { first_val: u32, first_rc: u32, vis0: bool } {
            \\    const p0 = createPool()
            \\    mut p = p0
            \\
            \\    bumpPool(mut p, x)
            \\
            \\    const vis0 = markVisited(n)
            \\
            \\    return { first_val: p.vals[0], first_rc: p.rc[0], vis0 }
            \\}
            \\
            \\function markVisited(n: u64): bool {
            \\    const visited_init: bool[] = Array.filled(n, false)
            \\    mut visited = visited_init
            \\
            \\    visited[0] = true
            \\
            \\    return visited[0]
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import run from "./pool/run"
            \\
            \\export type Input = { n: u64, x: u32 }
            \\
            \\export type Output = { first_val: u32, first_rc: u32, vis0: bool }
            \\
            \\export default function (in: Input): Output {
            \\    return run(in.n, in.x)
            \\}
            ,
        },
    }, checkNoReserveExclusive);

    defer tmp.cleanup();

    const Result = struct {
        first_val: u32,
        first_rc: u32,
        vis0: bool,
    };

    try expectRun(tmp.dir, "{\"n\":4,\"x\":9}", Result{
        .first_val = 10,
        .first_rc = 2,
        .vis0 = true,
    }, null);
}

test "KIT-6M: match-initialized fresh slices in structs mutated via mut helpers emit zero reserveExclusive" {
    var tmp = try compileProject(&.{
        .{
            .path = "topk/model.zx",
            .source =
            \\export type Bag = { cap: u32, items: u32[], scores: u64[] }
            ,
        },
        .{
            .path = "topk/create.zx",
            .source =
            \\import type { Bag } from "./model"
            \\
            \\export default function createBag(cap: u32): Bag {
            \\    const items: u32[] = match cap.is_zero {
            \\        true => [],
            \\        _ => Array.withCapacity(cap)
            \\    }
            \\
            \\    const scores: u64[] = match cap.is_zero {
            \\        true => [],
            \\        _ => Array.withCapacity(cap)
            \\    }
            \\
            \\    return { cap, items, scores }
            \\}
            ,
        },
        .{
            .path = "topk/offer.zx",
            .source =
            \\import type { Bag } from "./model"
            \\
            \\export default function offerBag(mut b: Bag, id: u32, sc: u64): void {
            \\    if (b.items.length < b.cap) {
            \\        b.items = b.items.push(id).value
            \\        b.scores = b.scores.push(sc).value
            \\    } else {
            \\        b.items[0] = id
            \\        b.scores[0] = sc
            \\    }
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import createBag from "./topk/create"
            \\import offerBag from "./topk/offer"
            \\
            \\export type Input = { cap: u32, n: u32 }
            \\
            \\export type Output = { top_id: u32, top_score: u64, len: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const b0 = createBag(in.cap)
            \\
            \\    return loop({ i: 0, b: b0 }, {
            \\        while: s => s.i < in.n,
            \\        next: s => {
            \\            const id = (s.i + 1).trunc_u32
            \\            const sc: u64 = (s.i + 1) * 10
            \\
            \\            offerBag(mut s.b, id, sc)
            \\            s.i += 1
            \\        },
            \\        return: s => ({
            \\            top_id: s.b.items[0],
            \\            top_score: s.b.scores[0],
            \\            len: s.b.items.length
            \\        })
            \\    })
            \\}
            ,
        },
    }, checkNoReserveExclusive);

    defer tmp.cleanup();

    const Result = struct {
        top_id: u32,
        top_score: u64,
        len: u64,
    };

    try expectRun(tmp.dir, "{\"cap\":2,\"n\":4}", Result{
        .top_id = 4,
        .top_score = 40,
        .len = 2,
    }, null);
}

fn checkNoZxDuplicate(bundle: *const Bundle) !void {
    try testing.expect(!contains(bundle.entry.source, "zx.duplicate("));

    for (bundle.modules) |mod| {
        try testing.expect(!contains(mod.source, "zx.duplicate("));
    }
}

test "KIT-6N: swap-remove after pop on push-grown loop slice emits direct element store without zx.duplicate" {
    var tmp = try compileSingle(
        \\export type Input = { n: u32, drop_idx: u64 }
        \\
        \\export type Output = { sum: u32, len: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const init_slots: u32[] = []
        \\
        \\    const filled = loop({ i: 0, slots: init_slots }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            const val = (s.i + 10).trunc_u32
        \\
        \\            s.slots = s.slots.push(val).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.slots
        \\    })
        \\
        \\    const [rest, popped] = filled.pop()
        \\    const after = loop({ k: 0, slots: rest }, {
        \\        while: s => s.k < 1,
        \\        next: s => {
        \\            if (in.drop_idx < s.slots.length && popped.is_not_null) {
        \\                s.slots[in.drop_idx] = popped
        \\            }
        \\
        \\            s.k += 1
        \\        },
        \\        return: s => s.slots
        \\    })
        \\
        \\    const total = loop({ j: 0, acc: 0 }, {
        \\        while: s => s.j < after.length,
        \\        next: s => {
        \\            s.acc += after[s.j]
        \\            s.j += 1
        \\        },
        \\        return: s => s.acc.trunc_u32
        \\    })
        \\
        \\    return { sum: total, len: after.length }
        \\}
    , checkNoZxDuplicate);

    defer tmp.cleanup();

    const Result = struct {
        sum: u32,
        len: u64,
    };

    try expectRun(tmp.dir, "{\"n\":4,\"drop_idx\":1}", Result{
        .sum = 10 + 13 + 12,
        .len = 3,
    }, null);
}

fn checkHasInlineCallValue(bundle: *const Bundle) !void {
    var found = false;

    for (bundle.modules) |mod| {
        if (contains(mod.source, "pub inline fn callValue(")) {
            found = true;
        }
    }

    try testing.expect(found);
}

test "KIT-6O: zero-call zero-alloc pointer-rewiring mut leaf helper up to 160 expressions emits pub inline fn callValue" {
    var tmp = try compileProject(&.{
        .{
            .path = "list/model.zx",
            .source =
            \\export const none_slot: u32 = 0xffff_ffff
            \\
            \\export type Node = { prev: u32, next: u32, active: bool }
            \\
            \\export type List = { nodes: Node[], head: u32, tail: u32 }
            ,
        },
        .{
            .path = "list/move_front.zx",
            .source =
            \\import { none_slot } from "./model"
            \\
            \\import type { List } from "./model"
            \\
            \\export default function moveToFront(mut list: List, slot: u32): bool {
            \\    const slot_idx: u64 = slot
            \\
            \\    if (slot_idx >= list.nodes.length || !list.nodes[slot_idx].active) {
            \\        return false
            \\    }
            \\
            \\    if (list.head == slot) {
            \\        return true
            \\    }
            \\
            \\    const prev = list.nodes[slot_idx].prev
            \\    const next = list.nodes[slot_idx].next
            \\
            \\    if (prev != none_slot) {
            \\        const prev_idx: u64 = prev
            \\
            \\        list.nodes[prev_idx].next = next
            \\    }
            \\
            \\    if (next == none_slot) {
            \\        list.tail = prev
            \\    } else {
            \\        const next_idx: u64 = next
            \\
            \\        list.nodes[next_idx].prev = prev
            \\    }
            \\
            \\    const old_head = list.head
            \\
            \\    list.nodes[slot_idx].prev = none_slot
            \\    list.nodes[slot_idx].next = old_head
            \\
            \\    if (old_head != none_slot) {
            \\        const old_head_idx: u64 = old_head
            \\
            \\        list.nodes[old_head_idx].prev = slot
            \\    }
            \\
            \\    list.head = slot
            \\
            \\    return true
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import { none_slot } from "./list/model"
            \\import moveToFront from "./list/move_front"
            \\
            \\import type { List, Node } from "./list/model"
            \\
            \\export type Input = { first: u32, second: u32 }
            \\
            \\export type Output = { head: u32, tail: u32, mid: u32 }
            \\
            \\export default function (in: Input): Output {
            \\    const empty_nodes: Node[] = Array.withCapacity(3)
            \\
            \\    const nodes = empty_nodes
            \\        .appendAssumeCapacity({ prev: none_slot, next: 1, active: true })
            \\        .appendAssumeCapacity({ prev: 0, next: 2, active: true })
            \\        .appendAssumeCapacity({ prev: 1, next: none_slot, active: true })
            \\
            \\    const list0: List = { nodes, head: 0, tail: 2 }
            \\    const targets: u32[] = [in.first, in.second]
            \\
            \\    return loop({ i: 0, list: list0 }, {
            \\        while: s => s.i < targets.length,
            \\        next: s => {
            \\            const moved = moveToFront(mut s.list, targets[s.i])
            \\
            \\            if (!moved) {
            \\                throw error.InvalidSlot
            \\            }
            \\
            \\            s.i += 1
            \\        },
            \\        return: s => {
            \\            const head_idx: u64 = s.list.head
            \\
            \\            return {
            \\                head: s.list.head,
            \\                tail: s.list.tail,
            \\                mid: s.list.nodes[head_idx].next
            \\            }
            \\        }
            \\    })
            \\}
            ,
        },
    }, checkHasInlineCallValue);

    defer tmp.cleanup();

    const Result = struct {
        head: u32,
        tail: u32,
        mid: u32,
    };

    try expectRun(tmp.dir, "{\"first\":2,\"second\":1}", Result{
        .head = 1,
        .tail = 0,
        .mid = 2,
    }, null);
}

fn checkAllMutInlineCallValue(bundle: *const Bundle) !void {
    var mut_modules: usize = 0;

    for (bundle.modules) |mod| {
        if (contains(mod.source, "*zx_abi.val_")) {
            mut_modules += 1;

            try testing.expect(contains(mod.source, "pub inline fn callValue("));
        }
    }

    try testing.expectEqual(@as(usize, 2), mut_modules);
}

test "DX-123: zero-alloc mut helper calling another zero-alloc mut helper emits pub inline fn callValue" {
    var tmp = try compileProject(&.{
        .{
            .path = "heap/model.zx",
            .source =
            \\export type Heap = { keys: u64[] }
            ,
        },
        .{
            .path = "heap/swap.zx",
            .source =
            \\import type { Heap } from "./model"
            \\
            \\export default function swapNodes(mut h: Heap, a: u64, b: u64): void {
            \\    const tmp = h.keys[a]
            \\
            \\    h.keys[a] = h.keys[b]
            \\    h.keys[b] = tmp
            \\}
            ,
        },
        .{
            .path = "heap/sift.zx",
            .source =
            \\import swapNodes from "./swap"
            \\
            \\import type { Heap } from "./model"
            \\
            \\export default function siftUp(mut h: Heap, idx: u64): void {
            \\    if (idx.is_zero) {
            \\        return
            \\    }
            \\
            \\    const parent = (idx - 1) / 2
            \\
            \\    if (h.keys[idx] < h.keys[parent]) {
            \\        swapNodes(mut h, parent, idx)
            \\    }
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import siftUp from "./heap/sift"
            \\
            \\import type { Heap } from "./heap/model"
            \\
            \\export type Input = { a: u64, b: u64, c: u64 }
            \\
            \\export type Output = u64[]
            \\
            \\export default function (in: Input): Output {
            \\    const keys: u64[] = [in.a, in.b, in.c]
            \\    const heap: Heap = { keys }
            \\
            \\    siftUp(mut heap, 2)
            \\
            \\    return heap.keys
            \\}
            ,
        },
    }, checkAllMutInlineCallValue);

    defer tmp.cleanup();

    try expectRun(tmp.dir, "{\"a\":30,\"b\":20,\"c\":10}", [3]u64{ 10, 20, 30 }, null);
}

fn checkKit6Q(bundle: *const Bundle) !void {
    var inlined_count: usize = 0;
    var outlined_count: usize = 0;

    for (bundle.modules) |mod| {
        const is_inlined = contains(mod.source, "pub inline fn callValue(");
        const is_outlined = contains(mod.source, "pub fn callValue(");

        if (is_inlined) {
            inlined_count += 1;
        } else if (is_outlined) {
            outlined_count += 1;

            try testing.expect(contains(mod.source, "*zx_abi.val_"));
        }
    }

    try testing.expectEqual(@as(usize, 3), inlined_count);
    try testing.expectEqual(@as(usize, 1), outlined_count);
    try testing.expect(contains(bundle.entry.source, "while (!s0.done)"));
    try testing.expect(contains(bundle.entry.source, "while (s1.lo<s1.hi)"));
}

test "KIT-6Q: zero-alloc MutProject loop kernel, 4-call mut helper, and tuple loop helper inline" {
    var tmp = try compileProject(&.{
        .{
            .path = "model.zx",
            .source =
            \\export type Node = { count: u32 }
            \\
            \\export type Pool = { nodes: Node[], items: u32[] }
            ,
        },
        .{
            .path = "step.zx",
            .source =
            \\import type { Node } from "./model"
            \\
            \\export default function addSlot(mut nodes: Node[], idx: u64, delta: u32): void {
            \\    mut slot = nodes[idx]
            \\
            \\    slot.count += delta
            \\}
            ,
        },
        .{
            .path = "quad.zx",
            .source =
            \\import addSlot from "./step"
            \\
            \\import type { Node } from "./model"
            \\
            \\export default function quad(mut nodes: Node[], delta: u32): void {
            \\    addSlot(mut nodes, 0, delta)
            \\    addSlot(mut nodes, 1, delta)
            \\    addSlot(mut nodes, 2, delta)
            \\    addSlot(mut nodes, 3, delta)
            \\}
            ,
        },
        .{
            .path = "sweep.zx",
            .source =
            \\import type { Pool } from "./model"
            \\
            \\export default function sweep(mut pool: Pool, delta: u32): void {
            \\    loop({ i: 0 }, {
            \\        while: s => s.i < pool.nodes.length,
            \\        next: s => {
            \\            mut slot = pool.nodes[s.i]
            \\
            \\            slot.count += delta
            \\            s.i += 1
            \\        }
            \\    })
            \\}
            ,
        },
        .{
            .path = "pair_find.zx",
            .source =
            \\export default function pairFind(xs: u32[], start: u64, target: u32): [bool, u64] {
            \\    const n = xs.length
            \\
            \\    if (start >= n) {
            \\        return [false, n]
            \\    }
            \\
            \\    const gallop = loop({ lo: start, step: 1, done: false }, {
            \\        while: s => !s.done,
            \\        next: s => {
            \\            if (s.lo + s.step >= n || xs[s.lo + s.step] >= target) {
            \\                s.done = true
            \\            } else {
            \\                s.lo += s.step
            \\                s.step <<= 1
            \\            }
            \\        }
            \\    })
            \\
            \\    const hi_lim = gallop.lo + gallop.step + 1
            \\    const hi = hi_lim < n ? hi_lim : n
            \\
            \\    const idx = loop({ lo: gallop.lo, hi }, {
            \\        while: s => s.lo < s.hi,
            \\        next: s => {
            \\            const mid = s.lo + ((s.hi - s.lo) >> 1)
            \\
            \\            if (xs[mid] < target) {
            \\                s.lo = mid + 1
            \\            } else {
            \\                s.hi = mid
            \\            }
            \\        },
            \\        return: s => s.lo
            \\    })
            \\
            \\    return [idx < n && xs[idx] == target, idx]
            \\}
            ,
        },
        .{
            .path = "alloc_mut.zx",
            .source =
            \\import type { Pool } from "./model"
            \\
            \\export default function allocMut(mut pool: Pool, value: u32): void {
            \\    pool.items = pool.items.push(value).value
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import allocMut from "./alloc_mut"
            \\import pairFind from "./pair_find"
            \\import quad from "./quad"
            \\import sweep from "./sweep"
            \\
            \\import type { Node, Pool } from "./model"
            \\
            \\export type Input = { delta: u32, target: u32 }
            \\
            \\export type Output = {
            \\    found: bool,
            \\    index: u64,
            \\    first: u32,
            \\    last: u32,
            \\    items_len: u64
            \\}
            \\
            \\export default function (in: Input): Output {
            \\    const empty_nodes: Node[] = Array.withCapacity(4)
            \\
            \\    const nodes = empty_nodes
            \\        .appendAssumeCapacity({ count: 1 })
            \\        .appendAssumeCapacity({ count: 2 })
            \\        .appendAssumeCapacity({ count: 3 })
            \\        .appendAssumeCapacity({ count: 4 })
            \\
            \\    const pool: Pool = { nodes, items: [] }
            \\
            \\    quad(mut pool.nodes, in.delta)
            \\    sweep(mut pool, 1)
            \\    allocMut(mut pool, in.target)
            \\
            \\    const xs: u32[] = [10, 20, 30, 40]
            \\    const [found, index] = pairFind(xs, 0, in.target)
            \\
            \\    return {
            \\        found,
            \\        index,
            \\        first: pool.nodes[0].count,
            \\        last: pool.nodes[3].count,
            \\        items_len: pool.items.length
            \\    }
            \\}
            ,
        },
    }, checkKit6Q);

    defer tmp.cleanup();

    const Result = struct {
        found: bool,
        index: u64,
        first: u32,
        last: u32,
        items_len: u64,
    };

    try expectRun(tmp.dir, "{\"delta\":5,\"target\":30}", Result{
        .found = true,
        .index = 2,
        .first = 7,
        .last = 10,
        .items_len = 1,
    }, null);
}

test "DX-127 runtime: standalone and loop-body mut calls discarding bool and tuple returns execute side effects in place" {
    var tmp = try compileSingle(
        \\export type Slot = { values: u64[], hits: u64 }
        \\
        \\export type Input = { items: u64[] }
        \\
        \\export type Output = Slot
        \\
        \\export default function (in: Input): Output {
        \\    const init_slot: Slot = { values: [], hits: 0 }
        \\
        \\    const final_slot = loop({ i: 0, slot: init_slot }, {
        \\        while: s => s.i < in.items.length,
        \\        next: s => {
        \\            recordHit(mut s.slot, in.items[s.i])
        \\            s.i += 1
        \\        },
        \\        return: s => s.slot
        \\    })
        \\
        \\    forwardHit(mut final_slot, 99)
        \\
        \\    return final_slot
        \\}
        \\
        \\function recordHit(mut slot: Slot, v: u64): bool {
        \\    slot.values = slot.values.push(v).value
        \\    slot.hits += 1
        \\
        \\    return slot.hits.is_even
        \\}
        \\
        \\function forwardHit(mut slot: Slot, extra: u64): [u64, bool] {
        \\    recordHit(slot, extra)
        \\
        \\    return [slot.hits, true]
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct {
        values: []const u64,
        hits: u64,
    };

    try expectRun(tmp.dir, "{\"items\":[10,20,30]}", Result{
        .values = &.{ 10, 20, 30, 99 },
        .hits = 4,
    }, null);

    try expectRun(tmp.dir, "{\"items\":[]}", Result{
        .values = &.{99},
        .hits = 1,
    }, null);
}

test "DX-125: const binding of match on boolean and integer expressions with mut call arms compiles and evaluates subject once" {
    var tmp = try compileSingle(
        \\export type Box = { total: i64, ops: u64 }
        \\
        \\export type Probe = { calls: u64, value: u64 }
        \\
        \\export type Input = { seed: u64, values: u64[] }
        \\
        \\export type Output = {
        \\    loop_sum: i64,
        \\    loop_total: i64,
        \\    top_val: i64,
        \\    sw_val: i64,
        \\    probe_sw: i64,
        \\    probe_eq: i64,
        \\    box_total: i64,
        \\    box_ops: u64,
        \\    probe_calls: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const init_box: Box = { total: 0, ops: 0 }
        \\    const init_sum: i64 = 0
        \\
        \\    const looped = loop({ i: 0, box: init_box, sum: init_sum }, {
        \\        while: s => s.i < in.values.length,
        \\        next: s => {
        \\            const v = in.values[s.i]
        \\            const next_snap = match v.is_even {
        \\                true => addBox(mut s.box, 2),
        \\                _ => subBox(mut s.box, 1)
        \\            }
        \\
        \\            s.sum += next_snap
        \\            s.i += 1
        \\        },
        \\        return: s => ({ box: s.box, sum: s.sum })
        \\    })
        \\
        \\    const local_box: Box = { total: 0, ops: 0 }
        \\    const probe: Probe = { calls: 0, value: in.seed % 3 }
        \\
        \\    const top_val = match (in.seed + 1).is_even {
        \\        true => addBox(mut local_box, 5),
        \\        _ => subBox(mut local_box, 1)
        \\    }
        \\
        \\    const sw_val = match (in.seed * 3) % 4 {
        \\        0 => addBox(mut local_box, 100),
        \\        1 => addBox(mut local_box, 200),
        \\        2 => addBox(mut local_box, 300),
        \\        _ => subBox(mut local_box, 10)
        \\    }
        \\
        \\    const probe_sw = match bumpProbe(mut probe) {
        \\        1 => addBox(mut local_box, 10),
        \\        2 => addBox(mut local_box, 20),
        \\        _ => subBox(mut local_box, 1)
        \\    }
        \\
        \\    const probe_eq = match pickTag(mut probe, in.seed) {
        \\        "alpha" => addBox(mut local_box, 3),
        \\        "beta" => addBox(mut local_box, 7),
        \\        _ => subBox(mut local_box, 2)
        \\    }
        \\
        \\    return {
        \\        loop_sum: looped.sum,
        \\        loop_total: looped.box.total,
        \\        top_val,
        \\        sw_val,
        \\        probe_sw,
        \\        probe_eq,
        \\        box_total: local_box.total,
        \\        box_ops: local_box.ops + looped.box.ops,
        \\        probe_calls: probe.calls
        \\    }
        \\}
        \\
        \\function addBox(mut b: Box, delta: i64): i64 {
        \\    b.total += delta
        \\    b.ops += 1
        \\
        \\    return b.total
        \\}
        \\
        \\function subBox(mut b: Box, delta: i64): i64 {
        \\    b.total -= delta
        \\    b.ops += 1
        \\
        \\    return b.total
        \\}
        \\
        \\function bumpProbe(mut p: Probe): u64 {
        \\    p.calls += 1
        \\
        \\    return p.value
        \\}
        \\
        \\function pickTag(mut p: Probe, seed: u64): string {
        \\    p.calls += 1
        \\
        \\    return seed.is_even ? "alpha" : "beta"
        \\}
    , null);

    defer tmp.cleanup();

    const Result = struct {
        loop_sum: i64,
        loop_total: i64,
        top_val: i64,
        sw_val: i64,
        probe_sw: i64,
        probe_eq: i64,
        box_total: i64,
        box_ops: u64,
        probe_calls: u64,
    };

    try expectRun(tmp.dir, "{\"seed\":1,\"values\":[2,3,4]}", Result{
        .loop_sum = 6,
        .loop_total = 3,
        .top_val = 5,
        .sw_val = -5,
        .probe_sw = 5,
        .probe_eq = 12,
        .box_total = 12,
        .box_ops = 7,
        .probe_calls = 2,
    }, null);

    try expectRun(tmp.dir, "{\"seed\":2,\"values\":[1,4]}", Result{
        .loop_sum = 0,
        .loop_total = 1,
        .top_val = -1,
        .sw_val = 299,
        .probe_sw = 319,
        .probe_eq = 322,
        .box_total = 322,
        .box_ops = 6,
        .probe_calls = 2,
    }, null);
}
