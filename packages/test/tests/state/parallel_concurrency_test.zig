const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

fn compileStateProject(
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

    var mods_list: std.ArrayList(rx.ModuleSource) = .empty;

    defer mods_list.deinit(allocator);

    for (rx_specs, 0..) |spec, i| {
        parsed_list[i] = try rx.parseXml(allocator, spec.text);
        parsed_len = i + 1;

        try std.testing.expect(parsed_list[i].value == .node);
        try mods_list.append(allocator, .{ .path = spec.path, .node = parsed_list[i].value.node });
    }

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = entry,
        .modules = mods_list.items,
        .sources = sources,
        .project = .{ .entry = "" },
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "parallel_concurrency diagnostic ({s} at {s}:{d}:{d}): {s}\n",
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
        .project = .{ .entry = "" },
    });

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected diagnostic '{s}' ({s}), but succeeded\n", .{ expected_code, expected_substr });

        return error.TestExpectedDiagnostic;
    }

    if (!std.mem.eql(u8, expected_code, result.value.diagnostic.code)) {
        std.debug.print(
            "diagnostic code mismatch: expected '{s}', got '{s}' ({s})\n",
            .{ expected_code, result.value.diagnostic.code, result.value.diagnostic.message },
        );
    }

    try std.testing.expectEqualStrings(expected_code, result.value.diagnostic.code);

    if (std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
        std.debug.print("expected substring '{s}', got '{s}'\n", .{ expected_substr, result.value.diagnostic.message });

        return error.TestUnexpectedDiagnosticMessage;
    }
}

fn runZigHarnessWithOpt(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    opt_flag: []const u8,
    harness_name: []const u8,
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

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = harness_name, .data = harness_src });

    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    const root_arg = try std.fmt.allocPrint(allocator, "-Mroot={s}", .{harness_name});

    defer allocator.free(root_arg);

    try argv.appendSlice(allocator, &.{ "zig", "test", opt_flag, "--dep", "application", "--dep", "zxc_state", "--dep", "zxc_abi", root_arg });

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
        std.debug.print("harness {s} zig test failed:\n{s}\n{s}\n", .{ harness_name, run.stdout, run.stderr });

        return error.HarnessTestFailed;
    }

    if (std.mem.indexOf(u8, run.stderr, "[S5a MT State bench]") != null) {
        std.debug.print("{s}", .{run.stderr});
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
    \\    initialState: { count: 0 },
    \\    reducers: {
    \\        added: (state, delta: u64) => {
    \\            state.count += delta
    \\        }
    \\    }
    \\})
    \\
    \\export const select_count = createSelector(counter, s => s.count)
    \\
;

const metrics_state_zx =
    \\import { createSelector, createState } from "std:state"
    \\
    \\export type Metrics = {
    \\    total: u64,
    \\    batch: u64[]
    \\}
    \\
    \\export const metrics = createState<Metrics>({
    \\    name: "metrics",
    \\    initialState: {
    \\        total: 0,
    \\        batch: []
    \\    },
    \\    reducers: {
    \\        recorded: (state, step: u64) => {
    \\            state.total += step
    \\            state.batch = [
    \\                step,
    \\                step + 1,
    \\                step + 2,
    \\                step + 3,
    \\                step + 4,
    \\                step + 5,
    \\                step + 6,
    \\                step + 7
    \\            ]
    \\        }
    \\    }
    \\})
    \\
    \\export const select_metrics_total = createSelector(metrics, s => s.total)
    \\
;

const inc_counter_zx =
    \\import { useDispatch, useSelector } from "std:state"
    \\
    \\import { counter, select_count } from "./counter.state"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const before = useSelector(select_count)
    \\
    \\    const { added } = useDispatch(counter)
    \\
    \\    added(in)
    \\
    \\    return before
    \\}
    \\
;

const read_counter_zx =
    \\import { useSelector } from "std:state"
    \\
    \\import { select_count } from "./counter.state"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const count = useSelector(select_count)
    \\
    \\    return count + in
    \\}
    \\
;

const rec_metrics_zx =
    \\import { useDispatch, useSelector } from "std:state"
    \\
    \\import { metrics, select_metrics_total } from "./metrics.state"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const before = useSelector(select_metrics_total)
    \\
    \\    const { recorded } = useDispatch(metrics)
    \\
    \\    recorded(in)
    \\
    \\    return before
    \\}
    \\
;

