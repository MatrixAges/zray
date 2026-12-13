const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const driver_model_zx =
    \\export type ObservationEntry = {
    \\    path: string,
    \\    stamp: u64
    \\}
    \\
    \\export type DiagnosticStore = {
    \\    has_last: bool,
    \\    last: string
    \\}
    \\
    \\export type SnapshotStore = {
    \\    has_success: bool,
    \\    has_failure: bool,
    \\    backend_paths: string[],
    \\    observed: ObservationEntry[]
    \\}
    \\
    \\export type TurnSummary = {
    \\    diag: DiagnosticStore,
    \\    snaps: SnapshotStore
    \\}
    \\
;

const compile_request_zx =
    \\import type { SnapshotStore } from "./model"
    \\
    \\export type Input = {
    \\    cache: string,
    \\    snapshots: SnapshotStore
    \\}
    \\
    \\export type Output = {
    \\    cache: string,
    \\    had_success: bool
    \\}
    \\
    \\export default function (in: Input): Output {
    \\    return {
    \\        cache: in.cache,
    \\        had_success: in.snapshots.has_success
    \\    }
    \\}
    \\
;

const observation_zx =
    \\import type { ObservationEntry } from "./model"
    \\
    \\export type Input = {
    \\    entries: ObservationEntry[],
    \\    index: u64
    \\}
    \\
    \\export type Output = ObservationEntry?
    \\
    \\export default function (in: Input): Output {
    \\    if (in.index < in.entries.length) {
    \\        return in.entries[in.index]
    \\    }
    \\
    \\    return null
    \\}
    \\
;

const read_summary_zx =
    \\import type { DiagnosticStore, SnapshotStore, TurnSummary } from "./model"
    \\
    \\export type Input = {
    \\    diag: DiagnosticStore,
    \\    snaps: SnapshotStore
    \\}
    \\
    \\export type Output = TurnSummary
    \\
    \\export default function (in: Input): Output {
    \\    return {
    \\        diag: in.diag,
    \\        snaps: in.snaps
    \\    }
    \\}
    \\
;

const legacy_state_store_rx =
    \\<Store name="watch_driver" version={1}>
    \\    <Type from="model" as="Driver" />
    \\
    \\    <Object name="diagnostics">
    \\        <Field name="has_last" type={bool} value={false} />
    \\        <Field name="last" type={string} value={""} />
    \\    </Object>
    \\
    \\    <Object name="snapshots">
    \\        <Field name="has_success" type={bool} value={false} />
    \\        <Field name="has_failure" type={bool} value={false} />
    \\        <Field name="backend_paths" type={string[]} value={[]} />
    \\        <Field name="observed" type={Driver.ObservationEntry[]} value={[]} />
    \\    </Object>
    \\</Store>
    \\
;

const new_state_state_zx =
    \\import { createState } from "std:state"
    \\
    \\import type { DiagnosticStore, SnapshotStore } from "./model"
    \\
    \\export const diagnostics = createState<DiagnosticStore>({
    \\    name: "diagnostics",
    \\    initialState: {
    \\        has_last: false,
    \\        last: ""
    \\    }
    \\})
    \\
    \\export const snapshots = createState<SnapshotStore>({
    \\    name: "snapshots",
    \\    initialState: {
    \\        has_success: false,
    \\        has_failure: false,
    \\        backend_paths: [],
    \\        observed: []
    \\    }
    \\})
    \\
;

const legacy_clear_diagnostic_zx =
    \\import type { DiagnosticStore as Input } from "./model"
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input, {
    \\    $store
    \\}): Output {
    \\    if (in.has_last) {
    \\        $store.watch_state.diagnostics = {
    \\            has_last: false,
    \\            last: ""
    \\        }
    \\    }
    \\}
    \\
;

