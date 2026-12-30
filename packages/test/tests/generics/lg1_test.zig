const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const testing = std.testing;
const Source = compiler.project.Source;

fn compileProjectVerifiedZig(allocator: std.mem.Allocator, sources: []const Source, entry: []const u8) ![:0]u8 {
    var result = try compiler.analyzeProject(allocator, sources, .{ .entry = entry });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected analyze diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );

        return error.TestUnexpectedDiagnostic;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("invalid IR ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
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

fn compileRxProjectZig(allocator: std.mem.Allocator, rx_src: []const u8, sources: []const Source) ![:0]u8 {
    var parsed = try rx.parseXml(allocator, rx_src);

    defer parsed.deinit();

    try testing.expect(parsed.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = sources,
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic ({s}): {s}\n", .{
            inferred.value.diagnostic.path,
            inferred.value.diagnostic.message,
        });

        return error.TestUnexpectedDiagnostic;
    }

    const contract = inferred.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        defer issue.deinit();
        std.debug.print("invalid rx IR ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    const code = try compiler.zig.emit(allocator, contract.program);
    const zcode = try allocator.allocSentinel(u8, code.len, 0);

    @memcpy(zcode, code);
    allocator.free(code);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid rx zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    return zcode;
}

fn runGeneratedRunner(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(allocator, &.{ dir_path, "runner.zig" });

    defer allocator.free(runner_path);

    const proc = try std.process.run(allocator, testing.io, .{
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

fn expectAnalyzeFailure(sources: []const Source, entry: []const u8, expected_substr: []const u8) !void {
    var result = try compiler.analyzeProject(testing.allocator, sources, .{ .entry = entry });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic containing '{s}', but analysis succeeded\n", .{expected_substr});

        return error.TestExpectedDiagnostic;
    }

    const msg = result.value.diagnostic.message;

    if (msg.len == 0 or (expected_substr.len != 0 and std.mem.indexOf(u8, msg, expected_substr) == null)) {
        std.debug.print(
            "unexpected diagnostic ({s}): {s} (expected '{s}')\n",
            .{ @tagName(result.value.diagnostic.code), msg, expected_substr },
        );

        return error.TestUnexpectedDiagnostic;
    }
}

const generic_model_zx =
    \\export type Order = { id: u64, amount: u64 }
    \\
    \\export type Box<T> = { value: T }
    \\
    \\export type Pair<K, V> = { first: K, second: V }
    \\
    \\export type LinkedList<T> = { nodes: u32[], values: T?[] }
    \\
    \\export enum LookupResult<T> {
    \\    Found(T),
    \\    Missing
    \\}
    \\
;

const generic_barrel_zx =
    \\export { default as wrapOrder } from "./wrap_order"
    \\
    \\export type { Box, LinkedList, LookupResult, Order, Pair } from "./model"
    \\
;

const wrap_order_zx =
    \\import type { Box, Order } from "./model"
    \\
    \\export type Input = Order
    \\
    \\export type Output = Box<Order>
    \\
    \\export default function (in: Input): Output {
    \\    return { value: in }
    \\}
    \\
;

test "LG-1: generic types, tagged unions, nested Box, cross-module and barrel re-exports compile and run" {
    const direct_list_zx =
        \\import type { LinkedList, Order } from "./model"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const order: Order = { id: in, amount: in + 1 }
        \\    const list: LinkedList<Order> = { nodes: [0], values: [order] }
        \\
        \\    return list.values.length
        \\}
        \\
    ;

    const main_zx =
        \\import { LookupResult, wrapOrder } from "./barrel"
        \\import directListLen from "./direct_list"
        \\
        \\import type { Box, LinkedList, Order, Pair } from "./barrel"
        \\
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    box_val: u64,
        \\    nested_val: u64,
        \\    pair_key: string,
        \\    pair_val: u64,
        \\    list_len: u64,
        \\    direct_len: u64,
        \\    wrapped_id: u64,
        \\    found_num: u64,
        \\    found_str: string
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const b: Box<u64> = { value: in }
        \\    const nested: Box<Box<u64>> = { value: { value: in + 1 } }
        \\    const p: Pair<string, u64> = { first: "ok", second: in + 2 }
        \\    const order: Order = { id: in + 3, amount: in + 4 }
        \\    const list: LinkedList<Order> = { nodes: [0], values: [order] }
        \\    const wrapped = wrapOrder(order)
        \\    const num_res: LookupResult<u64> = LookupResult.Found(in + 5)
        \\    const str_res: LookupResult<string> = LookupResult.Found("hit")
        \\
        \\    const found_num = match num_res {
        \\        LookupResult.Found(v) => v,
        \\        LookupResult.Missing => 0
        \\    }
        \\
        \\    const found_str = match str_res {
        \\        LookupResult.Found(v) => v,
        \\        LookupResult.Missing => ""
        \\    }
        \\
        \\    return {
        \\        box_val: b.value,
        \\        nested_val: nested.value.value,
        \\        pair_key: p.first,
        \\        pair_val: p.second,
        \\        list_len: list.values.length,
        \\        direct_len: directListLen(in),
        \\        wrapped_id: wrapped.value.id,
        \\        found_num,
        \\        found_str
        \\    }
        \\}
        \\
    ;

    const code = try compileProjectVerifiedZig(
        testing.allocator,
        &.{
            .{ .path = "main.zx", .source = main_zx },
            .{ .path = "direct_list.zx", .source = direct_list_zx },
            .{ .path = "model.zx", .source = generic_model_zx },
            .{ .path = "barrel/index.zx", .source = generic_barrel_zx },
            .{ .path = "barrel/model.zx", .source = generic_model_zx },
            .{ .path = "barrel/wrap_order.zx", .source = wrap_order_zx },
        },
        "main.zx",
    );

    defer testing.allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "generic types runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 10);
        \\    try std.testing.expectEqual(@as(u64, 10), out.box_val);
        \\    try std.testing.expectEqual(@as(u64, 11), out.nested_val);
        \\    try std.testing.expectEqualStrings("ok", out.pair_key);
        \\    try std.testing.expectEqual(@as(u64, 12), out.pair_val);
        \\    try std.testing.expectEqual(@as(u64, 1), out.list_len);
        \\    try std.testing.expectEqual(@as(u64, 1), out.direct_len);
        \\    try std.testing.expectEqual(@as(u64, 13), out.wrapped_id);
        \\    try std.testing.expectEqual(@as(u64, 15), out.found_num);
        \\    try std.testing.expectEqualStrings("hit", out.found_str);
        \\}
    ;

    try runGeneratedRunner(testing.allocator, code, runner);
}

