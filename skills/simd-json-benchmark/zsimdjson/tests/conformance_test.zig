const std = @import("std");
const zsimdjson = @import("zsimdjson");
const bench_config = @import("bench_config");

const JsonMember = struct {
    key: []const u8,
    value: JsonValue,
};

const JsonValue = union(enum) {
    Null,
    Bool: bool,
    Number: f64,
    String: []const u8,
    Array: []const JsonValue,
    Object: []const JsonMember,
};

fn readAllFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(32 * 1024 * 1024));
}

fn checkOracleDir(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir_path: []const u8,
    oracle_map: *const std.StringHashMap(bool),
    check_value_dom: bool,
) !usize {
    var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });

    defer dir.close(io);

    var it = dir.iterate();
    var count: usize = 0;
    var tape_parser = zsimdjson.tape_dom.Parser.init(allocator);

    defer tape_parser.deinit();

    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
        if (std.mem.indexOf(u8, entry.name, "EXCLUDE") != null) continue;

        const expected_pass = oracle_map.get(entry.name) orelse blk: {
            if (std.mem.startsWith(u8, entry.name, "pass") or std.mem.startsWith(u8, entry.name, "y_")) {
                break :blk true;
            } else if (std.mem.startsWith(u8, entry.name, "fail") or std.mem.startsWith(u8, entry.name, "n_")) {
                break :blk false;
            } else {
                continue;
            }
        };

        const full_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });

        defer allocator.free(full_path);

        const bytes = try readAllFile(allocator, io, full_path);

        defer allocator.free(bytes);

        var padded = try zsimdjson.PaddedBuffer.initFromSlice(allocator, bytes);

        defer padded.deinit(allocator);

        const padded_ok = if (tape_parser.parsePadded(padded)) |_| true else |_| false;
        const unpadded_ok = if (tape_parser.parseUnpadded(bytes)) |_| true else |_| false;

        if (padded_ok != expected_pass or unpadded_ok != expected_pass) {
            std.debug.print("MISMATCH {s}/{s}: expected={} padded={} unpadded={}\n", .{
                dir_path, entry.name, expected_pass, padded_ok, unpadded_ok,
            });

            return error.ConformanceMismatch;
        }

        if (check_value_dom and
            !std.mem.eql(u8, entry.name, "fail41_toolarge.json") and
            !std.mem.startsWith(u8, entry.name, "i_"))
        {
            const v_res = zsimdjson.value_dom.parseInto(JsonValue, JsonMember, allocator, bytes);

            const v_ok = if (v_res) |val| blk: {
                zsimdjson.value_dom.deinitValueInto(JsonValue, allocator, val, bytes);

                break :blk true;
            } else |err| blk: {
                if (err == error.DepthLimitExceeded) break :blk expected_pass;

                break :blk false;
            };

            if (v_ok != expected_pass) {
                std.debug.print("VALUE_DOM MISMATCH {s}/{s}: expected={} got={}\n", .{
                    dir_path, entry.name, expected_pass, v_ok,
                });

                return error.ConformanceMismatch;
            }
        }

        count += 1;
    }

    return count;
}

fn loadOracleMap(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !std.StringHashMap(bool) {
    var map = std.StringHashMap(bool).init(allocator);
    const data = try readAllFile(allocator, io, path);

    defer allocator.free(data);

    var lines = std.mem.splitScalar(u8, data, '\n');

    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '=') continue;

        var toks = std.mem.tokenizeScalar(u8, line, ' ');
        const fname = toks.next() orelse continue;
        const status = toks.next() orelse continue;

        if (!std.mem.endsWith(u8, fname, ".json")) continue;

        const key = try allocator.dupe(u8, fname);

        try map.put(key, std.mem.eql(u8, status, "PASS"));
    }

    return map;
}

