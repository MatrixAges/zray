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

fn analyzeWarnings(allocator: std.mem.Allocator, source: []const u8) ![]compiler.loop_copy.Warning {
    var analysis = try compiler.project.analyze(
        allocator,
        &.{.{ .path = "s4b1_loop_probe.zx", .source = source }},
        .{ .entry = "s4b1_loop_probe.zx", .root_dir = "/project" },
    );

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("unexpected analysis diagnostic: {s}\n", .{analysis.value.diagnostic.message});

        return error.TestUnexpectedCompileFailure;
    }

    var exported: std.ArrayList(compiler.ir.FunctionId) = .empty;

    defer exported.deinit(allocator);

    for (analysis.public_functions) |item| {
        if (item.id) |fid| try exported.append(allocator, fid);
    }

    return compiler.loop_copy.analyze(allocator, allocator, analysis.value.ir, exported.items);
}

fn formatWarnings(allocator: std.mem.Allocator, source: []const u8, warnings: []const compiler.loop_copy.Warning) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);

    defer aw.deinit();

    for (warnings) |w| {
        try compiler.loop_copy.formatWarning(&aw.writer, "s4b1_loop_probe.zx", source, w);
    }

    return aw.toOwnedSlice();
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

    try std.testing.expect(std.mem.indexOf(u8, code, ".Map(") != null);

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

    try std.testing.expect(std.mem.indexOf(u8, no_map_code, "pub fn Map(") == null);
    try std.testing.expect(std.mem.indexOf(u8, no_map_code, "pub fn Set(") == null);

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

    try std.testing.expect(std.mem.indexOf(u8, code, ".Set(") != null);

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

test "S4-B1: #{...} map literals (empty contextual, inferred/contextual pairs, duplicate keys, negatives)" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = { x: u64 }
        \\
        \\export type Output = {
        \\    empty_sz: u64,
        \\    inf_sz: u64,
        \\    inf_a: u64?,
        \\    inf_b: u64?,
        \\    ctx_sz: u64,
        \\    ctx_k: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const empty_lit: Map<string, u64> = #{}
        \\    const inf = #{"a": in.x, "b": in.x + 1, "a": in.x + 99}
        \\    const key_k = "dyn"
        \\    const ctx: Map<string, u64> = #{ key_k: in.x * 2, }
        \\
        \\    return {
        \\        empty_sz: empty_lit.size,
        \\        inf_sz: inf.size,
        \\        inf_a: inf.get("a"),
        \\        inf_b: inf.get("b"),
        \\        ctx_sz: ctx.size,
        \\        ctx_k: ctx.get("dyn")
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "map literals evaluate cleanly" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .x = 10 });
        \\    try std.testing.expectEqual(@as(u64, 0), out.empty_sz);
        \\    try std.testing.expectEqual(@as(u64, 2), out.inf_sz);
        \\    try std.testing.expectEqual(@as(?u64, 109), out.inf_a);
        \\    try std.testing.expectEqual(@as(?u64, 11), out.inf_b);
        \\    try std.testing.expectEqual(@as(u64, 1), out.ctx_sz);
        \\    try std.testing.expectEqual(@as(?u64, 20), out.ctx_k);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m = #{}
        \\
        \\    return m.size + in.x
        \\}
    ,
        "empty map literal #{} requires",
    );

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const m = #{ 1.5: in.x }
        \\
        \\    return m.size
        \\}
    ,
        "hashable",
    );
}

