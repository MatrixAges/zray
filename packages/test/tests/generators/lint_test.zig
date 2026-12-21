const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");

fn freeWarnings(allocator: std.mem.Allocator, warnings: []const lint.source.ShortcutWarning) void {
    for (warnings) |w| allocator.free(w.message);

    allocator.free(warnings);
}

fn collectSourceHintsChecked(allocator: std.mem.Allocator, source: []const u8) ![]lint.source.ShortcutWarning {
    var parsed = try compiler.parse(allocator, source, "main.zx");

    defer parsed.deinit();

    if (parsed.value == .diagnostic) {
        std.debug.print(
            "parse diagnostic ({s}): {s}\n",
            .{ @tagName(parsed.value.diagnostic.code), parsed.value.diagnostic.message },
        );
    }

    try std.testing.expect(parsed.value == .parsed);

    return lint.source.collectGeneratorSourceHints(allocator, source);
}

fn collectG1IrHints(allocator: std.mem.Allocator, source: []const u8) ![]lint.source.ShortcutWarning {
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

    errdefer {
        for (out.items) |w| allocator.free(w.message);

        out.deinit(allocator);
    }

    const root_items = try lint.source.collectG1GeneratorCandidates(
        allocator,
        source,
        program.expressions,
        program.body.control.*,
        program.symbols,
        program.types,
        @intCast(@backingInt(program.input_type)),
        @intCast(@backingInt(program.output_type)),
    );

    defer allocator.free(root_items);

    for (root_items) |item| {
        try out.append(allocator, item);
    }

    for (program.functions.expressions, 0..) |exprs, idx| {
        const fn_items = try lint.source.collectG1GeneratorCandidates(
            allocator,
            source,
            exprs,
            program.functions.control[idx],
            program.functions.symbols[idx],
            program.types,
            program.functions.input_types[idx],
            program.functions.output_types[idx],
        );

        defer allocator.free(fn_items);

        for (fn_items) |item| {
            try out.append(allocator, item);
        }
    }

    return out.toOwnedSlice(allocator);
}

fn expectHasPrefix(label: []const u8, warnings: []const lint.source.ShortcutWarning, prefix: []const u8) !void {
    for (warnings) |w| {
        if (std.mem.startsWith(u8, w.message, prefix)) {
            return;
        }
    }

    std.debug.print("[{s}] expected warning starting with `{s}`, got {d}:\n", .{ label, prefix, warnings.len });

    for (warnings) |w| {
        std.debug.print("  - ({d}..{d}) {s}\n", .{ w.span.start, w.span.end, w.message });
    }

    return error.TestExpectedPrefix;
}

fn expectNone(label: []const u8, warnings: []const lint.source.ShortcutWarning) !void {
    if (warnings.len == 0) return;

    std.debug.print("[{s}] expected 0 warnings, got {d}:\n", .{ label, warnings.len });

    for (warnings) |w| {
        std.debug.print("  - ({d}..{d}) {s}\n", .{ w.span.start, w.span.end, w.message });
    }

    return error.TestExpectedNone;
}

