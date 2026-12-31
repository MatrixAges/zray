const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

fn expectValidProject(
    allocator: std.mem.Allocator,
    entry: []const u8,
    sources: []const compiler.project.Source,
) !void {
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = entry,
        .root_dir = "/project",
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        const d = result.value.diagnostic;

        std.debug.print(
            "unexpected diagnostic ({s}) at {d}:{d}: {s}\n",
            .{ @tagName(d.code), d.span.start, d.span.end, d.message },
        );

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();

        std.debug.print(
            "unexpected IR validation diagnostic ({s}): {s}\n",
            .{ @tagName(issue.code), issue.message },
        );

        return error.TestInvalidIr;
    }
}

fn expectValidSingle(allocator: std.mem.Allocator, source: []const u8) !void {
    return expectValidProject(allocator, "main.zx", &.{.{ .path = "main.zx", .source = source }});
}

fn expectProjectError(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
    expected_code: ?[]const u8,
    expected_substrs: []const []const u8,
) !void {
    var result = try compiler.project.analyze(allocator, sources, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer result.deinit();

    switch (result.value) {
        .ir => {
            std.debug.print("expected compile error, but compiled cleanly\n", .{});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (std.mem.eql(u8, @tagName(issue.code), "spacing")) {
                std.debug.print("negative test unexpectedly failed spacing lint: {s}\n", .{issue.message});

                return error.TestUnexpectedDiagnosticCode;
            }

            if (expected_code) |code| {
                if (!std.mem.eql(u8, @tagName(issue.code), code)) {
                    std.debug.print(
                        "diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n",
                        .{ code, @tagName(issue.code), issue.message },
                    );

                    return error.TestUnexpectedDiagnosticCode;
                }
            }

            for (expected_substrs) |needle| {
                if (std.mem.indexOf(u8, issue.message, needle) == null) {
                    std.debug.print(
                        "diagnostic message mismatch: expected '{s}' in '{s}'\n",
                        .{ needle, issue.message },
                    );

                    return error.TestUnexpectedDiagnostic;
                }
            }
        },
    }
}

fn expectSingleError(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected_code: ?[]const u8,
    expected_substrs: []const []const u8,
) !void {
    return expectProjectError(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        expected_code,
        expected_substrs,
    );
}

fn expectRxError(
    allocator: std.mem.Allocator,
    rx_src: []const u8,
    sources: []const compiler.project.Source,
    packages: []const compiler.project.Package,
    compiled_libraries: []const compiler.project.compiled.Library,
    expected_code: ?[]const u8,
    expected_substrs: []const []const u8,
) !void {
    var parsed = try rx.parseXml(allocator, rx_src);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = sources,
        .project = .{
            .entry = "main.rx",
            .root_dir = "/project",
            .packages = packages,
            .compiled_libraries = compiled_libraries,
        },
    });

    defer inferred.deinit();

    switch (inferred.value) {
        .contract => {
            std.debug.print("expected rx compile error, but compiled cleanly\n", .{});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (std.mem.eql(u8, issue.code, "spacing")) {
                std.debug.print("rx negative test unexpectedly failed spacing lint: {s}\n", .{issue.message});

                return error.TestUnexpectedDiagnosticCode;
            }

            if (expected_code) |code| {
                if (!std.mem.eql(u8, issue.code, code)) {
                    std.debug.print(
                        "rx diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n",
                        .{ code, issue.code, issue.message },
                    );

                    return error.TestUnexpectedDiagnosticCode;
                }
            }

            for (expected_substrs) |needle| {
                if (std.mem.indexOf(u8, issue.message, needle) == null) {
                    std.debug.print(
                        "rx diagnostic message mismatch: expected '{s}' in '{s}'\n",
                        .{ needle, issue.message },
                    );

                    return error.TestUnexpectedDiagnostic;
                }
            }
        },
    }
}

test "MVS-1/2 positive: private single and multi mut functions inside loop and exclusive local" {
    const allocator = std.testing.allocator;

    const src =
        \\import integers from "std:integer"
        \\
        \\export type Input = { limit: u64, count: u64 }
        \\
        \\export type Output = { nodes: u64[], rng: u64, last_id: u32 }
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: u64[] = []
        \\    const zero_id: u32 = 0
        \\
        \\    const res = loop({ i: 0, nodes: init_nodes, rng: 1, last_id: zero_id }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.last_id = buildNode(mut s.nodes, mut s.rng, in.limit)
        \\            s.i += 1
        \\        },
        \\        return: s => ({ nodes: s.nodes, rng: s.rng, last_id: s.last_id })
        \\    })
        \\
        \\    const local_nodes: u64[] = [10, 20]
        \\    const local_rng: u64 = 7
        \\    const extra = bumpBoth(mut local_nodes, mut local_rng)
        \\
        \\    return {
        \\        nodes: res.nodes.concat(local_nodes).value,
        \\        rng: res.rng + local_rng + extra,
        \\        last_id: res.last_id
        \\    }
        \\}
        \\
        \\function buildNode(mut nodes: u64[], mut rng: u64, budget: u64): u32 {
        \\    rng = rng * 6364136223846793005 +% 1
        \\    const id: u32 = integers.narrow(nodes.length)
        \\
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
    ;

    try expectValidSingle(allocator, src);
}

