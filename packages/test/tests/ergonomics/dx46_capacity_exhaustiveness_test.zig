const std = @import("std");
const compiler = @import("compiler");
const testing = std.testing;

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

fn expectMissingCapacity(source: []const u8) !void {
    const result = try compileVerified(source);

    defer result.deinit(testing.allocator);

    try testing.expect(result == .diagnostic);
    try testing.expectEqual(.ownership, result.diagnostic.code);

    const msg = result.diagnostic.message;

    if (std.mem.indexOf(u8, msg, "error[ownership-conflict]") == null or
        std.mem.indexOf(u8, msg, "Array.withCapacity") == null or
        std.mem.indexOf(u8, msg, "wrap with explicit copy(") != null)
    {
        std.debug.print("unexpected missing-capacity diagnostic: {s}\n", .{msg});

        return error.TestExpectedMissingCapacity;
    }
}

test "DX-4: non-preallocated lists reject appendAssumeCapacity with MissingCapacity" {
    try expectMissingCapacity(
        \\export type Input = u8
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u8[] = [1, 2]
        \\
        \\    return xs.appendAssumeCapacity(in)
        \\}
    );

    try expectMissingCapacity(
        \\export type Input = u8[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs = copy(in)
        \\
        \\    return xs.appendAssumeCapacity(1)
        \\}
    );

    try expectMissingCapacity(
        \\export type Input = u8
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u8[] = []
        \\
        \\    return xs.appendAssumeCapacity(in)
        \\}
    );

    try expectMissingCapacity(
        \\export type Input = bool
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const xs: u8[] = match {
        \\        in => [],
        \\        _ => []
        \\    }
        \\
        \\    return xs.appendAssumeCapacity(1)
        \\}
    );
}

test "DX-4: guarded lazy-init buffer with Array.withCapacity compiles cleanly" {
    const result = try compileVerified(
        \\export type Input = bool
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = match {
        \\        in => Array.withCapacity(4),
        \\        _ => []
        \\    }
        \\
        \\    return buf.appendAssumeCapacity(1)
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "ownership-conflict") == null);
}

test "DX-4: empty list literal in push loop compiles cleanly without perf-loop-copy" {
    const result = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const initial: u64[] = []
        \\
        \\    return loop({
        \\        i: 0,
        \\        xs: initial
        \\    }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.xs = s.xs.push(s.i).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.xs
        \\    })
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "perf-loop-copy") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "ownership-conflict") == null);
}