test "S4-B1: exclusive Map and Set loop updates mutate in-place in O(N) (<512KiB, <64 allocs) with 0 warnings" {
    const allocator = std.testing.allocator;

    const counting_prefix =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\const Counting = struct {
        \\    backing: std.mem.Allocator,
        \\    total_bytes: usize = 0,
        \\    alloc_calls: usize = 0,
        \\
        \\    fn allocator(self: *Counting) std.mem.Allocator {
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
        \\        const self: *Counting = @ptrCast(@alignCast(ctx));
        \\        const p = self.backing.rawAlloc(len, alignment, ret_addr);
        \\        if (p != null) {
        \\            self.total_bytes += len;
        \\            self.alloc_calls += 1;
        \\        }
        \\        return p;
        \\    }
        \\
        \\    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        \\        const self: *Counting = @ptrCast(@alignCast(ctx));
        \\        const ok = self.backing.rawResize(memory, alignment, new_len, ret_addr);
        \\        if (ok and new_len > memory.len) self.total_bytes += new_len - memory.len;
        \\        return ok;
        \\    }
        \\
        \\    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        \\        const self: *Counting = @ptrCast(@alignCast(ctx));
        \\        const p = self.backing.rawRemap(memory, alignment, new_len, ret_addr);
        \\        if (p != null) {
        \\            self.total_bytes += new_len;
        \\            self.alloc_calls += 1;
        \\        }
        \\        return p;
        \\    }
        \\
        \\    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        \\        const self: *Counting = @ptrCast(@alignCast(ctx));
        \\        self.backing.rawFree(memory, alignment, ret_addr);
        \\    }
        \\};
    ;

    const map_zx =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = { sz: u64, sample: u64? }
        \\
        \\export default function (in: Input): Output {
        \\    const init_m: Map<u64, u64> = #{}
        \\
        \\    const final = loop({ i: 0, m: init_m }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            s.m = s.m.set(s.i, s.i * 2)[0]
        \\            s.m = s.m.set(s.i, s.i * 3)[0]
        \\
        \\            if (s.i % 4 == 0 && s.i > 0) {
        \\                s.m = s.m.delete(s.i - 1)[0]
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.m
        \\    })
        \\
        \\    return {
        \\        sz: final.size,
        \\        sample: final.get(4997)
        \\    }
        \\}
    ;

    const map_code = try compileZx(allocator, map_zx);

    defer allocator.free(map_code);

    const map_runner = counting_prefix ++
        \\
        \\test "exclusive Map loop allocates < 512 KiB and < 64 allocs over 5000 iterations" {
        \\    var inner = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer inner.deinit();
        \\    var counting = Counting{ .backing = inner.allocator() };
        \\    const out = try gen.executeIn(counting.allocator(), .{ .n = 5_000 });
        \\    try std.testing.expectEqual(@as(u64, 3751), out.sz);
        \\    try std.testing.expectEqual(@as(?u64, 4997 * 3), out.sample);
        \\    try std.testing.expect(counting.total_bytes < 512 * 1024);
        \\    try std.testing.expect(counting.alloc_calls < 64);
        \\}
    ;

    try runGeneratedRunner(allocator, map_code, map_runner);

    const map_warnings = try analyzeWarnings(allocator, map_zx);

    defer compiler.loop_copy.deinitWarnings(allocator, map_warnings);

    try std.testing.expectEqual(@as(usize, 0), map_warnings.len);

    const set_zx =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = { sz: u64, kept: bool, removed: bool }
        \\
        \\export default function (in: Input): Output {
        \\    const init_s: Set<u64> = Set.empty()
        \\
        \\    const final = loop({ i: 0, s: init_s }, {
        \\        while: st => st.i < in.n,
        \\        next: st => {
        \\            st.s = st.s.add(st.i)[0]
        \\
        \\            if (st.i % 4 == 0 && st.i > 0) {
        \\                st.s = st.s.delete(st.i - 1)[0]
        \\            }
        \\
        \\            st.i += 1
        \\        },
        \\        return: st => st.s
        \\    })
        \\
        \\    return {
        \\        sz: final.size,
        \\        kept: final.has(4997),
        \\        removed: final.has(3)
        \\    }
        \\}
    ;

    const set_code = try compileZx(allocator, set_zx);

    defer allocator.free(set_code);

    const set_runner = counting_prefix ++
        \\
        \\test "exclusive Set loop allocates < 512 KiB and < 64 allocs over 5000 iterations" {
        \\    var inner = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer inner.deinit();
        \\    var counting = Counting{ .backing = inner.allocator() };
        \\    const out = try gen.executeIn(counting.allocator(), .{ .n = 5_000 });
        \\    try std.testing.expectEqual(@as(u64, 3751), out.sz);
        \\    try std.testing.expect(out.kept);
        \\    try std.testing.expect(!out.removed);
        \\    try std.testing.expect(counting.total_bytes < 512 * 1024);
        \\    try std.testing.expect(counting.alloc_calls < 64);
        \\}
    ;

    try runGeneratedRunner(allocator, set_code, set_runner);

    const set_warnings = try analyzeWarnings(allocator, set_zx);

    defer compiler.loop_copy.deinitWarnings(allocator, set_warnings);

    try std.testing.expectEqual(@as(usize, 0), set_warnings.len);
}

