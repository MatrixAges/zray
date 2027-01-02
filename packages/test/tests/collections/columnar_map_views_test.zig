const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

const ModuleSpec = struct {
    path: []const u8,
    text: []const u8,
};

fn compileZx(allocator: std.mem.Allocator, source: []const u8, filename: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, filename);

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);

            const start = @min(issue.span.start, source.len);
            const end = @min(issue.span.end, source.len);

            std.debug.print("unexpected compile diagnostic at {d}..{d} ('{s}'): {s}\n", .{ issue.span.start, issue.span.end, source[start..end], issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            const zcode = try allocator.allocSentinel(u8, code.len, 0);

            @memcpy(zcode, code);
            allocator.free(code);

            var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

            defer ast.deinit(allocator);

            if (ast.errors.len != 0) {
                std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

                return error.TestInvalidEmittedZig;
            }

            return zcode;
        },
    }
}

fn expectCompileError(allocator: std.mem.Allocator, source: []const u8, expected_substr: []const u8) !void {
    const result = try compiler.compile(allocator, source, "cm2_neg.zx");

    defer result.deinit(allocator);

    switch (result) {
        .diagnostic => |issue| {
            if (std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print("expected diagnostic containing '{s}', got '{s}'\n", .{ expected_substr, issue.message });

                return error.TestUnexpectedDiagnosticMessage;
            }
        },
        .source => {
            std.debug.print("expected compile error containing '{s}', but compiled cleanly\n", .{expected_substr});

            return error.TestExpectedCompileError;
        },
    }
}

fn createRtDebugEnv(allocator: std.mem.Allocator) !std.process.Environ.Map {
    var env_map = try std.process.Environ.createMap(std.testing.environ, allocator);

    errdefer env_map.deinit();

    try env_map.put("ZXC_RT_SCRUB", "1");
    try env_map.put("ZXC_RT_GUARD", "1");

    return env_map;
}

fn runGeneratedRunnerOpts(
    allocator: std.mem.Allocator,
    generated_code: []const u8,
    runner_code: []const u8,
    rt_debug: bool,
) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(allocator, &.{ dir_path, "runner.zig" });

    defer allocator.free(runner_path);

    var env_map: ?std.process.Environ.Map = if (rt_debug) try createRtDebugEnv(allocator) else null;

    defer if (env_map) |*em| em.deinit();

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{ "zig", "test", runner_path },
        .environ_map = if (env_map) |*em| em else null,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(proc.stdout);
        allocator.free(proc.stderr);
    }

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n", .{ proc.stdout, proc.stderr, generated_code });

        return error.ChildProcessFailed;
    }
}

fn runGeneratedRunner(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    return runGeneratedRunnerOpts(allocator, generated_code, runner_code, false);
}

fn runGeneratedRunnerRtDebug(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    return runGeneratedRunnerOpts(allocator, generated_code, runner_code, true);
}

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
            "cm2 state diagnostic ({s} at {s}:{d}:{d}): {s}\n",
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

fn runStateHarnessRtDebug(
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

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "harness.zig", .data = harness_src });

    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    try argv.appendSlice(allocator, &.{ "zig", "test", "-OReleaseSafe", "--dep", "application", "--dep", "zxc_state", "--dep", "zxc_abi", "-Mroot=harness.zig" });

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

    var env_map = try createRtDebugEnv(allocator);

    defer env_map.deinit();

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .cwd = .{ .path = tmp_path },
        .environ_map = &env_map,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(120), .clock = .awake } },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("cm2 state harness failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.HarnessTestFailed;
    }
}

fn expectContains(code: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, code, needle) == null) {
        std.debug.print("expected emitted Zig to contain '{s}', got:\n{s}\n", .{ needle, code });

        return error.TestMissingExpectedCodegen;
    }
}

fn expectNotContains(code: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, code, needle) != null) {
        std.debug.print("expected emitted Zig NOT to contain '{s}', got:\n{s}\n", .{ needle, code });

        return error.TestUnexpectedCodegen;
    }
}

