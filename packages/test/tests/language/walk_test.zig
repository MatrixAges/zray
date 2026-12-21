const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const analysis = @import("rx_analysis");

fn compileProject(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) ![:0]u8 {
    var result = try compiler.analyzeProject(allocator, sources, .{ .entry = "main.zx" });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected diagnostic ({s}) at {d}:{d}: {s}\n",
            .{
                @tagName(result.value.diagnostic.code),
                result.value.diagnostic.span.start,
                result.value.diagnostic.span.end,
                result.value.diagnostic.message,
            },
        );

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("unexpected IR validation diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    for (result.public_functions) |item| {
        if (item.id) |fn_id| try exported.append(allocator, fn_id);
    }

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(
        allocator,
        allocator,
        result.value.ir,
        exported.items,
    );

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    if (conflicts.len != 0) {
        std.debug.print("unexpected ownership conflicts ({d}):\n", .{conflicts.len});

        for (conflicts) |c| {
            std.debug.print("  kind={s} reason={s} target={s}\n", .{ @tagName(c.kind), @tagName(c.reason), c.target_name });
        }

        return error.TestUnexpectedOwnershipConflict;
    }

    const code = try compiler.zig.emit(allocator, result.value.ir);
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
}

fn compileSingle(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    return compileProject(allocator, &.{.{ .path = "main.zx", .source = source }});
}

