const std = @import("std");
const allocation_testing = @import("allocation_testing");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

const cart_state_source =
    \\import { createState } from "std:state"
    \\
    \\export enum Status {
    \\    Idle,
    \\    Active
    \\}
    \\
    \\export type Item = {
    \\    id: u64,
    \\    price: u64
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
    \\    },
    \\    extraReducers: {
    \\        "session/reset": state => {
    \\            state.items = []
    \\            state.coupon = null
    \\        }
    \\    }
    \\})
    \\
;

const counter_state_source =
    \\import { createState } from "std:state"
    \\
    \\export type Counter = {
    \\    value: u64,
    \\    label: string
    \\}
    \\
    \\const initial: Counter = {
    \\    value: 7,
    \\    label: "ready"
    \\}
    \\
    \\export default createState({
    \\    name: "counter",
    \\    version: 2,
    \\    initialState: initial
    \\})
    \\
;

const counter_store_xml =
    \\<Store name="counter" version={2}>
    \\    <Object name="counter">
    \\        <Field name="value" type={u64} value={7} />
    \\        <Field name="label" type={string} value={"ready"} />
    \\    </Object>
    \\</Store>
    \\
;

const multi_slice_source =
    \\import { createState as makeState } from "std:state"
    \\
    \\export type Counter = {
    \\    value: u64
    \\}
    \\
    \\export type Audit = {
    \\    writes: u64
    \\}
    \\
    \\const initial_counter: Counter = {
    \\    value: 0
    \\}
    \\
    \\export const counter = makeState({
    \\    name: "counter",
    \\    initialState: initial_counter,
    \\    reducers: {
    \\        incremented: (state) => {
    \\            state.value += 1
    \\        }
    \\    }
    \\})
    \\
    \\export const audit = makeState<Audit>({
    \\    name: "audit",
    \\    initialState: {
    \\        writes: 0
    \\    }
    \\})
    \\
;

fn analyzeCart(allocator: std.mem.Allocator, _: u8) !void {
    var result = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "cart/cart.state.zx",
        .source = cart_state_source,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected cart.state.zx diagnostic ({s}): {s}\n",
            .{ result.value.diagnostic.code, result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .analyzed);

    const analyzed = result.value.analyzed;

    try std.testing.expectEqualStrings("cart/cart.state.zx", analyzed.definition.source_path);
    try std.testing.expectEqualStrings("cart", analyzed.definition.name);
    try std.testing.expectEqual(@as(u32, 1), analyzed.definition.version);
    try std.testing.expectEqual(@as(usize, 1), analyzed.definition.objects.len);
    try std.testing.expectEqual(@as(usize, 3), analyzed.exports.len);

    const obj = analyzed.definition.objects[0];

    try std.testing.expectEqualStrings("cart", obj.name);
    try std.testing.expectEqualStrings("$store.cart/cart.state.zx:cart", obj.identity);
    try std.testing.expect(try compiler.validateIr(allocator, obj.initial) == null);

    const slice = analyzed.slices[0];

    try std.testing.expect(slice.export_name == null);
    try std.testing.expectEqual(@as(usize, 3), slice.reducers.len);
    try std.testing.expectEqualStrings("added", slice.reducers[0].name);
    try std.testing.expect(!slice.reducers[0].is_extra);
    try std.testing.expectEqualStrings("state", slice.reducers[0].state_param);
    try std.testing.expectEqualStrings("item", slice.reducers[0].payload_param.?);
    try std.testing.expect(slice.reducers[0].payload_type != null);
    try std.testing.expectEqualStrings("reset", slice.reducers[1].name);
    try std.testing.expect(slice.reducers[1].payload_param == null);
    try std.testing.expectEqualStrings("session/reset", slice.reducers[2].name);
    try std.testing.expect(slice.reducers[2].is_extra);
}

test "default createState module parses types, initialState, reducers, and extraReducers" {
    try analyzeCart(std.testing.allocator, 0);
}