const new_clear_diagnostic_zx =
    \\import { useState } from "std:state"
    \\
    \\import { diagnostics } from "./state.state"
    \\
    \\import type { DiagnosticStore as Input } from "./model"
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    const [_, set_diag] = useState(diagnostics)
    \\
    \\    if (in.has_last) {
    \\        set_diag({
    \\            has_last: false,
    \\            last: ""
    \\        })
    \\    }
    \\}
    \\
;

const legacy_record_diagnostic_zx =
    \\export type Input = string
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input, {
    \\    $store
    \\}): Output {
    \\    $store.watch_state.diagnostics = {
    \\        has_last: true,
    \\        last: in
    \\    }
    \\}
    \\
;

const new_record_diagnostic_zx =
    \\import { useState } from "std:state"
    \\
    \\import { diagnostics } from "./state.state"
    \\
    \\export type Input = string
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    const [_, set_diag] = useState(diagnostics)
    \\
    \\    set_diag({
    \\        has_last: true,
    \\        last: in
    \\    })
    \\}
    \\
;

const legacy_record_backend_zx =
    \\import type { SnapshotStore } from "./model"
    \\
    \\export type Input = {
    \\    snapshots: SnapshotStore,
    \\    paths: string[]
    \\}
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input, {
    \\    $store
    \\}): Output {
    \\    $store.watch_state.snapshots = {
    \\        ...in.snapshots,
    \\        backend_paths: in.paths
    \\    }
    \\}
    \\
;

const new_record_backend_zx =
    \\import { useState } from "std:state"
    \\
    \\import { snapshots } from "./state.state"
    \\
    \\import type { SnapshotStore } from "./model"
    \\
    \\export type Input = {
    \\    snapshots: SnapshotStore,
    \\    paths: string[]
    \\}
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    const [_, set_snapshots] = useState(snapshots)
    \\
    \\    set_snapshots({
    \\        ...in.snapshots,
    \\        backend_paths: in.paths
    \\    })
    \\}
    \\
;

const legacy_record_snapshot_zx =
    \\import type { ObservationEntry, SnapshotStore } from "./model"
    \\
    \\export type Input = {
    \\    snapshots: SnapshotStore,
    \\    observed?: ObservationEntry[]
    \\}
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input, {
    \\    $store
    \\}): Output {
    \\    if (in.observed.isNull) {
    \\        $store.watch_state.snapshots = {
    \\            ...in.snapshots,
    \\            has_failure: true
    \\        }
    \\    } else {
    \\        $store.watch_state.snapshots = {
    \\            ...in.snapshots,
    \\            has_success: true,
    \\            has_failure: false,
    \\            observed: in.observed
    \\        }
    \\    }
    \\}
    \\
;

const new_record_snapshot_zx =
    \\import { useState } from "std:state"
    \\
    \\import { snapshots } from "./state.state"
    \\
    \\import type { ObservationEntry, SnapshotStore } from "./model"
    \\
    \\export type Input = {
    \\    snapshots: SnapshotStore,
    \\    observed?: ObservationEntry[]
    \\}
    \\
    \\export type Output = void
    \\
    \\export default function (in: Input): Output {
    \\    const [_, set_snapshots] = useState(snapshots)
    \\
    \\    if (in.observed.isNull) {
    \\        set_snapshots({
    \\            ...in.snapshots,
    \\            has_failure: true
    \\        })
    \\    } else {
    \\        set_snapshots({
    \\            ...in.snapshots,
    \\            has_success: true,
    \\            has_failure: false,
    \\            observed: in.observed
    \\        })
    \\    }
    \\}
    \\
;

const legacy_main_rx =
    \\<Module>
    \\    <Type from="model" as="Driver" />
    \\    <Store from="state" as="watch_state" />
    \\
    \\    <Call module="wait" in={{ poll_changed: $in.poll_changed }} />
    \\    <Call module="compile" in={{ cache: $in.cache }} />
    \\    <Call module="diagnostic" in={{ message: $in.message, paths: $in.paths }} />
    \\    <Call module="reobserve_step" in={{ restore_index: $in.restore_index }} />
    \\    <Call module="after_capture" in={{ succeeded: $in.succeeded, observed: $in.observed }} />
    \\
    \\    <Call
    \\        fn="read_summary"
    \\        in={{
    \\            diag: $store.watch_state.diagnostics,
    \\            snaps: $store.watch_state.snapshots
    \\        }}
    \\    />
    \\
    \\    <Return value={$ctx.read_summary} />
    \\</Module>
    \\