test "MVS-1/2 positive: exported pure ZX mut function imported directly and via index.zx re-export" {
    const allocator = std.testing.allocator;

    const step_src =
        \\import integers from "std:integer"
        \\
        \\export default function step(mut nodes: u64[], mut rng: u64): u32 {
        \\    rng = rng +% 3
        \\    const id = integers.narrow(nodes.length)
        \\
        \\    nodes = nodes.push(rng).value
        \\
        \\    return id
        \\}
    ;

    const index_src =
        \\export { default as step } from "./step"
    ;

    const direct_main =
        \\import step from "./step"
        \\
        \\export type Input = u64
        \\
        \\export type Output = { nodes: u64[], rng: u64, id: u32 }
        \\
        \\export default function (in: Input): Output {
        \\    const nodes: u64[] = []
        \\    const rng: u64 = in + 1
        \\    const id = step(mut nodes, mut rng)
        \\
        \\    return { nodes, rng, id }
        \\}
    ;

    try expectValidProject(allocator, "main.zx", &.{
        .{ .path = "step.zx", .source = step_src },
        .{ .path = "main.zx", .source = direct_main },
    });

    const barrel_main =
        \\import { step } from "./mod"
        \\
        \\export type Input = u64
        \\
        \\export type Output = { nodes: u64[], rng: u64, id: u32 }
        \\
        \\export default function (in: Input): Output {
        \\    const nodes: u64[] = []
        \\    const rng: u64 = in + 1
        \\    const id = step(mut nodes, mut rng)
        \\
        \\    return { nodes, rng, id }
        \\}
    ;

    try expectValidProject(allocator, "main.zx", &.{
        .{ .path = "mod/step.zx", .source = step_src },
        .{ .path = "mod/index.zx", .source = index_src },
        .{ .path = "main.zx", .source = barrel_main },
    });
}

test "MVS-1/2 positive: local mut Map slot projection with ?? [] and NLL unlock" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = { keys: string[], vals: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: Map<string, u64[]> = Map.empty()
        \\
        \\    return loop({ i: 0, m: empty, acc: 0 }, {
        \\        while: s => s.i < in.keys.length,
        \\        next: s => {
        \\            const k = in.keys[s.i]
        \\            const val = in.vals[s.i]
        \\
        \\            mut bucket = s.m.get(k) ?? []
        \\
        \\            bucket = bucket.push(val).value
        \\
        \\            if ((s.i & 7) == 0) {
        \\                bucket[0] = bucket[0] +% val
        \\            }
        \\
        \\            s.acc += s.m.size
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc + (s.m.has("a") ? 1 : 0)
        \\    })
        \\}
    ;

    try expectValidSingle(allocator, src);
}

test "MVS-1/2 positive: local mut slice/struct projection, nested projections, copy, and disjoint fields" {
    const allocator = std.testing.allocator;

    const slice_proj_src =
        \\export type LruNode = { prev: u32, next: u32, count: u64 }
        \\
        \\export type Input = { slot: u64, old_head: u32, limit: u64 }
        \\
        \\export type Output = { nodes: LruNode[], rng: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: LruNode[] = [{ prev: 1, next: 2, count: 0 }]
        \\
        \\    return loop({ i: 0, nodes: init_nodes, rng: 5, limit: in.limit }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            mut node = s.nodes[in.slot]
        \\
        \\            node.prev = 0
        \\            node.next = in.old_head
        \\            node.count += 1
        \\            s.rng += 1
        \\            bumpPair(mut s.nodes, mut s.rng, s.limit)
        \\            s.i += 1
        \\        },
        \\        return: s => ({ nodes: s.nodes, rng: s.rng })
        \\    })
        \\}
        \\
        \\function bumpPair(mut nodes: LruNode[], mut rng: u64, limit: u64): void {
        \\    if (rng < limit) {
        \\        rng += 1
        \\        nodes[0].count += 1
        \\    }
        \\}
    ;

    try expectValidSingle(allocator, slice_proj_src);

    const nested_and_copy_src =
        \\export type Row = { items: u64[] }
        \\
        \\export type Input = { items: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const grid: Row[] = [{ items: [1, 2] }]
        \\
        \\    mut row = grid[0]
        \\    mut cell = row.items[1]
        \\
        \\    cell += 1
        \\
        \\    const cloned = copy(in.items)
        \\    const added = appendOne(mut cloned, 9)
        \\
        \\    return grid[0].items[1] + added + in.items.length
        \\}
        \\
        \\function appendOne(mut xs: u64[], v: u64): u64 {
        \\    xs = xs.push(v).value
        \\
        \\    return xs.length
        \\}
    ;

    try expectValidSingle(allocator, nested_and_copy_src);
}

