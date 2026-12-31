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
            "ju2 state diagnostic ({s} at {s}:{d}:{d}): {s}\n",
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

fn runStateHarnessOpts(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    harness_src: []const u8,
    rt_debug: bool,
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

    var env_map: ?std.process.Environ.Map = if (rt_debug) try createRtDebugEnv(allocator) else null;

    defer if (env_map) |*em| em.deinit();

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .cwd = .{ .path = tmp_path },
        .environ_map = if (env_map) |*em| em else null,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(120), .clock = .awake } },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("ju2 state harness failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.HarnessTestFailed;
    }
}

fn runStateHarness(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    harness_src: []const u8,
) !void {
    return runStateHarnessOpts(allocator, bundle, harness_src, false);
}

fn runStateHarnessRtDebug(
    allocator: std.mem.Allocator,
    bundle: *const compiler.zig.ModuleBundle,
    harness_src: []const u8,
) !void {
    return runStateHarnessOpts(allocator, bundle, harness_src, true);
}

test "JU-2: SWAR formatInt edge values and zero-alloc loop formatting" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    uvals: u64[],
        \\    ivals: i64[],
        \\    i32s: i32[],
        \\    u8s: u8[]
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const u_acc = loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < in.uvals.length,
        \\        next: s => {
        \\            const txt = `${in.uvals[s.i]}`
        \\            const bs = txt.bytes
        \\
        \\            s.acc = (s.acc *% 131) +% bs.length +% bs[0] +% bs[bs.length - 1]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    const i_acc = loop({ i: 0, acc: u_acc }, {
        \\        while: s => s.i < in.ivals.length,
        \\        next: s => {
        \\            const txt = `${in.ivals[s.i]}`
        \\            const bs = txt.bytes
        \\
        \\            s.acc = (s.acc *% 131) +% bs.length +% bs[0] +% bs[bs.length - 1]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    const small_i = loop({ i: 0, acc: i_acc }, {
        \\        while: s => s.i < in.i32s.length,
        \\        next: s => {
        \\            const txt = `${in.i32s[s.i]}`
        \\            const bs = txt.bytes
        \\
        \\            s.acc = (s.acc *% 131) +% bs.length +% bs[0] +% bs[bs.length - 1]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return loop({ i: 0, acc: small_i }, {
        \\        while: s => s.i < in.u8s.length,
        \\        next: s => {
        \\            const txt = `${in.u8s[s.i]}`
        \\            const bs = txt.bytes
        \\
        \\            s.acc = (s.acc *% 131) +% bs.length +% bs[0] +% bs[bs.length - 1]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const zcode = try compileZx(allocator, source, "ju2_format_int_edges.zx");

    defer allocator.free(zcode);

    try std.testing.expect(std.mem.indexOf(u8, zcode, "swarPack4x4") != null);
    try std.testing.expect(std.mem.indexOf(u8, zcode, "formatU64") != null);
    try std.testing.expect(std.mem.indexOf(u8, zcode, "digits2") != null);
    try std.testing.expect(std.mem.indexOf(u8, zcode, "std.fmt.printInt") == null);
    try std.testing.expect(std.mem.indexOf(u8, zcode, "std.mem.concat") == null);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\fn expectFmtAcc(acc: u64, text: []const u8) u64 {
        \\    return (acc *% 131) +% text.len +% text[0] +% text[text.len - 1];
        \\}
        \\
        \\test "formatInt boundaries zero heap alloc" {
        \\    const uvals = [_]u64{
        \\        0,
        \\        1,
        \\        9,
        \\        10,
        \\        99,
        \\        100,
        \\        9999,
        \\        10000,
        \\        99999999,
        \\        100000000,
        \\        9999999999999999,
        \\        10000000000000000,
        \\        std.math.maxInt(u64),
        \\    };
        \\    const ivals = [_]i64{
        \\        0,
        \\        -1,
        \\        -10,
        \\        -99,
        \\        -100,
        \\        -99999999,
        \\        std.math.minInt(i64),
        \\        std.math.maxInt(i64),
        \\    };
        \\    const i32s = [_]i32{
        \\        std.math.minInt(i32),
        \\        -1,
        \\        0,
        \\        std.math.maxInt(i32),
        \\    };
        \\    const u8s = [_]u8{ 0, 9, 10, 99, 100, 255 };
        \\
        \\    var ref_buf: [64]u8 = undefined;
        \\    var expected: u64 = 0;
        \\    for (uvals) |v| {
        \\        const s = try std.fmt.bufPrint(&ref_buf, "{d}", .{v});
        \\        expected = expectFmtAcc(expected, s);
        \\    }
        \\    for (ivals) |v| {
        \\        const s = try std.fmt.bufPrint(&ref_buf, "{d}", .{v});
        \\        expected = expectFmtAcc(expected, s);
        \\    }
        \\    for (i32s) |v| {
        \\        const s = try std.fmt.bufPrint(&ref_buf, "{d}", .{v});
        \\        expected = expectFmtAcc(expected, s);
        \\    }
        \\    for (u8s) |v| {
        \\        const s = try std.fmt.bufPrint(&ref_buf, "{d}", .{v});
        \\        expected = expectFmtAcc(expected, s);
        \\    }
        \\
        \\    const actual = try gen.executeIn(std.testing.failing_allocator, .{
        \\        .uvals = &uvals,
        \\        .ivals = &ivals,
        \\        .i32s = &i32s,
        \\        .u8s = &u8s,
        \\    });
        \\    try std.testing.expectEqual(expected, actual);
        \\}
    ;

    try runGeneratedRunner(allocator, zcode, runner);
}

test "JU-2: template normalization, <= 128B prologue stack buffer zero-alloc, and escaping/>128B boundary" {
    const allocator = std.testing.allocator;

    const stack_source =
        \\export type Input = { label: string, flag: bool, n: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty_t = `${""}`
        \\    const lit_t = `${"a"}${"b"}c`
        \\    const single_str = `${in.label}`
        \\    const single_bool = `${in.flag}`
        \\
        \\    const short_acc = loop({ i: 0, acc: empty_t.length + lit_t.length + single_str.length + single_bool.length }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            const line = `[item:${in.label}#${s.i}]`
        \\
        \\            s.acc = (s.acc *% 31) +% line.length +% line.bytes[0] +% line.bytes[line.length - 1]
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return short_acc
        \\}
    ;

    const stack_zcode = try compileZx(allocator, stack_source, "ju2_tpl_stack.zx");

    defer allocator.free(stack_zcode);

    try std.testing.expect(std.mem.indexOf(u8, stack_zcode, "std.mem.concat") == null);
    try std.testing.expect(std.mem.indexOf(u8, stack_zcode, "[128]u8") != null or std.mem.indexOf(u8, stack_zcode, "u8 = undefined") != null);

    const stack_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "non-escaping <= 128B and passthrough templates execute with zero heap allocs" {
        \\    var exp: u64 = 0 + 3 + 3 + 4;
        \\    var buf: [128]u8 = undefined;
        \\    for (0..10) |i| {
        \\        const line = try std.fmt.bufPrint(&buf, "[item:zxc#{d}]", .{i});
        \\        exp = (exp *% 31) +% line.len +% line[0] +% line[line.len - 1];
        \\    }
        \\    const got = try gen.executeIn(std.testing.failing_allocator, .{
        \\        .label = "zxc",
        \\        .flag = true,
        \\        .n = 10,
        \\    });
        \\    try std.testing.expectEqual(exp, got);
        \\}
    ;

    try runGeneratedRunner(allocator, stack_zcode, stack_runner);

    const escape_source =
        \\export type Input = { tag: string, n: u64, wide: string }
        \\
        \\export type Output = { short_ret: string, long_ret: string }
        \\
        \\export default function (in: Input): Output {
        \\    const short_ret = `k=${in.tag}:${in.n}`
        \\    const long_ret = `prefix-${in.wide}-${in.wide}-${in.wide}-${in.n}`
        \\
        \\    return { short_ret, long_ret }
        \\}
    ;

    const escape_zcode = try compileZx(allocator, escape_source, "ju2_tpl_escape.zx");

    defer allocator.free(escape_zcode);

    try std.testing.expect(std.mem.indexOf(u8, escape_zcode, "std.mem.concat") == null);

    const escape_runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "escaping and > 128B templates return valid arena-allocated slices" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const wide = "0123456789abcdef0123456789abcdef0123456789abcdef";
        \\    const out = try gen.execute(&arena, .{
        \\        .tag = "umbra",
        \\        .n = 42,
        \\        .wide = wide,
        \\    });
        \\    try std.testing.expectEqualStrings("k=umbra:42", out.short_ret);
        \\    const exp_long = try std.fmt.allocPrint(std.testing.allocator, "prefix-{s}-{s}-{s}-42", .{ wide, wide, wide });
        \\    defer std.testing.allocator.free(exp_long);
        \\    try std.testing.expect(out.long_ret.len > 128);
        \\    try std.testing.expectEqualStrings(exp_long, out.long_ret);
        \\}
    ;

    try runGeneratedRunner(allocator, escape_zcode, escape_runner);
}

test "JU-2: Map<string, u64> & Set<string> UmbraStr 0..64B lengths, 4B prefix collisions, and rehash growth" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = { keys: string[], lookup: string[] }
        \\
        \\export type Output = {
        \\    map_len: u64,
        \\    set_len: u64,
        \\    hit_sum: u64,
        \\    miss_count: u64,
        \\    deleted_val: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_map: Map<string, u64> = #{}
        \\    const empty_set: Set<string> = Set.empty()
        \\
        \\    const built = loop({ i: 0, m: empty_map, s: empty_set }, {
        \\        while: st => st.i < in.keys.length,
        \\        next: st => {
        \\            const k = in.keys[st.i]
        \\
        \\            st.m = st.m.set(k, st.i + 100).value
        \\            st.s = st.s.add(k).value
        \\            st.i += 1
        \\        }
        \\    })
        \\
        \\    const grown = loop({ i: 0, m: built.m, s: built.s }, {
        \\        while: st => st.i < 120,
        \\        next: st => {
        \\            const k = match st.i.is_even { true => `g${st.i}`, _ => `grown_long_prefix_key_${st.i}` }
        \\
        \\            st.m = st.m.set(k, st.i + 1000).value
        \\            st.s = st.s.add(k).value
        \\            st.i += 1
        \\        }
        \\    })
        \\
        \\    const [m_del, deleted] = grown.m.delete("abcd1234567A")
        \\
        \\    const s_del = grown.s.delete("abcd1234567A").value
        \\
        \\    return loop({ i: 0, hit_sum: 0, miss_count: 0 }, {
        \\        while: st => st.i < in.lookup.length,
        \\        next: st => {
        \\            const q = in.lookup[st.i]
        \\            const v = m_del.get(q)
        \\
        \\            if (v.is_not_null && s_del.has(q)) {
        \\                st.hit_sum += v
        \\            } else {
        \\                st.miss_count += 1
        \\            }
        \\
        \\            st.i += 1
        \\        },
        \\        return: st => ({
        \\            map_len: m_del.size,
        \\            set_len: s_del.size,
        \\            hit_sum: st.hit_sum,
        \\            miss_count: st.miss_count,
        \\            deleted_val: deleted.or_zero
        \\        })
        \\    })
        \\}
    ;

    const zcode = try compileZx(allocator, source, "ju2_umbra_map_set.zx");

    defer allocator.free(zcode);

    try std.testing.expect(std.mem.indexOf(u8, zcode, "UmbraStr") != null);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "UmbraStr keys 0..64B, prefix collisions, delete, and rehash" {
        \\    const keys = [_][]const u8{
        \\        "",
        \\        "a",
        \\        "abc",
        \\        "abcd",
        \\        "abcdX",
        \\        "len_11_key!",
        \\        "abcd1234567A",
        \\        "abcd1234567B",
        \\        "abcd_long_key_13",
        \\        "abcd_long_key_16_bytes_len",
        \\        "0123456789abcdef0123456789abcdef",
        \\        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
        \\    };
        \\    const lookup = [_][]const u8{
        \\        "",
        \\        "a",
        \\        "abc",
        \\        "abcd",
        \\        "abcdX",
        \\        "len_11_key!",
        \\        "abcd1234567A",
        \\        "abcd1234567B",
        \\        "abcd_long_key_13",
        \\        "abcd_long_key_16_bytes_len",
        \\        "0123456789abcdef0123456789abcdef",
        \\        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
        \\        "abcd1234567C",
        \\        "missing_long_prefix_key_99999",
        \\    };
        \\
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.execute(&arena, .{
        \\        .keys = &keys,
        \\        .lookup = &lookup,
        \\    });
        \\
        \\    // index 6 ("abcd1234567A") deleted -> val = 106; remaining 11 of initial + 120 grown = 131
        \\    // expected hit_sum: sum_{i=0..11, i!=6} (i + 100) = 12*100 + 66 - 106 = 1160
        \\    try std.testing.expectEqual(@as(u64, 131), out.map_len);
        \\    try std.testing.expectEqual(@as(u64, 131), out.set_len);
        \\    try std.testing.expectEqual(@as(u64, 106), out.deleted_val);
        \\    try std.testing.expectEqual(@as(u64, 1160), out.hit_sum);
        \\    try std.testing.expectEqual(@as(u64, 3), out.miss_count);
        \\}
    ;

    try runGeneratedRunner(allocator, zcode, runner);
}

const state_umbra_state_zx =
    \\import { createState } from "std:state"
    \\
    \\export type Reg = {
    \\    entries: Map<string, u64>,
    \\    commits: u64
    \\}
    \\
    \\export const reg = createState<Reg>({
    \\    name: "reg",
    \\    initialState: { entries: #{}, commits: 0 }
    \\})
    \\
;

const state_umbra_update_zx =
    \\import { useState } from "std:state"
    \\
    \\import { reg } from "./reg.state"
    \\
    \\export type Input = { op: u64, key: string, val: u64 }
    \\
    \\export type Output = { found: bool, val: u64, count: u64, commits: u64 }
    \\
    \\export default function (in: Input): Output {
    \\    const [snap, set_reg] = useState(reg)
    \\
    \\    if (in.op == 0) {
    \\        set_reg(d => {
    \\            d.entries = d.entries.set(in.key, in.val).value
    \\            d.commits += 1
    \\        })
    \\
    \\        return { found: true, val: in.val, count: snap.entries.size + 1, commits: snap.commits + 1 }
    \\    }
    \\
    \\    if (in.op == 1) {
    \\        set_reg(d => {
    \\            d.entries = d.entries.delete(in.key).value
    \\            d.commits += 1
    \\        })
    \\
    \\        return { found: true, val: 0, count: snap.entries.size, commits: snap.commits + 1 }
    \\    }
    \\
    \\    const got = snap.entries.get(in.key)
    \\
    \\    return {
    \\        found: got.is_not_null,
    \\        val: got.or_zero,
    \\        count: snap.entries.size,
    \\        commits: snap.commits
    \\    }
    \\}
    \\
;

const state_umbra_main_rx =
    \\<Module>
    \\    <Args in={{ op: u64, key: string, val: u64 }} out={{ found: bool, val: u64, count: u64, commits: u64 }} />
    \\    <State from="reg" as="r" />
    \\    <Call fn="update" in={$in} />
    \\    <Return value={$ctx.update} />
    \\</Module>
;

test "JU-2 runtime: <State> promoteEpoch handles <=12B inline and >12B external UmbraStr keys cleanly" {
    const allocator = std.testing.allocator;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = state_umbra_main_rx }},
        &.{
            .{ .path = "reg.state.zx", .source = state_umbra_state_zx },
            .{ .path = "update.zx", .source = state_umbra_update_zx },
        },
    );

    defer bundle.deinit();

    _ = findStateSource(&bundle) orelse return error.MissingState;

    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "UmbraStr") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "promoteStoredKey") != null);

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "<State> promoteEpoch zero-copy <=12B and promoted >12B UmbraStr keys" {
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
        \\    const keys = [_][]const u8{
        \\        "",
        \\        "a",
        \\        "abcd",
        \\        "inline_12_by",
        \\        "external_umbra_key_13",
        \\        "external_umbra_key_32_characters",
        \\    };
        \\
        \\    var step: u64 = 0;
        \\    while (step < 36) : (step += 1) {
        \\        const idx = step % keys.len;
        \\        var tmp: [64]u8 = undefined;
        \\        const dyn = try std.fmt.bufPrint(&tmp, "{s}", .{keys[idx]});
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .op = 0, .key = dyn, .val = step + 10 });
        \\        // Scrub temp stack key immediately to ensure zero dangling pointers to request/stack buffers.
        \\        @memset(&tmp, 0xAA);
        \\    }
        \\
        \\    // Delete one inline and one external key
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .op = 1, .key = "abcd", .val = 0 });
        \\    }
        \\    {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        _ = try req.execute(.{ .op = 1, .key = "external_umbra_key_13", .val = 0 });
        \\    }
        \\
        \\    // Verify remaining keys across fresh epoch reads
        \\    const expected_vals = [_]?u64{ 40, 41, null, 43, null, 45 };
        \\    for (keys, expected_vals) |k, exp| {
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const res = try req.execute(.{ .op = 2, .key = k, .val = 0 });
        \\        if (exp) |ev| {
        \\            try std.testing.expect(res.found);
        \\            try std.testing.expectEqual(ev, res.val);
        \\        } else {
        \\            try std.testing.expect(!res.found);
        \\        }
        \\        try std.testing.expectEqual(@as(u64, 4), res.count);
        \\        try std.testing.expectEqual(@as(u64, 38), res.commits);
        \\    }
        \\}
    ;

    try runStateHarness(allocator, &bundle, harness);
}

