const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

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
    \\export enum Status {
    \\    Idle,
    \\    Active
    \\}
    \\
    \\export type Cart = {
    \\    items: Item[],
    \\    coupon?: string,
    \\    status: Status,
    \\    revision: u64
    \\}
    \\
    \\const initial: Cart = {
    \\    items: [],
    \\    status: Status.Idle,
    \\    revision: 0
    \\}
    \\
    \\export default createState({
    \\    name: "cart",
    \\    initialState: initial,
    \\    reducers: {
    \\        added: (state, item: Item) => {
    \\            const [items, _] = state.items.push(item)
    \\            state.items = items
    \\            state.revision += 1
    \\        },
    \\        reset: state => {
    \\            state.items = []
    \\            state.coupon = null
    \\        }
    \\    }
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

const legacy_store_rx =
    \\<Store name="legacy" version={1}>
    \\    <Object name="counter">
    \\        <Field name="value" type={u64} value={5} />
    \\    </Object>
    \\</Store>
    \\
;

fn compileAndValidate(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
    stores: []const rx.ModuleSource,
) ![]u8 {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .stores = stores,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected hook diagnostic ({s} at {s}:{d}:{d}): {s}\n",
            .{ result.value.diagnostic.code, result.value.diagnostic.path, result.value.diagnostic.location.line, result.value.diagnostic.location.column, result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        std.debug.print("validateIr failure ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.InvalidIr;
    }

    const bundle = try compiler.zig.emitBundle(allocator, contract.program);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);

    return try allocator.dupe(u8, bundle.source);
}

fn expectDiagnostic(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
    stores: []const rx.ModuleSource,
    expected_code: []const u8,
    expected_substr: ?[]const u8,
) !void {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .stores = stores,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic '{s}' for {s}, but succeeded\n", .{ expected_code, main_rx });

        return error.TestExpectedDiagnostic;
    }

    try std.testing.expectEqualStrings(expected_code, result.value.diagnostic.code);

    if (expected_substr) |sub| {
        try std.testing.expect(std.mem.indexOf(u8, result.value.diagnostic.message, sub) != null);
    }
}

test "ZX useState basic read + draft block updater lowers without Iteration and emits Zig" {
    const allocator = std.testing.allocator;

    const handler_zx =
        \\import { useState } from "std:state"
        \\
        \\import cart from "./cart.state"
        \\
        \\import type { Item } from "./model"
        \\
        \\export type Input = { item: Item, bonus: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [snap, set_cart] = useState(cart)
        \\
        \\    const delta = in.bonus * 2
        \\
        \\    set_cart(draft => {
        \\        draft.items = draft.items.push(in.item).value
        \\        draft.revision += 1 + delta
        \\    })
        \\
        \\    return snap.revision
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="cart" as="basket" />
        \\    <Call fn="handler" in={$in} />
        \\    <Return value={$ctx.handler} />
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
            .{ .path = "handler.zx", .source = handler_zx },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("unexpected diagnostic ({s} at {s}:{d}:{d}): {s}\n", .{ result.value.diagnostic.code, result.value.diagnostic.path, result.value.diagnostic.location.line, result.value.diagnostic.location.column, result.value.diagnostic.message });
    }

    try std.testing.expect(result.value == .contract);

    const prog = result.value.contract.program;

    try std.testing.expectEqual(@as(usize, 1), prog.stores.count());
    try std.testing.expect(prog.stores.readable[0]);
    try std.testing.expect(prog.stores.writable[0]);
    try std.testing.expect(try compiler.validateIr(allocator, prog) == null);

    // Ensure handler lowered loop-free (no ExpressionKind.Iteration inside handler function).
    for (prog.functions.expressions) |expr_tbl| {
        for (expr_tbl.kinds) |ek| {
            try std.testing.expect(ek != .Iteration);
        }
    }

    const bundle = try compiler.zig.emitBundle(allocator, prog);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);
}

test "ZX useState supports lens updates, expression lambda, sequential/conditional writes, and aliased useState" {
    const allocator = std.testing.allocator;

    const handler_zx =
        \\import { useState as useSlice } from "std:state"
        \\
        \\import cart from "./cart.state"
        \\
        \\import type { Cart, Status } from "./cart.state"
        \\
        \\export type Input = { coupon?: string }
        \\
        \\export type Output = { coupon?: string, revision: u64, status: Status }
        \\
        \\export default function (in: Input): Output {
        \\    const [snap, set_cart] = useSlice(cart)
        \\    const [coupon, set_coupon] = useSlice(cart.coupon)
        \\
        \\    set_cart(prev => ({ ...prev, revision: prev.revision + 1 }))
        \\
        \\    if (in.coupon.is_not_null) {
        \\        set_coupon(in.coupon)
        \\    }
        \\
        \\    set_coupon(prev => prev ?? "DEFAULT")
        \\
        \\    set_cart(d => {
        \\        d.revision += 10
        \\    })
        \\
        \\    return { coupon, revision: snap.revision, status: snap.status }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="cart" as="cart" />
        \\    <Dispatch action="cart.reset" />
        \\    <Call fn="handler" in={$in} />
        \\    <Return value={$ctx.handler} />
        \\</Module>
    ;

    const zig = try compileAndValidate(allocator, main_rx, &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{ .path = "handler.zx", .source = handler_zx },
    }, &.{});

    defer allocator.free(zig);
}

test "ZX useState supports read-only hooks inside Parallel and write-only replacement" {
    const allocator = std.testing.allocator;

    const readonly_zx =
        \\import { useState } from "std:state"
        \\
        \\import cart from "./cart.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [snap, _] = useState(cart)
        \\
        \\    return snap.revision + in
        \\}
        \\
    ;

    const unused_setter_zx =
        \\import { useState } from "std:state"
        \\
        \\import { audit, counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\    const [a] = useState(audit)
        \\
        \\    return c.value + a.writes + in
        \\}
        \\
    ;

    const write_only_zx =
        \\import { useState } from "std:state"
        \\
        \\import { counter } from "./metrics.state"
        \\
        \\import type { Counter } from "./metrics.state"
        \\
        \\export type Input = Counter
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    const [_, set_counter] = useState(counter)
        \\
        \\    set_counter(in)
        \\}
        \\
    ;

    const main_parallel_rx =
        \\<Module>
        \\    <State from="cart" as="c" />
        \\    <State from="metrics" as="m" />
        \\    <Parallel>
        \\        <Call fn="readonly" in={0} />
        \\        <Call fn="unused_setter" in={0} />
        \\    </Parallel>
        \\    <Return value={$ctx.readonly + $ctx.unused_setter} />
        \\</Module>
    ;

    const zig1 = try compileAndValidate(allocator, main_parallel_rx, &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "readonly.zx", .source = readonly_zx },
        .{ .path = "unused_setter.zx", .source = unused_setter_zx },
    }, &.{});

    defer allocator.free(zig1);

    const write_rx =
        \\<Module>
        \\    <State from="metrics" as="m" />
        \\    <Call fn="write_only" in={{ value: 99 }} />
        \\    <Return value={0} />
        \\</Module>
    ;

    var parsed_wr = try rx.parseXml(allocator, write_rx);

    defer parsed_wr.deinit();

    var res_wr = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_wr.value.node }},
        .sources = &.{
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{ .path = "write_only.zx", .source = write_only_zx },
        },
    });

    defer res_wr.deinit();

    try std.testing.expect(res_wr.value == .contract);
    try std.testing.expectEqual(@as(usize, 1), res_wr.value.contract.program.stores.count());
    try std.testing.expect(!res_wr.value.contract.program.stores.readable[0]);
    try std.testing.expect(res_wr.value.contract.program.stores.writable[0]);
    try std.testing.expect(try compiler.validateIr(allocator, res_wr.value.contract.program) == null);
}