test "Scale A positive: omitted mut forwarding inside mut function and mut projection" {
    const allocator = std.testing.allocator;

    const scale_a_fn_src =
        \\import integers from "std:integer"
        \\
        \\export type Input = { count: u64, budget: u64 }
        \\
        \\export type Output = { nodes: u64[], rng: u64, last_id: u32 }
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: u64[] = []
        \\    const zero_id: u32 = 0
        \\
        \\    return loop({ i: 0, nodes: init_nodes, rng: 1, last_id: zero_id }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.last_id = buildNode(mut s.nodes, mut s.rng, in.budget)
        \\            s.i += 1
        \\        },
        \\        return: s => ({ nodes: s.nodes, rng: s.rng, last_id: s.last_id })
        \\    })
        \\}
        \\
        \\function buildNode(mut nodes: u64[], mut rng: u64, budget: u64): u32 {
        \\    rng = rng * 6364136223846793005 +% budget
        \\
        \\    const first_id = appendLeaf(nodes, rng)
        \\    const second_id = appendLeaf(mut nodes, rng)
        \\
        \\    return first_id + second_id
        \\}
        \\
        \\function appendLeaf(mut nodes: u64[], rng: u64): u32 {
        \\    const id: u32 = integers.narrow(nodes.length)
        \\
        \\    nodes = nodes.push(rng).value
        \\
        \\    return id
        \\}
    ;

    try expectValidSingle(allocator, scale_a_fn_src);

    const scale_a_proj_src =
        \\export type NodeItem = { count: u64, items: u64[] }
        \\
        \\export type Input = { slot: u64, value: u64 }
        \\
        \\export type Output = NodeItem[]
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: NodeItem[] = [{ count: 0, items: [1] }]
        \\
        \\    return loop({ i: 0, nodes: init_nodes }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            mut node = s.nodes[in.slot]
        \\
        \\            bumpNode(node, in.value)
        \\            appendItem(node.items, in.value)
        \\            s.i += 1
        \\        },
        \\        return: s => s.nodes
        \\    })
        \\}
        \\
        \\function bumpNode(mut node: NodeItem, delta: u64): void {
        \\    node.count += delta
        \\}
        \\
        \\function appendItem(mut items: u64[], val: u64): void {
        \\    items = items.push(val).value
        \\}
    ;

    try expectValidSingle(allocator, scale_a_proj_src);
}

test "mut parameter limit counts all 31 read-only parameters alongside one mut parameter" {
    const allocator = std.testing.allocator;

    // The parser caps positional parameters at five. Expand the record fields
    // into individual parameters to exercise the analyzer's mask limit directly.
    var parsed = try compiler.parse(allocator,
        \\export default function (mut total: u64, values: {
        \\    p01: u64, p02: u64, p03: u64, p04: u64, p05: u64,
        \\    p06: u64, p07: u64, p08: u64, p09: u64, p10: u64,
        \\    p11: u64, p12: u64, p13: u64, p14: u64, p15: u64,
        \\    p16: u64, p17: u64, p18: u64, p19: u64, p20: u64,
        \\    p21: u64, p22: u64, p23: u64, p24: u64, p25: u64,
        \\    p26: u64, p27: u64, p28: u64, p29: u64, p30: u64,
        \\    p31: u64
        \\}): void {
        \\    total += 1
        \\}
    , "main.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    var input = parsed.value.parsed;
    const first = input.output.default_parameters[0];
    var params: [32]@TypeOf(first) = undefined;
    params[0] = first;

    for (params[1..], input.output.types.fields) |*param, field| {
        param.* = .{ .name = field.name, .value = field.value, .is_mut = false };
    }

    input.output.default_parameters = &params;

    var result = try compiler.analyze(allocator, input);

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(.type_mismatch, result.value.diagnostic.code);

    try std.testing.expectEqualStrings(
        "functions with 'mut' parameters support at most 31 parameters",
        result.value.diagnostic.message,
    );
}

test "MVS-2 E1 negative: read-only roots cannot be passed as mut or mutated" {
    const allocator = std.testing.allocator;

    // 1. Passing in / in.items as mut -> "cannot pass read-only input '...' as 'mut'"
    try expectSingleError(allocator,
        \\export type Input = { items: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return mutate(mut in.items)
        \\}
        \\
        \\function mutate(mut xs: u64[]): u64 {
        \\    xs = xs.push(1).value
        \\
        \\    return xs.length
        \\}
    , "ownership", &.{ "cannot pass read-only input", "as 'mut'" });

    // 2. Passing const [st, set_st] = useState(...) snapshot -> "cannot pass read-only state snapshot '...' as 'mut'"
    const cart_state =
        \\import { createState } from "std:state"
        \\
        \\export type Cart = { items: u64[] }
        \\
        \\const initial: Cart = { items: [] }
        \\
        \\export default createState({
        \\    name: "cart",
        \\    initialState: initial,
        \\    reducers: {
        \\        bump: state => {
        \\            state.items = state.items.push(1).value
        \\        }
        \\    }
        \\})
    ;

    const state_handler =
        \\import { useState } from "std:state"
        \\
        \\import cart from "./cart.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [st, set_st] = useState(cart)
        \\
        \\    return mutateSnap(mut st.items)
        \\}
        \\
        \\function mutateSnap(mut xs: u64[]): u64 {
        \\    xs = xs.push(1).value
        \\
        \\    return xs.length
        \\}
    ;

    const state_rx =
        \\<Module>
        \\    <Args in={void} out={u64} />
        \\    <State from="cart" as="cart" />
        \\    <Call fn="handler" in={$in} />
        \\    <Return value={$ctx.handler} />
        \\</Module>
    ;

    try expectRxError(allocator, state_rx, &.{
        .{ .path = "cart.state.zx", .source = cart_state },
        .{ .path = "handler.zx", .source = state_handler },
    }, &.{}, &.{}, null, &.{ "cannot pass read-only state snapshot", "as 'mut'" });

    // 3. Passing module const -> "cannot pass read-only constant '...' as 'mut'"
    try expectSingleError(allocator,
        \\export const fixed_items: u64[] = [1, 2]
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return mutateConst(mut fixed_items)
        \\}
        \\
        \\function mutateConst(mut xs: u64[]): u64 {
        \\    xs = xs.push(3).value
        \\
        \\    return xs.length
        \\}
    , null, &.{ "cannot pass read-only constant", "as 'mut'" });

    // 4. Passing walk step frame -> "cannot pass read-only ... as 'mut'"
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const x = bumpFrame(mut frame.state)
        \\
        \\            return {
        \\                state: x,
        \\                local: frame.local,
        \\                next: Walk.Done(x)
        \\            }
        \\        }
        \\    })
        \\
        \\    return out.value
        \\}
        \\
        \\function bumpFrame(mut v: u64): u64 {
        \\    v += 1
        \\
        \\    return v
        \\}
    , null, &.{ "cannot pass read-only", "as 'mut'" });

    // 5. Passing captured outer variable inside loop -> "cannot pass read-only captured binding '...' as 'mut'"
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const outer: u64 = 1
        \\
        \\    return loop({ i: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            const _v = bumpOuter(mut outer)
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.i
        \\    })
        \\}
        \\
        \\function bumpOuter(mut v: u64): u64 {
        \\    v += 1
        \\
        \\    return v
        \\}
    , null, &.{ "cannot pass read-only", "as 'mut'" });

    // 6. Direct assignment to in.x or non-mut alias
    try expectSingleError(allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    in.x = 1
        \\
        \\    return in.x
        \\}
    , null, &.{"cannot pass read-only input"});

    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0 }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            const a = s
        \\
        \\            a += 1
        \\        },
        \\        return: s => s.i
        \\    })
        \\}
    , null, &.{"only the loop state parameter can be updated"});
}

