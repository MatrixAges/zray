const std = @import("std");
const compiler = @import("compiler");
const options = @import("options");
const testing = std.testing;

fn resolveZxcPath(allocator: std.mem.Allocator) ![]u8 {
    if (std.fs.path.isAbsolute(options.zxc_path)) return allocator.dupe(u8, options.zxc_path);

    const cwd = try std.process.currentPathAlloc(testing.io, allocator);

    defer allocator.free(cwd);

    return std.fs.path.resolveAlloc(allocator, &.{ cwd, options.zxc_path });
}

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

    const zxc_bin = try resolveZxcPath(testing.allocator);

    defer testing.allocator.free(zxc_bin);

    const out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ zxc_bin, "check", abs_path },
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

    const zxc_bin = try resolveZxcPath(testing.allocator);

    defer testing.allocator.free(zxc_bin);

    const bad_out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ zxc_bin, "lint", bad_path },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer testing.allocator.free(bad_out.stdout);
    defer testing.allocator.free(bad_out.stderr);

    try testing.expect(bad_out.term != .exited or bad_out.term.exited != 0);

    const bad_combined = if (bad_out.stderr.len > 0) bad_out.stderr else bad_out.stdout;

    try testing.expect(std.mem.indexOf(u8, bad_combined, "parameter name 'in' is reserved") != null);

    const good_out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ zxc_bin, "lint", good_path },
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

    try expectCompilesVerified(
        \\export type Input = { xs: u32[], ys: string[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.xs.is_empty || in.ys.is_empty) {
        \\        return 0
        \\    }
        \\
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.out = s.out.push({ code: in.xs[s.i], label: in.ys[0] }).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.out[0].code + s.out[0].label.length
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

test "DX-21: linear sequential StateUpdate block with 525 statements checks and compiles without stack overflow" {
    const allocator = testing.allocator;
    // (a) Unannotated `out: []` with 525 sequential `s.i += 1` statements.
    var unannotated_src: std.ArrayList(u8) = .empty;

    defer unannotated_src.deinit(allocator);

    try unannotated_src.appendSlice(allocator,
        \\export type Input = { x: u32 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({ i: 0, out: [] }, {
        \\        while: s => s.i < 600,
        \\        next: s => {
        \\
    );

    var idx: usize = 0;

    while (idx < 525) : (idx += 1) {
        try unannotated_src.appendSlice(allocator, "            s.i += 1\n");
    }

    try unannotated_src.appendSlice(allocator,
        \\            s.out = s.out.push(in.x).value
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\}
        \\
    );

    try expectCompilesVerified(unannotated_src.items);

    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "dx21_525.zx", .data = unannotated_src.items });

    const abs_path = try tmp.dir.realPathFileAlloc(testing.io, "dx21_525.zx", allocator);

    defer allocator.free(abs_path);

    const zxc_bin = try resolveZxcPath(allocator);

    defer allocator.free(zxc_bin);

    const out = try std.process.run(allocator, testing.io, .{
        .argv = &.{ zxc_bin, "check", abs_path },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer allocator.free(out.stdout);
    defer allocator.free(out.stderr);

    if (out.term != .exited or out.term.exited != 0) {
        std.debug.print("zxc check failed for dx21_525.zx:\nstdout: {s}\nstderr: {s}\n", .{ out.stdout, out.stderr });

        return error.TestUnexpectedDiagnostic;
    }

    // (b) Explicitly typed list `const empty: u32[] = []` with 525 sequential `s.i += 1` statements.
    var typed_src: std.ArrayList(u8) = .empty;

    defer typed_src.deinit(allocator);

    try typed_src.appendSlice(allocator,
        \\export type Input = { x: u32 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const empty: u32[] = []
        \\
        \\    return loop({ i: 0, out: empty }, {
        \\        while: s => s.i < 600,
        \\        next: s => {
        \\
    );

    idx = 0;

    while (idx < 525) : (idx += 1) {
        try typed_src.appendSlice(allocator, "            s.i += 1\n");
    }

    try typed_src.appendSlice(allocator,
        \\            s.out = s.out.push(in.x).value
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\}
        \\
    );

    try expectCompilesVerified(typed_src.items);

    // (c) Two-loop case exercising `visit_tracked` alongside `visit_levels` and `trace_demand`.
    var two_loop_src: std.ArrayList(u8) = .empty;

    defer two_loop_src.deinit(allocator);

    try two_loop_src.appendSlice(allocator,
        \\export type Input = { x: u32 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const first = loop({ i: 0, out: [] }, {
        \\        while: s => s.i < 500,
        \\        next: s => {
        \\
    );

    idx = 0;

    while (idx < 450) : (idx += 1) {
        try two_loop_src.appendSlice(allocator, "            s.i += 1\n");
    }

    try two_loop_src.appendSlice(allocator,
        \\            s.out = s.out.push(in.x).value
        \\        },
        \\        return: s => s.out.length
        \\    })
        \\
        \\    const second = loop({ j: 0, acc: [] }, {
        \\        while: t => t.j < 3,
        \\        next: t => {
        \\            t.acc = t.acc.push(in.x).value
        \\            t.j += 1
        \\        },
        \\        return: t => t.acc.length
        \\    })
        \\
        \\    return first + second
        \\}
        \\
    );

    try expectCompilesVerified(two_loop_src.items);
}

test "TypeMerge: structural deduplication across forward-referenced types with base_count >= 64" {
    const allocator = testing.allocator;
    const type_count: usize = 72;
    var types_src: std.ArrayList(u8) = .empty;

    defer types_src.deinit(allocator);

    var i: usize = 0;

    while (i < type_count) : (i += 1) {
        try types_src.print(allocator, "export type T{d} = {{ f{d}: u64, v{d}: u32 }}\n\n", .{ i, i, i });
    }

    try types_src.appendSlice(allocator,
        \\export type Outer = { inner: Inner, tag: u32 }
        \\
        \\export type Inner = { payload: u64, flag: bool }
        \\
        \\export type Rec = { val: u32, kids: Rec[] }
        \\
    );

    var import_list: std.ArrayList(u8) = .empty;

    defer import_list.deinit(allocator);

    var field_list: std.ArrayList(u8) = .empty;

    defer field_list.deinit(allocator);

    i = 0;

    while (i < type_count) : (i += 1) {
        if (i != 0) {
            try import_list.appendSlice(allocator, ", ");
            try field_list.appendSlice(allocator, ", ");
        }

        try import_list.print(allocator, "T{d}", .{i});
        try field_list.print(allocator, "t{d}: T{d}", .{ i, i });
    }

    var a_src: std.ArrayList(u8) = .empty;

    defer a_src.deinit(allocator);

    try a_src.print(allocator,
        \\import type {{ Outer, Rec, {s} }} from "./types"
        \\
        \\export type Input = {{ outer: Outer, rec: Rec, {s} }}
        \\
        \\export type Output = Outer
        \\
        \\export default function (in: Input): Output {{
        \\    return in.outer
        \\}}
        \\
    , .{ import_list.items, field_list.items });

    var b_src: std.ArrayList(u8) = .empty;

    defer b_src.deinit(allocator);

    try b_src.print(allocator,
        \\import type {{ Outer, Rec, {s} }} from "./types"
        \\
        \\export type Input = {{ outer: Outer, rec: Rec, {s} }}
        \\
        \\export type Output = Outer
        \\
        \\export default function (in: Input): Output {{
        \\    return {{ inner: in.outer.inner, tag: in.outer.tag + 1 }}
        \\}}
        \\
    , .{ import_list.items, field_list.items });

    const leaf_rx =
        \\<Module>
        \\  <Call fn="./a.zx" in={$in}/>
        \\  <Return value={$ctx.a}/>
        \\</Module>
        \\
    ;

    const main_rx =
        \\<Module>
        \\  <Call module="./leaf.rx" in={$in}/>
        \\  <Call fn="./b.zx" in={$in}/>
        \\  <Return value={$ctx.b}/>
        \\</Module>
        \\
    ;

    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "types.zx", .data = types_src.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zx", .data = a_src.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "b.zx", .data = b_src.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "leaf.rx", .data = leaf_rx });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.rx", .data = main_rx });

    const tmp_path = try tmp.dir.realPathFileAlloc(testing.io, ".", allocator);

    defer allocator.free(tmp_path);

    const zxc_bin = try resolveZxcPath(allocator);

    defer allocator.free(zxc_bin);

    const out = try std.process.run(allocator, testing.io, .{
        .argv = &.{ zxc_bin, "check-rx", "--entry", "main.rx" },
        .cwd = .{ .path = tmp_path },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer allocator.free(out.stdout);
    defer allocator.free(out.stderr);

    if (out.term != .exited or out.term.exited != 0) {
        std.debug.print("zxc check-rx failed for TypeMerge test:\nstdout: {s}\nstderr: {s}\n", .{ out.stdout, out.stderr });

        return error.TestUnexpectedDiagnostic;
    }
}

test "TaggedUnion ownership precision: optional TaggedUnion access does not falsely conflict on sibling readonly field" {
    try expectCompilesVerified(
        \\export enum PendingUnion {
        \\    Empty,
        \\    Chunk(u32[])
        \\}
        \\
        \\export type State = {
        \\    items: u32[]
        \\}
        \\
        \\export type ReadOnly = {
        \\    data: u32[]
        \\}
        \\
        \\export type Input = {
        \\    state: State,
        \\    ro: ReadOnly,
        \\    pending?: PendingUnion
        \\}
        \\
        \\export type Output = {
        \\    items: u32[],
        \\    sum: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const owned_state: State = {
        \\        items: copy(in.state.items)
        \\    }
        \\
        \\    const stepped = applyPending(owned_state, in.ro, in.pending)
        \\    const first: u64 = in.ro.data.is_not_empty ? in.ro.data[0] : 0
        \\
        \\    return {
        \\        items: stepped.items,
        \\        sum: first + stepped.sum
        \\    }
        \\}
        \\
        \\function extractPending(pending: PendingUnion): u32 {
        \\    return match pending {
        \\        PendingUnion.Chunk(xs) => xs.is_not_empty ? xs[0] : 0,
        \\        PendingUnion.Empty => 0
        \\    }
        \\}
        \\
        \\function applyPending(state: State, ro: ReadOnly, pending: PendingUnion?): Output {
        \\    const extra: u32 = pending.is_not_null ? extractPending(pending) : 0
        \\    const next_items = state.items.push(extra).value
        \\    const first: u64 = ro.data.is_not_empty ? ro.data[0] : 0
        \\
        \\    return {
        \\        items: next_items,
        \\        sum: first
        \\    }
        \\}
    );
}

test "DX-23: mutually exclusive if/else reports borrowed_input instead of subsequent_ref" {
    const src =
        \\export type Input = { flag: bool, xs: u64[] }
        \\
        \\export type Output = [u64[], u64[]]
        \\
        \\export default function (in: Input): Output {
        \\    const a = in.xs
        \\
        \\    if (in.flag) {
        \\        return [a, in.xs.push(1).value]
        \\    } else {
        \\        return [a, in.xs]
        \\    }
        \\}
        \\
    ;

    var analyzed = try analyzeSingle(src);

    defer analyzed.deinit();

    try testing.expect(analyzed.value == .ir);

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(testing.allocator, testing.allocator, analyzed.value.ir, &.{});

    defer compiler.loop_copy.deinitWarnings(testing.allocator, conflicts);

    try testing.expectEqual(@as(usize, 1), conflicts.len);
    try testing.expectEqual(compiler.loop_copy.Reason.borrowed_input, conflicts[0].reason);
}

test "ObjDone ConcreteMismatch span points to the mismatched object literal rather than first assignment" {
    const first_zx =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    const make_obj_zx =
        \\export type Input = { count: u64, label: string }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.count
        \\}
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="./first.zx" in={$in} />
        \\
        \\    <Call
        \\        fn="./make_obj.zx"
        \\        in={{
        \\            count: $ctx.first
        \\        }}
        \\    />
        \\
        \\    <Return value={$ctx.make_obj} />
        \\</Module>
        \\
    ;

    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "first.zx", .data = first_zx });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "make_obj.zx", .data = make_obj_zx });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.rx", .data = main_rx });

    const tmp_path = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);

    defer testing.allocator.free(tmp_path);

    const zxc_bin = try resolveZxcPath(testing.allocator);

    defer testing.allocator.free(zxc_bin);

    const out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ zxc_bin, "check", "main.rx" },
        .cwd = .{ .path = tmp_path },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer testing.allocator.free(out.stdout);
    defer testing.allocator.free(out.stderr);

    try testing.expect(out.term != .exited or out.term.exited != 0);

    const combined = if (out.stderr.len > 0) out.stderr else out.stdout;

    const on_obj_line = std.mem.indexOf(u8, combined, "main.rx:8:") != null or
        std.mem.indexOf(u8, combined, "main.rx:9:") != null or
        std.mem.indexOf(u8, combined, "main.rx:10:") != null;

    if (!on_obj_line or
        std.mem.indexOf(u8, combined, "main.rx:1:") != null or
        std.mem.indexOf(u8, combined, "main.rx:4:") != null)
    {
        std.debug.print("unexpected ObjDone diagnostic span:\n{s}\n", .{combined});

        return error.TestExpectedDiagnostic;
    }
}

test "TypeMerge: structural union merges cleanly across module boundary without ConcreteMismatch" {
    const a_zx =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    step: CursorStep<u64, bool>,
        \\    kids: Output[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const c = gen(in)
        \\
        \\    const [_, step] = c.next()
        \\
        \\    return {
        \\        step,
        \\        kids: []
        \\    }
        \\}
        \\
        \\function gen(x: u64): Cursor<u64, bool> {
        \\    yield x
        \\
        \\    return true
        \\}
        \\
    ;

    const b_zx =
        \\export type Input = u64
        \\
        \\export type Output = {
        \\    step: CursorStep<u64, bool>,
        \\    kids: Output[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const c = gen(in)
        \\
        \\    const [_, step] = c.next()
        \\
        \\    return {
        \\        step,
        \\        kids: []
        \\    }
        \\}
        \\
        \\function gen(x: u64): Cursor<u64, bool> {
        \\    yield x + 1
        \\
        \\    return false
        \\}
        \\
    ;

    const consume_zx =
        \\export type Node = {
        \\    step: CursorStep<u64, bool>,
        \\    kids: Node[]
        \\}
        \\
        \\export type Input = Node
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match in.step {
        \\        Yielded(v) => v,
        \\        Done(ok) => ok ? 1 : 0
        \\    }
        \\}
        \\
    ;

    const call_a_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="./a.zx" in={$in} />
        \\    <Call fn="./consume.zx" in={$ctx.a} />
        \\
        \\    <Return value={$ctx.consume} />
        \\</Module>
        \\
    ;

    const call_b_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call fn="./b.zx" in={$in} />
        \\    <Call fn="./consume.zx" in={$ctx.b} />
        \\
        \\    <Return value={$ctx.consume} />
        \\</Module>
        \\
    ;

    const main_rx =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <Call module="./call_a.rx" in={$in} />
        \\    <Call module="./call_b.rx" in={$ctx.call_a} />
        \\
        \\    <Return value={$ctx.call_b} />
        \\</Module>
        \\
    ;

    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zx", .data = a_zx });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "b.zx", .data = b_zx });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "consume.zx", .data = consume_zx });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "call_a.rx", .data = call_a_rx });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "call_b.rx", .data = call_b_rx });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.rx", .data = main_rx });

    const tmp_path = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);

    defer testing.allocator.free(tmp_path);

    const zxc_bin = try resolveZxcPath(testing.allocator);

    defer testing.allocator.free(zxc_bin);

    const out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ zxc_bin, "check", "main.rx" },
        .cwd = .{ .path = tmp_path },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer testing.allocator.free(out.stdout);
    defer testing.allocator.free(out.stderr);

    if (out.term != .exited or out.term.exited != 0) {
        std.debug.print("zxc check failed for structural union TypeMerge test:\nstdout: {s}\nstderr: {s}\n", .{ out.stdout, out.stderr });

        return error.TestUnexpectedDiagnostic;
    }
}

