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
