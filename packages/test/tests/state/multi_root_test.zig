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

    var mods = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    defer allocator.free(mods);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);

        errdefer {
            for (parsed_list[0 .. i + 1]) |*p| p.deinit();
        }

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

    var mods = try allocator.alloc(rx.ModuleSource, rx_specs.len);

    defer allocator.free(mods);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);

        errdefer {
            for (parsed_list[0 .. i + 1]) |*p| p.deinit();
        }

        try std.testing.expect(parsed_list[i].value == .node);

        mods[i] = .{ .path = spec.path, .node = parsed_list[i].value.node };
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = entry,
        .modules = mods,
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
    \\import { createState } from "std:state"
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