test "LG-1: generic type and header rejections" {
    const model = Source{ .path = "model.zx", .source = generic_model_zx };

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\import type { Pair } from "./model"
            \\
            \\export type Input = Pair<u64>
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in.first
            \\}
            ,
        },
        model,
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\import type { Box } from "./model"
            \\
            \\export type Input = Box<u64, u8>
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in.value
            \\}
            ,
        },
        model,
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\import type { LinkedList } from "./model"
            \\
            \\export type Input = LinkedList
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in.nodes.length
            \\}
            ,
        },
        model,
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\import type { Order } from "./model"
            \\
            \\export type Input = Order<u64>
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in.id
            \\}
            ,
        },
        model,
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export enum Bad<T> {
            \\    First,
            \\    Second
            \\}
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in
            \\}
            ,
        },
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export extern "c" type Bad<T> = { x: T }
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in
            \\}
            ,
        },
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export type Bad<T> = { next: Bad<T> }
            \\
            \\export type Input = Bad<u64>
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return 0
            \\}
            ,
        },
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export type Unused<T, U> = { x: T }
            \\
            \\export type Input = Unused<u64, u8>
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in.x
            \\}
            ,
        },
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export extern "c" function bad<T>(x: u64): u64
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return in
            \\}
            ,
        },
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export default function <T>(x: T): T {
            \\    return x
            \\}
            ,
        },
    }, "main.zx", "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return foo<u64>(in)
            \\}
            \\
            \\function foo(x: u64): u64 {
            \\    return x
            \\}
            ,
        },
    }, "main.zx", "");
}

