const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

const HarnessRunResult = struct {
    stdout: []u8,
    stderr: []u8,
    fn deinit(self: HarnessRunResult, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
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
    });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "slice_reclamation diagnostic ({s} at {s}:{d}:{d}): {s}\n",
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

fn findStateSource(bundle: *const compiler.zig.ModuleBundle) ?[]const u8 {
    for (bundle.modules) |mod| {
        if (std.mem.eql(u8, mod.name, "zxc_state")) return mod.source;
    }

    return null;
}

fn runZigHarness(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    opt_flag: []const u8,
    harness_name: []const u8,
    harness_src: []const u8,
) !HarnessRunResult {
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

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("harness {s} zig test failed:\n{s}\n{s}\n", .{ harness_name, run.stdout, run.stderr });
        allocator.free(run.stdout);
        allocator.free(run.stderr);

        return error.HarnessTestFailed;
    }

    return .{ .stdout = run.stdout, .stderr = run.stderr };
}

const single_cold_hot_states_zx =
    \\import { createState } from "std:state"
    \\
    \\export type Cold = {
    \\    data: u64[],
    \\    tag: u64
    \\}
    \\
    \\export type Hot = {
    \\    buf: u64[],
    \\    count: u64
    \\}
    \\
    \\export const cold = createState<Cold>({
    \\    name: "cold",
    \\    initialState: { data: [], tag: 0 }
    \\})
    \\
    \\export const hot = createState<Hot>({
    \\    name: "hot",
    \\    initialState: { buf: [], count: 0 }
    \\})
    \\
;

const single_cold_hot_update_zx =
    \\import { useState } from "std:state"
    \\
    \\import { cold, hot } from "./states.state"
    \\
    \\export type Input = {
    \\    init_cold: bool,
    \\    step: u64
    \\}
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const [_, set_cold] = useState(cold)
    \\    const [hot_snap, set_hot] = useState(hot)
    \\
    \\    if (in.init_cold) {
    \\        const empty: u64[] = []
    \\
    \\        const built = loop({ pos: 0, arr: empty }, {
    \\            while: s => s.pos < 8192,
    \\            next: s => {
    \\                s.arr = s.arr.push(s.pos).value
    \\                s.pos += 1
    \\            },
    \\            return: s => s.arr
    \\        })
    \\
    \\        set_cold(d => {
    \\            d.data = built
    \\            d.tag = 42
    \\        })
    \\
    \\        return 42
    \\    }
    \\
    \\    set_hot(d => {
    \\        d.buf = [
    \\            in.step,
    \\            in.step + 1,
    \\            in.step + 2,
    \\            in.step + 3,
    \\            in.step + 4,
    \\            in.step + 5,
    \\            in.step + 6,
    \\            in.step + 7
    \\        ]
    \\        d.count += 1
    \\    })
    \\
    \\    return hot_snap.count + 1
    \\}
    \\
;

const single_cold_hot_main_rx =
    \\<Module>
    \\    <Args in={{ init_cold: bool, step: u64 }} out={u64} />
    \\    <State from="states" as="s" />
    \\    <Call fn="update" in={$in} />
    \\    <Return value={$ctx.update} />
    \\</Module>
;

const multi_other_state_zx =
    \\import { createState } from "std:state"
    \\
    \\export type Other = {
    \\    tags: u64[],
    \\    total: u64
    \\}
    \\
    \\export const other = createState<Other>({
    \\    name: "other",
    \\    initialState: { tags: [], total: 0 }
    \\})
    \\
;

const multi_roots_zx =
    \\import { configureState } from "std:state"
    \\
    \\import { cold, hot } from "./states.state"
    \\import { other } from "./other.state"
    \\
    \\export const root_a = configureState({ slices: [cold, hot] })
    \\export const root_b = configureState({ slices: [other] })
    \\
;

const multi_update_other_zx =
    \\import { useState } from "std:state"
    \\
    \\import { other } from "./other.state"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const [snap, set_other] = useState(other)
    \\
    \\    set_other(d => {
    \\        d.tags = [in, in + 10, in + 20, in + 30]
    \\        d.total += in
    \\    })
    \\
    \\    return snap.total + in
    \\}
    \\
;

