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

test "createState lowering produces Store.Definition and valid generated initializer" {
    const allocator = std.testing.allocator;

    var new_state = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "counter.state.zx",
        .source = counter_state_source,
    });

    defer new_state.deinit();

    try std.testing.expect(new_state.value == .analyzed);

    const new_def = new_state.value.analyzed.definition;

    try std.testing.expectEqualStrings("counter", new_def.name);
    try std.testing.expectEqual(@as(u32, 2), new_def.version);
    try std.testing.expectEqual(@as(usize, 1), new_def.objects.len);
    try std.testing.expectEqualStrings("counter", new_def.objects[0].name);

    const new_init = new_def.objects[0].initial;
    const new_obj = new_init.types.get(new_init.output_type).object;

    try std.testing.expectEqual(@as(usize, 2), new_obj.names.len);
    try std.testing.expectEqualStrings("label", new_obj.names[0]);
    try std.testing.expectEqualStrings("value", new_obj.names[1]);
    try std.testing.expectEqual(compiler.ir.Type{ .scalar = .string }, new_init.types.get(@fromBackingInt(new_obj.types[0])));
    try std.testing.expectEqual(compiler.ir.Type{ .scalar = .u64 }, new_init.types.get(@fromBackingInt(new_obj.types[1])));

    const new_zig = try compiler.zig.emit(allocator, new_init);

    defer allocator.free(new_zig);

    try std.testing.expect(new_zig.len > 0);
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

test "createAdapter with Map entities, custom selectId, extra fields, and selectors analyzes and validates cleanly" {
    const allocator = std.testing.allocator;

    const full_src =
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
        \\        addedOne: usersAdapter.addOne,
        \\        setOne: usersAdapter.setOne,
        \\        upsertedOne: usersAdapter.upsertOne,
        \\        addedMany: usersAdapter.addMany,
        \\        setMany: usersAdapter.setMany,
        \\        upsertedMany: usersAdapter.upsertMany,
        \\        replacedAll: usersAdapter.setAll,
        \\        removedOne: usersAdapter.removeOne,
        \\        removedMany: usersAdapter.removeMany,
        \\        clearedAll: usersAdapter.removeAll
        \\    }
        \\})
        \\
        \\export const {
        \\    selectIds,
        \\    selectEntities,
        \\    selectTotal,
        \\    selectAll,
        \\    selectById: selectUserById
        \\} = usersAdapter.getSelectors(users)
        \\
        \\export const directAll = usersAdapter.selectAll()
        \\
    ;

    var res = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "users.state.zx",
        .source = full_src,
    });

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print("full adapter diag ({s}): {s}\n", .{ res.value.diagnostic.code, res.value.diagnostic.message });
    }

    try std.testing.expect(res.value == .analyzed);

    const analyzed = res.value.analyzed;

    try std.testing.expectEqual(@as(usize, 1), analyzed.slices.len);
    try std.testing.expectEqual(@as(usize, 10), analyzed.slices[0].reducers.len);
    try std.testing.expectEqual(@as(usize, 6), analyzed.selectors.len);
    try std.testing.expect(analyzed.selectors[4].arg_type != null);

    for (analyzed.slices[0].reducers) |red| {
        try std.testing.expect(try compiler.validateIr(allocator, red.program) == null);

        const red_zig = try compiler.zig.emit(allocator, red.program);

        defer allocator.free(red_zig);

        try std.testing.expect(red_zig.len > 0);
    }

    for (analyzed.selectors) |sel| {
        try std.testing.expect(try compiler.validateIr(allocator, sel.program) == null);

        const sel_zig = try compiler.zig.emit(allocator, sel.program);

        defer allocator.free(sel_zig);

        try std.testing.expect(sel_zig.len > 0);
    }

    const custom_src =
        \\import { createAdapter, createState } from "std:state"
        \\
        \\export type Item = {
        \\    sku: u64,
        \\    title: string
        \\}
        \\
        \\export type CatalogState = {
        \\    ids: u64[],
        \\    entities: Map<u64, Item>,
        \\    label: string
        \\}
        \\
        \\const itemsAdapter = createAdapter<Item>({
        \\    selectId: item => item.sku
        \\})
        \\
        \\export const inferredCatalog = createState({
        \\    name: "inferredCatalog",
        \\    initialState: itemsAdapter.getInitialState({ label: "default" }),
        \\    reducers: {
        \\        upsert: itemsAdapter.upsertOne
        \\    }
        \\})
        \\
        \\export const typedCatalog = createState<CatalogState>({
        \\    name: "typedCatalog",
        \\    initialState: itemsAdapter.getInitialState({ label: "typed" }),
        \\    reducers: {
        \\        upsert: itemsAdapter.upsertOne
        \\    }
        \\})
        \\
        \\export const { selectById } = itemsAdapter.getSelectors(inferredCatalog)
        \\
    ;

    var custom_res = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "catalog.state.zx",
        .source = custom_src,
    });

    defer custom_res.deinit();

    if (custom_res.value == .diagnostic) {
        std.debug.print("custom adapter diag ({s} at {d}:{d}): {s}\n", .{ custom_res.value.diagnostic.code, custom_res.value.diagnostic.location.line, custom_res.value.diagnostic.location.column, custom_res.value.diagnostic.message });
    }

    try std.testing.expect(custom_res.value == .analyzed);
    try std.testing.expectEqual(@as(usize, 2), custom_res.value.analyzed.slices.len);
    try std.testing.expectEqual(@as(usize, 1), custom_res.value.analyzed.selectors.len);
}

