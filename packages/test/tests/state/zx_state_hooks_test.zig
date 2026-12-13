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
        \\    if (in.coupon.isNotNull) {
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

    // 2. Writable useState inside <Parallel>
    try expectDiagnostic(allocator, "<Module><State from='cart' as='c' /><Parallel><Call fn='w' in={0} /></Parallel><Return value={$ctx.w} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{ .path = "w.zx", .source = valid_writer_zx },
    }, &.{}, "unsupported", "Parallel");

    // 3. Legacy Store instead of <State>
    var parsed_legacy = try rx.parseXml(allocator, legacy_store_rx);

    defer parsed_legacy.deinit();

    try expectDiagnostic(allocator, "<Module><Store from='legacy' as='legacy' /><Call fn='w' in={0} /><Return value={$ctx.w} /></Module>", &.{
        .{ .path = "model.zx", .source = model_zx },
        .{ .path = "cart.state.zx", .source = cart_state_zx },
        .{ .path = "w.zx", .source = valid_writer_zx },
    }, &.{.{ .path = "legacy.store.rx", .node = parsed_legacy.value.node }}, "capability", "not declared by <State>");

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
