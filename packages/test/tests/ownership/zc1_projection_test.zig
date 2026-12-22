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
