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

fn runGeneratedRunner(allocator: std.mem.Allocator, generated_code: []const u8, runner_code: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const dir_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(dir_path);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = generated_code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_code });

    const runner_path = try std.fs.path.join(allocator, &.{ dir_path, "runner.zig" });

    defer allocator.free(runner_path);

    const proc = try std.process.run(allocator, std.testing.io, .{
        .argv = &.{ "zig", "test", runner_path },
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

fn runStateHarness(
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

    const run = try std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .cwd = .{ .path = tmp_path },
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
