const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

const CompileReport = struct {
    bundle: []u8,
    fn_names: [][]const u8,
    fn count(self: CompileReport, sub: []const u8) usize {
        var hits: usize = 0;

        for (self.fn_names) |name| {
            if (std.mem.indexOf(u8, name, sub) != null) hits += 1;
        }

        return hits;
    }
    fn dumpNames(self: CompileReport) void {
        for (self.fn_names, 0..) |name, i| {
            std.debug.print("fn[{d}]: {s}\n", .{ i, name });
        }
    }

    fn deinit(self: CompileReport, allocator: std.mem.Allocator) void {
        allocator.free(self.bundle);

        for (self.fn_names) |name| allocator.free(name);

        allocator.free(self.fn_names);
    }
};

fn compileAndValidateMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
) !CompileReport {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);

    defer {
        for (parsed_list) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods_list: std.ArrayList(rx.ModuleSource) = .empty;

    defer mods_list.deinit(allocator);

    var stores_list: std.ArrayList(rx.ModuleSource) = .empty;

    defer stores_list.deinit(allocator);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);

        errdefer {
            for (parsed_list[0 .. i + 1]) |*p| p.deinit();
        }

        try std.testing.expect(parsed_list[i].value == .node);

        const target_list = if (std.mem.endsWith(u8, spec.path, ".store.rx")) &stores_list else &mods_list;

        try target_list.append(allocator, .{ .path = spec.path, .node = parsed_list[i].value.node });
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = entry,
        .modules = mods_list.items,
        .stores = stores_list.items,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected multi-root diagnostic ({s} at {s}:{d}:{d}): {s}\n",
            .{
                result.value.diagnostic.code,
                result.value.diagnostic.path,
                result.value.diagnostic.location.line,
                result.value.diagnostic.location.column,
                result.value.diagnostic.message,
            },
        );
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    if (try compiler.validateIr(allocator, contract.program)) |issue| {
        std.debug.print("validateIr failure ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.InvalidIr;
    }

    const names = try allocator.alloc([]const u8, contract.program.functions.files.len);

    errdefer allocator.free(names);

    for (contract.program.functions.files, 0..) |f, i| {
        names[i] = try allocator.dupe(u8, f);
    }

    const bundle = try compiler.zig.emitBundle(allocator, contract.program);

    defer bundle.deinit(allocator);

    try std.testing.expect(bundle.source.len > 0);

    return .{ .bundle = try allocator.dupe(u8, bundle.source), .fn_names = names };
}

fn expectDiagnosticMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
    expected_code: ?[]const u8,
    expected_substr: ?[]const u8,
) !void {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);

    defer {
        for (parsed_list) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods_list: std.ArrayList(rx.ModuleSource) = .empty;

    defer mods_list.deinit(allocator);

    var stores_list: std.ArrayList(rx.ModuleSource) = .empty;

    defer stores_list.deinit(allocator);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);

        errdefer {
            for (parsed_list[0 .. i + 1]) |*p| p.deinit();
        }

        try std.testing.expect(parsed_list[i].value == .node);

        const target_list = if (std.mem.endsWith(u8, spec.path, ".store.rx")) &stores_list else &mods_list;

        try target_list.append(allocator, .{ .path = spec.path, .node = parsed_list[i].value.node });
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = entry,
        .modules = mods_list.items,
        .stores = stores_list.items,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic for entry '{s}', but succeeded\n", .{entry});

        return error.TestExpectedDiagnostic;
    }

    if (expected_code) |code| {
        if (!std.mem.eql(u8, code, result.value.diagnostic.code)) {
            std.debug.print(
                "diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n",
                .{ code, result.value.diagnostic.code, result.value.diagnostic.message },
            );
        }

        try std.testing.expectEqualStrings(code, result.value.diagnostic.code);
    }

    if (expected_substr) |sub| {
        if (std.mem.indexOf(u8, result.value.diagnostic.message, sub) == null) {
            std.debug.print(
                "diagnostic message '{s}' missing substring '{s}'\n",
                .{ result.value.diagnostic.message, sub },
            );

            return error.TestExpectedSubstring;
        }
    }
}