test "ZX useState supports multi-slice atomic writes including conditional drafts and rejects unauthorized second slice" {
    const allocator = std.testing.allocator;

    const multi_read_single_write_zx =
        \\import { useState } from "std:state"
        \\
        \\import { audit, counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\    const [a] = useState(audit)
        \\
        \\    set_c(d => {
        \\        d.value += a.writes + in
        \\    })
        \\
        \\    return c.value
        \\}
        \\
    ;

    const ok_rx =
        \\<Module>
        \\    <State from="metrics" as="m" />
        \\    <Call fn="ok" in={0} />
        \\    <Return value={$ctx.ok} />
        \\</Module>
    ;

    const zig = try compileAndValidate(allocator, ok_rx, &.{
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "ok.zx", .source = multi_read_single_write_zx },
    }, &.{});

    defer allocator.free(zig);

    const multi_write_zx =
        \\import { useState } from "std:state"
        \\
        \\import { audit, counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\    const [a, set_a] = useState(audit)
        \\
        \\    set_c(d => {
        \\        d.value = c.value + in
        \\    })
        \\
        \\    set_a(d => {
        \\        d.writes = a.writes + 1
        \\    })
        \\
        \\    set_c(d => {
        \\        d.value += 1
        \\    })
        \\
        \\    return c.value + a.writes
        \\}
        \\
    ;

    const multi_rx =
        \\<Module>
        \\    <State from="metrics" as="m" />
        \\    <Call fn="multi" in={1} />
        \\    <Return value={$ctx.multi} />
        \\</Module>
    ;

    const multi_zig = try compileAndValidate(allocator, multi_rx, &.{
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "multi.zx", .source = multi_write_zx },
    }, &.{});

    defer allocator.free(multi_zig);

    const cond_multi_write_zx =
        \\import { useState } from "std:state"
        \\
        \\import { audit, counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\    const [a, set_a] = useState(audit)
        \\
        \\    if (in > 0) {
        \\        set_c(d => {
        \\            d.value += in
        \\        })
        \\
        \\        set_a(d => {
        \\            d.writes += 1
        \\        })
        \\    }
        \\
        \\    set_c(d => {
        \\        d.value += 2
        \\    })
        \\
        \\    return c.value + a.writes
        \\}
        \\
    ;

    const cond_zig = try compileAndValidate(allocator, multi_rx, &.{
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "multi.zx", .source = cond_multi_write_zx },
    }, &.{});

    defer allocator.free(cond_zig);

    const extra_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Extra = { value: u64 }
        \\
        \\export const extra = createState<Extra>({
        \\    name: "extra",
        \\    initialState: { value: 1 }
        \\})
        \\
    ;

    const unauth_multi_zx =
        \\import { useState } from "std:state"
        \\
        \\import { extra } from "./extra.state"
        \\import { counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\    const [e, set_e] = useState(extra)
        \\
        \\    set_c({ value: c.value + in })
        \\    set_e({ value: e.value + 1 })
        \\
        \\    return c.value
        \\}
        \\
    ;

    try expectDiagnostic(allocator, multi_rx, &.{
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "extra.state.zx", .source = extra_state_zx },
        .{ .path = "multi.zx", .source = unauth_multi_zx },
    }, &.{}, "capability", "not declared by <State>");
}

test "ZX useState diagnostics enforce RX State capability, Hooks rules, and Parallel ban" {
    const allocator = std.testing.allocator;

    const valid_writer_zx =
        \\import { useState } from "std:state"
        \\
        \\import cart from "./cart.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [snap, set_cart] = useState(cart)
        \\
        \\    set_cart(d => {
        \\        d.revision += 1 + in
        \\    })
        \\
        \\    return snap.revision
        \\}
        \\
    ;

    // 1. Missing <State> in RX module
    try expectDiagnostic(allocator, "<Module><Call fn='w' in={0} /><Return value={$ctx.w} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{ .path = "w.zx", .source = valid_writer_zx },
    }, &.{}, "capability", "not declared by <State>");

    // 2. Conflicting same-slice writable useState inside <Parallel>
    try expectDiagnostic(allocator, "<Module><State from='cart' as='c' /><Parallel><Task name='a' out={$ctx.w}><Call fn='w' in={0} /></Task><Task name='b' out={$ctx.w}><Call fn='w' in={1} /></Task></Parallel><Return value={$ctx.task.a + $ctx.task.b} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{ .path = "w.zx", .source = valid_writer_zx },
    }, &.{}, "contract", "concurrently write the same State root slice");

    // 3. Legacy Store instead of <State>
    var parsed_legacy = try rx.parseXml(allocator, legacy_store_rx);

    defer parsed_legacy.deinit();

    try expectDiagnostic(allocator, "<Module><State from='cart' /><Call fn='w' in={0} /><Return value={$ctx.w} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{ .path = "w.zx", .source = valid_writer_zx },
    }, &.{.{ .path = "legacy.store.rx", .node = parsed_legacy.value.node }}, "module", ".store.rx has been removed");

    // 4. Conditional useState inside if
    try expectDiagnostic(allocator, "<Module><State from='cart' /><Call fn='bad' in={true} /><Return value={$ctx.bad} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\import cart from "./cart.state"
            \\
            \\export type Input = bool
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    if (in) {
            \\        const [snap] = useState(cart)
            \\
            \\        return snap.revision
            \\    }
            \\
            \\    return 0
            \\}
            ,
        },
    }, &.{}, "contract", null);

    // 5. Escaped setter value
    try expectDiagnostic(allocator, "<Module><State from='cart' /><Call fn='bad' in={0} /><Return value={$ctx.bad} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\import cart from "./cart.state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [snap, set_cart] = useState(cart)
            \\
            \\    const f = set_cart
            \\
            \\    return snap.revision + in
            \\}
            ,
        },
    }, &.{}, "contract", null);

    // 6. Setter called inside lambda
    try expectDiagnostic(allocator, "<Module><State from='cart' /><Call fn='bad' in={0} /><Return value={0} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\import cart from "./cart.state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [_, set_cart] = useState(cart)
            \\
            \\    const xs = [in].map(n => {
            \\        set_cart(d => {
            \\            d.revision += n
            \\        })
            \\
            \\        return n
            \\    })
            \\
            \\    return xs[0]
            \\}
            ,
        },
    }, &.{}, "capability", null);

    // 7. Bare slice identifier used directly as value
    try expectDiagnostic(allocator, "<Module><State from='cart' /><Call fn='bad' in={0} /><Return value={$ctx.bad} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{
            .path = "bad.zx",
            .source =
            \\import cart from "./cart.state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return cart.revision + in
            \\}
            ,
        },
    }, &.{}, "contract", null);

    // 8. Explicit .state.zx extension in import rejected
    try expectDiagnostic(allocator, "<Module><State from='cart' /><Call fn='bad' in={0} /><Return value={0} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{
            .path = "bad.zx",
            .source =
            \\import cart from "./cart.state.zx"
            \\export type Input = u64
            \\export type Output = u64
            \\export default function (in: Input): Output {
            \\    return in
            \\}
            ,
        },
    }, &.{}, "module", "extension");

    // 9. Re-exporting a state slice rejected
    try expectDiagnostic(allocator, "<Module><State from='cart' /><Call fn='bad' in={0} /><Return value={0} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{
            .path = "bad.zx",
            .source =
            \\export { default as cart } from "./cart.state"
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
    }, &.{}, "module", null);
}