test "S5a compile: same-root disjoint slices pass in Parallel while same-slice R-W, W-W, and >128 branches fail" {
    const allocator = std.testing.allocator;

    const roots_zx =
        \\import { configureState } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\import { metrics } from "./metrics.state"
        \\
        \\export const shared_root = configureState({ slices: [counter, metrics] })
        \\
    ;

    const base_sources = &[_]ProjectSource{
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "inc_counter.zx", .source = inc_counter_zx },
        .{ .path = "read_counter.zx", .source = read_counter_zx },
        .{ .path = "rec_metrics.zx", .source = rec_metrics_zx },
    };

    // 1. Default root disjoint slices (Call + Task+Dispatch)
    var default_ok = try compileStateProject(
        allocator,
        "main.rx",
        &.{
            .{
                .path = "sub_counter.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={u64} />
                \\    <State from="counter" as="counter" />
                \\    <Call fn="inc_counter" in={$in} />
                \\    <Return value={$ctx.inc_counter} />
                \\</Module>
                ,
            },
            .{
                .path = "main.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={{ c: u64, m: u64 }} />
                \\    <State from="counter" as="counter" />
                \\    <State from="metrics" as="metrics" />
                \\    <Parallel>
                \\        <Call module="sub_counter.rx" in={$in} />
                \\        <Task name="m_branch" out={$ctx.rec_metrics}>
                \\            <Call fn="rec_metrics" in={$in} />
                \\        </Task>
                \\    </Parallel>
                \\    <Return value={{ c: $ctx.sub_counter, m: $ctx.task.m_branch }} />
                \\</Module>
                ,
            },
        },
        base_sources,
    );

    default_ok.deinit();

    // 2. Same named configureState root disjoint slices
    var named_sources = [_]ProjectSource{
        .{ .path = "counter.state.zx", .source = counter_state_zx },
        .{ .path = "metrics.state.zx", .source = metrics_state_zx },
        .{ .path = "roots.state.zx", .source = roots_zx },
        .{ .path = "inc_counter.zx", .source = inc_counter_zx },
        .{ .path = "rec_metrics.zx", .source = rec_metrics_zx },
    };

    var named_ok = try compileStateProject(
        allocator,
        "main.rx",
        &.{
            .{
                .path = "main.rx",
                .text =
                \\<Module>
                \\    <Args in={u64} out={{ c: u64, m: u64 }} />
                \\    <State from="counter" as="counter" />
                \\    <State from="metrics" as="metrics" />
                \\    <State from="roots" as="roots" />
                \\    <Provider state={roots.shared_root} />
                \\    <Parallel>
                \\        <Call fn="inc_counter" in={$in} />
                \\        <Call fn="rec_metrics" in={$in} />
                \\    </Parallel>
                \\    <Return value={{ c: $ctx.inc_counter, m: $ctx.rec_metrics }} />
                \\</Module>
                ,
            },
        },
        &named_sources,
    );

    named_ok.deinit();

    // 3. Same slice W-W conflict in default Root
    try expectDiagnostic(
        allocator,
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <State from="counter" as="counter" />
            \\    <Parallel>
            \\        <Call fn="inc_counter" in={$in} />
            \\        <Task name="w2" out={$ctx.inc_counter}>
            \\            <Call fn="inc_counter" in={$in} />
            \\        </Task>
            \\    </Parallel>
            \\    <Return value={$ctx.inc_counter} />
            \\</Module>
            ,
        }},
        base_sources,
        "contract",
        "concurrently write the same State root slice",
    );

    // 4. Same slice R-W conflict in default Root
    try expectDiagnostic(
        allocator,
        &.{.{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args in={u64} out={u64} />
            \\    <State from="counter" as="counter" />
            \\    <Parallel>
            \\        <Call fn="inc_counter" in={$in} />
            \\        <Task name="r1" out={$ctx.read_counter}>
            \\            <Call fn="read_counter" in={$in} />
            \\        </Task>
            \\    </Parallel>
            \\    <Return value={$ctx.task.r1} />
            \\</Module>
            ,
        }},
        base_sources,
        "contract",
        "concurrently read and write the same State root slice",
    );

    // 5. > 128 Parallel branches reading State fails MAX_READER_SLOTS check
    var many_rx: std.ArrayList(u8) = .empty;

    defer many_rx.deinit(allocator);

    try many_rx.appendSlice(allocator, "<Module><Args in={u64} out={u64} /><State from=\"counter\" as=\"counter\" /><Parallel>\n");

    var bi: usize = 0;

    while (bi < 129) : (bi += 1) {
        var line_buf: [128]u8 = undefined;
        const line = try std.fmt.bufPrint(&line_buf, "  <Task name=\"b{d}\" out={{$ctx.read_counter}}><Call fn=\"read_counter\" in={{$in}} /></Task>\n", .{bi});

        try many_rx.appendSlice(allocator, line);
    }

    try many_rx.appendSlice(allocator, "</Parallel><Return value={$ctx.task.b0} /></Module>");

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = many_rx.items }},
        base_sources,
        "contract",
        "exceeds MAX_READER_SLOTS",
    );
}