const counter_state_zx =
    \\import { createSelector, createState } from "std:state"
    \\
    \\export type Counter = {
    \\    count: u64
    \\}
    \\
    \\export const counter = createState<Counter>({
    \\    name: "counter",
    \\    initialState: { count: 10 },
    \\    reducers: {
    \\        bumped: (state, delta: u64) => {
    \\            state.count += delta
    \\        }
    \\    }
    \\})
    \\
    \\export const get_count = createSelector(counter, s => s.count)
    \\
;

const metrics_state_zx =
    \\import { createState } from "std:state"
    \\
    \\export type Metrics = {
    \\    hits: u64
    \\}
    \\
    \\export default createState<Metrics>({
    \\    name: "metrics",
    \\    initialState: { hits: 1 },
    \\    reducers: {
    \\        hit: state => {
    \\            state.hits += 1
    \\        }
    \\    }
    \\})
    \\
;

const legacy_state_zx =
    \\import { createState } from "std:state"
    \\
    \\export type Legacy = {
    \\    ticks: u64
    \\}
    \\
    \\export default createState<Legacy>({
    \\    name: "legacy",
    \\    initialState: { ticks: 5 },
    \\    reducers: {}
    \\})
    \\
;

const inc_counter_zx =
    \\import { useState } from "std:state"
    \\
    \\import { counter } from "./counter.state"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const [snap, set_counter] = useState(counter)
    \\
    \\    set_counter(draft => {
    \\        draft.count += in
    \\    })
    \\
    \\    return snap.count + in
    \\}
    \\
;

const inc_metrics_zx =
    \\import { useState } from "std:state"
    \\
    \\import metrics from "./metrics.state"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const [snap, set_metrics] = useState(metrics)
    \\
    \\    set_metrics(draft => {
    \\        draft.hits += in
    \\    })
    \\
    \\    return snap.hits + in
    \\}
    \\
;

const read_legacy_zx =
    \\import { useState } from "std:state"
    \\
    \\import legacy from "./legacy.state"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const [snap, set_legacy] = useState(legacy)
    \\
    \\    set_legacy(draft => {
    \\        draft.ticks += in
    \\    })
    \\
    \\    return snap.ticks + in
    \\}
    \\
;

const pure_math_zx =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in * 2 + 1
    \\}
    \\
;

test "Single-owner configureState scopes its slice automatically while unowned slices stay on implicit root and pure siblings do not clone" {
    const allocator = std.testing.allocator;

    const single_roots_zx =
        \\import { configureState } from "std:state"
        \\
        \\import metrics from "./metrics.state"
        \\
        \\export const metrics_root = configureState({
        \\    slices: [metrics],
        \\    middleware: [],
        \\    preloadedState: null
        \\})
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <State from="metrics" as="metrics" />
        \\    <State from="legacy" as="legacy" />
        \\    <Call fn="inc_metrics" in={1} />
        \\    <Call fn="read_legacy" in={3} />
        \\    <Call fn="pure_math" in={$ctx.read_legacy} />
        \\    <Return value={$ctx.inc_metrics + $ctx.pure_math} />
        \\</Module>
    ;

    const report = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{ .path = "legacy.state.zx", .source = legacy_state_zx },
            .{ .path = "roots.state.zx", .source = single_roots_zx },
            .{ .path = "inc_metrics.zx", .source = inc_metrics_zx },
            .{ .path = "read_legacy.zx", .source = read_legacy_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
    );

    defer report.deinit(allocator);

    if (report.count("inc_metrics.zx::__root_") == 0) report.dumpNames();

    try std.testing.expect(report.count("inc_metrics.zx::__root_") >= 1);
    try std.testing.expectEqual(@as(usize, 0), report.count("read_legacy.zx::__root_"));
    try std.testing.expectEqual(@as(usize, 0), report.count("pure_math.zx::__root_"));
}

