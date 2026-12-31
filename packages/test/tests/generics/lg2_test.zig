const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const testing = std.testing;
const Source = compiler.project.Source;
const Options = compiler.project.Options;

fn compileProjectVerifiedZig(
    allocator: std.mem.Allocator,
    sources: []const Source,
    options: Options,
) ![:0]u8 {
    var result = try compiler.analyzeProject(allocator, sources, options);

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

fn compileProjectAnalyzeIr(
    allocator: std.mem.Allocator,
    sources: []const Source,
    entry: []const u8,
) !compiler.AnalysisResult {
    var result = try compiler.analyzeProject(allocator, sources, .{ .entry = entry });

    errdefer result.deinit();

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

    return result;
}

fn compileRxProjectZig(
    allocator: std.mem.Allocator,
    rx_src: []const u8,
    sources: []const Source,
) ![:0]u8 {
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

fn runGeneratedRunner(
    allocator: std.mem.Allocator,
    generated_code: []const u8,
    runner_code: []const u8,
) !void {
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

fn expectAnalyzeFailure(
    sources: []const Source,
    options: Options,
    expected_substr: []const u8,
) !void {
    var result = try compiler.analyzeProject(testing.allocator, sources, options);

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print(
            "expected diagnostic containing '{s}', but analysis succeeded\n",
            .{expected_substr},
        );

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

fn expectAnalyzeFailureAny(
    sources: []const Source,
    options: Options,
    candidates: []const []const u8,
) !void {
    var result = try compiler.analyzeProject(testing.allocator, sources, options);

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic, but analysis succeeded\n", .{});

        return error.TestExpectedDiagnostic;
    }

    const msg = result.value.diagnostic.message;

    for (candidates) |substr| {
        if (std.mem.indexOf(u8, msg, substr) != null) return;
    }

    std.debug.print(
        "unexpected diagnostic ({s}): {s}\n",
        .{ @tagName(result.value.diagnostic.code), msg },
    );

    return error.TestUnexpectedDiagnostic;
}

fn typeContainsTypeParam(
    allocator: std.mem.Allocator,
    types: compiler.ir.TypeTable,
    root_id: u32,
) !bool {
    const tp_tag = @backingInt(std.meta.Tag(compiler.ir.Type).type_param);

    if (std.mem.indexOfScalar(u8, types.kinds, tp_tag) == null) return false;

    var stack: std.ArrayList(u32) = .empty;
    var seen: std.ArrayList(u32) = .empty;

    defer stack.deinit(allocator);
    defer seen.deinit(allocator);

    try stack.append(allocator, root_id);

    while (stack.pop()) |cur| {
        if (cur >= types.kinds.len) continue;
        if (std.mem.indexOfScalar(u32, seen.items, cur) != null) continue;
        try seen.append(allocator, cur);

        const kind: compiler.ir.TypeTable.Rows.Kind = @fromBackingInt(types.kinds[cur]);
        const first = types.first[cur];
        const second = types.second[cur];

        switch (kind) {
            .type_param => return true,
            .optional, .list, .set, .vector, .atomic, .aligned_slice, .fixed_array => try stack.append(allocator, first),
            .map, .task => try stack.appendSlice(allocator, &.{ first, second }),
            .tuple => for (0..second) |k| {
                if (first + k < types.children.len) try stack.append(allocator, types.children[first + k]);
            },
            .object, .tagged_union => for (0..second) |k| {
                if (first + k < types.field_types.len) {
                    const cid = types.field_types[first + k];

                    if (kind != .tagged_union or cid != 0) try stack.append(allocator, cid);
                }
            },
            else => {},
        }
    }

    return false;
}

fn expectNoReachableTypeParam(allocator: std.mem.Allocator, program: compiler.ir.Program) !void {
    try testing.expect(!try typeContainsTypeParam(allocator, program.types, @backingInt(program.input_type)));
    try testing.expect(!try typeContainsTypeParam(allocator, program.types, @backingInt(program.output_type)));

    for (program.symbols.types) |tid| {
        try testing.expect(!try typeContainsTypeParam(allocator, program.types, tid));
    }

    for (program.expressions.types) |tid| {
        try testing.expect(!try typeContainsTypeParam(allocator, program.types, tid));
    }

    for (0..program.functions.count()) |fi| {
        try testing.expect(!try typeContainsTypeParam(allocator, program.types, program.functions.input_types[fi]));
        try testing.expect(!try typeContainsTypeParam(allocator, program.types, program.functions.output_types[fi]));

        const f = program.functions.at(fi);

        for (f.symbols.types) |tid| {
            try testing.expect(!try typeContainsTypeParam(allocator, program.types, tid));
        }

        for (f.expressions.types) |tid| {
            try testing.expect(!try typeContainsTypeParam(allocator, program.types, tid));
        }
    }
}

const ll_model_zx =
    \\export type Order = { id: u64, amount: u64 }
    \\
    \\export type Box<T> = { value: T }
    \\
    \\export type OptBox<T> = { value?: T }
    \\
    \\export type Pair<K, V> = { first: K, second: V }
    \\
    \\export type LinkNode = { prev?: u32, next?: u32, alive: bool }
    \\
    \\export type LinkedList<T> = {
    \\    nodes: LinkNode[],
    \\    values: T?[],
    \\    free: u32[],
    \\    head?: u32,
    \\    tail?: u32,
    \\    count: u64
    \\}
    \\
    \\export enum LookupResult<V> {
    \\    Found(V),
    \\    Missing
    \\}
    \\
;

const ll_empty_zx =
    \\import type { LinkedList } from "./model"
    \\
    \\export default function empty<T>(): LinkedList<T> {
    \\    return {
    \\        nodes: [],
    \\        values: [],
    \\        free: [],
    \\        head: null,
    \\        tail: null,
    \\        count: 0
    \\    }
    \\}
    \\
;

const ll_push_back_zx =
    \\import type { LinkNode, LinkedList } from "./model"
    \\
    \\export default function pushBack<T>(mut list: LinkedList<T>, item: T): u32 {
    \\    const prev_tail = list.tail
    \\    const idx = allocSlot(mut list, { prev: prev_tail, next: null, alive: true }, item)
    \\
    \\    if (list.head.is_null) {
    \\        list.head = idx
    \\        list.tail = idx
    \\    } else {
    \\        const old_tail = list.tail.or_zero
    \\
    \\        list.nodes[old_tail].next = idx
    \\        list.tail = idx
    \\    }
    \\
    \\    list.count += 1
    \\
    \\    return idx
    \\}
    \\
    \\function allocSlot<T>(mut list: LinkedList<T>, node: LinkNode, item: T): u32 {
    \\    const slot_idx: u32 = list.values.length.try_u32.or_zero
    \\
    \\    list.nodes = list.nodes.push(node).value
    \\    list.values = list.values.push(item).value
    \\
    \\    return slot_idx
    \\}
    \\
;

const ll_get_zx =
    \\import { LookupResult } from "./model"
    \\
    \\export default function get<K, V>(map: Map<K, V>, key: K): LookupResult<V> {
    \\    const found = map.get(key)
    \\
    \\    if (found.is_not_null) {
    \\        return LookupResult.Found(found)
    \\    }
    \\
    \\    return LookupResult.Missing
    \\}
    \\
;

const ll_iter_forward_zx =
    \\import type { LinkedList } from "./model"
    \\
    \\export default function iterForward<T>(list: LinkedList<T>): Seq<T> {
    \\    loop({ cur: list.head }, {
    \\        while: s => s.cur.is_not_null,
    \\        next: s => {
    \\            const idx = s.cur.or_zero
    \\            const val = list.values[idx]
    \\
    \\            if (val.is_not_null) {
    \\                yield val
    \\            }
    \\
    \\            s.cur = list.nodes[idx].next
    \\        }
    \\    })
    \\}
    \\
;

const ll_index_zx =
    \\export { default as empty } from "./empty"
    \\export { default as get } from "./get"
    \\export { default as iterForward } from "./iter_forward"
    \\export { LookupResult } from "./model"
    \\export { default as pushBack } from "./push_back"
    \\
    \\export type { LinkNode, LinkedList, Order } from "./model"
    \\
;

const same_zx =
    \\export default function same<T>(a: T, b: T, pick_second: bool): T {
    \\    return pick_second ? b : a
    \\}
    \\
;

const ll_sources = [_]Source{
    .{ .path = "linked_list/index.zx", .source = ll_index_zx },
    .{ .path = "linked_list/model.zx", .source = ll_model_zx },
    .{ .path = "linked_list/empty.zx", .source = ll_empty_zx },
    .{ .path = "linked_list/push_back.zx", .source = ll_push_back_zx },
    .{ .path = "linked_list/get.zx", .source = ll_get_zx },
    .{ .path = "linked_list/iter_forward.zx", .source = ll_iter_forward_zx },
};

test "LG-2: generic functions, mut params, private helpers, widening, reverse inference, and LookupResult" {
    const main_zx =
        \\import { empty, get, LookupResult, pushBack } from "./linked_list"
        \\import same from "./same"
        \\
        \\import type { LinkedList, Order } from "./linked_list"
        \\
        \\export type Input = u8
        \\
        \\export type Output = {
        \\    count: u64,
        \\    second_idx: u32,
        \\    hit_amount: u64,
        \\    miss_amount: u64,
        \\    widened_first: u64,
        \\    widened_second: u64,
        \\    returned_len: u64,
        \\    field_len: u64,
        \\    arg_len: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const orders_init: LinkedList<Order> = empty()
        \\
        \\    mut orders = orders_init
        \\
        \\    const o1: Order = { id: 1, amount: 100 }
        \\    const o2: Order = { id: 2, amount: 250 }
        \\
        \\    const first_idx = pushBack(mut orders, o1)
        \\    const second_idx = pushBack(mut orders, o2)
        \\
        \\    const order_map: Map<u64, Order> = #{ 1: o1, 2: o2 }
        \\    const hit = get(order_map, 2)
        \\    const miss = get(order_map, 99)
        \\
        \\    const hit_amount = match hit {
        \\        LookupResult.Found(v) => v.amount,
        \\        LookupResult.Missing => 0
        \\    }
        \\
        \\    const miss_amount = match miss {
        \\        LookupResult.Found(v) => v.amount,
        \\        LookupResult.Missing => 7
        \\    }
        \\
        \\    const big: u64 = 900
        \\    const widened_first = same(in, big, false)
        \\    const widened_second = same(in, big, true)
        \\
        \\    const holder: { list: LinkedList<Order> } = { list: empty() }
        \\
        \\    return {
        \\        count: orders.count,
        \\        second_idx,
        \\        hit_amount,
        \\        miss_amount,
        \\        widened_first,
        \\        widened_second,
        \\        returned_len: makeEmptyOrders().count,
        \\        field_len: holder.list.count,
        \\        arg_len: listCount(empty())
        \\    }
        \\}
        \\
        \\function makeEmptyOrders(): LinkedList<Order> {
        \\    return empty()
        \\}
        \\
        \\function listCount(list: LinkedList<Order>): u64 {
        \\    return list.count
        \\}
        \\
    ;

    const code = try compileProjectVerifiedZig(
        testing.allocator,
        &(ll_sources ++ [_]Source{
            .{ .path = "same.zx", .source = same_zx },
            .{ .path = "main.zx", .source = main_zx },
        }),
        .{ .entry = "main.zx" },
    );

    defer testing.allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "lg2 core generics runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 5);
        \\    try std.testing.expectEqual(@as(u64, 2), out.count);
        \\    try std.testing.expectEqual(@as(u32, 1), out.second_idx);
        \\    try std.testing.expectEqual(@as(u64, 250), out.hit_amount);
        \\    try std.testing.expectEqual(@as(u64, 7), out.miss_amount);
        \\    try std.testing.expectEqual(@as(u64, 5), out.widened_first);
        \\    try std.testing.expectEqual(@as(u64, 900), out.widened_second);
        \\    try std.testing.expectEqual(@as(u64, 0), out.returned_len);
        \\    try std.testing.expectEqual(@as(u64, 0), out.field_len);
        \\    try std.testing.expectEqual(@as(u64, 0), out.arg_len);
        \\}
    ;

    try runGeneratedRunner(testing.allocator, code, runner);
}

test "LG-2: generic Seq<T> generator re-exported through index.zx barrel" {
    const main_zx =
        \\import { empty, iterForward, pushBack } from "./linked_list"
        \\
        \\import type { LinkedList, Order } from "./linked_list"
        \\
        \\export type Input = u64
        \\
        \\export type Output = { order_sum: u64, num_list: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    const orders_init: LinkedList<Order> = empty()
        \\
        \\    mut orders = orders_init
        \\
        \\    const ord_0 = pushBack(mut orders, { id: 1, amount: in })
        \\    const ord_1 = pushBack(mut orders, { id: 2, amount: in + 10 })
        \\    const ord_2 = pushBack(mut orders, { id: 3, amount: in + 20 })
        \\
        \\    const order_sum = iterForward(orders)
        \\        .map(o => o.amount)
        \\        .reduce((a, b) => a + b, 0)
        \\
        \\    const nums_init: LinkedList<u64> = empty()
        \\
        \\    mut nums = nums_init
        \\
        \\    const num_0 = pushBack(mut nums, 4)
        \\    const num_1 = pushBack(mut nums, 8)
        \\    const num_2 = pushBack(mut nums, 15)
        \\
        \\    const num_list: u64[] = iterForward(nums).collect()
        \\
        \\    return { order_sum, num_list }
        \\}
        \\
    ;

    const code = try compileProjectVerifiedZig(
        testing.allocator,
        &(ll_sources ++ [_]Source{.{ .path = "main.zx", .source = main_zx }}),
        .{ .entry = "main.zx" },
    );

    defer testing.allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "lg2 generic generator barrel runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), 5);
        \\    try std.testing.expectEqual(@as(u64, 45), out.order_sum);
        \\    try std.testing.expectEqualSlices(u64, &.{ 4, 8, 15 }, out.num_list);
        \\}
    ;

    try runGeneratedRunner(testing.allocator, code, runner);
}

test "LG-2: global monomorphization dedup across modules and zero type_param in final IR" {
    const mod_a_zx =
        \\import { empty, pushBack } from "./linked_list"
        \\
        \\import type { LinkedList, Order } from "./linked_list"
        \\
        \\export type Input = Order
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const list_init: LinkedList<Order> = empty()
        \\
        \\    mut list = list_init
        \\
        \\    const idx_a = pushBack(mut list, in)
        \\
        \\    return list.count
        \\}
        \\
    ;

    const mod_b_zx =
        \\import { empty, pushBack } from "./linked_list"
        \\
        \\import type { LinkedList, Order } from "./linked_list"
        \\
        \\export type Input = Order
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const orders_init: LinkedList<Order> = empty()
        \\
        \\    mut orders = orders_init
        \\
        \\    const nums_init: LinkedList<u64> = empty()
        \\
        \\    mut nums = nums_init
        \\
        \\    const ord_idx = pushBack(mut orders, in)
        \\    const num_idx = pushBack(mut nums, in.amount)
        \\
        \\    return orders.count + nums.count
        \\}
        \\
    ;

    const main_zx =
        \\import modA from "./mod_a"
        \\import modB from "./mod_b"
        \\
        \\import type { Order } from "./linked_list"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const order: Order = { id: 1, amount: in }
        \\
        \\    return modA(order) + modB(order)
        \\}
        \\
    ;

    var result = try compileProjectAnalyzeIr(
        testing.allocator,
        &(ll_sources ++ [_]Source{
            .{ .path = "mod_a.zx", .source = mod_a_zx },
            .{ .path = "mod_b.zx", .source = mod_b_zx },
            .{ .path = "main.zx", .source = main_zx },
        }),
        "main.zx",
    );

    defer result.deinit();

    try expectNoReachableTypeParam(testing.allocator, result.value.ir);

    var push_back_count: usize = 0;

    for (result.value.ir.functions.files) |file| {
        const is_push_back = std.mem.indexOf(u8, file, "push_back.zx") != null;
        const is_helper = std.mem.indexOf(u8, file, "#allocSlot") != null;

        if (is_push_back and !is_helper) {
            push_back_count += 1;
        }
    }

    if (push_back_count != 2) {
        std.debug.print("expected 2 monomorphized pushBack clones, got {d}:\n", .{push_back_count});

        for (result.value.ir.functions.files) |file| {
            if (std.mem.indexOf(u8, file, "push_back.zx") != null) {
                std.debug.print("  fn file: {s}\n", .{file});
            }
        }
    }

    try testing.expectEqual(@as(usize, 2), push_back_count);
}