const multi_run_a_rx =
    \\<Module>
    \\    <Args in={{ init_cold: bool, step: u64 }} out={u64} />
    \\    <State from="states" as="s" />
    \\    <State from="roots" as="roots" />
    \\    <Provider state={roots.root_a} />
    \\    <Call fn="update_a" in={$in} />
    \\    <Return value={$ctx.update_a} />
    \\</Module>
;

const multi_run_b_rx =
    \\<Module>
    \\    <Args in={u64} out={u64} />
    \\    <State from="other" as="o" />
    \\    <State from="roots" as="roots" />
    \\    <Provider state={roots.root_b} />
    \\    <Call fn="update_b" in={$in} />
    \\    <Return value={$ctx.update_b} />
    \\</Module>
;

const multi_main_rx =
    \\<Module>
    \\    <Args in={{ mode: u64, step: u64 }} out={u64} />
    \\    <State from="states" as="s" />
    \\    <State from="other" as="o" />
    \\    <State from="roots" as="roots" />
    \\    <If on={$in.mode == 0}>
    \\        <Call module="run_a.rx" in={{ init_cold: true, step: $in.step }} />
    \\        <Return value={$ctx.run_a} />
    \\        <Else>
    \\            <If on={$in.mode == 1}>
    \\                <Call module="run_a.rx" in={{ init_cold: false, step: $in.step }} />
    \\                <Return value={$ctx.run_a} />
    \\                <Else>
    \\                    <If on={$in.mode == 2}>
    \\                        <Call module="run_b.rx" in={$in.step} />
    \\                        <Return value={$ctx.run_b} />
    \\                        <Else>
    \\                            <Transaction>
    \\                                <Call module="run_a.rx" in={{ init_cold: false, step: $in.step }} />
    \\                                <Call module="run_b.rx" in={$in.step} />
    \\                            </Transaction>
    \\                            <Return value={$ctx.run_a + $ctx.run_b} />
    \\                        </Else>
    \\                    </If>
    \\                </Else>
    \\            </If>
    \\        </Else>
    \\    </If>
    \\</Module>
;

test "S4a structural codegen: single-root and multi-root emit per-slice SliceArena, buildSliceSrc/Multi, evacuateSlice/Root, and root-header-only evacuation" {
    const allocator = std.testing.allocator;

    var single_bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = single_cold_hot_main_rx }},
        &.{
            .{ .path = "states.state.zx", .source = single_cold_hot_states_zx },
            .{ .path = "update.zx", .source = single_cold_hot_update_zx },
        },
    );

    defer single_bundle.deinit();

    const single_src = findStateSource(&single_bundle) orelse return error.MissingState;

    inline for (.{
        "pub const SliceArena",
        "slice_arenas: [2]SliceArena",
        "evac_count",
        "fn buildSliceSrc(",
        "fn evacuateSlice(",
        "fn tryEvacuateSlice(",
        "fn promoteDirtySlices(",
    }) |needle| {
        if (std.mem.indexOf(u8, single_src, needle) == null) {
            std.debug.print("single-root zxc_state missing '{s}'\n", .{needle});

            return error.MissingExpectedStateSymbol;
        }
    }

    const evac_start = std.mem.indexOf(u8, single_src, "fn evacuate(") orelse return error.MissingEvacuateFn;
    const evac_tail = single_src[evac_start + 12 ..];
    const evac_end_rel = std.mem.indexOf(u8, evac_tail, "\n}\n") orelse evac_tail.len;
    const evac_body = single_src[evac_start .. evac_start + 12 + evac_end_rel];

    try std.testing.expect(std.mem.indexOf(u8, evac_body, "promote") == null);

    var multi_bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{
            .{ .path = "run_a.rx", .text = multi_run_a_rx },
            .{ .path = "run_b.rx", .text = multi_run_b_rx },
            .{ .path = "main.rx", .text = multi_main_rx },
        },
        &.{
            .{ .path = "states.state.zx", .source = single_cold_hot_states_zx },
            .{ .path = "other.state.zx", .source = multi_other_state_zx },
            .{ .path = "roots.state.zx", .source = multi_roots_zx },
            .{ .path = "update_a.zx", .source = single_cold_hot_update_zx },
            .{ .path = "update_b.zx", .source = multi_update_other_zx },
        },
    );

    defer multi_bundle.deinit();

    const multi_src = findStateSource(&multi_bundle) orelse return error.MissingState;

    inline for (.{
        "pub const SliceArena",
        "slice_arenas: [3]SliceArena",
        "evac_count",
        "fn buildSliceSrcMulti(",
        "SLOT_ROOTS",
        "fn evacuateSliceRoot(",
        "fn tryEvacuateSliceRoot(",
        "fn promoteDirtySlicesMulti(",
        "fn accountSliceDeadBytes(",
        "fn rollbackSliceCountings(",
    }) |needle| {
        if (std.mem.indexOf(u8, multi_src, needle) == null) {
            std.debug.print("multi-root zxc_state missing '{s}'\n", .{needle});

            return error.MissingExpectedStateSymbol;
        }
    }

    const multi_evac_start = std.mem.indexOf(u8, multi_src, "fn evacuateRoot(") orelse return error.MissingEvacuateRootFn;
    const multi_evac_tail = multi_src[multi_evac_start + 16 ..];
    const multi_evac_end = std.mem.indexOf(u8, multi_evac_tail, "\n}\n") orelse multi_evac_tail.len;
    const multi_evac_body = multi_src[multi_evac_start .. multi_evac_start + 16 + multi_evac_end];

    try std.testing.expect(std.mem.indexOf(u8, multi_evac_body, "promote") == null);
}

