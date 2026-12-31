const std = @import("std");
const compiler = @import("compiler");

fn countOccurrences(haystack: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var index: usize = 0;

    while (std.mem.indexOfPos(u8, haystack, index, needle)) |pos| {
        count += 1;
        index = pos + needle.len;
    }

    return count;
}

const common_types =
    \\export type Inner = {
    \\    tags: u8[],
    \\    a: u8[],
    \\    b: u8[],
    \\    c: u8[],
    \\    d: u8[],
    \\    e: u8[],
    \\    f: u8[],
    \\    count: u64
    \\}
    \\export type Chunk = {
    \\    expressions: Inner,
    \\    meta: u64,
    \\    extra: u8[]
    \\}
    \\export enum Item { Empty, Full(Chunk) }
;

test "union match payload scalar and length projection avoids state_reference and fromSlice" {
    const source = common_types ++
        \\export type Input = { item: Item, seed: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return match in.item {
        \\        Item.Empty => 0,
        \\        Item.Full(chunk) => chunk.expressions.tags.length + chunk.expressions.count + in.seed,
        \\    }
        \\}
    ;

    var analysis = try compiler.project.analyze(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx", .root_dir = "/project" },
    );

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "state_reference_") == null);
    try std.testing.expect(countOccurrences(bundle.source, ".fromSlice(") == 0);
}

test "union match payload single slice projection converts at most one leaf slice" {
    const source = common_types ++
        \\export type Input = { item: Item }
        \\export type Output = u8[]
        \\export default function (in: Input): Output {
        \\    return match in.item {
        \\        Item.Empty => [],
        \\        Item.Full(chunk) => chunk.expressions.tags,
        \\    }
        \\}
    ;

    var analysis = try compiler.project.analyze(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx", .root_dir = "/project" },
    );

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("--- zc1 test2 ---\n{s}\n", .{bundle.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "state_reference_") == null);

    // One fromSlice for the empty `[]` arm and one for the single projected leaf `tags`.
    try std.testing.expect(countOccurrences(bundle.source, ".fromSlice(") <= 2);
    try std.testing.expect(std.mem.indexOf(u8, bundle.source, ".expressions).a") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.source, ").extra") == null);
}

test "represented union match payload single-field projection skips whole-table fromSlice" {
    const source =
        \\export type Inner = {
        \\    tags: u64[],
        \\    a: u64[],
        \\    b: u64[],
        \\    c: u64[],
        \\    count: u64
        \\}
        \\export type Chunk = {
        \\    expressions: Inner,
        \\    meta: u64,
        \\    extra: u64[]
        \\}
        \\export enum Item { Empty, Full(Chunk) }
        \\export type Input = { item: Item, make: bool, seed: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const base_tags: u64[] = [in.seed]
        \\    const base_a: u64[] = [2]
        \\    const base_extra: u64[] = [6]
        \\    const built: Chunk = {
        \\        expressions: {
        \\            tags: base_tags.push(1)[0],
        \\            a: base_a.push(3)[0],
        \\            b: [4],
        \\            c: [5],
        \\            count: 7
        \\        },
        \\        meta: 9,
        \\        extra: base_extra.push(7)[0]
        \\    }
        \\    const selected: Item = match {
        \\        in.make => Item.Full(built),
        \\        _ => in.item
        \\    }
        \\    return match selected {
        \\        Item.Empty => 0,
        \\        Item.Full(chunk) => chunk.expressions.tags.length + chunk.expressions.count,
        \\    }
        \\}
    ;

    var analysis = try compiler.project.analyze(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx", .root_dir = "/project" },
    );

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("zc1 test5 diag: {s}\n", .{analysis.value.diagnostic.message});
    }

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);
    errdefer std.debug.print("--- zc1 test5 ---\n{s}\n", .{bundle.source});

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "state_reference_") == null);

    // Switch arm on `chunk` must project `chunk.expressions.tags` directly without converting sibling fields a/b/c/extra.
    const switch_pos = std.mem.indexOf(u8, bundle.source, "switch (") orelse return error.MissingSwitch;
    const after_switch = bundle.source[switch_pos..];

    try std.testing.expect(std.mem.indexOf(u8, after_switch, ".fromSlice(") == null);
}

