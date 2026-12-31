const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");

const NativeHostModule = struct {
    name: []const u8,
    source: []const u8,
};

const counting_allocator_src =
    \\const CountingAllocator = struct {
    \\    child: std.mem.Allocator,
    \\    live_bytes: usize = 0,
    \\    peak_live_bytes: usize = 0,
    \\    total_alloc_bytes: usize = 0,
    \\    alloc_count: usize = 0,
    \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
    \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    \\    }
    \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
    \\        self.live_bytes += len;
    \\        self.total_alloc_bytes += len;
    \\        self.alloc_count += 1;
    \\        if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
    \\        return ptr;
    \\    }
    \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
    \\        if (new_len >= buf.len) {
    \\            const delta = new_len - buf.len;
    \\            self.live_bytes += delta;
    \\            self.total_alloc_bytes += delta;
    \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
    \\        } else {
    \\            self.live_bytes -= buf.len - new_len;
    \\        }
    \\        return true;
    \\    }
    \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
    \\        if (new_len >= buf.len) {
    \\            const delta = new_len - buf.len;
    \\            self.live_bytes += delta;
    \\            self.total_alloc_bytes += delta;
    \\            if (self.live_bytes > self.peak_live_bytes) self.peak_live_bytes = self.live_bytes;
    \\        } else {
    \\            self.live_bytes -= buf.len - new_len;
    \\        }
    \\        return ptr;
    \\    }
    \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        self.live_bytes -= buf.len;
    \\        self.child.rawFree(buf, alignment, ret_addr);
    \\    }
    \\};
;

fn runModuleBundleTest(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    host_module: ?NativeHostModule,
    check_source: ?fn (bundle: *const compiler.zig.ModuleBundle) anyerror!void,
    runner_code: []const u8,
) !void {
    if (check_source) |check_fn| {
        try check_fn(bundle);
    }

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    var arg_arena = std.heap.ArenaAllocator.init(allocator);

    defer arg_arena.deinit();

    const scratch = arg_arena.allocator();

    const entry_file = if (std.mem.endsWith(u8, bundle.entry.name, ".zig"))
        bundle.entry.name
    else
        try std.fmt.allocPrint(scratch, "{s}.zig", .{bundle.entry.name});
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "zxc_abi.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = entry_file, .data = bundle.entry.source });

    const ModuleSpec = struct {
        stem: []const u8,
        file: []const u8,
        path: []const u8,
        source: []const u8,
    };

    var mod_specs = try scratch.alloc(ModuleSpec, bundle.modules.len);

    for (bundle.modules, 0..) |mod, i| {
        const stem = if (std.mem.endsWith(u8, mod.name, ".zig"))
            mod.name[0 .. mod.name.len - 4]

        else
            mod.name;

        const file = if (std.mem.endsWith(u8, mod.name, ".zig"))
            mod.name

        else
            try std.fmt.allocPrint(scratch, "{s}.zig", .{stem});
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = file, .data = mod.source });

        mod_specs[i] = .{
            .stem = stem,
            .file = file,
            .path = try std.fs.path.join(scratch, &.{ dir_path, file }),
            .source = mod.source,
        };
    }

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(scratch, &.{ dir_path, "runner.zig" });
    const entry_path = try std.fs.path.join(scratch, &.{ dir_path, entry_file });
    const abi_path = try std.fs.path.join(scratch, &.{ dir_path, "zxc_abi.zig" });
    var argv: std.ArrayList([]const u8) = .empty;
    const root_arg = try std.fmt.allocPrint(scratch, "-Mroot={s}", .{runner_path});
    const app_arg = try std.fmt.allocPrint(scratch, "-Mapplication={s}", .{entry_path});
    const abi_arg = try std.fmt.allocPrint(scratch, "-Mzxc_abi={s}", .{abi_path});

    try argv.appendSlice(scratch, &.{ "zig", "test", "--dep", "application" });

    if (host_module) |hm| {
        try argv.appendSlice(scratch, &.{ "--dep", hm.name });
    }

    try argv.appendSlice(scratch, &.{ root_arg, "--dep", "zxc_abi" });

    var host_arg: ?[]const u8 = null;
    var host_abi_arg: ?[]const u8 = null;
    var host_abi_name: ?[]const u8 = null;

    if (host_module) |hm| {
        const host_file = try std.fmt.allocPrint(scratch, "{s}.zig", .{hm.name});

        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = host_file, .data = hm.source });

        const host_path = try std.fs.path.join(scratch, &.{ dir_path, host_file });
        host_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ hm.name, host_path });

        try argv.appendSlice(scratch, &.{ "--dep", hm.name });

        for (0..bundle.native_modules.count()) |row| {
            const native = bundle.native_modules.at(row);

            if (native.identity == null) continue;
            if (!std.mem.eql(u8, native.import_name, hm.name)) continue;

            const view = try compiler.zig.abi_view.render(scratch, bundle.type_names, &.{.{ .name = native.specifier, .identity = native.key() }}, true);
            const abi_stem = try std.fmt.allocPrint(scratch, "{s}_abi", .{hm.name});
            const abi_file = try std.fmt.allocPrint(scratch, "{s}.zig", .{abi_stem});

            try tmp.dir.writeFile(std.testing.io, .{ .sub_path = abi_file, .data = view });

            const host_abi_path = try std.fs.path.join(scratch, &.{ dir_path, abi_file });
            host_abi_name = abi_stem;
            host_abi_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ abi_stem, host_abi_path });

            break;
        }
    }

    for (mod_specs) |spec| {
        if (std.mem.indexOf(u8, bundle.entry.source, spec.stem) != null) {
            try argv.appendSlice(scratch, &.{ "--dep", spec.stem });
        }
    }

    try argv.append(scratch, app_arg);

    for (mod_specs) |spec| {
        try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi" });

        if (host_module) |hm| {
            try argv.appendSlice(scratch, &.{ "--dep", hm.name });
        }

        for (mod_specs) |other| {
            if (!std.mem.eql(u8, other.stem, spec.stem) and std.mem.indexOf(u8, spec.source, other.stem) != null) {
                try argv.appendSlice(scratch, &.{ "--dep", other.stem });
            }
        }

        const mod_arg = try std.fmt.allocPrint(scratch, "-M{s}={s}", .{ spec.stem, spec.path });

        try argv.append(scratch, mod_arg);
    }

    if (host_arg) |ha| {
        if (host_abi_name) |abi_name| {
            const dep_map = try std.fmt.allocPrint(scratch, "zxc_abi={s}", .{abi_name});

            try argv.appendSlice(scratch, &.{ "--dep", dep_map, ha });
            try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi_canonical=zxc_abi", host_abi_arg.? });
        } else {
            try argv.appendSlice(scratch, &.{ "--dep", "zxc_abi", ha });
        }
    }

    try argv.append(scratch, abi_arg);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("emitted runner failed:\n{s}\n{s}\n--- entry ---\n{s}\n", .{ proc.stdout, proc.stderr, bundle.entry.source });

        return error.ChildProcessFailed;
    }
}

