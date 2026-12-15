const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

const cap_d_zx =
    \\export declare capability Clock {
    \\    now(io): u64
    \\}
;

const ref_d_zx =
    \\export declare ref Handle {
    \\    ownership: owned,
    \\    dispose: close,
    \\    sync: false
    \\}
    \\export declare function close(h: Handle): void
    \\export declare capability Factory {
    \\    open(io): Handle
    \\}
;

fn compileStateProjectWithIfaces(
    allocator: std.mem.Allocator,
    entry: []const u8,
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
        .entry = entry,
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
            "local_state_hooks diagnostic ({s} at {s}:{d}:{d}): {s}\n",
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

fn compileStateProject(
    allocator: std.mem.Allocator,
    entry: []const u8,
    rx_specs: []const ModuleSpec,
    sources: []const ProjectSource,
) !compiler.zig.ModuleBundle {
    return compileStateProjectWithIfaces(allocator, entry, rx_specs, sources, &.{});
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

    if (expected_substr.len != 0) {
        if (std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
            std.debug.print("expected substring '{s}', got '{s}'\n", .{ expected_substr, result.value.diagnostic.message });

            return error.TestUnexpectedDiagnosticMessage;
        }
    }
}

fn runZigHarness(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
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

    try argv.appendSlice(allocator, &.{ "zig", "test", "-OReleaseSmall", "--dep", "application", "--dep", "zxc_state", "--dep", "zxc_abi", root_arg });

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
}

test "S4b-1 pilot: unkeyed useState, unkeyed useReducer, and keyed LRU useState execute end-to-end" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Args in={{ mode: u64, key: string, delta: u64 }} out={u64} />
        \\    <Call fn="worker" in={$in} />
        \\    <Return value={$ctx.worker} />
        \\</Module>
    ;

    const worker_zx =
        \\import { useReducer, useState } from "std:state"
        \\
        \\export type Input = {
        \\    mode: u64,
        \\    key: string,
        \\    delta: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [count, set_count] = useState(0)
        \\    const [reduced, dispatch] = useReducer((s, a) => s + a, 10)
        \\    const [kval, set_kval] = useState(1, { key: in.key, capacity: 2 })
        \\
        \\    if (in.mode == 0) {
        \\        set_count(count + in.delta)
        \\
        \\        return count
        \\    }
        \\
        \\    if (in.mode == 1) {
        \\        dispatch(in.delta)
        \\
        \\        return reduced
        \\    }
        \\
        \\    if (in.mode == 2) {
        \\        set_kval(prev => prev + in.delta)
        \\    }
        \\
        \\    return kval
        \\}
        \\
    ;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{.{ .path = "worker.zx", .source = worker_zx }},
    );

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "pilot local state execution" {
        \\    var gpa: std.heap.DebugAllocator(.{}) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 0, .key = "a", .delta = 5 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 5), try req.execute(.{ .mode = 0, .key = "a", .delta = 3 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 10), try req.execute(.{ .mode = 1, .key = "a", .delta = 7 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 17), try req.execute(.{ .mode = 1, .key = "a", .delta = 1 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 1), try req.execute(.{ .mode = 2, .key = "a", .delta = 10 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 1), try req.execute(.{ .mode = 2, .key = "b", .delta = 20 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 11), try req.execute(.{ .mode = 3, .key = "a", .delta = 0 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 1), try req.execute(.{ .mode = 2, .key = "c", .delta = 30 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 1), try req.execute(.{ .mode = 3, .key = "b", .delta = 0 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 11), try req.execute(.{ .mode = 3, .key = "a", .delta = 0 }));
        \\    }
        \\}
    ;

    try runZigHarness(allocator, &bundle, "s4b1_pilot_harness.zig", harness);
}

test "S4b-1 unkeyed useState & useReducer: lazy init, explicit optional, draft updaters, private fn reducer, write-only and read-only" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Args in={{ op: u64, delta: u64, label?: string }} out={{ total: u64, tags_len: u64, opt_len: u64, fixed: u64, wo_res: u64, priv_total: u64 }} />
        \\    <Call fn="worker" in={$in} />
        \\    <Return value={$ctx.worker} />
        \\</Module>
    ;

    const worker_zx =
        \\import { useReducer, useState } from "std:state"
        \\
        \\export type Input = {
        \\    op: u64,
        \\    delta: u64,
        \\    label?: string
        \\}
        \\
        \\export type Output = {
        \\    total: u64,
        \\    tags_len: u64,
        \\    opt_len: u64,
        \\    fixed: u64,
        \\    wo_res: u64,
        \\    priv_total: u64
        \\}
        \\
        \\export type Acc = {
        \\    total: u64,
        \\    tags: u64[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const [obj, set_obj] = useState(() => ({
        \\        total: 5,
        \\        tags: [1]
        \\    }))
        \\
        \\    const [opt_label, set_opt_label] = useState<string?>(null)
        \\    const [fixed] = useState(42)
        \\    const [, set_wo] = useState(0)
        \\    const [priv_acc, dispatch_priv] = useReducer<Acc>(step, { total: 0, tags: [] })
        \\
        \\    const [draft_acc, dispatch_draft] = useReducer<Acc>((s, a) => {
        \\        const [next_tags, _] = s.tags.push(a)
        \\
        \\        s.total += a
        \\        s.tags = next_tags
        \\    }, { total: 100, tags: [] })
        \\
        \\    if (in.op == 1) {
        \\        set_obj(d => {
        \\            const [next_tags, _] = d.tags.push(in.delta)
        \\
        \\            d.total += in.delta
        \\            d.tags = next_tags
        \\        })
        \\
        \\        set_obj(prev => ({
        \\            ...prev,
        \\            total: prev.total + 1
        \\        }))
        \\
        \\        set_opt_label(in.label)
        \\        set_wo(in.delta)
        \\        dispatch_priv(in.delta)
        \\        dispatch_draft(in.delta)
        \\    }
        \\
        \\    return {
        \\        total: obj.total + draft_acc.total,
        \\        tags_len: obj.tags.length,
        \\        opt_len: opt_label.isNotNull ? opt_label.length : 0,
        \\        fixed,
        \\        wo_res: in.op == 2 ? 99 : 0,
        \\        priv_total: priv_acc.total
        \\    }
        \\}
        \\
        \\function step(state: Acc, action: u64): Acc {
        \\    const [next_tags, _] = state.tags.push(action)
        \\
        \\    return {
        \\        total: state.total + action,
        \\        tags: next_tags
        \\    }
        \\}
        \\
    ;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{.{ .path = "worker.zx", .source = worker_zx }},
    );

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "unkeyed variants and updater chaining" {
        \\    var gpa: std.heap.DebugAllocator(.{}) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        // Returns pre-write snapshot: obj.total=5 + draft_acc.total=100 = 105, tags=[1] -> len 1
        \\        const r = try req.execute(.{ .op = 1, .delta = 10, .label = "hello" });
        \\        try std.testing.expectEqual(@as(u64, 105), r.total);
        \\        try std.testing.expectEqual(@as(u64, 1), r.tags_len);
        \\        try std.testing.expectEqual(@as(u64, 0), r.opt_len);
        \\        try std.testing.expectEqual(@as(u64, 42), r.fixed);
        \\        try std.testing.expectEqual(@as(u64, 0), r.priv_total);
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        // Post-write: obj.total = 5 + 10 + 1 = 16, draft_acc.total = 110 -> sum 126
        \\        const r = try req.execute(.{ .op = 0, .delta = 0, .label = null });
        \\        try std.testing.expectEqual(@as(u64, 126), r.total);
        \\        try std.testing.expectEqual(@as(u64, 2), r.tags_len);
        \\        try std.testing.expectEqual(@as(u64, 5), r.opt_len);
        \\        try std.testing.expectEqual(@as(u64, 42), r.fixed);
        \\        try std.testing.expectEqual(@as(u64, 10), r.priv_total);
        \\    }
        \\}
    ;

    try runZigHarness(allocator, &bundle, "s4b1_unkeyed_variants_harness.zig", harness);
}

test "S4b-1 positional isolation across Call fn and Call module sites without State, reset on reinitialize" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Args in={{ mode: u64, step: u64 }} out={u64} />
        \\    <If on={$in.mode == 0}>
        \\        <Call fn="counter" in={$in.step} />
        \\        <Return value={$ctx.counter} />
        \\        <Else>
        \\            <If on={$in.mode == 1}>
        \\                <Call fn="counter" in={$in.step} />
        \\                <Return value={$ctx.counter} />
        \\                <Else>
        \\                    <If on={$in.mode == 2}>
        \\                        <Call module="sub.rx" in={$in.step} />
        \\                        <Return value={$ctx.sub} />
        \\                        <Else>
        \\                            <Call module="sub.rx" in={$in.step} />
        \\                            <Return value={$ctx.sub} />
        \\                        </Else>
        \\                    </If>
        \\                </Else>
        \\            </If>
        \\        </Else>
        \\    </If>
        \\</Module>
    ;

    const sub_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <Call fn="counter" in={$in} />
        \\    <Return value={$ctx.counter} />
        \\</Module>
    ;

    const counter_zx =
        \\import { useState } from "std:state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [count, set_count] = useState(0)
        \\
        \\    set_count(count + in)
        \\
        \\    return count
        \\}
        \\
    ;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{
            .{ .path = "main.rx", .text = main_rx },
            .{ .path = "sub.rx", .text = sub_rx },
        },
        &.{.{ .path = "counter.zx", .source = counter_zx }},
    );

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "positional isolation across Call fn and Call module" {
        \\    var gpa: std.heap.DebugAllocator(.{}) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    // Write distinct steps to 4 independent call sites: fn site 0, fn site 1, module site 2, module site 3
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 0, .step = 1 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 1, .step = 10 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 2, .step = 100 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 3, .step = 1000 }));
        \\    }
        \\
        \\    // Verify each site retained only its own accumulator
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 1), try req.execute(.{ .mode = 0, .step = 2 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 10), try req.execute(.{ .mode = 1, .step = 20 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 100), try req.execute(.{ .mode = 2, .step = 200 }));
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 1000), try req.execute(.{ .mode = 3, .step = 2000 }));
        \\    }
        \\
        \\    // Verify totals on zero-delta reads
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 3), try req.execute(.{ .mode = 0, .step = 0 }));
        \\        try std.testing.expectEqual(@as(u64, 30), try req.execute(.{ .mode = 1, .step = 0 }));
        \\        try std.testing.expectEqual(@as(u64, 300), try req.execute(.{ .mode = 2, .step = 0 }));
        \\        try std.testing.expectEqual(@as(u64, 3000), try req.execute(.{ .mode = 3, .step = 0 }));
        \\    }
        \\
        \\    // Reset via new State instance clears all local slots.
        \\    var arena2 = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena2.deinit();
        \\    var fresh = State{ .arena = &arena2 };
        \\    defer fresh.deinit();
        \\    try fresh.initialize();
        \\    {
        \\        var req = fresh.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 0, .step = 5 }));
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 1, .step = 6 }));
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 2, .step = 7 }));
        \\        try std.testing.expectEqual(@as(u64, 0), try req.execute(.{ .mode = 3, .step = 8 }));
        \\    }
        \\}
    ;

    try runZigHarness(allocator, &bundle, "s4b1_isolation_harness.zig", harness);
}

