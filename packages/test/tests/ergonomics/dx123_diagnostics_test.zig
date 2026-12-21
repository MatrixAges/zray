const std = @import("std");
const compiler = @import("compiler");
const options = @import("options");
const testing = std.testing;

fn analyzeSingle(source: []const u8) !compiler.AnalysisResult {
    return compiler.project.analyze(testing.allocator, &.{
        .{ .path = "main.zx", .source = source },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });
}

fn expectDiagContains(source: []const u8, code: @FieldType(compiler.Diagnostic, "code"), needle: []const u8) !void {
    var result = try analyzeSingle(source);

    defer result.deinit();

    try testing.expect(result.value == .diagnostic);

    const issue = result.value.diagnostic;

    if (issue.code != code or std.mem.indexOf(u8, issue.message, needle) == null) {
        std.debug.print("unexpected diagnostic ({t}): {s} (expected {t} containing '{s}')\n", .{ issue.code, issue.message, code, needle });

        return error.TestExpectedDiagnostic;
    }
}

fn compileVerified(source: []const u8) !compiler.Result {
    var sink: std.Io.Writer.Discarding = .init(&.{});
    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    return compiler.compileProjectVerified(testing.allocator, .{
        .io = testing.io,
        .sources = &.{.{ .path = "main.zx", .source = source }},
        .project = .{ .entry = "main.zx", .root_dir = "/project" },
        .writer = &sink.writer,
        .type_output = &type_sink.writer,
    });
}

test "DX-1: obsolete Store wording replaced with State wording" {
    const owned = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = { before: u8[], after: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = Array.withCapacity(in + 2)
        \\    const before = buf.appendAssumeCapacity(1)
        \\    const after = buf.appendAssumeCapacity(2)
        \\
        \\    return { before, after }
        \\}
    );

    defer owned.deinit(testing.allocator);

    try testing.expect(owned == .diagnostic);
    try testing.expectEqual(.ownership, owned.diagnostic.code);
    try testing.expect(std.mem.indexOf(u8, owned.diagnostic.message, "<State>") != null);
    try testing.expect(std.mem.indexOf(u8, owned.diagnostic.message, "<Store>") == null);
    try expectDiagContains(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    let x = in
        \\    return x
        \\}
    , .syntax, "state update");

    var priv_res = try analyzeSingle(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return bad(in)
        \\}
        \\
        \\function bad($store: u64): u64 {
        \\    return $store
        \\}
    );

    defer priv_res.deinit();

    try testing.expect(priv_res.value == .diagnostic);
    try testing.expect(std.mem.indexOf(u8, priv_res.value.diagnostic.message, "cannot access shared state") != null);
    try testing.expect(std.mem.indexOf(u8, priv_res.value.diagnostic.message, "cannot access stores") == null);
}

test "DX-2: enriched type, object field, atomic arity, projection, and syntax diagnostics" {
    try expectDiagContains(
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
    , .type_mismatch, "expression type does not match its context (expected u64, got string)");

    try expectDiagContains(
        \\export type Input = u64
        \\
        \\export type Output = { target: u64, count: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return { count: in }
        \\}
    , .type_mismatch, "missing required object field 'target'");

    try expectDiagContains(
        \\export type Input = { count: u64, extra: bool }
        \\
        \\export type Output = { count: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return { ...in }
        \\}
    , .type_mismatch, "spread introduces unknown field 'extra'");

    try expectDiagContains(
        \\export type Input = { count: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.badField
        \\}
    , .name, "unknown object field 'badField'");

    try expectDiagContains(
        \\export type Input = u64
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return in.is_null
        \\}
    , .type_mismatch, "optional");

    try expectDiagContains(
        \\export type Input = Atomic<u64>
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.bogus(MemoryOrder.Monotonic)
        \\}
    , .name, "unknown Atomic method 'bogus'");

    try expectDiagContains(
        \\export type Input = Atomic<u64>
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.load()
        \\}
    , .type_mismatch, "wrong number of arguments for Atomic.load: expected 1, got 0");

    try expectDiagContains(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    switch in {
        \\        _ => return in
        \\    }
        \\}
    , .syntax, "expected (");

    try expectDiagContains(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match in {
        \\        _ : in
        \\    }
        \\}
    , .syntax, "expected =>");
}