test "CM-2: Map.values, Map.keys, Set.values across empty, single, multi-rehash (1->2048), and delete swap-remove alignment" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = { total: u64 }
        \\
        \\export type Output = {
        \\    empty_vals: u64,
        \\    empty_keys: u64,
        \\    empty_set: u64,
        \\    single_val: u64,
        \\    single_key: u64,
        \\    single_set: u64,
        \\    final_size: u64,
        \\    aligned_pairs: u64,
        \\    val_sum: u64,
        \\    set_sum: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_m: Map<u64, u64> = Map.empty()
        \\    const empty_s: Set<u64> = Set.empty()
        \\    const single_m = empty_m.set(7, 70).value
        \\    const single_s = empty_s.add(42).value
        \\
        \\    const seed_m: Map<u64, u64> = Map.empty()
        \\    const seed_s: Set<u64> = Set.empty()
        \\
        \\    const filled = loop({ i: 0, m: seed_m, s: seed_s }, {
        \\        while: st => st.i < in.total,
        \\        next: st => {
        \\            const k = st.i * 3 + 1
        \\            st.m = st.m.set(k, k * 10).value
        \\            st.s = st.s.add(k).value
        \\            st.i += 1
        \\        },
        \\        return: st => ({ m: st.m, s: st.s })
        \\    })
        \\
        \\    const pruned = loop({ i: 0, m: filled.m, s: filled.s }, {
        \\        while: st => st.i < in.total,
        \\        next: st => {
        \\            if (st.i % 3 == 0) {
        \\                const k = st.i * 3 + 1
        \\                st.m = st.m.delete(k).value
        \\                st.s = st.s.delete(k).value
        \\            }
        \\            st.i += 1
        \\        },
        \\        return: st => ({ m: st.m, s: st.s })
        \\    })
        \\
        \\    const m = pruned.m
        \\    const s = pruned.s
        \\    const ks = m.keys
        \\    const vs = m.values
        \\    const sv = s.values
        \\
        \\    const check = loop({ i: 0, ok: 0, sum: 0 }, {
        \\        while: st => st.i < ks.length,
        \\        next: st => {
        \\            const k = ks[st.i]
        \\            const v = vs[st.i]
        \\            const looked = m.get(k) ?? 0
        \\            if (looked == v && v == k * 10) {
        \\                st.ok += 1
        \\            }
        \\            st.sum += v
        \\            st.i += 1
        \\        },
        \\        return: st => ({ ok: st.ok, sum: st.sum })
        \\    })
        \\
        \\    const set_sum = sv.reduce((acc, x) => acc + x, 0).part
        \\
        \\    return {
        \\        empty_vals: empty_m.values.length,
        \\        empty_keys: empty_m.keys.length,
        \\        empty_set: empty_s.values.length,
        \\        single_val: single_m.values[0],
        \\        single_key: single_m.keys[0],
        \\        single_set: single_s.values[0],
        \\        final_size: m.size,
        \\        aligned_pairs: check.ok,
        \\        val_sum: check.sum,
        \\        set_sum
        \\    }
        \\}
    ;

    const zcode = try compileZx(allocator, source, "cm2_rehash_swap_remove.zx");

    defer allocator.free(zcode);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "rehash 1->2048 and swap-remove 1:1 alignment" {
        \\    const total: u64 = 2048;
        \\    var expected_count: u64 = 0;
        \\    var expected_key_sum: u64 = 0;
        \\    var i: u64 = 0;
        \\    while (i < total) : (i += 1) {
        \\        if (i % 3 != 0) {
        \\            expected_count += 1;
        \\            expected_key_sum += i * 3 + 1;
        \\        }
        \\    }
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .total = total });
        \\    try std.testing.expectEqual(@as(u64, 0), out.empty_vals);
        \\    try std.testing.expectEqual(@as(u64, 0), out.empty_keys);
        \\    try std.testing.expectEqual(@as(u64, 0), out.empty_set);
        \\    try std.testing.expectEqual(@as(u64, 70), out.single_val);
        \\    try std.testing.expectEqual(@as(u64, 7), out.single_key);
        \\    try std.testing.expectEqual(@as(u64, 42), out.single_set);
        \\    try std.testing.expectEqual(expected_count, out.final_size);
        \\    try std.testing.expectEqual(expected_count, out.aligned_pairs);
        \\    try std.testing.expectEqual(expected_key_sum * 10, out.val_sum);
        \\    try std.testing.expectEqual(expected_key_sum, out.set_sum);
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, zcode, runner);
}