test "S4a runtime: single-root cold 64KB + hot 2,000 updates isolation and 0-leak deinit" {
    const allocator = std.testing.allocator;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = single_cold_hot_main_rx }},
        &.{
            .{ .path = "states.state.zx", .source = single_cold_hot_states_zx },
            .{ .path = "update.zx", .source = single_cold_hot_update_zx },
        },
    );

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\fn unwrapPtr(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| p.child,
        \\        else => T,
        \\    };
        \\}
        \\
        \\fn slotIndexWithField(comptime Root: type, comptime needle: []const u8) usize {
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_0")), needle)) return 0;
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_1")), needle)) return 1;
        \\    @compileError("missing expected field");
        \\}
        \\
        \\test "single-root cold/hot isolation" {
        \\    var gpa: std.heap.DebugAllocator(.{}) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    const RootT = @TypeOf(state.published_root.load(.acquire).*);
        \\    const cold_idx = comptime slotIndexWithField(RootT, "data");
        \\    const hot_idx = comptime slotIndexWithField(RootT, "buf");
        \\    const cold_field = comptime if (cold_idx == 0) "store_0" else "store_1";
        \\    const hot_field = comptime if (hot_idx == 0) "store_0" else "store_1";
        \\
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 42), try req.execute(.{ .init_cold = true, .step = 0 }));
        \\    }
        \\
        \\    const init_root = state.published_root.load(.acquire);
        \\    const cold_init = @field(init_root.*, cold_field);
        \\    try std.testing.expectEqual(@as(usize, 8192), cold_init.data.len);
        \\    try std.testing.expectEqual(@as(u64, 42), cold_init.tag);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[cold_idx].dead_bytes);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[cold_idx].evac_count);
        \\    const cold_ptr_before = @intFromPtr(cold_init.data.ptr);
        \\
        \\    var step: u64 = 1;
        \\    while (step <= 2000) : (step += 1) {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(step, try req.execute(.{ .init_cold = false, .step = step }));
        \\    }
        \\
        \\    try std.testing.expect(state.slice_arenas[hot_idx].evac_count >= 3);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[cold_idx].evac_count);
        \\
        \\    const mid_root = state.published_root.load(.acquire);
        \\    const cold_mid = @field(mid_root.*, cold_field);
        \\    const hot_mid = @field(mid_root.*, hot_field);
        \\    try std.testing.expectEqual(cold_ptr_before, @intFromPtr(cold_mid.data.ptr));
        \\    try std.testing.expectEqual(@as(u64, 0), cold_mid.data.ptr[0]);
        \\    try std.testing.expectEqual(@as(u64, 8191), cold_mid.data.ptr[8191]);
        \\    try std.testing.expectEqual(@as(u64, 2000), hot_mid.count);
        \\    try std.testing.expectEqual(@as(u64, 2000), hot_mid.buf.ptr[0]);
        \\    try std.testing.expectEqual(@as(u64, 2007), hot_mid.buf.ptr[7]);
        \\
        \\    state.releaseRetired();
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[cold_idx].evac_count);
        \\    const final_root = state.published_root.load(.acquire);
        \\    const cold_final = @field(final_root.*, cold_field);
        \\    try std.testing.expectEqual(cold_ptr_before, @intFromPtr(cold_final.data.ptr));
        \\    try std.testing.expectEqual(@as(u64, 0), cold_final.data.ptr[0]);
        \\    try std.testing.expectEqual(@as(u64, 8191), cold_final.data.ptr[8191]);
        \\}
    ;

    const res = try runZigHarness(allocator, &bundle, "-OReleaseSmall", "s4a_isolation_harness.zig", harness);

    res.deinit(allocator);
}