const counting_allocator_src =
    \\const CountingAllocator = struct {
    \\    child: std.mem.Allocator,
    \\    alloc_count: usize = 0,
    \\    alloc_bytes: usize = 0,
    \\    live_bytes: usize = 0,
    \\    free_count: usize = 0,
    \\    fn allocator(self: *CountingAllocator) std.mem.Allocator {
    \\        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    \\    }
    \\    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
    \\        self.alloc_count += 1;
    \\        self.alloc_bytes += len;
    \\        self.live_bytes += len;
    \\        return ptr;
    \\    }
    \\    fn resize(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        if (!self.child.rawResize(buf, alignment, new_len, ret_addr)) return false;
    \\        if (new_len >= buf.len) {
    \\            const delta = new_len - buf.len;
    \\            self.alloc_bytes += delta;
    \\            self.live_bytes += delta;
    \\        } else self.live_bytes -= buf.len - new_len;
    \\        return true;
    \\    }
    \\    fn remap(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        const ptr = self.child.rawRemap(buf, alignment, new_len, ret_addr) orelse return null;
    \\        if (new_len > buf.len) {
    \\            const delta = new_len - buf.len;
    \\            self.alloc_count += 1;
    \\            self.alloc_bytes += delta;
    \\            self.live_bytes += delta;
    \\        } else self.live_bytes -= buf.len - new_len;
    \\        return ptr;
    \\    }
    \\    fn free(ctx: *anyopaque, buf: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
    \\        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
    \\        self.free_count += 1;
    \\        self.live_bytes -= buf.len;
    \\        self.child.rawFree(buf, alignment, ret_addr);
    \\    }
    \\};
    \\