test "createAdapter negative cases reject invalid imports, types, fields, and methods" {
    const allocator = std.testing.allocator;

    const bad_cases = [_]struct { source: []const u8, code: []const u8, fragment: []const u8 }{
        .{
            .source =
            \\import { createState } from "std:state"
            \\export type User = { id: string }
            \\const usersAdapter = createAdapter<User>()
            \\export default createState({
            \\    name: "u",
            \\    initialState: usersAdapter.getInitialState()
            \\})
            ,
            .code = "contract",
            .fragment = "must be imported from \"std:state\"",
        },
        .{
            .source =
            \\import { createAdapter, createState } from "std:state"
            \\const usersAdapter = createAdapter()
            \\export default createState({
            \\    name: "u",
            \\    initialState: { v: 0 }
            \\})
            ,
            .code = "contract",
            .fragment = "entity type argument",
        },
        .{
            .source =
            \\import { createAdapter, createState } from "std:state"
            \\const badAdapter = createAdapter<u64>()
            \\export default createState({
            \\    name: "u",
            \\    initialState: { v: 0 }
            \\})
            ,
            .code = "contract",
            .fragment = "must be an object type",
        },
        .{
            .source =
            \\import { createAdapter, createState } from "std:state"
            \\export type User = { name: string }
            \\const badAdapter = createAdapter<User>()
            \\export default createState({
            \\    name: "u",
            \\    initialState: { v: 0 }
            \\})
            ,
            .code = "contract",
            .fragment = "no matching id field",
        },
        .{
            .source =
            \\import { createAdapter, createState } from "std:state"
            \\export type Sample = { id: f64 }
            \\const badAdapter = createAdapter<Sample>()
            \\export default createState({
            \\    name: "u",
            \\    initialState: { v: 0 }
            \\})
            ,
            .code = "type_mismatch",
            .fragment = "valid Map key type",
        },
        .{
            .source =
            \\import { createAdapter, createState } from "std:state"
            \\export type User = { id: string }
            \\const badAdapter = createAdapter<User>({
            \\    selectId: item => "fixed"
            \\})
            \\export default createState({
            \\    name: "u",
            \\    initialState: { v: 0 }
            \\})
            ,
            .code = "contract",
            .fragment = "direct field selector",
        },
        .{
            .source =
            \\import { createAdapter, createState } from "std:state"
            \\export type User = { id: string }
            \\const usersAdapter = createAdapter<User>()
            \\export default createState({
            \\    name: "u",
            \\    initialState: usersAdapter.getInitialState(),
            \\    reducers: {
            \\        bad: usersAdapter.nope
            \\    }
            \\})
            ,
            .code = "contract",
            .fragment = "unknown createAdapter reducer method",
        },
        .{
            .source =
            \\import { createAdapter, createState } from "std:state"
            \\export type User = { id: string }
            \\const usersAdapter = createAdapter<User>()
            \\export const users = createState({
            \\    name: "users",
            \\    initialState: usersAdapter.getInitialState()
            \\})
            \\export const { selectNope } = usersAdapter.getSelectors(users)
            ,
            .code = "contract",
            .fragment = "unknown createAdapter selector method",
        },
    };

    for (bad_cases) |case| {
        var res = try rx_analysis.app_state.analyze(allocator, .{
            .owner = "bad_adapter.state.zx",
            .source = case.source,
        });

        defer res.deinit();

        try std.testing.expect(res.value == .diagnostic);
        try std.testing.expectEqualStrings(case.code, res.value.diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, res.value.diagnostic.message, case.fragment) != null);
    }
}