test "S4a runtime: cross-slice borrow survives 5,000 source-slice evacuations" {
    const allocator = std.testing.allocator;

    const states_zx =
        \\import { createState } from "std:state"
        \\
        \\export type Src = {
        \\    payload: u64[],
        \\    rev: u64
        \\}
        \\
        \\export type Dst = {
        \\    snapshot: u64[],
        \\    copied: bool
        \\}
        \\
        \\export const src_slice = createState<Src>({
        \\    name: "src_slice",
        \\    initialState: { payload: [], rev: 0 }
        \\})
        \\
        \\export const dst_slice = createState<Dst>({
        \\    name: "dst_slice",
        \\    initialState: { snapshot: [], copied: false }
        \\})
        \\
    ;

    const borrow_zx =
        \\import { useState } from "std:state"
        \\
        \\import { dst_slice, src_slice } from "./states.state"
        \\
        \\export type Input = {
        \\    op: u64,
        \\    step: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [src_snap, set_src] = useState(src_slice)
        \\    const [dst_snap, set_dst] = useState(dst_slice)
        \\
        \\    if (in.op == 0) {
        \\        set_src(d => {
        \\            d.payload = [
        \\                in.step + 11,
        \\                in.step + 22,
        \\                in.step + 33,
        \\                in.step + 44,
        \\                in.step + 55,
        \\                in.step + 66,
        \\                in.step + 77,
        \\                in.step + 88
        \\            ]
        \\            d.rev += 1
        \\        })
        \\
        \\        return 1
        \\    }
        \\
        \\    if (in.op == 1) {
        \\        set_dst(d => {
        \\            d.snapshot = src_snap.payload
        \\            d.copied = true
        \\        })
        \\
        \\        return src_snap.payload.length
        \\    }
        \\
        \\    set_src(d => {
        \\        d.payload = [
        \\            in.step,
        \\            in.step + 1,
        \\            in.step + 2,
        \\            in.step + 3,
        \\            in.step + 4,
        \\            in.step + 5,
        \\            in.step + 6,
        \\            in.step + 7
        \\        ]
        \\        d.rev += 1
        \\    })
        \\
        \\    return dst_snap.snapshot.length
        \\}
        \\
    ;

    const borrow_rx =
        \\<Module>
        \\    <Args in={{ op: u64, step: u64 }} out={u64} />
        \\    <State from="states" as="s" />
        \\    <Call fn="borrow" in={$in} />
        \\    <Return value={$ctx.borrow} />
        \\</Module>
    ;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = borrow_rx }},
        &.{
            .{ .path = "states.state.zx", .source = states_zx },
            .{ .path = "borrow.zx", .source = borrow_zx },
        },
    );

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\fn unwrapPtr(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| p.child,
        \\        else => T,
        \\    };
        \\}
        \\
        \\fn slotIndexWithField(comptime Root: type, comptime needle: []const u8) usize {
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_0")), needle)) return 0;
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_1")), needle)) return 1;
        \\    @compileError("missing expected field");
        \\}
        \\
        \\test "cross-slice borrow survives 5000 source evacuations" {
        \\    var gpa: std.heap.DebugAllocator(.{}) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    const RootT = @TypeOf(state.published_root.load(.acquire).*);
        \\    const src_idx = comptime slotIndexWithField(RootT, "payload");
        \\    const dst_idx = comptime slotIndexWithField(RootT, "snapshot");
        \\    const dst_field = comptime if (dst_idx == 0) "store_0" else "store_1";
        \\    const src_field = comptime if (src_idx == 0) "store_0" else "store_1";
        \\
        \\    {
        \\        var req0 = state.request();
        \\        defer req0.deinit();
        \\        try std.testing.expectEqual(@as(u64, 1), try req0.execute(.{ .op = 0, .step = 0 }));
        \\    }
        \\    {
        \\        var req1 = state.request();
        \\        defer req1.deinit();
        \\        try std.testing.expectEqual(@as(u64, 8), try req1.execute(.{ .op = 1, .step = 0 }));
        \\    }
        \\
        \\    var step: u64 = 1;
        \\    while (step <= 5000) : (step += 1) {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(@as(u64, 8), try req.execute(.{ .op = 2, .step = step }));
        \\    }
        \\
        \\    state.releaseRetired();
        \\
        \\    try std.testing.expect(state.slice_arenas[src_idx].evac_count >= 5);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[dst_idx].evac_count);
        \\
        \\    const final_root = state.published_root.load(.acquire);
        \\    const dst_final = @field(final_root.*, dst_field);
        \\    const src_final = @field(final_root.*, src_field);
        \\    try std.testing.expect(dst_final.copied);
        \\    try std.testing.expectEqual(@as(usize, 8), dst_final.snapshot.len);
        \\    try std.testing.expectEqualSlices(u64, &.{ 11, 22, 33, 44, 55, 66, 77, 88 }, dst_final.snapshot.ptr[0..8]);
        \\    try std.testing.expectEqual(@as(u64, 5001), src_final.rev);
        \\    try std.testing.expectEqual(@as(u64, 5000), src_final.payload.ptr[0]);
        \\}
    ;

    const res = try runZigHarness(allocator, &bundle, "-OReleaseSmall", "s4a_borrow_harness.zig", harness);

    res.deinit(allocator);
}