test "named createState exports with alias and generic type lower to multiple Store objects" {
    const allocator = std.testing.allocator;

    var result = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "app/metrics.state.zx",
        .source = multi_slice_source,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected multi-slice diagnostic ({s}): {s}\n",
            .{ result.value.diagnostic.code, result.value.diagnostic.message },
        );
    }

    try std.testing.expect(result.value == .analyzed);

    const analyzed = result.value.analyzed;

    try std.testing.expectEqualStrings("app/metrics.state.zx", analyzed.definition.source_path);
    try std.testing.expectEqualStrings("metrics", analyzed.definition.name);
    try std.testing.expectEqual(@as(usize, 2), analyzed.definition.objects.len);
    try std.testing.expectEqualStrings("counter", analyzed.definition.objects[0].name);
    try std.testing.expectEqualStrings("$store.app/metrics.state.zx:counter", analyzed.definition.objects[0].identity);
    try std.testing.expectEqualStrings("audit", analyzed.definition.objects[1].name);
    try std.testing.expectEqualStrings("$store.app/metrics.state.zx:audit", analyzed.definition.objects[1].identity);
    try std.testing.expectEqualStrings("counter", analyzed.slices[0].export_name.?);
    try std.testing.expectEqualStrings("audit", analyzed.slices[1].export_name.?);
    try std.testing.expectEqual(@as(usize, 1), analyzed.slices[0].reducers.len);
    try std.testing.expectEqual(@as(usize, 0), analyzed.slices[1].reducers.len);
    try std.testing.expect(try compiler.validateIr(allocator, analyzed.definition.objects[0].initial) == null);
    try std.testing.expect(try compiler.validateIr(allocator, analyzed.definition.objects[1].initial) == null);
}

test "inline initialState object literal lowers without explicit type annotation" {
    const allocator = std.testing.allocator;

    const inline_source =
        \\import { createState } from "std:state"
        \\
        \\export default createState({
        \\    name: "flags",
        \\    initialState: {
        \\        enabled: true,
        \\        retries: 3
        \\    }
        \\})
        \\
    ;

    var result = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "flags.state.zx",
        .source = inline_source,
    });

    defer result.deinit();

    try std.testing.expect(result.value == .analyzed);

    const obj = result.value.analyzed.definition.objects[0];

    try std.testing.expectEqualStrings("flags", obj.name);
    try std.testing.expectEqualStrings("$store.flags.state.zx:flags", obj.identity);
    try std.testing.expectEqual(compiler.ir.Type.object, std.meta.activeTag(obj.initial.types.get(obj.initial.output_type)));
    try std.testing.expect(try compiler.validateIr(allocator, obj.initial) == null);
}

test "createState lowering produces equivalent Store.Definition and generated initializer to store.rx" {
    const allocator = std.testing.allocator;
    var parsed_xml = try rx.parseXml(allocator, counter_store_xml);

    defer parsed_xml.deinit();

    try std.testing.expect(parsed_xml.value == .node);

    var old_store = try rx_analysis.store.analyze(allocator, .{
        .owner = "counter.store.rx",
        .node = parsed_xml.value.node,
    });

    defer old_store.deinit();

    if (old_store.value == .diagnostic) {
        std.debug.print("old_store diag ({s}): {s}\n", .{ old_store.value.diagnostic.code, old_store.value.diagnostic.message });
    }

    try std.testing.expect(old_store.value == .definition);

    var new_state = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "counter.state.zx",
        .source = counter_state_source,
    });

    defer new_state.deinit();

    try std.testing.expect(new_state.value == .analyzed);

    const old_def = old_store.value.definition;
    const new_def = new_state.value.analyzed.definition;

    try std.testing.expectEqualStrings(old_def.name, new_def.name);
    try std.testing.expectEqual(old_def.version, new_def.version);
    try std.testing.expectEqual(old_def.objects.len, new_def.objects.len);
    try std.testing.expectEqualStrings(old_def.objects[0].name, new_def.objects[0].name);

    const old_init = old_def.objects[0].initial;
    const new_init = new_def.objects[0].initial;
    const old_obj = old_init.types.get(old_init.output_type).object;
    const new_obj = new_init.types.get(new_init.output_type).object;

    try std.testing.expectEqual(old_obj.names.len, new_obj.names.len);

    for (old_obj.names, new_obj.names, old_obj.types, new_obj.types) |oname, nname, otype, ntype| {
        try std.testing.expectEqualStrings(oname, nname);

        try std.testing.expectEqual(
            std.meta.activeTag(old_init.types.get(@fromBackingInt(otype))),
            std.meta.activeTag(new_init.types.get(@fromBackingInt(ntype))),
        );
    }

    const old_zig = try compiler.zig.emit(allocator, old_init);

    defer allocator.free(old_zig);

    const new_zig = try compiler.zig.emit(allocator, new_init);

    defer allocator.free(new_zig);

    try std.testing.expectEqualStrings(old_zig, new_zig);
}