test "Multi-root Provider state={...} isolates shared slices across forwarding, Dispatch, $state getters, If shadowing, and Transaction" {
    const allocator = std.testing.allocator;

    const roots_zx =
        \\import { configureState } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\import metrics from "./metrics.state"
        \\
        \\export const root_a = configureState({ slices: [counter, metrics] })
        \\export const root_b = configureState({ slices: [counter] })
        \\
    ;

    const sub_rx =
        \\<Module>
        \\    <State from="counter" as="counter" />
        \\    <Call fn="inc_counter" in={$in} />
        \\    <Return value={$ctx.inc_counter} />
        \\</Module>
    ;

    const branch_rx =
        \\<Module>
        \\    <State from="counter" as="counter" />
        \\    <State from="roots" as="roots" />
        \\    <If on={$in}>
        \\        <Provider state={roots.root_b} />
        \\        <Call fn="inc_counter" in={4} />
        \\        <Return value={$ctx.inc_counter} />
        \\        <Else>
        \\            <Call fn="inc_counter" in={5} />
        \\            <Return value={$ctx.inc_counter} />
        \\        </Else>
        \\    </If>
        \\</Module>
    ;

    const main_rx =
        \\<Module>
        \\    <State from="counter" as="counter" />
        \\    <State from="roots" as="roots" />
        \\    <Provider state={roots.root_a} />
        \\    <Transaction>
        \\        <Dispatch action="counter.counter.bumped" payload={2} />
        \\        <Call module="sub.rx" in={3} />
        \\        <Call fn="pure_math" in={$state.counter.counter.count} />
        \\    </Transaction>
        \\    <Call module="branch.rx" in={true} />
        \\    <Provider state="roots.root_b" />
        \\    <Call fn="inc_counter" in={1} />
        \\    <Return value={$ctx.pure_math + $ctx.branch + $ctx.inc_counter} />
        \\</Module>
    ;

    const report = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "sub.rx", .text = sub_rx },
            .{ .path = "branch.rx", .text = branch_rx },
            .{ .path = "main.rx", .text = main_rx },
        },
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{ .path = "roots.state.zx", .source = roots_zx },
            .{ .path = "inc_counter.zx", .source = inc_counter_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
    );

    defer report.deinit(allocator);

    if (report.count("inc_counter.zx::__root_") < 2) report.dumpNames();

    try std.testing.expect(report.count("inc_counter.zx::__root_") >= 2);
    try std.testing.expectEqual(@as(usize, 0), report.count("pure_math.zx::__root_"));
}

test "Multi-root configureState and Provider state reject invalid imports, empty/duplicate/unknown slices, mixing, unknown roots, and unmounted multi-owner entry slices" {
    const allocator = std.testing.allocator;

    const dummy_rx =
        \\<Module>
        \\    <Call fn="pure_math" in={1} />
        \\    <Return value={$ctx.pure_math} />
        \\</Module>
    ;

    // 1. configureState not imported from std:state
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = dummy_rx }},
        &.{
            .{
                .path = "bad_root.state.zx",
                .source =
                \\import metrics from "./metrics.state"
                \\
                \\export const r = configureState({ slices: [metrics] })
                \\
                ,
            },
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "contract",
        "must be imported from \"std:state\"",
    );

    // 2. Empty slices: []
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = dummy_rx }},
        &.{
            .{
                .path = "empty_root.state.zx",
                .source =
                \\import { configureState } from "std:state"
                \\
                \\export const r = configureState({ slices: [] })
                \\
                ,
            },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "contract",
        "non-empty slices array",
    );

    // 3. Duplicate slice in same configureState
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = dummy_rx }},
        &.{
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{
                .path = "dup_root.state.zx",
                .source =
                \\import { configureState } from "std:state"
                \\
                \\import metrics from "./metrics.state"
                \\
                \\export const r = configureState({ slices: [metrics, metrics] })
                \\
                ,
            },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "contract",
        "duplicate slice",
    );

    // 4. Unknown slice reference
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = dummy_rx }},
        &.{
            .{
                .path = "unknown_slice_root.state.zx",
                .source =
                \\import { configureState } from "std:state"
                \\
                \\export const r = configureState({ slices: [missing] })
                \\
                ,
            },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "contract",
        "not a createState slice",
    );

    // 5. Mixing state with context/value or capability/with on <Provider>
    const valid_roots_zx =
        \\import { configureState } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\
        \\export const root_a = configureState({ slices: [counter] })
        \\export const root_b = configureState({ slices: [counter] })
        \\
    ;

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <State from="roots" as="roots" />
            \\    <Provider state={roots.root_a} capability="clock" />
            \\    <Call fn="pure_math" in={1} />
            \\    <Return value={$ctx.pure_math} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "roots.state.zx", .source = valid_roots_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "contract",
        "cannot mix",
    );

    // 6. Unknown root name in <Provider state={...} />
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <State from="roots" as="roots" />
            \\    <Provider state={roots.does_not_exist} />
            \\    <Call fn="pure_math" in={1} />
            \\    <Return value={$ctx.pure_math} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "roots.state.zx", .source = valid_roots_zx },
            .{ .path = "pure_math.zx", .source = pure_math_zx },
        },
        "capability",
        "unknown configureState root",
    );

    // 7. Multi-owner slice used at entry without <Provider state={...} />
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <State from="counter" as="counter" />
            \\    <Call fn="inc_counter" in={1} />
            \\    <Return value={$ctx.inc_counter} />
            \\</Module>
            ,
        }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "roots.state.zx", .source = valid_roots_zx },
            .{ .path = "inc_counter.zx", .source = inc_counter_zx },
        },
        "capability",
        "belongs to multiple configureState roots",
    );
}