test "S4b-1 keyed LRU advanced: update-hit refresh, duplicate MRU writes, optional values, integer keys, keyed useReducer, write-only keyed" {
    const allocator = std.testing.allocator;

    const main_rx =
        \\<Module>
        \\    <Args in={{ mode: u64, key: string, id: u64, str?: string, delta: u64 }} out={{ kv: u64, rk: u64, has_opt: bool, opt_str: string }} />
        \\    <Call fn="worker" in={$in} />
        \\    <Return value={$ctx.worker} />
        \\</Module>
    ;

    const worker_zx =
        \\import { useReducer, useState } from "std:state"
        \\
        \\export type Input = {
        \\    mode: u64,
        \\    key: string,
        \\    id: u64,
        \\    str?: string,
        \\    delta: u64
        \\}
        \\
        \\export type Output = {
        \\    kv: u64,
        \\    rk: u64,
        \\    has_opt: bool,
        \\    opt_str: string
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const [kv, set_kv] = useState(1, { key: in.key, capacity: 2 })
        \\    const [opt_val, set_opt_val] = useState<string?>("init", { key: in.key, capacity: 2 })
        \\    const [rk, dispatch_rk] = useReducer((s, a) => s + a, 100, { key: in.id, capacity: 2 })
        \\    const [, set_wo_k] = useState(0, { key: in.id, capacity: 2 })
        \\
        \\    if (in.mode == 1) {
        \\        set_kv(prev => prev + in.delta)
        \\        dispatch_rk(in.delta)
        \\        set_wo_k(in.delta)
        \\    }
        \\
        \\    if (in.mode == 2) {
        \\        set_opt_val(in.str)
        \\    }
        \\
        \\    return {
        \\        kv,
        \\        rk,
        \\        has_opt: opt_val.isNotNull,
        \\        opt_str: opt_val.isNotNull ? opt_val : "NULL"
        \\    }
        \\}
        \\
    ;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = main_rx }},
        &.{.{ .path = "worker.zx", .source = worker_zx }},
    );

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "keyed LRU advanced semantics" {
        \\    var gpa: std.heap.DebugAllocator(.{}) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    // 1) Duplicate MRU update + update-hit refresh
        \\    // Insert a (1+10=11), a again (+5=16), b (1+20=21), then update a (+1=17) -> MRU=a, LRU=b!
        \\    for ([_]struct { key: []const u8, id: u64, delta: u64 }{
        \\        .{ .key = "a", .id = 1, .delta = 10 },
        \\        .{ .key = "a", .id = 1, .delta = 5 },
        \\        .{ .key = "b", .id = 2, .delta = 20 },
        \\        .{ .key = "a", .id = 1, .delta = 1 },
        \\    }) |step| {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .mode = 1, .key = step.key, .id = step.id, .str = null, .delta = step.delta });
        \\    }
        \\
        \\    // Insert c (key="c", id=3) -> evicts b (id=2), keeps a (id=1)!
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .mode = 1, .key = "c", .id = 3, .str = null, .delta = 30 });
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const rb = try req.execute(.{ .mode = 0, .key = "b", .id = 2, .str = null, .delta = 0 });
        \\        try std.testing.expectEqual(@as(u64, 1), rb.kv);
        \\        try std.testing.expectEqual(@as(u64, 100), rb.rk);
        \\    }
        \\    // Note reading 'b' above touched missing 'b' (didn't insert!), so 'a' and 'c' remain!
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const ra = try req.execute(.{ .mode = 0, .key = "a", .id = 1, .str = null, .delta = 0 });
        \\        try std.testing.expectEqual(@as(u64, 17), ra.kv);
        \\        try std.testing.expectEqual(@as(u64, 116), ra.rk);
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const rc = try req.execute(.{ .mode = 0, .key = "c", .id = 3, .str = null, .delta = 0 });
        \\        try std.testing.expectEqual(@as(u64, 31), rc.kv);
        \\        try std.testing.expectEqual(@as(u64, 130), rc.rk);
        \\    }
        \\
        \\    // 2) Optional string? distinguishing stored null vs default "init" (evicted/missing)
        \\    // Set "x" = null, "y" = "vy", then read "x" (refreshes recency of "x"!), then set "z" = "vz" -> evicts "y"!
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .mode = 2, .key = "x", .id = 10, .str = null, .delta = 0 });
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .mode = 2, .key = "y", .id = 11, .str = "vy", .delta = 0 });
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const rx_hit = try req.execute(.{ .mode = 0, .key = "x", .id = 10, .str = null, .delta = 0 });
        \\        try std.testing.expect(!rx_hit.has_opt);
        \\        try std.testing.expectEqualStrings("NULL", rx_hit.opt_str);
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .mode = 2, .key = "z", .id = 12, .str = "vz", .delta = 0 });
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const rx_kept = try req.execute(.{ .mode = 0, .key = "x", .id = 10, .str = null, .delta = 0 });
        \\        try std.testing.expect(!rx_kept.has_opt);
        \\        try std.testing.expectEqualStrings("NULL", rx_kept.opt_str);
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const ry_evicted = try req.execute(.{ .mode = 0, .key = "y", .id = 11, .str = null, .delta = 0 });
        \\        try std.testing.expect(ry_evicted.has_opt);
        \\        try std.testing.expectEqualStrings("init", ry_evicted.opt_str);
        \\    }
        \\}
    ;

    try runZigHarness(allocator, &bundle, "s4b1_keyed_advanced_harness.zig", harness);
}