test "DX-6(1): Atomic, AlignedSlice, and PageRegion compile cleanly in structs and loops" {
    const result = try compileVerified(
        \\export type Input = {
        \\    counter: Atomic<u64>,
        \\    view: AlignedSlice<u8, 16>,
        \\    page: PageRegion
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const base = in.counter.load(MemoryOrder.Monotonic)
        \\
        \\    return base + in.view.length + in.page.length
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
}

test "DX-9: empty source fallback, source_roots #helper resolution, ReadonlyConstant, and destructured BorrowedInput" {
    var buf: std.Io.Writer.Allocating = .init(testing.allocator);

    defer buf.deinit();

    try compiler.loop_copy.formatConflict(&buf.writer, "pkg/mod.zx", "", .{ .kind = .list_push, .reason = .subsequent_ref, .in_loop = false, .target_name = "xs", .span_start = 42, .span_end = 50, .alias_name = "xs", .alias_span_start = 64 });
    try testing.expect(std.mem.indexOf(u8, buf.written(), "pkg/mod.zx:byte 42:") != null and std.mem.indexOf(u8, buf.written(), "byte offset 64") != null and std.mem.indexOf(u8, buf.written(), ":1:1:") == null and std.mem.indexOf(u8, buf.written(), "line 1") == null);
    const mod_src = "export const header_text: string = \"abc\"\n\nexport type Input = u8[]\n\nexport type Output = u8[]\n\nexport default function (in: Input): Output {\n    return helper(in)\n}\n\nfunction helper(xs: u8[]): u8[] {\n    if (xs.is_empty) {\n        return []\n    }\n\n    return header_text.bytes.concat(xs).value\n}\n";
    var tmp = testing.tmpDir(.{});
    var analyzed = try compiler.project.analyze(testing.allocator, &.{.{ .path = "pkg/mod.zx", .source = mod_src }}, .{ .entry = "pkg/mod.zx" });
    var lib = try compiler.library.link(testing.allocator, &.{.{ .name = ".", .analysis = &analyzed }});

    try tmp.dir.createDirPath(testing.io, "pkg_root");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "pkg_root/mod.zx", .data = mod_src });

    const dir = try tmp.dir.realPathFileAlloc(testing.io, "pkg_root", testing.allocator);

    defer {
        testing.allocator.free(dir);
        lib.deinit();
        analyzed.deinit();
        tmp.cleanup();
    }

    buf.clearRetainingCapacity();

    try testing.expectError(error.OwnershipConflict, compiler.zig.emitLibraryFilesCachedConcurrentWith(testing.allocator, testing.allocator, &lib, null, .{ .ownership_audit_io = testing.io, .source_roots = &.{.{ .prefix = "pkg/", .path = dir }}, .ownership_audit_writer = &buf.writer }));
    try testing.expect(std.mem.indexOf(u8, buf.written(), "mod.zx:16:") != null and std.mem.indexOf(u8, buf.written(), "readonly_constant=1") != null and std.mem.indexOf(u8, buf.written(), "missing_capacity=0") != null and std.mem.indexOf(u8, buf.written(), ":1:1:") == null and std.mem.indexOf(u8, buf.written(), "#helper") == null and std.mem.indexOf(u8, buf.written(), "<State>") == null);

    for ([_]struct { []const u8, compiler.loop_copy.Reason, bool }{
        .{ "export const header_text: string = \"abc\"\n\nexport type Input = u8[]\n\nexport type Output = u8[]\n\nexport default function (in: Input): Output {\n    return header_text.bytes.concat(in).value\n}\n", .readonly_constant, true },
        .{ "export const header_text: string = \"abc\"\n\nexport type Input = u8[]\n\nexport type Output = u8[]\n\nexport default function (in: Input): Output {\n    const b = header_text.bytes\n\n    return b.concat(in).value\n}\n", .readonly_constant, true },
        .{ "export type Input = { xs: u64[] }\n\nexport type Output = [u64[], u64[]]\n\nexport default function (in: Input): Output {\n    const a = in.xs\n    const { xs } = in\n\n    return [a, xs.push(1).value]\n}\n", .borrowed_input, false },
    }) |case| {
        var item = try compiler.project.analyze(testing.allocator, &.{.{ .path = "main.zx", .source = case[0] }}, .{ .entry = "main.zx" });

        defer item.deinit();

        const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(testing.allocator, testing.allocator, item.value.ir, &.{});

        defer compiler.loop_copy.deinitWarnings(testing.allocator, conflicts);

        buf.clearRetainingCapacity();

        try testing.expectEqual(@as(usize, 1), conflicts.len);
        try testing.expectEqual(case[1], conflicts[0].reason);
        try compiler.loop_copy.formatConflict(&buf.writer, "main.zx", case[0], conflicts[0]);
        try testing.expect(std.mem.indexOf(u8, buf.written(), "copy(") != null and (!case[2] or std.mem.indexOf(u8, buf.written(), "<State>") == null));
    }
}