test "Disjoint-root Parallel branches (Call, Task, Dispatch) pass while conflicting/nested-tx/legacy-Store writes are rejected" {
    const allocator = std.testing.allocator;

    const multi_roots_zx =
        \\import { configureState } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\import metrics from "./metrics.state"
        \\
        \\export const root_a = configureState({ slices: [counter] })
        \\export const root_b = configureState({ slices: [counter] })
        \\export const metrics_root = configureState({ slices: [metrics] })
        \\
    ;

    const read_counter_zx =
        \\import { useSelector } from "std:state"
        \\
        \\import { get_count } from "./counter.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const count = useSelector(get_count)
        \\
        \\    return count + in
        \\}
        \\
    ;

    const dispatch_counter_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="counter" />
        \\    <State from="roots" as="roots" />
        \\    <Provider state={roots.root_b} />
        \\    <Dispatch action="counter.counter.bumped" payload={2} />
        \\    <Call fn="read_counter" in={$in} />
        \\    <Return value={$ctx.read_counter} />
        \\</Module>
        \\
    ;

    const run_a_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="counter" />
        \\    <State from="roots" as="roots" />
        \\    <Provider state={roots.root_a} />
        \\    <Call fn="inc_counter" in={$in} />
        \\    <Return value={$ctx.inc_counter} />
        \\</Module>
        \\
    ;

    const run_b_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="counter" />
        \\    <State from="roots" as="roots" />
        \\    <Provider state={roots.root_b} />
        \\    <Call fn="inc_counter" in={$in} />
        \\    <Return value={$ctx.inc_counter} />
        \\</Module>
        \\
    ;

    const common_sources = &[_]ProjectSource{
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "roots.state.zx", .source = multi_roots_zx },
        .{ .path = "inc_counter.zx", .source = inc_counter_zx },
        .{ .path = "read_counter.zx", .source = read_counter_zx },
        .{ .path = "inc_metrics.zx", .source = inc_metrics_zx },
        .{ .path = "pure_math.zx", .source = pure_math_zx },
    };

    // 1. Disjoint-root <Parallel> with <Call> modules and <Task> (<Provider state={...}/>)
    var report = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "run_a.rx", .text = run_a_rx },
            .{ .path = "run_b.rx", .text = run_b_rx },
            .{
                .path = "main.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={u64} />
                \\    <State from="counter" as="counter" />
                \\    <State from="metrics" as="metrics" />
                \\    <State from="roots" as="roots" />
                \\    <Parallel>
                \\        <Call module="run_a.rx" in={$in} />
                \\        <Call module="run_b.rx" in={$in} />
                \\        <Task name="tm" out={$ctx.inc_metrics}>
                \\            <Provider state={roots.metrics_root} />
                \\            <Call fn="inc_metrics" in={$in} />
                \\        </Task>
                \\    </Parallel>
                \\    <Return value={$ctx.task.tm + $ctx.run_a} />
                \\</Module>
                ,
            },
        },
        common_sources,
    );

    report.deinit(allocator);

    var report_dispatch = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "run_a.rx", .text = run_a_rx },
            .{ .path = "dispatch_b.rx", .text = dispatch_counter_rx },
            .{
                .path = "main.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={u64} />
                \\    <State from="counter" as="counter" />
                \\    <State from="roots" as="roots" />
                \\    <Parallel>
                \\        <Call module="run_a.rx" in={1} />
                \\        <Call module="dispatch_b.rx" in={2} />
                \\    </Parallel>
                \\    <Return value={$ctx.dispatch_b} />
                \\</Module>
                ,
            },
        },
        common_sources,
    );

    report_dispatch.deinit(allocator);

    // 2. Same-root write/write conflict in <Parallel>
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "run_a.rx", .text = run_a_rx },
            .{
                .path = "main.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={u64} />
                \\    <State from="counter" as="counter" />
                \\    <State from="roots" as="roots" />
                \\    <Parallel>
                \\        <Call module="run_a.rx" in={$in} />
                \\        <Task name="tb" out={$ctx.inc_counter}>
                \\            <Provider state={roots.root_a} />
                \\            <Call fn="inc_counter" in={$in} />
                \\        </Task>
                \\    </Parallel>
                \\    <Return value={$ctx.task.tb} />
                \\</Module>
                ,
            },
        },
        common_sources,
        "contract",
        "concurrently write the same State root",
    );

    // 3. Same-root read/write conflict in <Parallel>
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "run_a.rx", .text = run_a_rx },
            .{
                .path = "main.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={u64} />
                \\    <State from="counter" as="counter" />
                \\    <State from="roots" as="roots" />
                \\    <Parallel>
                \\        <Call module="run_a.rx" in={$in} />
                \\        <Task name="tr" out={$ctx.read_counter}>
                \\            <Provider state={roots.root_a} />
                \\            <Call fn="read_counter" in={$in} />
                \\        </Task>
                \\    </Parallel>
                \\    <Return value={$ctx.task.tr} />
                \\</Module>
                ,
            },
        },
        common_sources,
        "contract",
        "concurrently read and write the same State root",
    );

    // 4. Writable <Parallel> inside <Transaction> (via called module) rejected
    const par_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="counter" />
        \\    <State from="roots" as="roots" />
        \\    <Parallel>
        \\        <Call module="run_a.rx" in={$in} />
        \\        <Call module="run_b.rx" in={$in} />
        \\    </Parallel>
        \\    <Return value={$ctx.run_a} />
        \\</Module>
        \\
    ;

    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{
            .{ .path = "run_a.rx", .text = run_a_rx },
            .{ .path = "run_b.rx", .text = run_b_rx },
            .{ .path = "par.rx", .text = par_rx },
            .{
                .path = "main.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={u64} />
                \\    <State from="counter" as="counter" />
                \\    <State from="roots" as="roots" />
                \\    <Transaction>
                \\        <Call module="par.rx" in={$in} />
                \\    </Transaction>
                \\    <Return value={$ctx.par} />
                \\</Module>
                ,
            },
        },
        common_sources,
        "unsupported",
        "cannot write State inside <Transaction>",
    );

    // 5. Legacy .store.rx is cleanly rejected
    try expectDiagnosticMulti(
        allocator,
        "main.rx",
        &.{
            .{
                .path = "legacy.store.rx",
                .text =
                \\<Store name="legacy" version={1}>
                \\    <Object name="box">
                \\        <Field name="n" type={u64} value={1} />
                \\    </Object>
                \\</Store>
                ,
            },
            .{
                .path = "main.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={u64} />
                \\    <Return value={$in} />
                \\</Module>
                ,
            },
        },
        &.{},
        "module",
        ".store.rx has been removed",
    );
}