test "union match payload projection inside loop with mutated accumulator avoids state_reference and fromSlice" {
    const source = common_types ++
        \\export type Input = { item: Item, limit: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    return loop({ index: 0, total: 0 }, {
        \\        while: s => s.index < in.limit,
        \\        next: s => {
        \\            const part: u64 = match in.item {
        \\                Item.Empty => 0,
        \\                Item.Full(chunk) => chunk.expressions.tags.length + chunk.expressions.count,
        \\            }
        \\            s.total += part
        \\            s.index += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;

    var analysis = try compiler.project.analyze(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx", .root_dir = "/project" },
    );

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "state_reference_") == null);
    try std.testing.expect(countOccurrences(bundle.source, ".fromSlice(") == 0);
}

test "mutated state-symbol struct read inside loop stays valid without double conversion" {
    const source =
        \\export type State = { items: u64[], count: u64 }
        \\export type Input = { seed: u64, limit: u64 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const base: u64[] = [in.seed]
        \\    const pushed = base.push(in.seed + 1)[0]
        \\    const initial: State = { items: pushed, count: in.seed }
        \\    return loop({ state: initial, index: 0, total: 0 }, {
        \\        while: cur => cur.index < in.limit,
        \\        next: cur => {
        \\            cur.total += cur.state.items.length + cur.state.count
        \\            cur.state = { ...cur.state, count: cur.state.count + 1 }
        \\            cur.index += 1
        \\        },
        \\        return: cur => cur.total
        \\    })
        \\}
    ;

    var analysis = try compiler.project.analyze(
        std.testing.allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx", .root_dir = "/project" },
    );

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "state_reference_") == null);
}

fn checkProjection(sources: []const compiler.project.Source, check: *const fn ([]const u8) anyerror!void, runner: []const u8) !void {
    const allocator = std.testing.allocator;
    var analysis = try compiler.project.analyze(allocator, sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(allocator, analysis.value.ir);

    defer bundle.deinit(allocator);

    try check(bundle.source);

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "app.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner });

    const path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(path);

    var args = std.heap.ArenaAllocator.init(allocator);

    defer args.deinit();

    const scratch = args.allocator();

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{
            "zig", "test",
            "--dep", "zxc_abi",
            "--dep", "zxc_standard",
            try std.fmt.allocPrint(scratch, "-Mroot={s}/runner.zig", .{path}),
            try std.fmt.allocPrint(scratch, "-Mzxc_abi={s}/abi.zig", .{path}),
            "--dep", "zxc_abi",
            "--dep", "sha256_backend",
            "--dep", "bytes_backend",
            "-Mzxc_standard=../std/src/root.zig",
            "-Msha256_backend=../std/src/crypto/sha256.zig",
            "-Mbytes_backend=../std/src/bytes/fast.zig",
        },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer allocator.free(proc.stdout);
    defer allocator.free(proc.stderr);

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("{s}\n{s}\n", .{ proc.stdout, proc.stderr });

        return error.ChildProcessFailed;
    }
}

fn checkLoopAllocations(source: []const u8) !void {
    const allocator = std.testing.allocator;
    const text = try allocator.dupeSentinel(u8, source, 0);

    defer allocator.free(text);

    var tree = try std.zig.Ast.parse(allocator, text, .{});

    defer tree.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), tree.errors.len);

    var loops: usize = 0;

    for (0..tree.nodes.len) |i| {
        const node: std.zig.Ast.Node.Index = @fromBackingInt(@intCast(i));

        if (tree.fullWhile(node) == null) continue;

        // Include the condition, where reading parts.length used to rebuild the list.
        const loop = tree.getNodeSource(node);

        try std.testing.expectEqual(@as(usize, 0), countOccurrences(loop, "allocator.alloc("));
        try std.testing.expectEqual(@as(usize, 0), countOccurrences(loop, "(allocator).alloc("));

        loops += 1;
    }

    try std.testing.expect(loops >= 4);
}

