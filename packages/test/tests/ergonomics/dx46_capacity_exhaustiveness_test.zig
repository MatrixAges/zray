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

fn expectLoopCopies(source: []const u8, expected: usize) !void {
    const allocator = testing.allocator;
    var analysis = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try testing.expect(analysis.value == .ir);

    const warnings = try compiler.loop_copy.analyze(allocator, allocator, analysis.value.ir, &.{});

    defer compiler.loop_copy.deinitWarnings(allocator, warnings);

    try testing.expectEqual(expected, warnings.len);

    for (warnings) |warning| {
        try testing.expectEqual(.list_push, warning.kind);

        var text: std.Io.Writer.Allocating = .init(allocator);

        defer text.deinit();

        try compiler.loop_copy.formatWarning(&text.writer, "main.zx", source, warning);
        try testing.expect(std.mem.indexOf(u8, text.written(), "warning[perf-loop-copy]") != null);
    }
}

fn compileClean(source: []const u8) !compiler.Result {
    const result = try compileVerified(source);

    if (result == .diagnostic) {
        defer result.deinit(testing.allocator);
        std.debug.print("unexpected diagnostic ({s}): {s}\n", .{ @tagName(result.diagnostic.code), result.diagnostic.message });

        return error.UnexpectedDiagnostic;
    }

    return result;
}

test "DX-4: guarded lazy-init buffer with Array.withCapacity compiles cleanly" {
    const result = try compileClean(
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
}

test "DX-4: empty list literal in push loop compiles cleanly without perf-loop-copy" {
    const source =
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
    ;

    try expectLoopCopies(source, 0);

    const result = try compileClean(source);

    defer result.deinit(testing.allocator);
}

test "DX-4: retaining the pre-push snapshot reports perf-loop-copy" {
    try expectLoopCopies(
        \\export type Input = u64
        \\
        \\export type Output = { xs: u64[], snap: u64[] }
        \\
        \\export default function (in: Input): Output {
        \\    const initial: u64[] = []
        \\
        \\    return loop({ i: 0, xs: initial, snap: initial }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            const snap = s.xs
        \\            s.xs = s.xs.push(s.i).value
        \\            s.snap = snap
        \\            s.i += 1
        \\        },
        \\        return: s => ({ xs: s.xs, snap: s.snap })
        \\    })
        \\}
    , 1);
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

    for ([_]struct { []const u8, compiler.loop_copy.Reason }{
        .{ "export const header_text: string = \"abc\"\n\nexport type Input = u8[]\n\nexport type Output = u8[]\n\nexport default function (in: Input): Output {\n    return header_text.bytes.concat(in).value\n}\n", .readonly_constant },
        .{ "export const header_text: string = \"abc\"\n\nexport type Input = u8[]\n\nexport type Output = u8[]\n\nexport default function (in: Input): Output {\n    const b = header_text.bytes\n\n    return b.concat(in).value\n}\n", .readonly_constant },
        .{ "export type Input = { xs: u64[] }\n\nexport type Output = [u64[], u64[]]\n\nexport default function (in: Input): Output {\n    const a = in.xs\n    const { xs } = in\n\n    return [a, xs.push(1).value]\n}\n", .borrowed_input },
    }) |case| {
        var item = try compiler.project.analyze(testing.allocator, &.{.{ .path = "main.zx", .source = case[0] }}, .{ .entry = "main.zx" });

        defer item.deinit();

        const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(testing.allocator, testing.allocator, item.value.ir, &.{});

        defer compiler.loop_copy.deinitWarnings(testing.allocator, conflicts);

        buf.clearRetainingCapacity();

        try testing.expectEqual(@as(usize, 1), conflicts.len);
        try testing.expectEqual(case[1], conflicts[0].reason);
        try compiler.loop_copy.formatConflict(&buf.writer, "main.zx", case[0], conflicts[0]);
        try testing.expect(std.mem.indexOf(u8, buf.written(), "copy(") != null and std.mem.indexOf(u8, buf.written(), "<State>") == null);
    }
}