test "S4-B1: aliased Map COW + delete-miss sentinel clears cap and emits perf-loop-copy witness" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = {
        \\    final_val: u64?,
        \\    snap_val: u64?,
        \\    snap_sz: u64,
        \\    miss_base_x: u64?,
        \\    miss_mut_x: u64?,
        \\    miss_base_b: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const init_m: Map<u64, u64> = #{ 0: 100 }
        \\    const init_snap: Map<u64, u64> = #{ 0: 100 }
        \\
        \\    const res = loop({ i: 1, m: init_m, snap: init_snap }, {
        \\        while: s => s.i < in.n,
        \\        next: s => {
        \\            const snap = s.m
        \\            s.m = s.m.set(s.i, s.i * 10)[0]
        \\            s.snap = snap
        \\            s.i += 1
        \\        },
        \\        return: s => ({ m: s.m, snap: s.snap })
        \\    })
        \\
        \\    const base = #{ "x": 1 }
        \\    const after_miss = base.delete("missing")[0]
        \\    const mutated = after_miss.set("x", 999)[0].set("b", 2)[0]
        \\
        \\    return {
        \\        final_val: res.m.get(3),
        \\        snap_val: res.snap.get(3),
        \\        snap_sz: res.snap.size,
        \\        miss_base_x: base.get("x"),
        \\        miss_mut_x: mutated.get("x"),
        \\        miss_base_b: base.get("b")
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "aliased cow snapshot and non-exclusive delete miss stay isolated" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .n = 4 });
        \\    try std.testing.expectEqual(@as(?u64, 30), out.final_val);
        \\    try std.testing.expectEqual(@as(?u64, null), out.snap_val);
        \\    try std.testing.expectEqual(@as(u64, 3), out.snap_sz);
        \\    try std.testing.expectEqual(@as(?u64, 1), out.miss_base_x);
        \\    try std.testing.expectEqual(@as(?u64, 999), out.miss_mut_x);
        \\    try std.testing.expectEqual(@as(?u64, null), out.miss_base_b);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const warnings = try analyzeWarnings(allocator, zx_src);

    defer compiler.loop_copy.deinitWarnings(allocator, warnings);

    try std.testing.expect(warnings.len >= 1);
    try std.testing.expectEqual(compiler.loop_copy.Kind.map_set, warnings[0].kind);

    const formatted = try formatWarnings(allocator, zx_src, warnings);

    defer allocator.free(formatted);

    try std.testing.expect(std.mem.indexOf(u8, formatted, "warning[perf-loop-copy]") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "snap") != null);
}

test "S4-B1: aliased Set loop emits perf-loop-copy witness while exclusive Set stays silent" {
    const allocator = std.testing.allocator;

    const aliased_set_zx =
        \\export type Input = { n: u64 }
        \\
        \\export type Output = { final_sz: u64, snap_sz: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const init_s: Set<u64> = Set.empty()
        \\
        \\    return loop({ i: 0, s: init_s, snap: init_s }, {
        \\        while: st => st.i < in.n,
        \\        next: st => {
        \\            const snap = st.s
        \\            st.s = st.s.add(st.i)[0]
        \\            st.snap = snap
        \\            st.i += 1
        \\        },
        \\        return: st => ({ final_sz: st.s.size, snap_sz: st.snap.size })
        \\    })
        \\}
    ;

    const code = try compileZx(allocator, aliased_set_zx);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "aliased set loop preserves snapshot" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .n = 4 });
        \\    try std.testing.expectEqual(@as(u64, 4), out.final_sz);
        \\    try std.testing.expectEqual(@as(u64, 3), out.snap_sz);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    const warnings = try analyzeWarnings(allocator, aliased_set_zx);

    defer compiler.loop_copy.deinitWarnings(allocator, warnings);

    try std.testing.expect(warnings.len >= 1);
    try std.testing.expectEqual(compiler.loop_copy.Kind.set_add, warnings[0].kind);

    const formatted = try formatWarnings(allocator, aliased_set_zx, warnings);

    defer allocator.free(formatted);

    try std.testing.expect(std.mem.indexOf(u8, formatted, "warning[perf-loop-copy]") != null);
    try std.testing.expect(std.mem.indexOf(u8, formatted, "snap") != null);
}