fn checkRxLoopCallThreadScratch(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer {
        std.debug.print("--- RX loop entry ---\n{s}\n", .{bundle.entry.source});

        for (bundle.modules) |mod| {
            std.debug.print("--- module {s} ---\n{s}\n", .{ mod.name, mod.source });
        }
    }

    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".callThread(allocator, ") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena.allocator()") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null);

    var found_thread_module = false;

    for (bundle.modules) |mod| {
        if (std.mem.indexOf(u8, mod.source, "fn callThread(") != null) {
            found_thread_module = true;

            try std.testing.expect(std.mem.indexOf(u8, mod.source, "zx_scratch_allocator: std.mem.Allocator") != null);
            try std.testing.expect(std.mem.indexOf(u8, mod.source, "callValue(zx_scratch_allocator,") != null);
            try std.testing.expect(std.mem.indexOf(u8, mod.source, "zx_scratch_arena") == null);
        }
    }

    try std.testing.expect(found_thread_module);
}

test "RX Loop callThread recycles scratch arena in O(1) across 1000 iterations while preserving durable state" {
    const allocator = std.testing.allocator;

    const init_src =
        \\export type LoopState = {
        \\    i: u64,
        \\    limit: u64,
        \\    total: u64,
        \\    kept: u64[]
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = LoopState
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u64[] = []
        \\
        \\    return {
        \\        i: 0,
        \\        limit: in,
        \\        total: 0,
        \\        kept: empty
        \\    }
        \\}
    ;
    const helper_src =
        \\export type Temp = {
        \\    label: string,
        \\    items: u64[]
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = Temp
        \\
        \\export default function (in: Input): Output {
        \\    const label = `iter-${in}`
        \\
        \\    const prefix: u64[] = [
        \\        in,
        \\        in + 1,
        \\        in + 2,
        \\        in + 3
        \\    ]
        \\
        \\    const empty: u64[] = []
        \\
        \\    const items = loop({ items: empty, k: 0 }, {
        \\        while: s => s.k < 32,
        \\        next: s => {
        \\            s.items = s.items.push(in + s.k).value
        \\            s.k += 1
        \\        },
        \\        return: s => s.items
        \\    })
        \\
        \\    const rem = in % 3
        \\
        \\    const tag = match {
        \\        rem.is_zero => `a-${in}`,
        \\        rem == 1 => `b-${in}`,
        \\        _ => `c-${in}`
        \\    }
        \\
        \\    const final_items = items.push(prefix[3] + tag.length).value
        \\
        \\    return {
        \\        label,
        \\        items: final_items
        \\    }
        \\}
    ;
    const score_src =
        \\import type { Temp } from "./helper"
        \\
        \\export type Input = {
        \\    first: Temp,
        \\    second: Temp
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const { first, second } = in
        \\
        \\    const first_sum =
        \\        first.label.length + first.items.length + first.items[0] + first.items[31] +
        \\        first.items[32]
        \\
        \\    const second_sum =
        \\        second.label.length + second.items.length + second.items[0] + second.items[31] +
        \\        second.items[32]
        \\
        \\    return first_sum + second_sum
        \\}
    ;
    const combine_src =
        \\import type { LoopState } from "./init"
        \\
        \\export type Input = {
        \\    state: LoopState,
        \\    delta: u64
        \\}
        \\
        \\export type Output = LoopState
        \\
        \\export default function (in: Input): Output {
        \\    const { state, delta } = in
        \\
        \\    const rem = state.i % 100
        \\    const next_kept = rem.is_zero ? state.kept.push(state.i).value : state.kept
        \\
        \\    return {
        \\        i: state.i + 1,
        \\        limit: state.limit,
        \\        total: state.total + delta,
        \\        kept: next_kept
        \\    }
        \\}
    ;
    const step_rx =
        \\<Module>
        \\    <Type from="init" as="Init" />
        \\
        \\    <Args in={Init.LoopState} out={Init.LoopState} />
        \\
        \\    <Task name="first" out={$ctx.helper}>
        \\        <Call fn="helper" in={$in.i} />
        \\    </Task>
        \\
        \\    <Task name="second" out={$ctx.helper}>
        \\        <Call fn="helper" in={$in.i + 1} />
        \\    </Task>
        \\
        \\    <Call
        \\        fn="score"
        \\        in={{
        \\            first: $ctx.task.first,
        \\            second: $ctx.task.second
        \\        }}
        \\    />
        \\
        \\    <Call
        \\        fn="combine"
        \\        in={{
        \\            state: $in,
        \\            delta: $ctx.score
        \\        }}
        \\    />
        \\
        \\    <Return value={$ctx.combine} />
        \\</Module>
    ;
    const main_rx =
        \\<Module>
        \\    <Type from="init" as="Init" />
        \\
        \\    <Args in={u64} out={Init.LoopState} />
        \\
        \\    <Call fn="init" in={$in} />
        \\
        \\    <Loop on={$in.i < $in.limit}>
        \\        <Call module="step" />
        \\    </Loop>
        \\
        \\    <Return value={$ctx.step} />
        \\</Module>
    ;

    var parsed_main = try rx.parseXml(allocator, main_rx);

    defer parsed_main.deinit();

    try std.testing.expect(parsed_main.value == .node);

    var parsed_step = try rx.parseXml(allocator, step_rx);

    defer parsed_step.deinit();

    try std.testing.expect(parsed_step.value == .node);

    var inferred = try rx_analysis.project.infer(allocator, .{
        .entry = "main.rx",
        .modules = &.{
            .{ .path = "main.rx", .node = parsed_main.value.node },
            .{ .path = "step.rx", .node = parsed_step.value.node },
        },
        .sources = &.{
            .{ .path = "init.zx", .source = init_src },
            .{ .path = "helper.zx", .source = helper_src },
            .{ .path = "score.zx", .source = score_src },
            .{ .path = "combine.zx", .source = combine_src },
        },
    });

    defer inferred.deinit();

    if (inferred.value == .diagnostic) {
        std.debug.print("unexpected rx diagnostic: {s}: {s}\n", .{ inferred.value.diagnostic.path, inferred.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    const contract = inferred.value.contract;

    try std.testing.expect(try compiler.validateIr(allocator, contract.program) == null);

    const analysis_view: compiler.AnalysisResult = .{
        .arena = std.heap.ArenaAllocator.init(allocator),
        .value = .{ .ir = contract.program },
        .nominal_types = contract.nominal_types,
    };

    var bundle = try compiler.zig.emitModules(allocator, &analysis_view);

    defer bundle.deinit();

    try runModuleBundleTest(allocator, &bundle, null, checkRxLoopCallThreadScratch,
        \\const std = @import("std");
        \\const app = @import("application");
    ++ "\n" ++ counting_allocator_src ++ "\n" ++
        \\test "runtime 1000-iteration RX Loop callThread scratch recycling" {
        \\    var backing = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer backing.deinit();
        \\    var counting: CountingAllocator = .{ .child = backing.allocator() };
        \\    const out = try app.executeIn(counting.allocator(), 1000);
        \\    var expected_total: u64 = 0;
        \\    var buf1: [32]u8 = undefined;
        \\    var buf2: [32]u8 = undefined;
        \\    var tag_buf1: [32]u8 = undefined;
        \\    var tag_buf2: [32]u8 = undefined;
        \\    for (0..1000) |i| {
        \\        const label1 = std.fmt.bufPrint(&buf1, "iter-{d}", .{i}) catch unreachable;
        \\        const label2 = std.fmt.bufPrint(&buf2, "iter-{d}", .{i + 1}) catch unreachable;
        \\        const tag1 = std.fmt.bufPrint(&tag_buf1, "{c}-{d}", .{
        \\            switch (i % 3) {
        \\                0 => @as(u8, 'a'),
        \\                1 => 'b',
        \\                else => 'c',
        \\            },
        \\            i,
        \\        }) catch unreachable;
        \\        const tag2 = std.fmt.bufPrint(&tag_buf2, "{c}-{d}", .{
        \\            switch ((i + 1) % 3) {
        \\                0 => @as(u8, 'a'),
        \\                1 => 'b',
        \\                else => 'c',
        \\            },
        \\            i + 1,
        \\        }) catch unreachable;
        \\        const first_sum = label1.len + 33 + i + (i + 31) + ((i + 3) + tag1.len);
        \\        const second_sum = label2.len + 33 + (i + 1) + (i + 32) + ((i + 4) + tag2.len);
        \\        expected_total += first_sum + second_sum;
        \\    }
        \\    try std.testing.expectEqual(@as(u64, 1000), out.i);
        \\    try std.testing.expectEqual(expected_total, out.total);
        \\    try std.testing.expectEqual(@as(usize, 10), out.kept.len);
        \\    for (0..10) |k| {
        \\        try std.testing.expectEqual(@as(u64, k * 100), out.kept[k]);
        \\    }
        \\    try std.testing.expect(counting.alloc_count <= 32);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 64 * 1024);
        \\}
    );
}

fn checkReadOnlyExternalUsesIterationScratch(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- read-only external entry ---\n{s}\n", .{bundle.entry.source});

    const uses_iter = std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_arena") != null and
        std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_allocator") != null and
        std.mem.indexOf(u8, bundle.entry.source, ".rewindRetainingCapacity()") != null;

    const uses_stack = std.mem.indexOf(u8, bundle.entry.source, "formatInt(") != null;

    try std.testing.expect(uses_iter or uses_stack);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "concat(allocator,") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "allocator.alloc(u8,") == null);
}