;

const new_main_rx =
    \\<Module>
    \\    <Type from="model" as="Driver" />
    \\    <State from="state" as="watch_state" />
    \\
    \\    <Call module="wait" in={{ poll_changed: $in.poll_changed }} />
    \\    <Call module="compile" in={{ cache: $in.cache }} />
    \\    <Call module="diagnostic" in={{ message: $in.message, paths: $in.paths }} />
    \\    <Call module="reobserve_step" in={{ restore_index: $in.restore_index }} />
    \\    <Call module="after_capture" in={{ succeeded: $in.succeeded, observed: $in.observed }} />
    \\
    \\    <Call
    \\        fn="read_summary"
    \\        in={{
    \\            diag: $state.watch_state.diagnostics,
    \\            snaps: $state.watch_state.snapshots
    \\        }}
    \\    />
    \\
    \\    <Return value={$ctx.read_summary} />
    \\</Module>
    \\
;

const legacy_wait_rx =
    \\<Module>
    \\    <Store from="state" as="watch_state" />
    \\
    \\    <If on={$in.poll_changed}>
    \\        <Call
    \\            fn="clear_diagnostic"
    \\            in={$store.watch_state.diagnostics}
    \\            setter={[$store.watch_state.diagnostics]}
    \\        />
    \\    </If>
    \\
    \\    <Return value={true} />
    \\</Module>
    \\
;

const new_wait_rx =
    \\<Module>
    \\    <State from="state" as="watch_state" />
    \\
    \\    <If on={$in.poll_changed}>
    \\        <Call fn="clear_diagnostic" in={$state.watch_state.diagnostics} />
    \\    </If>
    \\
    \\    <Return value={true} />
    \\</Module>
    \\
;

const legacy_compile_rx =
    \\<Module>
    \\    <Store from="state" as="watch_state" />
    \\
    \\    <Call
    \\        fn="compile_request"
    \\        in={{
    \\            cache: $in.cache,
    \\            snapshots: $store.watch_state.snapshots
    \\        }}
    \\    />
    \\
    \\    <Return value={$ctx.compile_request} />
    \\</Module>
    \\
;

const new_compile_rx =
    \\<Module>
    \\    <State from="state" as="watch_state" />
    \\
    \\    <Call
    \\        fn="compile_request"
    \\        in={{
    \\            cache: $in.cache,
    \\            snapshots: $state.watch_state.snapshots
    \\        }}
    \\    />
    \\
    \\    <Return value={$ctx.compile_request} />
    \\</Module>
    \\
;

const legacy_diagnostic_rx =
    \\<Module>
    \\    <Store from="state" as="watch_state" />
    \\
    \\    <Call
    \\        fn="record_backend"
    \\        in={{
    \\            snapshots: $store.watch_state.snapshots,
    \\            paths: $in.paths
    \\        }}
    \\        setter={[$store.watch_state.snapshots]}
    \\    />
    \\
    \\    <Call
    \\        fn="record_diagnostic"
    \\        in={$in.message}
    \\        setter={[$store.watch_state.diagnostics]}
    \\    />
    \\
    \\    <Return value={true} />
    \\</Module>
    \\
;

const new_diagnostic_rx =
    \\<Module>
    \\    <State from="state" as="watch_state" />
    \\
    \\    <Call
    \\        fn="record_backend"
    \\        in={{
    \\            snapshots: $state.watch_state.snapshots,
    \\            paths: $in.paths
    \\        }}
    \\    />
    \\
    \\    <Call fn="record_diagnostic" in={$in.message} />
    \\
    \\    <Return value={true} />
    \\</Module>
    \\