;

test "JU-3: non-escaping <=128B template Map.get/Set.has lookup in loop has zero heap allocs" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    m: Map<string, u64>,
        \\    s: Set<string>,
        \\    prefix: string,
        \\    target: string,
        \\    start: u64,
        \\    count: u64
        \\}
        \\
        \\export type Output = { sum: u64, hits: u64, target_matches: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: in.start, sum: 0, hits: 0, target_matches: 0 }, {
        \\        while: st => st.i < in.start + in.count,
        \\        next: st => {
        \\            const probe = `${in.prefix}:${st.i}`
        \\            const val = in.m.get(probe)
        \\
        \\            if (val.is_not_null && in.s.has(probe)) {
        \\                st.sum += val
        \\                st.hits += 1
        \\            }
        \\
        \\            if (probe == in.target) {
        \\                st.target_matches += 1
        \\            }
        \\
        \\            st.i += 1
        \\        },
        \\        return: st => ({
        \\            sum: st.sum,
        \\            hits: st.hits,
        \\            target_matches: st.target_matches
        \\        })
        \\    })
        \\}
    ;

    const zcode = try compileZx(allocator, source, "ju3_non_escaping_lookup.zx");

    defer allocator.free(zcode);

    try std.testing.expect(std.mem.indexOf(u8, zcode, "std.mem.concat") == null);
    try std.testing.expect(std.mem.indexOf(u8, zcode, "[128]u8") != null);
    try std.testing.expect(std.mem.indexOf(u8, zcode, "zx_iteration_allocator.alloc") != null);

    const runner = counting_allocator_src ++
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "non-escaping <=128B Map/Set lookup executes with zero heap allocs and 129B spills cleanly" {
        \\    var map_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer map_arena.deinit();
        \\    const ma = map_arena.allocator();
        \\
        \\    var m: @TypeOf(@as(gen.Input, undefined).m) = .{};
        \\    var s: @TypeOf(@as(gen.Input, undefined).s) = .{};
        \\    const prefix_125_buf: [125]u8 = @splat('p');
        \\    const prefix_126_buf: [126]u8 = @splat('q');
        \\    const prefix_125: []const u8 = &prefix_125_buf;
        \\    const prefix_126: []const u8 = &prefix_126_buf;
        \\    var expected_short_sum: u64 = 0;
        \\    var expected_128_sum: u64 = 0;
        \\    var expected_129_sum: u64 = 0;
        \\
        \\    for (10..100) |i| {
        \\        const ks = try std.fmt.allocPrint(ma, "k:{d}", .{i});
        \\        m = (try m.set(ma, ks, i + 10, true))[0];
        \\        s = (try s.add(ma, ks, true))[0];
        \\        expected_short_sum += i + 10;
        \\
        \\        const k128 = try std.fmt.allocPrint(ma, "{s}:{d}", .{ prefix_125, i });
        \\        try std.testing.expectEqual(@as(usize, 128), k128.len);
        \\        m = (try m.set(ma, k128, i + 1000, true))[0];
        \\        s = (try s.add(ma, k128, true))[0];
        \\        expected_128_sum += i + 1000;
        \\
        \\        const k129 = try std.fmt.allocPrint(ma, "{s}:{d}", .{ prefix_126, i });
        \\        try std.testing.expectEqual(@as(usize, 129), k129.len);
        \\        m = (try m.set(ma, k129, i + 2000, true))[0];
        \\        s = (try s.add(ma, k129, true))[0];
        \\        expected_129_sum += i + 2000;
        \\    }
        \\
        \\    const target_128 = try std.fmt.allocPrint(ma, "{s}:42", .{prefix_125});
        \\    const target_129 = try std.fmt.allocPrint(ma, "{s}:42", .{prefix_126});
        \\
        \\    var counting_short: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out_short = try gen.executeIn(counting_short.allocator(), .{
        \\        .m = m,
        \\        .s = s,
        \\        .prefix = "k",
        \\        .target = "k:42",
        \\        .start = 10,
        \\        .count = 90,
        \\    });
        \\    try std.testing.expectEqual(expected_short_sum, out_short.sum);
        \\    try std.testing.expectEqual(@as(u64, 90), out_short.hits);
        \\    try std.testing.expectEqual(@as(u64, 1), out_short.target_matches);
        \\    try std.testing.expectEqual(@as(usize, 0), counting_short.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 0), counting_short.alloc_bytes);
        \\    try std.testing.expectEqual(@as(usize, 0), counting_short.live_bytes);
        \\
        \\    var counting_128: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out_128 = try gen.executeIn(counting_128.allocator(), .{
        \\        .m = m,
        \\        .s = s,
        \\        .prefix = prefix_125,
        \\        .target = target_128,
        \\        .start = 10,
        \\        .count = 90,
        \\    });
        \\    try std.testing.expectEqual(expected_128_sum, out_128.sum);
        \\    try std.testing.expectEqual(@as(u64, 90), out_128.hits);
        \\    try std.testing.expectEqual(@as(u64, 1), out_128.target_matches);
        \\    try std.testing.expectEqual(@as(usize, 0), counting_128.alloc_count);
        \\    try std.testing.expectEqual(@as(usize, 0), counting_128.alloc_bytes);
        \\    try std.testing.expectEqual(@as(usize, 0), counting_128.live_bytes);
        \\
        \\    var counting_129: CountingAllocator = .{ .child = std.testing.allocator };
        \\    const out_129 = try gen.executeIn(counting_129.allocator(), .{
        \\        .m = m,
        \\        .s = s,
        \\        .prefix = prefix_126,
        \\        .target = target_129,
        \\        .start = 10,
        \\        .count = 90,
        \\    });
        \\    try std.testing.expectEqual(expected_129_sum, out_129.sum);
        \\    try std.testing.expectEqual(@as(u64, 90), out_129.hits);
        \\    try std.testing.expectEqual(@as(u64, 1), out_129.target_matches);
        \\    try std.testing.expectEqual(@as(usize, 0), counting_129.live_bytes);
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, zcode, runner);
}