test "DX-18(1): allocate short-circuits required == 0 and Array.concat guards empty RHS without allocating" {
    const source =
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
    ;

    try expectLoopCopies(source, 0);

    const result = try compileClean(source);

    defer result.deinit(testing.allocator);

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

test "ownership diagnostics give a specific remedy for each conflict" {
    const copy = compiler.loop_copy;
    const push = "main.zx:2:2: error[ownership-conflict]: list.push on 'xs' cannot consume exclusively because ";
    const call = "main.zx:2:2: error[ownership-conflict]: mutating call on 'xs' cannot consume exclusively because ";

    const Case = struct {
        reason: copy.Reason,
        kind: copy.Kind = .list_push,
        alias: ?[]const u8 = null,
        expected: []const u8,
    };

    const cases = [_]Case{
        .{ .reason = .subsequent_ref, .alias = "view", .expected = push ++ "'view' is still live at line 3; reorder reads so 'view' is not used after line 2, or wrap with explicit copy(xs)\n" },
        .{ .reason = .loop_capture, .expected = push ++ "'xs' is captured from outside the enclosing loop at line 3; thread 'xs' through loop state or wrap with explicit copy(xs)\n" },
        .{ .reason = .alias_binding, .alias = "view", .expected = push ++ "'view' at line 3 aliases it across line 2; remove the alias or wrap with explicit copy(xs)\n" },
        .{ .reason = .borrowed_input, .kind = .mutating_call, .alias = "change", .expected = call ++ "'xs' is a read-only borrow from input (mutated inside 'change'); wrap with explicit copy(xs) to create an owned mutable copy\n" },
        .{ .reason = .borrowed_input, .kind = .mutating_call, .expected = call ++ "'xs' is a read-only borrow from input; wrap with explicit copy(xs) to create an owned mutable copy\n" },
        .{ .reason = .missing_capacity, .expected = push ++ "'xs' was not pre-allocated with Array.withCapacity(n) or Array.filled(n, value); pre-allocate it before calling list.push\n" },
        .{ .reason = .readonly_constant, .expected = push ++ "'xs' references read-only constant or literal storage; wrap with explicit copy(xs) to create an owned mutable copy\n" },
        .{ .reason = .shared_storage, .expected = push ++ "its storage is shared across uses; remove the conflicting reference, wrap with explicit copy(xs), or move cross-call shared state to <State>\n" },
    };

    const source = "abc\ndef\nghi";
    const offsets = try copy.buildLineOffsets(testing.allocator, source);

    defer testing.allocator.free(offsets);

    try testing.expectEqualSlices(u32, &.{ 3, 7 }, offsets);

    var buf: std.Io.Writer.Allocating = .init(testing.allocator);

    defer buf.deinit();

    for (cases) |case| {
        const warning: copy.Warning = .{ .kind = case.kind, .reason = case.reason, .target_name = "xs", .span_start = 5, .span_end = 6, .alias_name = case.alias, .alias_span_start = 8 };

        buf.clearRetainingCapacity();

        try copy.formatConflictWithLines(&buf.writer, "main.zx", source, warning, offsets);
        try testing.expectEqualStrings(case.expected, buf.written());

        buf.clearRetainingCapacity();

        try copy.formatConflict(&buf.writer, "main.zx", source, warning);
        try testing.expectEqualStrings(case.expected, buf.written());
    }
}

test "ownership locations count bytes before the position and clamp both spans at EOF" {
    const copy = compiler.loop_copy;
    var buf: std.Io.Writer.Allocating = .init(testing.allocator);

    defer buf.deinit();

    for ([_]struct { []const u8, u64, []const u8, []const u8 }{
        .{ "abc\ndef", 0, "1:1", "2" },
        .{ "abc\ndef", 3, "1:4", "2" },
        .{ "abc\ndef", 4, "2:1", "2" },
        .{ "abc\ndef", 99, "2:4", "2" },
        .{ "abc", 99, "1:4", "1" },
        .{ "é\n\n", 2, "1:3", "3" },
        .{ "é\n\n", 99, "3:1", "3" },
    }) |case| {
        const offsets = try copy.buildLineOffsets(testing.allocator, case[0]);

        defer testing.allocator.free(offsets);

        buf.clearRetainingCapacity();

        try copy.formatConflictWithLines(&buf.writer, "main.zx", case[0], .{ .kind = .list_push, .reason = .subsequent_ref, .target_name = "xs", .span_start = case[1], .span_end = case[1], .alias_span_start = 99 }, offsets);

        var scratch: [64]u8 = undefined;
        const prefix = try std.fmt.bufPrint(&scratch, "main.zx:{s}: ", .{case[2]});

        try testing.expect(std.mem.startsWith(u8, buf.written(), prefix));

        const witness = try std.fmt.bufPrint(&scratch, "still live at line {s};", .{case[3]});

        try testing.expect(std.mem.indexOf(u8, buf.written(), witness) != null);
    }
}

fn expectSnapshotConflict(source: []const u8, shared: bool) !void {
    const result = try compileVerified(source);

    defer result.deinit(testing.allocator);

    if (!shared) {
        try testing.expect(result == .source);

        return;
    }

    try testing.expect(result == .diagnostic);
    try testing.expectEqual(.ownership, result.diagnostic.code);
    try testing.expect(std.mem.indexOf(u8, result.diagnostic.message, "error[ownership-conflict]") != null);
}

test "updates detach on write when a helper returns a list and a snapshot" {
    const prefix =
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8)
        \\    const xs = buf.appendSliceAssumeCapacity([1, 2, 3])
        \\    const res = pair(xs)
    ;

    const suffix =
        \\
        \\    return updated[0] + updated.length + res.b[0][0]
        \\}
        \\
        \\function pair(xs: u64[]): { a: u64[], b: u64[][] } {
    ;

    const shared = "\n    return { a: xs, b: [xs] }\n}\n";
    const append = "\n    const updated = res.a.appendAssumeCapacity(4)\n";

    try expectSnapshotConflict(prefix ++ append ++ suffix ++ shared, true);

    const alias = "\n    const alias = res.a\n    const updated = res.a.with(0, 99)\n";

    const read_alias =
        \\
        \\    return updated[0] + alias[0] + res.b[0][0]
        \\}
        \\
        \\function pair(xs: u64[]): { a: u64[], b: u64[][] } {
    ;

    try expectSnapshotConflict(prefix ++ alias ++ read_alias ++ shared, true);

    const deep =
        \\
        \\    const x1 = xs
        \\    const x2 = x1
        \\    const x3 = x2
        \\    const x4 = x3
        \\    const x5 = x4
        \\    const x6 = x5
        \\    const x7 = x6
        \\    const x8 = x7
        \\    const x9 = x8
        \\    const x10 = x9
        \\    const x11 = x10
        \\    const x12 = x11
        \\    const x13 = x12
        \\    const x14 = x13
        \\    const x15 = x14
        \\    const x16 = x15
        \\    const x17 = x16
        \\    const x18 = x17
        \\    const x19 = x18
        \\    const x20 = x19
        \\
        \\    return { a: x20, b: [x20] }
        \\}
        \\
    ;

    try expectSnapshotConflict(prefix ++ append ++ suffix ++ deep, true);

    const diamond = comptime blk: {
        @setEvalBranchQuota(100_000);

        var body: []const u8 = "\n    const x0 = xs\n";

        for (1..21) |i| {
            body = body ++ std.fmt.comptimePrint("    const x{d} = xs.length > {d} ? x{d} : x{d}\n", .{ i, i, i - 1, i - 1 });
        }

        break :blk body ++ "\n    return { a: x20, b: [x20] }\n}\n";
    };

    try expectSnapshotConflict(prefix ++ append ++ suffix ++ diamond, true);
    try expectSnapshotConflict(prefix ++ "\n    const updated = res.a.with(0, 99)\n" ++ suffix ++ diamond, false);

    inline for (.{
        "    const updated = res.a.with(0, 99)\n",
        "    const updated = res.a.push(4).value\n",
    }) |update| {
        const caller = prefix ++ "\n" ++ update ++ suffix ++ "\n";

        try expectSnapshotConflict(caller ++ "    return { a: xs, b: [xs] }\n}\n", false);
        try expectSnapshotConflict(caller ++ "    return { a: xs, b: [copy(xs)] }\n}\n", false);

        try expectSnapshotConflict(caller ++
            \\    return match {
            \\        xs.is_empty => { a: xs, b: [copy(xs)] },
            \\        _ => { a: copy(xs), b: [xs] }
            \\    }
            \\}
            \\
        , false);
    }
}