test "DX-22(2) / AR-17: linear StateBlock field updates flatten without O(n * fields) Object chain" {
    const allocator = testing.allocator;
    // 1. 525 sequential `s.i += 1` + `s.out = s.out.push(in.x).value` on a 12-field object
    //    must flatten to just 2 Object IR nodes (initial literal + 1 flushed StateBlock object).
    {
        var src: std.ArrayList(u8) = .empty;

        defer src.deinit(allocator);

        try src.appendSlice(allocator,
            \\export type Input = { x: u32 }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const empty: u32[] = []
            \\
            \\    return loop({
            \\        i: 0,
            \\        f1: 1,
            \\        f2: 2,
            \\        f3: 3,
            \\        f4: 4,
            \\        f5: 5,
            \\        f6: 6,
            \\        f7: 7,
            \\        f8: 8,
            \\        f9: 9,
            \\        f10: 10,
            \\        out: empty
            \\    }, {
            \\        while: s => s.i < 600,
            \\        next: s => {
            \\
        );

        var idx: usize = 0;

        while (idx < 525) : (idx += 1) {
            try src.appendSlice(allocator, "            s.i += 1\n");
        }

        try src.appendSlice(allocator,
            \\            s.out = s.out.push(in.x).value
            \\        },
            \\        return: s => s.out.length + s.f10
            \\    })
            \\}
            \\
        );

        var analyzed = try analyzeSingle(src.items);

        defer analyzed.deinit();

        try testing.expect(analyzed.value == .ir);

        var object_count: usize = 0;

        for (0..analyzed.value.ir.expressions.count()) |i| {
            if (analyzed.value.ir.expressions.at(i).value == .object) {
                object_count += 1;
            }
        }

        try testing.expect(object_count <= 2);
        try expectCompilesVerified(src.items);
    }

    // 2. Multi-field sequential updates, cross-field reads, overwrites, and consecutive
    //    in-place `s.xs = s.xs.push(...).value` flatten into a single Object node.
    {
        const multi_src =
            \\export type Input = { n: u64 }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const empty_a: u64[] = []
            \\    const empty_b: u64[] = []
            \\
            \\    return loop({
            \\        a: 0,
            \\        b: 1,
            \\        c: 2,
            \\        d: 3,
            \\        e: 4,
            \\        f: 5,
            \\        g: 6,
            \\        h: 7,
            \\        xs: empty_a,
            \\        ys: empty_b
            \\    }, {
            \\        while: s => s.a < in.n,
            \\        next: s => {
            \\            s.a += 1
            \\            s.b = s.a + 2
            \\            s.c = s.b * 3
            \\            s.a = s.a + 10
            \\            s.d += s.c
            \\            s.xs = s.xs.push(s.a).value
            \\            s.xs = s.xs.push(s.b).value
            \\            s.ys = s.ys.push(s.d).value
            \\        },
            \\        return: s => s.xs.length + s.ys.length + s.h
            \\    })
            \\}
            \\
        ;

        var analyzed = try analyzeSingle(multi_src);

        defer analyzed.deinit();

        try testing.expect(analyzed.value == .ir);

        var object_count: usize = 0;

        for (0..analyzed.value.ir.expressions.count()) |i| {
            if (analyzed.value.ir.expressions.at(i).value == .object) {
                object_count += 1;
            }
        }

        try testing.expect(object_count <= 2);
        try expectCompilesVerified(multi_src);
    }
    // 3. Soundness flush points: error-throwing RHS before overwrite, whole-object escape,
    //    nested field update, branch/switch, and lambda capture reading updated pending fields.
    {
        const throw_overwrite_src =
            \\export type Input = { limit: u64 }
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return loop({ i: 0, a: 0, b: 0 }, {
            \\        while: s => s.i < 2,
            \\        next: s => {
            \\            s.a = checkLimit(s.i, in.limit)
            \\            s.a = 99
            \\            s.i += 1
            \\        },
            \\        return: s => s.a + s.b
            \\    })
            \\}
            \\
            \\function checkLimit(v: u64, limit: u64): u64 {
            \\    if (v > limit) {
            \\        throw error.LimitExceeded
            \\    }
            \\
            \\    return v + 1
            \\}
            \\
        ;

        var analyzed = try analyzeSingle(throw_overwrite_src);

        defer analyzed.deinit();

        try testing.expect(analyzed.value == .ir);

        var call_count: usize = 0;

        for (0..analyzed.value.ir.expressions.count()) |i| {
            if (analyzed.value.ir.expressions.at(i).value == .call) {
                call_count += 1;
            }
        }

        try testing.expect(call_count >= 1);
        try expectCompilesVerified(throw_overwrite_src);
    }

    try expectCompilesVerified(
        \\export type Input = { items: u64[], limit: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return loop({
        \\        i: 0,
        \\        a: 0,
        \\        b: 0,
        \\        inner: { x: 1, y: 2 }
        \\    }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.a = 10
        \\            const picked = s.pick("a")
        \\            s.b = picked.a + 5
        \\            s.inner.x = s.b + 1
        \\            const mapped = in.items.map(v => v + s.a).value
        \\            if (s.a > 5) {
        \\                s.b += mapped.length
        \\            }
        \\            s.i += 1
        \\        },
        \\        return: s => s.b + s.inner.x
        \\    })
        \\}
        \\
    );

    // 4. Ownership conflict detection preserved across deferred pending field updates.
    {
        const conflict_src =
            \\export type Input = u64
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const empty: u64[] = []
            \\
            \\    return loop({ i: 0, xs: empty }, {
            \\        while: s => s.i < in,
            \\        next: s => {
            \\            s.xs = s.xs.push(1).value
            \\            const alias = s.xs
            \\            s.xs = s.xs.push(2).value
            \\            s.i += alias[0]
            \\        },
            \\        return: s => s.xs.length
            \\    })
            \\}
            \\
        ;

        var analyzed = try analyzeSingle(conflict_src);

        defer analyzed.deinit();

        try testing.expect(analyzed.value == .ir);

        const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(testing.allocator, testing.allocator, analyzed.value.ir, &.{});

        defer compiler.loop_copy.deinitWarnings(testing.allocator, conflicts);

        try testing.expect(conflicts.len >= 1);
    }
}