test "BT-24: zero-rebuild nested slice loop on direct param, local alias, and parallelMap result" {
    const direct =
        \\export type Row = { value: u64 }
        \\
        \\export type Input = Row[][]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < in.length,
        \\        next: s => {
        \\            s.total += in[s.i][0].value
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;

    const main =
        \\import direct from "./direct"
        \\
        \\import type { Row } from "./direct"
        \\
        \\export type Input = { parts: Row[][] }
        \\
        \\export type Output = {
        \\    direct_sum: u64,
        \\    lengths: u64,
        \\    last_sum: u64,
        \\    mapped_sum: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const parts = in.parts
        \\
        \\    const lengths = loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < in.parts.length,
        \\        next: s => {
        \\            s.total += in.parts[s.i].length
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\
        \\    const last_sum = loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < parts.length,
        \\        next: s => {
        \\            const rows = parts[s.i]
        \\
        \\            s.total += rows[rows.length - 1].value
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\
        \\    return {
        \\        direct_sum: direct(parts),
        \\        lengths,
        \\        last_sum,
        \\        mapped_sum: mappedSum(parts)
        \\    }
        \\}
        \\
        \\function mappedSum(items: Row[][]): u64 {
        \\    const parts = items.parallelMap(rows => rows.tail)
        \\
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < parts.length,
        \\        next: s => {
        \\            s.total += parts[s.i][0].value
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;

    try checkProjection(&.{
        .{ .path = "main.zx", .source = main },
        .{ .path = "direct.zx", .source = direct },
    }, checkLoopAllocations,
        \\const std = @import("std");
        \\const app = @import("app.zig");
        \\
        \\test "uneven groups preserve first, last and mapped rows" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try app.execute(&arena, .{ .parts = &.{
        \\        &.{ .{ .value = 2 }, .{ .value = 3 }, .{ .value = 5 } },
        \\        &.{ .{ .value = 7 }, .{ .value = 11 } },
        \\        &.{ .{ .value = 13 }, .{ .value = 17 }, .{ .value = 19 } },
        \\    } });
        \\
        \\    try std.testing.expectEqual(@as(u64, 22), out.direct_sum);
        \\    try std.testing.expectEqual(@as(u64, 8), out.lengths);
        \\    try std.testing.expectEqual(@as(u64, 35), out.last_sum);
        \\    try std.testing.expectEqual(@as(u64, 31), out.mapped_sum);
        \\}
    );
}

fn checkAsciiSlice(source: []const u8) !void {
    try std.testing.expect(std.mem.indexOf(u8, source, "error.InvalidUtf8Boundary") == null);
}

fn checkUnprovenSlices(source: []const u8) !void {
    try std.testing.expect(countOccurrences(source, "error.InvalidUtf8Boundary") >= 2);
}

test "BT-25: ASCII-delimiter string.slice omits InvalidUtf8Boundary while dynamic and non-ASCII preserve runtime check" {
    const ascii =
        \\export type Input = string
        \\
        \\export type Output = { left: string, right: string }
        \\
        \\export default function (in: Input): Output {
        \\    return split(in)
        \\}
        \\
        \\function split(s: string): Output {
        \\    const pos = s.indexOf(59)
        \\
        \\    if (pos.is_not_null) {
        \\        return { left: s.slice(0, pos), right: s.slice(pos + 1, s.length) }
        \\    }
        \\
        \\    return { left: s, right: "" }
        \\}
    ;

    try checkProjection(&.{.{ .path = "main.zx", .source = ascii }}, checkAsciiSlice,
        \\const std = @import("std");
        \\const app = @import("app.zig");
        \\
        \\test "split on a single ASCII byte between multibyte characters" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const out = try app.execute(&arena, "茶;é");
        \\
        \\    try std.testing.expectEqualStrings("茶", out.left);
        \\    try std.testing.expectEqualStrings("é", out.right);
        \\}
    );

    const unproven =
        \\import bytes from "std:bytes"
        \\
        \\export type Input = { text: string, dyn?: u64 }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    const s = in.text
        \\    const dyn = in.dyn
        \\
        \\    if (dyn.is_not_null) {
        \\        return s.slice(0, dyn)
        \\    }
        \\
        \\    const pos = bytes.indexOfText(s.bytes, 0, "é")
        \\
        \\    if (pos.is_not_null) {
        \\        return s.slice(pos + 1, s.length)
        \\    }
        \\
        \\    return s
        \\}
    ;

    try checkProjection(&.{.{ .path = "main.zx", .source = unproven }}, checkUnprovenSlices,
        \\const std = @import("std");
        \\const app = @import("app.zig");
        \\
        \\test "reject continuation bytes at either end of a slice" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const text = "aéz";
        \\    const prefix = try app.execute(&arena, .{ .text = text, .dyn = 3 });
        \\
        \\    try std.testing.expectEqualStrings("aé", prefix);
        \\    try std.testing.expectError(error.InvalidUtf8Boundary, app.execute(&arena, .{ .text = text, .dyn = 2 }));
        \\    try std.testing.expectError(error.InvalidUtf8Boundary, app.execute(&arena, .{ .text = text, .dyn = null }));
        \\}
    );
}
