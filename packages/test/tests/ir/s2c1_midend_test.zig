const std = @import("std");
const compiler = @import("compiler");

fn emitSingle(allocator: std.mem.Allocator, source: []const u8) ![]u8 {
    var parsed = try compiler.parse(allocator, source, "main.zx");

    defer parsed.deinit();

    if (parsed.value == .diagnostic) std.debug.print("parse diagnostic: {s}\n", .{parsed.value.diagnostic.message});
    try std.testing.expect(parsed.value == .parsed);

    var analyzed = try compiler.analyze(allocator, parsed.value.parsed);

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) std.debug.print("analyze diagnostic: {s}\n", .{analyzed.value.diagnostic.message});
    try std.testing.expect(analyzed.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, analyzed.value.ir) == null);

    const emitted = try compiler.zig.emit(allocator, analyzed.value.ir);

    errdefer allocator.free(emitted);

    const sentinel = try allocator.allocSentinel(u8, emitted.len, 0);

    @memcpy(sentinel, emitted);
    defer allocator.free(sentinel);

    var tree = try std.zig.Ast.parse(allocator, sentinel, .{});

    defer tree.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), tree.errors.len);

    return emitted;
}

fn emitProject(allocator: std.mem.Allocator, sources: []const compiler.project.Source, entry: []const u8) !compiler.zig.ModuleBundle {
    var analyzed = try compiler.project.analyze(allocator, sources, .{ .entry = entry, .root_dir = "/project" });

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) std.debug.print("project diagnostic: {s}\n", .{analyzed.value.diagnostic.message});
    try std.testing.expect(analyzed.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, analyzed.value.ir) == null);

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    errdefer bundle.deinit();

    try expectValidZig(allocator, bundle.entry.source);

    for (bundle.modules) |module| {
        try expectValidZig(allocator, module.source);
    }

    return bundle;
}

fn expectValidZig(allocator: std.mem.Allocator, source: []const u8) !void {
    const sentinel = try allocator.allocSentinel(u8, source.len, 0);

    @memcpy(sentinel, source);
    defer allocator.free(sentinel);

    var tree = try std.zig.Ast.parse(allocator, sentinel, .{});

    defer tree.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), tree.errors.len);
}

test "midend: skips unused pure-reference bindings and folds empty blocks and identity aliases" {
    const allocator = std.testing.allocator;

    const emitted = try emitSingle(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const unused_alias = in
        \\    const first = in
        \\    const second = first
        \\
        \\    if (in < 10) {
        \\        return second + 1
        \\    }
        \\
        \\    return second + 2
        \\}
    );

    defer allocator.free(emitted);

    const exec_idx = std.mem.indexOf(u8, emitted, "pub fn executeIn(") orelse return error.MissingExecuteIn;
    var remaining: []const u8 = emitted[exec_idx..];

    while (std.mem.indexOf(u8, remaining, "_ = ")) |pos| {
        const discard = "_ = allocator;";

        try std.testing.expect(std.mem.startsWith(u8, remaining[pos..], discard));

        remaining = remaining[pos + discard.len ..];
    }

    try std.testing.expect(std.mem.indexOf(u8, emitted, "unused_alias") == null);
}

test "midend: does not alias mutable loop state across mutation" {
    const allocator = std.testing.allocator;

    const emitted = try emitSingle(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({
        \\        total: in,
        \\        index: 0
        \\    }, {
        \\        while: current => current.index < 3,
        \\        next: current => {
        \\            const before = current.total
        \\
        \\            current.total = current.total + 10
        \\            current.total = before + current.total
        \\            current.index += 1
        \\        },
        \\        return: current => current.total
        \\    })
        \\}
    );

    defer allocator.free(emitted);

    try std.testing.expect(std.mem.indexOf(u8, emitted, "while (") != null);
}