test "S5a runtime: 128 concurrent reader slots succeed and 129th returns TooManyReaderSlots (single & multi root)" {
    const allocator = std.testing.allocator;

    const single_main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="counter" />
        \\    <Call fn="inc_counter" in={$in} />
        \\    <Return value={$ctx.inc_counter} />
        \\</Module>
    ;

    var single_bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = single_main_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "inc_counter.zx", .source = inc_counter_zx },
        },
    );

    defer single_bundle.deinit();

    const single_harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "single-root 128 reader slots + 129th TooManyReaderSlots + release recovery" {
        \\    var gpa: std.heap.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    var reqs: [128]State.Request = undefined;
        \\    var pinned: usize = 0;
        \\    defer {
        \\        for (reqs[0..pinned]) |*r| r.deinit();
        \\    }
        \\
        \\    while (pinned < 128) : (pinned += 1) {
        \\        reqs[pinned] = state.request();
        \\    }
        \\
        \\    try std.testing.expectEqual(@as(u64, 0), try reqs[0].execute(1));
        \\    try std.testing.expectEqual(@as(u64, 1), try reqs[127].execute(2));
        \\
        \\    var overflow = state.request();
        \\    defer overflow.deinit();
        \\    try std.testing.expectError(error.TooManyReaderSlots, overflow.execute(1));
        \\
        \\    reqs[0].deinit();
        \\    reqs[0] = state.request();
        \\    try std.testing.expectEqual(@as(u64, 3), try reqs[0].execute(4));
        \\}
    ;

    try runZigHarnessWithOpt(allocator, &single_bundle, "-OReleaseSmall", "s5a_single_slots_harness.zig", single_harness);

    const multi_roots_zx =
        \\import { configureState } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\import { metrics } from "./metrics.state"
        \\
        \\export const root_a = configureState({ slices: [counter] })
        \\export const root_b = configureState({ slices: [metrics] })
        \\
    ;

    const multi_main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="counter" />
        \\    <State from="metrics" as="metrics" />
        \\    <State from="roots" as="roots" />
        \\    <Task name="ta" out={$ctx.inc_counter}>
        \\        <Provider state={roots.root_a} />
        \\        <Call fn="inc_counter" in={$in} />
        \\    </Task>
        \\    <Task name="tb" out={$ctx.rec_metrics}>
        \\        <Provider state={roots.root_b} />
        \\        <Call fn="rec_metrics" in={$in} />
        \\    </Task>
        \\    <Return value={$ctx.task.ta + $ctx.task.tb} />
        \\</Module>
    ;

    var multi_bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = multi_main_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{ .path = "roots.state.zx", .source = multi_roots_zx },
            .{ .path = "inc_counter.zx", .source = inc_counter_zx },
            .{ .path = "rec_metrics.zx", .source = rec_metrics_zx },
        },
    );

    defer multi_bundle.deinit();

    const multi_harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "multi-root 128 reader slots + 129th TooManyReaderSlots + release recovery" {
        \\    var gpa: std.heap.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    var reqs: [128]State.Request = undefined;
        \\    var pinned: usize = 0;
        \\    defer {
        \\        for (reqs[0..pinned]) |*r| r.deinit();
        \\    }
        \\
        \\    while (pinned < 128) : (pinned += 1) {
        \\        reqs[pinned] = state.request();
        \\    }
        \\
        \\    try std.testing.expectEqual(@as(u64, 0), try reqs[0].execute(5));
        \\    try std.testing.expectEqual(@as(u64, 10), try reqs[127].execute(5));
        \\
        \\    var overflow = state.request();
        \\    defer overflow.deinit();
        \\    try std.testing.expectError(error.TooManyReaderSlots, overflow.execute(1));
        \\
        \\    reqs[5].deinit();
        \\    reqs[5] = state.request();
        \\    try std.testing.expectEqual(@as(u64, 20), try reqs[5].execute(3));
        \\}
    ;

    try runZigHarnessWithOpt(allocator, &multi_bundle, "-OReleaseSmall", "s5a_multi_slots_harness.zig", multi_harness);
}