test "S4a runtime: multi-root per-slice isolation, cross-root Transaction, and 0-leak deinit" {
    const allocator = std.testing.allocator;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{
            .{ .path = "run_a.rx", .text = multi_run_a_rx },
            .{ .path = "run_b.rx", .text = multi_run_b_rx },
            .{ .path = "main.rx", .text = multi_main_rx },
        },
        &.{
            .{ .path = "states.state.zx", .source = single_cold_hot_states_zx },
            .{ .path = "other.state.zx", .source = multi_other_state_zx },
            .{ .path = "roots.state.zx", .source = multi_roots_zx },
            .{ .path = "update_a.zx", .source = single_cold_hot_update_zx },
            .{ .path = "update_b.zx", .source = multi_update_other_zx },
        },
    );

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\fn unwrapPtr(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| p.child,
        \\        else => T,
        \\    };
        \\}
        \\
        \\fn slotIndexWithField(comptime Root: type, comptime needle: []const u8) usize {
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_0")), needle)) return 0;
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_1")), needle)) return 1;
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_2")), needle)) return 2;
        \\    @compileError("missing expected field");
        \\}
        \\
        \\fn sliceValue(root: anytype, comptime idx: usize) switch (idx) {
        \\    0 => @FieldType(@TypeOf(root.*), "store_0"),
        \\    1 => @FieldType(@TypeOf(root.*), "store_1"),
        \\    2 => @FieldType(@TypeOf(root.*), "store_2"),
        \\    else => unreachable,
        \\} {
        \\    return switch (idx) {
        \\        0 => root.store_0,
        \\        1 => root.store_1,
        \\        2 => root.store_2,
        \\        else => unreachable,
        \\    };
        \\}
        \\
        \\test "multi-root per-slice isolation and cross-root transaction" {
        \\    var gpa: std.heap.DebugAllocator(.{}) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    const RootT = @TypeOf(state.root_cells[0].published_root.load(.acquire).*);
        \\    const cold_idx = comptime slotIndexWithField(RootT, "data");
        \\    const hot_idx = comptime slotIndexWithField(RootT, "buf");
        \\    const other_idx = comptime slotIndexWithField(RootT, "tags");
        \\    const cold_root = State.SLOT_ROOTS[cold_idx];
        \\    const hot_root = State.SLOT_ROOTS[hot_idx];
        \\    const other_root = State.SLOT_ROOTS[other_idx];
        \\
        \\    try std.testing.expectEqual(cold_root, hot_root);
        \\    try std.testing.expect(cold_root != other_root);
        \\
        \\    {
        \\        var req0 = state.request();
        \\        defer req0.deinit();
        \\        try std.testing.expectEqual(@as(u64, 42), try req0.execute(.{ .mode = 0, .step = 0 }));
        \\    }
        \\
        \\    const cold_init = sliceValue(state.root_cells[cold_root].published_root.load(.acquire), cold_idx);
        \\    const cold_ptr_before = @intFromPtr(cold_init.data.ptr);
        \\    try std.testing.expectEqual(@as(usize, 8192), cold_init.data.len);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[cold_idx].dead_bytes);
        \\
        \\    var step: u64 = 1;
        \\    while (step <= 2000) : (step += 1) {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        try std.testing.expectEqual(step, try req.execute(.{ .mode = 1, .step = step }));
        \\    }
        \\
        \\    var b_step: u64 = 1;
        \\    while (b_step <= 10) : (b_step += 1) {
        \\        var req_b = state.request();
        \\        defer req_b.deinit();
        \\        _ = try req_b.execute(.{ .mode = 2, .step = b_step });
        \\    }
        \\
        \\    {
        \\        var req_tx = state.request();
        \\        defer req_tx.deinit();
        \\        const sum = try req_tx.execute(.{ .mode = 3, .step = 100 });
        \\        try std.testing.expectEqual(@as(u64, 2001 + (55 + 100)), sum);
        \\    }
        \\
        \\    try std.testing.expect(state.slice_arenas[hot_idx].evac_count >= 3);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[cold_idx].evac_count);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[other_idx].evac_count);
        \\
        \\    state.releaseRetired();
        \\
        \\    try std.testing.expect(state.slice_arenas[hot_idx].evac_count >= 3);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[cold_idx].evac_count);
        \\    try std.testing.expectEqual(@as(usize, 1), state.slice_arenas[other_idx].evac_count);
        \\    try std.testing.expectEqual(@as(usize, 0), state.slice_arenas[other_idx].dead_bytes);
        \\
        \\    const cold_final = sliceValue(state.root_cells[cold_root].published_root.load(.acquire), cold_idx);
        \\    const hot_final = sliceValue(state.root_cells[hot_root].published_root.load(.acquire), hot_idx);
        \\    const other_final = sliceValue(state.root_cells[other_root].published_root.load(.acquire), other_idx);
        \\
        \\    try std.testing.expectEqual(cold_ptr_before, @intFromPtr(cold_final.data.ptr));
        \\    try std.testing.expectEqual(@as(u64, 0), cold_final.data.ptr[0]);
        \\    try std.testing.expectEqual(@as(u64, 8191), cold_final.data.ptr[8191]);
        \\    try std.testing.expectEqual(@as(u64, 2001), hot_final.count);
        \\    try std.testing.expectEqual(@as(u64, 100), hot_final.buf.ptr[0]);
        \\    try std.testing.expectEqual(@as(u64, 155), other_final.total);
        \\    try std.testing.expectEqual(@as(u64, 100), other_final.tags.ptr[0]);
        \\    try std.testing.expectEqual(@as(u64, 130), other_final.tags.ptr[3]);
        \\}
    ;

    const res = try runZigHarness(allocator, &bundle, "-OReleaseSmall", "s4a_multi_root_harness.zig", harness);

    res.deinit(allocator);
}