test "MVS-2 E2 negative: outer mut call-site rules, Scale A outer rejection, and extra mut" {
    const allocator = std.testing.allocator;

    // 1. Missing mut at outer call site
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64 = 1
        \\
        \\    return bump(x)
        \\}
        \\
        \\function bump(mut v: u64): u64 {
        \\    v += 1
        \\
        \\    return v
        \\}
    , null, &.{"declared 'mut'; pass non-'mut' place"});

    // 2. Scale A negative: outer loop passing s.nodes without mut must fail
    try expectSingleError(allocator,
        \\import integers from "std:integer"
        \\
        \\export type Input = void
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: u64[] = []
        \\
        \\    return loop({ i: 0, nodes: init_nodes, rng: 1, last_id: 0 }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            s.last_id = buildNode(s.nodes, mut s.rng, 1)
        \\            s.i += 1
        \\        },
        \\        return: s => s.last_id
        \\    })
        \\}
        \\
        \\function buildNode(mut nodes: u64[], mut rng: u64, budget: u64): u32 {
        \\    rng = rng +% budget
        \\
        \\    const id = integers.narrow(nodes.length)
        \\
        \\    nodes = nodes.push(rng).value
        \\
        \\    return id
        \\}
    , null, &.{"declared 'mut'; pass non-'mut' place"});

    // 3. Scale A negative: passing local ExclusiveLocal arr without mut must fail
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const arr: u64[] = [1, 2]
        \\
        \\    fill(arr)
        \\
        \\    return arr.length
        \\}
        \\
        \\function fill(mut xs: u64[]): void {
        \\    xs = xs.push(3).value
        \\}
    , null, &.{"declared 'mut'; pass non-'mut' place"});

    // 4. Extra mut on non-mut param
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64 = 1
        \\
        \\    return readVal(mut x)
        \\}
        \\
        \\function readVal(v: u64): u64 {
        \\    return v + 1
        \\}
    , null, &.{"not declared 'mut'"});

    // 5. Extra mut on built-in method
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [1]
        \\    const val: u64 = 2
        \\
        \\    return xs.push(mut val).value.length
        \\}
    , null, &.{"not declared 'mut'"});

    // 6. Standalone const x = mut y rejected
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const y: u64 = 1
        \\    const x = mut y
        \\
        \\    return x
        \\}
    , null, &.{});
}