test "a loop carries the return alias of a saved state into the next update" {
    const prefix =
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export type Snapshot = { xs: u64[], other: u64[] }
        \\
        \\export type Work = { state: Snapshot, frames: { snap: Snapshot[] }[] }
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8)
        \\    const xs = buf.appendSliceAssumeCapacity([1, 2, 3])
        \\    const work: Work = { state: { xs, other: [5] }, frames: [] }
        \\
        \\    return loop({ i: 0, w: work }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            if (s.i.is_zero) {
    ;

    const suffix =
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => {
        \\            const old = s.w.frames[0].snap[0].xs
        \\
        \\            const preserved = old[0] == 1 && old[1] == 2 && old[2] == 3
        \\
        \\            return
    ;

    const ending =
        \\ && old.length == 3 && preserved
        \\        }
        \\    })
        \\}
        \\
        \\function enter(w: Work): Work {
    ;

    const outer =
        \\
        \\function outer(w: Work): Work {
        \\    return enter(w)
        \\}
        \\
    ;

    const result = "\n\n    return { ...w, frames: w.frames.push(frame).value }\n}\n";

    inline for (.{
        .{ "with(0, 99)", "s.w.state.xs[0] == 99" },
        .{ "push(4).value", "s.w.state.xs[3] == 4" },
    }) |update| {
        const step = "\n            } else {\n                s.w.state.xs = s.w.state.xs." ++ update[0] ++ "\n";
        const direct = prefix ++ "\n                s.w = enter(s.w)" ++ step ++ suffix ++ " " ++ update[1] ++ ending;
        const wrapped = prefix ++ "\n                s.w = outer(s.w)" ++ step ++ suffix ++ " " ++ update[1] ++ ending;

        try expectSnapshotConflict(direct ++ "\n    const frame = { snap: [w.state] }" ++ result, false);
        try expectSnapshotConflict(direct ++ "\n    const frame = { snap: [copy(w.state)] }" ++ result, false);
        try expectSnapshotConflict(wrapped ++ "\n    const frame = { snap: [w.state] }" ++ result ++ outer, false);
    }
}