test "DX-28: exhaustive enum match without fallback emits exhaustive Zig switch" {
    const color =
        \\export enum Color {
        \\    Red,
        \\    Green,
        \\    Blue
        \\}
        \\
        \\
    ;
    const prefix = color ++
        \\export type Input = Color
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match in {
        \\
    ;
    const suffix = "\n    }\n}\n";
    const exhaustive = prefix ++ "        Color.Red => 1, Color.Green => 2, Color.Blue => 3" ++ suffix;
    var analysis = try analyzeSingle(exhaustive);

    defer analysis.deinit();

    try testing.expect(analysis.value == .ir);
    try testing.expect(try compiler.validateIr(testing.allocator, analysis.value.ir) == null);

    const generated = try compileVerified(exhaustive);

    defer generated.deinit(testing.allocator);

    try testing.expect(generated == .source);

    for ([_][]const u8{ "switch (", ".Red =>", ".Green =>", ".Blue =>" }) |fragment| {
        try testing.expect(std.mem.indexOf(u8, generated.source, fragment) != null);
    }

    try testing.expect(std.mem.indexOf(u8, generated.source, "else =>") == null);
    try expectCompilesVerified(prefix ++ "        Color.Red => 1, _ => 2" ++ suffix);

    try expectCompilesVerified(color ++
        \\export type Input = { actual: Color, expected: Color }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match in.actual { in.expected => 1, _ => 2 }
        \\}
    );

    try expectDiagContains(prefix ++ "Color.Red => 1, Color.Green => 2" ++ suffix, .type_mismatch, "non-exhaustive match on enum");
    try expectDiagContains(prefix ++ "Color.Red => 1, Color.Red => 2, Color.Blue => 3" ++ suffix, .type_mismatch, "duplicate enum member pattern in match arm");
    try expectDiagContains(prefix ++ "Color.Red(x) => 1, Color.Green => 2, Color.Blue => 3" ++ suffix, .type_mismatch, "enum member pattern does not take a binding");
    try expectDiagContains("export enum Other { A, B }\n" ++ prefix ++ "Other.A => 1, Color.Green => 2, Color.Blue => 3" ++ suffix, .type_mismatch, "enum member pattern does not match subject enum type");
    try expectDiagContains(prefix ++ "Color.Purple => 1" ++ suffix, .name, "unknown enum member");
    try expectDiagContains(prefix ++ "Red => 1" ++ suffix, .type_mismatch, "match arm on enum must be a member pattern");
}