test "MVS-2 E3 negative: overlapping access in calls, subscripts, Map projections with exact L:C, nested projections, and Scale A omitted mut" {
    const allocator = std.testing.allocator;

    // 1. step(mut s.nodes, s.nodes.length)
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: u64[] = [1]
        \\
        \\    return loop({ i: 0, nodes: init_nodes }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            step(mut s.nodes, s.nodes.length)
        \\            s.i += 1
        \\        },
        \\        return: s => s.nodes.length
        \\    })
        \\}
        \\
        \\function step(mut nodes: u64[], n: u64): void {
        \\    nodes = nodes.push(n).value
        \\}
    , null, &.{ "overlapping access", "while borrowed as 'mut'" });

    // 2. swap(mut a[i], mut a[j])
    try expectSingleError(allocator,
        \\export type Input = { i: u64, j: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a: u64[] = [10, 20]
        \\
        \\    swapPair(mut a[in.i], mut a[in.j])
        \\
        \\    return a[0]
        \\}
        \\
        \\function swapPair(mut x: u64, mut y: u64): void {
        \\    const tmp = x
        \\
        \\    x = y
        \\    y = tmp
        \\}
    , null, &.{ "overlapping access", "while borrowed as 'mut'" });

    // 3. f(mut s, mut s.nodes)
    try expectSingleError(allocator,
        \\export type State = { nodes: u64[] }
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init_state: State = { nodes: [1] }
        \\
        \\    return loop({ i: 0, st: init_state }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            both(mut s.st, mut s.st.nodes)
        \\            s.i += 1
        \\        },
        \\        return: s => s.st.nodes.length
        \\    })
        \\}
        \\
        \\function both(mut st: State, mut nodes: u64[]): void {
        \\    nodes = nodes.push(2).value
        \\    st.nodes = st.nodes.push(3).value
        \\}
    , null, &.{ "overlapping access", "while borrowed as 'mut'" });

    // 4. Map bucket projection active across m.has(k) read with exact L:C check
    const map_overlap_src =
        \\export type Input = { k: string, v: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m: Map<string, u64[]> = Map.empty()
        \\
        \\    mut bucket = m.get(in.k) ?? []
        \\
        \\    const has_k = m.has(in.k)
        \\
        \\    bucket = bucket.push(in.v).value
        \\
        \\    return has_k ? bucket.length : 0
        \\}
    ;

    // `mut bucket = m.get(in.k) ?? []` starts on line 8, column 5
    try expectSingleError(allocator, map_overlap_src, null, &.{
        "overlapping access",
        "while borrowed as 'mut' at 8:5",
    });

    // 5. Nested parent b accessed while child c is still live
    try expectSingleError(allocator,
        \\export type Box = { items: u64[] }
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const b: Box = { items: [1, 2] }
        \\
        \\    mut c = b.items[0]
        \\
        \\    const len = b.items.length
        \\
        \\    c += 1
        \\
        \\    return len + c
        \\}
    , null, &.{ "overlapping access", "while borrowed as 'mut'" });

    // 6. Scale A negative E3: inside mut fn, step(nodes, nodes.length) with omitted mut still fails E3
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: u64[] = [1]
        \\
        \\    return outer(mut init_nodes)
        \\}
        \\
        \\function outer(mut nodes: u64[]): u64 {
        \\    step(nodes, nodes.length)
        \\
        \\    return nodes.length
        \\}
        \\
        \\function step(mut nodes: u64[], n: u64): void {
        \\    nodes = nodes.push(n).value
        \\}
    , null, &.{ "overlapping access", "while borrowed as 'mut'" });

    // 7. Scale A negative E3: inside mut fn, swapPair(nodes[i], nodes[j]) with omitted mut still fails E3
    try expectSingleError(allocator,
        \\export type Input = { i: u64, j: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: u64[] = [10, 20]
        \\
        \\    return outer(mut init_nodes, in.i, in.j)
        \\}
        \\
        \\function outer(mut nodes: u64[], i: u64, j: u64): u64 {
        \\    swapPair(nodes[i], nodes[j])
        \\
        \\    return nodes[0]
        \\}
        \\
        \\function swapPair(mut x: u64, mut y: u64): void {
        \\    const tmp = x
        \\
        \\    x = y
        \\    y = tmp
        \\}
    , null, &.{ "overlapping access", "while borrowed as 'mut'" });
}

test "Map ?? projection negative: missing ??, subscript projection, and non-Map ??" {
    const allocator = std.testing.allocator;

    // 1. mut bucket = s.m.get(k) (missing ??) fails
    try expectSingleError(allocator,
        \\export type Input = { k: string }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: Map<string, u64[]> = Map.empty()
        \\
        \\    return loop({ i: 0, m: empty }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            mut bucket = s.m.get(in.k)
        \\
        \\            bucket = bucket.push(1).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.m.size
        \\    })
        \\}
    , null, &.{});

    // 2. mut bucket = s.m[k] fails
    try expectSingleError(allocator,
        \\export type Input = { k: string }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: Map<string, u64[]> = Map.empty()
        \\
        \\    return loop({ i: 0, m: empty }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            mut bucket = s.m[in.k]
        \\
        \\            bucket = bucket.push(1).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.m.size
        \\    })
        \\}
    , null, &.{});

    // 3. mut x = s.nodes[0] ?? 1 (?? on non-Map) fails
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init_nodes: u64[] = [1]
        \\
        \\    return loop({ i: 0, nodes: init_nodes }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            mut x = s.nodes[0] ?? 1
        \\
        \\            x += 1
        \\            s.i += 1
        \\        },
        \\        return: s => s.nodes[0]
        \\    })
        \\}
    , null, &.{});
}

test "MVS-2 E4 negative: zero escape via return, closures, generators, and extern c" {
    const allocator = std.testing.allocator;

    // 1. Returning a mut projection binding
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const m: Map<string, u64[]> = Map.empty()
        \\
        \\    mut bucket = m.get("a") ?? []
        \\
        \\    return bucket
        \\}
    , null, &.{"mut"});

    // 2. Capturing mut param in .map(x => ...)
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [1, 2]
        \\
        \\    return sumWithMut(mut xs)
        \\}
        \\
        \\function sumWithMut(mut xs: u64[]): u64 {
        \\    const mapped = xs.map(x => x + xs.length).value
        \\
        \\    return mapped.length
        \\}
    , null, &.{"cannot live across"});

    // 3. Capturing mut binding in parallelMap
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const items: u64[] = [1, 2]
        \\    const acc: u64 = 3
        \\
        \\    mut slot = acc
        \\
        \\    const mapped = items.parallelMap(x => x + slot)
        \\
        \\    slot += 1
        \\
        \\    return mapped.length + slot
        \\}
    , null, &.{"cannot live across"});

    // 4. Capturing mut in async Task
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const x: u64 = 10
        \\
        \\    mut slot = x
        \\
        \\    const t = async (slot + 1)
        \\    const res = await t
        \\
        \\    slot += 1
        \\
        \\    return res + slot
        \\}
    , null, &.{"cannot live across"});

    // 5. mut param on Seq<T> and Cursor<T> generators
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return gen(mut in).collect().length
        \\}
        \\
        \\function gen(mut limit: u64): Seq<u64> {
        \\    yield limit
        \\}
    , null, &.{"cannot live across a 'yield' suspension"});

    try expectSingleError(allocator,
        \\export default function (mut state: u64): Cursor<u64> {
        \\    yield state
        \\}
    , null, &.{"generator"});

    // 6. mut local live across yield
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return gen(in).collect().length
        \\}
        \\
        \\function gen(limit: u64): Seq<u64> {
        \\    const box = { v: limit }
        \\
        \\    mut slot = box.v
        \\
        \\    yield slot
        \\    slot += 1
        \\    yield slot
        \\}
    , null, &.{ "'mut' projection", "yield" });

    // 7. extern "c" mut rejected
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
        \\export extern "c" fn badC(mut x: u64): u64 {
        \\    return x
        \\}
    , "contract", &.{"extern \"c\" functions cannot use 'mut' parameters"});
}