;

const legacy_reobserve_step_rx =
    \\<Module>
    \\    <Store from="state" as="watch_state" />
    \\
    \\    <Call
    \\        fn="observation"
    \\        in={{
    \\            entries: $store.watch_state.snapshots.observed,
    \\            index: $in.restore_index
    \\        }}
    \\    />
    \\
    \\    <Return value={$ctx.observation} />
    \\</Module>
    \\
;

const new_reobserve_step_rx =
    \\<Module>
    \\    <State from="state" as="watch_state" />
    \\
    \\    <Call
    \\        fn="observation"
    \\        in={{
    \\            entries: $state.watch_state.snapshots.observed,
    \\            index: $in.restore_index
    \\        }}
    \\    />
    \\
    \\    <Return value={$ctx.observation} />
    \\</Module>
    \\
;

const legacy_after_capture_rx =
    \\<Module>
    \\    <Store from="state" as="watch_state" />
    \\
    \\    <Call
    \\        fn="record_snapshot"
    \\        in={{
    \\            snapshots: $store.watch_state.snapshots,
    \\            observed: $in.succeeded ? $in.observed : null
    \\        }}
    \\        setter={[$store.watch_state.snapshots]}
    \\    />
    \\
    \\    <Return value={true} />
    \\</Module>
    \\
;

const new_after_capture_rx =
    \\<Module>
    \\    <State from="state" as="watch_state" />
    \\
    \\    <Call
    \\        fn="record_snapshot"
    \\        in={{
    \\            snapshots: $state.watch_state.snapshots,
    \\            observed: $in.succeeded ? $in.observed : null
    \\        }}
    \\    />
    \\
    \\    <Return value={true} />
    \\</Module>
    \\
;

const ObjectInitialSnapshot = struct {
    name: []const u8,
    field_names: [][]const u8,
    field_tags: []std.meta.Tag(compiler.ir.Type),
    zig: []u8,
};

const DriverSummary = struct {
    initials: [2]ObjectInitialSnapshot,
    store_handles: usize,
    fn_count: usize,
    store_get_count: usize,
    store_set_count: usize,
    bundle_source: []u8,
    fn deinit(self: *const DriverSummary, allocator: std.mem.Allocator) void {
        for (self.initials) |init_snap| {
            allocator.free(init_snap.name);

            for (init_snap.field_names) |f| allocator.free(f);

            allocator.free(init_snap.field_names);
            allocator.free(init_snap.field_tags);
            allocator.free(init_snap.zig);
        }

        allocator.free(self.bundle_source);
    }
};

fn countStoreOps(program: compiler.ir.Program) struct { gets: usize, sets: usize } {
    var gets: usize = 0;
    var sets: usize = 0;

    for (0..program.expressions.count()) |idx| {
        if (program.expressions.at(idx).value == .store_get) gets += 1;
    }

    for (program.body.control.statement_kinds) |k| {
        if (k == .StoreSet) sets += 1;
    }

    for (0..program.functions.count()) |fn_idx| {
        const f = program.functions.at(fn_idx);

        for (0..f.expressions.count()) |idx| {
            if (f.expressions.at(idx).value == .store_get) gets += 1;
        }

        for (f.body.control.statement_kinds) |k| {
            if (k == .StoreSet) sets += 1;
        }
    }

    return .{ .gets = gets, .sets = sets };
}