test "DX-3: CLI renders source line and aligned caret for diagnostics" {
    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    const src =
        \\export type Input = string
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bad.zx", .data = src });

    const abs_path = try tmp.dir.realPathFileAlloc(testing.io, "bad.zx", testing.allocator);

    defer testing.allocator.free(abs_path);

    const out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ options.zxc_path, "check", abs_path },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer testing.allocator.free(out.stdout);
    defer testing.allocator.free(out.stderr);

    try testing.expect(out.term != .exited or out.term.exited != 0);

    const combined = if (out.stderr.len > 0) out.stderr else out.stdout;

    if (std.mem.indexOf(u8, combined, "type_mismatch:") == null or
        std.mem.indexOf(u8, combined, "  return in") == null or
        std.mem.indexOf(u8, combined, "^") == null)
    {
        std.debug.print("unexpected CLI diagnostic output:\n{s}\n", .{combined});

        return error.TestExpectedCaret;
    }
}

test "DX-8: reserved private function parameter 'in' caught by compiler and zxc lint" {
    const bad_src =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
        \\function helper(in: u64): u64 {
        \\    return in
        \\}
        \\
    ;

    const good_src =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
        \\function helper(req: u64): u64 {
        \\    return req
        \\}
        \\
    ;

    try expectDiagContains(bad_src, .name, "parameter name 'in' is reserved");

    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bad.zx", .data = bad_src });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "good.zx", .data = good_src });

    const bad_path = try tmp.dir.realPathFileAlloc(testing.io, "bad.zx", testing.allocator);

    defer testing.allocator.free(bad_path);

    const good_path = try tmp.dir.realPathFileAlloc(testing.io, "good.zx", testing.allocator);

    defer testing.allocator.free(good_path);

    const bad_out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ options.zxc_path, "lint", bad_path },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer testing.allocator.free(bad_out.stdout);
    defer testing.allocator.free(bad_out.stderr);

    try testing.expect(bad_out.term != .exited or bad_out.term.exited != 0);

    const bad_combined = if (bad_out.stderr.len > 0) bad_out.stderr else bad_out.stdout;

    try testing.expect(std.mem.indexOf(u8, bad_combined, "parameter name 'in' is reserved") != null);

    const good_out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ options.zxc_path, "lint", good_path },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer testing.allocator.free(good_out.stdout);
    defer testing.allocator.free(good_out.stderr);

    try testing.expect(good_out.term == .exited and good_out.term.exited == 0);
}