test "LG-1: named 0-arg and multi-arg non-mut default exports called from ZX and RX" {
    const empty_zx =
        \\import type { Box } from "./model"
        \\
        \\export default function empty(): Box<u64> {
        \\    return { value: 42 }
        \\}
        \\
    ;

    const add_zx =
        \\export default function add(a: u64, b: u64): u64 {
        \\    return a + b
        \\}
        \\
    ;

    const main_zx =
        \\import add from "./add"
        \\import empty from "./empty"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return empty().value + add(1, 2) + in
        \\}
        \\
    ;

    const shared_sources = [_]Source{
        .{ .path = "model.zx", .source = generic_model_zx },
        .{ .path = "empty.zx", .source = empty_zx },
        .{ .path = "add.zx", .source = add_zx },
    };

    {
        const code = try compileProjectVerifiedZig(
            testing.allocator,
            &(shared_sources ++ [_]Source{.{ .path = "main.zx", .source = main_zx }}),
            "main.zx",
        );

        defer testing.allocator.free(code);

        const runner =
            \\const std = @import("std");
            \\const gen = @import("gen.zig");
            \\
            \\test "named default exports from zx" {
            \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            \\    defer arena.deinit();
            \\    try std.testing.expectEqual(@as(u64, 50), try gen.executeIn(arena.allocator(), 5));
            \\}
        ;

        try runGeneratedRunner(testing.allocator, code, runner);
    }

    {
        const rx_src =
            \\<Module>
            \\    <Args in={void} out={u64} />
            \\
            \\    <Call fn="./empty" />
            \\    <Call fn="./add" in={[1, 2]} />
            \\
            \\    <Return value={$ctx.empty.value + $ctx.add} />
            \\</Module>
        ;

        const code = try compileRxProjectZig(testing.allocator, rx_src, &shared_sources);

        defer testing.allocator.free(code);

        const runner =
            \\const std = @import("std");
            \\const gen = @import("gen.zig");
            \\
            \\test "named default exports from rx" {
            \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            \\    defer arena.deinit();
            \\    try std.testing.expectEqual(@as(u64, 45), try gen.executeValue(arena.allocator(), {}));
            \\}
        ;

        try runGeneratedRunner(testing.allocator, code, runner);
    }
}

const pkg_empty_zx =
    \\import type { Box } from "./model"
    \\
    \\export default function empty(): Box<u64> {
    \\    return { value: 7 }
    \\}
    \\
;

const pkg_add_zx =
    \\export default function add(a: u64, b: u64): u64 {
    \\    return a + b
    \\}
    \\
;

const pkg_iter_forward_zx =
    \\export type Input = u64
    \\
    \\export default function (in: Input): Seq<u64> {
    \\    loop({ i: 0 }, {
    \\        while: s => s.i < in,
    \\        next: s => {
    \\            yield s.i
    \\            s.i += 1
    \\        }
    \\    })
    \\}
    \\
;

const pkg_range_zx =
    \\export default function range(start: u64, end: u64): Seq<u64> {
    \\    loop({ i: start }, {
    \\        while: s => s.i < end,
    \\        next: s => {
    \\            yield s.i
    \\            s.i += 1
    \\        }
    \\    })
    \\}
    \\
;

const pkg_walk_zx =
    \\export type Input = u64
    \\
    \\export default function (in: Input): Cursor<u64> {
    \\    yield in
    \\    yield in + 1
    \\}
    \\
;

const pkg_index_zx =
    \\export { default as add } from "./add"
    \\export { default as empty } from "./empty"
    \\export { default as iterForward } from "./iter_forward"
    \\export { default as range } from "./range"
    \\export { default as walk } from "./walk"
    \\
;

const pkg_consumer_zx =
    \\import { add, empty, iterForward, range, walk } from "./pkg"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const box = empty()
    \\    const sum = add(10, 20)
    \\    const fwd = iterForward(in).reduce((acc, v) => acc + v, 0)
    \\    const rng = range(3, 6).reduce((acc, v) => acc + v, 0)
    \\    const c0 = walk(5)
    \\
    \\    const [c1, w1] = c0.next()
    \\    const [c2, w2] = c1.next()
    \\    const [c3, w3] = c2.next()
    \\
    \\    return box.value + sum + fwd + rng + w1.or_zero + w2.or_zero + w3.or_zero
    \\}
    \\
;