test "LG-2: precompiled .zxcir library round-trip preserves generic templates" {
    const lib_index_zx =
        \\export { default as empty } from "./empty"
        \\export { default as pushBack } from "./push_back"
        \\
        \\export type { LinkNode, LinkedList, Order } from "./model"
        \\
    ;

    var lib_analysis = try compiler.project.analyze(
        testing.allocator,
        &.{
            .{ .path = "index.zx", .source = lib_index_zx },
            .{ .path = "model.zx", .source = ll_model_zx },
            .{ .path = "empty.zx", .source = ll_empty_zx },
            .{ .path = "push_back.zx", .source = ll_push_back_zx },
        },
        .{
            .entry = "index.zx",
            .root_dir = "/library",
            .preserve_generic_templates = true,
        },
    );

    defer lib_analysis.deinit();

    if (lib_analysis.value == .diagnostic) {
        std.debug.print(
            "unexpected library analyze diagnostic ({s}): {s}\n",
            .{ @tagName(lib_analysis.value.diagnostic.code), lib_analysis.value.diagnostic.message },
        );
    }

    try testing.expect(lib_analysis.value == .ir);

    var linked = try compiler.library.link(
        testing.allocator,
        &.{.{ .name = ".", .analysis = &lib_analysis }},
    );

    defer linked.deinit();

    const encoded = try compiler.library.codec.encode(testing.allocator, &linked);

    defer testing.allocator.free(encoded);

    var decoded = try compiler.library.codec.decode(testing.allocator, encoded);

    defer decoded.deinit();

    const compiled_lib: compiler.project.compiled.Library = .{
        .instance = "ll@1",
        .artifact = "ll.zxcir",
        .program = decoded.program,
        .exports = decoded.exports,
        .nominal_types = decoded.nominal_types,
        .store_initializers = decoded.store_initializers,
    };

    const packages = [_]compiler.project.Package{
        .{
            .specifier = "ll",
            .compiled = .{ .instance = "ll@1", .artifact = "ll.zxcir", .name = "." },
        },
    };
    const consumer_zx =
        \\import { empty, pushBack } from "ll"
        \\
        \\import type { LinkedList, Order } from "ll"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const orders_init: LinkedList<Order> = empty()
        \\
        \\    mut orders = orders_init
        \\
        \\    const ord_0 = pushBack(mut orders, { id: 1, amount: in })
        \\    const ord_1 = pushBack(mut orders, { id: 2, amount: in + 5 })
        \\
        \\    return orders.count + in
        \\}
        \\
    ;

    const code = try compileProjectVerifiedZig(
        testing.allocator,
        &.{.{ .path = "main.zx", .source = consumer_zx }},
        .{
            .entry = "main.zx",
            .root_dir = "/project",
            .packages = &packages,
            .compiled_libraries = &.{compiled_lib},
        },
    );

    defer testing.allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "lg2 zxcir generic library runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    try std.testing.expectEqual(@as(u64, 12), try gen.executeIn(arena.allocator(), 10));
        \\}
    ;

    try runGeneratedRunner(testing.allocator, code, runner);
}