test "CM-2: zero-allocation .filter(pred).value.{length,is_empty,is_not_empty} fusion on slices and Map/Set views" {
    const allocator = std.testing.allocator;

    const slice_fusion_src =
        \\export type Input = { items: u64[], threshold: u64 }
        \\
        \\export type Output = {
        \\    cnt: u64,
        \\    empty_hi: bool,
        \\    non_empty_lo: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const cnt = in.items.filter(v => v >= in.threshold).value.length
        \\    const empty_hi = in.items.filter(v => v > 999999).value.is_empty
        \\    const non_empty_lo = in.items.filter(v => v >= in.threshold).value.is_not_empty
        \\
        \\    return { cnt, empty_hi, non_empty_lo }
        \\}
    ;

    const slice_zcode = try compileZx(allocator, slice_fusion_src, "cm2_slice_filter_fusion.zx");

    defer allocator.free(slice_zcode);

    try expectContains(slice_zcode, "@intFromBool");
    try expectNotContains(slice_zcode, "ArrayList");

    const slice_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "slice filter length/is_empty/is_not_empty with failing_allocator" {
        \\    const items = [_]u64{ 10, 250, 305, 499, 500, 720, 42 };
        \\    const out = try gen.executeIn(std.testing.failing_allocator, .{
        \\        .items = &items,
        \\        .threshold = 300,
        \\    });
        \\    try std.testing.expectEqual(@as(u64, 4), out.cnt);
        \\    try std.testing.expect(out.empty_hi);
        \\    try std.testing.expect(out.non_empty_lo);
        \\}
    ;

    try runGeneratedRunner(allocator, slice_zcode, slice_runner);

    const gh_scan_src =
        \\export type Input = { users: u64, scans: u64 }
        \\
        \\export type Output = { total_online: u64, key_matches: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const init_seen: Map<string, u64> = Map.empty()
        \\
        \\    const last_seen = loop({ i: 0, m: init_seen }, {
        \\        while: s => s.i < in.users,
        \\        next: s => {
        \\            const key = match s.i % 2 {
        \\                0 => `u_${s.i}`,
        \\                _ => `github_actor_long_${s.i}`
        \\            }
        \\            mut slot = s.m.get(key) ?? 0
        \\            slot = 1000 + (s.i % 600)
        \\            s.i += 1
        \\        },
        \\        return: s => s.m
        \\    })
        \\
        \\    return loop({ q: 0, total_online: 0, key_matches: 0 }, {
        \\        while: s => s.q < in.scans,
        \\        next: s => {
        \\            s.total_online += countOnline(last_seen, 1450)
        \\            s.key_matches += last_seen.keys.filter(k => k.length > 12).value.length
        \\            s.q += 1
        \\        },
        \\        return: s => ({ total_online: s.total_online, key_matches: s.key_matches })
        \\    })
        \\}
        \\
        \\function countOnline(last_seen: Map<string, u64>, now: u64): u64 {
        \\    const cutoff = now >= 300 ? now - 300 : 0
        \\    const has_any = last_seen.values.filter(at => at >= cutoff).value.is_not_empty
        \\    const none_future = last_seen.values.filter(at => at > now + 1000).value.is_empty
        \\    const active = last_seen.values.filter(at => at >= cutoff).value.length
        \\
        \\    if (!has_any || !none_future) {
        \\        return 0
        \\    }
        \\
        \\    return active
        \\}
    ;

    const gh_zcode = try compileZx(allocator, gh_scan_src, "cm2_gh_online_scan.zx");

    defer allocator.free(gh_zcode);

    try expectContains(gh_zcode, ".valuesSlice()");
    try expectContains(gh_zcode, "@intFromBool");

    const gh_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\const CountingAlloc = struct {
        \\    backing: std.mem.Allocator,
        \\    allocs: usize = 0,
        \\
        \\    fn allocator(self: *CountingAlloc) std.mem.Allocator {
        \\        return .{
        \\            .ptr = self,
        \\            .vtable = &.{
        \\                .alloc = alloc,
        \\                .resize = resize,
        \\                .remap = remap,
        \\                .free = free,
        \\            },
        \\        };
        \\    }
        \\
        \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAlloc = @ptrCast(@alignCast(ctx));
        \\        self.allocs += 1;
        \\        return self.backing.rawAlloc(len, alignment, ret_addr);
        \\    }
        \\
        \\    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *CountingAlloc = @ptrCast(@alignCast(ctx));
        \\        return self.backing.rawResize(memory, alignment, new_len, ret_addr);
        \\    }
        \\
        \\    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *CountingAlloc = @ptrCast(@alignCast(ctx));
        \\        return self.backing.rawRemap(memory, alignment, new_len, ret_addr);
        \\    }
        \\
        \\    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *CountingAlloc = @ptrCast(@alignCast(ctx));
        \\        self.backing.rawFree(memory, alignment, ret_addr);
        \\    }
        \\};
        \\
        \\test "1 scan vs 200 scans perform identical allocator calls (0 per scan)" {
        \\    var arena1 = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena1.deinit();
        \\    var ca1 = CountingAlloc{ .backing = arena1.allocator() };
        \\    const out1 = try gen.executeIn(ca1.allocator(), .{ .users = 240, .scans = 1 });
        \\
        \\    var arena200 = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena200.deinit();
        \\    var ca200 = CountingAlloc{ .backing = arena200.allocator() };
        \\    const out200 = try gen.executeIn(ca200.allocator(), .{ .users = 240, .scans = 200 });
        \\
        \\    try std.testing.expect(out1.total_online > 0);
        \\    try std.testing.expectEqual(@as(u64, 120), out1.key_matches);
        \\    try std.testing.expectEqual(out1.total_online * 200, out200.total_online);
        \\    try std.testing.expectEqual(out1.key_matches * 200, out200.key_matches);
        \\    try std.testing.expectEqual(ca1.allocs, ca200.allocs);
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, gh_zcode, gh_runner);
}

test "CM-2: nested slice Map<string, u64[]>.values zero-copy view" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = { base: u64 }
        \\
        \\export type Output = { groups: u64, elem_sum: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const m0: Map<string, u64[]> = Map.empty()
        \\    const m1 = m0.set("empty", []).value
        \\    const m2 = m1.set("pair", [in.base, in.base + 1]).value
        \\    const m3 = m2.set("triple_long_umbra_key", [10, 20, 30]).value
        \\
        \\    const groups = m3.values
        \\    const elem_sum = groups.reduce((acc, g) => acc + g.reduce((s, x) => s + x, 0).part, 0).part
        \\
        \\    return { groups: groups.length, elem_sum }
        \\}
    ;

    const zcode = try compileZx(allocator, source, "cm2_nested_slice_values.zx");

    defer allocator.free(zcode);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "nested slice values view" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .base = 5 });
        \\    try std.testing.expectEqual(@as(u64, 3), out.groups);
        \\    try std.testing.expectEqual(@as(u64, 71), out.elem_sum);
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, zcode, runner);
}

