const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const types_zx =
    \\export enum Mode {
    \\    Normal,
    \\    Boosted
    \\}
    \\
    \\export type Counter = {
    \\    count: u64,
    \\    mode: Mode
    \\}
    \\
;

const counter_state_zx =
    \\import { createAction, createSelector, createState } from "std:state"
    \\import { Mode } from "./types"
    \\import type { Counter } from "./types"
    \\
    \\export const counter = createState<Counter>({
    \\    name: "counter",
    \\    initialState: {
    \\        count: 2,
    \\        mode: Mode.Normal
    \\    },
    \\    reducers: {
    \\        added: (state, delta: u64) => {
    \\            state.count += delta
    \\            state.mode = Mode.Boosted
    \\        },
    \\        reset: state => {
    \\            state.count = 0
    \\            state.mode = Mode.Normal
    \\        }
    \\    },
    \\    extraReducers: {
    \\        "counter/reset_to": (state, target: u64) => {
    \\            state.count = target
    \\        },
    \\        "counter/clear": state => {
    \\            state.count = 0
    \\        }
    \\    }
    \\})
    \\
    \\export const reset_to = createAction<u64>("counter/reset_to")
    \\export const clear_all = createAction("counter/clear")
    \\export const select_double = createSelector(counter, s => s.count * 2)
    \\
;

const single_slice_selector_state_zx =
    \\import { createState, createSelector } from "std:state"
    \\
    \\export type Box = {
    \\    count: u64
    \\}
    \\
    \\export const box = createState<Box>({
    \\    name: "box",
    \\    initialState: { count: 4 },
    \\    reducers: {
    \\        bump: state => {
    \\            state.count += 1
    \\        }
    \\    }
    \\})
    \\
    \\export const select_tripled_plus_one = createSelector(s => {
    \\    const base = s.count + 1
    \\    return base * 3
    \\})
    \\
;

fn compileAndValidate(
    allocator: std.mem.Allocator,
    main_rx: []const u8,
    sources: []const ProjectSource,
) ![]u8 {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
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
    expected_code: []const u8,
    expected_substr: ?[]const u8,
) !void {
    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed_main.value.node }},
        .sources = sources,
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic '{s}' for {s}, but succeeded\n", .{ expected_code, main_rx });

        return error.TestExpectedDiagnostic;
    }

    if (!std.mem.eql(u8, expected_code, result.value.diagnostic.code)) {
        std.debug.print(
            "expected diagnostic code '{s}', got '{s}': {s}\n",
            .{ expected_code, result.value.diagnostic.code, result.value.diagnostic.message },
        );

        return error.TestExpectedDiagnosticCode;
    }

    if (expected_substr) |sub| {
        if (std.mem.indexOf(u8, result.value.diagnostic.message, sub) == null) {
            std.debug.print("expected '{s}' in diagnostic message: '{s}'\n", .{ sub, result.value.diagnostic.message });

            return error.TestExpectedDiagnosticMessage;
        }
    }
}

test "createSelector expression body and useSelector compile through Zig codegen" {
    const allocator = std.testing.allocator;

    const read_zx =
        \\import { useSelector } from "std:state"
        \\
        \\import { select_double } from "./counter.state"
        \\
        \\export type Input = { bias: u64 }
        \\
        \\export type Output = { total: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const doubled = useSelector(select_double)
        \\
        \\    return { total: doubled + in.bias }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="counter" as="counter" />
        \\    <Call fn="read" in={$in} />
        \\    <Return value={$ctx.read} />
        \\</Module>
        \\
    ;

    const zig_src = try compileAndValidate(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "read.zx", .source = read_zx },
    });

    defer allocator.free(zig_src);
}