fn compileFixture(
    allocator: std.mem.Allocator,
    use_state_syntax: bool,
) !DriverSummary {
    var parsed_main = try rx.parseXml(allocator, if (use_state_syntax) new_main_rx else legacy_main_rx);

    defer parsed_main.deinit();

    var parsed_wait = try rx.parseXml(allocator, if (use_state_syntax) new_wait_rx else legacy_wait_rx);

    defer parsed_wait.deinit();

    var parsed_compile = try rx.parseXml(allocator, if (use_state_syntax) new_compile_rx else legacy_compile_rx);

    defer parsed_compile.deinit();

    var parsed_diagnostic = try rx.parseXml(allocator, if (use_state_syntax) new_diagnostic_rx else legacy_diagnostic_rx);

    defer parsed_diagnostic.deinit();

    var parsed_reobserve = try rx.parseXml(allocator, if (use_state_syntax) new_reobserve_step_rx else legacy_reobserve_step_rx);

    defer parsed_reobserve.deinit();

    var parsed_after = try rx.parseXml(allocator, if (use_state_syntax) new_after_capture_rx else legacy_after_capture_rx);

    defer parsed_after.deinit();

    const modules = [_]rx.ModuleSource{
        .{ .path = "main.rx", .node = parsed_main.value.node },
        .{ .path = "wait.rx", .node = parsed_wait.value.node },
        .{ .path = "compile.rx", .node = parsed_compile.value.node },
        .{ .path = "diagnostic.rx", .node = parsed_diagnostic.value.node },
        .{ .path = "reobserve_step.rx", .node = parsed_reobserve.value.node },
        .{ .path = "after_capture.rx", .node = parsed_after.value.node },
    };

    var parsed_store = try rx.parseXml(allocator, legacy_state_store_rx);

    defer parsed_store.deinit();

    const legacy_stores = [_]rx.ModuleSource{
        .{ .path = "state.store.rx", .node = parsed_store.value.node },
    };

    const legacy_sources = [_]ProjectSource{
        .{ .path = "model.zx", .source = driver_model_zx },
        .{ .path = "compile_request.zx", .source = compile_request_zx },
        .{ .path = "observation.zx", .source = observation_zx },
        .{ .path = "read_summary.zx", .source = read_summary_zx },
        .{ .path = "clear_diagnostic.zx", .source = legacy_clear_diagnostic_zx },
        .{ .path = "record_diagnostic.zx", .source = legacy_record_diagnostic_zx },
        .{ .path = "record_backend.zx", .source = legacy_record_backend_zx },
        .{ .path = "record_snapshot.zx", .source = legacy_record_snapshot_zx },
    };

    const new_sources = [_]ProjectSource{
        .{ .path = "model.zx", .source = driver_model_zx },
        .{ .path = "state.state.zx", .source = new_state_state_zx },
        .{ .path = "compile_request.zx", .source = compile_request_zx },
        .{ .path = "observation.zx", .source = observation_zx },
        .{ .path = "read_summary.zx", .source = read_summary_zx },
        .{ .path = "clear_diagnostic.zx", .source = new_clear_diagnostic_zx },
        .{ .path = "record_diagnostic.zx", .source = new_record_diagnostic_zx },
        .{ .path = "record_backend.zx", .source = new_record_backend_zx },
        .{ .path = "record_snapshot.zx", .source = new_record_snapshot_zx },
    };

    var result = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &modules,
        .stores = if (use_state_syntax) &.{} else &legacy_stores,
        .sources = if (use_state_syntax) &new_sources else &legacy_sources,
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        const d = result.value.diagnostic;

        std.debug.print("driver_equivalence unexpected diag ({s} {s}:{d}:{d}): {s}\n", .{ d.code, d.path, d.location.line, d.location.column, d.message });
    }

    try std.testing.expect(result.value == .contract);

    const contract = result.value.contract;

    try std.testing.expect(try compiler.validateIr(allocator, contract.program) == null);

    var initials: [2]ObjectInitialSnapshot = undefined;
    var obj_idx: usize = 0;

    errdefer for (initials[0..obj_idx]) |init_snap| {
        allocator.free(init_snap.name);

        for (init_snap.field_names) |f| allocator.free(f);

        allocator.free(init_snap.field_names);
        allocator.free(init_snap.field_tags);
        allocator.free(init_snap.zig);
    };

    for (contract.store_definitions) |def| {
        for (def.objects) |obj| {
            try std.testing.expect(obj_idx < 2);
            try std.testing.expect(try compiler.validateIr(allocator, obj.initial) == null);

            const obj_t = obj.initial.types.get(obj.initial.output_type).object;
            const field_names = try allocator.alloc([]const u8, obj_t.names.len);

            errdefer allocator.free(field_names);

            const field_tags = try allocator.alloc(std.meta.Tag(compiler.ir.Type), obj_t.types.len);

            errdefer allocator.free(field_tags);

            var filled: usize = 0;

            errdefer for (field_names[0..filled]) |f| allocator.free(f);

            for (obj_t.names, obj_t.types, 0..) |fname, ftype, i| {
                field_names[i] = try allocator.dupe(u8, fname);
                filled = i + 1;
                field_tags[i] = std.meta.activeTag(obj.initial.types.get(@fromBackingInt(ftype)));
            }

            const init_name = try allocator.dupe(u8, obj.name);

            errdefer allocator.free(init_name);

            const init_bundle = try compiler.zig.emitBundle(allocator, obj.initial);

            defer init_bundle.deinit(allocator);

            initials[obj_idx] = .{
                .name = init_name,
                .field_names = field_names,
                .field_tags = field_tags,
                .zig = try allocator.dupe(u8, init_bundle.source),
            };

            obj_idx += 1;
        }
    }

    try std.testing.expectEqual(@as(usize, 2), obj_idx);

    const bundle = try compiler.zig.emitBundle(allocator, contract.program);

    defer bundle.deinit(allocator);

    const ops = countStoreOps(contract.program);

    return .{
        .initials = initials,
        .store_handles = contract.program.stores.count(),
        .fn_count = contract.program.functions.count(),
        .store_get_count = ops.gets,
        .store_set_count = ops.sets,
        .bundle_source = try allocator.dupe(u8, bundle.source),
    };
}