test "MVS-1/2 E5 negative: RX Call/Module/Loop cannot invoke ZX function with mut params" {
    const allocator = std.testing.allocator;

    const mut_zx =
        \\export default function step(mut xs: u64[], mut rng: u64): u64 {
        \\    rng += 1
        \\    xs = xs.push(rng).value
        \\
        \\    return xs.length
        \\}
    ;

    const index_zx =
        \\export { default as step } from "./step"
    ;

    const expected_e5 = [_][]const u8{
        "RX stage cannot call function",
        "with 'mut' parameters; keep RX module boundaries pure value-in/value-out",
    };

    // 1. Direct RX <Call fn="step" ... />
    try expectRxError(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="step" in={$in} />
        \\    <Return value={$ctx.step} />
        \\</Module>
        ,
        &.{.{ .path = "step.zx", .source = mut_zx }},
        &.{},
        &.{},
        "contract",
        &expected_e5,
    );

    // 2. RX <Call module="pkg/step" ... /> through a source package
    try expectRxError(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call module="pkg/step" in={$in} />
        \\    <Return value={$ctx.step} />
        \\</Module>
        ,
        &.{.{ .path = "step.zx", .source = mut_zx }},
        &.{.{ .specifier = "pkg/step", .entry = "step.zx" }},
        &.{},
        "contract",
        &expected_e5,
    );

    // 3. index.zx named re-export <Call fn="pkg.step" ... />
    try expectRxError(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="pkg.step" in={$in} />
        \\    <Return value={$ctx.step} />
        \\</Module>
        ,
        &.{
            .{ .path = "pkg/step.zx", .source = mut_zx },
            .{ .path = "pkg/index.zx", .source = index_zx },
        },
        &.{},
        &.{},
        "contract",
        &expected_e5,
    );

    // 4. Shorthand <Module fn="step" />
    try expectRxError(
        allocator,
        \\<Module fn="step" />
        ,
        &.{.{ .path = "step.zx", .source = mut_zx }},
        &.{},
        &.{},
        "contract",
        &expected_e5,
    );

    // 5. <Loop on=...><Call fn="step" ... /></Loop>
    try expectRxError(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Loop on={false}>
        \\        <Call fn="step" in={$in} />
        \\    </Loop>
        \\    <Return value={$ctx.step} />
        \\</Module>
        ,
        &.{.{ .path = "step.zx", .source = mut_zx }},
        &.{},
        &.{},
        "contract",
        &expected_e5,
    );

    // 6. Compiled .zxa library export with mut_mask != 0
    var lib_analysis = try compiler.project.analyze(allocator, &.{.{ .path = "step.zx", .source = mut_zx }}, .{
        .entry = "step.zx",
        .root_dir = "/library",
    });

    defer lib_analysis.deinit();

    try std.testing.expect(lib_analysis.value == .ir);

    var lib = try compiler.library.link(allocator, &.{
        .{ .name = "step", .analysis = &lib_analysis },
    });

    defer lib.deinit();

    const encoded = try compiler.library.codec.encode(allocator, &lib);

    defer allocator.free(encoded);

    var decoded = try compiler.library.codec.decode(allocator, encoded);

    defer decoded.deinit();

    const packages = [_]compiler.project.Package{
        .{
            .specifier = "pkg/step",
            .compiled = .{
                .instance = "pkg@1",
                .artifact = "pkg.zxlib",
                .name = "step",
            },
        },
    };

    const libraries = [_]compiler.project.compiled.Library{
        .{
            .instance = "pkg@1",
            .artifact = "pkg.zxlib",
            .program = decoded.program,
            .exports = decoded.exports,
            .nominal_types = decoded.nominal_types,
        },
    };

    try expectRxError(
        allocator,
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call module="pkg/step" in={$in} />
        \\    <Return value={$ctx.step} />
        \\</Module>
        ,
        &.{},
        &packages,
        &libraries,
        "contract",
        &expected_e5,
    );
}

