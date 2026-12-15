const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

const read_zx =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in
    \\}
    \\
;

const counter_state_zx =
    \\import { createAction, createState } from "std:state"
    \\
    \\export type Counter = {
    \\    count: u64,
    \\    log: u64[]
    \\}
    \\
    \\export const ping = createAction<u64>("ping")
    \\export const notify_only = createAction<u64>("notify_only")
    \\export const pulse = createAction("pulse")
    \\
    \\export const counter = createState<Counter>({
    \\    name: "counter",
    \\    initialState: { count: 0, log: [] },
    \\    reducers: {
    \\        bumped: (state, delta: u64) => {
    \\            state.count += delta
    \\        },
    \\        pushed: (state, val: u64) => {
    \\            state.log = state.log.push(val).value
    \\        },
    \\        tick: state => {
    \\            state.count += 1
    \\        }
    \\    },
    \\    extraReducers: {
    \\        "ping": (state, val: u64) => {
    \\            state.count += val
    \\        }
    \\    }
    \\})
    \\
;

fn compileListenerProject(
    allocator: std.mem.Allocator,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
) !compiler.zig.ModuleBundle {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);
    var parsed_len: usize = 0;

    defer {
        for (parsed_list[0..parsed_len]) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods_list: std.ArrayList(rx.ModuleSource) = .empty;

    defer mods_list.deinit(allocator);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);
        parsed_len = i + 1;

        try std.testing.expect(parsed_list[i].value == .node);
        try mods_list.append(allocator, .{ .path = spec.path, .node = parsed_list[i].value.node });
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = mods_list.items,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "listener_hooks_test diagnostic ({s} at {s}:{d}:{d}): {s}\n",
            .{
                result.value.diagnostic.code,
                result.value.diagnostic.path,
                result.value.diagnostic.location.line,
                result.value.diagnostic.location.column,
                result.value.diagnostic.message,
            },
        );

        return error.UnexpectedDiagnostic;
    }

    const contract = result.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        std.debug.print("validateIr failure ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.InvalidIr;
    }

    var analyzed = compiler.AnalysisResult{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    defer analyzed.deinit();

    var bundle = compiler.zig.emitModules(allocator, &analyzed) catch |err| {
        std.debug.print("emitModules failed: {s}\n", .{@errorName(err)});

        return err;
    };

    errdefer bundle.deinit();

    const initializers = rx_analysis.store.collectInitializers(analyzed.arena.allocator(), contract.store_definitions, &contract.program, &.{}) catch |err| {
        std.debug.print("collectInitializers failed: {s}\n", .{@errorName(err)});

        return err;
    };

    compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers }) catch |err| {
        std.debug.print("store_initializers.append failed: {s}\n", .{@errorName(err)});

        return err;
    };

    compiler.zig.state.append(&bundle, .{ .analysis = &analyzed }) catch |err| {
        std.debug.print("state.append failed: {s}\n", .{@errorName(err)});

        return err;
    };

    return bundle;
}

fn expectDiagnostic(
    allocator: std.mem.Allocator,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
    expected_code: []const u8,
    expected_substr: []const u8,
) !void {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);
    var parsed_len: usize = 0;

    defer {
        for (parsed_list[0..parsed_len]) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods_list: std.ArrayList(rx.ModuleSource) = .empty;

    defer mods_list.deinit(allocator);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);
        parsed_len = i + 1;

        try std.testing.expect(parsed_list[i].value == .node);
        try mods_list.append(allocator, .{ .path = spec.path, .node = parsed_list[i].value.node });
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = mods_list.items,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic '{s}' ({s}), but succeeded\n", .{ expected_code, expected_substr });

        return error.TestExpectedDiagnostic;
    }

    if (!std.mem.eql(u8, expected_code, result.value.diagnostic.code)) {
        std.debug.print(
            "expected diagnostic '{s}' ({s}), got '{s}' at {s}:{d}:{d}: {s}\n",
            .{
                expected_code,
                expected_substr,
                result.value.diagnostic.code,
                result.value.diagnostic.path,
                result.value.diagnostic.location.line,
                result.value.diagnostic.location.column,
                result.value.diagnostic.message,
            },
        );
    }

    try std.testing.expectEqualStrings(expected_code, result.value.diagnostic.code);

    if (expected_substr.len != 0 and std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
        std.debug.print("expected substring '{s}', got '{s}'\n", .{ expected_substr, result.value.diagnostic.message });

        return error.TestUnexpectedDiagnosticMessage;
    }
}