test "JU-3: escaping <=128B and >128B templates survive loop carry and function return under RT_SCRUB/RT_GUARD" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = { tag: string, wide: string, n: u64 }
        \\
        \\export type Output = {
        \\    prev_short: string,
        \\    cur_short: string,
        \\    prev_long: string,
        \\    cur_long: string,
        \\    pair_short: string,
        \\    pair_long: string,
        \\    noise_acc: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return loop({
        \\        i: 0,
        \\        prev_short: "",
        \\        cur_short: "init",
        \\        prev_long: "",
        \\        cur_long: in.wide,
        \\        pair_short: "",
        \\        pair_long: "",
        \\        noise_acc: 0
        \\    }, {
        \\        while: st => st.i < in.n,
        \\        next: st => {
        \\            const next_short = `[s:${in.tag}:${st.i}:${st.cur_short.length}]`
        \\            const next_long = `${in.wide}:${st.i}:${in.wide}:${st.cur_long.length}`
        \\            const noise = `[noise:${st.i}:${st.i * 13}:${in.tag}]`
        \\            const pair = makeFramePair(in.tag, in.wide, st.i)
        \\
        \\            st.prev_short = st.cur_short
        \\            st.cur_short = next_short
        \\            st.prev_long = st.cur_long
        \\            st.cur_long = next_long
        \\            st.pair_short = pair.short_s
        \\            st.pair_long = pair.long_s
        \\            st.noise_acc += noise.length +% noise.bytes[0]
        \\            st.i += 1
        \\        },
        \\        return: st => ({
        \\            prev_short: st.prev_short,
        \\            cur_short: st.cur_short,
        \\            prev_long: st.prev_long,
        \\            cur_long: st.cur_long,
        \\            pair_short: st.pair_short,
        \\            pair_long: st.pair_long,
        \\            noise_acc: st.noise_acc
        \\        })
        \\    })
        \\}
        \\
        \\function makeFramePair(tag: string, wide: string, idx: u64): { short_s: string, long_s: string } {
        \\    const short_s = `[f:${tag}:${idx}]`
        \\    const long_s = `${wide}|${idx}|${wide}|${tag}`
        \\
        \\    return { short_s, long_s }
        \\}
    ;

    const zcode = try compileZx(allocator, source, "ju3_escape_loop_return.zx");

    defer allocator.free(zcode);

    try std.testing.expect(std.mem.indexOf(u8, zcode, "std.mem.concat") == null);

    const runner = counting_allocator_src ++
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\noinline fn clobberStack() void {
        \\    var buf: [4096]u8 = undefined;
        \\    @memset(&buf, 0x55);
        \\    std.mem.doNotOptimizeAway(&buf);
        \\}
        \\
        \\test "escaping <=128B and >128B templates survive loop carry and frame return" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\
        \\    const wide_buf: [72]u8 = @splat('W');
        \\    const wide: []const u8 = &wide_buf;
        \\    const out = try gen.execute(&arena, .{
        \\        .tag = "esc",
        \\        .wide = wide,
        \\        .n = 24,
        \\    });
        \\    clobberStack();
        \\
        \\    var prev_short_len: usize = "init".len;
        \\    var prev_long_len: usize = wide.len;
        \\    var exp_prev_short: []u8 = &.{};
        \\    var exp_cur_short: []u8 = &.{};
        \\    var exp_prev_long: []u8 = &.{};
        \\    var exp_cur_long: []u8 = &.{};
        \\    var exp_noise_acc: u64 = 0;
        \\
        \\    var ref_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer ref_arena.deinit();
        \\    const ra = ref_arena.allocator();
        \\
        \\    for (0..24) |i| {
        \\        const next_short = try std.fmt.allocPrint(ra, "[s:esc:{d}:{d}]", .{ i, prev_short_len });
        \\        const next_long = try std.fmt.allocPrint(ra, "{s}:{d}:{s}:{d}", .{ wide, i, wide, prev_long_len });
        \\        const noise = try std.fmt.allocPrint(ra, "[noise:{d}:{d}:esc]", .{ i, i * 13 });
        \\        exp_noise_acc += noise.len +% noise[0];
        \\        if (i == 22) {
        \\            exp_prev_short = next_short;
        \\            exp_prev_long = next_long;
        \\        } else if (i == 23) {
        \\            exp_cur_short = next_short;
        \\            exp_cur_long = next_long;
        \\        }
        \\        prev_short_len = next_short.len;
        \\        prev_long_len = next_long.len;
        \\    }
        \\
        \\    const exp_pair_short = try std.fmt.allocPrint(ra, "[f:esc:23]", .{});
        \\    const exp_pair_long = try std.fmt.allocPrint(ra, "{s}|23|{s}|esc", .{ wide, wide });
        \\
        \\    try std.testing.expect(out.prev_short.len <= 128);
        \\    try std.testing.expect(out.cur_short.len <= 128);
        \\    try std.testing.expect(out.pair_short.len <= 128);
        \\    try std.testing.expect(out.prev_long.len > 128);
        \\    try std.testing.expect(out.cur_long.len > 128);
        \\    try std.testing.expect(out.pair_long.len > 128);
        \\
        \\    try std.testing.expectEqualStrings(exp_prev_short, out.prev_short);
        \\    try std.testing.expectEqualStrings(exp_cur_short, out.cur_short);
        \\    try std.testing.expectEqualStrings(exp_prev_long, out.prev_long);
        \\    try std.testing.expectEqualStrings(exp_cur_long, out.cur_long);
        \\    try std.testing.expectEqualStrings(exp_pair_short, out.pair_short);
        \\    try std.testing.expectEqualStrings(exp_pair_long, out.pair_long);
        \\    try std.testing.expectEqual(exp_noise_acc, out.noise_acc);
        \\
        \\    arena.deinit();
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, zcode, runner);
}