test "S1d compiler auto-rewrites self-referential absolute writes (whole slice, lens, shorthand) and preserves non-rewritable writes" {
    const allocator = std.testing.allocator;

    // 1. Whole-slice self-update, lens self-update, shorthand object property, and non-rewritable writes
    const whole_zx =
        \\import { useState } from "std:state"
        \\
        \\import { counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\
        \\    set_c({ value: c.value + in })
        \\
        \\    return c.value
        \\}
        \\
    ;

    const whole_zig = try compileAndValidate(allocator, "<Module><State from='metrics' /><Call fn='whole' in={$in} /><Return value={$ctx.whole} /></Module>", &.{
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "whole.zx", .source = whole_zx },
    }, &.{});

    defer allocator.free(whole_zig);

    const lens_shorthand_zx =
        \\import { useState } from "std:state"
        \\
        \\import { counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [val, set_val] = useState(counter.value)
        \\
        \\    set_val(val + in)
        \\
        \\    return val
        \\}
        \\
    ;

    const lens_zig = try compileAndValidate(allocator, "<Module><State from='metrics' /><Call fn='lens' in={$in} /><Return value={$ctx.lens} /></Module>", &.{
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "lens.zx", .source = lens_shorthand_zx },
    }, &.{});

    defer allocator.free(lens_zig);

    const shorthand_zx =
        \\import { useState } from "std:state"
        \\
        \\import { counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [value, set_val] = useState(counter.value)
        \\    const [c, set_c] = useState(counter)
        \\
        \\    set_val(value + in)
        \\    set_c({ value })
        \\
        \\    return value
        \\}
        \\
    ;

    const shorthand_zig = try compileAndValidate(allocator, "<Module><State from='metrics' /><Call fn='shorthand' in={$in} /><Return value={$ctx.shorthand} /></Module>", &.{
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "shorthand.zx", .source = shorthand_zx },
    }, &.{});

    defer allocator.free(shorthand_zig);

    const non_rewrite_zx =
        \\import { useState } from "std:state"
        \\
        \\import { audit, counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\    const [a, set_a] = useState(audit)
        \\
        \\    set_c({ value: c.value + a.writes })
        \\    set_a({ writes: in })
        \\    set_a({ writes: a.writes + 1 })
        \\
        \\    return c.value + a.writes
        \\}
        \\
    ;

    const non_rewrite_zig = try compileAndValidate(allocator, "<Module><State from='metrics' /><Call fn='nonrw' in={$in} /><Return value={$ctx.nonrw} /></Module>", &.{
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "nonrw.zx", .source = non_rewrite_zx },
    }, &.{});

    defer allocator.free(non_rewrite_zig);
}