fn expectCompileError(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected_tag: ?[]const u8,
    expected_substr: []const u8,
) !void {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    switch (result.value) {
        .ir => {
            std.debug.print("expected compile error ('{s}'), but compiled cleanly\n", .{expected_substr});

            return error.TestExpectedCompileError;
        },
        .diagnostic => |issue| {
            if (std.mem.eql(u8, @tagName(issue.code), "spacing")) {
                std.debug.print("negative test unexpectedly failed spacing lint ({s})\n", .{issue.message});

                return error.TestUnexpectedDiagnosticCode;
            }

            if (expected_tag) |tag| {
                if (!std.mem.eql(u8, @tagName(issue.code), tag)) {
                    std.debug.print("diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n", .{
                        tag,
                        @tagName(issue.code),
                        issue.message,
                    });

                    return error.TestUnexpectedDiagnosticCode;
                }
            }

            if (expected_substr.len > 0 and std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print("diagnostic message mismatch: expected '{s}', got '{s}'\n", .{
                    expected_substr,
                    issue.message,
                });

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
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{
            proc.stdout,
            proc.stderr,
            generated_code,
        });

        return error.ChildProcessFailed;
    }
}

test "walk: binary tree right-child context depends on left-child result without annotation" {
    const allocator = std.testing.allocator;

    const source =
        \\export type ExprNode = {
        \\    kind: u64,
        \\    value: u64,
        \\    left: u64,
        \\    right: u64
        \\}
        \\
        \\export type Input = {
        \\    nodes: ExprNode[],
        \\    root: u64,
        \\    seed: u64
        \\}
        \\
        \\export type Output = {
        \\    value: u64,
        \\    visited: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const out = walk({
        \\        state: 0,
        \\        node: in.root,
        \\        context: in.seed,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const n = in.nodes[frame.node]
        \\            const seen = frame.state + 1
        \\
        \\            return match {
        \\                n.kind == 0 => {
        \\                    state: seen,
        \\                    local: frame.local,
        \\                    next: Walk.Done(n.value + frame.context)
        \\                },
        \\                frame.values.length == 0 => {
        \\                    state: seen,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: n.left,
        \\                        context: frame.context
        \\                    })
        \\                },
        \\                frame.values.length == 1 => {
        \\                    state: frame.state,
        \\                    local: 2,
        \\                    next: Walk.Visit({
        \\                        node: n.right,
        \\                        context: frame.context + frame.values[0]
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state,
        \\                    local: frame.local,
        \\                    next: Walk.Done(frame.values[0] + frame.values[1])
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return {
        \\        value: out.value,
        \\        visited: out.state
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "binary tree context propagation" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .kind = 1, .value = 0, .left = 1, .right = 2 },
        \\        .{ .kind = 0, .value = 3, .left = 0, .right = 0 },
        \\        .{ .kind = 0, .value = 5, .left = 0, .right = 0 },
        \\    };
        \\    // seed=10 -> left = 3 + 10 = 13 -> right ctx = 10 + 13 = 23 -> right = 5 + 23 = 28 -> total = 41
        \\    const out = try gen.executeIn(arena.allocator(), .{ .nodes = &nodes, .root = 0, .seed = 10 });
        \\    try std.testing.expectEqual(@as(u64, 41), out.value);
        \\    try std.testing.expectEqual(@as(u64, 3), out.visited);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: n-ary post-order aggregation reading frame.values and frame.local" {
    const allocator = std.testing.allocator;

    const source =
        \\export type TreeNode = {
        \\    weight: u64,
        \\    children: u64[]
        \\}
        \\
        \\export type Input = {
        \\    nodes: TreeNode[],
        \\    root: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const res = walk({
        \\        state: 0,
        \\        node: in.root,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const n = in.nodes[frame.node]
        \\
        \\            return match {
        \\                frame.local < n.children.length => {
        \\                    state: frame.state,
        \\                    local: frame.local + 1,
        \\                    next: Walk.Visit({
        \\                        node: n.children[frame.local],
        \\                        context: frame.context + 1
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(sumChildren(n.weight + frame.context, frame.values))
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value + res.state
        \\}
        \\
        \\function sumChildren(base: u64, values: u64[]): u64 {
        \\    return loop({
        \\        i: 0,
        \\        acc: base
        \\    }, {
        \\        while: cur => cur.i < values.length,
        \\        next: cur => {
        \\            cur.acc += values[cur.i]
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.acc
        \\    })
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "n-ary post-order aggregation" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const root_children = [_]u64{ 1, 2, 3 };
        \\    const n2_children = [_]u64{4};
        \\    const empty = [_]u64{};
        \\    const nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .weight = 10, .children = &root_children }, // depth 0 => 10+0=10
        \\        .{ .weight = 2, .children = &empty },          // depth 1 => 2+1=3
        \\        .{ .weight = 4, .children = &n2_children },    // depth 1 => 4+1 + child4(7+2)=14
        \\        .{ .weight = 5, .children = &empty },          // depth 1 => 5+1=6
        \\        .{ .weight = 7, .children = &empty },          // depth 2 => 7+2=9
        \\    };
        \\    // sum = 10 + 3 + 14 + 6 = 33; visited = 5 nodes => total = 38
        \\    const out = try gen.executeIn(arena.allocator(), .{ .nodes = &nodes, .root = 0 });
        \\    try std.testing.expectEqual(@as(u64, 38), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: dag traversal deduplicating shared diamond nodes in state" {
    const allocator = std.testing.allocator;

    const source =
        \\export type DagNode = {
        \\    val: u64,
        \\    edges: u64[]
        \\}
        \\
        \\export type State = {
        \\    memo: u64?[],
        \\    computed: u64
        \\}
        \\
        \\export type Input = {
        \\    nodes: DagNode[],
        \\    memo: u64?[],
        \\    root: u64
        \\}
        \\
        \\export type Output = {
        \\    value: u64,
        \\    computed: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const init_state: State = {
        \\        memo: in.memo,
        \\        computed: 0
        \\    }
        \\
        \\    const out = walk({
        \\        state: init_state,
        \\        node: in.root,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const cached = frame.state.memo[frame.node]
        \\            const n = in.nodes[frame.node]
        \\            const total = sumValues(n.val, frame.values)
        \\
        \\            return match {
        \\                cached != null => {
        \\                    state: frame.state,
        \\                    local: frame.local,
        \\                    next: Walk.Done(cached ?? 0)
        \\                },
        \\                frame.local < n.edges.length => {
        \\                    state: frame.state,
        \\                    local: frame.local + 1,
        \\                    next: Walk.Visit({
        \\                        node: n.edges[frame.local],
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: {
        \\                        memo: frame.state.memo.with(frame.node, total),
        \\                        computed: frame.state.computed + 1
        \\                    },
        \\                    local: frame.local,
        \\                    next: Walk.Done(total)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return {
        \\        value: out.value,
        \\        computed: out.state.computed
        \\    }
        \\}
        \\
        \\function sumValues(base: u64, values: u64[]): u64 {
        \\    return loop({
        \\        i: 0,
        \\        acc: base
        \\    }, {
        \\        while: cur => cur.i < values.length,
        \\        next: cur => {
        \\            cur.acc += values[cur.i]
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.acc
        \\    })
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "dag dedup execution" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const e0 = [_]u64{ 1, 2 };
        \\    const e12 = [_]u64{3};
        \\    const e3 = [_]u64{};
        \\    const nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .val = 1, .edges = &e0 },
        \\        .{ .val = 10, .edges = &e12 },
        \\        .{ .val = 20, .edges = &e12 },
        \\        .{ .val = 5, .edges = &e3 },
        \\    };
        \\    const memo = [_]?u64{ null, null, null, null };
        \\    // node3=5, node1=10+5=15, node2=20+5=25, node0=1+15+25=41; each node computed once => 4
        \\    const out = try gen.executeIn(arena.allocator(), .{ .nodes = &nodes, .memo = &memo, .root = 0 });
        \\    try std.testing.expectEqual(@as(u64, 41), out.value);
        \\    try std.testing.expectEqual(@as(u64, 4), out.computed);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: depth limit boundary, WalkDepthExceeded propagation, limit zero, and try recovery" {
    const allocator = std.testing.allocator;

    const direct_source =
        \\export type Input = {
        \\    chain_len: u64,
        \\    limit: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const res = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        limit: in.limit,
        \\        step: frame => {
        \\            const descend = frame.node < in.chain_len && frame.values.length == 0
        \\            const child = frame.values.length == 1 ? frame.values[0] : 0
        \\
        \\            return match {
        \\                descend => {
        \\                    state: frame.state,
        \\                    local: frame.local,
        \\                    next: Walk.Visit({
        \\                        node: frame.node + 1,
        \\                        context: frame.context
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(child + frame.node)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value
        \\}
    ;

    const try_source =
        \\export type Input = {
        \\    chain_len: u64,
        \\    limit: u64
        \\}
        \\
        \\export type Output = {
        \\    ok: bool,
        \\    value: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const [err, res] = try walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        limit: in.limit,
        \\        step: frame => {
        \\            const descend = frame.node < in.chain_len && frame.values.length == 0
        \\            const child = frame.values.length == 1 ? frame.values[0] : 0
        \\
        \\            return match {
        \\                descend => {
        \\                    state: frame.state,
        \\                    local: frame.local,
        \\                    next: Walk.Visit({
        \\                        node: frame.node + 1,
        \\                        context: frame.context
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(child + frame.node)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    if (err != null || res == null) {
        \\        return {
        \\            ok: false,
        \\            value: 999
        \\        }
        \\    }
        \\
        \\    return {
        \\        ok: true,
        \\        value: res.value
        \\    }
        \\}
    ;

    const direct_code = try compileSingle(allocator, direct_source);

    defer allocator.free(direct_code);

    const try_code = try compileSingle(allocator, try_source);

    defer allocator.free(try_code);

    const direct_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "walk limit direct error contract" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    // chain_len=3 pushes up to stack height 4 -> limit=4 passes (0+1+2+3=6), limit=3 fails
        \\    const exact = try gen.executeIn(arena.allocator(), .{ .chain_len = 3, .limit = 4 });
        \\    try std.testing.expectEqual(@as(u64, 6), exact);
        \\    try std.testing.expectError(error.WalkDepthExceeded, gen.executeIn(arena.allocator(), .{ .chain_len = 3, .limit = 3 }));
        \\    try std.testing.expectError(error.WalkDepthExceeded, gen.executeIn(arena.allocator(), .{ .chain_len = 0, .limit = 0 }));
        \\}
    ;

    const try_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "walk limit try recovery" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const ok = try gen.executeIn(arena.allocator(), .{ .chain_len = 3, .limit = 4 });
        \\    try std.testing.expect(ok.ok);
        \\    try std.testing.expectEqual(@as(u64, 6), ok.value);
        \\    const trapped = try gen.executeIn(arena.allocator(), .{ .chain_len = 3, .limit = 3 });
        \\    try std.testing.expect(!trapped.ok);
        \\    try std.testing.expectEqual(@as(u64, 999), trapped.value);
        \\    const zero = try gen.executeIn(arena.allocator(), .{ .chain_len = 0, .limit = 0 });
        \\    try std.testing.expect(!zero.ok);
        \\    try std.testing.expectEqual(@as(u64, 999), zero.value);
        \\}
    ;

    try runGeneratedRunner(allocator, direct_code, direct_runner);
    try runGeneratedRunner(allocator, try_code, try_runner);
}

test "walk: infers optional Done return and supports file-private helpers inside step" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Node = {
        \\    flag: bool,
        \\    val: u64,
        \\    next_id?: u64
        \\}
        \\
        \\export type Input = {
        \\    nodes: Node[],
        \\    root: u64
        \\}
        \\
        \\export type Output = {
        \\    found?: u64,
        \\    visits: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const out = walk({
        \\        state: 0,
        \\        node: in.root,
        \\        context: 1,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const n = in.nodes[frame.node]
        \\
        \\            return match {
        \\                frame.values.length == 1 => {
        \\                    state: frame.state,
        \\                    local: 0,
        \\                    next: Walk.Done(frame.values[0])
        \\                },
        \\                n.flag => {
        \\                    state: frame.state + 1,
        \\                    local: 0,
        \\                    next: Walk.Done(scaleFound(n.val))
        \\                },
        \\                n.next_id != null => {
        \\                    state: frame.state + 1,
        \\                    local: 0,
        \\                    next: Walk.Visit({
        \\                        node: n.next_id,
        \\                        context: 1
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: 0,
        \\                    next: Walk.Done(null)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return {
        \\        found: out.value,
        \\        visits: out.state
        \\    }
        \\}
        \\
        \\function scaleFound(v: u64): u64 {
        \\    return v * 10
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "walk optional and private helper inside step" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .flag = false, .val = 1, .next_id = 1 },
        \\        .{ .flag = true, .val = 7, .next_id = null },
        \\        .{ .flag = false, .val = 9, .next_id = null },
        \\    };
        \\    const hit = try gen.executeIn(arena.allocator(), .{ .nodes = &nodes, .root = 0 });
        \\    try std.testing.expectEqual(@as(?u64, 70), hit.found);
        \\    try std.testing.expectEqual(@as(u64, 2), hit.visits);
        \\    const miss = try gen.executeIn(arena.allocator(), .{ .nodes = &nodes, .root = 2 });
        \\    try std.testing.expectEqual(@as(?u64, null), miss.found);
        \\    try std.testing.expectEqual(@as(u64, 1), miss.visits);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: optional Done inference without private helper annotation" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    want: bool,
        \\    v: u64
        \\}
        \\
        \\export type Output = u64?
        \\
        \\export default function (in: Input): Output {
        \\    const res = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => match {
        \\            in.want => {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(in.v)
        \\            },
        \\            _ => {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(null)
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "walk optional Done inference" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    try std.testing.expectEqual(@as(?u64, 42), try gen.executeIn(arena.allocator(), .{ .want = true, .v = 42 }));
        \\    try std.testing.expectEqual(@as(?u64, null), try gen.executeIn(arena.allocator(), .{ .want = false, .v = 42 }));
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: equivalence with hand-written stack loop" {
    const allocator = std.testing.allocator;

    const source =
        \\export type TreeNode = {
        \\    val: u64,
        \\    children: u64[]
        \\}
        \\
        \\export type Input = {
        \\    nodes: TreeNode[],
        \\    root: u64
        \\}
        \\
        \\export type Output = {
        \\    walk_sum: u64,
        \\    loop_sum: u64,
        \\    walk_count: u64,
        \\    loop_count: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const w = walk({
        \\        state: 0,
        \\        node: in.root,
        \\        context: 1,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const n = in.nodes[frame.node]
        \\
        \\            return match {
        \\                frame.local < n.children.length => {
        \\                    state: frame.state,
        \\                    local: frame.local + 1,
        \\                    next: Walk.Visit({
        \\                        node: n.children[frame.local],
        \\                        context: frame.context * 2
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(foldSubtree(n.val * frame.context, frame.values, 0))
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    const l = manualWalk(in.nodes, in.root)
        \\
        \\    return {
        \\        walk_sum: w.value,
        \\        loop_sum: l.sum,
        \\        walk_count: w.state,
        \\        loop_count: l.count
        \\    }
        \\}
        \\
        \\function foldSubtree(base: u64, values: u64[], start: u64): u64 {
        \\    return loop({
        \\        i: start,
        \\        acc: base
        \\    }, {
        \\        while: c => c.i < values.length,
        \\        next: c => {
        \\            c.acc += values[c.i]
        \\            c.i += 1
        \\        },
        \\        return: c => c.acc
        \\    })
        \\}
        \\
        \\function manualWalk(nodes: TreeNode[], root: u64): {
        \\    sum: u64,
        \\    count: u64
        \\} {
        \\    const empty_vals: u64[] = []
        \\
        \\    const st = loop({
        \\        frames: [{
        \\            node: root,
        \\            context: 1,
        \\            local: 0,
        \\            base: 0
        \\        }],
        \\        vals: empty_vals,
        \\        count: 0
        \\    }, {
        \\        while: s => s.frames.length > 0,
        \\        next: s => {
        \\            const top = s.frames[s.frames.length - 1]
        \\            const n = nodes[top.node]
        \\
        \\            s.frames = s.frames.pop()[0]
        \\
        \\            if (top.local < n.children.length) {
        \\                const parent = {
        \\                    node: top.node,
        \\                    context: top.context,
        \\                    local: top.local + 1,
        \\                    base: top.base
        \\                }
        \\
        \\                const child = {
        \\                    node: n.children[top.local],
        \\                    context: top.context * 2,
        \\                    local: 0,
        \\                    base: s.vals.length
        \\                }
        \\
        \\                s.frames = s.frames.push(parent)[0].push(child)[0]
        \\            } else {
        \\                const sub = foldSubtree(n.val * top.context, s.vals, top.base)
        \\
        \\                s.vals = s.vals.splice(0, top.base, [])[1].push(sub)[0]
        \\                s.count += 1
        \\            }
        \\        }
        \\    })
        \\
        \\    return {
        \\        sum: st.vals[0],
        \\        count: st.count
        \\    }
        \\}
    ;

    const code = try compileSingle(allocator, source);

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "walk matches manual stack loop" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const c0 = [_]u64{ 1, 2 };
        \\    const c1 = [_]u64{ 3, 4 };
        \\    const empty = [_]u64{};
        \\    const nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .val = 3, .children = &c0 },
        \\        .{ .val = 5, .children = &c1 },
        \\        .{ .val = 7, .children = &empty },
        \\        .{ .val = 11, .children = &empty },
        \\        .{ .val = 13, .children = &empty },
        \\    };
        \\    const out = try gen.executeIn(arena.allocator(), .{ .nodes = &nodes, .root = 0 });
        \\    try std.testing.expectEqual(out.loop_sum, out.walk_sum);
        \\    try std.testing.expectEqual(out.loop_count, out.walk_count);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: negative compile errors for mismatched Done/Visit, mutation, and invalid args" {
    const allocator = std.testing.allocator;

    // 1. Done payload type mismatch across branches
    try expectCompileError(
        allocator,
        \\export type Input = bool
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => match {
        \\            in => {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(1)
        \\            },
        \\            _ => {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done("bad")
        \\            }
        \\        }
        \\    })
        \\
        \\    return r.value
        \\}
    ,
        "type_mismatch",
        "",
    );

    // 2. Visit context type mismatch
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 1,
        \\        local: 0
        \\    }, {
        \\        step: frame => match {
        \\            frame.node > 0 && frame.values.length == 0 => {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Visit({
        \\                    node: 0,
        \\                    context: "wrong"
        \\                })
        \\            },
        \\            _ => {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(0)
        \\            }
        \\        }
        \\    })
        \\
        \\    return r.value
        \\}
    ,
        "type_mismatch",
        "",
    );

    // 3. Visit node type mismatch
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 1,
        \\        local: 0
        \\    }, {
        \\        step: frame => match {
        \\            frame.node > 0 && frame.values.length == 0 => {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Visit({
        \\                    node: "bad_node",
        \\                    context: 2
        \\                })
        \\            },
        \\            _ => {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(0)
        \\            }
        \\        }
        \\    })
        \\
        \\    return r.value
        \\}
    ,
        "type_mismatch",
        "",
    );

    // 4. step mutating outer binding
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const outer = in
        \\
        \\    const r = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            outer = outer + 1
        \\
        \\            return {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(outer)
        \\            }
        \\        }
        \\    })
        \\
        \\    return r.value
        \\}
    ,
        null,
        "",
    );

    // 5. Invalid walk arg count
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = walk({})
        \\
        \\    return in + r
        \\}
    ,
        "type_mismatch",
        "walk requires initial state and rule object arguments",
    );

    // 6. Non-u64 limit
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        limit: "ten",
        \\        step: frame => {
        \\            return {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(0)
        \\            }
        \\        }
        \\    })
        \\
        \\    return r.value
        \\}
    ,
        "type_mismatch",
        "expression type does not match its context",
    );

    // 7. Unknown Walk constructor
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            return {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Jump(0)
        \\            }
        \\        }
        \\    })
        \\
        \\    return r.value
        \\}
    ,
        "type_mismatch",
        "Walk only supports Visit and Done",
    );

    // 8. Unknown init field
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 0,
        \\        local: 0,
        \\        extra: 1
        \\    }, {
        \\        step: frame => {
        \\            return {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Done(0)
        \\            }
        \\        }
        \\    })
        \\
        \\    return r.value
        \\}
    ,
        "type_mismatch",
        "walk initial object only supports",
    );

    // 9. Missing Walk.Done without external annotation
    try expectCompileError(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = walk({
        \\        state: 0,
        \\        node: in,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            return {
        \\                state: frame.state,
        \\                local: frame.local,
        \\                next: Walk.Visit({
        \\                    node: frame.node,
        \\                    context: frame.context
        \\                })
        \\            }
        \\        }
        \\    })
        \\
        \\    return r.value
        \\}
    ,
        "type_mismatch",
        "cannot infer walk result type from Walk.Done",
    );
}

test "walk: multi-module ZX project imports helper using built-in walk" {
    const allocator = std.testing.allocator;

    const walker_source =
        \\export type Node = {
        \\    weight: u64,
        \\    children: u64[]
        \\}
        \\
        \\export type Input = {
        \\    nodes: Node[],
        \\    root: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const res: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: in.root,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const n = in.nodes[frame.node]
        \\
        \\            return match {
        \\                frame.local < n.children.length => {
        \\                    state: frame.state,
        \\                    local: frame.local + 1,
        \\                    next: Walk.Visit({
        \\                        node: n.children[frame.local],
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(n.weight + sum(frame.values))
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value + res.state
        \\}
        \\
        \\function sum(values: u64[]): u64 {
        \\    return loop({
        \\        i: 0,
        \\        acc: 0
        \\    }, {
        \\        while: cur => cur.i < values.length,
        \\        next: cur => {
        \\            cur.acc += values[cur.i]
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.acc
        \\    })
        \\}
    ;

    const main_source =
        \\import walker from "./walker"
        \\
        \\import type { Node } from "./walker"
        \\
        \\export type Input = Node[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return walker({
        \\        nodes: in,
        \\        root: 0
        \\    })
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "main.zx", .source = main_source },
        .{ .path = "walker.zx", .source = walker_source },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "multi-module walk executes cleanly" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const children0 = [_]u64{ 1, 2 };
        \\    const empty = [_]u64{};
        \\    const nodes = [_]std.meta.Elem(gen.Input){
        \\        .{ .weight = 10, .children = &children0 },
        \\        .{ .weight = 4, .children = &empty },
        \\        .{ .weight = 6, .children = &empty },
        \\    };
        \\    const out = try gen.executeIn(arena.allocator(), &nodes);
        \\    try std.testing.expectEqual(@as(u64, 23), out);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: deduplicates identical $WalkStep shapes and isolates distinct result shapes" {
    const allocator = std.testing.allocator;

    const u64_walker =
        \\export type Input = u64[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const res: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child = frame.values.last ?? 0
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node] + child)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value
        \\}
    ;

    const bool_walker =
        \\export type Input = u64[]
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const res: { state: u64, value: bool } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child_ok = frame.values.last ?? true
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node].is_not_zero && child_ok)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value
        \\}
    ;

    const main_source =
        \\import walkA from "./walk_a"
        \\import walkB from "./walk_b"
        \\import walkCheck from "./walk_check"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = {
        \\    total: u64,
        \\    all_positive: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        total: walkA(in) + walkB(in),
        \\        all_positive: walkCheck(in)
        \\    }
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "main.zx", .source = main_source },
        .{ .path = "walk_a.zx", .source = u64_walker },
        .{ .path = "walk_b.zx", .source = u64_walker },
        .{ .path = "walk_check.zx", .source = bool_walker },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "structural deduplication and shape isolation" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const items = [_]u64{ 3, 5, 7 };
        \\    const out = try gen.executeIn(arena.allocator(), &items);
        \\    try std.testing.expectEqual(@as(u64, 30), out.total);
        \\    try std.testing.expect(out.all_positive);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: RX shared-context project links multiple ZX modules using built-in walk" {
    const allocator = std.testing.allocator;

    const u64_walker =
        \\export type Input = u64[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const res: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child = frame.values.last ?? 0
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node] + child)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value
        \\}
    ;

    const bool_walker =
        \\export type Input = u64[]
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const res: { state: u64, value: bool } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child_ok = frame.values.last ?? true
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node].is_not_zero && child_ok)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value
        \\}
    ;

    const rx_text =
        \\<Module>
        \\    <Args in={u64[]} out={{ sum: u64, ok: bool }} />
        \\    <Call fn="walk_sum" in={$in} />
        \\    <Call fn="walk_check" in={$in} />
        \\    <Return value={{ sum: $ctx.walk_sum, ok: $ctx.walk_check }} />
        \\</Module>
    ;

    var parsed = try rx.parseXml(allocator, rx_text);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var result = try analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = &.{
            .{ .path = "walk_sum.zx", .source = u64_walker },
            .{ .path = "walk_check.zx", .source = bool_walker },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        const issue = result.value.diagnostic;

        std.debug.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

        return error.TestUnexpectedCompileFailure;
    }

    const program = result.value.contract.program;

    if (try compiler.validateIr(allocator, program) != null) return error.TestInvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);
}