test "S4b-1 compile-time negative diagnostics for positional local state hooks" {
    const allocator = std.testing.allocator;

    const basic_rx =
        \\<Module>
        \\    <Args in={{ flag: bool, x: u64, key: string }} out={u64} />
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
    ;

    const global_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\    <State from="counter" as="c" />
        \\    <Call fn="bad" in={$in} />
        \\    <Return value={$ctx.bad} />
        \\</Module>
    ;

    const counter_state_zx =
        \\import { createState } from "std:state"
        \\
        \\export const counter = createState({
        \\    name: "counter",
        \\    initialState: { value: 0 }
        \\})
        \\
    ;

    // 1. Non-top-level useState / useReducer inside if / loop
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    if (in.flag) {
            \\        const [c, set_c] = useState(0)
            \\
            \\        set_c(c + 1)
            \\    }
            \\
            \\    return 0
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "top level",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useReducer } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return loop({ pos: 0 }, {
            \\        while: st => st.pos < 1,
            \\        next: st => {
            \\            const [c, d] = useReducer((s, a) => s + a, 0)
            \\
            \\            d(1)
            \\            st.pos += 1
            \\        },
            \\        return: st => st.pos
            \\    })
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "top level",
    );

    // 2. Non-destructured return
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const pair = useState(0)
            \\
            \\    return 0
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "destructured",
    );

    // 3. Escaping setter / dispatcher
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c, set_c] = useState(0)
            \\
            \\    const leak = set_c
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "escaped",
    );

    // 4. Global slice rejects options and type-arg
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = global_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { useState } from "std:state"
                \\
                \\import { counter } from "./counter.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const [c] = useState(counter, { key: "k", capacity: 2 })
                \\
                \\    return c.value
                \\}
                \\
                ,
            },
        },
        &.{},
        "contract",
        "Global",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = global_rx }},
        &.{
            .{ .path = "counter.state.zx", .source = counter_state_zx },
            .{
                .path = "bad.zx",
                .source =
                \\import { useState } from "std:state"
                \\
                \\import { counter } from "./counter.state"
                \\
                \\export type Input = u64
                \\
                \\export type Output = u64
                \\
                \\export default function (in: Input): Output {
                \\    const [c] = useState<u64>(counter)
                \\
                \\    return c.value
                \\}
                \\
                ,
            },
        },
        &.{},
        "contract",
        "type argument",
    );

    // 5. Impure initializer (references `in.x`, or calls capability)
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c] = useState(in.x)
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "pure",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\import clock from "zig:cap"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c] = useState(() => clock.now())
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{.{ .specifier = "zig:cap", .path = "cap.d.zx", .source = cap_d_zx, .module = "cap" }},
        "contract",
        "pure",
    );

    // 6. Invalid / impure reducer
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useReducer } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c, d] = useReducer(s => s + 1, 0)
            \\
            \\    d(1)
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "2 parameters",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useReducer } from "std:state"
            \\import clock from "zig:cap"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c, d] = useReducer((s, a) => s + a + clock.now(), 0)
            \\
            \\    d(1)
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{.{ .specifier = "zig:cap", .path = "cap.d.zx", .source = cap_d_zx, .module = "cap" }},
        "contract",
        "capability",
    );

    // 7. Invalid options: missing capacity, extra field, capacity: 0, non-literal capacity
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c] = useState(0, { key: in.key })
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "{ key, capacity }",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c] = useState(0, { key: in.key, capacity: 0 })
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "positive integer literal",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c] = useState(0, { key: in.key, capacity: in.x })
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "positive integer literal",
    );

    // 8. Unhashable key type & disallowed value types (void / capability / ref)
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c] = useState(0, { key: { a: in.x }, capacity: 2 })
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "scalar, string, or enum",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [v] = useState<void>(null)
            \\
            \\    return 0
            \\}
            \\
            ,
        }},
        &.{},
        "type_mismatch",
        "",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\import type { Handle } from "zig:h"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [h] = useState<Handle?>(null)
            \\
            \\    return 0
            \\}
            \\
            ,
        }},
        &.{.{ .specifier = "zig:h", .path = "h.d.zx", .source = ref_d_zx, .module = "h" }},
        "contract",
        "void, ref, or capability",
    );

    // 9. Wrong setter / dispatch arity
    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c, set_c] = useState(0)
            \\
            \\    set_c()
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "one argument",
    );

    try expectDiagnostic(
        allocator,
        &.{.{ .path = "main.rx", .text = basic_rx }},
        &.{.{
            .path = "bad.zx",
            .source =
            \\import { useReducer } from "std:state"
            \\
            \\export type Input = { flag: bool, x: u64, key: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [c, dispatch] = useReducer((s, a) => s + a, 0)
            \\
            \\    dispatch(1, 2)
            \\
            \\    return c
            \\}
            \\
            ,
        }},
        &.{},
        "contract",
        "one action argument",
    );
}
