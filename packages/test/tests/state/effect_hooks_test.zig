const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

const fs_cap_d_zx =
    \\export declare capability Logger {
    \\    record(io, msg: string): void
    \\}
;

const counter_state_zx =
    \\import { createState } from "std:state"
    \\
    \\export type Counter = {
    \\    count: u64,
    \\    runs: u64,
    \\    last: string
    \\}
    \\
    \\export const counter = createState<Counter>({
    \\    name: "counter",
    \\    initialState: { count: 0, runs: 0, last: "" },
    \\    reducers: {
    \\        bumped: (state, delta: u64) => {
    \\            state.count += delta
    \\        }
    \\    }
    \\})
    \\
;

fn compileEffectProject(
    allocator: std.mem.Allocator,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
    native_interfaces: []const compiler.project.NativeInterface,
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
        .project = .{
            .entry = "",
            .native_interfaces = native_interfaces,
        },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "effect_hooks_test diagnostic ({s} at {s}:{d}:{d}): {s}\n",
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

    var bundle = try compiler.zig.emitModules(allocator, &analyzed);

    errdefer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(analyzed.arena.allocator(), contract.store_definitions, &contract.program, &.{});

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    return bundle;
}

fn expectDiagnostic(
    allocator: std.mem.Allocator,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
    native_interfaces: []const compiler.project.NativeInterface,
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
        .project = .{
            .entry = "",
            .native_interfaces = native_interfaces,
        },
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

test "S5b-1 positive: useEffect captures values, orders multiple effects, accesses state/ref/io, and lowers outbox codegen" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Args in={{ delta: u64, label: string }} out={u64} />
        \\    <State from="counter" as="c" />
        \\    <Transaction>
        \\        <Call fn="worker" in={$in} />
        \\        <Call fn="void_effect" in={$in.label} />
        \\    </Transaction>
        \\    <Call fn="value_only_effect" in={$ctx.worker} />
        \\    <Return value={$ctx.value_only_effect} />
        \\</Module>
    ;

    const worker_zx =
        \\import { useDispatch, useEffect, useRef, useState } from "std:state"
        \\import { record } from "zig:logger"
        \\
        \\import { counter } from "./counter.state"
        \\
        \\export type Input = {
        \\    delta: u64,
        \\    label: string
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [c, set_c] = useState(counter)
        \\
        \\    const dispatch = useDispatch()
        \\    const hits = useRef<u64>(0)
        \\    const note = in.label
        \\
        \\    set_c(d => {
        \\        d.count += in.delta
        \\    })
        \\
        \\    useEffect(() => {
        \\        hits.current += 1
        \\        record(note)
        \\    })
        \\
        \\    useEffect(() => {
        \\        dispatch(counter.actions.bumped(1))
        \\        set_c(d => {
        \\            d.runs += 1
        \\            d.last = note
        \\        })
        \\    })
        \\
        \\    return c.count + in.delta
        \\}
        \\
    ;

    const void_effect_zx =
        \\import { useEffect } from "std:state"
        \\import { record } from "zig:logger"
        \\
        \\export type Input = string
        \\
        \\export type Output = void
        \\
        \\export default function (in: Input): Output {
        \\    useEffect(() => record(in))
        \\}
        \\
    ;

    const value_only_effect_zx =
        \\import { useEffect } from "std:state"
        \\import { record } from "zig:logger"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    useEffect(() => {
        \\        record("done")
        \\    })
        \\
        \\    return in + 1
        \\}
        \\
    ;

    var bundle = try compileEffectProject(
        allocator,
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "worker.zx", .source = worker_zx },
            .{ .path = "void_effect.zx", .source = void_effect_zx },
            .{ .path = "value_only_effect.zx", .source = value_only_effect_zx },
        },
        &.{.{ .specifier = "zig:logger", .path = "logger.d.zx", .source = fs_cap_d_zx, .module = "logger" }},
    );

    defer bundle.deinit();

    var state_src: ?[]const u8 = null;

    for (bundle.modules) |mod| {
        if (std.mem.eql(u8, mod.name, "zxc_state")) state_src = mod.source;
    }

    const src = state_src orelse return error.MissingState;

    try std.testing.expect(std.mem.indexOf(u8, src, "drainTxEffects") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "EffectAdapter") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "queueEffectBox") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "runOrDeferEffect") != null);
}