test "CM-2 + DX-94: UmbraStr Tier-1/2/3 Map.keys & Set.values COW, local escape under SCRUB+GUARD, and checkAllAllocationFailures OOM zero-leak" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = { count: u64, mode: u64 }
        \\
        \\export type Output = string[]
        \\
        \\export default function (in: Input): Output {
        \\    return match in.mode {
        \\        0 => escapedMapKeys(in.count),
        \\        1 => escapedSetValues(in.count),
        \\        _ => tier2CowKeys()
        \\    }
        \\}
        \\
        \\function escapedMapKeys(count: u64): string[] {
        \\    const init_m: Map<string, u64> = Map.empty()
        \\    const m0 = init_m.set("", 0).value.set("external_umbra_static_key_alpha", 99).value
        \\
        \\    const m = loop({ i: 1, acc: m0 }, {
        \\        while: s => s.i <= count,
        \\        next: s => {
        \\            const k = match s.i % 2 {
        \\                0 => `k_${s.i}`,
        \\                _ => `in12_${s.i}`
        \\            }
        \\            s.acc = s.acc.set(k, s.i).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return m.keys
        \\}
        \\
        \\function escapedSetValues(count: u64): string[] {
        \\    const init_s: Set<string> = Set.empty()
        \\    const s0 = init_s.add("").value.add("external_set_umbra_static_beta").value
        \\
        \\    const set_v = loop({ i: 1, acc: s0 }, {
        \\        while: s => s.i <= count,
        \\        next: s => {
        \\            const k = `s_${s.i}`
        \\            s.acc = s.acc.add(k).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return set_v.values
        \\}
        \\
        \\function tier2CowKeys(): string[] {
        \\    const m0: Map<string, u64> = Map.empty()
        \\    const m1 = m0.set("short_a", 1).value.set("external_key_before_cow_mutation", 2).value
        \\    const snap = m1.keys
        \\    const m2 = m1.set("added_after", 3).value.delete("short_a").value
        \\    const first_direct = m2.keys[0]
        \\
        \\    if (first_direct.is_empty) {
        \\        return []
        \\    }
        \\
        \\    return copy(snap)
        \\}
    ;

    const zcode = try compileZx(allocator, source, "cm2_umbra_escape_oom.zx");

    defer allocator.free(zcode);

    const pub_zcode = try std.mem.replaceOwned(u8, allocator, zcode, "const zx = struct {", "pub const zx = struct {");

    defer allocator.free(pub_zcode);

    try expectContains(pub_zcode, "freeKeysOwnedPartial");
    try expectContains(pub_zcode, "keysOwnedSlice");

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\fn freeEscapedKeys(alloc: std.mem.Allocator, items: []const []const u8) void {
        \\    for (items) |s| {
        \\        if (s.len > 0 and s.len <= 12) alloc.free(s);
        \\    }
        \\    alloc.free(items);
        \\}
        \\
        \\fn runOomProbe(alloc: std.mem.Allocator) !void {
        \\    var scratch_buf: [16384]u8 align(64) = undefined;
        \\    var fba = std.heap.FixedBufferAllocator.init(&scratch_buf);
        \\    const setup = fba.allocator();
        \\
        \\    var m: gen.zx.Map([]const u8, u64) = .{};
        \\    m = (try m.set(setup, "", 0, true))[0];
        \\    m = (try m.set(setup, "external_umbra_static_key_alpha", 99, true))[0];
        \\    m = (try m.set(setup, "in12_1", 1, true))[0];
        \\    m = (try m.set(setup, "k_2", 2, true))[0];
        \\    m = (try m.set(setup, "in12_3", 3, true))[0];
        \\    m = (try m.set(setup, "k_4", 4, true))[0];
        \\
        \\    const mk = try m.keysOwnedSlice(alloc);
        \\    defer freeEscapedKeys(alloc, mk);
        \\    try std.testing.expectEqual(@as(usize, 6), mk.len);
        \\    try std.testing.expectEqualStrings("", mk[0]);
        \\    try std.testing.expectEqualStrings("external_umbra_static_key_alpha", mk[1]);
        \\
        \\    var s: gen.zx.Set([]const u8) = .{};
        \\    s = (try s.add(setup, "", true))[0];
        \\    s = (try s.add(setup, "external_set_umbra_static_beta", true))[0];
        \\    s = (try s.add(setup, "s_1", true))[0];
        \\    s = (try s.add(setup, "s_2", true))[0];
        \\    s = (try s.add(setup, "s_3", true))[0];
        \\
        \\    const sv = try s.valuesOwnedSlice(alloc);
        \\    defer freeEscapedKeys(alloc, sv);
        \\    try std.testing.expectEqual(@as(usize, 5), sv.len);
        \\    try std.testing.expectEqualStrings("", sv[0]);
        \\    try std.testing.expectEqualStrings("external_set_umbra_static_beta", sv[1]);
        \\}
        \\
        \\test "Tier-3 local escape under SCRUB+GUARD and Tier-2 COW snapshot" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const mk = try gen.execute(&arena, .{ .count = 6, .mode = 0 });
        \\    try std.testing.expectEqual(@as(usize, 8), mk.len);
        \\    try std.testing.expectEqualStrings("", mk[0]);
        \\    try std.testing.expectEqualStrings("external_umbra_static_key_alpha", mk[1]);
        \\    try std.testing.expectEqualStrings("in12_1", mk[2]);
        \\    try std.testing.expectEqualStrings("k_2", mk[3]);
        \\
        \\    const sv = try gen.execute(&arena, .{ .count = 5, .mode = 1 });
        \\    try std.testing.expectEqual(@as(usize, 7), sv.len);
        \\    try std.testing.expectEqualStrings("", sv[0]);
        \\    try std.testing.expectEqualStrings("external_set_umbra_static_beta", sv[1]);
        \\    try std.testing.expectEqualStrings("s_1", sv[2]);
        \\
        \\    const cow = try gen.execute(&arena, .{ .count = 0, .mode = 2 });
        \\    try std.testing.expectEqual(@as(usize, 2), cow.len);
        \\    try std.testing.expectEqualStrings("short_a", cow[0]);
        \\    try std.testing.expectEqualStrings("external_key_before_cow_mutation", cow[1]);
        \\}
        \\
        \\test "DX-94: checkAllAllocationFailures on keysOwnedSlice / valuesOwnedSlice leaks 0 bytes" {
        \\    try std.testing.checkAllAllocationFailures(std.testing.allocator, runOomProbe, .{});
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, pub_zcode, runner);
}

test "CM-2: RX $state / $in .values/.keys and <State> multi-epoch promotion under SCRUB+GUARD" {
    const allocator = std.testing.allocator;

    const rx_specs = [_]ModuleSpec{
        .{
            .path = "main.rx",
            .text =
            \\<Module>
            \\    <Args
            \\        in={{ user: string, ts: u64, cutoff: u64 }}
            \\        out={{ rx_vals: u64, rx_keys: u64, rx_tags: u64, active: u64 }}
            \\    />
            \\
            \\    <State from="online" as="o" />
            \\
            \\    <Call fn="touch" in={$in} />
            \\
            \\    <Call
            \\        fn="summarize"
            \\        in={{
            \\            vals: $state.o.online.seen.values,
            \\            keys: $state.o.online.seen.keys,
            \\            tags: $state.o.online.tags.values,
            \\            active: $ctx.touch
            \\        }}
            \\    />
            \\
            \\    <Return value={$ctx.summarize} />
            \\</Module>
            ,
        },
    };

    const zx_sources = [_]ProjectSource{
        .{
            .path = "online.state.zx",
            .source =
            \\import { createState } from "std:state"
            \\
            \\export type OnlineState = {
            \\    seen: Map<string, u64>,
            \\    tags: Set<string>
            \\}
            \\
            \\export const online = createState<OnlineState>({
            \\    name: "online",
            \\    initialState: {
            \\        seen: Map.empty(),
            \\        tags: Set.empty()
            \\    }
            \\})
            ,
        },
        .{
            .path = "touch.zx",
            .source =
            \\import { useState } from "std:state"
            \\
            \\import { online } from "./online.state"
            \\
            \\export type Input = { user: string, ts: u64, cutoff: u64 }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const [cur, set_online] = useState(online)
            \\
            \\    const next_seen = cur.seen.set(in.user, in.ts).value
            \\
            \\    set_online(d => {
            \\        d.seen = d.seen.set(in.user, in.ts).value
            \\        d.tags = d.tags.add(in.user).value
            \\    })
            \\
            \\    return next_seen.values.filter(at => at >= in.cutoff).value.length
            \\}
            ,
        },
        .{
            .path = "summarize.zx",
            .source =
            \\export type Input = {
            \\    vals: u64[],
            \\    keys: string[],
            \\    tags: string[],
            \\    active: u64
            \\}
            \\
            \\export type Output = {
            \\    rx_vals: u64,
            \\    rx_keys: u64,
            \\    rx_tags: u64,
            \\    active: u64
            \\}
            \\
            \\export default function (in: Input): Output {
            \\    return {
            \\        rx_vals: in.vals.length,
            \\        rx_keys: in.keys.length,
            \\        rx_tags: in.tags.length,
            \\        active: in.active
            \\    }
            \\}
            ,
        },
    };

    var bundle = try compileStateProject(allocator, "main.rx", &rx_specs, &zx_sources);

    defer bundle.deinit();

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "state multi-epoch Map.values/keys and Set.values under SCRUB+GUARD" {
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
        \\    const users = [_][]const u8{
        \\        "alice",
        \\        "long_github_handle_bob_01",
        \\        "carol",
        \\        "long_github_handle_dave_02",
        \\        "erin",
        \\        "long_github_handle_frank_03",
        \\    };
        \\
        \\    for (users, 0..) |u, idx| {
        \\        var tmp: [64]u8 = undefined;
        \\        const dyn = try std.fmt.bufPrint(&tmp, "{s}", .{u});
        \\        const ts: u64 = 1000 + @as(u64, idx) * 100;
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const out = try req.execute(.{
        \\            .user = dyn,
        \\            .ts = ts,
        \\            .cutoff = 1200,
        \\        });
        \\        @memset(&tmp, 0xAA);
        \\        try std.testing.expectEqual(@as(u64, idx + 1), out.rx_vals);
        \\        try std.testing.expectEqual(@as(u64, idx + 1), out.rx_keys);
        \\        try std.testing.expectEqual(@as(u64, idx + 1), out.rx_tags);
        \\        const expected_active: u64 = if (idx < 2) 0 else @as(u64, idx - 1);
        \\        try std.testing.expectEqual(expected_active, out.active);
        \\    }
        \\}
    ;

    try runStateHarnessRtDebug(allocator, &bundle, harness);
}

test "CM-2: negative diagnostics for Set.keys, mutating borrowed views, and E3 live view across mut projection" {
    const allocator = std.testing.allocator;

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const s0: Set<u64> = Set.empty()
        \\    const s = s0.add(in.x).value
        \\
        \\    return s.keys.length
        \\}
    ,
        "field access requires an object",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m0: Map<u64, u64> = Map.empty()
        \\    const m = m0.set(1, in.x).value
        \\
        \\    mut vs = m.values
        \\
        \\    vs[0] = 2
        \\
        \\    return vs[0]
        \\}
    ,
        "mutable place expression",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m0: Map<u64, u64> = Map.empty()
        \\    const m = m0.set(1, in.x).value
        \\    const vs = m.values
        \\
        \\    return mutateView(mut vs)
        \\}
        \\
        \\function mutateView(mut xs: u64[]): u64 {
        \\    xs[0] = 2
        \\
        \\    return xs[0]
        \\}
    ,
        "read-only",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const init_m: Map<string, u64> = Map.empty()
        \\    const seeded = init_m.set("a", in.x).value
        \\
        \\    return loop({ i: 0, m: seeded }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            s.i += bumpWithLiveView(mut s.m)
        \\        },
        \\        return: s => s.i
        \\    })
        \\}
        \\
        \\function bumpWithLiveView(mut m: Map<string, u64>): u64 {
        \\    const vs = m.values
        \\
        \\    mut slot = m.get("a") ?? 0
        \\
        \\    slot += vs.length
        \\
        \\    return slot
        \\}
    ,
        "borrowed",
    );
}