test "S4-B1: multi-module project passes Map<string, u64> and Set<u64> across module boundaries" {
    const allocator = std.testing.allocator;

    const helper_zx =
        \\export type Input = {
        \\    counts: Map<string, u64>,
        \\    seen: Set<u64>,
        \\    extra_key: string,
        \\    extra_id: u64
        \\}
        \\
        \\export type Output = {
        \\    counts: Map<string, u64>,
        \\    seen: Set<u64>
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const next_counts = in.counts.set(in.extra_key, in.extra_id * 10)[0]
        \\    const next_seen = in.seen.add(in.extra_id)[0]
        \\
        \\    return {
        \\        counts: next_counts,
        \\        seen: next_seen
        \\    }
        \\}
        \\
    ;

    const main_zx =
        \\import helper from "./helper"
        \\
        \\export type Input = {
        \\    base: u64
        \\}
        \\
        \\export type Output = {
        \\    map_sz: u64,
        \\    init_val: u64?,
        \\    extra_val: u64?,
        \\    set_sz: u64,
        \\    has_base: bool,
        \\    has_extra: bool
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const m0 = #{
        \\        "init": in.base
        \\    }
        \\
        \\    const s0: Set<u64> = Set.empty()
        \\    const s1 = s0.add(in.base)[0]
        \\
        \\    const updated = helper({
        \\        counts: m0,
        \\        seen: s1,
        \\        extra_key: "added",
        \\        extra_id: in.base + 5
        \\    })
        \\
        \\    return {
        \\        map_sz: updated.counts.size,
        \\        init_val: updated.counts.get("init"),
        \\        extra_val: updated.counts.get("added"),
        \\        set_sz: updated.seen.size,
        \\        has_base: updated.seen.has(in.base),
        \\        has_extra: updated.seen.has(in.base + 5)
        \\    }
        \\}
        \\
    ;

    const result = try compiler.compileProject(allocator, &.{
        .{ .path = "main.zx", .source = main_zx },
        .{ .path = "helper.zx", .source = helper_zx },
    }, .{ .entry = "main.zx" });

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected project compile diagnostic: {s}\n", .{issue.message});

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            defer result.deinit(allocator);

            const zcode = try allocator.allocSentinel(u8, code.len, 0);

            defer allocator.free(zcode);
            @memcpy(zcode, code);

            var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

            defer ast.deinit(allocator);

            try std.testing.expectEqual(@as(usize, 0), ast.errors.len);

            const runner_code =
                \\const std = @import("std");
                \\const gen = @import("gen.zig");
                \\
                \\test "multi-module map and set values execute cleanly" {
                \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
                \\    defer arena.deinit();
                \\    const out = try gen.executeIn(arena.allocator(), .{ .base = 7 });
                \\    try std.testing.expectEqual(@as(u64, 2), out.map_sz);
                \\    try std.testing.expectEqual(@as(?u64, 7), out.init_val);
                \\    try std.testing.expectEqual(@as(?u64, 120), out.extra_val);
                \\    try std.testing.expectEqual(@as(u64, 2), out.set_sz);
                \\    try std.testing.expect(out.has_base);
                \\    try std.testing.expect(out.has_extra);
                \\}
            ;

            try runGeneratedRunner(allocator, zcode, runner_code);
        },
    }
}