test "DX-10: structural summaries and cross-module nominal origin disambiguation" {
    try expectDiagContains(
        "export type Input = { b: string }\nexport type Output = { a: u64 }\nexport default function (in: Input): Output { return in }\n",
        .type_mismatch,
        "expression type does not match its context (expected { a: u64 }, got { b: string })",
    );

    const mod_src = "export enum Status { Ready, Busy }\nexport enum Shape { Circle(u64), Dot }\nexport enum Cap { Ready }\n";

    const cases = [_]struct { main: []const u8, head: []const u8, mid: []const u8 }{
        .{ .main = "import type { Status as A } from \"./a\"\nimport type { Status as B } from \"./b\"\nexport type Input = A\nexport type Output = B\nexport default function (in: Input): Output { return in }\n", .head = "expected Status (", .mid = "b.zx), got Status (" },
        .{ .main = "import type { Shape as A } from \"./a\"\nimport type { Shape as B } from \"./b\"\nexport type Input = A\nexport type Output = B\nexport default function (in: Input): Output { return in }\n", .head = "expected Shape (", .mid = "b.zx), got Shape (" },
        .{ .main = "import type { Status as A } from \"./a\"\nimport type { Status as B } from \"./b\"\nexport type Input = { left: A, right: B }\nexport type Output = bool\nexport default function (in: Input): Output { return in.left == in.right }\n", .head = "expected Status (", .mid = "a.zx), got Status (" },
        .{ .main = "import type { Cap as A } from \"./a\"\nimport type { Cap as B } from \"./b\"\nexport type Input = { cap: A }\nexport type Output = { cap: B }\nexport default function (in: Input): Output { return in }\n", .head = "expected { cap: Cap (", .mid = "b.zx) }, got { cap: Cap (" },
    };

    for (cases) |c| {
        var res = try compiler.project.analyze(testing.allocator, &.{
            .{ .path = "a.zx", .source = mod_src },
            .{ .path = "b.zx", .source = mod_src },
            .{ .path = "main.zx", .source = c.main },
        }, .{ .entry = "main.zx", .root_dir = "/project" });

        defer res.deinit();

        try testing.expect(res.value == .diagnostic);
        try testing.expectEqual(.type_mismatch, res.value.diagnostic.code);

        const msg = res.value.diagnostic.message;

        try testing.expect(std.mem.indexOf(u8, msg, c.head) != null and std.mem.indexOf(u8, msg, c.mid) != null);
        try testing.expect(std.mem.indexOf(u8, msg, "a.zx)") != null and std.mem.indexOf(u8, msg, "b.zx)") != null);
    }
}

fn expectAnalyzesOk(source: []const u8) !void {
    var result = try analyzeSingle(source);

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("unexpected diagnostic ({t}): {s}\n", .{ result.value.diagnostic.code, result.value.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }
}

fn expectCompilesVerified(source: []const u8) !void {
    const owned = try compileVerified(source);

    defer owned.deinit(testing.allocator);

    if (owned == .diagnostic) {
        std.debug.print("unexpected compile diagnostic ({t}): {s}\nsource: {s}\n", .{ owned.diagnostic.code, owned.diagnostic.message, source[0..@min(source.len, 120)] });

        return error.TestUnexpectedDiagnostic;
    }
}

test "DX-19: bidirectional empty array inference in loop, conditional, match, and .bytes" {
    try expectCompilesVerified(
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.out = s.out.push(in.xs[s.i]).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\}
    );

    try expectCompilesVerified(
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const res = loop({ i: 0, out: [] }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.out = s.out.push(in.xs[s.i]).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    return res
        \\}
    );

    try expectCompilesVerified(
        \\export type Input = { xs: u32[], extra: u32[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const a = loop({ i: 0, out: [] }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            const item = in.xs[s.i]
        \\            s.out = s.out.push(item).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\
        \\    const b = loop({ i: 0, out: [] }, {
        \\        while: s => s.i < 1,
        \\        next: s => {
        \\            s.out = s.out.concat(in.extra).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\
        \\    return a + b
        \\}
    );

    try expectCompilesVerified(
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = { items: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.out = s.out.push(in.xs[s.i]).value
        \\            s.i += 1
        \\        },
        \\        return: s => ({ items: s.out })
        \\    })
        \\}
    );

    try expectCompilesVerified(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, chunks: [] }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.chunks = s.chunks.push("hi".bytes).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.chunks.length
        \\    })
        \\}
    );

    try expectCompilesVerified(
        \\export type Input = { xs: u32[], ys: string[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, outer: [] }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            const inner_len = loop({ j: 0, inner: [] }, {
        \\                while: t => t.j < in.ys.length,
        \\                next: t => {
        \\                    t.inner = t.inner.push(in.ys[t.j]).value
        \\                    t.j += 1
        \\                },
        \\                return: t => t.inner.length
        \\            })
        \\            if (inner_len > 0) {
        \\                s.outer = s.outer.push(in.xs[s.i]).value
        \\            }
        \\            s.i += 1
        \\        },
        \\        return: s => s.outer.length
        \\    })
        \\}
    );

    try expectAnalyzesOk(
        \\export type Item = { code: u32, tag: u8 }
        \\
        \\export type Input = { flag: bool, a: Item, b: Item }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs = in.flag ? [] : [in.a, in.b]
        \\
        \\    return xs.length
        \\}
    );

    try expectCompilesVerified(
        \\export type Item = { code: u32, tag: u8 }
        \\
        \\export type Input = { flag: bool, a: Item, b: Item }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const ys = match {
        \\        in.flag => [],
        \\        _ => [in.a, in.b]
        \\    }
        \\
        \\    return ys.length
        \\}
    );

    try expectAnalyzesOk(
        \\export type Input = u64
        \\
        \\export type Output = Map<string, u64>
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, m: Map.empty() }, {
        \\        while: s => s.i < in,
        \\        next: s => { s.i += 1 },
        \\        return: s => s.m
        \\    })
        \\}
    );

    try expectDiagContains(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < 3,
        \\        next: s => { s.i += 1 },
        \\        return: s => s.out.length
        \\    })
        \\}
    , .type_mismatch, "an empty list requires a declared element type");

    try expectDiagContains(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.out = s.out.push(1).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\}
    , .type_mismatch, "an empty list requires a declared element type");

    try expectDiagContains(
        \\export type Input = { flag: bool, a: u32, b: string }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            if (in.flag) {
        \\                s.out = s.out.push(in.a).value
        \\            } else {
        \\                s.out = s.out.push(in.b).value
        \\            }
        \\            s.i += 1
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\}
    , .type_mismatch, "an empty list requires a declared element type");

    try expectDiagContains(
        \\export type Input = { flag: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs = in.flag ? [] : [1, 2]
        \\
        \\    return xs.length
        \\}
    , .type_mismatch, "an empty list requires a declared element type");
}