test "createState diagnostics reject invalid paths, imports, declarations, and non-object initialState" {
    const allocator = std.testing.allocator;

    const cases = [_]struct { owner: []const u8, source: []const u8, code: []const u8, fragment: []const u8 }{
        .{
            .owner = "cart.zx",
            .source = counter_state_source,
            .code = "module",
            .fragment = ".state.zx",
        },
        .{
            .owner = "/abs/cart.state.zx",
            .source = counter_state_source,
            .code = "module",
            .fragment = ".state.zx",
        },
        .{
            .owner = "missing_import.state.zx",
            .source =
            \\export default createState({
            \\    name: "x",
            \\    initialState: { value: 0 }
            \\})
            ,
            .code = "contract",
            .fragment = "std:state",
        },
        .{
            .owner = "default_import.state.zx",
            .source =
            \\import createState from "std:state"
            \\export default createState({
            \\    name: "x",
            \\    initialState: { value: 0 }
            \\})
            ,
            .code = "contract",
            .fragment = "default imports",
        },
        .{
            .owner = "fn_export.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export type Input = u64
            \\export type Output = u64
            \\export default function (in: Input): Output { return in }
            ,
            .code = "contract",
            .fragment = "not a default function",
        },
        .{
            .owner = "empty.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export type Only = { a: u64 }
            ,
            .code = "contract",
            .fragment = "at least one createState",
        },
        .{
            .owner = "mixed.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export default createState({ name: "a", initialState: { v: 0 } })
            \\export const b = createState({ name: "b", initialState: { v: 1 } })
            ,
            .code = "contract",
            .fragment = "cannot mix export default",
        },
        .{
            .owner = "dup_slice.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export const a = createState({ name: "same", initialState: { v: 0 } })
            \\export const b = createState({ name: "same", initialState: { v: 1 } })
            ,
            .code = "name",
            .fragment = "duplicate state slice name",
        },
        .{
            .owner = "bad_name.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export default createState({ name: "bad.name", initialState: { v: 0 } })
            ,
            .code = "naming",
            .fragment = "valid identifier",
        },
        .{
            .owner = "missing_initial.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export default createState({ name: "a" })
            ,
            .code = "contract",
            .fragment = "initialState",
        },
        .{
            .owner = "unknown_prop.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export default createState({ name: "a", initialState: { v: 0 }, extra: 1 })
            ,
            .code = "syntax",
            .fragment = "unknown createState property",
        },
        .{
            .owner = "dup_reducer.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export default createState({
            \\    name: "a",
            \\    initialState: { v: 0 },
            \\    reducers: {
            \\        inc: state => { state.v += 1 },
            \\        inc: state => { state.v += 2 }
            \\    }
            \\})
            ,
            .code = "name",
            .fragment = "duplicate reducer name",
        },
        .{
            .owner = "scalar_init.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\const initial: u64 = 42
            \\export default createState({ name: "a", initialState: initial })
            ,
            .code = "contract",
            .fragment = "object type",
        },
        .{
            .owner = "inline_scalar.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export default createState({ name: "a", initialState: 42 })
            ,
            .code = "contract",
            .fragment = "object type",
        },
        .{
            .owner = "bad_reducer_body.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export default createState({
            \\    name: "a",
            \\    initialState: { v: 0 },
            \\    reducers: {
            \\        inc: state => { state.v += 1; }
            \\    }
            \\})
            ,
            .code = "syntax",
            .fragment = "semicolons",
        },
        .{
            .owner = "type_mismatch.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export type A = { a: u64 }
            \\export type B = { b: string }
            \\const init_a: A = { a: 1 }
            \\export default createState<B>({ name: "a", initialState: init_a })
            ,
            .code = "type",
            .fragment = "does not match",
        },
    };

    for (cases) |case| {
        var res = try rx_analysis.app_state.analyze(allocator, .{
            .owner = case.owner,
            .source = case.source,
        });

        defer res.deinit();

        if (res.value != .diagnostic) {
            std.debug.print("expected diagnostic ({s}) for {s}, but succeeded\n", .{ case.code, case.owner });

            return error.TestExpectedDiagnostic;
        }

        if (!std.mem.eql(u8, case.code, res.value.diagnostic.code) or std.mem.indexOf(u8, res.value.diagnostic.message, case.fragment) == null) {
            std.debug.print(
                "case {s}: got ({s}): {s}; expected ({s}) containing {s}\n",
                .{ case.owner, res.value.diagnostic.code, res.value.diagnostic.message, case.code, case.fragment },
            );
        }

        try std.testing.expectEqualStrings(case.code, res.value.diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, res.value.diagnostic.message, case.fragment) != null);
    }
}