test "generator lint G1 rule 1: prefer-generator-single-pass source and IR" {
    const allocator = std.testing.allocator;

    const src_transform_map =
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\
        \\    const doubled = loop({
        \\        i: 0,
        \\        out: empty_u64
        \\    }, {
        \\        while: cur => cur.i < in.length,
        \\        next: cur => {
        \\            if (in[cur.i] > 2) {
        \\                cur.out = cur.out.push(in[cur.i] * 2).value
        \\            }
        \\
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.out
        \\    })
        \\
        \\    return doubled.map(x => x + 1)
        \\}
        \\
    ;

    const src_hints = try collectSourceHintsChecked(allocator, src_transform_map);

    defer freeWarnings(allocator, src_hints);

    try expectHasPrefix("single-pass-transform-map", src_hints, "[prefer-generator-single-pass]");

    const src_transform_ir =
        \\export type Input = u64[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\
        \\    const doubled = loop({
        \\        i: 0,
        \\        out: empty_u64
        \\    }, {
        \\        while: cur => cur.i < in.length,
        \\        next: cur => {
        \\            cur.out = cur.out.push(in[cur.i] * 2).value
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.out
        \\    })
        \\
        \\    const zero: u64 = 0
        \\
        \\    return doubled.reduce((acc, v) => acc + v, zero).part
        \\}
        \\
    ;

    const ir_hints = try collectG1IrHints(allocator, src_transform_ir);

    defer freeWarnings(allocator, ir_hints);

    try expectHasPrefix("single-pass-ir", ir_hints, "[prefer-generator-single-pass]");

    const src_seq_loop =
        \\export type Input = u64[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\    const zero: u64 = 0
        \\    const evens = loop({ i: 0, out: empty_u64 }, {
        \\        while: cur => cur.i < in.length,
        \\        next: cur => {
        \\            if (in[cur.i] % 2 == 0) {
        \\                cur.out = cur.out.push(in[cur.i]).value
        \\            }
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.out
        \\    })
        \\    return loop({ j: 0, sum: zero }, {
        \\        while: cur => cur.j < evens.length,
        \\        next: cur => {
        \\            cur.sum += evens[cur.j]
        \\            cur.j += 1
        \\        },
        \\        return: cur => cur.sum
        \\    })
        \\}
    ;

    const loop_hints = try collectSourceHintsChecked(allocator, src_seq_loop);

    defer freeWarnings(allocator, loop_hints);

    try expectHasPrefix("single-pass-loop", loop_hints, "[prefer-generator-single-pass]");
}

test "generator lint G1 rule 1 negative: returned, multi-use, or random-indexed list stays silent" {
    const allocator = std.testing.allocator;

    const src_random_idx =
        \\export type Input = u64[]
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\    const zero: u64 = 0
        \\    const items = loop({ i: 0, out: empty_u64 }, {
        \\        while: cur => cur.i < in.length,
        \\        next: cur => {
        \\            cur.out = cur.out.push(in[cur.i]).value
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.out
        \\    })
        \\    return loop({ j: 0, sum: zero }, {
        \\        while: cur => cur.j + 1 < items.length,
        \\        next: cur => {
        \\            cur.sum += items[cur.j + 1]
        \\            cur.j += 1
        \\        },
        \\        return: cur => cur.sum
        \\    })
        \\}
    ;
    const h_rand = try collectSourceHintsChecked(allocator, src_random_idx);

    defer freeWarnings(allocator, h_rand);

    try expectNone("random-idx-neg", h_rand);

    const src_returned =
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\    const items = loop({ i: 0, out: empty_u64 }, {
        \\        while: cur => cur.i < in.length,
        \\        next: cur => {
        \\            cur.out = cur.out.push(in[cur.i] + 1).value
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.out
        \\    })
        \\    return items
        \\}
    ;
    const h_ret = try collectSourceHintsChecked(allocator, src_returned);

    defer freeWarnings(allocator, h_ret);

    try expectNone("returned-list-neg", h_ret);
}

test "generator lint G1 rule 2: prefer-generator-producer positive and negative" {
    const allocator = std.testing.allocator;

    const src_pos =
        \\export type Input = u64[]
        \\export type Output = u64[]
        \\
        \\function collectEvens(xs: u64[]): u64[] {
        \\    const empty_u64: u64[] = []
        \\    return loop({ i: 0, out: empty_u64 }, {
        \\        while: cur => cur.i < xs.length,
        \\        next: cur => {
        \\            if (xs[cur.i] % 2 == 0) {
        \\                cur.out = cur.out.push(xs[cur.i]).value
        \\            }
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.out
        \\    })
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return collectEvens(in).map(x => x * 3)
        \\}
    ;
    const h_pos = try collectSourceHintsChecked(allocator, src_pos);

    defer freeWarnings(allocator, h_pos);

    try expectHasPrefix("producer-pos", h_pos, "[prefer-generator-producer]");

    const src_neg =
        \\export type Input = u64[]
        \\export type Output = u64
        \\
        \\function collectEvens(xs: u64[]): u64[] {
        \\    const empty_u64: u64[] = []
        \\    return loop({ i: 0, out: empty_u64 }, {
        \\        while: cur => cur.i < xs.length,
        \\        next: cur => {
        \\            if (xs[cur.i] % 2 == 0) {
        \\                cur.out = cur.out.push(xs[cur.i]).value
        \\            }
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.out
        \\    })
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const xs = collectEvens(in)
        \\    return xs.length + xs[0]
        \\}
    ;
    const h_neg = try collectSourceHintsChecked(allocator, src_neg);

    defer freeWarnings(allocator, h_neg);

    try expectNone("producer-neg-stored", h_neg);
}

test "generator lint G1 rule 3: prefer-yield-spread (3a collected loop & 3b nested push loops)" {
    const allocator = std.testing.allocator;

    const src_3a =
        \\export type Input = u64
        \\
        \\function sub(n: u64): Seq<u64> {
        \\    loop({ i: 0 }, {
        \\        while: cur => cur.i < n,
        \\        next: cur => {
        \\            yield cur.i
        \\            cur.i += 1
        \\        }
        \\    })
        \\}
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    const parts = sub(in).map(x => x + 1).collect()
        \\    loop({ j: 0 }, {
        \\        while: cur => cur.j < parts.length,
        \\        next: cur => {
        \\            yield parts[cur.j]
        \\            cur.j += 1
        \\        }
        \\    })
        \\}
    ;
    const h_3a = try collectSourceHintsChecked(allocator, src_3a);

    defer freeWarnings(allocator, h_3a);

    try expectHasPrefix("yield-spread-3a", h_3a, "[prefer-yield-spread]");

    const src_3b =
        \\export type Input = u64[][]
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\    const flat = loop({ i: 0, acc: empty_u64 }, {
        \\        while: outer => outer.i < in.length,
        \\        next: outer => {
        \\            const row = in[outer.i]
        \\            outer.acc = loop({ j: 0, acc: outer.acc }, {
        \\                while: inner => inner.j < row.length,
        \\                next: inner => {
        \\                    inner.acc = inner.acc.push(row[inner.j]).value
        \\                    inner.j += 1
        \\                },
        \\                return: inner => inner.acc
        \\            })
        \\            outer.i += 1
        \\        },
        \\        return: outer => outer.acc
        \\    })
        \\    return flat.filter(x => x > 0)
        \\}
    ;
    const h_3b = try collectSourceHintsChecked(allocator, src_3b);

    defer freeWarnings(allocator, h_3b);

    try expectHasPrefix("yield-spread-3b", h_3b, "[prefer-yield-spread]");

    const src_3a_neg =
        \\export type Input = u64
        \\
        \\function sub(n: u64): Seq<u64> {
        \\    loop({ i: 0 }, {
        \\        while: cur => cur.i < n,
        \\        next: cur => {
        \\            yield cur.i
        \\            cur.i += 1
        \\        }
        \\    })
        \\}
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    const parts = sub(in).map(x => x + 1).collect()
        \\    loop({ j: 0 }, {
        \\        while: cur => cur.j < parts.length,
        \\        next: cur => {
        \\            yield parts[cur.j] + 10
        \\            cur.j += 1
        \\        }
        \\    })
        \\}
    ;
    const h_3a_neg = try collectSourceHintsChecked(allocator, src_3a_neg);

    defer freeWarnings(allocator, h_3a_neg);

    try expectNone("yield-spread-3a-transformed-neg", h_3a_neg);
}

test "generator lint G1 rule 4: generator-unnecessary-collect positive and negative" {
    const allocator = std.testing.allocator;

    const src_pos =
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\function genItems(n: u64): Seq<u64> {
        \\    loop({ i: 0 }, {
        \\        while: cur => cur.i < n,
        \\        next: cur => {
        \\            if (cur.i % 2 == 0) {
        \\                yield cur.i
        \\            }
        \\            cur.i += 1
        \\        }
        \\    })
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return genItems(in).collect()
        \\}
    ;
    const h_pos = try collectSourceHintsChecked(allocator, src_pos);

    defer freeWarnings(allocator, h_pos);

    try expectHasPrefix("unnecessary-collect-pos", h_pos, "[generator-unnecessary-collect]");

    const src_neg =
        \\export type Input = u64
        \\export type Output = u64[]
        \\
        \\function genItems(n: u64): Seq<u64> {
        \\    loop({ i: 0 }, {
        \\        while: cur => cur.i < n,
        \\        next: cur => {
        \\            if (cur.i % 2 == 0) {
        \\                yield cur.i
        \\            }
        \\            cur.i += 1
        \\        }
        \\    })
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return genItems(in).map(x => x * 2).collect()
        \\}
    ;
    const h_neg = try collectSourceHintsChecked(allocator, src_neg);

    defer freeWarnings(allocator, h_neg);

    try expectNone("unnecessary-collect-neg-pipeline", h_neg);
}

test "generator lint G1 rule 5: generator-trivial-passthrough positive and negative" {
    const allocator = std.testing.allocator;

    const src_pos =
        \\export type Input = u64[]
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    loop({ i: 0 }, {
        \\        while: cur => cur.i < in.length,
        \\        next: cur => {
        \\            yield in[cur.i]
        \\            cur.i += 1
        \\        }
        \\    })
        \\}
    ;
    const h_pos = try collectSourceHintsChecked(allocator, src_pos);

    defer freeWarnings(allocator, h_pos);

    try expectHasPrefix("trivial-passthrough-pos", h_pos, "[generator-trivial-passthrough]");

    const src_filtered =
        \\export type Input = u64[]
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    loop({ i: 0 }, {
        \\        while: cur => cur.i < in.length,
        \\        next: cur => {
        \\            if (in[cur.i] > 0) {
        \\                yield in[cur.i]
        \\            }
        \\            cur.i += 1
        \\        }
        \\    })
        \\}
    ;
    const h_neg = try collectSourceHintsChecked(allocator, src_filtered);

    defer freeWarnings(allocator, h_neg);

    try expectNone("trivial-passthrough-neg-filter", h_neg);
}