test "DX-30: std:bytes/scan resolves cleanly and unknown std:* reports clear module diagnostic" {
    const source =
        \\import scan from "std:bytes/scan"
        \\
        \\export type Input = {
        \\    bytes: u8[]
        \\}
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    return scan.buildLineOffsets({
        \\        haystack: in.bytes,
        \\        delimiter: 10
        \\    })
        \\}
    ;

    try expectAnalyzesOk(source);
    try expectCompilesVerified(source);

    const body =
        \\
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return foo(in)
        \\}
    ;

    for ([_][]const u8{
        "import { foo } from \"std:nonexistent\"" ++ body,
        "import foo from \"std:nonexistent\"" ++ body,
    }) |invalid| {
        var result = try analyzeSingle(invalid);

        defer result.deinit();

        try testing.expect(result.value == .diagnostic);

        const issue = result.value.diagnostic;

        try testing.expectEqual(.module, issue.code);
        try testing.expectEqualStrings("unknown or unbundled standard library module", issue.message);
    }
}

test "DX-33: cutoff rejects invalid indices, active cycles and a 129th type" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();
    const packages = options.packages_path;
    var dir = try std.Io.Dir.cwd().openDir(testing.io, packages, .{});

    defer dir.close(testing.io);

    const guard = "compiler/src/rx/analysis/project/mixed/cutoff/hash_path.zx";

    const generated = try compiler.compileProject(alloc, &.{
        .{ .path = "/project/main.zx", .source = try dir.readFileAlloc(testing.io, guard, alloc, .limited(65536)) },
        .{ .path = "/core/const.zx", .source = try dir.readFileAlloc(testing.io, "core/src/const.zx", alloc, .limited(65536)) },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .packages = &.{.{ .specifier = "core/const", .entry = "/core/const.zx" }},
    });

    defer generated.deinit(alloc);

    if (generated == .diagnostic) {
        std.debug.print("cutoff path compilation failed: {s}\n", .{generated.diagnostic.message});

        return error.TestUnexpectedDiagnostic;
    }

    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "path.zig", .data = generated.source });

    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "check.zig",
        .data =
        \\const std = @import("std");
        \\const enter = @import("path.zig").executeIn;
        \\
        \\pub fn main() !void {
        \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        \\    defer arena.deinit();
        \\
        \\    const alloc = arena.allocator();
        \\    var path: []const u32 = &.{};
        \\
        \\    try std.testing.expectError(error.InvalidCutoffType, enter(alloc, .{ .count = 1, .tid = 1, .path = path }));
        \\
        \\    for (0..128) |id| {
        \\        path = try enter(alloc, .{ .count = 129, .tid = @intCast(id), .path = path });
        \\    }
        \\
        \\    try std.testing.expectError(error.InvalidCutoffType, enter(alloc, .{ .count = 129, .tid = 0, .path = path[0..2] }));
        \\    try std.testing.expectError(error.InvalidCutoffType, enter(alloc, .{ .count = 129, .tid = 128, .path = path }));
        \\}
        ,
    });

    const runner = try tmp.dir.realPathFileAlloc(testing.io, "check.zig", alloc);

    const result = try std.process.run(alloc, testing.io, .{
        .argv = &.{ "zig", "run", "-OReleaseSmall", "-fllvm", runner },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    if (result.term != .exited or result.term.exited != 0) {
        std.debug.print("{s}\n", .{result.stderr});

        return error.TestUnexpectedResult;
    }
}

test "DX-33: verification reports the call depth limit for an acyclic chain" {
    var source: std.ArrayList(u8) = .empty;

    defer source.deinit(testing.allocator);

    try source.appendSlice(testing.allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output ensures(out == in) {
        \\    return step0(in)
        \\}
        \\
    );

    for (0..128) |id| {
        try source.print(testing.allocator, "\nfunction step{d}(x: u64): u64 {{\n    return step{d}(x)\n}}\n", .{ id, id + 1 });
    }

    try source.appendSlice(testing.allocator, "\nfunction step128(x: u64): u64 {\n    return x\n}\n");

    var analyzed = try analyzeSingle(source.items);

    defer analyzed.deinit();

    try testing.expect(analyzed.value == .ir);

    var generated = try compiler.verification.generate(testing.allocator, analyzed.value.ir);

    defer generated.deinit();

    try testing.expect(generated.value == .diagnostic);
    try testing.expectEqual(.unsupported, generated.value.diagnostic.code);
    try testing.expectEqualStrings("verification call depth exceeds 128", generated.value.diagnostic.message);
}

fn analyzeDx35(main: []const u8) !compiler.AnalysisResult {
    return compiler.project.analyze(testing.allocator, &.{
        .{ .path = "json.zx", .source =
        \\export enum JsonValue { Null, Num(u64) }
        \\
        \\export enum Color { Red, Blue }
        },
        .{ .path = "main.zx", .source = main },
    }, .{ .entry = "main.zx", .root_dir = "/project" });
}

fn expectDx35Ok(main: []const u8) !void {
    var result = try analyzeDx35(main);

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("{s}\n{s}\n", .{ main, result.value.diagnostic.message });

        return error.TestUnexpectedDiagnostic;
    }

    try testing.expect(result.value == .ir);
}

