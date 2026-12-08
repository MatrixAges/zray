const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "s4b1_map_set_test.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);

            const snippet_start = @min(issue.span.start, source.len);
            const snippet_end = @min(issue.span.end, source.len);

            std.debug.print("unexpected compile diagnostic at {d}..{d} ('{s}'): {s}\n", .{ issue.span.start, issue.span.end, source[snippet_start..snippet_end], issue.message });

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
    const result = try compiler.compile(allocator, source, "s4b1_map_set_neg.zx");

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

test "S4-B1: Map<string, u64> CRUD operations (empty, size, has, get, set overwrite, delete)" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = { base: u64 }
        \\
        \\export type Output = {
        \\    empty_size: u64,
        \\    after_set_size: u64,
        \\    has_alpha: bool,
        \\    has_gamma: bool,
        \\    alpha_val: u64?,
        \\    prev_alpha: u64?,
        \\    updated_alpha: u64?,
        \\    deleted_alpha: u64?,
        \\    miss_delete: u64?,
        \\    final_size: u64,
        \\    beta_val: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const m0: Map<string, u64> = Map.empty()
        \\    const s1 = m0.set("alpha", in.base + 1)
        \\    const s2 = s1[0].set("beta", in.base + 2)
        \\    const s3 = s2[0].set("alpha", in.base + 10)
        \\    const d1 = s3[0].delete("alpha")
        \\    const d2 = d1[0].delete("missing")
        \\
        \\    return {
        \\        empty_size: m0.size,
        \\        after_set_size: s2[0].size,
        \\        has_alpha: s2[0].has("alpha"),
        \\        has_gamma: s2[0].has("gamma"),
        \\        alpha_val: s2[0].get("alpha"),
        \\        prev_alpha: s3[1],
        \\        updated_alpha: s3[0].get("alpha"),
        \\        deleted_alpha: d1[1],
        \\        miss_delete: d2[1],
        \\        final_size: d2[0].size,
        \\        beta_val: d2[0].get("beta")
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "ZxMap(") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "map crud" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .base = 100 });
        \\    try std.testing.expectEqual(@as(u64, 0), out.empty_size);
        \\    try std.testing.expectEqual(@as(u64, 2), out.after_set_size);
        \\    try std.testing.expect(out.has_alpha);
        \\    try std.testing.expect(!out.has_gamma);
        \\    try std.testing.expectEqual(@as(?u64, 101), out.alpha_val);
        \\    try std.testing.expectEqual(@as(?u64, 101), out.prev_alpha);
        \\    try std.testing.expectEqual(@as(?u64, 110), out.updated_alpha);
        \\    try std.testing.expectEqual(@as(?u64, 110), out.deleted_alpha);
        \\    try std.testing.expectEqual(@as(?u64, null), out.miss_delete);
        \\    try std.testing.expectEqual(@as(u64, 1), out.final_size);
        \\    try std.testing.expectEqual(@as(?u64, 102), out.beta_val);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "S4-B1: Map COW snapshot immutability and programHasMaps codegen gating" {
    const allocator = std.testing.allocator;

    const no_map_zx =
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.x + 1
        \\}
    ;

    const no_map_code = try compileZx(allocator, no_map_zx);

    defer allocator.free(no_map_code);

    try std.testing.expect(std.mem.indexOf(u8, no_map_code, "ZxMap") == null);
    try std.testing.expect(std.mem.indexOf(u8, no_map_code, "ZxSet") == null);

    const cow_zx =
        \\export type Input = { v: u64 }
        \\
        \\export type Output = {
        \\    snap_size: u64,
        \\    branch_a_size: u64,
        \\    branch_b_size: u64,
        \\    snap_x: u64?,
        \\    a_x: u64?,
        \\    a_y: u64?,
        \\    b_x: u64?,
        \\    b_z: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const m0: Map<string, u64> = Map.empty()
        \\    const snap = m0.set("x", in.v)[0]
        \\    const branch_a = snap.set("x", in.v + 50)[0].set("y", in.v + 60)[0]
        \\    const branch_b = snap.delete("x")[0].set("z", in.v + 70)[0]
        \\
        \\    return {
        \\        snap_size: snap.size,
        \\        branch_a_size: branch_a.size,
        \\        branch_b_size: branch_b.size,
        \\        snap_x: snap.get("x"),
        \\        a_x: branch_a.get("x"),
        \\        a_y: branch_a.get("y"),
        \\        b_x: branch_b.get("x"),
        \\        b_z: branch_b.get("z")
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, cow_zx);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "cow branches preserve snapshot" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .v = 7 });
        \\    try std.testing.expectEqual(@as(u64, 1), out.snap_size);
        \\    try std.testing.expectEqual(@as(u64, 2), out.branch_a_size);
        \\    try std.testing.expectEqual(@as(u64, 1), out.branch_b_size);
        \\    try std.testing.expectEqual(@as(?u64, 7), out.snap_x);
        \\    try std.testing.expectEqual(@as(?u64, 57), out.a_x);
        \\    try std.testing.expectEqual(@as(?u64, 67), out.a_y);
        \\    try std.testing.expectEqual(@as(?u64, null), out.b_x);
        \\    try std.testing.expectEqual(@as(?u64, 77), out.b_z);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "S4-B1: Map composite keys (struct, enum, bytes) and 1000-entry rehash with deterministic insertion order" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export enum Tag {
        \\    Alpha,
        \\    Beta
        \\}
        \\
        \\export type CompositeKey = {
        \\    tag: Tag,
        \\    id: u64,
        \\    label: string,
        \\    raw: u8[]
        \\}
        \\
        \\export type Input = { count: u64 }
        \\
        \\export type Output = {
        \\    comp_size: u64,
        \\    comp_a: u64?,
        \\    comp_b: u64?,
        \\    big_after_insert: u64,
        \\    big_after_delete: u64,
        \\    hit_kept: u64?,
        \\    hit_deleted: u64?,
        \\    order_ok: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const m_comp0: Map<CompositeKey, u64> = Map.empty()
        \\    const r1: u8[] = [1, 2]
        \\    const r2: u8[] = [3, 4]
        \\    const k1: CompositeKey = { tag: Tag.Alpha, id: 1, label: "one", raw: r1 }
        \\    const k2: CompositeKey = { tag: Tag.Beta, id: 2, label: "two", raw: r2 }
        \\    const m_comp1 = m_comp0.set(k1, 11)[0].set(k2, 22)[0]
        \\    const init_big: Map<u64, u64> = Map.empty()
        \\
        \\    const inserted = loop({ i: 0, m: init_big }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            s.m = s.m.set(s.i, s.i * 3 + 1)[0]
        \\            s.i += 1
        \\        },
        \\        return: s => s.m
        \\    })
        \\
        \\    const trimmed = loop({ i: 0, m: inserted }, {
        \\        while: s => s.i < in.count,
        \\        next: s => {
        \\            if (s.i % 2 == 0) {
        \\                s.m = s.m.delete(s.i)[0]
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.m
        \\    })
        \\
        \\    const kept_ok = loop({ i: 0, ok: true, m: trimmed }, {
        \\        while: s => s.i < in.count && s.ok,
        \\        next: s => {
        \\            const got = s.m.get(s.i)
        \\
        \\            if (s.i % 2 == 1) {
        \\                if (got == null || got != s.i * 3 + 1) {
        \\                    s.ok = false
        \\                }
        \\            } else {
        \\                if (got != null) {
        \\                    s.ok = false
        \\                }
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.ok
        \\    })
        \\
        \\    return {
        \\        comp_size: m_comp1.size,
        \\        comp_a: m_comp1.get(k1),
        \\        comp_b: m_comp1.get(k2),
        \\        big_after_insert: inserted.size,
        \\        big_after_delete: trimmed.size,
        \\        hit_kept: trimmed.get(777),
        \\        hit_deleted: trimmed.get(776),
        \\        order_ok: kept_ok
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "composite keys and 1000 entry rehash plus insertion order" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .count = 1000 });
        \\    try std.testing.expectEqual(@as(u64, 2), out.comp_size);
        \\    try std.testing.expectEqual(@as(?u64, 11), out.comp_a);
        \\    try std.testing.expectEqual(@as(?u64, 22), out.comp_b);
        \\    try std.testing.expectEqual(@as(u64, 1000), out.big_after_insert);
        \\    try std.testing.expectEqual(@as(u64, 500), out.big_after_delete);
        \\    try std.testing.expectEqual(@as(?u64, 2332), out.hit_kept);
        \\    try std.testing.expectEqual(@as(?u64, null), out.hit_deleted);
        \\    try std.testing.expect(out.order_ok);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "S4-B1: Set<string> and Set<u64> operations (empty, size, has, add, delete, COW isolation)" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = { k: u64 }
        \\
        \\export type Output = {
        \\    added_new: bool,
        \\    added_dup: bool,
        \\    str_size: u64,
        \\    has_red: bool,
        \\    deleted_red: bool,
        \\    deleted_miss: bool,
        \\    after_del_size: u64,
        \\    snap_still_has_red: bool,
        \\    num_size: u64,
        \\    has_k: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const s0: Set<string> = Set.empty()
        \\    const r1 = s0.add("red")
        \\    const r2 = r1[0].add("blue")
        \\    const r3 = r2[0].add("red")
        \\    const d1 = r3[0].delete("red")
        \\    const d2 = d1[0].delete("green")
        \\    const n0: Set<u64> = Set.empty()
        \\    const n1 = n0.add(in.k)[0].add(in.k + 1)[0]
        \\
        \\    return {
        \\        added_new: r1[1],
        \\        added_dup: r3[1],
        \\        str_size: r3[0].size,
        \\        has_red: r3[0].has("red"),
        \\        deleted_red: d1[1],
        \\        deleted_miss: d2[1],
        \\        after_del_size: d2[0].size,
        \\        snap_still_has_red: r3[0].has("red"),
        \\        num_size: n1.size,
        \\        has_k: n1.has(in.k)
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "ZxSet(") != null);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "set operations" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .k = 42 });
        \\    try std.testing.expect(out.added_new);
        \\    try std.testing.expect(!out.added_dup);
        \\    try std.testing.expectEqual(@as(u64, 2), out.str_size);
        \\    try std.testing.expect(out.has_red);
        \\    try std.testing.expect(out.deleted_red);
        \\    try std.testing.expect(!out.deleted_miss);
        \\    try std.testing.expectEqual(@as(u64, 1), out.after_del_size);
        \\    try std.testing.expect(out.snap_still_has_red);
        \\    try std.testing.expectEqual(@as(u64, 2), out.num_size);
        \\    try std.testing.expect(out.has_k);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);
}