test "implicit single-slice createSelector block body and typed useSelector in Parallel" {
    const allocator = std.testing.allocator;

    const calc_a_zx =
        \\import { useSelector } from "std:state"
        \\
        \\import { select_tripled_plus_one } from "./box.state"
        \\
        \\export type Input = { id: u64 }
        \\
        \\export type Output = { id: u64, score: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const score: u64 = useSelector(select_tripled_plus_one)
        \\
        \\    return { id: in.id, score }
        \\}
        \\
    ;

    const calc_b_zx =
        \\import { useSelector } from "std:state"
        \\
        \\import { select_tripled_plus_one } from "./box.state"
        \\
        \\export type Input = { id: u64 }
        \\
        \\export type Output = { id: u64, score: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const score: u64 = useSelector(select_tripled_plus_one)
        \\
        \\    return { id: in.id, score }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="box" as="box" />
        \\    <Parallel>
        \\        <Call fn="calc_a" in={{ id: $in.a }} />
        \\        <Call fn="calc_b" in={{ id: $in.b }} />
        \\    </Parallel>
        \\    <Return value={{ first: $ctx.calc_a.score, second: $ctx.calc_b.score }} />
        \\</Module>
        \\
    ;

    const zig_src = try compileAndValidate(allocator, main_rx, &.{
        .{ .path = "box.state.zx", .source = single_slice_selector_state_zx },
        .{ .path = "calc_a.zx", .source = calc_a_zx },
        .{ .path = "calc_b.zx", .source = calc_b_zx },
    });

    defer allocator.free(zig_src);
}

test "useDispatch destructured aliased chained with useState and branches" {
    const allocator = std.testing.allocator;

    const update_zx =
        \\import { useDispatch, useSelector, useState } from "std:state"
        \\
        \\import { counter, select_double } from "./counter.state"
        \\
        \\export type Input = { delta: u64, reset_first: bool, early: bool }
        \\
        \\export type Output = { before_double: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const [snapshot, set_counter] = useState(counter)
        \\
        \\    const before_double = useSelector(select_double)
        \\
        \\    const { added: add_delta, reset } = useDispatch(counter)
        \\
        \\    if (in.early) {
        \\        reset()
        \\
        \\        return { before_double }
        \\    }
        \\
        \\    if (in.reset_first) {
        \\        set_counter({ ...snapshot, count: 1 })
        \\    }
        \\
        \\    add_delta(in.delta)
        \\
        \\    return { before_double }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="counter" as="counter" />
        \\    <Call fn="update" in={$in} />
        \\    <Return value={$ctx.update} />
        \\</Module>
        \\
    ;

    const zig_src = try compileAndValidate(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "update.zx", .source = update_zx },
    });

    defer allocator.free(zig_src);
}