test "ZX loop read-only external call without opaque handle uses zx_iteration_allocator in O(1) memory" {
    const allocator = std.testing.allocator;

    const d_zx_src =
        \\export declare function probeText(text: string): u64
        \\export declare function probeBytes(data: u8[]): bool
    ;
    const host_zig_src =
        \\pub fn probeText(text: []const u8) u64 {
        \\    var h: u64 = 0;
        \\    for (text) |b| h +%= b;
        \\    return h;
        \\}
        \\pub fn probeBytes(data: []const u8) bool {
        \\    return data.len > 0 and data[0] == 'k';
        \\}
    ;
    const main_src =
        \\import probe from "zig:io_probe"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, total: 0 }, {
        \\        while: s => s.i < 500,
        \\        next: s => {
        \\            const msg = `k-${s.i}`
        \\            const h = probe.probeText(msg)
        \\            const ok = probe.probeBytes(msg.bytes)
        \\            s.total += h + (ok ? 1 : 0)
        \\            s.i += 1
        \\        },
        \\        return: s => s.total
        \\    })
        \\}
    ;

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{
            .specifier = "zig:io_probe",
            .path = "io_probe.d.zx",
            .source = d_zx_src,
            .module = "io_probe",
        }},
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    var bundle = try compiler.zig.emitModules(allocator, &analysis);

    defer bundle.deinit();

    try runModuleBundleTest(allocator, &bundle, .{ .name = "io_probe", .source = host_zig_src }, checkReadOnlyExternalUsesIterationScratch,
        \\const std = @import("std");
        \\const app = @import("application");
    ++ "\n" ++ counting_allocator_src ++ "\n" ++
        \\test "runtime O(1) read-only external loop scratch" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out = try app.executeValue(counting.allocator(), {});
        \\    var expected: u64 = 0;
        \\    var buf: [32]u8 = undefined;
        \\    for (0..500) |i| {
        \\        const msg = std.fmt.bufPrint(&buf, "k-{d}", .{i}) catch unreachable;
        \\        var h: u64 = 0;
        \\        for (msg) |b| h +%= b;
        \\        expected += h + 1;
        \\    }
        \\    try std.testing.expectEqual(expected, out);
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\    try std.testing.expect(counting.peak_live_bytes <= 32 * 1024);
        \\    try std.testing.expect(counting.total_alloc_bytes <= 32 * 1024);
        \\}
    );
}