test "JU-3: template-derived <=12B and >12B Map.set keys survive overwrites and rehashes" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = { salt: string, count: u64 }
        \\
        \\export type Output = {
        \\    map_size: u64,
        \\    set_size: u64,
        \\    hit_sum: u64,
        \\    miss_count: u64,
        \\    clobber_acc: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_map: Map<string, u64> = #{}
        \\    const empty_set: Set<string> = Set.empty()
        \\
        \\    const built = loop({ i: 0, m: empty_map, s: empty_set, clobber_acc: 0 }, {
        \\        while: st => st.i < in.count,
        \\        next: st => {
        \\            const k_short = `k${st.i}`
        \\            const k_edge12 = formatEdge12(st.i)
        \\            const k_ext = `ext_${in.salt}_${st.i}_umbra_key`
        \\            const clobber = `clobber_${st.i}_${in.salt}_padding_bytes`
        \\
        \\            st.m = st.m.set(k_short, st.i + 1).value
        \\            st.m = st.m.set(k_edge12, st.i + 1000).value
        \\            st.m = st.m.set(k_ext, st.i + 2000).value
        \\            st.s = st.s.add(k_short).value
        \\            st.s = st.s.add(k_edge12).value
        \\            st.s = st.s.add(k_ext).value
        \\            st.clobber_acc += clobber.length
        \\            st.i += 1
        \\        }
        \\    })
        \\
        \\    const mutated = loop({ i: 0, m: built.m, s: built.s, clobber_acc: built.clobber_acc }, {
        \\        while: st => st.i < in.count,
        \\        next: st => {
        \\            const clobber = `mutate_clobber_${st.i}_${in.salt}`
        \\
        \\            if (st.i % 3 == 0) {
        \\                const k_edge12 = formatEdge12(st.i)
        \\                const k_ext = `ext_${in.salt}_${st.i}_umbra_key`
        \\
        \\                st.m = st.m.set(k_edge12, st.i + 50000).value
        \\                st.m = st.m.set(k_ext, st.i + 60000).value
        \\            }
        \\
        \\            if (st.i % 7 == 0) {
        \\                const k_ext = `ext_${in.salt}_${st.i}_umbra_key`
        \\
        \\                st.m = st.m.delete(k_ext).value
        \\                st.s = st.s.delete(k_ext).value
        \\            }
        \\
        \\            st.clobber_acc += clobber.length
        \\            st.i += 1
        \\        }
        \\    })
        \\
        \\    return loop({ i: 0, hit_sum: 0, miss_count: 0 }, {
        \\        while: st => st.i < in.count,
        \\        next: st => {
        \\            const k_short = `k${st.i}`
        \\            const k_edge12 = formatEdge12(st.i)
        \\            const k_ext = `ext_${in.salt}_${st.i}_umbra_key`
        \\
        \\            const v_short = mutated.m.get(k_short)
        \\            const v_edge12 = mutated.m.get(k_edge12)
        \\            const v_ext = mutated.m.get(k_ext)
        \\
        \\            if (v_short.is_not_null && mutated.s.has(k_short)) {
        \\                st.hit_sum += v_short
        \\            } else {
        \\                st.miss_count += 1
        \\            }
        \\
        \\            if (v_edge12.is_not_null && mutated.s.has(k_edge12)) {
        \\                st.hit_sum += v_edge12
        \\            } else {
        \\                st.miss_count += 1
        \\            }
        \\
        \\            if (v_ext.is_not_null && mutated.s.has(k_ext)) {
        \\                st.hit_sum += v_ext
        \\            } else {
        \\                st.miss_count += 1
        \\            }
        \\
        \\            st.i += 1
        \\        },
        \\        return: st => ({
        \\            map_size: mutated.m.size,
        \\            set_size: mutated.s.size,
        \\            hit_sum: st.hit_sum,
        \\            miss_count: st.miss_count,
        \\            clobber_acc: mutated.clobber_acc
        \\        })
        \\    })
        \\}
        \\
        \\function formatEdge12(idx: u64): string {
        \\    return match {
        \\        idx < 10 => `e12_0000000${idx}`,
        \\        idx < 100 => `e12_000000${idx}`,
        \\        _ => `e12_00000${idx}`
        \\    }
        \\}
    ;

    const zcode = try compileZx(allocator, source, "ju3_map_template_keys_rehash.zx");

    defer allocator.free(zcode);

    const runner = counting_allocator_src ++
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "template-derived <=12B and >12B Map.set keys survive overwrites and rehashes" {
        \\    var counting: CountingAllocator = .{ .child = std.testing.allocator };
        \\    var arena = std.heap.ArenaAllocator.init(counting.allocator());
        \\
        \\    const count: u64 = 300;
        \\    const out = try gen.execute(&arena, .{
        \\        .salt = "umbra",
        \\        .count = count,
        \\    });
        \\
        \\    var exp_sum: u64 = 0;
        \\    var exp_misses: u64 = 0;
        \\    for (0..count) |i| {
        \\        exp_sum += i + 1;
        \\        exp_sum += if (i % 3 == 0) i + 50000 else i + 1000;
        \\        if (i % 7 == 0) {
        \\            exp_misses += 1;
        \\        } else {
        \\            exp_sum += if (i % 3 == 0) i + 60000 else i + 2000;
        \\        }
        \\    }
        \\    const deleted_count = (count + 6) / 7;
        \\    const expected_size = count * 3 - deleted_count;
        \\
        \\    try std.testing.expectEqual(expected_size, out.map_size);
        \\    try std.testing.expectEqual(expected_size, out.set_size);
        \\    try std.testing.expectEqual(exp_sum, out.hit_sum);
        \\    try std.testing.expectEqual(exp_misses, out.miss_count);
        \\    try std.testing.expect(out.clobber_acc > 0);
        \\
        \\    arena.deinit();
        \\    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, zcode, runner);
}