test "S1d generated Store emits per-slice version fields, StateConflict, and rodata initialState" {
    const allocator = std.testing.allocator;

    const inc_zx =
        \\import { useState } from "std:state"
        \\
        \\import { audit, counter } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\    const [a, set_a] = useState(audit)
        \\
        \\    set_c({ value: c.value + in })
        \\    set_a({ writes: a.writes + 1 })
        \\
        \\    return c.value
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="metrics" as="m" />
        \\    <Transaction>
        \\        <Call fn="inc" in={$in} />
        \\    </Transaction>
        \\    <Return value={$ctx.inc} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{ .path = "inc.zx", .source = inc_zx },
        },
    });

    defer result.deinit();

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(allocator, contract.store_definitions, &contract.program, &.{});

    defer allocator.free(initializers);

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    var state_src: ?[]const u8 = null;

    for (bundle.modules) |mod| {
        if (std.mem.eql(u8, mod.name, "zxc_state")) state_src = mod.source;
    }

    const src = state_src orelse return error.MissingState;

    try std.testing.expect(std.mem.indexOf(u8, src, "version_0") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "version_1") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "error.StateConflict") != null);

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "application.zig", .data = bundle.entry.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });

    for (bundle.modules) |mod| {
        const fname = try std.fmt.allocPrint(allocator, "{s}.zig", .{mod.name});

        defer allocator.free(fname);

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = fname, .data = mod.source });
    }

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\fn inArena(arena: *const std.heap.ArenaAllocator, address: usize) bool {
        \\    var it = arena.state.used_list;
        \\    while (it) |node| {
        \\        const start = @intFromPtr(node) + @sizeOf(@TypeOf(node.*));
        \\        if (address >= start and address < start + node.end_index) return true;
        \\        it = node.next;
        \\    }
        \\    return false;
        \\}
        \\
        \\test "S1d runtime StateConflict, disjoint-slice commit, Transaction rollback, and rodata initialState" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    const init_root = state.published_root.load(.acquire);
        \\    try std.testing.expectEqual(@as(u64, 0), init_root.version_0);
        \\    try std.testing.expectEqual(@as(u64, 0), init_root.version_1);
        \\    try std.testing.expect(state.regions[0].state.used_list == null);
        \\    try std.testing.expect(state.regions[1].state.used_list == null);
        \\    try std.testing.expect(!inArena(&state.regions[0], @intFromPtr(init_root.store_0)));
        \\    try std.testing.expect(!inArena(&state.regions[1], @intFromPtr(init_root.store_1)));
        \\
        \\    var req1 = state.request();
        \\    defer req1.deinit();
        \\    var req2 = state.request();
        \\    defer req2.deinit();
        \\
        \\    // req2 commits store_0: bumps version_0 -> 1, leaves version_1 == 0
        \\    try req2.commit(.{ .store_0 = .{ .value = 25 }, .store_1 = null });
        \\    const after_r2 = state.published_root.load(.acquire);
        \\    try std.testing.expectEqual(@as(u64, 1), after_r2.version_0);
        \\    try std.testing.expectEqual(@as(u64, 0), after_r2.version_1);
        \\    try std.testing.expectEqual(@as(u64, 25), after_r2.store_0.value);
        \\
        \\    // Stale req1 (version_0 == 0) committing store_0 returns error.StateConflict
        \\    try std.testing.expectError(error.StateConflict, req1.commit(.{ .store_0 = .{ .value = 99 }, .store_1 = null }));
        \\    try std.testing.expectEqual(@as(u64, 25), state.published_root.load(.acquire).store_0.value);
        \\
        \\    // req1 committing disjoint store_1 (version_1 == 0) succeeds
        \\    try req1.commit(.{ .store_0 = null, .store_1 = .{ .writes = 7 } });
        \\    const after_disjoint = state.published_root.load(.acquire);
        \\    try std.testing.expectEqual(@as(u64, 1), after_disjoint.version_0);
        \\    try std.testing.expectEqual(@as(u64, 1), after_disjoint.version_1);
        \\    try std.testing.expectEqual(@as(u64, 7), after_disjoint.store_1.writes);
        \\
        \\    // Transaction conflict and abortTransaction rollback
        \\    var req3 = state.request();
        \\    defer req3.deinit();
        \\    req3.beginTransaction();
        \\    try req3.commit(.{ .store_0 = .{ .value = 500 }, .store_1 = null });
        \\    try std.testing.expectEqual(@as(u64, 500), req3.store_0.value);
        \\    try req2.commit(.{ .store_0 = .{ .value = 30 }, .store_1 = null });
        \\    try std.testing.expectError(error.StateConflict, req3.commitTransaction());
        \\    req3.abortTransaction();
        \\    try std.testing.expectEqual(@as(u64, 30), req3.store_0.value);
        \\    try std.testing.expectEqual(@as(u64, 2), req3.version_0);
        \\}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "s1d_harness.zig", .data = harness });

    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    try argv.appendSlice(allocator, &.{ "zig", "test", "-OReleaseSmall", "--dep", "zxc_state", "-Mroot=s1d_harness.zig" });

    var mod_args: std.ArrayList([]const u8) = .empty;

    defer {
        for (mod_args.items) |s| allocator.free(s);

        mod_args.deinit(allocator);
    }

    for (bundle.modules) |mod| {
        try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
        for (mod.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

        const m_arg = try std.fmt.allocPrint(allocator, "-M{s}={s}.zig", .{ mod.name, mod.name });

        try mod_args.append(allocator, m_arg);
        try argv.append(allocator, m_arg);
    }

    try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
    for (bundle.entry.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

    try argv.appendSlice(allocator, &.{ "-Mapplication=application.zig", "-Mzxc_abi=types.zig" });

    const tmp_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(tmp_path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .cwd = .{ .path = tmp_path },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("s1d_harness zig test failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.HarnessTestFailed;
    }
}

test "S1e parameterized useSelector rejects missing or extra arguments" {
    const allocator = std.testing.allocator;

    const users_state =
        \\import { createAdapter, createState } from "std:state"
        \\
        \\export type User = { id: string, score: u64 }
        \\
        \\const usersAdapter = createAdapter<User>()
        \\
        \\export const users = createState({
        \\    name: "users",
        \\    initialState: usersAdapter.getInitialState(),
        \\    reducers: {
        \\        add_one: usersAdapter.addOne
        \\    }
        \\})
        \\
        \\export const { selectAll: select_all, selectById: select_user_by_id } = usersAdapter.getSelectors(users)
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="users" as="u" />
        \\    <Call fn="run" in={$in} />
        \\    <Return value={$ctx.run} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    const missing_arg =
        \\import { useSelector } from "std:state"
        \\
        \\import { select_user_by_id } from "./users.state"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const u = useSelector(select_user_by_id)
        \\
        \\    return u.is_null ? 0 : u.score
        \\}
    ;

    var res1 = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "users.state.zx", .source = users_state },
            .{ .path = "run.zx", .source = missing_arg },
        },
    });

    defer res1.deinit();

    try std.testing.expect(res1.value == .diagnostic);
    try std.testing.expect(std.mem.indexOf(u8, res1.value.diagnostic.message, "expects 2 arguments") != null);

    const extra_arg =
        \\import { useSelector } from "std:state"
        \\
        \\import { select_all } from "./users.state"
        \\
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const list = useSelector(select_all, in)
        \\
        \\    return list.length
        \\}
    ;

    var res2 = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "users.state.zx", .source = users_state },
            .{ .path = "run.zx", .source = extra_arg },
        },
    });

    defer res2.deinit();

    try std.testing.expect(res2.value == .diagnostic);
    try std.testing.expect(std.mem.indexOf(u8, res2.value.diagnostic.message, "expects one imported selector") != null);
}