test "walk: artifact extraction and library Zig emission support multi-module and multi-walk projects" {
    const allocator = std.testing.allocator;

    const u64_walker =
        \\export type Input = u64[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const res: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child = frame.values.last ?? 0
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node] + child)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value
        \\}
    ;

    const dual_walker =
        \\export type Input = u64[]
        \\
        \\export type Output = {
        \\    sum: u64,
        \\    all_positive: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const sum_res: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child = frame.values.last ?? 0
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node] + child)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    const ok_res: { state: u64, value: bool } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child_ok = frame.values.last ?? true
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node].is_not_zero && child_ok)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return {
        \\        sum: sum_res.value,
        \\        all_positive: ok_res.value
        \\    }
        \\}
    ;

    const main_source =
        \\import walkA from "./walk_a"
        \\import walkDual from "./walk_dual"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = {
        \\    total: u64,
        \\    all_positive: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const dual = walkDual(in)
        \\
        \\    return {
        \\        total: walkA(in) + dual.sum,
        \\        all_positive: dual.all_positive
        \\    }
        \\}
    ;

    var analyzed = try compiler.project.analyze(
        allocator,
        &.{
            .{ .path = "main.zx", .source = main_source },
            .{ .path = "walk_a.zx", .source = u64_walker },
            .{ .path = "walk_dual.zx", .source = dual_walker },
        },
        .{ .entry = "main.zx" },
    );

    defer analyzed.deinit();

    try std.testing.expect(analyzed.value == .ir);

    for (0..analyzed.modules.len) |idx| {
        var extracted = try compiler.project.artifact.extract(allocator, &analyzed, idx);

        defer extracted.deinit();
    }

    var linked = try compiler.library.link(
        allocator,
        &.{.{ .name = ".", .analysis = &analyzed }},
    );

    defer linked.deinit();

    var emitted = try compiler.zig.emitLibrary(allocator, &linked);

    defer emitted.deinit();

    try std.testing.expectEqual(@as(usize, 1), emitted.public_modules.len);
    try std.testing.expectEqualStrings(".", emitted.public_modules[0].name);
}