test "JU-3: UmbraStr exact byte-length edges (0,1,4,5,12,13,16,32) and 4B prefix collision short-circuiting" {
    const allocator = std.testing.allocator;

    const source =
        \\export type Input = {
        \\    insert_keys: string[],
        \\    overwrite_keys: string[],
        \\    delete_keys: string[],
        \\    probes: string[]
        \\}
        \\
        \\export type Output = {
        \\    map_size: u64,
        \\    set_size: u64,
        \\    hit_count: u64,
        \\    miss_count: u64,
        \\    mismatch_count: u64,
        \\    hit_checksum: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_map: Map<string, u64> = #{}
        \\    const empty_set: Set<string> = Set.empty()
        \\
        \\    const built = loop({ i: 0, m: empty_map, s: empty_set }, {
        \\        while: st => st.i < in.insert_keys.length,
        \\        next: st => {
        \\            const k = in.insert_keys[st.i]
        \\
        \\            st.m = st.m.set(k, (st.i + 1) * 10).value
        \\            st.s = st.s.add(k).value
        \\            st.i += 1
        \\        }
        \\    })
        \\
        \\    const overwritten = loop({ i: 0, m: built.m }, {
        \\        while: st => st.i < in.overwrite_keys.length,
        \\        next: st => {
        \\            const k = in.overwrite_keys[st.i]
        \\
        \\            st.m = st.m.set(k, (st.i + 1) * 1000).value
        \\            st.i += 1
        \\        },
        \\        return: st => st.m
        \\    })
        \\
        \\    const deleted = loop({ i: 0, m: overwritten, s: built.s }, {
        \\        while: st => st.i < in.delete_keys.length,
        \\        next: st => {
        \\            const k = in.delete_keys[st.i]
        \\
        \\            st.m = st.m.delete(k).value
        \\            st.s = st.s.delete(k).value
        \\            st.i += 1
        \\        }
        \\    })
        \\
        \\    return loop({ i: 0, hit_count: 0, miss_count: 0, mismatch_count: 0, hit_checksum: 0 }, {
        \\        while: st => st.i < in.probes.length,
        \\        next: st => {
        \\            const q = in.probes[st.i]
        \\            const v = deleted.m.get(q)
        \\            const in_set = deleted.s.has(q)
        \\
        \\            if (v.is_not_null && in_set) {
        \\                st.hit_count += 1
        \\                st.hit_checksum = (st.hit_checksum *% 131) +% v
        \\            } else if (v.is_null && !in_set) {
        \\                st.miss_count += 1
        \\            } else {
        \\                st.mismatch_count += 1
        \\            }
        \\
        \\            st.i += 1
        \\        },
        \\        return: st => ({
        \\            map_size: deleted.m.size,
        \\            set_size: deleted.s.size,
        \\            hit_count: st.hit_count,
        \\            miss_count: st.miss_count,
        \\            mismatch_count: st.mismatch_count,
        \\            hit_checksum: st.hit_checksum
        \\        })
        \\    })
        \\}
    ;

    const zcode = try compileZx(allocator, source, "ju3_umbra_edges_prefix_collisions.zx");

    defer allocator.free(zcode);

    try std.testing.expect(std.mem.indexOf(u8, zcode, "UmbraStr") != null);

    const runner =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "UmbraStr exact byte lengths 0,1,4,5,12,13,16,32 and 4B prefix collisions" {
        \\    const insert_keys = [_][]const u8{
        \\        "",
        \\        "x",
        \\        "abcd",
        \\        "abcd1",
        \\        "abcd2",
        \\        "abcd_aaaaaaa",
        \\        "abcd_bbbbbbb",
        \\        "abcd_aaaaaaX",
        \\        "abcd_aaaaaaaa",
        \\        "abcd_bbbbbbbb",
        \\        "abcd_aaaaaaaX",
        \\        "abcd_aaaa_16byte",
        \\        "abcd_bbbb_16byte",
        \\        "abcd_aaaa_16bytX",
        \\        "abcd_aaaa_32_bytes_exact_length!",
        \\        "abcd_bbbb_32_bytes_exact_length!",
        \\        "abcd_aaaa_32_bytes_exact_length?",
        \\    };
        \\    const expected_lens = [_]usize{ 0, 1, 4, 5, 5, 12, 12, 12, 13, 13, 13, 16, 16, 16, 32, 32, 32 };
        \\    for (insert_keys, expected_lens) |k, el| {
        \\        try std.testing.expectEqual(el, k.len);
        \\    }
        \\
        \\    const overwrite_keys = [_][]const u8{
        \\        "abcd",
        \\        "abcd_aaaaaaa",
        \\        "abcd_aaaaaaaa",
        \\        "abcd_aaaa_32_bytes_exact_length!",
        \\    };
        \\    const delete_keys = [_][]const u8{
        \\        "abcd2",
        \\        "abcd_bbbbbbb",
        \\        "abcd_bbbbbbbb",
        \\        "abcd_bbbb_32_bytes_exact_length!",
        \\    };
        \\    const miss_probes = [_][]const u8{
        \\        "abc",
        \\        "abcd_",
        \\        "abcd_aaaa",
        \\        "abcd_cccccc",
        \\        "abcd_aaaaaab",
        \\        "abcd_aaaaaaab",
        \\        "abcd_aaaa_16bytY",
        \\        "abcd_aaaa_32_bytes_exact_length_",
        \\        "abcd_aaaa_32_bytes_exact_length!+",
        \\    };
        \\
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const aa = arena.allocator();
        \\
        \\    // Heap-duplicate every probe so pointer equality cannot bypass UmbraStr content comparison.
        \\    var probes_buf: [insert_keys.len + miss_probes.len][]const u8 = undefined;
        \\    for (insert_keys, 0..) |k, i| {
        \\        probes_buf[i] = try aa.dupe(u8, k);
        \\    }
        \\    for (miss_probes, 0..) |k, i| {
        \\        probes_buf[insert_keys.len + i] = try aa.dupe(u8, k);
        \\    }
        \\
        \\    const out = try gen.execute(&arena, .{
        \\        .insert_keys = &insert_keys,
        \\        .overwrite_keys = &overwrite_keys,
        \\        .delete_keys = &delete_keys,
        \\        .probes = &probes_buf,
        \\    });
        \\
        \\    var exp_hits: u64 = 0;
        \\    var exp_misses: u64 = miss_probes.len;
        \\    var exp_checksum: u64 = 0;
        \\    for (insert_keys, 0..) |k, i| {
        \\        var is_deleted = false;
        \\        for (delete_keys) |dk| {
        \\            if (std.mem.eql(u8, k, dk)) {
        \\                is_deleted = true;
        \\                break;
        \\            }
        \\        }
        \\        if (is_deleted) {
        \\            exp_misses += 1;
        \\            continue;
        \\        }
        \\        var val: u64 = (i + 1) * 10;
        \\        for (overwrite_keys, 0..) |ok, oi| {
        \\            if (std.mem.eql(u8, k, ok)) {
        \\                val = (oi + 1) * 1000;
        \\                break;
        \\            }
        \\        }
        \\        exp_hits += 1;
        \\        exp_checksum = (exp_checksum *% 131) +% val;
        \\    }
        \\
        \\    try std.testing.expectEqual(@as(u64, insert_keys.len - delete_keys.len), out.map_size);
        \\    try std.testing.expectEqual(@as(u64, insert_keys.len - delete_keys.len), out.set_size);
        \\    try std.testing.expectEqual(@as(u64, 0), out.mismatch_count);
        \\    try std.testing.expectEqual(exp_hits, out.hit_count);
        \\    try std.testing.expectEqual(exp_misses, out.miss_count);
        \\    try std.testing.expectEqual(exp_checksum, out.hit_checksum);
        \\}
    ;

    try runGeneratedRunnerRtDebug(allocator, zcode, runner);
}