test "S4-B1: negative compile diagnostics for unhashable keys, bad arity, and empty constructor context" {
    const allocator = std.testing.allocator;

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export type Bad = Map<f64, u64>
        \\
        \\export default function (in: Input): Output {
        \\    return in.x
        \\}
    ,
        "hashable",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export type Bad = Map<f32, u64>
        \\
        \\export default function (in: Input): Output {
        \\    return in.x
        \\}
    ,
        "hashable",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export type Bad = Map<u64[], u64>
        \\
        \\export default function (in: Input): Output {
        \\    return in.x
        \\}
    ,
        "hashable",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export type Bad = Map<Map<string, u64>, u64>
        \\
        \\export default function (in: Input): Output {
        \\    return in.x
        \\}
    ,
        "hashable",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export type Bad = Map<string>
        \\
        \\export default function (in: Input): Output {
        \\    return in.x
        \\}
    ,
        "type arguments",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export type Bad = Set<string, u64>
        \\
        \\export default function (in: Input): Output {
        \\    return in.x
        \\}
    ,
        "type argument",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m = Map.empty()
        \\
        \\    return m.size + in.x
        \\}
    ,
        "Map.empty() requires",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = Set<string>
        \\
        \\export default function (in: Input): Output {
        \\    const wrong: Set<string> = Map.empty()
        \\
        \\    return wrong
        \\}
    ,
        "Map.empty() requires a Map target type",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = Map<string, u64>
        \\
        \\export default function (in: Input): Output {
        \\    const wrong: Map<string, u64> = Set.empty()
        \\
        \\    return wrong
        \\}
    ,
        "Set.empty() requires a Set target type",
    );
}