test "useDispatch generic dispatches slice.actions and createAction extraReducers across files" {
    const allocator = std.testing.allocator;

    const actions_state_zx =
        \\import { createAction } from "std:state"
        \\
        \\export const external_set = createAction<u64>("shared/external_set")
        \\export const external_clear = createAction("shared/external_clear")
        \\
    ;

    const target_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Target = {
        \\    count: u64
        \\}
        \\
        \\export const target = createState<Target>({
        \\    name: "target",
        \\    initialState: { count: 0 },
        \\    reducers: {
        \\        bump: (state, n: u64) => {
        \\            state.count += n
        \\        },
        \\        zero: state => {
        \\            state.count = 0
        \\        }
        \\    },
        \\    extraReducers: {
        \\        "shared/external_set": (state, next: u64) => {
        \\            state.count = next
        \\        },
        \\        "shared/external_clear": state => {
        \\            state.count = 0
        \\        }
        \\    }
        \\})
        \\
    ;

    const act_zx =
        \\import { useDispatch } from "std:state"
        \\
        \\import { external_clear, external_set } from "./actions.state"
        \\import { target } from "./target.state"
        \\
        \\export type Input = { mode: u64, val: u64 }
        \\
        \\export type Output = { ok: bool }
        \\
        \\export default function (in: Input): Output {
        \\    const dispatch = useDispatch()
        \\
        \\    if (in.mode == 0) {
        \\        dispatch(target.actions.zero())
        \\    } else if (in.mode == 1) {
        \\        dispatch(target.actions.bump(in.val))
        \\    } else if (in.mode == 2) {
        \\        dispatch(external_set(in.val))
        \\    } else {
        \\        dispatch(external_clear())
        \\    }
        \\
        \\    return { ok: true }
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="target" as="target" />
        \\    <Call fn="act" in={$in} />
        \\    <Return value={$ctx.act} />
        \\</Module>
        \\
    ;

    const zig_src = try compileAndValidate(allocator, main_rx, &.{
        .{ .path = "actions.state.zx", .source = actions_state_zx },
        .{ .path = "target.state.zx", .source = target_state_zx },
        .{ .path = "act.zx", .source = act_zx },
    });

    defer allocator.free(zig_src);
}

test "hooks and capability rules reject invalid useSelector and useDispatch usage" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <State from="counter" as="counter" />
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
        \\
    ;

    // useSelector inside branch
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useSelector } from "std:state"
            \\
            \\import { select_double } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    if (in.x > 0) {
            \\        const v = useSelector(select_double)
            \\
            \\        return { y: v }
            \\    }
            \\
            \\    return { y: 0 }
            \\}
            \\
        },
    }, "contract", "useSelector must be called");

    // useDispatch in private helper
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    return { y: helper(in.x) }
            \\}
            \\
            \\function helper(v: u64): u64 {
            \\    const { added } = useDispatch(counter)
            \\
            \\    added(v)
            \\
            \\    return v
            \\}
            \\
        },
    }, "contract", "useDispatch");

    // Dispatcher called inside lambda
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const { added } = useDispatch(counter)
            \\
            \\    const xs: u64[] = [in.x]
            \\
            \\    const ys = xs.map(v => {
            \\        added(v)
            \\
            \\        return v
            \\    })
            \\
            \\    return { y: ys.length }
            \\}
            \\
        },
    }, "capability", "lambda");

    // Escaped action / selector / dispatcher values
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { select_double } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const ref = select_double
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "contract", "useSelector");

    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { reset_to } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const ref = reset_to
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "contract", "useDispatch");

    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const dispatch = useDispatch()
            \\    const ref = dispatch
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "contract", "cannot be used as a value");

    // Missing <State> capability in RX
    const missing_state_rx =
        \\<Module>
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
        \\
    ;

    try expectDiagnostic(allocator, missing_state_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { reset_to } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const dispatch = useDispatch()
            \\
            \\    dispatch(reset_to(in.x))
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "capability", "<State>");

    // <Parallel> conflicting same-slice write with useDispatch
    const parallel_write_rx =
        \\<Module>
        \\    <State from="counter" as="counter" />
        \\    <Parallel>
        \\        <Task name="a" out={$ctx.bad}>
        \\            <Call fn="bad" in={$in} />
        \\        </Task>
        \\        <Task name="b" out={$ctx.bad}>
        \\            <Call fn="bad" in={$in} />
        \\        </Task>
        \\    </Parallel>
        \\    <Return value={$ctx.task.a} />
        \\</Module>
        \\
    ;

    try expectDiagnostic(allocator, parallel_write_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const { added } = useDispatch(counter)
            \\
            \\    added(in.x)
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "contract", "concurrently write the same State root slice");
}