const churn_state_zx =
    \\import { createState } from "std:state"
    \\
    \\export type ChurnReg = {
    \\    entries: Map<string, u64>,
    \\    tags: Set<string>,
    \\    commits: u64
    \\}
    \\
    \\export const churn_reg = createState<ChurnReg>({
    \\    name: "churn_reg",
    \\    initialState: { entries: #{}, tags: Set.empty(), commits: 0 }
    \\})
    \\
;

const churn_update_zx =
    \\import { useState } from "std:state"
    \\
    \\import { churn_reg } from "./churn_reg.state"
    \\
    \\export type Input = { op: u64, slot: u64, long_local: bool, key: string, val: u64 }
    \\
    \\export type Output = {
    \\    found: bool,
    \\    in_set: bool,
    \\    val: u64,
    \\    map_size: u64,
    \\    set_size: u64,
    \\    commits: u64
    \\}
    \\
    \\export default function (in: Input): Output {
    \\    const [snap, set_reg] = useState(churn_reg)
    \\
    \\    const local_k = match in.long_local {
    \\        true => `loc_ext_${in.slot}_payload`,
    \\        _ => `l${in.slot}`
    \\    }
    \\
    \\    if (in.op == 0) {
    \\        set_reg(d => {
    \\            d.entries = d.entries.set(in.key, in.val).value.set(local_k, in.val + 100000).value
    \\            d.tags = d.tags.add(in.key).value.add(local_k).value
    \\            d.commits += 1
    \\        })
    \\
    \\        return {
    \\            found: true,
    \\            in_set: true,
    \\            val: in.val,
    \\            map_size: snap.entries.size,
    \\            set_size: snap.tags.size,
    \\            commits: snap.commits + 1
    \\        }
    \\    }
    \\
    \\    if (in.op == 1) {
    \\        set_reg(d => {
    \\            d.entries = d.entries.delete(in.key).value.delete(local_k).value
    \\            d.tags = d.tags.delete(in.key).value.delete(local_k).value
    \\            d.commits += 1
    \\        })
    \\
    \\        return {
    \\            found: false,
    \\            in_set: false,
    \\            val: 0,
    \\            map_size: snap.entries.size,
    \\            set_size: snap.tags.size,
    \\            commits: snap.commits + 1
    \\        }
    \\    }
    \\
    \\    const got = snap.entries.get(in.key)
    \\
    \\    return {
    \\        found: got.is_not_null,
    \\        in_set: snap.tags.has(in.key),
    \\        val: got.or_zero,
    \\        map_size: snap.entries.size,
    \\        set_size: snap.tags.size,
    \\        commits: snap.commits
    \\    }
    \\}
    \\
;

const churn_main_rx =
    \\<Module>
    \\    <Args in={{ op: u64, slot: u64, long_local: bool, key: string, val: u64 }} out={{ found: bool, in_set: bool, val: u64, map_size: u64, set_size: u64, commits: u64 }} />
    \\    <State from="churn_reg" as="r" />
    \\    <Call fn="churn_update" in={$in} />
    \\    <Return value={$ctx.churn_update} />
    \\</Module>
;

test "JU-3 runtime: high-churn <State> promoteEpoch 6000 commits mix <=12B inline and >12B external Map/Set keys under RT_SCRUB/RT_GUARD" {
    const allocator = std.testing.allocator;

    var bundle = try compileStateProject(
        allocator,
        "main.rx",
        &.{.{ .path = "main.rx", .text = churn_main_rx }},
        &.{
            .{ .path = "churn_reg.state.zx", .source = churn_state_zx },
            .{ .path = "churn_update.zx", .source = churn_update_zx },
        },
    );

    defer bundle.deinit();

    _ = findStateSource(&bundle) orelse return error.MissingState;

    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "UmbraStr") != null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.types, "promoteStoredKey") != null);

    const harness =
        \\const std = @import("std");
        \\const State = @import("zxc_state");
        \\
        \\test "high-churn <State> promoteEpoch 6000 commits with <=12B and >12B Map/Set keys" {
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
        \\    var key_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer key_arena.deinit();
        \\    const ka = key_arena.allocator();
        \\
        \\    var caller_keys: [64][]const u8 = undefined;
        \\    caller_keys[0] = "";
        \\    caller_keys[1] = "z";
        \\    caller_keys[2] = "abcd";
        \\    caller_keys[3] = "abcd1";
        \\    caller_keys[4] = "abcd_aaaaaaa";
        \\    caller_keys[5] = "abcd_bbbbbbb";
        \\    for (6..32) |i| {
        \\        caller_keys[i] = try std.fmt.allocPrint(ka, "in_{d}", .{i});
        \\        try std.testing.expect(caller_keys[i].len <= 12);
        \\    }
        \\    caller_keys[32] = "abcd_aaaaaaaa";
        \\    caller_keys[33] = "abcd_bbbbbbbb";
        \\    caller_keys[34] = "abcd_aaaa_16byte";
        \\    caller_keys[35] = "abcd_aaaa_32_bytes_exact_length!";
        \\    for (36..64) |i| {
        \\        caller_keys[i] = try std.fmt.allocPrint(ka, "ext_churn_key_{d}_umbra_payload", .{i});
        \\        try std.testing.expect(caller_keys[i].len > 12);
        \\    }
        \\
        \\    var expected_caller: [64]?u64 = @splat(null);
        \\    var expected_local: [32]?u64 = @splat(null);
        \\
        \\    var step: u64 = 0;
        \\    while (step < 6000) : (step += 1) {
        \\        const idx = step % 64;
        \\        const local_slot = step % 32;
        \\        const long_local = (local_slot % 2) == 1;
        \\        const op: u64 = if (step >= 128 and (step % 11) == 0) 1 else 0;
        \\
        \\        var tmp: [128]u8 = undefined;
        \\        const dyn = try std.fmt.bufPrint(&tmp, "{s}", .{caller_keys[idx]});
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const res = try req.execute(.{
        \\            .op = op,
        \\            .slot = local_slot,
        \\            .long_local = long_local,
        \\            .key = dyn,
        \\            .val = step + 1,
        \\        });
        \\        @memset(&tmp, 0xAA);
        \\
        \\        try std.testing.expectEqual(step + 1, res.commits);
        \\        if (op == 0) {
        \\            expected_caller[idx] = step + 1;
        \\            expected_local[local_slot] = step + 1 + 100000;
        \\        } else {
        \\            expected_caller[idx] = null;
        \\            expected_local[local_slot] = null;
        \\        }
        \\    }
        \\
        \\    var expected_size: u64 = 0;
        \\    for (expected_caller) |v| {
        \\        if (v != null) expected_size += 1;
        \\    }
        \\    for (expected_local) |v| {
        \\        if (v != null) expected_size += 1;
        \\    }
        \\
        \\    for (caller_keys, expected_caller) |k, exp| {
        \\        var tmp: [128]u8 = undefined;
        \\        const dyn = try std.fmt.bufPrint(&tmp, "{s}", .{k});
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const res = try req.execute(.{ .op = 2, .slot = 0, .long_local = false, .key = dyn, .val = 0 });
        \\        @memset(&tmp, 0x55);
        \\
        \\        try std.testing.expectEqual(expected_size, res.map_size);
        \\        try std.testing.expectEqual(expected_size, res.set_size);
        \\        try std.testing.expectEqual(@as(u64, 6000), res.commits);
        \\        if (exp) |ev| {
        \\            try std.testing.expect(res.found);
        \\            try std.testing.expect(res.in_set);
        \\            try std.testing.expectEqual(ev, res.val);
        \\        } else {
        \\            try std.testing.expect(!res.found);
        \\            try std.testing.expect(!res.in_set);
        \\        }
        \\    }
        \\
        \\    for (expected_local, 0..) |exp, slot| {
        \\        const long_local = (slot % 2) == 1;
        \\        var tmp: [64]u8 = undefined;
        \\        const dyn = if (long_local)
        \\            try std.fmt.bufPrint(&tmp, "loc_ext_{d}_payload", .{slot})
        \\        else
        \\            try std.fmt.bufPrint(&tmp, "l{d}", .{slot});
        \\        var req = state.request();
        \\        defer req.deinit();
        \\        const res = try req.execute(.{ .op = 2, .slot = 0, .long_local = false, .key = dyn, .val = 0 });
        \\        @memset(&tmp, 0x55);
        \\
        \\        if (exp) |ev| {
        \\            try std.testing.expect(res.found);
        \\            try std.testing.expect(res.in_set);
        \\            try std.testing.expectEqual(ev, res.val);
        \\        } else {
        \\            try std.testing.expect(!res.found);
        \\            try std.testing.expect(!res.in_set);
        \\        }
        \\    }
        \\}
    ;

    try runStateHarnessRtDebug(allocator, &bundle, harness);
}