pub const G2 = struct {
    pub const tuple =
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
    ;

    pub const object =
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
    ;

    pub const diagnostic =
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
    ;

    pub const machine =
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
    ;

    pub const walk_stack =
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
        \\        while: s => s.stack.is_not_empty,
        \\        next: s => {
        \\            const [rest, top] = s.stack.pop()
        \\
        \\            s.stack = rest
        \\
        \\            if (top.is_not_null) {
        \\                s.items = s.items.push(top.node).value
        \\            }
        \\        },
        \\        return: s => s.items
        \\    })
        \\}
    ;

    pub const config =
        \\export type Input = { index: u64, mode: u8 }
        \\
        \\export type Output = {
        \\    index: u64,
        \\    mode: u8,
        \\    out?: string,
        \\    target?: string,
        \\    cpu?: string,
        \\    solver?: string
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        index: in.index,
        \\        mode: in.mode,
        \\        out: null,
        \\        target: null,
        \\        cpu: null,
        \\        solver: null
        \\    }
        \\}
    ;
};

test "generator lint G2: cursor steps yield one optional item" {
    const allocator = std.testing.allocator;
    const tuple = try collectG1IrHints(allocator, G2.tuple);

    defer freeWarnings(allocator, tuple);

    try expectHasPrefix("tuple", tuple, "[prefer-cursor-step]");

    const object = try collectG1IrHints(allocator, G2.object);

    defer freeWarnings(allocator, object);

    try expectHasPrefix("object", object, "[prefer-cursor-step]");
}

test "generator lint G2: skip diagnostics and configuration objects" {
    const allocator = std.testing.allocator;
    const diagnostic = try collectG1IrHints(allocator, G2.diagnostic);

    defer freeWarnings(allocator, diagnostic);

    try expectNone("diagnostic", diagnostic);

    const config = try collectG1IrHints(allocator, G2.config);

    defer freeWarnings(allocator, config);

    try expectNone("config", config);

    const compact = try collectG1IrHints(allocator,
        \\export type Input = { index: u64 }
        \\
        \\export type Output = { index: u64, out?: string, target?: string }
        \\
        \\export default function (in: Input): Output {
        \\    return { index: in.index, out: null, target: null }
        \\}
    );

    defer freeWarnings(allocator, compact);

    try expectNone("compact config", compact);
}

test "generator lint G2: detect enum push loops and skip walk frame stacks" {
    const allocator = std.testing.allocator;
    const machine = try collectG1IrHints(allocator, G2.machine);

    defer freeWarnings(allocator, machine);

    try expectHasPrefix("machine", machine, "[prefer-cursor-machine]");

    const stack = try collectG1IrHints(allocator, G2.walk_stack);

    defer freeWarnings(allocator, stack);

    try expectNone("walk stack", stack);
}