test "S5a runtime stress & multithreaded benchmark: same-root disjoint-slice Parallel + 1/4/8-thread R/W throughput" {
    const allocator = std.testing.allocator;

    const bench_main_rx =
        \\<Module>
        \\    <Args in={{ mode: u64, val: u64 }} out={{ count: u64, total: u64 }} />
        \\    <State from="counter" as="counter" />
        \\    <State from="metrics" as="metrics" />
        \\    <If on={$in.mode == 0}>
        \\        <Parallel>
        \\            <Call fn="inc_counter" in={1} />
        \\            <Call fn="rec_metrics" in={$in.val} />
        \\        </Parallel>
        \\        <Return value={{ count: $ctx.inc_counter, total: $ctx.rec_metrics }} />
        \\        <Else>
        \\            <If on={$in.mode == 1}>
        \\                <Call fn="inc_counter" in={1} />
        \\                <Return value={{ count: $ctx.inc_counter, total: 0 }} />
        \\                <Else>
        \\                    <Call fn="read_counter" in={0} />
        \\                    <Return value={{ count: $ctx.read_counter, total: 0 }} />
        \\                </Else>
        \\            </If>
        \\        </Else>
        \\    </If>
        \\</Module>
    ;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = bench_main_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{ .path = "metrics.state.zx", .source = metrics_state_zx },
            .{ .path = "inc_counter.zx", .source = inc_counter_zx },
            .{ .path = "read_counter.zx", .source = read_counter_zx },
            .{ .path = "rec_metrics.zx", .source = rec_metrics_zx },
        },
    );

    defer bundle.deinit();

    const bench_harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\fn runThreadedBench(state: *State, comptime threads: usize, total_ops: usize) !u64 {
        \\    const per_thread = total_ops / threads;
        \\    var handles: [threads]std.Thread = undefined;
        \\    const Ctx = struct {
        \\        st: *State,
        \\        ops: usize,
        \\        fn worker(ctx: @This()) void {
        \\            var i: usize = 0;
        \\            while (i < ctx.ops) : (i += 1) {
        \\                var req = ctx.st.request();
        \\                defer req.deinit();
        \\                const mode: u64 = if (i % 4 == 0) 1 else 2;
        \\                _ = req.execute(.{ .mode = mode, .val = 1 }) catch unreachable;
        \\            }
        \\        }
        \\    };
        \\    const started = std.Io.Timestamp.now(std.testing.io, .awake);
        \\    const arg: Ctx = .{ .st = state, .ops = per_thread };
        \\    for (&handles) |*h| {
        \\        h.* = try std.Thread.spawn(.{}, Ctx.worker, .{arg});
        \\    }
        \\    for (handles) |h| h.join();
        \\    const elapsed_ns: u64 = @intCast(@max(1, started.durationTo(std.Io.Timestamp.now(std.testing.io, .awake)).nanoseconds));
        \\    return (@as(u64, total_ops) * std.time.ns_per_s) / elapsed_ns;
        \\}
        \\
        \\test "same-root disjoint-slice Parallel evacuation + 1/4/8 thread throughput" {
        \\    var gpa: std.heap.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 }) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    var step: u64 = 1;
        \\    while (step <= 600) : (step += 1) {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .mode = 0, .val = step });
        \\    }
        \\
        \\    {
        \\        var check_req = state.request();
        \\        defer check_req.deinit();
        \\        const snap = try check_req.execute(.{ .mode = 2, .val = 0 });
        \\        try std.testing.expectEqual(@as(u64, 600), snap.count);
        \\    }
        \\
        \\    const metrics_evac = state.slice_arenas[1].evac_count;
        \\    try std.testing.expect(metrics_evac > 0);
        \\
        \\    const t1 = try runThreadedBench(&state, 1, 4000);
        \\    const t4 = try runThreadedBench(&state, 4, 4000);
        \\    const t8 = try runThreadedBench(&state, 8, 4000);
        \\
        \\    {
        \\        var final_req = state.request();
        \\        defer final_req.deinit();
        \\        const snap = try final_req.execute(.{ .mode = 2, .val = 0 });
        \\        try std.testing.expectEqual(@as(u64, 600 + 3000), snap.count);
        \\    }
        \\
        \\    std.debug.print(
        \\        "[S5a MT State bench] evac_metrics={d} ops_1t={d}/s ops_4t={d}/s ops_8t={d}/s\n",
        \\        .{ metrics_evac, t1, t4, t8 },
        \\    );
        \\}
    ;

    try runZigHarnessWithOpt(allocator, &bundle, "-OReleaseFast", "s5a_mt_bench_harness.zig", bench_harness);
}