fn compileStateAndValidateMulti(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
) !compiler.zig.ModuleBundle {
    var parsed_list = try allocator.alloc(rx.XmlResult, rx_specs.len);
    var parsed_len: usize = 0;

    defer {
        for (parsed_list[0..parsed_len]) |*p| p.deinit();

        allocator.free(parsed_list);
    }

    var mods = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    defer allocator.free(mods);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);
        parsed_len = i + 1;

        try std.testing.expect(parsed_list[i].value == .node);

        mods[i] = .{ .path = spec.path, .node = parsed_list[i].value.node };
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = entry,
        .modules = mods,
        .sources = sources,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected multi-root state diagnostic ({s} at {s}:{d}:{d}): {s}\n",
            .{
                result.value.diagnostic.code,
                result.value.diagnostic.path,
                result.value.diagnostic.location.line,
                result.value.diagnostic.location.column,
                result.value.diagnostic.message,
            },
        );
    }

    try std.testing.expect(result.value == .contract);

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

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    errdefer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(analyzed.arena.allocator(), contract.store_definitions, &contract.program, &.{});

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    return bundle;
}

fn runStateRunner(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    harness_src: []const u8,
) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "application.zig", .data = bundle.entry.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });

    for (bundle.modules) |mod| {
        const fname = try std.fmt.allocPrint(allocator, "{s}.zig", .{mod.name});

        defer allocator.free(fname);

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = fname, .data = mod.source });
    }

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = harness_src });

    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    try argv.appendSlice(allocator, &.{ "zig", "test", "-OReleaseSmall", "--dep", "application", "--dep", "zxc_state", "--dep", "zxc_abi", "-Mroot=runner.zig" });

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
        .timeout = .{ .duration = .{ .raw = .fromSeconds(90), .clock = .awake } },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("multi_root state runner failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.ChildProcessFailed;
    }
}