test "walk: multi-module dual-walk project compiles and runs accurately" {
    const allocator = std.testing.allocator;

    const u64_walker =
        \\export type Input = u64[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const res: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child = frame.values.last ?? 0
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node] + child)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return res.value
        \\}
    ;

    const dual_walker =
        \\export type Input = u64[]
        \\
        \\export type Output = {
        \\    sum: u64,
        \\    all_positive: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const sum_res: { state: u64, value: u64 } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child = frame.values.last ?? 0
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node] + child)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    const ok_res: { state: u64, value: bool } = walk({
        \\        state: 0,
        \\        node: 0,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const next_idx = frame.node + 1
        \\            const child_ok = frame.values.last ?? true
        \\
        \\            return match {
        \\                frame.local.is_zero && next_idx < in.length => {
        \\                    state: frame.state,
        \\                    local: 1,
        \\                    next: Walk.Visit({
        \\                        node: next_idx,
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(in[frame.node].is_not_zero && child_ok)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return {
        \\        sum: sum_res.value,
        \\        all_positive: ok_res.value
        \\    }
        \\}
    ;

    const main_source =
        \\import walkA from "./walk_a"
        \\import walkDual from "./walk_dual"
        \\
        \\export type Input = u64[]
        \\
        \\export type Output = {
        \\    total: u64,
        \\    all_positive: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const dual = walkDual(in)
        \\
        \\    return {
        \\        total: walkA(in) + dual.sum,
        \\        all_positive: dual.all_positive
        \\    }
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "main.zx", .source = main_source },
        .{ .path = "walk_a.zx", .source = u64_walker },
        .{ .path = "walk_dual.zx", .source = dual_walker },
    });

    defer allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "dual walk multi-module runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const items = [_]u64{ 4, 6, 8 };
        \\    const out = try gen.executeIn(arena.allocator(), &items);
        \\    try std.testing.expectEqual(@as(u64, 36), out.total);
        \\    try std.testing.expect(out.all_positive);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner);
}

test "walk: step guard throw, expression throw, propagation, and try recovery" {
    const allocator = std.testing.allocator;

    const direct_source =
        \\export type TreeNode = {
        \\    weight: u64,
        \\    children: u64[]
        \\}
        \\
        \\export type Input = {
        \\    nodes: TreeNode[],
        \\    root: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = walk({
        \\        state: 0,
        \\        node: in.root,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const n = in.nodes[frame.node]
        \\
        \\            if (n.weight.is_zero) {
        \\                throw error.ZeroWeight
        \\            }
        \\
        \\            return match {
        \\                n.weight > 100 => throw error.WeightTooLarge,
        \\                frame.local < n.children.length => {
        \\                    state: frame.state,
        \\                    local: frame.local + 1,
        \\                    next: Walk.Visit({
        \\                        node: n.children[frame.local],
        \\                        context: frame.context + 1
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(sumWeights(n.weight, frame.values))
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    return out.value
        \\}
        \\
        \\function sumWeights(base: u64, values: u64[]): u64 {
        \\    return loop({
        \\        i: 0,
        \\        acc: base
        \\    }, {
        \\        while: cur => cur.i < values.length,
        \\        next: cur => {
        \\            cur.acc += values[cur.i]
        \\            cur.i += 1
        \\        },
        \\        return: cur => cur.acc
        \\    })
        \\}
    ;

    const try_source =
        \\export type TreeNode = {
        \\    weight: u64,
        \\    children: u64[]
        \\}
        \\
        \\export type Input = {
        \\    nodes: TreeNode[],
        \\    root: u64
        \\}
        \\
        \\export type Output = {
        \\    ok: bool,
        \\    value: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const [err, res] = try walk({
        \\        state: 0,
        \\        node: in.root,
        \\        context: 0,
        \\        local: 0
        \\    }, {
        \\        step: frame => {
        \\            const n = in.nodes[frame.node]
        \\
        \\            if (n.weight.is_zero) {
        \\                throw error.ZeroWeight
        \\            }
        \\
        \\            return match {
        \\                frame.local < n.children.length => {
        \\                    state: frame.state,
        \\                    local: frame.local + 1,
        \\                    next: Walk.Visit({
        \\                        node: n.children[frame.local],
        \\                        context: 0
        \\                    })
        \\                },
        \\                _ => {
        \\                    state: frame.state + 1,
        \\                    local: frame.local,
        \\                    next: Walk.Done(n.weight)
        \\                }
        \\            }
        \\        }
        \\    })
        \\
        \\    if (err.is_not_null) {
        \\        return {
        \\            ok: false,
        \\            value: 0
        \\        }
        \\    }
        \\
        \\    return {
        \\        ok: true,
        \\        value: res.value
        \\    }
        \\}
    ;

    const direct_code = try compileSingle(allocator, direct_source);

    defer allocator.free(direct_code);

    const try_code = try compileSingle(allocator, try_source);

    defer allocator.free(try_code);

    const direct_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "walk step throw runtime propagation" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const children = [_]u64{ 1, 2 };
        \\    const empty = [_]u64{};
        \\    const ok_nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .weight = 10, .children = &children },
        \\        .{ .weight = 3, .children = &empty },
        \\        .{ .weight = 7, .children = &empty },
        \\    };
        \\    try std.testing.expectEqual(@as(u64, 20), try gen.executeIn(arena.allocator(), .{ .nodes = &ok_nodes, .root = 0 }));
        \\
        \\    const zero_nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .weight = 10, .children = &children },
        \\        .{ .weight = 3, .children = &empty },
        \\        .{ .weight = 0, .children = &empty },
        \\    };
        \\    try std.testing.expectError(error.ZeroWeight, gen.executeIn(arena.allocator(), .{ .nodes = &zero_nodes, .root = 0 }));
        \\
        \\    const big_nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .weight = 10, .children = &children },
        \\        .{ .weight = 101, .children = &empty },
        \\        .{ .weight = 7, .children = &empty },
        \\    };
        \\    try std.testing.expectError(error.WeightTooLarge, gen.executeIn(arena.allocator(), .{ .nodes = &big_nodes, .root = 0 }));
        \\}
    ;

    const try_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "walk step throw try recovery" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const children = [_]u64{1};
        \\    const empty = [_]u64{};
        \\    const ok_nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .weight = 5, .children = &children },
        \\        .{ .weight = 9, .children = &empty },
        \\    };
        \\    const ok = try gen.executeIn(arena.allocator(), .{ .nodes = &ok_nodes, .root = 0 });
        \\    try std.testing.expect(ok.ok);
        \\    try std.testing.expectEqual(@as(u64, 5), ok.value);
        \\
        \\    const bad_nodes = [_]std.meta.Elem(@FieldType(gen.Input, "nodes")){
        \\        .{ .weight = 5, .children = &children },
        \\        .{ .weight = 0, .children = &empty },
        \\    };
        \\    const caught = try gen.executeIn(arena.allocator(), .{ .nodes = &bad_nodes, .root = 0 });
        \\    try std.testing.expect(!caught.ok);
        \\    try std.testing.expectEqual(@as(u64, 0), caught.value);
        \\}
    ;

    try runGeneratedRunner(allocator, direct_code, direct_runner);
    try runGeneratedRunner(allocator, try_code, try_runner);
}
