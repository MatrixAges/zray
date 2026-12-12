const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");

fn collectGeneratorCandidates(allocator: std.mem.Allocator, source: []const u8) ![]lint.source.ShortcutWarning {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "analyzeProject diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .ir);

    const program = result.value.ir;
    var out: std.ArrayList(lint.source.ShortcutWarning) = .empty;

    for (try lint.source.collectGeneratorCandidates(
        allocator,
        source,
        program.expressions,
        program.body.control.*,
        program.symbols,
        program.types,
        @intCast(@backingInt(program.input_type)),
        @intCast(@backingInt(program.output_type)),
    )) |item| {
        try out.append(allocator, item);
    }

    for (program.functions.expressions, 0..) |exprs, idx| {
        for (try lint.source.collectGeneratorCandidates(
            allocator,
            source,
            exprs,
            program.functions.control[idx],
            program.functions.symbols[idx],
            program.types,
            program.functions.input_types[idx],
            program.functions.output_types[idx],
        )) |item| {
            try out.append(allocator, item);
        }
    }

    return out.toOwnedSlice(allocator);
}

fn expectCount(label: []const u8, warnings: []const lint.source.ShortcutWarning, expected: usize) !void {
    if (warnings.len != expected) {
        std.debug.print("[{s}] expected {d} generator candidate(s), got {d}:\n", .{ label, expected, warnings.len });

        for (warnings) |w| std.debug.print("  - {s}\n", .{w.message});

        return error.TestUnexpectedGeneratorCandidates;
    }
}

fn expectHas(warnings: []const lint.source.ShortcutWarning, needle: []const u8) !void {
    for (warnings) |w| {
        if (std.mem.indexOf(u8, w.message, needle) != null) return;
    }

    std.debug.print("expected generator candidate containing '{s}', got {d}:\n", .{ needle, warnings.len });

    for (warnings) |w| std.debug.print("  - {s}\n", .{w.message});

    return error.TestExpectedGeneratorCandidate;
}