test "DX-20: loop empty-list inference removes step, frame, unwrap, and annotation truncation caps" {
    const allocator = testing.allocator;
    // 1. > 32 nested if branches before s.out = s.out.push(in.x).value
    {
        var buf: std.ArrayList(u8) = .empty;

        defer buf.deinit(allocator);

        try buf.appendSlice(allocator,
            \\export type Input = { flag: bool, x: u32 }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return loop({ i: 0, out: [] }, {
            \\        while: s => s.i < 2,
            \\        next: s => {
            \\
        );

        var depth: usize = 0;

        while (depth < 40) : (depth += 1) {
            try buf.appendSlice(allocator, "            if (in.flag) {\n");
        }

        try buf.appendSlice(allocator, "                s.out = s.out.push(in.x).value\n");

        depth = 0;

        while (depth < 40) : (depth += 1) {
            try buf.appendSlice(allocator, "            }\n");
        }

        try buf.appendSlice(allocator,
            \\            s.i += 1
            \\        },
            \\        return: s => s.out.length
            \\    })
            \\}
        );

        try expectCompilesVerified(buf.items);
    }
    // 2. > 32 switch cases & > 512 statements (35 * 18 = 630 statements) before s.out = s.out.push(last).value
    {
        var buf: std.ArrayList(u8) = .empty;

        defer buf.deinit(allocator);

        try buf.appendSlice(allocator,
            \\export type Input = { k: u32, x: u32 }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return loop({ i: 0, out: [] }, {
            \\        while: s => s.i < 600,
            \\        next: s => {
            \\            switch (in.k) {
            \\
        );

        var k: usize = 0;

        while (k < 35) : (k += 1) {
            try buf.print(allocator, "                case {d}:\n", .{k});

            var idx: usize = 0;

            while (idx < 18) : (idx += 1) {
                try buf.appendSlice(allocator, "                    s.i += 1\n");
            }
        }

        try buf.appendSlice(allocator,
            \\                default:
            \\                    const last = in.x
            \\                    s.out = s.out.push(last).value
            \\            }
            \\            s.i += 1
            \\        },
            \\        return: s => s.out.length
            \\    })
            \\}
        );

        try expectCompilesVerified(buf.items);
    }
    // 3a. Field named `.value` on non-self RHS (`in.box.value`) & > 16-deep self-prefix chain
    try expectCompilesVerified(
        \\export type Input = { box: { value: u32[] } }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.out = in.box.value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\}
    );

    try expectCompilesVerified(
        \\export type Input = { x: u32, flag: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            if (in.flag) {
        \\                s.out = s.out.concat([]).value.concat([]).value.concat([]).value.concat([]).value.concat([]).value.concat([]).value.concat([]).value.concat([]).value.concat([]).value
        \\            }
        \\            s.out = s.out.push(in.x).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\}
    );

    // 3b. Nested multi-dimensional list annotation (> 32 levels deep)
    {
        var buf: std.ArrayList(u8) = .empty;

        defer buf.deinit(allocator);

        var ty_buf: std.ArrayList(u8) = .empty;

        defer ty_buf.deinit(allocator);

        try ty_buf.appendSlice(allocator, "u32");

        var level: usize = 0;

        while (level < 35) : (level += 1) {
            try ty_buf.appendSlice(allocator, "[]");
        }

        try buf.print(allocator,
            \\export type Input = {{ v: {s} }}
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {{
            \\    return loop({{ i: 0, out: [] }}, {{
            \\        while: s => s.i < 1,
            \\        next: s => {{
            \\            const v: {s} = in.v
            \\            s.out = v
            \\            s.i += 1
            \\        }},
            \\        return: s => s.out.length
            \\    }})
            \\}}
        , .{ ty_buf.items, ty_buf.items });

        try expectCompilesVerified(buf.items);
    }

    // 4a. Negative: conflicting push types inside > 32 nested branches
    {
        var buf: std.ArrayList(u8) = .empty;

        defer buf.deinit(allocator);

        try buf.appendSlice(allocator,
            \\export type Input = { flag: bool, a: u32, b: string }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return loop({ i: 0, out: [] }, {
            \\        while: s => s.i < 2,
            \\        next: s => {
            \\            s.out = s.out.push(in.a).value
            \\
        );

        var depth: usize = 0;

        while (depth < 40) : (depth += 1) {
            try buf.appendSlice(allocator, "            if (in.flag) {\n");
        }

        try buf.appendSlice(allocator, "                s.out = s.out.push(in.b).value\n");

        depth = 0;

        while (depth < 40) : (depth += 1) {
            try buf.appendSlice(allocator, "            }\n");
        }

        try buf.appendSlice(allocator,
            \\            s.i += 1
            \\        },
            \\        return: s => s.out.length
            \\    })
            \\}
        );

        try expectDiagContains(buf.items, .type_mismatch, "an empty list requires a declared element type");
    }

    // 4b. Negative: unused empty [] inside > 32 switch cases & > 512-statement next: block
    {
        var buf: std.ArrayList(u8) = .empty;

        defer buf.deinit(allocator);

        try buf.appendSlice(allocator,
            \\export type Input = { k: u32 }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return loop({ i: 0, out: [] }, {
            \\        while: s => s.i < 600,
            \\        next: s => {
            \\            switch (in.k) {
            \\
        );

        var k: usize = 0;

        while (k < 35) : (k += 1) {
            try buf.print(allocator, "                case {d}:\n", .{k});

            var idx: usize = 0;

            while (idx < 18) : (idx += 1) {
                try buf.appendSlice(allocator, "                    s.i += 1\n");
            }
        }

        try buf.appendSlice(allocator,
            \\                default:
            \\                    s.i += 1
            \\            }
            \\        },
            \\        return: s => s.out.length
            \\    })
            \\}
        );

        try expectDiagContains(buf.items, .type_mismatch, "an empty list requires a declared element type");
    }
}