fn expectDx35Rejected(main: []const u8, comptime name: []const u8) !void {
    var result = try analyzeDx35(main);

    defer result.deinit();
    errdefer std.debug.print("{s}\n", .{main});

    try testing.expect(result.value == .diagnostic);

    const issue = result.value.diagnostic;
    const message = "'" ++ name ++ "' was imported with 'import type' and cannot be used as a value; remove 'type' from the import";

    try testing.expectEqual(.module, issue.code);
    try testing.expect(std.mem.indexOf(u8, issue.message, message) != null);
}

test "DX-35: a value import supplies the type, constructors and match patterns" {
    try expectDx35Ok(
        \\import { JsonValue } from "./json"
        \\
        \\export type Input = JsonValue
        \\
        \\export type Output = JsonValue
        \\
        \\export default function (in: Input): Output {
        \\    return match in {
        \\        JsonValue.Null => JsonValue.Num(1),
        \\        JsonValue.Num(n) => JsonValue.Null
        \\    }
        \\}
    );
}

test "DX-35: type-only imports are valid in aliases and annotations" {
    try expectDx35Ok(
        \\import type { JsonValue } from "./json"
        \\
        \\export type Input = JsonValue
        \\
        \\export type Output = JsonValue
        \\
        \\export default function (in: Input): Output {
        \\    const value: JsonValue = in
        \\
        \\    return identity(value)
        \\}
        \\
        \\function identity(x: JsonValue): JsonValue {
        \\    return x
        \\}
    );
}