test "MVS-1 formatting: mut params, outer mut args, Scale A omitted args, ?? [] inline, assignments, lint clean, and idempotent" {
    const allocator = std.testing.allocator;

    const unformatted =
        "export type LruNode = { prev: u32, next: u32, count: u64 }\n" ++
        "export type Input = { k: string, slot: u64, old_head: u32, val: u64 }\n" ++
        "export type Output = u64\n" ++
        "export default function (in: Input): Output {\n" ++
        "const m: Map<string, u64[]> = Map.empty()\n" ++
        "const nodes: LruNode[] = [{ prev: 1, next: 2, count: 0 }]\n" ++
        "const rng: u64 = 1\n" ++
        "mut bucket = m.get(in.k) ?? []\n" ++
        "bucket = bucket.push(in.val).value\n" ++
        "mut node = nodes[in.slot]\n" ++
        "node.prev = 0\n" ++
        "node.next = in.old_head\n" ++
        "node.count += 1\n" ++
        "rng = rng + 1\n" ++
        "const res = step(mut nodes, mut rng, in.val)\n" ++
        "return res + bucket.length\n" ++
        "}\n" ++
        "function step(mut nodes: LruNode[], mut rng: u64, val: u64): u64 {\n" ++
        "rng = rng + val\n" ++
        "nodes[0].count += 1\n" ++
        "return leaf(nodes, rng)\n" ++
        "}\n" ++
        "function leaf(mut nodes: LruNode[], rng: u64): u64 {\n" ++
        "nodes[0].count += 1\n" ++
        "return rng + nodes[0].count\n" ++
        "}\n";

    const expected =
        \\export type LruNode = { prev: u32, next: u32, count: u64 }
        \\
        \\export type Input = {
        \\    k: string,
        \\    slot: u64,
        \\    old_head: u32,
        \\    val: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m: Map<string, u64[]> = Map.empty()
        \\    const nodes: LruNode[] = [{ prev: 1, next: 2, count: 0 }]
        \\    const rng: u64 = 1
        \\
        \\    mut bucket = m.get(in.k) ?? []
        \\
        \\    bucket = bucket.push(in.val).value
        \\
        \\    mut node = nodes[in.slot]
        \\
        \\    node.prev = 0
        \\    node.next = in.old_head
        \\    node.count += 1
        \\    rng = rng + 1
        \\
        \\    const res = step(mut nodes, mut rng, in.val)
        \\
        \\    return res + bucket.length
        \\}
        \\
        \\function step(mut nodes: LruNode[], mut rng: u64, val: u64): u64 {
        \\    rng = rng + val
        \\    nodes[0].count += 1
        \\
        \\    return leaf(nodes, rng)
        \\}
        \\
        \\function leaf(mut nodes: LruNode[], rng: u64): u64 {
        \\    nodes[0].count += 1
        \\
        \\    return rng + nodes[0].count
        \\}
        \\
    ;

    const first = try compiler.format(allocator, unformatted, "main.zx");

    defer first.deinit(allocator);

    try std.testing.expect(first == .source);
    try std.testing.expectEqualStrings(expected, first.source);

    // Verify `?? []` stays inline and Scale A call args stay formatted
    try std.testing.expect(std.mem.indexOf(u8, first.source, "mut bucket = m.get(in.k) ?? []") != null);
    try std.testing.expect(std.mem.indexOf(u8, first.source, "leaf(nodes, rng)") != null);

    // Verify idempotency
    const second = try compiler.format(allocator, first.source, "main.zx");

    defer second.deinit(allocator);

    try std.testing.expect(second == .source);
    try std.testing.expectEqualStrings(first.source, second.source);

    // Verify checkAndFormatSource passes cleanly
    const checked = try compiler.checkAndFormatSource(allocator, first.source, "main.zx");

    defer checked.deinit(allocator);

    try std.testing.expect(checked == .source);
    try std.testing.expectEqualStrings(first.source, checked.source);

    // Verify lint.source.check is clean
    var parsed = try compiler.parse(allocator, first.source, "main.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    const p = parsed.value.parsed;

    try std.testing.expect(try lint.source.check(allocator, .{
        .source = p.source,
        .comments = p.lexed.comments,
        .program = p.ast,
    }) == null);
}

test "DX-86 and DX-68 positive: synchronous loops directly update, read, and forward outer mut parameters and projections" {
    const allocator = std.testing.allocator;

    // 1. Single & multi-param mut slice updated in-place and forwarded across nested loops
    try expectValidSingle(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.filled(in, 0)
        \\
        \\    const total = fillNested(mut buf, 3)
        \\
        \\    return total + buf[0]
        \\}
        \\
        \\function fillNested(mut out: u64[], step_val: u64): u64 {
        \\    const sum: u64 = 0
        \\
        \\    loop({ r: 0 }, {
        \\        while: s => s.r < 2,
        \\        next: s => {
        \\            loop({ i: 0 }, {
        \\                while: k => k.i < out.length,
        \\                next: k => {
        \\                    out[k.i] += step_val + s.r
        \\                    bumpElem(out, k.i)
        \\                    k.i += 1
        \\                }
        \\            })
        \\
        \\            s.r += 1
        \\        }
        \\    })
        \\
        \\    return loop({ i: 0, acc: sum }, {
        \\        while: s => s.i < out.length,
        \\        next: s => {
        \\            s.acc += out[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\function bumpElem(mut arr: u64[], idx: u64): void {
        \\    arr[idx] += 1
        \\}
    );

    // 2. Outer mut projections (grid row and Map bucket) updated inside a synchronous loop
    try expectValidSingle(allocator,
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const grid: u64[][] = [[1, 2, 3]]
        \\    const counts: Map<string, u64[]> = Map.empty()
        \\
        \\    fillRowAndMap(mut grid, mut counts, in)
        \\
        \\    const got = counts.get(in) ?? []
        \\
        \\    return grid[0][2] + got.length
        \\}
        \\
        \\function fillRowAndMap(
        \\    mut grid: u64[][],
        \\    mut counts: Map<string, u64[]>,
        \\    key: string
        \\): void {
        \\    mut row = grid[0]
        \\    mut bucket = counts.get(key) ?? []
        \\
        \\    loop({ i: 0 }, {
        \\        while: s => s.i < row.length,
        \\        next: s => {
        \\            row[s.i] += 10
        \\            bucket = bucket.push(row[s.i]).value
        \\            s.i += 1
        \\        }
        \\    })
        \\}
    );
}

test "DX-86 and DX-68 negative: escaping closures, readonly loop clauses, and overlapping borrows reject outer mut access" {
    const allocator = std.testing.allocator;

    // 1. Collection closure (.map) capturing outer mut parameter
    try expectSingleError(allocator,
        \\export type Input = u64[]
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs = copy(in)
        \\
        \\    return badMap(mut xs)
        \\}
        \\
        \\function badMap(mut xs: u64[]): u64[] {
        \\    return xs.map(v => v + xs.length).value
        \\}
    , "ownership", &.{"cannot live across a 'yield' suspension or closure capture"});

    // 2. Mutating outer mut parameter inside loop while: clause
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.filled(in, 0)
        \\
        \\    return badCond(mut buf)
        \\}
        \\
        \\function badCond(mut out: u64[]): u64 {
        \\    return loop({ i: 0 }, {
        \\        while: s => bumpInCond(out) < 4,
        \\        next: s => {
        \\            s.i += 1
        \\        },
        \\        return: s => s.i
        \\    })
        \\}
        \\
        \\function bumpInCond(mut arr: u64[]): u64 {
        \\    arr[0] += 1
        \\
        \\    return arr[0]
        \\}
    , "ownership", &.{"loop 'while' or 'return' clause"});

    // 3. Mutating outer mut parameter inside loop return: clause
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.filled(in, 0)
        \\
        \\    return badReturn(mut buf)
        \\}
        \\
        \\function badReturn(mut out: u64[]): u64 {
        \\    return loop({ i: 0 }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.i += 1
        \\        },
        \\        return: s => bumpInCond(mut out)
        \\    })
        \\}
        \\
        \\function bumpInCond(mut arr: u64[]): u64 {
        \\    arr[0] += 1
        \\
        \\    return arr[0]
        \\}
    , "ownership", &.{"loop 'while' or 'return' clause"});

    // 4. Overlapping live mut projection used after loop while loop reads/mutates parent slice
    try expectSingleError(allocator,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = [1, 2, 3]
        \\
        \\    return overlapLoop(mut xs)
        \\}
        \\
        \\function overlapLoop(mut xs: u64[]): u64 {
        \\    mut first = xs[0]
        \\
        \\    loop({ i: 0 }, {
        \\        while: s => s.i < xs.length,
        \\        next: s => {
        \\            xs[s.i] += 1
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    first += 1
        \\
        \\    return xs[0]
        \\}
    , "ownership", &.{});
}

test "DX-127 positive and negative: mut calls can discard ordinary return values as standalone statements while pure calls and linear return types are rejected" {
    const allocator = std.testing.allocator;

    const valid_src =
        \\export type Input = { keys: string[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const cache: Map<string, u64> = Map.empty()
        \\    const count: u64 = 0
        \\
        \\    putEntry(mut cache, "a", 1)
        \\    bumpAndPrev(mut count)
        \\    touch(mut cache, "b", 2)
        \\
        \\    const final_cache = loop({ i: 0, cache }, {
        \\        while: s => s.i < in.keys.length,
        \\        next: s => {
        \\            putEntry(mut s.cache, in.keys[s.i], s.i)
        \\            s.i += 1
        \\        },
        \\        return: s => s.cache
        \\    })
        \\
        \\    return final_cache.size + count
        \\}
        \\
        \\function putEntry(mut cache: Map<string, u64>, key: string, value: u64): bool {
        \\    const had = cache.has(key)
        \\
        \\    cache = cache.set(key, value).value
        \\
        \\    return !had
        \\}
        \\
        \\function bumpAndPrev(mut count: u64): u64? {
        \\    const prev = count
        \\
        \\    count += 1
        \\
        \\    return prev.is_zero ? null : prev
        \\}
        \\
        \\function touch(mut cache: Map<string, u64>, key: string, value: u64): void {
        \\    putEntry(cache, key, value)
        \\}
    ;

    try expectValidSingle(allocator, valid_src);

    // 1. Pure non-mut call returning bool as standalone statement
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    pureCheck(in)
        \\
        \\    return in
        \\}
        \\
        \\function pureCheck(v: u64): bool {
        \\    return v.is_even
        \\}
    , "type_mismatch", &.{"void"});

    // 2. try fallibleMut(mut xs) cannot be used as a standalone discarded statement
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = Array.filled(in, 0)
        \\
        \\    try fallibleMut(mut xs)
        \\
        \\    return xs.length
        \\}
        \\
        \\function fallibleMut(mut xs: u64[]): bool {
        \\    if (xs.is_empty) {
        \\        throw error.Empty
        \\    }
        \\
        \\    xs[0] += 1
        \\
        \\    return true
        \\}
    , "syntax", &.{"standalone"});

    // 3. mut call returning Atomic<u64> as standalone statement
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u64[] = Array.filled(in, 0)
        \\    const atom: Atomic<u64> = Atomic.init(0)
        \\
        \\    takeAtomic(mut xs, atom)
        \\
        \\    return xs.length
        \\}
        \\
        \\function takeAtomic(mut xs: u64[], atom: Atomic<u64>): Atomic<u64> {
        \\    xs[0] += 1
        \\
        \\    return atom
        \\}
    , "type_mismatch", &.{"void"});

    // 4. mut helper returning Cursor<u64> (via generic param since Cursor<T> is only valid
    //    as a generator return annotation) cannot be discarded as a standalone statement
    try expectSingleError(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const count: u64 = 0
        \\
        \\    wrapCursor(mut count, gen(in))
        \\
        \\    return count
        \\}
        \\
        \\function gen(n: u64): Cursor<u64> {
        \\    yield n
        \\}
        \\
        \\function wrapCursor<T>(mut count: u64, c: T): T {
        \\    count += 1
        \\
        \\    return c
        \\}
    , "type_mismatch", &.{"void"});
}