test "createState resolves imported type aliases across state fields and reducer payloads" {
    const allocator = std.testing.allocator;

    const model_source =
        \\export type Entry = {
        \\    id: u64,
        \\    name: string
        \\}
        \\
    ;
    var parsed_model = try compiler.parse(allocator, model_source, "model.zx");

    defer parsed_model.deinit();

    try std.testing.expect(parsed_model.value == .parsed);

    var analyzed_model = try compiler.analyze(allocator, parsed_model.value.parsed);

    defer analyzed_model.deinit();

    try std.testing.expect(analyzed_model.value == .ir);

    const state_source =
        \\import { createState } from "std:state"
        \\import type { Entry } from "./model"
        \\
        \\export type Catalog = {
        \\    entries: Entry[],
        \\    total: u64
        \\}
        \\
        \\const initial: Catalog = {
        \\    entries: [],
        \\    total: 0
        \\}
        \\
        \\export default createState({
        \\    name: "catalog",
        \\    initialState: initial,
        \\    reducers: {
        \\        added: (state, entry: Entry) => {
        \\            const [entries, _] = state.entries.push(entry)
        \\            state.entries = entries
        \\            state.total += 1
        \\        }
        \\    }
        \\})
        \\
    ;

    var res = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "catalog.state.zx",
        .source = state_source,
        .types = analyzed_model.value.ir.types,
        .aliases = analyzed_model.value.ir.exports,
    });

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print("unexpected alias diag ({s}): {s}\n", .{ res.value.diagnostic.code, res.value.diagnostic.message });
    }

    try std.testing.expect(res.value == .analyzed);
    try std.testing.expectEqual(@as(usize, 1), res.value.analyzed.slices[0].reducers.len);
    try std.testing.expectEqual(analyzed_model.value.ir.exports[0].type_id, res.value.analyzed.slices[0].reducers[0].payload_type.?);
    try std.testing.expect(try compiler.validateIr(allocator, res.value.analyzed.definition.objects[0].initial) == null);
}

test "createState reducers compile to pure loop-free ZX programs and emit valid Zig" {
    const allocator = std.testing.allocator;

    var result = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "cart/cart.state.zx",
        .source = cart_state_source,
    });

    defer result.deinit();

    try std.testing.expect(result.value == .analyzed);

    const slice = result.value.analyzed.slices[0];

    try std.testing.expectEqual(@as(usize, 3), slice.reducers.len);

    for (slice.reducers) |red| {
        try std.testing.expectEqual(@as(usize, 0), red.program.stores.count());
        try std.testing.expectEqual(slice.state_type, red.program.output_type);
        try std.testing.expect(try compiler.validateIr(allocator, red.program) == null);

        for (red.program.expressions.kinds) |kind| {
            try std.testing.expect(kind != .Iteration);
        }

        const code = try compiler.zig.emit(allocator, red.program);

        defer allocator.free(code);

        try std.testing.expect(code.len > 0);
    }

    const branched_source =
        \\import { createState } from "std:state"
        \\
        \\export type Counter = {
        \\    value: u64
        \\}
        \\
        \\export default createState<Counter>({
        \\    name: "counter",
        \\    initialState: { value: 0 },
        \\    reducers: {
        \\        addIfPositive: (state, delta: u64) => {
        \\            if (delta > 0) {
        \\                state.value += delta
        \\            }
        \\        }
        \\    }
        \\})
        \\
    ;

    var branched = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "counter.state.zx",
        .source = branched_source,
    });

    defer branched.deinit();

    if (branched.value == .diagnostic) {
        std.debug.print("branched diag ({s}): {s}\n", .{ branched.value.diagnostic.code, branched.value.diagnostic.message });
    }

    try std.testing.expect(branched.value == .analyzed);

    const branched_red = branched.value.analyzed.slices[0].reducers[0];

    try std.testing.expect(try compiler.validateIr(allocator, branched_red.program) == null);

    for (branched_red.program.expressions.kinds) |kind| {
        try std.testing.expect(kind != .Iteration);
    }

    const branched_zig = try compiler.zig.emit(allocator, branched_red.program);

    defer allocator.free(branched_zig);

    try std.testing.expect(branched_zig.len > 0);
}

test "createState reducer body type and field errors are diagnosed cleanly" {
    const allocator = std.testing.allocator;

    const bad_cases = [_]struct { owner: []const u8, source: []const u8, code: []const u8 }{
        .{
            .owner = "bad_type.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export type Counter = { value: u64 }
            \\export default createState<Counter>({
            \\    name: "counter",
            \\    initialState: { value: 0 },
            \\    reducers: {
            \\        broken: state => { state.value = "not_a_number" }
            \\    }
            \\})
            ,
            .code = "type_mismatch",
        },
        .{
            .owner = "bad_field.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\export type Counter = { value: u64 }
            \\export default createState<Counter>({
            \\    name: "counter",
            \\    initialState: { value: 0 },
            \\    reducers: {
            \\        broken: state => { state.missing = 1 }
            \\    }
            \\})
            ,
            .code = "name",
        },
    };

    for (bad_cases) |case| {
        var res = try rx_analysis.app_state.analyze(allocator, .{
            .owner = case.owner,
            .source = case.source,
        });

        defer res.deinit();

        try std.testing.expect(res.value == .diagnostic);
        try std.testing.expectEqualStrings(case.code, res.value.diagnostic.code);
    }
}

test "createState analysis releases every failed allocation" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, analyzeCart, .{@as(u8, 0)});
}