test "generator G0: G1 single-pass-list detects transform and sequential loop consumers and skips escapes/lookahead" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const pos_transform = try collectGeneratorCandidates(
        alloc,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\
        \\    const items = loop({
        \\        idx: 0,
        \\        out: empty
        \\    }, {
        \\        while: s => s.idx < in,
        \\        next: s => {
        \\            s.out = s.out.push(s.idx * 2).value
        \\            s.idx += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const zero: u64 = 0
        \\
        \\    return items.reduce((acc, v) => acc + v, zero).part
        \\}
    );

    try expectCount("G1 pos_transform", pos_transform, 1);
    try expectHas(pos_transform, "[G1 single-pass-list]");
    try expectHas(pos_transform, "collection transform");

    const pos_seq = try collectGeneratorCandidates(
        alloc,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\
        \\    const items = loop({
        \\        idx: 0,
        \\        out: empty
        \\    }, {
        \\        while: s => s.idx < in,
        \\        next: s => {
        \\            s.out = s.out.push(s.idx + 1).value
        \\            s.idx += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    return loop({
        \\        i: 0,
        \\        total: 0
        \\    }, {
        \\        while: s => s.i < items.length,
        \\        next: s => {
        \\            s.total += items[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    );

    try expectCount("G1 pos_seq", pos_seq, 1);
    try expectHas(pos_seq, "[G1 single-pass-list]");
    try expectHas(pos_seq, "sequential loop");

    const neg = try collectGeneratorCandidates(
        alloc,
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\
        \\    const lookahead_src = loop({
        \\        idx: 0,
        \\        out: empty
        \\    }, {
        \\        while: s => s.idx < in,
        \\        next: s => {
        \\            s.out = s.out.push(s.idx).value
        \\            s.idx += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const lookahead_sum = loop({
        \\        i: 0,
        \\        acc: 0
        \\    }, {
        \\        while: s => s.i + 1 < lookahead_src.length,
        \\        next: s => {
        \\            s.acc += lookahead_src[s.i + 1]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    const empty2: u64[] = []
        \\
        \\    const used_twice = loop({
        \\        idx: 0,
        \\        out: empty2
        \\    }, {
        \\        while: s => s.idx < in,
        \\        next: s => {
        \\            s.out = s.out.push(s.idx).value
        \\            s.idx += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const zero: u64 = 0
        \\    const a = used_twice.length
        \\    const b = used_twice.reduce((x, y) => x + y, zero).part
        \\
        \\    return [a + b + lookahead_sum]
        \\}
    );

    try expectCount("G1 neg", neg, 0);
}

test "generator G0: G2 cursor-step detects tuple and object cursors and skips diagnostic objects" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const pos_tuple = try collectGeneratorCandidates(
        alloc,
        \\export type Cursor = {
        \\    values: u64[],
        \\    pos: u64
        \\}
        \\
        \\export type Input = Cursor
        \\
        \\export type Output = [Cursor, u64?]
        \\
        \\export default function (in: Input): Output {
        \\    if (in.pos >= in.values.length) {
        \\        return [in, null]
        \\    }
        \\
        \\    return [{ ...in, pos: in.pos + 1 }, in.values[in.pos]]
        \\}
    );

    try expectCount("G2 pos_tuple", pos_tuple, 1);
    try expectHas(pos_tuple, "[G2 cursor-step]");

    const pos_obj = try collectGeneratorCandidates(
        alloc,
        \\export type Input = {
        \\    values: u64[],
        \\    index: u64
        \\}
        \\
        \\export type Output = {
        \\    next_index: u64,
        \\    item?: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    if (in.index >= in.values.length) {
        \\        return { next_index: in.index, item: null }
        \\    }
        \\
        \\    return { next_index: in.index + 1, item: in.values[in.index] }
        \\}
    );

    try expectCount("G2 pos_obj", pos_obj, 1);
    try expectHas(pos_obj, "[G2 cursor-step]");

    const neg_diag = try collectGeneratorCandidates(
        alloc,
        \\export type Input = {
        \\    pos: u64,
        \\    limit: u64
        \\}
        \\
        \\export type Output = {
        \\    next_pos: u64,
        \\    diagnostic?: string
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    if (in.pos >= in.limit) {
        \\        return { next_pos: in.pos, diagnostic: "oob" }
        \\    }
        \\
        \\    return { next_pos: in.pos + 1, diagnostic: null }
        \\}
    );

    try expectCount("G2 neg_diag", neg_diag, 0);
}

test "generator G0: G2 incremental-machine detects enum phase push loops and excludes frame stacks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const pos = try collectGeneratorCandidates(
        alloc,
        \\export enum Phase {
        \\    Start,
        \\    Emit,
        \\    Done
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const out: u64[] = []
        \\
        \\    return loop({
        \\        phase: Phase.Start,
        \\        idx: 0,
        \\        items: out
        \\    }, {
        \\        while: s => s.phase != Phase.Done,
        \\        next: s => {
        \\            if (s.phase == Phase.Start) {
        \\                s.phase = Phase.Emit
        \\            } else if (s.idx < in) {
        \\                s.items = s.items.push(s.idx).value
        \\                s.idx += 1
        \\            } else {
        \\                s.phase = Phase.Done
        \\            }
        \\        },
        \\        return: s => s.items
        \\    })
        \\}
    );

    try expectCount("G2 machine pos", pos, 1);
    try expectHas(pos, "[G2 incremental-machine]");

    const neg_walk_stack = try collectGeneratorCandidates(
        alloc,
        \\export enum Visit {
        \\    Enter,
        \\    Exit
        \\}
        \\
        \\export type Frame = {
        \\    visit: Visit,
        \\    node: u64
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const out: u64[] = []
        \\
        \\    return loop({
        \\        stack: [{ visit: Visit.Enter, node: in }],
        \\        items: out
        \\    }, {
        \\        while: s => s.stack.isNotEmpty,
        \\        next: s => {
        \\            const [rest, top] = s.stack.pop()
        \\
        \\            s.stack = rest
        \\
        \\            if (top.isNotNull) {
        \\                s.items = s.items.push(top.node).value
        \\            }
        \\        },
        \\        return: s => s.items
        \\    })
        \\}
    );

    try expectCount("G2 machine neg_walk_stack", neg_walk_stack, 0);
}

comptime {
    _ = @import("syntax_test.zig");
    _ = @import("fusion_test.zig");
    _ = @import("cross_module_test.zig");
    _ = @import("lint_test.zig");
}