test "S1e runtime adapter CRUD, selectors, rodata initialState, and leak-free cleanup" {
    const allocator = std.testing.allocator;

    const users_state =
        \\import { createAdapter, createState } from "std:state"
        \\
        \\export type User = {
        \\    id: string,
        \\    name: string,
        \\    score: u64
        \\}
        \\
        \\const usersAdapter = createAdapter<User>()
        \\
        \\export const users = createState({
        \\    name: "users",
        \\    initialState: usersAdapter.getInitialState(),
        \\    reducers: {
        \\        add_one: usersAdapter.addOne,
        \\        upsert_one: usersAdapter.upsertOne,
        \\        add_many: usersAdapter.addMany,
        \\        set_many: usersAdapter.setMany,
        \\        set_all: usersAdapter.setAll,
        \\        remove_one: usersAdapter.removeOne,
        \\        remove_many: usersAdapter.removeMany,
        \\        remove_all: usersAdapter.removeAll
        \\    }
        \\})
        \\
        \\export const {
        \\    selectIds: select_ids,
        \\    selectEntities: select_entities,
        \\    selectTotal: select_total,
        \\    selectAll: select_all,
        \\    selectById: select_user_by_id
        \\} = usersAdapter.getSelectors(users)
        \\
    ;

    const mutate_zx =
        \\import { useDispatch, useSelector } from "std:state"
        \\
        \\import {
        \\    select_all,
        \\    select_entities,
        \\    select_ids,
        \\    select_total,
        \\    select_user_by_id,
        \\    users
        \\} from "./users.state"
        \\
        \\import type { User } from "./users.state"
        \\
        \\export type Input = {
        \\    op: u64,
        \\    target_id: string,
        \\    single: User,
        \\    many: User[],
        \\    rm_ids: string[]
        \\}
        \\
        \\export type Output = {
        \\    total: u64,
        \\    found_score: u64?,
        \\    all_len: u64,
        \\    ids_len: u64,
        \\    map_len: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const {
        \\        add_many,
        \\        add_one,
        \\        remove_all,
        \\        remove_many,
        \\        remove_one,
        \\        set_all,
        \\        set_many,
        \\        upsert_one
        \\    } = useDispatch(users)
        \\
        \\    const total = useSelector(select_total)
        \\    const found = useSelector(select_user_by_id, in.target_id)
        \\    const all = useSelector(select_all)
        \\    const ids = useSelector(select_ids)
        \\    const entities = useSelector(select_entities)
        \\
        \\    if (in.op == 1) {
        \\        add_one(in.single)
        \\    } else if (in.op == 2) {
        \\        upsert_one(in.single)
        \\    } else if (in.op == 3) {
        \\        add_many(in.many)
        \\    } else if (in.op == 4) {
        \\        set_many(in.many)
        \\    } else if (in.op == 5) {
        \\        remove_one(in.target_id)
        \\    } else if (in.op == 6) {
        \\        remove_many(in.rm_ids)
        \\    } else if (in.op == 7) {
        \\        set_all(in.many)
        \\    } else if (in.op == 8) {
        \\        remove_all()
        \\    }
        \\
        \\    const found_score: u64? = match {
        \\        found.is_not_null => found.score,
        \\        _ => null
        \\    }
        \\
        \\    return {
        \\        total,
        \\        found_score,
        \\        all_len: all.length,
        \\        ids_len: ids.length,
        \\        map_len: entities.size
        \\    }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="users" as="u" />
        \\    <Call fn="mutate" in={$in} />
        \\    <Return value={$ctx.mutate} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "users.state.zx", .source = users_state },
            .{ .path = "mutate.zx", .source = mutate_zx },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("s1e infer diag ({s}): {s}\n", .{ result.value.diagnostic.code, result.value.diagnostic.message });
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(allocator, contract.store_definitions, &contract.program, &.{});

    defer allocator.free(initializers);

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "application.zig", .data = bundle.entry.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });

    for (bundle.modules) |mod| {
        const fname = try std.fmt.allocPrint(allocator, "{s}.zig", .{mod.name});

        defer allocator.free(fname);

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = fname, .data = mod.source });
    }

    const harness =
        \\const std = @import("std");
        \\const app = @import("application");
        \\const State = @import("zxc_state");
        \\const User = @FieldType(app.Input, "single");
        \\
        \\test "S1e adapter CRUD and selectors execute cleanly with rodata initialState" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    try std.testing.expect(state.regions[0].state.used_list == null);
        \\
        \\    var req = state.request();
        \\    defer req.deinit();
        \\    const u_a = User{ .id = "a", .name = "Alice", .score = 10 };
        \\    const u_a_dup = User{ .id = "a", .name = "AliceDup", .score = 99 };
        \\    const u_b = User{ .id = "b", .name = "Bob", .score = 20 };
        \\    const u_c = User{ .id = "c", .name = "Cara", .score = 30 };
        \\
        \\    const r0 = try req.execute(.{ .op = 1, .target_id = "a", .single = u_a, .many = &.{}, .rm_ids = &.{} });
        \\    try std.testing.expectEqual(@as(u64, 0), r0.total);
        \\    try std.testing.expectEqual(@as(?u64, null), r0.found_score);
        \\
        \\    // addOne on existing id "a" preserves score 10
        \\    _ = try req.execute(.{ .op = 1, .target_id = "a", .single = u_a_dup, .many = &.{}, .rm_ids = &.{} });
        \\    const r1 = try req.execute(.{ .op = 2, .target_id = "a", .single = u_a_dup, .many = &.{}, .rm_ids = &.{} });
        \\    try std.testing.expectEqual(@as(u64, 1), r1.total);
        \\    try std.testing.expectEqual(@as(?u64, 10), r1.found_score);
        \\
        \\    // upsertOne changed "a" score to 99; now addMany([b, a]) keeps a=99 and inserts b=20
        \\    const r2 = try req.execute(.{ .op = 3, .target_id = "a", .single = u_a, .many = &.{ u_b, u_a }, .rm_ids = &.{} });
        \\    try std.testing.expectEqual(@as(u64, 1), r2.total);
        \\    try std.testing.expectEqual(@as(?u64, 99), r2.found_score);
        \\
        \\    // setMany([b_new, c]) updates b and inserts c; removeOne("b")
        \\    const u_b_new = User{ .id = "b", .name = "Bob2", .score = 25 };
        \\    const r3 = try req.execute(.{ .op = 4, .target_id = "b", .single = u_a, .many = &.{ u_b_new, u_c }, .rm_ids = &.{} });
        \\    try std.testing.expectEqual(@as(u64, 2), r3.all_len);
        \\    try std.testing.expectEqual(@as(?u64, 20), r3.found_score);
        \\
        \\    const r4 = try req.execute(.{ .op = 5, .target_id = "b", .single = u_a, .many = &.{}, .rm_ids = &.{} });
        \\    try std.testing.expectEqual(@as(u64, 3), r4.total);
        \\    try std.testing.expectEqual(@as(?u64, 25), r4.found_score);
        \\
        \\    // After removeOne("b"), only "a" and "c" remain; setAll([b, c]) replaces to 2 entries
        \\    const r5 = try req.execute(.{ .op = 7, .target_id = "b", .single = u_a, .many = &.{ u_b, u_c }, .rm_ids = &.{} });
        \\    try std.testing.expectEqual(@as(u64, 2), r5.ids_len);
        \\    try std.testing.expectEqual(@as(u64, 2), r5.map_len);
        \\    try std.testing.expectEqual(@as(?u64, null), r5.found_score);
        \\
        \\    // removeMany(["b"]) removes "b" and leaves "c"
        \\    const r6 = try req.execute(.{ .op = 6, .target_id = "c", .single = u_a, .many = &.{}, .rm_ids = &.{"b"} });
        \\    try std.testing.expectEqual(@as(u64, 2), r6.total);
        \\    try std.testing.expectEqual(@as(?u64, 30), r6.found_score);
        \\
        \\    // removeAll resets back to 0
        \\    const r7 = try req.execute(.{ .op = 8, .target_id = "c", .single = u_a, .many = &.{}, .rm_ids = &.{} });
        \\    try std.testing.expectEqual(@as(u64, 1), r7.total);
        \\    try std.testing.expectEqual(@as(?u64, 30), r7.found_score);
        \\
        \\    const r8 = try req.execute(.{ .op = 0, .target_id = "c", .single = u_a, .many = &.{}, .rm_ids = &.{} });
        \\    try std.testing.expectEqual(@as(u64, 0), r8.total);
        \\    try std.testing.expectEqual(@as(u64, 0), r8.map_len);
        \\}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "s1e_harness.zig", .data = harness });

    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    try argv.appendSlice(allocator, &.{ "zig", "test", "-OReleaseSmall", "--dep", "application", "--dep", "zxc_state", "--dep", "zxc_abi", "-Mroot=s1e_harness.zig" });

    var mod_args: std.ArrayList([]const u8) = .empty;

    defer {
        for (mod_args.items) |s| allocator.free(s);

        mod_args.deinit(allocator);
    }

    for (bundle.modules) |mod| {
        try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
        for (mod.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

        const m_arg = try std.fmt.allocPrint(allocator, "-M{s}={s}.zig", .{ mod.name, mod.name });

        try mod_args.append(allocator, m_arg);
        try argv.append(allocator, m_arg);
    }

    try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
    for (bundle.entry.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

    try argv.appendSlice(allocator, &.{ "-Mapplication=application.zig", "-Mzxc_abi=types.zig" });

    const tmp_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(tmp_path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .cwd = .{ .path = tmp_path },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("s1e_harness zig test failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.HarnessTestFailed;
    }
}

test "S1f-1 generated State emits commitApplyMapped, CountingAllocator, sealPublished FBIP, and handles concurrent Dispatch, tx_log conflict rollback, and dead_bytes" {
    const allocator = std.testing.allocator;

    const s1f1_cart_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Item = {
        \\    id: u64,
        \\    price: u64
        \\}
        \\
        \\export type Cart = {
        \\    items: Item[],
        \\    prices: Map<u64, u64>,
        \\    revision: u64
        \\}
        \\
        \\export const cart = createState<Cart>({
        \\    name: "cart",
        \\    initialState: {
        \\        items: [],
        \\        prices: #{},
        \\        revision: 0
        \\    },
        \\    reducers: {
        \\        added: (state, item: Item) => {
        \\            const [items, _] = state.items.push(item)
        \\            const [prices, _p] = state.prices.set(item.id, item.price)
        \\            state.items = items
        \\            state.prices = prices
        \\            state.revision += 1
        \\        }
        \\    }
        \\})
        \\
    ;

    const read_cart_zx =
        \\import { useState } from "std:state"
        \\
        \\import { cart } from "./cart.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = { len: u64, revision: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const [c, _] = useState(cart)
        \\
        \\    return { len: c.items.length, revision: c.revision + (in * 0) }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={{ id: u64, price: u64 }} out={{ len: u64, revision: u64 }} />
        \\    <State from="cart" as="c" />
        \\    <Dispatch action="c.cart.added" payload={$in} />
        \\    <Call fn="read_cart" in={0} />
        \\    <Return value={$ctx.read_cart} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "cart.state.zx", .source = s1f1_cart_zx },
            .{ .path = "read_cart.zx", .source = read_cart_zx },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("s1f1 diag ({s}): {s}\n", .{ result.value.diagnostic.code, result.value.diagnostic.message });
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(allocator, contract.store_definitions, &contract.program, &.{});

    defer allocator.free(initializers);

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    var state_src: ?[]const u8 = null;

    for (bundle.modules) |mod| {
        if (std.mem.eql(u8, mod.name, "zxc_state")) state_src = mod.source;
    }

    const src = state_src orelse return error.MissingState;

    inline for (.{ "commitApplyMapped", "commitTxLog", "CountingAllocator", "sealPublished", "tx_log", "commitReducerMapped" }) |needle| {
        if (std.mem.indexOf(u8, src, needle) == null) {
            std.debug.print("s1f1 missing expected symbol in zxc_state: {s}\n", .{needle});

            return error.MissingExpectedStateSymbol;
        }
    }

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "application.zig", .data = bundle.entry.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });

    for (bundle.modules) |mod| {
        const fname = try std.fmt.allocPrint(allocator, "{s}.zig", .{mod.name});

        defer allocator.free(fname);

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = fname, .data = mod.source });
    }

    const harness =
        \\const std = @import("std");
        \\const app = @import("application");
        \\const State = @import("zxc_state");
        \\
        \\fn inArena(arena: *const std.heap.ArenaAllocator, address: usize) bool {
        \\    var it = arena.state.used_list;
        \\    while (it) |node| {
        \\        const start = @intFromPtr(node) + @sizeOf(@TypeOf(node.*));
        \\        if (address >= start and address < start + node.end_index) return true;
        \\        it = node.next;
        \\    }
        \\    return false;
        \\}
        \\
        \\const WorkerCtx = struct {
        \\    state: *State,
        \\    tid: u64,
        \\    failed: std.atomic.Value(bool) = .init(false),
        \\    fn run(self: *WorkerCtx) void {
        \\        var req = self.state.request();
        \\        defer req.deinit();
        \\        var i: u64 = 0;
        \\        while (i < 25) : (i += 1) {
        \\            _ = req.execute(.{ .id = self.tid * 100 + i, .price = 10 + i }) catch {
        \\                self.failed.store(true, .release);
        \\                return;
        \\            };
        \\        }
        \\    }
        \\};
        \\
        \\test "S1f-1 runtime: concurrent Dispatch, FBIP seal, dead_bytes, and tx_log rollback" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    var workers: [4]WorkerCtx = undefined;
        \\    var threads: [4]std.Thread = undefined;
        \\    for (&workers, 0..) |*w, idx| {
        \\        w.* = .{ .state = &state, .tid = @intCast(idx) };
        \\        threads[idx] = try std.Thread.spawn(.{}, WorkerCtx.run, .{w});
        \\    }
        \\    for (threads) |t| t.join();
        \\    for (workers) |w| try std.testing.expect(!w.failed.load(.acquire));
        \\
        \\    // Verify zero lost updates, sealed published slices (.cap == 0), and direct active region placement
        \\    const pub_root = state.published_root.load(.acquire);
        \\    try std.testing.expectEqual(@as(u64, 100), pub_root.store_0.revision);
        \\    try std.testing.expectEqual(@as(usize, 100), pub_root.store_0.items.len);
        \\    try std.testing.expectEqual(@as(usize, 100), pub_root.store_0.prices.len);
        \\    try std.testing.expectEqual(@as(usize, 0), pub_root.store_0.prices.cap);
        \\    if (@hasField(@TypeOf(pub_root.store_0.items), "cap")) {
        \\        try std.testing.expectEqual(@as(usize, 0), pub_root.store_0.items.cap);
        \\    }
        \\    try std.testing.expect(inArena(&state.slice_arenas[0].regions[state.slice_arenas[0].active], @intFromPtr(pub_root.store_0.items.ptr)));
        \\    try std.testing.expect(inArena(&state.slice_arenas[0].regions[state.slice_arenas[0].active], @intFromPtr(pub_root.store_0.prices.keys)));
        \\    try std.testing.expect(inArena(&state.slice_arenas[0].regions[state.slice_arenas[0].active], @intFromPtr(pub_root.store_0.prices.vals)));
        \\
        \\    // Verify CountingAllocator errdefer dead_bytes accounting on failed commitApplyMapped
        \\    var req_err = state.request();
        \\    defer req_err.deinit();
        \\    const before_dead = state.slice_arenas[0].dead_bytes;
        \\    const before_ver = pub_root.version_0;
        \\    const failing_apply = struct {
        \\        fn apply(alloc: std.mem.Allocator, _: anytype, _: void) anyerror!void {
        \\            const buf = try alloc.alloc(u8, 256);
        \\            buf[0] = 42;
        \\            return error.SimulatedApplyFailure;
        \\        }
        \\    }.apply;
        \\    try std.testing.expectError(error.SimulatedApplyFailure, req_err.commitApplyMapped(.{0}, failing_apply, {}, .{false}));
        \\    try std.testing.expect(state.slice_arenas[0].dead_bytes >= before_dead + 256);
        \\    try std.testing.expectEqual(before_ver, state.published_root.load(.acquire).version_0);
        \\
        \\    // Verify <Transaction> tx_log queueing, read-your-own-writes, conflict detection, and abortTransaction rollback
        \\    var req_tx = state.request();
        \\    defer req_tx.deinit();
        \\    var req_other = state.request();
        \\    defer req_other.deinit();
        \\
        \\    req_tx.beginTransaction();
        \\    const tx_bump = struct {
        \\        fn apply(_: std.mem.Allocator, draft: anytype, _: void) anyerror!void {
        \\            var cur = draft.get(0);
        \\            cur.revision += 500;
        \\            try draft.set(0, cur);
        \\        }
        \\    }.apply;
        \\    try req_tx.commitApplyMapped(.{0}, tx_bump, {}, .{true});
        \\    try std.testing.expectEqual(@as(usize, 1), req_tx.tx_log.items.len);
        \\    try std.testing.expectEqual(@as(u64, 600), req_tx.store_0.revision);
        \\    try std.testing.expectEqual(@as(u64, 100), state.published_root.load(.acquire).store_0.revision);
        \\
        \\    _ = try req_other.execute(.{ .id = 999, .price = 77 });
        \\    try std.testing.expectEqual(@as(u64, 101), state.published_root.load(.acquire).store_0.revision);
        \\
        \\    try std.testing.expectError(error.StateConflict, req_tx.commitTransaction());
        \\    req_tx.abortTransaction();
        \\    try std.testing.expectEqual(@as(usize, 0), req_tx.tx_log.items.len);
        \\    try std.testing.expectEqual(@as(u64, 101), req_tx.store_0.revision);
        \\}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "s1f1_harness.zig", .data = harness });

    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    try argv.appendSlice(allocator, &.{ "zig", "test", "-OReleaseSmall", "--dep", "application", "--dep", "zxc_state", "--dep", "zxc_abi", "-Mroot=s1f1_harness.zig" });

    var mod_args: std.ArrayList([]const u8) = .empty;

    defer {
        for (mod_args.items) |s| allocator.free(s);

        mod_args.deinit(allocator);
    }

    for (bundle.modules) |mod| {
        try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
        for (mod.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

        const m_arg = try std.fmt.allocPrint(allocator, "-M{s}={s}.zig", .{ mod.name, mod.name });

        try mod_args.append(allocator, m_arg);
        try argv.append(allocator, m_arg);
    }

    try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
    for (bundle.entry.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

    try argv.appendSlice(allocator, &.{ "-Mapplication=application.zig", "-Mzxc_abi=types.zig" });

    const tmp_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(tmp_path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .cwd = .{ .path = tmp_path },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("s1f1_harness zig test failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.HarnessTestFailed;
    }
}

test "S1f-2 ZX state hook updaters, auto-rewritten setters, and useDispatch emit commitApplyFn and handle concurrent execution, Transaction, and StateConflict" {
    const allocator = std.testing.allocator;

    const s1f2_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Item = {
        \\    id: u64,
        \\    price: u64
        \\}
        \\
        \\export type Cart = {
        \\    items: Item[],
        \\    revision: u64
        \\}
        \\
        \\export type Audit = {
        \\    writes: u64,
        \\    total_price: u64
        \\}
        \\
        \\export const cart = createState<Cart>({
        \\    name: "cart",
        \\    initialState: {
        \\        items: [],
        \\        revision: 0
        \\    },
        \\    reducers: {
        \\        bumped: (state, delta: u64) => {
        \\            state.revision += delta
        \\        }
        \\    }
        \\})
        \\
        \\export const audit = createState<Audit>({
        \\    name: "audit",
        \\    initialState: {
        \\        writes: 0,
        \\        total_price: 0
        \\    }
        \\})
        \\
    ;

    const worker_zx =
        \\import { useDispatch, useState } from "std:state"
        \\
        \\import { audit, cart } from "./metrics.state"
        \\
        \\export type Input = {
        \\    id: u64,
        \\    price: u64,
        \\    delta: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(cart)
        \\    const [a, set_a] = useState(audit)
        \\    const { bumped } = useDispatch(cart)
        \\
        \\    set_c(d => {
        \\        const [items, _] = d.items.push({ id: in.id, price: in.price })
        \\        d.items = items
        \\        d.revision += 1
        \\    })
        \\
        \\    set_a({ writes: a.writes + 1, total_price: a.total_price + in.price })
        \\    bumped(in.delta)
        \\
        \\    return c.revision + 1 + in.delta
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={{ id: u64, price: u64, delta: u64 }} out={u64} />
        \\    <State from="metrics" as="m" />
        \\    <Call fn="worker" in={$in} />
        \\    <Return value={$ctx.worker} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = &.{
            .{ .path = "metrics.state.zx", .source = s1f2_state_zx },
            .{ .path = "worker.zx", .source = worker_zx },
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("s1f2 diag ({s}): {s}\n", .{ result.value.diagnostic.code, result.value.diagnostic.message });
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    defer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(allocator, contract.store_definitions, &contract.program, &.{});

    defer allocator.free(initializers);

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    var state_src: ?[]const u8 = null;
    var found_commit_apply_fn = false;

    for (bundle.modules) |mod| {
        if (std.mem.eql(u8, mod.name, "zxc_state")) {
            state_src = mod.source;
        } else if (std.mem.indexOf(u8, mod.source, "commitApplyFn(") != null) {
            found_commit_apply_fn = true;

            if (std.mem.indexOf(u8, mod.source, ".{ 0, 1") == null or
                std.mem.indexOf(u8, mod.source, ".{ false, false") == null or
                std.mem.indexOf(u8, mod.source, "var pending") != null or
                std.mem.indexOf(u8, mod.source, "(pending).store_") != null)
            {
                std.debug.print("s1f2 worker mod unexpected:\n{s}\n", .{mod.source});

                return error.UnexpectedWorkerSource;
            }
        }
    }

    if (!found_commit_apply_fn) {
        for (bundle.modules) |mod| {
            if (!std.mem.eql(u8, mod.name, "zxc_state")) {
                std.debug.print("s1f2 mod ({s}):\n{s}\n", .{ mod.name, mod.source });
            }
        }

        return error.MissingCommitApplyFn;
    }

    const src = state_src orelse return error.MissingState;

    try std.testing.expect(std.mem.indexOf(u8, src, "TxMultiApply") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "commitApplyFnMapped") != null);

    // Also verify snapshot-capturing updater emits conflict guard (.{ true })
    const snap_conflict_zx =
        \\import { useState } from "std:state"
        \\
        \\import { cart } from "./metrics.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(cart)
        \\
        \\    set_c(d => ({ items: d.items, revision: c.revision + in }))
        \\
        \\    return c.revision
        \\}
        \\
    ;

    var parsed_conf = try rx.parseXml(allocator, "<Module><State from='metrics' as='m' /><Call fn='snap_conf' in={$in} /><Return value={$ctx.snap_conf} /></Module>");

    defer parsed_conf.deinit();

    var conf_res = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_conf.value.node }},
        .sources = &.{
            .{ .path = "metrics.state.zx", .source = s1f2_state_zx },
            .{ .path = "snap_conf.zx", .source = snap_conflict_zx },
        },
    });

    defer conf_res.deinit();

    if (conf_res.value == .diagnostic) {
        std.debug.print("s1f2 conf diag ({s}): {s}\n", .{ conf_res.value.diagnostic.code, conf_res.value.diagnostic.message });
    }

    try std.testing.expect(conf_res.value == .contract);

    var conf_analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = conf_res.value.contract.program },
        .nominal_types = conf_res.value.contract.nominal_types,
    };

    defer conf_analyzed.deinit();

    var conf_bundle = try compiler.zig.emitModules(allocator, &conf_analyzed);

    defer conf_bundle.deinit();

    var found_conflict_guard = false;

    for (conf_bundle.modules) |mod| {
        if (std.mem.indexOf(u8, mod.source, "commitApplyFn(") != null and std.mem.indexOf(u8, mod.source, ".{ true") != null) {
            found_conflict_guard = true;
        }
    }

    if (!found_conflict_guard) {
        for (conf_bundle.modules) |mod| {
            std.debug.print("s1f2 conf mod ({s}):\n{s}\n", .{ mod.name, mod.source });
        }

        return error.MissingConflictGuard;
    }

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "application.zig", .data = bundle.entry.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });

    for (bundle.modules) |mod| {
        const fname = try std.fmt.allocPrint(allocator, "{s}.zig", .{mod.name});

        defer allocator.free(fname);

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = fname, .data = mod.source });
    }

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\fn inArena(arena: *const std.heap.ArenaAllocator, address: usize) bool {
        \\    var it = arena.state.used_list;
        \\    while (it) |node| {
        \\        const start = @intFromPtr(node) + @sizeOf(@TypeOf(node.*));
        \\        if (address >= start and address < start + node.end_index) return true;
        \\        it = node.next;
        \\    }
        \\    return false;
        \\}
        \\
        \\const WorkerCtx = struct {
        \\    state: *State,
        \\    tid: u64,
        \\    failed: std.atomic.Value(bool) = .init(false),
        \\    fn run(self: *WorkerCtx) void {
        \\        var req = self.state.request();
        \\        defer req.deinit();
        \\        var i: u64 = 0;
        \\        while (i < 25) : (i += 1) {
        \\            _ = req.execute(.{ .id = self.tid * 100 + i, .price = 10 + i, .delta = 2 }) catch {
        \\                self.failed.store(true, .release);
        \\                return;
        \\            };
        \\        }
        \\    }
        \\};
        \\
        \\test "S1f-2 runtime: concurrent ZX updaters, auto-rewrites, useDispatch, sealPublished, and Transaction replay" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    var workers: [4]WorkerCtx = undefined;
        \\    var threads: [4]std.Thread = undefined;
        \\    for (&workers, 0..) |*w, idx| {
        \\        w.* = .{ .state = &state, .tid = @intCast(idx) };
        \\        threads[idx] = try std.Thread.spawn(.{}, WorkerCtx.run, .{w});
        \\    }
        \\    for (threads) |t| t.join();
        \\    for (workers) |w| try std.testing.expect(!w.failed.load(.acquire));
        \\
        \\    const pub_root = state.published_root.load(.acquire);
        \\    try std.testing.expectEqual(@as(u64, 300), pub_root.store_0.revision);
        \\    try std.testing.expectEqual(@as(usize, 100), pub_root.store_0.items.len);
        \\    try std.testing.expectEqual(@as(u64, 100), pub_root.store_1.writes);
        \\    try std.testing.expectEqual(@as(u64, 2200), pub_root.store_1.total_price);
        \\    if (@hasField(@TypeOf(pub_root.store_0.items), "cap")) {
        \\        try std.testing.expectEqual(@as(usize, 0), pub_root.store_0.items.cap);
        \\    }
        \\    try std.testing.expect(inArena(&state.slice_arenas[0].regions[state.slice_arenas[0].active], @intFromPtr(pub_root.store_0.items.ptr)));
        \\
        \\    // Non-conflicting tx_log entry replays cleanly across concurrent publish; conflicting entry returns StateConflict
        \\    var req_tx = state.request();
        \\    defer req_tx.deinit();
        \\    var req_other = state.request();
        \\    defer req_other.deinit();
        \\
        \\    const non_conflicting_apply = struct {
        \\        fn apply(_: std.mem.Allocator, draft: anytype, _: void) anyerror!void {
        \\            var c = draft.get(0);
        \\            c.revision += 50;
        \\            try draft.set(0, c);
        \\            var a = draft.get(1);
        \\            a.writes += 1;
        \\            a.total_price += 100;
        \\            try draft.set(1, a);
        \\        }
        \\    }.apply;
        \\
        \\    req_tx.beginTransaction();
        \\    try req_tx.commitApplyMapped(.{ 0, 1 }, non_conflicting_apply, {}, .{ false, false });
        \\    try std.testing.expectEqual(@as(usize, 1), req_tx.tx_log.items.len);
        \\    try std.testing.expectEqual(@as(u64, 350), req_tx.store_0.revision);
        \\    try std.testing.expectEqual(@as(u64, 101), req_tx.store_1.writes);
        \\    try std.testing.expectEqual(@as(u64, 300), state.published_root.load(.acquire).store_0.revision);
        \\
        \\    _ = try req_other.execute(.{ .id = 501, .price = 20, .delta = 2 });
        \\    try std.testing.expectEqual(@as(u64, 303), state.published_root.load(.acquire).store_0.revision);
        \\    try std.testing.expectEqual(@as(u64, 101), state.published_root.load(.acquire).store_1.writes);
        \\
        \\    try req_tx.commitTransaction();
        \\    const after_tx = state.published_root.load(.acquire);
        \\    try std.testing.expectEqual(@as(u64, 353), after_tx.store_0.revision);
        \\    try std.testing.expectEqual(@as(u64, 102), after_tx.store_1.writes);
        \\    try std.testing.expectEqual(@as(u64, 2320), after_tx.store_1.total_price);
        \\
        \\    var req_conf = state.request();
        \\    defer req_conf.deinit();
        \\    req_conf.beginTransaction();
        \\    try req_conf.commitApplyMapped(.{ 0, 1 }, non_conflicting_apply, {}, .{ true, false });
        \\    _ = try req_other.execute(.{ .id = 502, .price = 30, .delta = 2 });
        \\    try std.testing.expectError(error.StateConflict, req_conf.commitTransaction());
        \\    req_conf.abortTransaction();
        \\    try std.testing.expectEqual(@as(u64, 356), state.published_root.load(.acquire).store_0.revision);
        \\    try std.testing.expectEqual(@as(u64, 103), state.published_root.load(.acquire).store_1.writes);
        \\}
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "s1f2_harness.zig", .data = harness });

    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    try argv.appendSlice(allocator, &.{ "zig", "test", "-OReleaseSmall", "--dep", "application", "--dep", "zxc_state", "--dep", "zxc_abi", "-Mroot=s1f2_harness.zig" });

    var mod_args: std.ArrayList([]const u8) = .empty;

    defer {
        for (mod_args.items) |s| allocator.free(s);

        mod_args.deinit(allocator);
    }

    for (bundle.modules) |mod| {
        try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
        for (mod.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

        const m_arg = try std.fmt.allocPrint(allocator, "-M{s}={s}.zig", .{ mod.name, mod.name });

        try mod_args.append(allocator, m_arg);
        try argv.append(allocator, m_arg);
    }

    try argv.appendSlice(allocator, &.{ "--dep", "zxc_abi" });
    for (bundle.entry.imports) |imp| try argv.appendSlice(allocator, &.{ "--dep", imp });

    try argv.appendSlice(allocator, &.{ "-Mapplication=application.zig", "-Mzxc_abi=types.zig" });

    const tmp_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(tmp_path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .cwd = .{ .path = tmp_path },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("s1f2_harness zig test failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.HarnessTestFailed;
    }
}