test "a zero-argument constructor returns a list shared with its snapshot" {
    const source =
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const res = make()
        \\    const replaced = res.a.with(0, 99)
        \\    const updated = replaced.push(4).value
        \\    const old = res.b[0]
        \\    const preserved = old.length == 3 && old[0] == 1
        \\
        \\    return updated[0] == 99 && updated[3] == 4 && preserved
        \\}
        \\
        \\function make(): { a: u64[], b: u64[][] } {
        \\    const w: u64[] = Array.withCapacity(8)
        \\    const xs = w.appendSliceAssumeCapacity([1, 2, 3])
        \\
        \\    return { a: xs, b: [xs] }
        \\}
        \\
    ;

    try expectSnapshotConflict(source, false);
}

test "saving and resetting state keeps the active list exclusive across loop iterations" {
    const source =
        \\export type Input = void
        \\
        \\export type Output = bool
        \\
        \\export type Snapshot = { xs: u64[], other: u64[] }
        \\
        \\export type Work = { state: Snapshot, frames: { snap: Snapshot[] }[] }
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8)
        \\    const xs = buf.appendSliceAssumeCapacity([1, 2, 3])
        \\    const work: Work = { state: { xs, other: [5] }, frames: [] }
        \\
        \\    return loop({ i: 0, w: work }, {
        \\        while: s => s.i < 2,
        \\        next: s => {
        \\            s.w = maybeSave(s.w, s.i.is_zero)
        \\            s.w.state.xs = s.w.state.xs.push(99).value
        \\            s.i += 1
        \\        },
        \\        return: s => {
        \\            const old = s.w.frames[0].snap[0].xs
        \\
        \\            return old[0] == 1 && s.w.state.xs.length == 2 && s.w.state.xs[1] == 99
        \\        }
        \\    })
        \\}
        \\
        \\function maybeSave(w: Work, save: bool): Work {
        \\    if (save) {
        \\        const frame = { snap: [w.state] }
        \\
        \\        return {
        \\            state: { xs: [], other: [] },
        \\            frames: w.frames.push(frame).value
        \\        }
        \\    }
        \\
        \\    return w
        \\}
        \\
    ;

    try expectSnapshotConflict(source, false);
}