test "LG-1: barrel index.zx generator re-exports work in pure ZX, mixed RX, and chained sub-barrels" {
    const pkg_sources = [_]Source{
        .{ .path = "pkg/index.zx", .source = pkg_index_zx },
        .{ .path = "pkg/model.zx", .source = generic_model_zx },
        .{ .path = "pkg/empty.zx", .source = pkg_empty_zx },
        .{ .path = "pkg/add.zx", .source = pkg_add_zx },
        .{ .path = "pkg/iter_forward.zx", .source = pkg_iter_forward_zx },
        .{ .path = "pkg/range.zx", .source = pkg_range_zx },
        .{ .path = "pkg/walk.zx", .source = pkg_walk_zx },
    };
    {
        const code = try compileProjectVerifiedZig(
            testing.allocator,
            &(pkg_sources ++ [_]Source{.{ .path = "main.zx", .source = pkg_consumer_zx }}),
            "main.zx",
        );

        defer testing.allocator.free(code);

        const runner =
            \\const std = @import("std");
            \\const gen = @import("gen.zig");
            \\
            \\test "barrel generator re-exports pure zx" {
            \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            \\    defer arena.deinit();
            \\    try std.testing.expectEqual(@as(u64, 66), try gen.executeIn(arena.allocator(), 4));
            \\}
        ;

        try runGeneratedRunner(testing.allocator, code, runner);
    }

    {
        const rx_src =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\
            \\    <Call fn="./use_pkg" in={$in} />
            \\    <Call fn="./pkg.empty" />
            \\    <Call fn="./pkg.add" in={[10, 20]} />
            \\
            \\    <Return value={$ctx.use_pkg + $ctx.empty.value + $ctx.add} />
            \\</Module>
        ;

        const code = try compileRxProjectZig(
            testing.allocator,
            rx_src,
            &(pkg_sources ++ [_]Source{.{ .path = "use_pkg.zx", .source = pkg_consumer_zx }}),
        );

        defer testing.allocator.free(code);

        const runner =
            \\const std = @import("std");
            \\const gen = @import("gen.zig");
            \\
            \\test "barrel generator re-exports mixed rx" {
            \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            \\    defer arena.deinit();
            \\    try std.testing.expectEqual(@as(u64, 103), try gen.executeValue(arena.allocator(), 4));
            \\}
        ;

        try runGeneratedRunner(testing.allocator, code, runner);
    }

    {
        const chained_sources = [_]Source{
            .{
                .path = "pkg/index.zx",
                .source =
                \\export { default as add } from "./add"
                \\export { empty, iterForward, walk } from "./sub"
                ,
            },
            .{ .path = "pkg/add.zx", .source = pkg_add_zx },
            .{
                .path = "pkg/sub/index.zx",
                .source =
                \\export { default as empty } from "./empty"
                \\export { default as iterForward } from "./iter_forward"
                \\export { default as walk } from "./walk"
                ,
            },
            .{ .path = "pkg/sub/model.zx", .source = generic_model_zx },
            .{ .path = "pkg/sub/empty.zx", .source = pkg_empty_zx },
            .{ .path = "pkg/sub/iter_forward.zx", .source = pkg_iter_forward_zx },
            .{ .path = "pkg/sub/walk.zx", .source = pkg_walk_zx },
            .{
                .path = "main.zx",
                .source =
                \\import { empty, iterForward, walk } from "./pkg"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const box = empty()
                \\    const fwd = iterForward(in).reduce((acc, v) => acc + v, 0)
                \\    const c0 = walk(5)
                \\
                \\    const [c1, w1] = c0.next()
                \\    const [c2, w2] = c1.next()
                \\
                \\    return box.value + fwd + w1.or_zero + w2.or_zero
                \\}
                ,
            },
        };

        const code = try compileProjectVerifiedZig(testing.allocator, &chained_sources, "main.zx");

        defer testing.allocator.free(code);

        const runner =
            \\const std = @import("std");
            \\const gen = @import("gen.zig");
            \\
            \\test "chained sub-barrel generator re-exports" {
            \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            \\    defer arena.deinit();
            \\    try std.testing.expectEqual(@as(u64, 24), try gen.executeIn(arena.allocator(), 4));
            \\}
        ;

        try runGeneratedRunner(testing.allocator, code, runner);
    }

    try expectAnalyzeFailure(
        &.{
            .{
                .path = "main.zx",
                .source =
                \\import iter from "./re"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    return iter(in).reduce((a, b) => a + b, 0)
                \\}
                ,
            },
            .{ .path = "re.zx", .source = "export { default } from \"./iter_forward\"\n" },
            .{ .path = "iter_forward.zx", .source = pkg_iter_forward_zx },
        },
        "main.zx",
        "generator",
    );
}