test "truncated literals and optional simdjson conformance oracle" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var parser = zsimdjson.tape_dom.Parser.init(allocator);

    defer parser.deinit();

    for ([_][]const u8{ "tru", "fals", "nul" }) |bytes| {
        var padded = try zsimdjson.PaddedBuffer.initFromSlice(allocator, bytes);

        defer padded.deinit(allocator);

        try std.testing.expectError(error.AtomError, parser.parsePadded(padded));
        try std.testing.expectError(error.AtomError, parser.parseUnpadded(bytes));
        try std.testing.expectError(error.UnexpectedEndOfInput, zsimdjson.value_dom.parseInto(JsonValue, JsonMember, allocator, bytes));
    }

    const data_root = bench_config.data_dir;
    const oracle_path = bench_config.oracle_file;

    if (data_root.len == 0 and oracle_path.len == 0) return;
    if (data_root.len == 0 or oracle_path.len == 0) return error.MissingCorpusOrOracle;

    var oracle = try loadOracleMap(allocator, io, oracle_path);

    defer {
        var kit = oracle.keyIterator();

        while (kit.next()) |k| allocator.free(k.*);

        oracle.deinit();
    }

    const jc_dir = try std.fmt.allocPrint(allocator, "{s}/jsonchecker", .{data_root});

    defer allocator.free(jc_dir);

    const n_jc = try checkOracleDir(allocator, io, jc_dir, &oracle, true);

    try std.testing.expect(n_jc >= 60);

    const mf_dir = try std.fmt.allocPrint(allocator, "{s}/jsonchecker/minefield", .{data_root});

    defer allocator.free(mf_dir);

    const n_mf = try checkOracleDir(allocator, io, mf_dir, &oracle, true);

    try std.testing.expect(n_mf >= 300);
}

test "built-in and external JSON examples match scalar indexing and round trip" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tape_parser = zsimdjson.tape_dom.Parser.init(allocator);

    defer tape_parser.deinit();

    for ([_][]const u8{
        "[null,true,false,-1.25e2]",
        "{\"nested\":[{},[],\"字\",\"\\uD83D\\uDE80\"]}",
        " { \"message\" : \"escaped \\\"quote\\\" and newline\\n\", \"items\" : [1,2,3] } ",
    }) |bytes| {
        try checkExample(allocator, &tape_parser, bytes);
    }

    if (bench_config.data_dir.len == 0) return;

    const dir_path = try std.fmt.allocPrint(allocator, "{s}/jsonexamples", .{bench_config.data_dir});

    defer allocator.free(dir_path);

    var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });

    defer dir.close(io);

    var it = dir.iterate();
    var count: usize = 0;

    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;

        const full_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });

        defer allocator.free(full_path);

        const bytes = try readAllFile(allocator, io, full_path);

        defer allocator.free(bytes);

        try checkExample(allocator, &tape_parser, bytes);

        count += 1;
    }

    try std.testing.expect(count >= 20);
}

fn checkExample(allocator: std.mem.Allocator, tape_parser: *zsimdjson.tape_dom.Parser, bytes: []const u8) !void {
    // 1. Stage 1 SIMD == Scalar exact match
    const idx_simd = try allocator.alloc(u32, bytes.len + 64 + 8);

    defer allocator.free(idx_simd);

    const idx_scalar = try allocator.alloc(u32, bytes.len + 64 + 8);

    defer allocator.free(idx_scalar);

    const n_simd = try zsimdjson.stage1.Indexer(.{ .force_scalar = false }).indexUnpadded(bytes, idx_simd.ptr);
    const n_scalar = try zsimdjson.stage1.Indexer(.{ .force_scalar = true }).indexUnpadded(bytes, idx_scalar.ptr);

    try std.testing.expectEqualSlices(u32, idx_scalar[0..n_scalar], idx_simd[0..n_simd]);

    // 2. Tape DOM padded & unpadded
    var padded = try zsimdjson.PaddedBuffer.initFromSlice(allocator, bytes);

    defer padded.deinit(allocator);

    const doc_p = try tape_parser.parsePadded(padded);
    const tape_copy = try allocator.dupe(u64, doc_p.tape);

    defer allocator.free(tape_copy);

    const doc_u = try tape_parser.parseUnpadded(bytes);

    try std.testing.expectEqualSlices(u64, tape_copy, doc_u.tape);

    // 3. Stringify tape -> re-parse
    const compacted = try zsimdjson.stringify.stringifyTape(allocator, doc_u);

    defer allocator.free(compacted);

    _ = try tape_parser.parseUnpadded(compacted);

    // 4. Minify -> re-parse
    const minified = try allocator.alloc(u8, bytes.len);

    defer allocator.free(minified);

    const min_len = try zsimdjson.stringify.minifyInto(bytes, minified.ptr);

    _ = try tape_parser.parseUnpadded(minified[0..min_len]);

    // 5. value_dom parse
    const v = try zsimdjson.value_dom.parseInto(JsonValue, JsonMember, allocator, bytes);

    zsimdjson.value_dom.deinitValueInto(JsonValue, allocator, v, bytes);
}