test "LG-3: cross-package .zxcir dedup shares one symbol per concrete type" {
    const lib_index_zx =
        \\export { default as empty } from "./empty"
        \\export { default as pushBack } from "./push_back"
        \\
        \\export type { LinkNode, LinkedList, Order } from "./model"
        \\
    ;

    var lib_analysis = try compiler.project.analyze(
        testing.allocator,
        &.{
            .{ .path = "index.zx", .source = lib_index_zx },
            .{ .path = "model.zx", .source = ll_model_zx },
            .{ .path = "empty.zx", .source = ll_empty_zx },
            .{ .path = "push_back.zx", .source = ll_push_back_zx },
        },
        .{
            .entry = "index.zx",
            .root_dir = "/library",
            .preserve_generic_templates = true,
        },
    );

    defer lib_analysis.deinit();

    if (lib_analysis.value == .diagnostic) {
        std.debug.print(
            "unexpected library analyze diagnostic ({s}): {s}\n",
            .{ @tagName(lib_analysis.value.diagnostic.code), lib_analysis.value.diagnostic.message },
        );
    }

    try testing.expect(lib_analysis.value == .ir);

    var linked = try compiler.library.link(
        testing.allocator,
        &.{.{ .name = ".", .analysis = &lib_analysis }},
    );

    defer linked.deinit();

    const encoded = try compiler.library.codec.encode(testing.allocator, &linked);

    defer testing.allocator.free(encoded);

    var decoded = try compiler.library.codec.decode(testing.allocator, encoded);

    defer decoded.deinit();

    const compiled_lib: compiler.project.compiled.Library = .{
        .instance = "ll@1",
        .artifact = "ll.zxcir",
        .program = decoded.program,
        .exports = decoded.exports,
        .nominal_types = decoded.nominal_types,
        .store_initializers = decoded.store_initializers,
    };

    const packages = [_]compiler.project.Package{
        .{
            .specifier = "ll",
            .compiled = .{ .instance = "ll@1", .artifact = "ll.zxcir", .name = "." },
        },
    };

    const use_a_zx =
        \\import { empty, pushBack } from "ll"
        \\
        \\import type { LinkedList, Order } from "ll"
        \\
        \\export type Input = Order
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const list_init: LinkedList<Order> = empty()
        \\
        \\    mut list = list_init
        \\
        \\    const idx_a = pushBack(mut list, in)
        \\
        \\    return list.count
        \\}
        \\
    ;

    const use_b_zx =
        \\import { empty, pushBack } from "ll"
        \\
        \\import type { LinkedList, Order } from "ll"
        \\
        \\export type Input = Order
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const orders_init: LinkedList<Order> = empty()
        \\
        \\    mut orders = orders_init
        \\
        \\    const nums_init: LinkedList<u64> = empty()
        \\
        \\    mut nums = nums_init
        \\
        \\    const ord_idx = pushBack(mut orders, in)
        \\    const num_idx = pushBack(mut nums, in.amount)
        \\
        \\    return orders.count + nums.count
        \\}
        \\
    ;

    const main_zx =
        \\import useA from "./pkg_a/use_a"
        \\import useB from "./pkg_b/use_b"
        \\
        \\import type { Order } from "ll"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const order: Order = { id: 1, amount: in }
        \\
        \\    return useA(order) + useB(order)
        \\}
        \\
    ;

    var result = try compiler.analyzeProject(
        testing.allocator,
        &.{
            .{ .path = "pkg_a/use_a.zx", .source = use_a_zx },
            .{ .path = "pkg_b/use_b.zx", .source = use_b_zx },
            .{ .path = "main.zx", .source = main_zx },
        },
        .{
            .entry = "main.zx",
            .root_dir = "/project",
            .packages = &packages,
            .compiled_libraries = &.{compiled_lib},
        },
    );

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected analyze diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );

        return error.TestUnexpectedDiagnostic;
    }

    if (try compiler.validateIr(testing.allocator, result.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("invalid IR ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    try expectNoReachableTypeParam(testing.allocator, result.value.ir);

    var push_back_count: usize = 0;

    for (result.value.ir.functions.files) |file| {
        const is_push_back = std.mem.indexOf(u8, file, "push_back.zx") != null;
        const is_helper = std.mem.indexOf(u8, file, "#allocSlot") != null;

        if (is_push_back and !is_helper) {
            push_back_count += 1;
        }
    }

    if (push_back_count != 2) {
        std.debug.print("expected 2 monomorphized cross-package pushBack clones, got {d}:\n", .{push_back_count});

        for (result.value.ir.functions.files) |file| {
            if (std.mem.indexOf(u8, file, "push_back.zx") != null) {
                std.debug.print("  fn file: {s}\n", .{file});
            }
        }
    }

    try testing.expectEqual(@as(usize, 2), push_back_count);
}

test "LG-2: RX Call invokes generic ZX functions including 0-arg reverse inference" {
    const wrap_zx =
        \\import type { Box } from "./model"
        \\
        \\export default function wrap<T>(x: T): Box<T> {
        \\    return { value: x }
        \\}
        \\
    ;

    const make_pair_zx =
        \\import type { Pair } from "./model"
        \\
        \\export default function makePair<A, B>(a: A, b: B): Pair<A, B> {
        \\    return { first: a, second: b }
        \\}
        \\
    ;

    const empty_box_zx =
        \\import type { OptBox } from "./model"
        \\
        \\export default function emptyBox<T>(): OptBox<T> {
        \\    return { value: null }
        \\}
        \\
    ;

    const rx_src =
        \\<Module>
        \\    <Type from="model" as="Model" />
        \\
        \\    <Args
        \\        in={u64}
        \\        out={{
        \\            wrapped: Model.Box<u64>,
        \\            pair: Model.Pair<u64, string>,
        \\            empty: Model.OptBox<u64>
        \\        }}
        \\    />
        \\
        \\    <Call fn="./wrap" in={$in} />
        \\    <Call fn="./make_pair" in={[$in, "tag"]} />
        \\    <Call fn="./empty_box" />
        \\
        \\    <Return
        \\        value={{
        \\            wrapped: $ctx.wrap,
        \\            pair: $ctx.make_pair,
        \\            empty: $ctx.empty_box
        \\        }}
        \\    />
        \\</Module>
    ;

    const code = try compileRxProjectZig(
        testing.allocator,
        rx_src,
        &.{
            .{ .path = "model.zx", .source = ll_model_zx },
            .{ .path = "wrap.zx", .source = wrap_zx },
            .{ .path = "make_pair.zx", .source = make_pair_zx },
            .{ .path = "empty_box.zx", .source = empty_box_zx },
        },
    );

    defer testing.allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "lg2 rx generic calls runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeValue(arena.allocator(), 77);
        \\    try std.testing.expectEqual(@as(u64, 77), out.wrapped.value);
        \\    try std.testing.expectEqual(@as(u64, 77), out.pair.first);
        \\    try std.testing.expectEqualStrings("tag", out.pair.second);
        \\    try std.testing.expectEqual(@as(?u64, null), out.empty.value);
        \\}
    ;

    try runGeneratedRunner(testing.allocator, code, runner);
}

test "LG-2: bare T ops, unused param, uninferrable call, unhashable key, owned ref, and depth limit" {
    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export default function bad<T>(x: T): u64 {
            \\    return x.foo
            \\}
            ,
        },
    }, .{ .entry = "main.zx" }, "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export default function bad<T>(x: T): T {
            \\    return x + 1
            \\}
            ,
        },
    }, .{ .entry = "main.zx" }, "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export default function bad<T>(x: T, y: T): bool {
            \\    return x < y
            \\}
            ,
        },
    }, .{ .entry = "main.zx" }, "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export default function bad<T>(x: T, y: T): bool {
            \\    return x == y
            \\}
            ,
        },
    }, .{ .entry = "main.zx" }, "");

    try expectAnalyzeFailure(&.{
        .{
            .path = "main.zx",
            .source =
            \\export default function bad<T, U>(x: T): T {
            \\    return x
            \\}
            ,
        },
    }, .{ .entry = "main.zx" }, "unused-type-param");

    try expectAnalyzeFailure(
        &(ll_sources ++ [_]Source{
            .{
                .path = "main.zx",
                .source =
                \\import { empty } from "./linked_list"
                \\
                \\export type Input = void
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const x = empty()
                \\
                \\    return x.count
                \\}
                ,
            },
        }),
        .{ .entry = "main.zx" },
        "cannot infer type parameter 'T' in call to 'empty'",
    );

    try expectAnalyzeFailure(&.{
        .{
            .path = "make_map.zx",
            .source =
            \\export default function makeMap<K, V>(k: K, v: V): Map<K, V> {
            \\    return #{ k: v }
            \\}
            ,
        },
        .{
            .path = "main.zx",
            .source =
            \\import makeMap from "./make_map"
            \\
            \\export type BadKey = { m: Map<u64, u64> }
            \\
            \\export type Input = void
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const k: BadKey = { m: Map.empty() }
            \\    const m = makeMap(k, 1)
            \\
            \\    return m.size
            \\}
            ,
        },
    }, .{ .entry = "main.zx" }, "hashable");

    const host_d_zx =
        \\export declare ref Handle {
        \\    ownership: owned,
        \\    dispose: close,
        \\    sync: false
        \\}
        \\
        \\export declare function open(id: u64): Handle
        \\
        \\export declare function close(h: Handle): void
        \\
    ;

    const native_ifaces = [_]compiler.project.NativeInterface{
        .{
            .specifier = "zig:host",
            .path = "host.d.zx",
            .source = host_d_zx,
            .module = "host",
        },
    };

    {
        const tagged_model_zx =
            \\export type TaggedBox<T> = { value: T, tag: u64 }
            \\
        ;

        const read_tag_zx =
            \\import type { TaggedBox } from "./tagged_model"
            \\
            \\export default function readTag<T>(box: TaggedBox<T>): u64 {
            \\    return box.tag
            \\}
            \\
        ;

        const main_zx =
            \\import host from "zig:host"
            \\
            \\import readTag from "./read_tag"
            \\
            \\import type { Handle } from "zig:host"
            \\import type { TaggedBox } from "./tagged_model"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const b: TaggedBox<Handle> = { value: host.open(in), tag: in }
            \\
            \\    return readTag(b)
            \\}
            \\
        ;

        var ok = try compiler.analyzeProject(
            testing.allocator,
            &.{
                .{ .path = "tagged_model.zx", .source = tagged_model_zx },
                .{ .path = "read_tag.zx", .source = read_tag_zx },
                .{ .path = "main.zx", .source = main_zx },
            },
            .{ .entry = "main.zx", .native_interfaces = &native_ifaces },
        );

        defer ok.deinit();

        if (ok.value == .diagnostic) {
            std.debug.print(
                "unexpected owned ref generic diagnostic ({s}): {s}\n",
                .{ @tagName(ok.value.diagnostic.code), ok.value.diagnostic.message },
            );

            return error.TestUnexpectedDiagnostic;
        }

        try testing.expect(ok.value == .ir);

        if (try compiler.validateIr(testing.allocator, ok.value.ir)) |issue| {
            defer issue.deinit();
            std.debug.print("invalid IR ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestInvalidIr;
        }

        var bundle = try compiler.zig.emitModules(testing.allocator, &ok);

        defer bundle.deinit();

        var saw_defer = std.mem.indexOf(u8, bundle.entry.source, "defer") != null;
        var saw_close = std.mem.indexOf(u8, bundle.entry.source, "close") != null;

        for (bundle.modules) |mod| {
            if (std.mem.indexOf(u8, mod.source, "defer") != null) saw_defer = true;
            if (std.mem.indexOf(u8, mod.source, "close") != null) saw_close = true;
        }

        try testing.expect(saw_defer);
        try testing.expect(saw_close);

        const zcode = try testing.allocator.allocSentinel(u8, bundle.entry.source.len, 0);

        defer testing.allocator.free(zcode);
        @memcpy(zcode, bundle.entry.source);

        var ast = try std.zig.Ast.parse(testing.allocator, zcode, .{ .mode = .zig });

        defer ast.deinit(testing.allocator);

        if (ast.errors.len != 0) {
            std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

            return error.TestInvalidEmittedZig;
        }
    }

    try expectAnalyzeFailureAny(
        &.{
            .{
                .path = "dup.zx",
                .source =
                \\export default function dup<T>(x: T): T {
                \\    return copy(x)
                \\}
                ,
            },
            .{
                .path = "main.zx",
                .source =
                \\import host from "zig:host"
                \\
                \\import dup from "./dup"
                \\
                \\export type Input = u64
                \\
                \\export type Output = void
                \\
                \\export default function (in: Input): Output {
                \\    const h = host.open(in)
                \\    const h2 = dup(h)
                \\
                \\    host.close(h)
                \\    host.close(h2)
                \\}
                ,
            },
        },
        .{ .entry = "main.zx", .native_interfaces = &native_ifaces },
        &.{ "affine", "owned ref" },
    );

    try expectAnalyzeFailureAny(
        &.{
            .{
                .path = "dup.zx",
                .source =
                \\export default function dup<T>(x: T): T {
                \\    return copy(x)
                \\}
                ,
            },
            .{
                .path = "main.zx",
                .source =
                \\import dup from "./dup"
                \\
                \\export type Box<T> = { value: T }
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const atom: Atomic<u64> = Atomic.init(in)
                \\    const box: Box<Atomic<u64>> = { value: atom }
                \\    const dup_box = dup(box)
                \\
                \\    return dup_box.value.load(MemoryOrder.Acquire)
                \\}
                ,
            },
        },
        .{ .entry = "main.zx" },
        &.{ "affine", "Atomic", "cannot be copied", "copy" },
    );

    try expectAnalyzeFailureAny(
        &.{
            .{
                .path = "dup.zx",
                .source =
                \\export default function dup<T>(x: T): T {
                \\    return copy(x)
                \\}
                ,
            },
            .{
                .path = "main.zx",
                .source =
                \\import dup from "./dup"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const task = async (in + 1)
                \\
                \\    return await dup(task)
                \\}
                ,
            },
        },
        .{ .entry = "main.zx" },
        &.{ "affine", "Task", "cannot be copied", "copy" },
    );

    try expectAnalyzeFailureAny(
        &.{
            .{
                .path = "bad.zx",
                .source =
                \\export default function bad<T>(x: T): u64 {
                \\    return bad([x])
                \\}
                ,
            },
            .{
                .path = "main.zx",
                .source =
                \\import bad from "./bad"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    return bad(in)
                \\}
                ,
            },
        },
        .{ .entry = "main.zx" },
        &.{ "16", "nesting" },
    );
}