test "PW-1 container Provider state routes inner calls to root_b, restores root_a on exit, and preserves $ctx transparency" {
    const allocator = std.testing.allocator;

    const roots_zx =
        \\import { configureState } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\
        \\export const root_a = configureState({ slices: [counter] })
        \\export const root_b = configureState({ slices: [counter] })
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={void} out={{ inner_b: u64, outer_a: u64 }} />
        \\    <State from="counter" as="counter" />
        \\    <State from="roots" as="roots" />
        \\    <Provider state={roots.root_a}>
        \\        <Provider state={roots.root_b}>
        \\            <Call fn="inc_counter_b" in={5} />
        \\        </Provider>
        \\        <Call fn="inc_counter" in={2} />
        \\    </Provider>
        \\    <Return value={{ inner_b: $ctx.inc_counter_b, outer_a: $ctx.inc_counter }} />
        \\</Module>
    ;

    const sources = &[_]ProjectSource{
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "roots.state.zx", .source = roots_zx },
        .{ .path = "inc_counter.zx", .source = inc_counter_zx },
        .{ .path = "inc_counter_b.zx", .source = inc_counter_zx },
    };

    const report = try compileAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        sources,
    );

    defer report.deinit(allocator);

    try std.testing.expect(report.count("inc_counter.zx::__root_") >= 1);
    try std.testing.expect(report.count("inc_counter_b.zx::__root_") >= 1);

    var bundle = try compileStateAndValidateMulti(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        sources,
    );

    defer bundle.deinit();

    try runStateRunner(allocator, &bundle,
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "nested container Provider state isolates root_b and restores root_a" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const r1 = try req.execute({});
        \\        try std.testing.expectEqual(@as(u64, 15), r1.inner_b);
        \\        try std.testing.expectEqual(@as(u64, 12), r1.outer_a);
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const r2 = try req.execute({});
        \\        try std.testing.expectEqual(@as(u64, 20), r2.inner_b);
        \\        try std.testing.expectEqual(@as(u64, 14), r2.outer_a);
        \\    }
        \\}
    );
}