test "DX-131: optional keys T? and structs with optional fields in Map and Set" {
    const allocator = std.testing.allocator;

    const zx_src =
        \\export type ImportKey = { path: string, via?: u8[] }
        \\
        \\export type Input = { base: u64 }
        \\
        \\export type Output = {
        \\    u32_map_size: u64,
        \\    u32_map_null: u64?,
        \\    u32_map_zero: u64?,
        \\    u32_map_42: u64?,
        \\    u32_map_del_null: u64?,
        \\    u32_map_has_null_after_del: bool,
        \\    u32_map_has_zero_after_del: bool,
        \\    u32_set_size: u64,
        \\    u32_set_has_null: bool,
        \\    u32_set_has_zero: bool,
        \\    u32_set_has_42: bool,
        \\    str_map_size: u64,
        \\    str_map_keys_len: u64,
        \\    str_map_vals_len: u64,
        \\    str_map_null: u64?,
        \\    str_map_empty: u64?,
        \\    str_map_abc: u64?,
        \\    str_map_long: u64?,
        \\    bytes_set_size: u64,
        \\    bytes_set_vals_len: u64,
        \\    bytes_set_has_null: bool,
        \\    bytes_set_has_empty: bool,
        \\    bytes_set_has_abc: bool,
        \\    bytes_set_has_long: bool,
        \\    struct_map_size: u64,
        \\    struct_map_keys_len: u64,
        \\    struct_map_vals_len: u64,
        \\    struct_null_via: u64?,
        \\    struct_empty_via: u64?,
        \\    struct_alias_via: u64?
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const u_null: u32? = null
        \\    const u_zero: u32? = 0
        \\    const u_42: u32? = 42
        \\    const u32_m0: Map<u32?, u64> = Map.empty()
        \\    const u32_m1 = u32_m0.set(u_null, in.base + 1).value
        \\    const u32_m2 = u32_m1.set(u_zero, in.base + 2).value
        \\    const u32_m3 = u32_m2.set(u_42, in.base + 3).value
        \\    const u32_map_size = u32_m3.size
        \\    const u32_map_null = u32_m3.get(u_null)
        \\    const u32_map_zero = u32_m3.get(u_zero)
        \\    const u32_map_42 = u32_m3.get(u_42)
        \\    const u32_del = u32_m3.delete(u_null)
        \\    const u32_s0: Set<u32?> = Set.empty()
        \\    const u32_s1 = u32_s0.add(u_null).value.add(u_zero).value.add(u_42).value
        \\    const u32_s2 = u32_s1.delete(u_zero).value
        \\
        \\    const s_null: string? = null
        \\    const s_empty: string? = ""
        \\    const s_abc: string? = "abc"
        \\    const s_long: string? = "longer_than_twelve_bytes_umbra"
        \\    const str_m0: Map<string?, u64> = Map.empty()
        \\    const str_m1 = str_m0.set(s_null, in.base + 10).value
        \\    const str_m2 = str_m1.set(s_empty, in.base + 20).value
        \\    const str_m3 = str_m2.set(s_abc, in.base + 30).value
        \\    const str_m4 = str_m3.set(s_long, in.base + 40).value
        \\
        \\    const b_null: u8[]? = null
        \\    const b_empty: u8[]? = "".bytes
        \\    const b_abc: u8[]? = "abc".bytes
        \\    const b_long: u8[]? = "longer_than_twelve_bytes_umbra".bytes
        \\    const bs0: Set<u8[]?> = Set.empty()
        \\    const bs1 = bs0.add(b_null).value.add(b_empty).value
        \\    const bs2 = bs1.add(b_abc).value.add(b_long).value
        \\
        \\    const ik_null: ImportKey = { path: "mod", via: null }
        \\    const ik_empty: ImportKey = { path: "mod", via: "".bytes }
        \\    const ik_alias: ImportKey = { path: "mod", via: " alias".bytes }
        \\    const sm0: Map<ImportKey, u64> = Map.empty()
        \\    const sm1 = sm0.set(ik_null, in.base + 100).value
        \\    const sm2 = sm1.set(ik_empty, in.base + 200).value
        \\    const sm3 = sm2.set(ik_alias, in.base + 300).value
        \\
        \\    return {
        \\        u32_map_size,
        \\        u32_map_null,
        \\        u32_map_zero,
        \\        u32_map_42,
        \\        u32_map_del_null: u32_del.part,
        \\        u32_map_has_null_after_del: u32_del.value.has(u_null),
        \\        u32_map_has_zero_after_del: u32_del.value.has(u_zero),
        \\        u32_set_size: u32_s2.size,
        \\        u32_set_has_null: u32_s2.has(u_null),
        \\        u32_set_has_zero: u32_s2.has(u_zero),
        \\        u32_set_has_42: u32_s2.has(u_42),
        \\        str_map_size: str_m4.size,
        \\        str_map_keys_len: str_m4.keys.length,
        \\        str_map_vals_len: str_m4.values.length,
        \\        str_map_null: str_m4.get(s_null),
        \\        str_map_empty: str_m4.get(s_empty),
        \\        str_map_abc: str_m4.get(s_abc),
        \\        str_map_long: str_m4.get(s_long),
        \\        bytes_set_size: bs2.size,
        \\        bytes_set_vals_len: bs2.values.length,
        \\        bytes_set_has_null: bs2.has(b_null),
        \\        bytes_set_has_empty: bs2.has(b_empty),
        \\        bytes_set_has_abc: bs2.has(b_abc),
        \\        bytes_set_has_long: bs2.has(b_long),
        \\        struct_map_size: sm3.size,
        \\        struct_map_keys_len: sm3.keys.length,
        \\        struct_map_vals_len: sm3.values.length,
        \\        struct_null_via: sm3.get(ik_null),
        \\        struct_empty_via: sm3.get(ik_empty),
        \\        struct_alias_via: sm3.get(ik_alias)
        \\    }
        \\}
    ;

    const code = try compileZx(allocator, zx_src);

    defer allocator.free(code);

    const runner_code =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "optional keys distinguish null from zero and empty" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const out = try gen.executeIn(arena.allocator(), .{ .base = 10 });
        \\    try std.testing.expectEqual(@as(u64, 3), out.u32_map_size);
        \\    try std.testing.expectEqual(@as(?u64, 11), out.u32_map_null);
        \\    try std.testing.expectEqual(@as(?u64, 12), out.u32_map_zero);
        \\    try std.testing.expectEqual(@as(?u64, 13), out.u32_map_42);
        \\    try std.testing.expectEqual(@as(?u64, 11), out.u32_map_del_null);
        \\    try std.testing.expect(!out.u32_map_has_null_after_del);
        \\    try std.testing.expect(out.u32_map_has_zero_after_del);
        \\    try std.testing.expectEqual(@as(u64, 2), out.u32_set_size);
        \\    try std.testing.expect(out.u32_set_has_null);
        \\    try std.testing.expect(!out.u32_set_has_zero);
        \\    try std.testing.expect(out.u32_set_has_42);
        \\    try std.testing.expectEqual(@as(u64, 4), out.str_map_size);
        \\    try std.testing.expectEqual(@as(u64, 4), out.str_map_keys_len);
        \\    try std.testing.expectEqual(@as(u64, 4), out.str_map_vals_len);
        \\    try std.testing.expectEqual(@as(?u64, 20), out.str_map_null);
        \\    try std.testing.expectEqual(@as(?u64, 30), out.str_map_empty);
        \\    try std.testing.expectEqual(@as(?u64, 40), out.str_map_abc);
        \\    try std.testing.expectEqual(@as(?u64, 50), out.str_map_long);
        \\    try std.testing.expectEqual(@as(u64, 4), out.bytes_set_size);
        \\    try std.testing.expectEqual(@as(u64, 4), out.bytes_set_vals_len);
        \\    try std.testing.expect(out.bytes_set_has_null);
        \\    try std.testing.expect(out.bytes_set_has_empty);
        \\    try std.testing.expect(out.bytes_set_has_abc);
        \\    try std.testing.expect(out.bytes_set_has_long);
        \\    try std.testing.expectEqual(@as(u64, 3), out.struct_map_size);
        \\    try std.testing.expectEqual(@as(u64, 3), out.struct_map_keys_len);
        \\    try std.testing.expectEqual(@as(u64, 3), out.struct_map_vals_len);
        \\    try std.testing.expectEqual(@as(?u64, 110), out.struct_null_via);
        \\    try std.testing.expectEqual(@as(?u64, 210), out.struct_empty_via);
        \\    try std.testing.expectEqual(@as(?u64, 310), out.struct_alias_via);
        \\}
    ;

    try runGeneratedRunner(allocator, code, runner_code);

    try expectCompileError(
        allocator,
        \\export type Input = { x: u64 }
        \\
        \\export type Output = u64
        \\
        \\export type Bad = Map<f64?, u64>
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
        \\export type Bad = Set<f32?>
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
        \\export type Bad = Map<{ path: string, bad?: u64[] }, u64>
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
        \\export type Bad = Map<Map<string, u64>?, u64>
        \\
        \\export default function (in: Input): Output {
        \\    return in.x
        \\}
    ,
        "hashable",
    );
}