test "CM-3: SIMD FilterCount multi-width u8/u16/u32/u64/i64/f64 and flipped predicate tail parity" {
    const allocator = std.testing.allocator;

    const src =
        \\export type Input = {
        \\    bytes: u8[],
        \\    shorts: u16[],
        \\    words: u32[],
        \\    quads: u64[],
        \\    signed: i64[],
        \\    floats: f64[],
        \\    b_thr: u8,
        \\    s_thr: u16,
        \\    w_thr: u32,
        \\    q_thr: u64,
        \\    i_thr: i64,
        \\    f_thr: f64
        \\}
        \\
        \\export type Output = {
        \\    c_b: u64,
        \\    c_s: u64,
        \\    c_w: u64,
        \\    c_q: u64,
        \\    c_q_flip: u64,
        \\    c_i: u64,
        \\    c_f: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return {
        \\        c_b: in.bytes.filter(v => v >= in.b_thr).value.length,
        \\        c_s: in.shorts.filter(v => v == in.s_thr).value.length,
        \\        c_w: in.words.filter(v => v > in.w_thr).value.length,
        \\        c_q: in.quads.filter(v => v >= in.q_thr).value.length,
        \\        c_q_flip: in.quads.filter(v => in.q_thr <= v).value.length,
        \\        c_i: in.signed.filter(v => v < in.i_thr).value.length,
        \\        c_f: in.floats.filter(v => v >= in.f_thr).value.length
        \\    }
        \\}
    ;

    const zcode = try compileZx(allocator, src, "cm3_simd_filter_count_widths.zx");

    defer allocator.free(zcode);

    try expectContains(zcode, "@select(");
    try expectContains(zcode, "@reduce(.Add");
    try expectNotContains(zcode, "ArrayList");

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "multi-width SIMD FilterCount matches scalar oracle across vector and tail boundaries" {
        \\    const lengths = [_]usize{ 0, 1, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 259 };
        \\    var bytes_buf: [259]u8 = undefined;
        \\    var shorts_buf: [259]u16 = undefined;
        \\    var words_buf: [259]u32 = undefined;
        \\    var quads_buf: [259]u64 = undefined;
        \\    var signed_buf: [259]i64 = undefined;
        \\    var floats_buf: [259]f64 = undefined;
        \\
        \\    for (0..259) |idx| {
        \\        bytes_buf[idx] = @intCast((idx * 37 + 11) % 251);
        \\        shorts_buf[idx] = @intCast((idx * 13) % 7);
        \\        words_buf[idx] = @intCast((idx * 997 + 3) % 5000);
        \\        quads_buf[idx] = @as(u64, idx) * 17 + 1000;
        \\        signed_buf[idx] = @as(i64, @intCast(idx)) * 11 - 900;
        \\        floats_buf[idx] = @as(f64, @floatFromInt(idx)) * 1.5 - 80.0;
        \\    }
        \\
        \\    for (lengths) |n| {
        \\        const b = bytes_buf[0..n];
        \\        const s = shorts_buf[0..n];
        \\        const w = words_buf[0..n];
        \\        const q = quads_buf[0..n];
        \\        const sg = signed_buf[0..n];
        \\        const fl = floats_buf[0..n];
        \\
        \\        const out = try gen.executeIn(std.testing.failing_allocator, .{
        \\            .bytes = b,
        \\            .shorts = s,
        \\            .words = w,
        \\            .quads = q,
        \\            .signed = sg,
        \\            .floats = fl,
        \\            .b_thr = 120,
        \\            .s_thr = 3,
        \\            .w_thr = 2500,
        \\            .q_thr = 2100,
        \\            .i_thr = -100,
        \\            .f_thr = 45.0,
        \\        });
        \\
        \\        var eb: u64 = 0;
        \\        for (b) |v| eb += @intFromBool(v >= 120);
        \\        var es: u64 = 0;
        \\        for (s) |v| es += @intFromBool(v == 3);
        \\        var ew: u64 = 0;
        \\        for (w) |v| ew += @intFromBool(v > 2500);
        \\        var eq: u64 = 0;
        \\        for (q) |v| eq += @intFromBool(v >= 2100);
        \\        var ei: u64 = 0;
        \\        for (sg) |v| ei += @intFromBool(v < -100);
        \\        var ef: u64 = 0;
        \\        for (fl) |v| ef += @intFromBool(v >= 45.0);
        \\
        \\        try std.testing.expectEqual(eb, out.c_b);
        \\        try std.testing.expectEqual(es, out.c_s);
        \\        try std.testing.expectEqual(ew, out.c_w);
        \\        try std.testing.expectEqual(eq, out.c_q);
        \\        try std.testing.expectEqual(eq, out.c_q_flip);
        \\        try std.testing.expectEqual(ei, out.c_i);
        \\        try std.testing.expectEqual(ef, out.c_f);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, zcode, runner);
}

test "DX-141: Set<u8[]>.values and Map<u8[], u64>.keys across all 3 UmbraStr tiers and state_active" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = { count: u64, mode: u64 }
        \\
        \\export type Output = {
        \\    keys: u8[][],
        \\    first_len: u64,
        \\    total_len: u64,
        \\    match_count: u64,
        \\    has_long: bool,
        \\    all_valid: bool,
        \\    view_count: u64,
        \\    extra_len: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return match in.mode {
        \\        0 => pureMapKeys(in.count),
        \\        1 => pureSetValues(in.count),
        \\        2 => stateActiveMapKeys(in.count),
        \\        _ => stateActiveSetValues(in.count)
        \\    }
        \\}
        \\
        \\function buildMap(count: u64): Map<u8[], u64> {
        \\    const init_m: Map<u8[], u64> = Map.empty()
        \\    const seeded = init_m.set("".bytes, 0).value.set("external_umbra_bytes_key_alpha".bytes, 99).value
        \\
        \\    return loop({ i: 1, acc: seeded }, {
        \\        while: s => s.i <= count,
        \\        next: s => {
        \\            const k = match s.i % 2 {
        \\                0 => `kb_${s.i}`.bytes,
        \\                _ => `long_umbra_bytes_${s.i}`.bytes
        \\            }
        \\
        \\            s.acc = s.acc.set(k, s.i).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\function buildSet(count: u64): Set<u8[]> {
        \\    const init_s: Set<u8[]> = Set.empty()
        \\    const seeded = init_s.add("".bytes).value.add("external_umbra_bytes_set_beta".bytes).value
        \\
        \\    return loop({ i: 1, acc: seeded }, {
        \\        while: s => s.i <= count,
        \\        next: s => {
        \\            const k = match s.i % 2 {
        \\                0 => `sb_${s.i}`.bytes,
        \\                _ => `long_umbra_set_bytes_${s.i}`.bytes
        \\            }
        \\
        \\            s.acc = s.acc.add(k).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\function pureMapKeys(count: u64): Output {
        \\    const m = buildMap(count)
        \\    const first_len = m.keys[1].length
        \\    const lengths = m.keys.map(k => k.length).value
        \\    const map_sum = lengths.reduce((acc, n) => acc + n, 0).part
        \\    const direct_sum = m.keys.reduce((acc, k) => acc + k.length, 0).part
        \\    const match_count = m.keys.filter(k => k.length > 12).value.length
        \\    const has_long = m.keys.some(k => k.length > 20)
        \\    const all_valid = m.keys.every(k => k.length < 100)
        \\    const ks = m.keys
        \\    const view_count = ks.length
        \\    const same_sum: u64 = map_sum == direct_sum ? 1 : 0
        \\    const extra_len = ks[0].length + ks[1].length + same_sum
        \\
        \\    return {
        \\        keys: m.keys,
        \\        first_len,
        \\        total_len: direct_sum,
        \\        match_count,
        \\        has_long,
        \\        all_valid,
        \\        view_count,
        \\        extra_len
        \\    }
        \\}
        \\
        \\function pureSetValues(count: u64): Output {
        \\    const s = buildSet(count)
        \\    const first_len = s.values[1].length
        \\    const lengths = s.values.map(v => v.length).value
        \\    const map_sum = lengths.reduce((acc, n) => acc + n, 0).part
        \\    const direct_sum = s.values.reduce((acc, v) => acc + v.length, 0).part
        \\    const match_count = s.values.filter(v => v.length > 12).value.length
        \\    const has_long = s.values.some(v => v.length > 20)
        \\    const all_valid = s.values.every(v => v.length < 100)
        \\    const vs = s.values
        \\    const view_count = vs.length
        \\    const same_sum: u64 = map_sum == direct_sum ? 1 : 0
        \\    const extra_len = vs[0].length + vs[1].length + same_sum
        \\
        \\    return {
        \\        keys: s.values,
        \\        first_len,
        \\        total_len: direct_sum,
        \\        match_count,
        \\        has_long,
        \\        all_valid,
        \\        view_count,
        \\        extra_len
        \\    }
        \\}
        \\
        \\function stateActiveMapKeys(count: u64): Output {
        \\    const m = buildMap(count)
        \\    const buf0: u8[] = Array.withCapacity(4)
        \\
        \\    mut buf = buf0
        \\
        \\    buf = buf.push('A').value
        \\
        \\    const rows0: u8[][] = Array.withCapacity(4)
        \\
        \\    mut rows = rows0
        \\
        \\    rows = rows.push(copy(m.keys[1])).value
        \\
        \\    const first_len = m.keys[1].length
        \\    const tagged = m.keys.map(k => copy(k).push('!').value).value
        \\    const match_count = m.keys.filter(k => k.length > 12).value.length
        \\    const total_len = m.keys.reduce((acc, k) => acc + k.length, 0).part
        \\    const has_long = m.keys.some(k => k.length > 20)
        \\    const all_valid = m.keys.every(k => k.length < 100)
        \\    const ks = m.keys
        \\    const view_count = ks.length
        \\    const extra_len = buf.length + rows[0].length + tagged[1].length + ks[1].length
        \\
        \\    return {
        \\        keys: m.keys,
        \\        first_len,
        \\        total_len,
        \\        match_count,
        \\        has_long,
        \\        all_valid,
        \\        view_count,
        \\        extra_len
        \\    }
        \\}
        \\
        \\function stateActiveSetValues(count: u64): Output {
        \\    const s = buildSet(count)
        \\    const buf0: u8[] = Array.withCapacity(4)
        \\
        \\    mut buf = buf0
        \\
        \\    buf = buf.push('B').value
        \\
        \\    const rows0: u8[][] = Array.withCapacity(4)
        \\
        \\    mut rows = rows0
        \\
        \\    rows = rows.push(copy(s.values[1])).value
        \\
        \\    const first_len = s.values[1].length
        \\    const tagged = s.values.map(v => copy(v).push('!').value).value
        \\    const match_count = s.values.filter(v => v.length > 12).value.length
        \\    const total_len = s.values.reduce((acc, v) => acc + v.length, 0).part
        \\    const has_long = s.values.some(v => v.length > 20)
        \\    const all_valid = s.values.every(v => v.length < 100)
        \\    const vs = s.values
        \\    const view_count = vs.length
        \\    const extra_len = buf.length + rows[0].length + tagged[1].length + vs[1].length
        \\
        \\    return {
        \\        keys: s.values,
        \\        first_len,
        \\        total_len,
        \\        match_count,
        \\        has_long,
        \\        all_valid,
        \\        view_count,
        \\        extra_len
        \\    }
        \\}
    ;

    const zcode = try compileZx(allocator, source, "dx141_u8_slice_umbra_views.zx");

    defer allocator.free(zcode);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "DX-141 Map<u8[], u64>.keys and Set<u8[]>.values Tier-1/2/3 and state_active" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\
        \\    const pm = try gen.execute(&arena, .{ .count = 4, .mode = 0 });
        \\    try std.testing.expectEqual(@as(usize, 6), pm.keys.len);
        \\    try std.testing.expectEqualStrings("", pm.keys[0]);
        \\    try std.testing.expectEqualStrings("external_umbra_bytes_key_alpha", pm.keys[1]);
        \\    try std.testing.expectEqualStrings("long_umbra_bytes_1", pm.keys[2]);
        \\    try std.testing.expectEqualStrings("kb_2", pm.keys[3]);
        \\    try std.testing.expectEqual(@as(u64, 30), pm.first_len);
        \\    try std.testing.expectEqual(@as(u64, 3), pm.match_count);
        \\    try std.testing.expect(pm.has_long);
        \\    try std.testing.expect(pm.all_valid);
        \\    try std.testing.expectEqual(@as(u64, 6), pm.view_count);
        \\    try std.testing.expectEqual(@as(u64, 31), pm.extra_len);
        \\
        \\    const ps = try gen.execute(&arena, .{ .count = 4, .mode = 1 });
        \\    try std.testing.expectEqual(@as(usize, 6), ps.keys.len);
        \\    try std.testing.expectEqualStrings("", ps.keys[0]);
        \\    try std.testing.expectEqualStrings("external_umbra_bytes_set_beta", ps.keys[1]);
        \\    try std.testing.expectEqualStrings("long_umbra_set_bytes_1", ps.keys[2]);
        \\    try std.testing.expectEqualStrings("sb_2", ps.keys[3]);
        \\    try std.testing.expectEqual(@as(u64, 29), ps.first_len);
        \\    try std.testing.expectEqual(@as(u64, 3), ps.match_count);
        \\    try std.testing.expect(ps.has_long);
        \\    try std.testing.expect(ps.all_valid);
        \\    try std.testing.expectEqual(@as(u64, 6), ps.view_count);
        \\    try std.testing.expectEqual(@as(u64, 30), ps.extra_len);
        \\
        \\    const sm = try gen.execute(&arena, .{ .count = 4, .mode = 2 });
        \\    try std.testing.expectEqual(@as(usize, 6), sm.keys.len);
        \\    try std.testing.expectEqualStrings("external_umbra_bytes_key_alpha", sm.keys[1]);
        \\    try std.testing.expectEqual(pm.first_len, sm.first_len);
        \\    try std.testing.expectEqual(pm.total_len, sm.total_len);
        \\    try std.testing.expectEqual(pm.match_count, sm.match_count);
        \\    try std.testing.expect(sm.has_long);
        \\    try std.testing.expect(sm.all_valid);
        \\    try std.testing.expectEqual(@as(u64, 6), sm.view_count);
        \\    try std.testing.expectEqual(@as(u64, 1 + 30 + 31 + 30), sm.extra_len);
        \\
        \\    const ss = try gen.execute(&arena, .{ .count = 4, .mode = 3 });
        \\    try std.testing.expectEqual(@as(usize, 6), ss.keys.len);
        \\    try std.testing.expectEqualStrings("external_umbra_bytes_set_beta", ss.keys[1]);
        \\    try std.testing.expectEqual(ps.first_len, ss.first_len);
        \\    try std.testing.expectEqual(ps.total_len, ss.total_len);
        \\    try std.testing.expectEqual(ps.match_count, ss.match_count);
        \\    try std.testing.expect(ss.has_long);
        \\    try std.testing.expect(ss.all_valid);
        \\    try std.testing.expectEqual(@as(u64, 6), ss.view_count);
        \\    try std.testing.expectEqual(@as(u64, 1 + 29 + 30 + 29), ss.extra_len);
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, zcode, runner);
}
