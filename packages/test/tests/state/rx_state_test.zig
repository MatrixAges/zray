const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

const model_zx =
    \\export type Item = {
    \\    id: u64,
    \\    price: u64
    \\}
    \\
;

const cart_state_zx =
    \\import { createState } from "std:state"
    \\import type { Item } from "./model"
    \\
    \\export type Cart = {
    \\    items: Item[],
    \\    revision: u64
    \\}
    \\
    \\const initial: Cart = {
    \\    items: [],
    \\    revision: 42
    \\}
    \\
    \\export default createState({
    \\    name: "cart",
    \\    initialState: initial
    \\})
    \\
;

const metrics_state_zx =
    \\import { createState } from "std:state"
    \\
    \\export type Counter = {
    \\    value: u64
    \\}
    \\
    \\export type Audit = {
    \\    writes: u64
    \\}
    \\
    \\export const counter = createState<Counter>({
    \\    name: "counter",
    \\    initialState: { value: 10 }
    \\})
    \\
    \\export const audit = createState<Audit>({
    \\    name: "audit",
    \\    initialState: { writes: 3 }
    \\})
    \\
;

const read_zx =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in + 1
    \\}
    \\
;

const add_pair_zx =
    \\export type Input = {
    \\    left: u64,
    \\    right: u64
    \\}
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in.left + in.right
    \\}
    \\
;

const legacy_store_rx =
    \\<Store name="legacy" version={1}>
    \\    <Object name="counter">
    \\        <Field name="value" type={u64} value={5} />
    \\    </Object>
    \\</Store>
    \\
;

test "RX State tag resolves .state.zx with import type dependency and reads $state.<alias>.<field>" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <State from="cart" as="cart" />
        \\    <Call fn="read" in={$state.cart.revision} />
        \\    <If on={$ctx.read > 0}>
        \\        <Return value={$ctx.read} />
        \\        <Else>
        \\            <Return value={0} />
        \\        </Else>
        \\    </If>
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "model.zx", .source = model_zx },
            .{ .path = "cart.state.zx", .source = cart_state_zx },
            .{ .path = "read.zx", .source = read_zx },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected RX State diagnostic ({s}): {s}\n",
            .{ result.value.diagnostic.code, result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    try std.testing.expectEqual(@as(usize, 1), contract.program.stores.count());
    try std.testing.expectEqualStrings("$store.cart.state.zx:cart", contract.program.stores.paths[0]);
    try std.testing.expectEqual(@as(usize, 1), contract.store_definitions.len);
    try std.testing.expect(try compiler.validateIr(allocator, contract.program) == null);

    const initializers = try rx_analysis.store.collectInitializers(allocator, contract.store_definitions, &contract.program, &.{});

    defer allocator.free(initializers);

    try std.testing.expectEqual(@as(usize, 1), initializers.len);
    try std.testing.expectEqualStrings("$store.cart.state.zx:cart", initializers[0].identity);
}

test "RX State supports default alias omission and normalized path sharing across aliases" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <State from="cart" />
        \\    <State from="./cart.state" as="second" />
        \\    <State from="./cart.state.zx" as="third" />
        \\    <Call fn="add_pair" in={{ left: $state.cart.revision, right: $state.second.revision + $state.third.revision }} />
        \\    <Return value={$ctx.add_pair} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "model.zx", .source = model_zx },
            .{ .path = "cart.state.zx", .source = cart_state_zx },
            .{ .path = "add_pair.zx", .source = add_pair_zx },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected alias sharing diagnostic ({s}): {s}\n",
            .{ result.value.diagnostic.code, result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .contract);
    try std.testing.expectEqual(@as(usize, 1), result.value.contract.program.stores.count());
    try std.testing.expect(try compiler.validateIr(allocator, result.value.contract.program) == null);
}

test "RX State binds multi-slice named exports as $state.<alias>.<slice> and coexists with legacy Store" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <State from="metrics" as="m" />
        \\    <Store from="legacy" as="old" />
        \\    <Call fn="add_pair" in={{ left: $state.m.counter.value + $state.m.audit.writes, right: $store.old.counter.value }} />
        \\    <Return value={$ctx.add_pair} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    var parsed_store = try rx.parseXml(allocator, legacy_store_rx);

    defer parsed_store.deinit();

    try std.testing.expect(parsed_main.value == .node and parsed_store.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .stores = &.{.{ .path = "legacy.store.rx", .node = parsed_store.value.node }},
        .sources = &.{
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{ .path = "add_pair.zx", .source = add_pair_zx },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected multi-slice RX diagnostic ({s}): {s}\n",
            .{ result.value.diagnostic.code, result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .contract);
    try std.testing.expectEqual(@as(usize, 3), result.value.contract.program.stores.count());
    try std.testing.expect(try compiler.validateIr(allocator, result.value.contract.program) == null);

    const emitted = try compiler.zig.emit(allocator, result.value.contract.program);

    defer allocator.free(emitted);

    try std.testing.expect(emitted.len > 0);
}

test "RX State diagnostics reject missing definitions and duplicate aliases" {
    const allocator = std.testing.allocator;

    const cases = [_]struct { xml: []const u8, code: []const u8 }{
        .{
            .xml = "<Module><State from='missing' as='m' /><Return value={0} /></Module>",
            .code = "capability",
        },
        .{
            .xml = "<Module><State from='cart' as='dup' /><State from='./cart.state' as='dup' /><Return value={0} /></Module>",
            .code = "context",
        },
    };

    for (cases) |case| {
        var parsed = try rx.parseXml(allocator, case.xml);

        defer parsed.deinit();

        try std.testing.expect(parsed.value == .node);

        var res = try rx_analysis.project.infer(allocator, .{
            .entry = "main.rx",
            .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
            .sources = &.{
                .{ .path = "model.zx", .source = model_zx },
                .{ .path = "cart.state.zx", .source = cart_state_zx },
            },
        });

        defer res.deinit();

        try std.testing.expect(res.value == .diagnostic);
        try std.testing.expectEqualStrings(case.code, res.value.diagnostic.code);
    }
}
