const std = @import("std");
const config = @import("config");
const program = @import("program");
const allocator = std.testing.allocator;
const io = std.testing.io;
const limit = std.Io.Limit.limited(32 * 1024 * 1024);

fn execute(op: []const u8, text: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    _ = try program.execute(&arena, .{ .op = op, .text = text });
}

fn checkParse(op: []const u8, text: []const u8, expected: bool) !void {
    const accepted = if (execute(op, text)) true else |err| switch (err) {
        error.DepthLimitExceeded => if (std.mem.eql(u8, op, "value")) return else false,
        error.InvalidJson, error.UnexpectedEndOfInput, error.UnexpectedToken, error.InvalidUnicodeEscape => false,
        else => return err,
    };

    if (accepted != expected) {
        std.debug.print("{s}: expected acceptance {}, got {}\n", .{ op, expected, accepted });

        return error.ConformanceMismatch;
    }
}

fn checkDirectory(root: std.Io.Dir, path: []const u8, oracle: *std.StringHashMap(bool)) !void {
    var dir = try root.openDir(io, path, .{ .iterate = true });

    defer dir.close(io);

    const examples = std.mem.eql(u8, path, "jsonexamples");
    var it = dir.iterate();

    while (try it.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".json")) continue;

        errdefer std.debug.print("Conformance failure in {s}/{s}\n", .{ path, entry.name });

        const row = oracle.fetchRemove(entry.name) orelse return error.MissingOracleEntry;
        const text = try dir.readFileAlloc(io, entry.name, allocator, limit);

        defer allocator.free(text);

        if (examples) {
            try std.testing.expect(row.value);

            for ([_][]const u8{ "tape_roundtrip", "value_roundtrip", "minify" }) |op| {
                errdefer std.debug.print("Failed operation {s}\n", .{op});

                try execute(op, text);
            }
        } else {
            try checkParse("tape", text, row.value);

            if (std.mem.eql(u8, entry.name, "fail41_toolarge.json") or
                std.mem.startsWith(u8, entry.name, "i_")) continue;

            try checkParse("value", text, row.value);
        }
    }
}

test "std:json RFC 8259 vectors and optional simdjson corpus" {
    const y_valid = [_][]const u8{
        "null", "true", "false", "-0", "1.25e-3", "-10E+2",
        " {\"a\":[{},[],true,null,{\"b\":42}]} ",
        "\"a\\n\\t\\\"\\\\\\/\\u0000\"",
        "\"\\uD83D\\uDE80\"",
    };

    for (y_valid) |text| {
        errdefer std.debug.print("Valid JSON rejected: {s}\n", .{text});

        for ([_][]const u8{ "tape", "value", "tape_roundtrip", "value_roundtrip", "minify" }) |op| {
            try execute(op, text);
        }
    }

    const n_invalid = [_][]const u8{
        "[1,]", "{\"a\":1,}", "01", "\"a\x1fb\"", "\"\\uD800\"", "\"\\uDFFF\"",
        "tru", "1e+", "[null", "\"\xff\"", "\"\xc0\x80\"",
    };

    for (n_invalid) |text| {
        errdefer std.debug.print("Invalid JSON accepted: {x}\n", .{text});

        try checkParse("tape", text, false);
        try checkParse("value", text, false);
    }

    // JSONTestSuite i_number_real_underflow and i_number_real_pos_overflow.
    try checkParse("tape", "[123e-10000000]", true);
    try checkParse("tape", "[123123e100000]", false);

    if (config.explicit) try checkCorpus();
}

fn checkCorpus() !void {
    if (config.data_dir.len == 0 or config.oracle_file.len == 0) return error.MissingCorpusOrOracle;

    const cwd = std.Io.Dir.cwd();
    const data = try cwd.readFileAlloc(io, config.oracle_file, allocator, limit);

    defer allocator.free(data);

    var oracle = std.StringHashMap(bool).init(allocator);

    defer oracle.deinit();

    var lines = std.mem.splitScalar(u8, data, '\n');

    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t\r");
        const name = fields.next() orelse continue;

        if (!std.mem.endsWith(u8, name, ".json")) continue;

        const status = fields.next() orelse return error.InvalidOracle;
        const pass = std.mem.eql(u8, status, "PASS");

        if (!pass and !std.mem.eql(u8, status, "FAIL")) return error.InvalidOracle;
        if (try oracle.fetchPut(name, pass) != null) return error.DuplicateOracleEntry;
    }

    try std.testing.expect(oracle.count() >= 448);

    var root = try cwd.openDir(io, config.data_dir, .{});

    defer root.close(io);

    for ([_][]const u8{ "jsonchecker", "jsonchecker/minefield", "jsonexamples" }) |path| {
        try checkDirectory(root, path, &oracle);
    }

    try std.testing.expectEqual(@as(u32, 0), oracle.count());
}