test "cli/watch/driver State + useState lowering matches legacy Store + setter Zig output structure" {
    const allocator = std.testing.allocator;
    const legacy = try compileFixture(allocator, false);

    defer legacy.deinit(allocator);

    const modern = try compileFixture(allocator, true);

    defer modern.deinit(allocator);

    try std.testing.expectEqual(legacy.store_handles, modern.store_handles);
    try std.testing.expectEqual(@as(usize, 2), modern.store_handles);
    try std.testing.expectEqual(legacy.fn_count, modern.fn_count);
    try std.testing.expectEqual(@as(usize, 7), legacy.store_get_count);
    try std.testing.expectEqual(@as(usize, 9), modern.store_get_count);
    try std.testing.expectEqual(legacy.store_set_count, modern.store_set_count);

    for (legacy.initials, modern.initials) |l_init, m_init| {
        try std.testing.expectEqualStrings(l_init.name, m_init.name);
        try std.testing.expectEqual(l_init.field_names.len, m_init.field_names.len);

        for (l_init.field_names, m_init.field_names, l_init.field_tags, m_init.field_tags) |ln, mn, lt, mt| {
            try std.testing.expectEqualStrings(ln, mn);
            try std.testing.expectEqual(lt, mt);
        }

        const needle = "\n\nconst zx_native_0 = @import(\"zxc_standard\");";

        const l_norm = if (std.mem.indexOf(u8, l_init.zig, needle)) |idx|
            try std.mem.concat(allocator, u8, &.{ l_init.zig[0..idx], l_init.zig[idx + needle.len ..] })
        else
            try allocator.dupe(u8, l_init.zig);

        defer allocator.free(l_norm);

        const m_norm = if (std.mem.indexOf(u8, m_init.zig, needle)) |idx|
            try std.mem.concat(allocator, u8, &.{ m_init.zig[0..idx], m_init.zig[idx + needle.len ..] })
        else
            try allocator.dupe(u8, m_init.zig);

        defer allocator.free(m_norm);

        try std.testing.expectEqualStrings(l_norm, m_norm);
    }

    try std.testing.expect(modern.bundle_source.len > 0);
}