test "DX-109 and DX-124: generic return values in direct equality and unannotated null ternary" {
    const box_model_zx =
        \\export type Box<V> = { items: V[] }
        \\
    ;

    const get_val_zx =
        \\import type { Box } from "./model"
        \\
        \\export default function getVal<V>(b: Box<V>, idx: u64): V {
        \\    return b.items[idx]
        \\}
        \\
    ;

    const get_opt_zx =
        \\import type { Box } from "./model"
        \\
        \\export default function getOpt<V>(b: Box<V>, idx: u64): V? {
        \\    return idx < b.items.length ? b.items[idx] : null
        \\}
        \\
    ;

    const box_index_zx =
        \\export { default as getOpt } from "./get_opt"
        \\export { default as getVal } from "./get_val"
        \\
        \\export type { Box } from "./model"
        \\
    ;

    const main_zx =
        \\import { getOpt, getVal } from "./box"
        \\
        \\import type { Box } from "./box"
        \\
        \\export type Input = bool
        \\
        \\export type Output = {
        \\    val_eq_lit: bool,
        \\    lit_eq_val: bool,
        \\    opt_eq_lit: bool,
        \\    lit_eq_opt: bool,
        \\    opt_eq_ref: bool,
        \\    ref_eq_opt: bool,
        \\    opt_eq_null: bool,
        \\    null_eq_opt: bool,
        \\    null_left?: u64,
        \\    null_right?: u64,
        \\    local_opt_eq: bool,
        \\    local_null_left?: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const b: Box<u64> = { items: [11, 22] }
        \\    const ref: u64[] = [11, 22]
        \\    const flag = in
        \\
        \\    const a = flag ? null : getOpt(b, 0)
        \\    const c = flag ? getOpt(b, 0) : null
        \\    const d = flag ? null : localOpt(11)
        \\
        \\    return {
        \\        val_eq_lit: getVal(b, 0) == 11,
        \\        lit_eq_val: 11 == getVal(b, 0),
        \\        opt_eq_lit: getOpt(b, 0) == 11,
        \\        lit_eq_opt: 11 == getOpt(b, 0),
        \\        opt_eq_ref: getOpt(b, 0) == ref[0],
        \\        ref_eq_opt: ref[0] == getOpt(b, 0),
        \\        opt_eq_null: getOpt(b, 9) == null,
        \\        null_eq_opt: null == getOpt(b, 9),
        \\        null_left: a,
        \\        null_right: c,
        \\        local_opt_eq: localOpt(11) == 11,
        \\        local_null_left: d
        \\    }
        \\}
        \\
        \\function localOpt<T>(x: T): T? {
        \\    return x
        \\}
        \\
    ;

    const code = try compileProjectVerifiedZig(
        testing.allocator,
        &.{
            .{ .path = "box/index.zx", .source = box_index_zx },
            .{ .path = "box/model.zx", .source = box_model_zx },
            .{ .path = "box/get_val.zx", .source = get_val_zx },
            .{ .path = "box/get_opt.zx", .source = get_opt_zx },
            .{ .path = "main.zx", .source = main_zx },
        },
        .{ .entry = "main.zx" },
    );

    defer testing.allocator.free(code);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "dx109 dx124 runtime" {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\    const out_true = try gen.executeIn(arena.allocator(), true);
        \\    try std.testing.expect(out_true.val_eq_lit);
        \\    try std.testing.expect(out_true.lit_eq_val);
        \\    try std.testing.expect(out_true.opt_eq_lit);
        \\    try std.testing.expect(out_true.lit_eq_opt);
        \\    try std.testing.expect(out_true.opt_eq_ref);
        \\    try std.testing.expect(out_true.ref_eq_opt);
        \\    try std.testing.expect(out_true.opt_eq_null);
        \\    try std.testing.expect(out_true.null_eq_opt);
        \\    try std.testing.expectEqual(@as(?u64, null), out_true.null_left);
        \\    try std.testing.expectEqual(@as(?u64, 11), out_true.null_right);
        \\    try std.testing.expect(out_true.local_opt_eq);
        \\    try std.testing.expectEqual(@as(?u64, null), out_true.local_null_left);
        \\
        \\    const out_false = try gen.executeIn(arena.allocator(), false);
        \\    try std.testing.expectEqual(@as(?u64, 11), out_false.null_left);
        \\    try std.testing.expectEqual(@as(?u64, null), out_false.null_right);
        \\    try std.testing.expectEqual(@as(?u64, 11), out_false.local_null_left);
        \\}
    ;

    try runGeneratedRunner(testing.allocator, code, runner);

    try expectAnalyzeFailure(
        &.{
            .{
                .path = "main.zx",
                .source =
                \\export type Input = u64
                \\
                \\export type Output = u64?
                \\
                \\export default function (in: Input): Output {
                \\    const bad = in > 0 ? null : 42
                \\
                \\    return bad
                \\}
                \\
                ,
            },
        },
        .{ .entry = "main.zx" },
        "null requires an optional type context",
    );

    try expectAnalyzeFailure(
        &.{
            .{
                .path = "main.zx",
                .source =
                \\export type Input = u64
                \\
                \\export type Output = bool
                \\
                \\export default function (in: Input): Output {
                \\    const bad2 = null == 42
                \\
                \\    return bad2
                \\}
                \\
                ,
            },
        },
        .{ .entry = "main.zx" },
        "null requires an optional type context",
    );
}