test "midend: mutates exclusive loop.next state fields in place without copy-back" {
    const allocator = std.testing.allocator;

    const direct = try emitSingle(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({
        \\        a: in,
        \\        b: 1,
        \\        index: 0
        \\    }, {
        \\        while: state => state.index < 5,
        \\        next: state => {
        \\            state.a = state.a + state.b
        \\            state.b = state.b + 2
        \\            state.index += 1
        \\        },
        \\        return: state => state.a + state.b
        \\    })
        \\}
    );

    defer allocator.free(direct);

    try std.testing.expect(std.mem.indexOf(u8, direct, "while (") != null);
    try std.testing.expect(std.mem.indexOf(u8, direct, "updated_") == null);
    try std.testing.expect(std.mem.indexOf(u8, direct, ".a = ") != null);
    try std.testing.expect(std.mem.indexOf(u8, direct, ".index = ") != null);

    const captured = try emitSingle(allocator,
        \\export type Input = { base: u64, limit: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const step = in.base + 3
        \\
        \\    return loop({
        \\        sum: 0,
        \\        index: 0
        \\    }, {
        \\        while: state => state.index < in.limit,
        \\        next: state => {
        \\            state.sum = state.sum + step
        \\            state.index += 1
        \\        },
        \\        return: state => state.sum
        \\    })
        \\}
    );

    defer allocator.free(captured);

    try std.testing.expect(std.mem.indexOf(u8, captured, "while (") != null);
    try std.testing.expect(std.mem.indexOf(u8, captured, "updated_") == null);
}

test "midend: handles conditional loop.next branches cleanly and preserves list push loops" {
    const allocator = std.testing.allocator;

    const conditional = try emitSingle(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({
        \\        value: in,
        \\        index: 0
        \\    }, {
        \\        while: state => state.index < 4,
        \\        next: state => {
        \\            if (state.index == 2) {
        \\                state.value = 99
        \\            } else {
        \\                state.value = state.value + 1
        \\            }
        \\
        \\            state.index += 1
        \\        },
        \\        return: state => state.value
        \\    })
        \\}
    );

    defer allocator.free(conditional);

    try std.testing.expect(std.mem.indexOf(u8, conditional, "while (") != null);

    const list_loop = try emitSingle(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\
        \\    return loop({
        \\        items: empty,
        \\        index: 0
        \\    }, {
        \\        while: state => state.index < in,
        \\        next: state => {
        \\            state.items = state.items.push(state.index + 1).value
        \\            state.index += 1
        \\        },
        \\        return: state => state.items
        \\    })
        \\}
    );

    defer allocator.free(list_loop);

    try std.testing.expect(std.mem.indexOf(u8, list_loop, "while (") != null);
}

test "midend: bottom-up DAG inlining, tuple/object SROA, and literal projection folding" {
    const allocator = std.testing.allocator;

    var bundle = try emitProject(allocator, &.{
        .{
            .path = "main.zx",
            .source =
            \\import mid from "./mid"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const p = mid(in)
            \\    const literal_tuple: [u64, bool] = [in + 3, true]
            \\    const literal_object = { a: in + 4, b: 9 }
            \\
            \\    return p[0] + p[1] + literal_tuple[0] + literal_object.a
            \\}
            ,
        },
        .{
            .path = "mid.zx",
            .source =
            \\import leaf from "./leaf"
            \\
            \\export type Input = u64
            \\
            \\export type Output = [u64, u64]
            \\
            \\export default function (in: Input): Output {
            \\    return [leaf(in), in + 2]
            \\}
            ,
        },
        .{
            .path = "leaf.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in + 1
            \\}
            ,
        },
    }, "main.zx");

    defer bundle.deinit();

    try std.testing.expectEqual(@as(usize, 0), bundle.entry.imports.len);

    var sroa_bundle = try emitProject(allocator, &.{
        .{
            .path = "main.zx",
            .source =
            \\import pickA from "./pick_a"
            \\import pickFirst from "./pick_first"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const tuple_value = pickFirst([in + 3, true])
            \\    const object_value = pickA({ a: in + 4, b: 9 })
            \\
            \\    return pickFirst([in + 2, false]) + tuple_value + object_value
            \\}
            ,
        },
        .{
            .path = "pick_first.zx",
            .source =
            \\export type Input = [u64, bool]
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in[0]
            \\}
            ,
        },
        .{
            .path = "pick_a.zx",
            .source =
            \\export type Input = { a: u64, b: u64 }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in.a
            \\}
            ,
        },
    }, "main.zx");

    defer sroa_bundle.deinit();

    try std.testing.expectEqual(@as(usize, 0), sroa_bundle.entry.imports.len);
    try std.testing.expect(std.mem.indexOf(u8, sroa_bundle.entry.source, ".@") == null);
}