test "DX-18(1): allocate short-circuits required == 0 and Array.concat guards empty RHS without allocating" {
    const result = try compileVerified(
        \\export type Input = {
        \\    a: u8[],
        \\    b: u8[]
        \\}
        \\
        \\export type Output = {
        \\    empty_empty: u8[],
        \\    a_empty: u8[],
        \\    a_b: u8[],
        \\    looped: u8[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const e1: u8[] = []
        \\    const e2: u8[] = []
        \\    const e3: u8[] = []
        \\    const ee = e1.concat(e2).value
        \\    const a1 = copy(in.a)
        \\    const a2 = copy(in.a)
        \\    const ae = a1.concat(e3).value
        \\    const ab = a2.concat(in.b).value
        \\    const init: u8[] = []
        \\
        \\    const looped = loop({
        \\        i: 0,
        \\        acc: init
        \\    }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.acc = s.acc.concat(in.b).value
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\
        \\    return {
        \\        empty_empty: ee,
        \\        a_empty: ae,
        \\        a_b: ab,
        \\        looped
        \\    }
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "ownership-conflict") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "perf-loop-copy") == null);

    const alloc_start = std.mem.indexOf(u8, result.source, "pub fn allocate(") orelse return error.TestUnexpectedResult;
    const alloc_tail = result.source[alloc_start..];
    const alloc_end = std.mem.indexOf(u8, alloc_tail, "\n    }\n") orelse return error.TestUnexpectedResult;
    const alloc_body = alloc_tail[0..alloc_end];
    const req_pos = std.mem.indexOf(u8, alloc_body, "const required = @max(count, minimum);") orelse return error.TestUnexpectedResult;
    const guard_pos = std.mem.indexOf(u8, alloc_body, "if ((required == 0))") orelse return error.TestUnexpectedResult;
    const ret_empty_pos = std.mem.indexOf(u8, alloc_body, "return (&.{ });") orelse return error.TestUnexpectedResult;
    const call_alloc_pos = std.mem.indexOf(u8, alloc_body, "(allocator).alloc(") orelse return error.TestUnexpectedResult;

    try testing.expect(req_pos < guard_pos);
    try testing.expect(guard_pos < ret_empty_pos);
    try testing.expect(ret_empty_pos < call_alloc_pos);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, alloc_body, "@max(count, minimum)"));
    try testing.expect(std.mem.indexOf(u8, alloc_body, "exact or ") == null);

    const exec_start = std.mem.indexOf(u8, result.source, "pub fn executeState(") orelse return error.TestUnexpectedResult;
    const exec_body = result.source[exec_start..];

    try testing.expect(std.mem.count(u8, exec_body, ".view()).len == 0))") >= 4);
    try testing.expect(std.mem.count(u8, exec_body, "reserveExclusive(u8, allocator,") >= 4);
}

test "DX-19(2): allocate guards empty mem.copy and Array.concat moves math.add into else without inner != 0" {
    const result = try compileVerified(
        \\export type Input = {
        \\    a: u8[],
        \\    b: u8[]
        \\}
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const a = copy(in.a)
        \\
        \\    return a.concat(in.b).value
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);

    errdefer std.debug.print("--- DX-19(2) source ---\n{s}\n", .{result.source});

    const alloc_start = std.mem.indexOf(u8, result.source, "pub fn allocate(") orelse return error.TestUnexpectedResult;
    const alloc_tail = result.source[alloc_start..];
    const alloc_end = std.mem.indexOf(u8, alloc_tail, "\n    }\n") orelse return error.TestUnexpectedResult;
    const alloc_body = alloc_tail[0..alloc_end];
    const call_alloc_pos = std.mem.indexOf(u8, alloc_body, "(allocator).alloc(") orelse return error.TestUnexpectedResult;
    const copy_guard_pos = std.mem.indexOf(u8, alloc_body, "if (((items).len != 0))") orelse return error.TestUnexpectedResult;
    const mem_copy_pos = std.mem.indexOf(u8, alloc_body, "(mem).copy(") orelse return error.TestUnexpectedResult;

    try testing.expect(call_alloc_pos < copy_guard_pos);
    try testing.expect(copy_guard_pos < mem_copy_pos);

    const exec_start = std.mem.indexOf(u8, result.source, "pub fn executeState(") orelse return error.TestUnexpectedResult;
    const exec_tail = result.source[exec_start..];
    const exec_end = std.mem.indexOf(u8, exec_tail, "\n}\n") orelse exec_tail.len;
    const exec_body = exec_tail[0..exec_end];
    const empty_guard_pos = std.mem.indexOf(u8, exec_body, ".len == 0))") orelse return error.TestUnexpectedResult;
    const else_pos = std.mem.indexOfPos(u8, exec_body, empty_guard_pos, " else ") orelse return error.TestUnexpectedResult;
    const add_pos = std.mem.indexOf(u8, exec_body, "((std).math).add(usize,") orelse return error.TestUnexpectedResult;

    try testing.expect(add_pos > else_pos);
    try testing.expect(std.mem.indexOf(u8, exec_body[else_pos..], "!= 0") == null);
}