test "S5b-2 positive: Emit with 0, 1, and multiple listeners compiles and emits cleanly" {
    const allocator = std.testing.allocator;

    const main_noop_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Emit event="unheard" value={$in} />
        \\    <Return value={$in + 1} />
        \\</Module>
    ;

    var bundle0 = try compileListenerProject(allocator, &.{.{ .path = "main.rx", .text = main_noop_rx }}, &.{});

    defer bundle0.deinit();

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="c" />
        \\    <Emit event="ready" value={$in} />
        \\    <Call fn="read" in={$state.c.counter.count} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    const notify_listener_zx =
        \\import { createListener, useDispatch } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\
        \\export const on_ready_first = createListener<u64>({
        \\    on: "ready",
        \\    run: val => {
        \\        const dispatch = useDispatch()
        \\
        \\        dispatch(counter.actions.pushed(val))
        \\    }
        \\})
        \\
        \\export const on_ready_second = createListener<u64>({
        \\    on: "ready",
        \\    run: v => {
        \\        const { bumped } = useDispatch(counter)
        \\
        \\        bumped(v)
        \\    }
        \\})
        \\
    ;

    var bundle1 = try compileListenerProject(
        allocator,
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "notify.listener.zx", .source = notify_listener_zx },
            .{ .path = "read.zx", .source = read_zx },
        },
    );

    defer bundle1.deinit();
}

test "S5b-2 positive: same-file .state.zx listeners, slice.actions targets, 0-arg, expression bodies, hookless helper, and RX Dispatch" {
    const allocator = std.testing.allocator;

    const same_file_state_zx =
        \\import { createAction, createListener, createState, useDispatch } from "std:state"
        \\
        \\export type Counter = {
        \\    count: u64,
        \\    log: u64[]
        \\}
        \\
        \\export const pulse = createAction("pulse")
        \\
        \\export const counter = createState<Counter>({
        \\    name: "counter",
        \\    initialState: { count: 0, log: [] },
        \\    reducers: {
        \\        bumped: (state, delta: u64) => {
        \\            state.count += delta
        \\        },
        \\        pushed: (state, val: u64) => {
        \\            state.log = state.log.push(val).value
        \\        }
        \\    }
        \\})
        \\
        \\export const on_pulse_expr = createListener({
        \\    on: pulse,
        \\    run: () => {
        \\        const dispatch = useDispatch()
        \\
        \\        dispatch(counter.actions.pushed(1))
        \\    }
        \\})
        \\
        \\export const on_bumped = createListener({
        \\    on: counter.actions.bumped,
        \\    run: delta => {
        \\        const dispatch = useDispatch()
        \\
        \\        dispatch(counter.actions.pushed(delta + 10))
        \\    }
        \\})
        \\
    ;

    const pure_helper_zx =
        \\export type Input = u64
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    if (in > 0) {
        \\        return
        \\    }
        \\}
        \\
    ;

    const hookless_listener_zx =
        \\import { createListener } from "std:state"
        \\
        \\import pureHelper from "./pure_helper"
        \\
        \\export const on_hookless = createListener<u64>({
        \\    on: "order:placed",
        \\    run: n => pureHelper(n)
        \\})
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="c" />
        \\    <Dispatch action="c.counter.bumped" payload={$in} />
        \\    <Emit event="order:placed" value={$in} />
        \\    <Call fn="worker" in={$in} />
        \\    <Call fn="read" in={$state.c.counter.count} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    const worker_zx =
        \\import { useDispatch, useEmit } from "std:state"
        \\
        \\import { pulse } from "./counter.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    const emit = useEmit()
        \\    const dispatch = useDispatch()
        \\
        \\    dispatch(pulse())
        \\
        \\    if (in > 0) {
        \\        emit("order:placed", in)
        \\    }
        \\}
        \\
    ;

    var bundle = try compileListenerProject(
        allocator,
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = same_file_state_zx },
            .{ .path = "pure_helper.zx", .source = pure_helper_zx },
            .{ .path = "hookless.listener.zx", .source = hookless_listener_zx },
            .{ .path = "worker.zx", .source = worker_zx },
            .{ .path = "read.zx", .source = read_zx },
        },
    );

    defer bundle.deinit();
}