test "DX-35: a type-only alias does not share the original name's value binding" {
    const imports =
        \\import { JsonValue } from "./json"
        \\
        \\import type { JsonValue as JV } from "./json"
        \\
        \\export type Input = void
        \\
        \\export type Output = JV
        \\
    ;

    try expectDx35Ok(imports ++ "\nexport default function (in: Input): Output { return JsonValue.Null }\n");
    try expectDx35Rejected(imports ++ "\nexport default function (in: Input): Output { return JV.Null }\n", "JV");
}

test "DX-35: type-only union imports reject unit values, payload constructors and patterns" {
    const imports = "import type { JsonValue as JV } from \"./json\"\n\n";
    const constructor = imports ++ "export type Input = void\n\nexport type Output = JV\n\n";

    try expectDx35Rejected(constructor ++ "export default function (in: Input): Output { return JV.Null }\n", "JV");
    try expectDx35Rejected(constructor ++ "export default function (in: Input): Output { return JV.Num(1) }\n", "JV");

    try expectDx35Rejected(imports ++
        \\export type Input = JV
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return match in {
        \\        JV.Null => 0,
        \\        JV.Num(n) => n
        \\    }
        \\}
    , "JV");
}

test "DX-35: enum values, switch cases, count and exported constants require a value import" {
    const cases = [_][]const u8{
        \\export type Input = void
        \\
        \\export type Output = Color
        \\
        \\export default function (in: Input): Output { return Color.Red }
        ,
        \\export type Input = Color
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    switch (in) {
        \\        case Color.Red: return 1
        \\        case Color.Blue: return 2
        \\    }
        \\}
        ,
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output { return Color.count }
        ,
        \\export const DEFAULT: Color = Color.Red
        \\
        \\export type Input = void
        \\
        \\export type Output = Color
        \\
        \\export default function (in: Input): Output { return DEFAULT }
        ,
    };

    inline for (cases) |body| {
        try expectDx35Ok("import { Color } from \"./json\"\n\n" ++ body);
        try expectDx35Rejected("import type { Color } from \"./json\"\n\n" ++ body, "Color");
    }
}