test "createState resolves struct type and enum imports from compiled .zxcir library across RX-only and ZX useState consumers" {
    const allocator = std.testing.allocator;

    const seed_types_zx =
        \\export enum Mode {
        \\    Slow,
        \\    Fast
        \\}
        \\
        \\export type RngSeed = { seed: u64, mode: Mode }
        \\
    ;

    var lib_res = try compiler.project.analyze(allocator, &.{.{ .path = "seed_types.zx", .source = seed_types_zx }}, .{
        .entry = "seed_types.zx",
        .root_dir = "/seed_lib",
    });

    defer lib_res.deinit();

    if (lib_res.value == .diagnostic) {
        std.debug.print(
            "unexpected seed_types diagnostic ({s}): {s}\n",
            .{ @tagName(lib_res.value.diagnostic.code), lib_res.value.diagnostic.message },
        );
    }

    try std.testing.expect(lib_res.value == .ir);

    var linked = try compiler.library.link(allocator, &.{
        .{ .name = "seed_types", .analysis = &lib_res },
    });

    defer linked.deinit();

    const dep = compiler.project.compiled.Library{
        .instance = "seed_lib@1",
        .artifact = "seed_lib.zxcir",
        .program = linked.program,
        .exports = linked.exports,
        .nominal_types = linked.nominal_types,
    };

    const packages = [_]compiler.project.Package{
        .{
            .specifier = "seed_lib",
            .compiled = .{
                .instance = "seed_lib@1",
                .artifact = "seed_lib.zxcir",
                .name = "seed_types",
            },
        },
    };
    const rng_state_zx =
        \\import { createState } from "std:state"
        \\import { Mode } from "seed_lib"
        \\
        \\import type { RngSeed } from "seed_lib"
        \\
        \\export type RngState = { cfg: RngSeed, mode: Mode, count: u64 }
        \\
        \\const initial: RngState = {
        \\    cfg: { seed: 42, mode: Mode.Fast },
        \\    mode: Mode.Fast,
        \\    count: 0
        \\}
        \\
        \\export default createState({ name: "rng", initialState: initial })
        \\
    ;

    const read_seed_zx =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1
        \\}
        \\
    ;

    const rx_only_main =
        \\<Module>
        \\    <Args in={void} out={u64} />
        \\    <State from="rng.state" as="rng" />
        \\
        \\    <Call fn="./read_seed" in={$state.rng.cfg.seed + $state.rng.count} />
        \\
        \\    <Return value={$ctx.read_seed} />
        \\</Module>
    ;

    var parsed_rx_only = try rx.parseXml(allocator, rx_only_main);

    defer parsed_rx_only.deinit();

    try std.testing.expect(parsed_rx_only.value == .node);

    var rx_only_res = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_rx_only.value.node }},
        .sources = &.{
            .{ .path = "rng.state.zx", .source = rng_state_zx },
            .{ .path = "read_seed.zx", .source = read_seed_zx },
        },
        .project = .{
            .entry = "main.rx",
            .packages = &packages,
            .compiled_libraries = &.{dep},
        },
    });

    defer rx_only_res.deinit();

    if (rx_only_res.value == .diagnostic) {
        std.debug.print(
            "unexpected rx-only compiled state diagnostic ({s}): {s}\n",
            .{ rx_only_res.value.diagnostic.code, rx_only_res.value.diagnostic.message },
        );
    }

    try std.testing.expect(rx_only_res.value == .contract);
    try std.testing.expect(try compiler.validateIr(allocator, rx_only_res.value.contract.program) == null);

    const rx_only_inits = try rx_analysis.store.collectInitializers(allocator, rx_only_res.value.contract.store_definitions, &rx_only_res.value.contract.program, &.{});

    defer allocator.free(rx_only_inits);

    try std.testing.expectEqual(@as(usize, 1), rx_only_inits.len);

    const rx_only_zig = try compiler.zig.emitBundle(allocator, rx_only_res.value.contract.program);

    defer rx_only_zig.deinit(allocator);

    try std.testing.expect(rx_only_zig.source.len > 0);

    const step_zx =
        \\import { useState } from "std:state"
        \\
        \\import rng from "./rng.state"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [snap, set_rng] = useState(rng)
        \\
        \\    set_rng(draft => {
        \\        draft.count += 1
        \\    })
        \\
        \\    return snap.cfg.seed + snap.count
        \\}
        \\
    ;

    const zx_main =
        \\<Module>
        \\    <Args in={void} out={u64} />
        \\    <State from="rng.state" as="rng" />
        \\
        \\    <Call fn="./step" />
        \\
        \\    <Return value={$ctx.step} />
        \\</Module>
    ;

    var parsed_zx = try rx.parseXml(allocator, zx_main);

    defer parsed_zx.deinit();

    try std.testing.expect(parsed_zx.value == .node);

    var zx_res = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_zx.value.node }},
        .sources = &.{
            .{ .path = "rng.state.zx", .source = rng_state_zx },
            .{ .path = "step.zx", .source = step_zx },
        },
        .project = .{
            .entry = "main.rx",
            .packages = &packages,
            .compiled_libraries = &.{dep},
        },
    });

    defer zx_res.deinit();

    if (zx_res.value == .diagnostic) {
        std.debug.print(
            "unexpected zx useState compiled state diagnostic ({s}): {s}\n",
            .{ zx_res.value.diagnostic.code, zx_res.value.diagnostic.message },
        );
    }

    try std.testing.expect(zx_res.value == .contract);
    try std.testing.expect(try compiler.validateIr(allocator, zx_res.value.contract.program) == null);

    const zx_inits = try rx_analysis.store.collectInitializers(allocator, zx_res.value.contract.store_definitions, &zx_res.value.contract.program, &.{});

    defer allocator.free(zx_inits);

    try std.testing.expectEqual(@as(usize, 1), zx_inits.len);

    const zx_zig = try compiler.zig.emitBundle(allocator, zx_res.value.contract.program);

    defer zx_zig.deinit(allocator);

    try std.testing.expect(zx_zig.source.len > 0);
}