test "S5b-1 negative: useEffect rejects invalid arity, return value, bindings, placements, hook ordering, and purity violations" {
    const allocator = std.testing.allocator;
    const basic_rx = "<Module><Args in={u64} out={u64} /><State from=\"counter\" as=\"c\" /><Call fn=\"bad\" in={$in} /><Return value={$ctx.bad} /></Module>";

    const bad_cases = [_]struct {
        src: []const u8,
        code: []const u8,
        substr: []const u8,
    }{
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const x = useEffect(() => {})
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "cannot be bound",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [x] = useEffect(() => {})
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "cannot be destructured",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    useEffect<u64>(() => {})
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "does not accept a type argument",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    useEffect()
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "expects a single zero-parameter callback",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    useEffect(in)
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "zero-parameter lambda",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    useEffect(x => {})
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "take zero parameters",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    useEffect(() => {
            \\        return 1
            \\    })
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "must return void",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    if (in > 0) {
            \\        useEffect(() => {})
            \\    }
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "top level of the function",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    loop({ i: 0 }, {
            \\        while: c => c.i < 1,
            \\        next: c => {
            \\            useEffect(() => {})
            \\            c.i += 1
            \\        }
            \\    })
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "top level of the function",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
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
            \\    useEffect(() => {})
            \\
            \\    return v
            \\}
            \\
            ,
            .code = "contract",
            .substr = "top level of the function",
        },
        .{
            .src =
            \\import { useEffect } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    if (in == 0) {
            \\        return 0
            \\    }
            \\
            \\    useEffect(() => {})
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "before any return statement",
        },
        .{
            .src =
            \\import { useEffect, useState } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    useEffect(() => {
            \\        const [c, _] = useState(counter)
            \\
            \\        const x = c.count
            \\    })
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "top level of the function",
        },
        .{
            .src =
            \\import { useEffect, useRef } from "std:state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    useEffect(() => {
            \\        const r = useRef<u64>(0)
            \\
            \\        r.current += 1
            \\    })
            \\
            \\    return in
            \\}
            \\
            ,
            .code = "contract",
            .substr = "top level of the function",
        },
        .{
            .src =
            \\import { useEffect, useState } from "std:state"
            \\
            \\import { counter } from "./counter.state"
            \\
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c, set_c] = useState(counter)
            \\
            \\    set_c(d => {
            \\        useEffect(() => {})
            \\        d.count += in
            \\    })
            \\
            \\    return c.count
            \\}
            \\
            ,
            .code = "contract",
            .substr = "top level of the function",
        },
    };

    for (bad_cases) |case| {
        try expectDiagnostic(
            allocator,
            &.{.{ .path = "main.rx", .text = basic_rx }},
            &.{
                .{ .path = "counter.state.zx", .source = counter_state_zx },
                .{ .path = "bad.zx", .source = case.src },
            },
            &.{},
            case.code,
            case.substr,
        );
    }

    var bad_reducer = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "bad_effect_reducer.state.zx",
        .source =
        \\import { createState, useEffect } from "std:state"
        \\
        \\export const bad = createState({
        \\    name: "bad",
        \\    initialState: { v: 0 },
        \\    reducers: {
        \\        tap: state => {
        \\            useEffect(() => {})
        \\            state.v += 1
        \\        }
        \\    }
        \\})
        \\
        ,
    });

    defer bad_reducer.deinit();

    try std.testing.expect(bad_reducer.value == .diagnostic);

    var bad_selector = try rx_analysis.app_state.analyze(allocator, .{
        .owner = "bad_effect_selector.state.zx",
        .source =
        \\import { createSelector, createState, useEffect } from "std:state"
        \\
        \\export const bad = createState({
        \\    name: "bad",
        \\    initialState: { v: 0 }
        \\})
        \\
        \\export const select_v = createSelector(bad, s => {
        \\    useEffect(() => {})
        \\
        \\    return s.v
        \\})
        \\
        ,
    });

    defer bad_selector.deinit();

    try std.testing.expect(bad_selector.value == .diagnostic);
}