test "S5b-2 positive: ZX useEmit in top-level/if/useEffect, bound destructured useDispatch, and chained DAG" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="c" />
        \\    <Transaction>
        \\        <Call fn="worker" in={$in} />
        \\    </Transaction>
        \\    <Call fn="read" in={$state.c.counter.count} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    const worker_zx =
        \\import { useDispatch, useEffect, useEmit } from "std:state"
        \\
        \\import { counter, notify_only, ping } from "./counter.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const emit = useEmit()
        \\    const dispatch = useDispatch()
        \\
        \\    const { bumped } = useDispatch(counter)
        \\
        \\    bumped(in)
        \\    dispatch(notify_only(in))
        \\
        \\    if (in > 0) {
        \\        emit("stepA", in)
        \\    }
        \\
        \\    useEffect(() => {
        \\        emit("afterEffect", in)
        \\        dispatch(ping(1))
        \\    })
        \\
        \\    return in
        \\}
        \\
    ;

    const chain_listener_zx =
        \\import { createListener, useDispatch, useEmit } from "std:state"
        \\
        \\import { counter, notify_only, ping } from "./counter.state"
        \\
        \\export const on_a = createListener<u64>({
        \\    on: "stepA",
        \\    run: v => {
        \\        const emit = useEmit()
        \\
        \\        emit("stepB", v + 1)
        \\    }
        \\})
        \\
        \\export const on_b = createListener<u64>({
        \\    on: "stepB",
        \\    run: v => {
        \\        const dispatch = useDispatch()
        \\
        \\        dispatch(ping(v + 2))
        \\    }
        \\})
        \\
        \\export const on_ping = createListener({
        \\    on: ping,
        \\    run: v => {
        \\        const dispatch = useDispatch()
        \\
        \\        dispatch(counter.actions.pushed(v))
        \\    }
        \\})
        \\
        \\export const on_notify = createListener({
        \\    on: notify_only,
        \\    run: v => {
        \\        const { pushed } = useDispatch(counter)
        \\
        \\        pushed(v + 100)
        \\    }
        \\})
        \\
        \\export const on_eff = createListener<u64>({
        \\    on: "afterEffect",
        \\    run: v => {
        \\        const dispatch = useDispatch()
        \\
        \\        dispatch(counter.actions.pushed(v + 200))
        \\    }
        \\})
        \\
    ;

    var bundle = try compileListenerProject(
        allocator,
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "worker.zx", .source = worker_zx },
            .{ .path = "chain.listener.zx", .source = chain_listener_zx },
            .{ .path = "read.zx", .source = read_zx },
        },
    );

    defer bundle.deinit();
}

test "S5b-2 cycle detection: rejects self-cycle, 2-node, 3-node, slice-action, and mixed action+event cycles" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="c" />
        \\    <Emit event="go" value={$in} />
        \\    <Call fn="read" in={$state.c.counter.count} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    ;

    const self_cycle =
        \\import { createListener, useEmit } from "std:state"
        \\
        \\export const on_self = createListener<u64>({
        \\    on: "go",
        \\    run: v => {
        \\        const emit = useEmit()
        \\
        \\        emit("go", v)
        \\    }
        \\})
        \\
    ;

    const two_node_cycle =
        \\import { createListener, useEmit } from "std:state"
        \\
        \\export const on_a = createListener<u64>({
        \\    on: "go",
        \\    run: v => {
        \\        const emit = useEmit()
        \\
        \\        emit("loopB", v)
        \\    }
        \\})
        \\
        \\export const on_b = createListener<u64>({
        \\    on: "loopB",
        \\    run: v => {
        \\        const emit = useEmit()
        \\
        \\        emit("go", v)
        \\    }
        \\})
        \\
    ;

    const three_node_cycle =
        \\import { createListener, useEmit } from "std:state"
        \\
        \\export const on_1 = createListener<u64>({
        \\    on: "go",
        \\    run: v => {
        \\        const emit = useEmit()
        \\
        \\        emit("hop2", v)
        \\    }
        \\})
        \\
        \\export const on_2 = createListener<u64>({
        \\    on: "hop2",
        \\    run: v => {
        \\        const emit = useEmit()
        \\
        \\        emit("hop3", v)
        \\    }
        \\})
        \\
        \\export const on_3 = createListener<u64>({
        \\    on: "hop3",
        \\    run: v => {
        \\        const emit = useEmit()
        \\
        \\        emit("go", v)
        \\    }
        \\})
        \\
    ;

    const mixed_cycle =
        \\import { createListener, useDispatch, useEmit } from "std:state"
        \\
        \\import { ping } from "./counter.state"
        \\
        \\export const on_ev = createListener<u64>({
        \\    on: "go",
        \\    run: v => {
        \\        const dispatch = useDispatch()
        \\
        \\        dispatch(ping(v))
        \\    }
        \\})
        \\
        \\export const on_ping = createListener({
        \\    on: ping,
        \\    run: v => {
        \\        const emit = useEmit()
        \\
        \\        emit("go", v)
        \\    }
        \\})
        \\
    ;

    const slice_action_cycle =
        \\import { createListener, useDispatch } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\
        \\export const on_bump = createListener({
        \\    on: counter.actions.bumped,
        \\    run: v => {
        \\        const { bumped } = useDispatch(counter)
        \\
        \\        bumped(v)
        \\    }
        \\})
        \\
    ;

    const cycle_cases = [_][]const u8{
        self_cycle,
        two_node_cycle,
        three_node_cycle,
        mixed_cycle,
        slice_action_cycle,
    };

    for (cycle_cases) |lst_src| {
        try expectDiagnostic(
            allocator,
            &.{.{ .path = "main.rx", .text = main_rx }},
            &.{
                .{ .path = "counter.state.zx", .source = counter_state_zx },
                .{ .path = "cycle.listener.zx", .source = lst_src },
                .{ .path = "read.zx", .source = read_zx },
            },
            "cycle",
            "cycle",
        );
    }
}

