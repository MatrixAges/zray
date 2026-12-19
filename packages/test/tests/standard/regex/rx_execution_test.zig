const std = @import("std");
const pipeline_rx = @import("pipeline_rx");
const zsimd = @import("zsimd");
const allocation_testing = @import("allocation_testing");
const regex = zsimd.regex;
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) raw.* else raw;
}

const PipelineOutput = blk: {
    const ret = @typeInfo(@TypeOf(pipeline_rx.execute)).@"fn".return_type.?;
    const payload = @typeInfo(ret).error_union.payload;

    break :blk if (@typeInfo(payload) == .pointer) @typeInfo(payload).pointer.child else payload;
};

fn runRx(
    arena: *Arena,
    mode: []const u8,
    pattern: []const u8,
    patterns: []const []const u8,
    text: []const u8,
    flags_mask: u8,
) !PipelineOutput {
    const raw = try pipeline_rx.execute(arena, .{
        .mode = mode,
        .pattern = pattern,
        .patterns = patterns,
        .text = text,
        .flags_mask = flags_mask,
    });

    return unwrapResult(raw);
}

fn toZsimdFlags(flags_mask: u8) regex.Flags {
    return .{
        .case_insensitive = (flags_mask & 1) != 0,
        .multiline = (flags_mask & 2) != 0,
        .dot_all = (flags_mask & 4) != 0,
    };
}

fn assertSinglePipelineParity(
    allocator: std.mem.Allocator,
    arena: *Arena,
    pattern: []const u8,
    flags_mask: u8,
    text: []const u8,
) !void {
    var z_re = try regex.Regex.compile(allocator, pattern, toZsimdFlags(flags_mask));

    defer z_re.deinit();

    _ = arena.reset(.retain_capacity);

    const out = try runRx(arena, "single_pipeline", pattern, &.{}, text, flags_mask);
    const z_matched = z_re.isMatch(text);
    const z_count: u64 = @intCast(z_re.countMatches(text));
    const z_first = z_re.find(text);

    try testing.expectEqual(z_matched, out.matched);
    try testing.expectEqual(z_count, out.count);

    if (z_first) |m| {
        try testing.expectEqual(@as(u64, m.start), out.first_start);
        try testing.expectEqual(@as(u64, m.end), out.first_end);
    }
}

fn assertSetPipelineParity(
    allocator: std.mem.Allocator,
    arena: *Arena,
    patterns: []const []const u8,
    flags_mask: u8,
    text: []const u8,
) !void {
    var z_set = try regex.RegexSet.compile(allocator, patterns, toZsimdFlags(flags_mask));

    defer z_set.deinit();

    const hits = try allocator.alloc(regex.SetMatch, (text.len + 1) * patterns.len + 64);

    defer allocator.free(hits);

    const z_n = z_set.scanBlock(text, hits);
    _ = arena.reset(.retain_capacity);

    const out = try runRx(arena, "set_pipeline", "", patterns, text, flags_mask);

    try testing.expectEqual(z_set.isMatchAny(text), out.matched);
    try testing.expectEqual(@as(u64, z_n), out.count);

    if (z_n > 0) {
        try testing.expectEqual(@as(u64, hits[0].end), out.first_end);
    }
}

test "std:regex RX single_pipeline parity across literals, classes, flags, anchors, and anti-ReDoS" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const cases = [_]struct {
        pat: []const u8,
        flags: u8,
        text: []const u8,
    }{
        .{ .pat = "HTTP/1.1 503", .flags = 0, .text = "ok HTTP/1.1 200; fail HTTP/1.1 503; retry HTTP/1.1 503" },
        .{ .pat = "NONEXISTENT", .flags = 0, .text = "normal traffic payload" },
        .{ .pat = "", .flags = 0, .text = "abcd" },
        .{ .pat = "[0-9]{4}-[0-9]{2}-[0-9]{2}", .flags = 0, .text = "2026-01-01 .. 2026-12-19" },
        .{ .pat = "select\\s+[a-z_]+", .flags = 1, .text = "SELECT user_name; SeLeCt audit_log;" },
        .{ .pat = "^second$", .flags = 2, .text = "first\nsecond\nthird" },
        .{ .pat = "a.b", .flags = 4, .text = "a\nb axb" },
        .{ .pat = "a+?b", .flags = 0, .text = "aaabaab" },
        .{ .pat = "^(a+)+$", .flags = 0, .text = "aaaaaaaaaaaaaaaaaaaa!" },
    };

    for (cases) |tc| {
        try assertSinglePipelineParity(allocator, &arena, tc.pat, tc.flags, tc.text);
    }
}

test "std:regex RX set_pipeline parity across Teddy8, >8 literals, LimEx, and anchored sets" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const teddy_pats = [_][]const u8{ "ERROR", "FATAL", "CRITICAL", "PANIC", "TIMEOUT", "REFUSED", "CORRUPT", "OVERFLOW" };

    try assertSetPipelineParity(allocator, &arena, &teddy_pats, 0, "INFO ok\nFATAL disk\nTIMEOUT net\nCORRUPT blk\n");
    try assertSetPipelineParity(allocator, &arena, &teddy_pats, 0, "INFO ok DEBUG ok");
    try assertSetPipelineParity(allocator, &arena, &teddy_pats, 1, "fatal disk\ntimeout net\n");

    const mixed_pats = [_][]const u8{
        "[0-9]{4}-[0-9]{2}-[0-9]{2}",
        "(?:GET|POST) /[a-z]+",
        "warn:[0-9]+",
    };

    try assertSetPipelineParity(allocator, &arena, &mixed_pats, 0, "2026-12-19 POST /login warn:7");

    const anchored_pats = [_][]const u8{ "^hello", "world$", "\\bzray\\b" };

    try assertSetPipelineParity(allocator, &arena, &anchored_pats, 0, "hello zray world");
}

test "std:regex RX error propagation on invalid syntax and empty pattern set" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    try testing.expectError(error.UnclosedGroup, runRx(&arena, "single_pipeline", "(abc", &.{}, "abc", 0));
    try testing.expectError(error.UnclosedClass, runRx(&arena, "single_pipeline", "[abc", &.{}, "abc", 0));
    try testing.expectError(error.InvalidQuantifier, runRx(&arena, "single_pipeline", "a{5,2}", &.{}, "aaa", 0));
    try testing.expectError(error.InvalidEscape, runRx(&arena, "single_pipeline", "\\xZZ", &.{}, "abc", 0));
    try testing.expectError(error.EmptyPatternSet, runRx(&arena, "set_pipeline", "", &.{}, "abc", 0));

    const bad_set = [_][]const u8{ "ok", "(bad" };

    try testing.expectError(error.UnclosedGroup, runRx(&arena, "set_pipeline", "", &bad_set, "ok", 0));
}

fn checkRxAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const s_out = try runRx(
        &arena,
        "single_pipeline",
        "[a-z]+@[a-z]+\\.[a-z]{2,}",
        &.{},
        "contact alice@zray.io and bob@matrix.org",
        0,
    );

    try testing.expect(s_out.matched);
    try testing.expectEqual(@as(u64, 2), s_out.count);

    const pats = [_][]const u8{ "ERROR", "FATAL", "TIMEOUT" };
    const m_out = try runRx(&arena, "set_pipeline", "", &pats, "ERROR then TIMEOUT", 0);

    try testing.expect(m_out.matched);
    try testing.expectEqual(@as(u64, 2), m_out.count);
}

test "std:regex RX OOM allocation failure zero-leak check" {
    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkRxAllocations, .{});
}