test "DX-35: Clock.capability retains the capability diagnostic" {
    var result = try compiler.project.analyze(testing.allocator, &.{
        .{ .path = "now.zx", .source =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output { return 1 }
        },
        .{ .path = "cap.zx", .source =
        \\import now from "./now"
        \\
        \\export capability Clock { now }
        },
        .{ .path = "main.zx", .source =
        \\import type { Clock } from "./cap"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const clock = Clock.capability
        \\
        \\    return clock.now()
        \\}
        },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try testing.expect(result.value == .diagnostic);
    try testing.expectEqual(.capability, result.value.diagnostic.code);
}

test "DX-38(3): direct ZX call to stateful helper emits boundary diagnostic with pure helper guidance" {
    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "pkg.yaml",
        .data =
        \\name: dx38_state_boundary
        \\version: 1.0.0
        \\entry: main.rx
        \\
        ,
    });

    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "counter.state.zx",
        .data =
        \\import { createState } from "std:state"
        \\
        \\export type Counter = { value: u64 }
        \\
        \\export const counter = createState<Counter>({
        \\    name: "counter",
        \\    initialState: { value: 0 },
        \\    reducers: {}
        \\})
        \\
        ,
    });

    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "helper.zx",
        .data =
        \\import { useState } from "std:state"
        \\
        \\import { counter } from "./counter.state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const [st, set_st] = useState(counter)
        \\
        \\    set_st({ value: st.value + in })
        \\
        \\    return st.value
        \\}
        \\
        ,
    });

    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "main.zx",
        .data =
        \\import helper from "./helper"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return helper(in)
        \\}
        \\
        ,
    });

    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "main.rx",
        .data =
        \\<Module>
        \\    <Args in={u64} out={u64} />
        \\
        \\    <State from="./counter.state" as="counter" />
        \\
        \\    <Call fn="main" in={$in} />
        \\
        \\    <Return value={$ctx.main} />
        \\</Module>
        \\
        ,
    });

    const abs_rx = try tmp.dir.realPathFileAlloc(testing.io, "main.rx", testing.allocator);

    defer testing.allocator.free(abs_rx);

    const abs_pkg = try tmp.dir.realPathFileAlloc(testing.io, "pkg.yaml", testing.allocator);

    defer testing.allocator.free(abs_pkg);

    const zxc_bin = try resolveZxcPath(testing.allocator);

    defer testing.allocator.free(zxc_bin);

    const out = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ zxc_bin, "check", abs_rx, "--project", abs_pkg },
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });

    defer testing.allocator.free(out.stdout);
    defer testing.allocator.free(out.stderr);

    try testing.expect(out.term != .exited or out.term.exited != 0);

    const combined = if (out.stderr.len > 0) out.stderr else out.stdout;

    if (std.mem.indexOf(u8, combined, "State functions require an explicitly authorized orchestration Call") == null or
        std.mem.indexOf(u8, combined, "pure helper functions") == null or
        std.mem.indexOf(u8, combined, "useState(state)") == null)
    {
        std.debug.print("unexpected CLI diagnostic output:\n{s}\n", .{combined});

        return error.TestExpectedCapabilityDiagnostic;
    }
}