fn checkOpaqueExternalRemainsDurable(bundle: *const compiler.zig.ModuleBundle) !void {
    errdefer std.debug.print("--- opaque external entry ---\n{s}\n", .{bundle.entry.source});

    const uses_durable_alloc =
        std.mem.indexOf(u8, bundle.entry.source, "allocator.alloc(u8,") != null or
        std.mem.indexOf(u8, bundle.entry.source, "concat(allocator,") != null;

    try std.testing.expect(uses_durable_alloc);
    try std.testing.expect(std.mem.indexOf(u8, bundle.entry.source, "zx_iteration_allocator") == null);
}

test "ZX loop external call with opaque ref handle conservatively escapes temporary slices to durable allocator" {
    const allocator = std.testing.allocator;

    const d_zx_src =
        \\export declare ref Sink {
        \\    ownership: borrowed,
        \\    sync: false
        \\}
        \\
        \\export declare function pushSlice(sink: Sink, text: string): void
        \\
        \\export declare function checksumSink(sink: Sink): u64
    ;
    const host_zig_src =
        \\pub const Sink = @import("zxc_abi").native.@"zig:sink_host".Sink;
        \\pub const HostSink = struct {
        \\    items: [32][]const u8 = undefined,
        \\    len: usize = 0,
        \\};
        \\pub fn fromSink(value: *HostSink) Sink {
        \\    return @ptrCast(value);
        \\}
        \\pub fn pushSlice(sink: Sink, text: []const u8) void {
        \\    const s: *HostSink = @ptrCast(@alignCast(@constCast(sink)));
        \\    if (s.len < s.items.len) {
        \\        s.items[s.len] = text;
        \\        s.len += 1;
        \\    }
        \\}
        \\pub fn checksumSink(sink: Sink) u64 {
        \\    const s: *const HostSink = @ptrCast(@alignCast(sink));
        \\    var sum: u64 = 0;
        \\    for (s.items[0..s.len]) |item| {
        \\        sum += item.len;
        \\        for (item) |b| sum += b;
        \\    }
        \\    return sum;
        \\}
    ;
    const main_src =
        \\import host from "zig:sink_host"
        \\
        \\import type { Sink } from "zig:sink_host"
        \\
        \\export type Input = { sink: Sink, n: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const done = loop(0, {
        \\        while: i => i < in.n,
        \\        next: i => {
        \\            const msg = `entry-${i}`
        \\            host.pushSlice(in.sink, msg)
        \\            i += 1
        \\        }
        \\    })
        \\
        \\    return host.checksumSink(in.sink) + done
        \\}
    ;

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{
            .specifier = "zig:sink_host",
            .path = "sink_host.d.zx",
            .source = d_zx_src,
            .module = "sink_host",
        }},
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    var bundle = try compiler.zig.emitModules(allocator, &analysis);

    defer bundle.deinit();

    try runModuleBundleTest(allocator, &bundle, .{ .name = "sink_host", .source = host_zig_src }, checkOpaqueExternalRemainsDurable,
        \\const std = @import("std");
        \\const app = @import("application");
        \\const host = @import("sink_host");
        \\test "runtime opaque external preserves durable slices across loop" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    var sink: host.HostSink = .{};
        \\    const out = try app.executeIn(arena.allocator(), .{
        \\        .sink = host.fromSink(&sink),
        \\        .n = 16,
        \\    });
        \\    var expected: u64 = 16;
        \\    var buf: [32]u8 = undefined;
        \\    for (0..16) |i| {
        \\        const msg = std.fmt.bufPrint(&buf, "entry-{d}", .{i}) catch unreachable;
        \\        expected += msg.len;
        \\        for (msg) |b| expected += b;
        \\    }
        \\    try std.testing.expectEqual(expected, out);
        \\}
    );
}