test "S4a benchmark: 1,000,000 single-slice updates maintain flat bounded live bytes and RSS plateau" {
    const allocator = std.testing.allocator;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = single_cold_hot_main_rx }},
        &.{
            .{ .path = "states.state.zx", .source = single_cold_hot_states_zx },
            .{ .path = "update.zx", .source = single_cold_hot_update_zx },
        },
    );

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const builtin = @import("builtin");
        \\const State = @import("zxc_state");
        \\
        \\fn unwrapPtr(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| p.child,
        \\        else => T,
        \\    };
        \\}
        \\
        \\fn slotIndexWithField(comptime Root: type, comptime needle: []const u8) usize {
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_0")), needle)) return 0;
        \\    if (@hasField(unwrapPtr(@FieldType(Root, "store_1")), needle)) return 1;
        \\    @compileError("missing expected field");
        \\}
        \\
        \\fn currentMaxRssBytes() u64 {
        \\    const ru = std.posix.getrusage(0);
        \\    return if (builtin.os.tag == .macos) @as(u64, @intCast(ru.maxrss)) else @as(u64, @intCast(ru.maxrss)) * 1024;
        \\}
        \\
        \\test "1M single-slice updates RSS plateau" {
        \\    var gpa: std.heap.DebugAllocator(.{
        \\        .enable_memory_limit = true,
        \\        .stack_trace_frames = 0,
        \\    }) = .init;
        \\    defer std.testing.expect(gpa.deinit() == .ok) catch unreachable;
        \\
        \\    var arena = std.heap.ArenaAllocator.init(gpa.allocator());
        \\    defer arena.deinit();
        \\
        \\    var state = State{ .arena = &arena };
        \\    defer state.deinit();
        \\    try state.initialize();
        \\
        \\    const RootT = @TypeOf(state.published_root.load(.acquire).*);
        \\    const cold_idx = comptime slotIndexWithField(RootT, "data");
        \\    const hot_idx = comptime slotIndexWithField(RootT, "buf");
        \\    const cold_field = comptime if (cold_idx == 0) "store_0" else "store_1";
        \\    const hot_field = comptime if (hot_idx == 0) "store_0" else "store_1";
        \\
        \\    {
        \\        var req0 = state.request();
        \\        defer req0.deinit();
        \\        try std.testing.expectEqual(@as(u64, 42), try req0.execute(.{ .init_cold = true, .step = 0 }));
        \\    }
        \\
        \\    const init_root = state.published_root.load(.acquire);
        \\    const cold_init = @field(init_root.*, cold_field);
        \\    const cold_ptr_before = @intFromPtr(cold_init.data.ptr);
        \\
        \\    var live_100k: usize = 0;
        \\    var live_500k: usize = 0;
        \\    var live_1m: usize = 0;
        \\    var rss_100k: u64 = 0;
        \\    var rss_500k: u64 = 0;
        \\    var rss_1m: u64 = 0;
        \\
        \\    var i: u64 = 1;
        \\    while (i <= 1_000_000) : (i += 1) {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const count = try req.execute(.{ .init_cold = false, .step = i });
        \\        if (i == 100_000) {
        \\            live_100k = gpa.total_requested_bytes;
        \\            rss_100k = currentMaxRssBytes();
        \\        } else if (i == 500_000) {
        \\            live_500k = gpa.total_requested_bytes;
        \\            rss_500k = currentMaxRssBytes();
        \\        } else if (i == 1_000_000) {
        \\            try std.testing.expectEqual(@as(u64, 1_000_000), count);
        \\            live_1m = gpa.total_requested_bytes;
        \\            rss_1m = currentMaxRssBytes();
        \\        }
        \\    }
        \\
        \\    const hot_evac = state.slice_arenas[hot_idx].evac_count;
        \\    const cold_evac = state.slice_arenas[cold_idx].evac_count;
        \\
        \\    std.debug.print(
        \\        "[S4a 1M bench] live_100k={d} live_500k={d} live_1m={d} rss_100k={d} rss_500k={d} rss_1m={d} hot_evac={d} cold_evac={d}\n",
        \\        .{ live_100k, live_500k, live_1m, rss_100k, rss_500k, rss_1m, hot_evac, cold_evac },
        \\    );
        \\
        \\    try std.testing.expect(live_100k <= 256 * 1024);
        \\    try std.testing.expect(live_500k <= 256 * 1024);
        \\    try std.testing.expect(live_1m <= 256 * 1024);
        \\    try std.testing.expect(rss_1m <= rss_100k + 8 * 1024 * 1024);
        \\    try std.testing.expect(hot_evac > 10);
        \\    try std.testing.expectEqual(@as(usize, 0), cold_evac);
        \\
        \\    const final_root = state.published_root.load(.acquire);
        \\    const cold_final = @field(final_root.*, cold_field);
        \\    const hot_final = @field(final_root.*, hot_field);
        \\    try std.testing.expectEqual(cold_ptr_before, @intFromPtr(cold_final.data.ptr));
        \\    try std.testing.expectEqual(@as(u64, 8191), cold_final.data.ptr[8191]);
        \\    try std.testing.expectEqual(@as(u64, 1_000_000), hot_final.count);
        \\    try std.testing.expectEqual(@as(u64, 1_000_000), hot_final.buf.ptr[0]);
        \\}
    ;

    const res = try runZigHarness(allocator, &bundle, "-OReleaseFast", "s4a_1m_bench_harness.zig", harness);

    defer res.deinit(allocator);

    if (res.stderr.len > 0) std.debug.print("{s}", .{res.stderr});
}