test "selector and dispatch diagnostics cover unknown names payload mismatches multi-slice and missing imports" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <State from="counter" as="counter" />
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
        \\
    ;

    // Unknown exported state member
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useSelector } from "std:state"
            \\
            \\import { does_not_exist } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "module", "unknown exported state member");

    // Unknown reducer in useDispatch(slice)
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const { missing } = useDispatch(counter)
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "contract", "unknown reducer");

    // Unknown reducer in dispatch(slice.actions.missing())
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const dispatch = useDispatch()
            \\
            \\    dispatch(counter.actions.missing())
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "contract", "unknown reducer");

    // Payload arity mismatch
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const { added } = useDispatch(counter)
            \\
            \\    added()
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "contract", "payload argument count mismatch");

    // Payload type mismatch
    try expectDiagnostic(allocator, main_rx, &.{
        .{ .path = "types.zx", .source = types_zx },
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "bad.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const { added } = useDispatch(counter)
            \\
            \\    added("bad")
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "type_mismatch", null);

    // Multi-slice writes: useDispatch(a) + useState(b) and single createAction matched by extraReducers on 2 slices
    const two_slices_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Pair = { v: u64 }
        \\
        \\export const first = createState<Pair>({
        \\    name: "first",
        \\    initialState: { v: 1 },
        \\    reducers: {
        \\        inc: state => { state.v += 1 }
        \\    }
        \\})
        \\
        \\export const second = createState<Pair>({
        \\    name: "second",
        \\    initialState: { v: 2 },
        \\    extraReducers: {
        \\        "both/bump": state => { state.v += 1 },
        \\        "both/add": (state, delta: u64) => { state.v += delta }
        \\    }
        \\})
        \\
    ;

    const two_slice_dup_state_zx =
        \\import { createAction, createState } from "std:state"
        \\
        \\export type Extra = { v: u64 }
        \\
        \\export const third = createState<Extra>({
        \\    name: "third",
        \\    initialState: { v: 3 },
        \\    extraReducers: {
        \\        "both/bump": state => { state.v += 2 },
        \\        "both/add": (state, delta: u64) => { state.v += delta * 2 }
        \\    }
        \\})
        \\
        \\export const bump_both = createAction("both/bump")
        \\export const add_both = createAction<u64>("both/add")
        \\
    ;

    const two_main_rx =
        \\<Module>
        \\    <State from="two" as="two" />
        \\    <Call fn="ok" in={$in} />
        \\    <Return value={$ctx.ok} />
        \\</Module>
        \\
    ;

    const mixed_zig = try compileAndValidate(allocator, two_main_rx, &.{
        .{ .path = "two.state.zx", .source = two_slices_state_zx },
        .{ .path = "ok.zx", .source =
            \\import { useDispatch, useState } from "std:state"
            \\
            \\import { first, second } from "./two.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const [_, set_second] = useState(second)
            \\    const { inc } = useDispatch(first)
            \\
            \\    inc()
            \\    set_second({ v: in.x })
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    });

    defer allocator.free(mixed_zig);

    const both_declared_rx =
        \\<Module>
        \\    <State from="two" as="two" />
        \\    <State from="dup" as="dup" />
        \\    <Call fn="ok" in={$in} />
        \\    <Return value={$ctx.ok} />
        \\</Module>
        \\
    ;

    const extra_multi_zig = try compileAndValidate(allocator, both_declared_rx, &.{
        .{ .path = "two.state.zx", .source = two_slices_state_zx },
        .{ .path = "dup.state.zx", .source = two_slice_dup_state_zx },
        .{ .path = "ok.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { add_both, bump_both } from "./dup.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const dispatch = useDispatch()
            \\
            \\    dispatch(bump_both())
            \\    dispatch(add_both(in.x + 1))
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    });

    defer allocator.free(extra_multi_zig);

    // Capability enforcement: createAction matched by extraReducers on undeclared second slice fails
    try expectDiagnostic(allocator, two_main_rx, &.{
        .{ .path = "two.state.zx", .source = two_slices_state_zx },
        .{ .path = "dup.state.zx", .source = two_slice_dup_state_zx },
        .{ .path = "ok.zx", .source =
            \\import { useDispatch } from "std:state"
            \\
            \\import { bump_both } from "./dup.state"
            \\
            \\export type Input = { x: u64 }
            \\
            \\export type Output = { y: u64 }
            \\
            \\export default function (in: Input): Output {
            \\    const dispatch = useDispatch()
            \\
            \\    dispatch(bump_both())
            \\
            \\    return { y: in.x }
            \\}
            \\
        },
    }, "capability", "not declared by <State>");

    // createSelector unknown slice
    const bad_sel_state_zx =
        \\import { createSelector, createState } from "std:state"
        \\
        \\export type C = { n: u64 }
        \\
        \\export const c = createState<C>({
        \\    name: "c",
        \\    initialState: { n: 0 }
        \\})
        \\
        \\export const bad_sel = createSelector(nope, s => s.n)
        \\
    ;

    const sel_main_rx =
        \\<Module>
        \\    <State from="bad" as="bad" />
        \\    <Return value={$in} />
        \\</Module>
        \\
    ;

    try expectDiagnostic(allocator, sel_main_rx, &.{
        .{ .path = "bad.state.zx", .source = bad_sel_state_zx },
    }, "contract", "unknown state slice referenced by createSelector");

    // Missing std:state import for createSelector and createAction
    const missing_sel_import_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type C = { n: u64 }
        \\
        \\export const c = createState<C>({
        \\    name: "c",
        \\    initialState: { n: 0 }
        \\})
        \\
        \\export const sel = createSelector(c, s => s.n)
        \\
    ;

    try expectDiagnostic(allocator, sel_main_rx, &.{
        .{ .path = "bad.state.zx", .source = missing_sel_import_state_zx },
    }, "contract", "createSelector must be imported from \"std:state\"");

    const missing_act_import_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export type C = { n: u64 }
        \\
        \\export const c = createState<C>({
        \\    name: "c",
        \\    initialState: { n: 0 }
        \\})
        \\
        \\export const act = createAction<u64>("c/set")
        \\
    ;

    try expectDiagnostic(allocator, sel_main_rx, &.{
        .{ .path = "bad.state.zx", .source = missing_act_import_state_zx },
    }, "contract", "createAction must be imported from \"std:state\"");
}