test "S5b-2 negative contracts: useEmit args, destructuring, bad emit args, lambda/private placement, and mismatched payloads" {
    const allocator = std.testing.allocator;

    const worker_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="c" />
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
    ;

    const ready_listener_zx =
        \\import { createListener, useDispatch } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\
        \\export const on_ready = createListener<u64>({
        \\    on: "ready",
        \\    run: v => {
        \\        const dispatch = useDispatch()
        \\
        \\        dispatch(counter.actions.pushed(v))
        \\    }
        \\})
        \\
    ;

    const bad_worker_cases = [_]struct {
        src: []const u8,
        code: []const u8,
        substr: []const u8,
    }{
        .{
            .src =
            \\import { useEmit } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const emit = useEmit(1)
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "takes no arguments",
        },
        .{
            .src =
            \\import { useEmit } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [emit] = useEmit()
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "bound to a const identifier",
        },
        .{
            .src =
            \\import { useEmit } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const emit = useEmit()
            \\    const name = "ready"
            \\
            \\    emit(name, in)
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "string literal",
        },
        .{
            .src =
            \\import { useEmit } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const emit = useEmit()
            \\
            \\    emit("", in)
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "cannot be empty",
        },
        .{
            .src =
            \\import { useEmit } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const emit = useEmit()
            \\
            \\    emit("ready")
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "payload argument",
        },
        .{
            .src =
            \\import { useEmit } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const emit = useEmit()
            \\
            \\    const ys = [1, 2].map(x => {
            \\        emit("ready", x)
            \\
            \\        return x
            \\    }).value
            \\
            \\    return ys[0]
            \\}
            \\
            ,
            .code = "capability",
            .substr = "inside a lambda",
        },
        .{
            .src =
            \\import { useEmit } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return helper(in)
            \\}
            \\
            \\function helper(v: u64): u64 {
            \\    const emit = useEmit()
            \\
            \\    emit("ready", v)
            \\
            \\    return v
            \\}
            \\
            ,
            .code = "contract",
            .substr = "top level of the function",
        },
    };

    for (bad_worker_cases) |tc| {
        try expectDiagnostic(
            allocator,
            &.{.{ .path = "main.rx", .text = worker_rx }},
            &.{
                .{ .path = "counter.state.zx", .source = counter_state_zx },
                .{ .path = "ready.listener.zx", .source = ready_listener_zx },
                .{ .path = "bad.zx", .source = tc.src },
            },
            tc.code,
            tc.substr,
        );
    }

    const mismatch_listener_zx =
        \\import { createListener } from "std:state"
        \\
        \\export const on_a = createListener<u64>({
        \\    on: "dup_ev",
        \\    run: v => {
        \\        const _ = v
        \\    }
        \\})
        \\
        \\export const on_b = createListener<string>({
        \\    on: "dup_ev",
        \\    run: s => {
        \\        const _ = s
        \\    }
        \\})
        \\
    ;

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Emit event="dup_ev" value={$in} />
        \\    <Return value={$in} />
        \\</Module>
    }},
        &.{.{ .path = "mismatch.listener.zx", .source = mismatch_listener_zx }},
        "contract",
        "conflicting payload types",
    );

    const bad_reducer_state_zx =
        \\import { createState, useEmit } from "std:state"
        \\
        \\export type Counter = {
        \\    count: u64
        \\}
        \\
        \\export const counter = createState<Counter>({
        \\    name: "counter",
        \\    initialState: { count: 0 },
        \\    reducers: {
        \\        bumped: (state, delta: u64) => {
        \\            const emit = useEmit()
        \\
        \\            emit("ready", delta)
        \\            state.count += delta
        \\        }
        \\    }
        \\})
        \\
    ;

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="c" />
        \\    <Call fn="read" in={$state.c.counter.count} />
        \\    <Return value={$ctx.read} />
        \\</Module>
    }},
        &.{
            .{ .path = "counter.state.zx", .source = bad_reducer_state_zx },
            .{ .path = "read.zx", .source = read_zx },
        },
        "name",
        "unknown imported function",
    );
}