test "deep empty diamonds cannot supply append capacity" {
    const source = comptime blk: {
        @setEvalBranchQuota(300_000);

        var body: []const u8 =
            \\export type Input = bool
            \\
            \\export type Output = u8[]
            \\
            \\export default function (in: Input): Output {
            \\    const x0: u8[] = []
            \\
        ;

        for (1..49) |i| {
            body = body ++ std.fmt.comptimePrint("    const x{d} = in ? x{d} : x{d}\n", .{ i, i - 1, i - 1 });
        }

        break :blk body ++ "\n    return x48.appendAssumeCapacity(1)\n}\n";
    };

    try expectMissingCapacity(source);
}

test "deep slice aliases keep the original storage live across an append" {
    const prefix =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(8)
        \\    const xs = buf.appendAssumeCapacity(in)
        \\    const saved = xs
    ;

    const suffix =
        \\
        \\    const updated = xs.appendAssumeCapacity(2)
        \\
        \\    return saved[0] + updated[1]
        \\}
    ;

    const slices = comptime blk: {
        var path: []const u8 = "";

        for (0..65) |_| path = path ++ ".slice(0, 1)";

        break :blk path;
    };

    const result = try compileVerified(prefix ++ slices ++ suffix);

    defer result.deinit(testing.allocator);

    try testing.expect(result == .diagnostic);
    try testing.expectEqual(.ownership, result.diagnostic.code);
    try testing.expect(std.mem.indexOf(u8, result.diagnostic.message, "'saved' is still live") != null);
}

test "line offsets own one exact allocation and cached views share arena storage" {
    const copy = compiler.loop_copy;

    const source = comptime blk: {
        var text: []const u8 = "";

        for (0..64) |_| text = text ++ "abc\n";

        break :blk text ++ "tail";
    };

    var tracked = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 1 });
    const offsets = try copy.buildLineOffsets(tracked.allocator(), source);

    defer tracked.allocator().free(offsets);

    try testing.expectEqual(1, tracked.allocations);
    try testing.expectEqual(64 * @sizeOf(u32), tracked.allocated_bytes);
    try testing.expectEqual(64, offsets.len);

    for (offsets, 0..) |offset, i| {
        try testing.expectEqual(i * 4 + 3, offset);
    }

    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    var cache: copy.LineCache = .empty;
    const first = try copy.cachedLines(&cache, arena.allocator(), "main.zx", source);
    const again = try copy.cachedLines(&cache, arena.allocator(), "main.zx", source);

    try testing.expectEqualSlices(u32, offsets, first);
    try testing.expect(first.ptr == again.ptr);
}

test "line offset failures leave no cache entry" {
    const copy = compiler.loop_copy;
    var cache: copy.LineCache = .empty;
    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });

    try testing.expectError(error.OutOfMemory, copy.buildLineOffsets(failing.allocator(), "a\n"));
    try testing.expectError(error.OutOfMemory, copy.cachedLines(&cache, failing.allocator(), "a", "a\n"));
    try testing.expectEqual(0, cache.count());

    if (@bitSizeOf(usize) > 32) {
        const dummy = [_]u8{0};
        const bytes: [*]const u8 = &dummy;
        const oversized: []const u8 = bytes[0 .. @as(usize, std.math.maxInt(u32)) + 1];

        try testing.expectError(error.SourceTooLarge, copy.buildLineOffsets(failing.allocator(), oversized));
        try testing.expectError(error.SourceTooLarge, copy.cachedLines(&cache, failing.allocator(), "a", oversized));
        try testing.expectEqual(0, cache.count());
    }
}
