const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "bt16_runtime_opt_test.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);

            const snippet_start = @min(issue.span.start, source.len);
            const snippet_end = @min(issue.span.end, source.len);

            std.debug.print(
                "unexpected compile diagnostic at {d}..{d} ('{s}'): {s}\n",
                .{ issue.span.start, issue.span.end, source[snippet_start..snippet_end], issue.message },
            );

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

fn runGeneratedRunner(
    allocator: std.mem.Allocator,
    generated_code: []const u8,
    runner_code: []const u8,
) !void {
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
        std.debug.print(
            "generated runner failed:\n{s}\n{s}\n--- gen.zig ---\n{s}\n",
            .{ proc.stdout, proc.stderr, generated_code },
        );

        return error.ChildProcessFailed;
    }
}

test "BT-16: Map <=16 small table, 16->17 promotion, O(1) swap-remove, copy(map), and codegen" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export enum Role {
        \\    Reader,
        \\    Writer
        \\}
        \\
        \\export type PairKey = { role: Role, id: u64, tag: string }
        \\
        \\export type Input = { base: u64 }
        \\
        \\export type Output = {
        \\    small_cow_ok: bool,
        \\    small_copy_ok: bool,
        \\    small_del_reinsert_ok: bool,
        \\    promote_ok: bool,
        \\    churn_ok: bool,
        \\    str_len_ok: bool,
        \\    enum_struct_ok: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    // 1. Small table (<=16), COW isolation, and copy(map)
        \\    const s0: Map<u64, u64> = Map.empty()
        \\
        \\    const s1 = loop({ i: 0, m: s0 }, {
        \\        while: st => st.i < 16,
        \\        next: st => {
        \\            st.m = st.m.set(st.i * 10 + 1, in.base + st.i)[0]
        \\            st.i += 1
        \\        },
        \\        return: st => st.m
        \\    })
        \\
        \\    const snap_small = s1
        \\    const mutated_small = s1.set(1, in.base + 999)[0].delete(21)[0]
        \\    const cloned_small = copy(snap_small)
        \\    const sc_a = snap_small.size == 16 && snap_small.get(1) == in.base
        \\    const sc_b = snap_small.get(21) == in.base + 2 && mutated_small.size == 15
        \\    const sc_c = mutated_small.get(1) == in.base + 999 && mutated_small.get(21) == null
        \\    const sc_ab = sc_a && sc_b && sc_c
        \\    const small_cow_ok = sc_ab && mutated_small.get(151) == in.base + 15
        \\    const cloned_mut = cloned_small.set(11, 77)[0].delete(31)[0]
        \\    const sk_a = cloned_small.size == 16 && cloned_mut.size == 15
        \\    const sk_b = snap_small.get(11) == in.base + 1 && snap_small.get(31) == in.base + 3
        \\    const sk_ab = sk_a && sk_b && cloned_mut.get(11) == 77
        \\    const small_copy_ok = sk_ab && cloned_mut.get(31) == null
        \\
        \\    // 2. Delete all down to 0 and re-insert in small-table mode
        \\    const d0: Map<u64, u64> = Map.empty()
        \\    const d1 = d0.set(5, 50)[0].set(9, 90)[0].set(13, 130)[0]
        \\    const d2 = d1.delete(9)[0].delete(5)[0].delete(13)[0]
        \\    const d3 = d2.set(99, 990)[0].set(100, 1000)[0]
        \\    const dr_a = d2.size == 0 && d2.get(5) == null && d3.size == 2
        \\    const small_del_reinsert_ok = dr_a && d3.get(99) == 990 && d3.get(100) == 1000
        \\
        \\    // 3. 16 -> 17 promotion and copy(hashed_map)
        \\    const promoted = snap_small.set(161, in.base + 16)[0]
        \\    const promo_cloned = copy(promoted).set(171, in.base + 17)[0]
        \\
        \\    const promote_ok = loop({
        \\        i: 0,
        \\        ok: promoted.size == 17 && promo_cloned.size == 18 && snap_small.size == 16,
        \\        m: promoted
        \\    }, {
        \\        while: st => st.i < 17 && st.ok,
        \\        next: st => {
        \\            if (st.m.get(st.i * 10 + 1) != in.base + st.i) {
        \\                st.ok = false
        \\            }
        \\            st.i += 1
        \\        },
        \\        return: st => st.ok
        \\    })
        \\
        \\    // 4. 2000 alternating insert/delete churn + O(1) swap-remove + len==1 fast clear
        \\    const h0: Map<u64, u64> = Map.empty()
        \\
        \\    const h1 = loop({ i: 0, m: h0 }, {
        \\        while: st => st.i < 1000,
        \\        next: st => {
        \\            st.m = st.m.set(st.i, st.i * 7 + 3)[0]
        \\            st.i += 1
        \\        },
        \\        return: st => st.m
        \\    })
        \\
        \\    const h2 = loop({ i: 0, m: h1 }, {
        \\        while: st => st.i < 1000,
        \\        next: st => {
        \\            if (st.i % 3 != 0) {
        \\                st.m = st.m.delete(st.i)[0]
        \\            }
        \\            if (st.i % 2 == 0) {
        \\                st.m = st.m.set(st.i + 2000, st.i * 11)[0]
        \\            }
        \\            st.i += 1
        \\        },
        \\        return: st => st.m
        \\    })
        \\
        \\    const h3 = loop({ i: 0, m: h2 }, {
        \\        while: st => st.i < 1000,
        \\        next: st => {
        \\            if (st.i % 2 == 0) {
        \\                st.m = st.m.delete(st.i + 2000)[0]
        \\            }
        \\            st.i += 1
        \\        },
        \\        return: st => st.m
        \\    })
        \\
        \\    const h3_ok = loop({ i: 0, ok: h3.size == 334, m: h3 }, {
        \\        while: st => st.i < 1000 && st.ok,
        \\        next: st => {
        \\            const got = st.m.get(st.i)
        \\            if (st.i % 3 == 0) {
        \\                if (got != st.i * 7 + 3) {
        \\                    st.ok = false
        \\                }
        \\            } else if (got != null) {
        \\                st.ok = false
        \\            }
        \\            if (st.i % 2 == 0 && st.m.has(st.i + 2000)) {
        \\                st.ok = false
        \\            }
        \\            st.i += 1
        \\        },
        \\        return: st => st.ok
        \\    })
        \\
        \\    const drained = loop({ i: 0, m: h3 }, {
        \\        while: st => st.i < 1000,
        \\        next: st => {
        \\            if (st.i % 3 == 0) {
        \\                st.m = st.m.delete(st.i)[0]
        \\            }
        \\            st.i += 1
        \\        },
        \\        return: st => st.m
        \\    })
        \\
        \\    const refilled = drained.set(42, 4242)[0]
        \\    const ch_a = h3_ok && drained.size == 0 && drained.get(0) == null
        \\
        \\    // Heavy SwissTable tombstone churn + zero-alloc tombstone rehash + 4x growth
        \\    const big_m0: Map<u64, u64> = Map.empty()
        \\
        \\    const big_m1 = loop({ i: 0, m: big_m0 }, {
        \\        while: st => st.i < 4096,
        \\        next: st => {
        \\            st.m = st.m.set(st.i, st.i * 13 + 5)[0]
        \\            st.i += 1
        \\        },
        \\        return: st => st.m
        \\    })
        \\
        \\    const big_m2 = loop({ round: 0, j: 0, m: big_m1 }, {
        \\        while: st => st.round < 8,
        \\        next: st => {
        \\            if (st.j < 2048) {
        \\                const key = st.round * 2048 + st.j
        \\                const ins_key = 4096 + st.round * 2048 + st.j
        \\
        \\                st.m = st.m.delete(key)[0].set(ins_key, ins_key * 17)[0]
        \\                st.j += 1
        \\            } else {
        \\                st.j = 0
        \\                st.round += 1
        \\            }
        \\        },
        \\        return: st => st.m
        \\    })
        \\
        \\    const live_ok = loop({ k: 8 * 2048, ok: big_m2.size == 4096, m: big_m2 }, {
        \\        while: st => st.k < 10 * 2048 && st.ok,
        \\        next: st => {
        \\            if (st.m.get(st.k) != st.k * 17) {
        \\                st.ok = false
        \\            }
        \\
        \\            st.k += 1
        \\        },
        \\        return: st => st.ok
        \\    })
        \\
        \\    const gone_ok = loop({ j: 0, ok: live_ok, m: big_m2 }, {
        \\        while: st => st.j < 8 * 2048 && st.ok,
        \\        next: st => {
        \\            if (st.m.get(st.j) != null) {
        \\                st.ok = false
        \\            }
        \\
        \\            st.j += 1
        \\        },
        \\        return: st => st.ok
        \\    })
        \\
        \\    const ch_b = ch_a && refilled.size == 1 && refilled.get(42) == 4242
        \\    const churn_ok = ch_b && gone_ok
        \\
        \\    // 5. String key lengths 0, 1, 2, 3, 4, 7, 8, 9, 16, 32
        \\    const str_m0: Map<string, u64> = Map.empty()
        \\
        \\    const str_m1 = str_m0
        \\        .set("", 1)[0]
        \\        .set("a", 2)[0]
        \\        .set("ab", 3)[0]
        \\        .set("abc", 4)[0]
        \\        .set("abcd", 5)[0]
        \\        .set("abcdefg", 6)[0]
        \\        .set("abcdefgh", 7)[0]
        \\        .set("abcdefghi", 8)[0]
        \\        .set("0123456789abcdef", 9)[0]
        \\        .set("0123456789abcdef0123456789abcdef", 10)[0]
        \\        .set("k11", 11)[0].set("k12", 12)[0].set("k13", 13)[0].set("k14", 14)[0]
        \\        .set("k15", 15)[0].set("k16", 16)[0].set("k17", 17)[0]
        \\        .delete("abcd")[0]
        \\        .delete("0123456789abcdef")[0]
        \\
        \\    const st_a = str_m1.size == 15 && str_m1.get("") == 1 && str_m1.get("a") == 2
        \\
        \\    const st_b =
        \\        str_m1.get("ab") == 3 && str_m1.get("abc") == 4 && str_m1.get("abcd") == null
        \\
        \\    const st_c =
        \\        str_m1.get("abcdefg") == 6 && str_m1.get("abcdefgh") == 7 &&
        \\        str_m1.get("abcdefghi") == 8
        \\
        \\    const st_abc = st_a && st_b && st_c
        \\
        \\    const st_tail = str_m1.get("0123456789abcdef") == null &&
        \\        str_m1.get("0123456789abcdef0123456789abcdef") == 10
        \\
        \\    const str_len_ok = st_abc && st_tail
        \\
        \\    // 6. Enum and struct keys
        \\    const em0: Map<Role, u64> = Map.empty()
        \\    const em1 = em0.set(Role.Reader, 11)[0].set(Role.Writer, 22)[0].delete(Role.Reader)[0]
        \\    const km0: Map<PairKey, u64> = Map.empty()
        \\    const k1: PairKey = { role: Role.Reader, id: 7, tag: "alpha" }
        \\    const k2: PairKey = { role: Role.Writer, id: 9, tag: "beta_longer_key" }
        \\    const km1 = km0.set(k1, 100)[0].set(k2, 200)[0].delete(k1)[0]
        \\
        \\    const es_a =
        \\        em1.size == 1 && em1.get(Role.Reader) == null && em1.get(Role.Writer) == 22
        \\
        \\    const es_b = km1.size == 1 && km1.get(k1) == null && km1.get(k2) == 200
        \\    const enum_struct_ok = es_a && es_b
        \\
        \\    return {
        \\        small_cow_ok,
        \\        small_copy_ok,
        \\        small_del_reinsert_ok,
        \\        promote_ok,
        \\        churn_ok,
        \\        str_len_ok,
        \\        enum_struct_ok
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    const map_pos = std.mem.indexOf(u8, code, "pub fn Map(") orelse return error.MissingMapDecl;
    const set_pos = std.mem.indexOf(u8, code[map_pos..], "pub fn Set(") orelse code.len - map_pos;
    const map_section = code[map_pos .. map_pos + set_pos];

    try std.testing.expect(std.mem.indexOf(u8, map_section, "@rem(") == null);
    try std.testing.expect(std.mem.indexOf(u8, map_section, "alignedAlloc") != null);
    try std.testing.expect(std.mem.indexOf(u8, map_section, "@Vector(16, u8)") != null);
    try std.testing.expect(std.mem.indexOf(u8, map_section, "growth_left") != null);
    try std.testing.expect(std.mem.indexOf(u8, map_section, "(bi < bcount)") == null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "bt16 map correctness and SwissTable tombstone churn" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .base = 1000 });
        \\    try std.testing.expect(out.small_cow_ok);
        \\    try std.testing.expect(out.small_copy_ok);
        \\    try std.testing.expect(out.small_del_reinsert_ok);
        \\    try std.testing.expect(out.promote_ok);
        \\    try std.testing.expect(out.churn_ok);
        \\    try std.testing.expect(out.str_len_ok);
        \\    try std.testing.expect(out.enum_struct_ok);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "BT-16: pushExclusive inline fast path, cold slow path, and u8 64B min cap" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = u64
        \\
        \\export type Output = { len_xor: u64, byte_sum: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const empty_u64: u64[] = []
        \\
        \\    const res = loop({ i: 0, v: empty_u64 }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.v = s.v.push(s.i * 3 + 1)[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.v
        \\    })
        \\
        \\    const empty_u8: u8[] = []
        \\
        \\    const bytes = loop({ i: 0, b: empty_u8 }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.b = s.b.push((s.i & 255).trunc_u8)[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.b
        \\    })
        \\
        \\    const len_xor: u64 = res.is_empty ? 0 : res.length ^ res[res.length - 1]
        \\    const byte_sum: u64 = bytes.is_empty ? 0 : bytes.length ^ bytes[bytes.length / 2]
        \\
        \\    return { len_xor, byte_sum }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    try std.testing.expect(
        std.mem.indexOf(u8, code, "pub inline fn pushExclusive(") != null or
            std.mem.indexOf(u8, code, "pub fn pushExclusive(") != null,
    );

    try std.testing.expect(std.mem.indexOf(u8, code, "pushExclusiveSlow") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, "noinline fn reserveExclusiveRaw(") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@branchHint(.cold)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "64") != null);

    // Direct push loops call pushExclusive without std.math.add(usize, len, 1) before the push call.
    const exec_pos = std.mem.indexOf(u8, code, "pub fn executeIn(") orelse return error.MissingExecuteIn;
    const exec_body = code[exec_pos..];

    try std.testing.expect(std.mem.indexOf(u8, exec_body, ").pushExclusive(") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "bt16 pushExclusive growth" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    const r0 = try gen.executeIn(alloc, 0);
        \\    try std.testing.expectEqual(@as(u64, 0), r0.len_xor);
        \\    try std.testing.expectEqual(@as(u64, 0), r0.byte_sum);
        \\    const r1 = try gen.executeIn(alloc, 1);
        \\    try std.testing.expectEqual(@as(u64, 1 ^ 1), r1.len_xor);
        \\    try std.testing.expectEqual(@as(u64, 1 ^ 0), r1.byte_sum);
        \\    const r64 = try gen.executeIn(alloc, 64);
        \\    try std.testing.expectEqual(@as(u64, 64 ^ (63 * 3 + 1)), r64.len_xor);
        \\    try std.testing.expectEqual(@as(u64, 64 ^ 32), r64.byte_sum);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "BT-16: adaptive radix sort across all tiers, skewed/reversed/equal distributions, and fallbacks" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    u8_ok: bool,
        \\    u16_ok: bool,
        \\    u32_ok: bool,
        \\    i32_ok: bool,
        \\    u64_edge_ok: bool,
        \\    i64_edge_ok: bool,
        \\    msd_large_ok: bool,
        \\    same_byte_ok: bool,
        \\    str_fallback_ok: bool,
        \\    custom_desc_ok: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const e0: u64[] = []
        \\    const e_sorted = copy(e0).sort().value
        \\    const one0: u64[] = [42]
        \\    const one_sorted = copy(one0).sort().value
        \\
        \\    const a_u8: u8[] = [
        \\        255, 0, 128, 127, 1, 254, 128, 0, 17
        \\    ]
        \\
        \\    const s_u8 = copy(a_u8).sort().value
        \\    const u8_a = s_u8[0] == 0 && s_u8[1] == 0 && s_u8[4] == 127
        \\    const u8_ok = u8_a && s_u8[5] == 128 && s_u8[8] == 255
        \\
        \\    const a_u16: u16[] = [
        \\        65535, 256, 255, 0, 1, 32768, 32767, 256
        \\    ]
        \\
        \\    const s_u16 = copy(a_u16).sort().value
        \\    const u16_a = s_u16[0] == 0 && s_u16[2] == 255 && s_u16[3] == 256
        \\    const u16_b = s_u16[5] == 32767 && s_u16[6] == 32768 && s_u16[7] == 65535
        \\    const u16_ok = u16_a && u16_b
        \\
        \\    const a_u32: u32[] = [
        \\        4294967295, 65536, 0, 1, 2147483648, 2147483647, 77
        \\    ]
        \\
        \\    const s_u32 = copy(a_u32).sort().value
        \\    const u32_a = s_u32[0] == 0 && s_u32[3] == 65536 && s_u32[4] == 2147483647
        \\    const u32_ok = u32_a && s_u32[5] == 2147483648 && s_u32[6] == 4294967295
        \\
        \\    const a_i32: i32[] = [
        \\        2147483647, -2147483648, 0, -1, 1, -100000, 100000, -1
        \\    ]
        \\
        \\    const s_i32 = copy(a_i32).sort().value
        \\    const i32_a = s_i32[0] == -2147483648 && s_i32[2] == -1 && s_i32[3] == -1
        \\    const i32_ok = i32_a && s_i32[4] == 0 && s_i32[7] == 2147483647
        \\
        \\    // Cutoffs around 32/33 + u64 extremes
        \\    const u64_src: u64[] = Array.withCapacity(40)
        \\
        \\    const u64_filled = loop({ i: 0, out: u64_src }, {
        \\        while: s => s.i < 33,
        \\        next: s => {
        \\            const val: u64 = match {
        \\                s.i == 0 => u64.max,
        \\                s.i == 1 => 0,
        \\                s.i == 2 => u64.max - 1,
        \\                s.i == 3 => 1,
        \\                _ => (33 - s.i) *% 0x0101010101010101
        \\            }
        \\            s.out = s.out.appendAssumeCapacity(val)
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const u64_sorted = copy(u64_filled).sort().value
        \\
        \\    const u64_edge_init_a =
        \\        e_sorted.is_empty && one_sorted.length == 1 && one_sorted[0] == 42
        \\
        \\    const u64_edge_init_b =
        \\        u64_sorted.length == 33 && u64_sorted[0] == 0 && u64_sorted[1] == 1
        \\
        \\    const u64_edge_init_c = u64_sorted[31] == u64.max - 1 && u64_sorted[32] == u64.max
        \\    const u64_edge_init = u64_edge_init_a && u64_edge_init_b && u64_edge_init_c
        \\
        \\    const u64_edge_ok = loop({ i: 0, ok: u64_edge_init }, {
        \\        while: s => s.i + 1 < u64_sorted.length && s.ok,
        \\        next: s => {
        \\            if (u64_sorted[s.i] > u64_sorted[s.i + 1]) {
        \\                s.ok = false
        \\            }
        \\            s.i += 1
        \\        },
        \\        return: s => s.ok
        \\    })
        \\
        \\    // i64 extremes (> 32 elements to exercise MSD recursion with negative numbers)
        \\    const i64_src: i64[] = Array.withCapacity(40)
        \\
        \\    const cur0: i64 = 20000000000000
        \\    const step_i64: i64 = 1000000000000
        \\
        \\    const i64_filled = loop({ i: 0, cur: cur0, out: i64_src }, {
        \\        while: s => s.i < 40,
        \\        next: s => {
        \\            const v: i64 = match {
        \\                s.i == 0 => i64.max,
        \\                s.i == 1 => i64.min,
        \\                s.i == 2 => 0,
        \\                s.i == 3 => -1,
        \\                s.i == 4 => 1,
        \\                _ => s.cur
        \\            }
        \\
        \\            s.out = s.out.appendAssumeCapacity(v)
        \\            s.cur -= step_i64
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const i64_sorted = copy(i64_filled).sort().value
        \\
        \\    const i64_edge_ok = loop({
        \\        i: 0,
        \\        ok: i64_sorted[0] == i64.min && i64_sorted[39] == i64.max
        \\    }, {
        \\        while: s => s.i + 1 < i64_sorted.length && s.ok,
        \\        next: s => {
        \\            if (i64_sorted[s.i] > i64_sorted[s.i + 1]) {
        \\                s.ok = false
        \\            }
        \\            s.i += 1
        \\        },
        \\        return: s => s.ok
        \\    })
        \\
        \\    // 5000 elements exercises in-place americanFlagScatter (>4096) and recursive scatterSmall
        \\    const big0: u64[] = Array.withCapacity(in)
        \\
        \\    const big_filled = loop({ i: 0, out: big0 }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.out =
        \\                s.out.appendAssumeCapacity(
        \\                    ((in - s.i) *% 6364136223846793005) ^ (s.i << 17)
        \\                )
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const big_sorted = copy(big_filled).sort().value
        \\
        \\    const msd_large_ok = loop({ i: 0, ok: big_sorted.length == in }, {
        \\        while: s => s.i + 1 < big_sorted.length && s.ok,
        \\        next: s => {
        \\            if (big_sorted[s.i] > big_sorted[s.i + 1]) {
        \\                s.ok = false
        \\            }
        \\            s.i += 1
        \\        },
        \\        return: s => s.ok
        \\    })
        \\
        \\    // Skewed + reversed distributions (exercises tryStackMsd + radixSortMsdBuf fallback)
        \\    const skewed0: u64[] = Array.withCapacity(1025)
        \\
        \\    const skewed_filled = loop({ i: 0, out: skewed0 }, {
        \\        while: s => s.i < 1025,
        \\        next: s => {
        \\            const v: u64 = s.i < 512 ? ((1 << 62) | (s.i & 7)) : (1025 - s.i)
        \\
        \\            s.out = s.out.appendAssumeCapacity(v)
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const skewed_sorted = copy(skewed_filled).sort().value
        \\
        \\    const skewed_ok = loop({ i: 0, ok: skewed_sorted.length == 1025 }, {
        \\        while: s => s.i + 1 < skewed_sorted.length && s.ok,
        \\        next: s => {
        \\            if (skewed_sorted[s.i] > skewed_sorted[s.i + 1]) {
        \\                s.ok = false
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.ok
        \\    })
        \\
        \\    // Uniform high bytes (exercises skip-byte optimization) & all-equal
        \\    const same0: u64[] = Array.withCapacity(64)
        \\
        \\    const same_filled = loop({ i: 0, out: same0 }, {
        \\        while: s => s.i < 64,
        \\        next: s => {
        \\            s.out = s.out.appendAssumeCapacity(0x123456789abc0000 | (63 - s.i))
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const same_sorted = copy(same_filled).sort().value
        \\
        \\    const eq_ok = same_sorted[0] == 0x123456789abc0000 && same_sorted[63] == 0x123456789abc003f
        \\    const same_byte_ok = eq_ok && skewed_ok
        \\
        \\    // String fallback + custom descending comparator preserved
        \\    const strs: string[] = [
        \\        "zeta",
        \\        "alpha",
        \\        "mu",
        \\        "alpha"
        \\    ]
        \\
        \\    const s_strs = copy(strs).sort().value
        \\    const str_fb_a = s_strs[0] == "alpha" && s_strs[1] == "alpha"
        \\    const str_fallback_ok = str_fb_a && s_strs[2] == "mu" && s_strs[3] == "zeta"
        \\
        \\    const desc_in: u64[] = [
        \\        1, 9, 3, 7, 5
        \\    ]
        \\
        \\    const desc_out = copy(desc_in).sort(
        \\        (a, b) => match { a > b => -1, a < b => 1, _ => 0 }
        \\    ).value
        \\
        \\    const desc_a = desc_out[0] == 9 && desc_out[1] == 7 && desc_out[2] == 5
        \\    const custom_desc_ok = desc_a && desc_out[3] == 3 && desc_out[4] == 1
        \\
        \\    return {
        \\        u8_ok,
        \\        u16_ok,
        \\        u32_ok,
        \\        i32_ok,
        \\        u64_edge_ok,
        \\        i64_edge_ok,
        \\        msd_large_ok,
        \\        same_byte_ok,
        \\        str_fallback_ok,
        \\        custom_desc_ok
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, ").sortSlice(") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "tryStackMsd") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "ips64Step") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "bt16 radix sort correctness and multi-tier parity" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\    for ([_]u64{ 0, 1, 16, 33, 257, 1025, 4096, 8192 }) |n| {
        \\        const out = try gen.executeIn(alloc, n);
        \\        try std.testing.expect(out.u8_ok);
        \\        try std.testing.expect(out.u16_ok);
        \\        try std.testing.expect(out.u32_ok);
        \\        try std.testing.expect(out.i32_ok);
        \\        try std.testing.expect(out.u64_edge_ok);
        \\        try std.testing.expect(out.i64_edge_ok);
        \\        try std.testing.expect(out.msd_large_ok);
        \\        try std.testing.expect(out.same_byte_ok);
        \\        try std.testing.expect(out.str_fallback_ok);
        \\        try std.testing.expect(out.custom_desc_ok);
        \\    }
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}
