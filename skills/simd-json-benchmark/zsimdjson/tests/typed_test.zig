const std = @import("std");
const zsimdjson = @import("zsimdjson");
const bench_config = @import("bench_config");
const default_data_dir = "../../../tmp/simdjson-lab/upstream/simdjson-data";
const default_shuffled_file = "../../../tmp/simdjson-lab/datasets/twitter_shuffled.json";

const TwitterUser = struct {
    id: u64,
    screen_name: []const u8,
};

const Tweet = struct {
    created_at: []const u8,
    id: u64,
    text: []const u8,
    in_reply_to_status_id: ?u64 = null,
    user: TwitterUser,
    retweet_count: u64,
    favorite_count: u64,
};

const TwitterDoc = struct {
    statuses: []const Tweet,
};

test "typed parseTyped produces identical decoded structs on ordered and shuffled twitter.json" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const explicit_data = bench_config.data_dir.len > 0;
    const explicit_shuffled = bench_config.shuffled_file.len > 0;
    const data_root = if (explicit_data) bench_config.data_dir else default_data_dir;
    const shuffled_path = if (explicit_shuffled) bench_config.shuffled_file else default_shuffled_file;
    const ordered_path = try std.fmt.allocPrint(allocator, "{s}/jsonexamples/twitter.json", .{data_root});

    defer allocator.free(ordered_path);

    const ordered_bytes = std.Io.Dir.cwd().readFileAlloc(io, ordered_path, allocator, .limited(8 * 1024 * 1024)) catch |err| {
        if (!explicit_data and err == error.FileNotFound) return error.SkipZigTest;

        return err;
    };

    defer allocator.free(ordered_bytes);

    const shuffled_bytes = std.Io.Dir.cwd().readFileAlloc(io, shuffled_path, allocator, .limited(8 * 1024 * 1024)) catch |err| {
        if (!explicit_shuffled and err == error.FileNotFound) return error.SkipZigTest;

        return err;
    };

    defer allocator.free(shuffled_bytes);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var parser = zsimdjson.ondemand.Parser.init(allocator);

    defer parser.deinit();

    const doc1 = try zsimdjson.typed.parseTyped(TwitterDoc, &parser, ordered_bytes, arena.allocator(), .{});
    const doc2 = try zsimdjson.typed.parseTyped(TwitterDoc, &parser, shuffled_bytes, arena.allocator(), .{});

    try std.testing.expectEqual(doc1.statuses.len, doc2.statuses.len);
    try std.testing.expectEqual(@as(usize, 100), doc1.statuses.len);

    var text_bytes_1: usize = 0;
    var text_bytes_2: usize = 0;
    var sum1: u64 = 0;
    var sum2: u64 = 0;

    for (doc1.statuses, doc2.statuses) |t1, t2| {
        try std.testing.expectEqualStrings(t1.created_at, t2.created_at);
        try std.testing.expectEqual(t1.id, t2.id);
        try std.testing.expectEqualStrings(t1.text, t2.text);
        try std.testing.expectEqual(t1.in_reply_to_status_id, t2.in_reply_to_status_id);
        try std.testing.expectEqual(t1.user.id, t2.user.id);
        try std.testing.expectEqualStrings(t1.user.screen_name, t2.user.screen_name);
        try std.testing.expectEqual(t1.retweet_count, t2.retweet_count);
        try std.testing.expectEqual(t1.favorite_count, t2.favorite_count);

        text_bytes_1 += t1.text.len;
        text_bytes_2 += t2.text.len;
        sum1 +%= t1.user.id +% t1.id;
        sum2 +%= t2.user.id +% t2.id;
    }

    try std.testing.expectEqual(@as(usize, 30610), text_bytes_1);
    try std.testing.expectEqual(@as(usize, 30610), text_bytes_2);
    try std.testing.expectEqual(@as(u64, 13694000148677478330), sum1);
    try std.testing.expectEqual(@as(u64, 13694000148677478330), sum2);
}

test "typed parseTyped required fields, defaults, enums, and unknown field rejection" {
    const allocator = std.testing.allocator;
    var parser = zsimdjson.ondemand.Parser.init(allocator);

    defer parser.deinit();

    const Mode = enum { fast, safe };

    const Config = struct {
        mode: Mode,
        retries: u32 = 3,
        note: ?[]const u8 = null,
    };

    const c1 = try zsimdjson.typed.parseTyped(Config, &parser, "{\"extra\":[1,2],\"mode\":\"fast\"}", allocator, .{});

    try std.testing.expectEqual(Mode.fast, c1.mode);
    try std.testing.expectEqual(@as(u32, 3), c1.retries);
    try std.testing.expect(c1.note == null);
    try std.testing.expectError(error.MissingField, zsimdjson.typed.parseTyped(Config, &parser, "{\"retries\":1}", allocator, .{}));
    try std.testing.expectError(error.UnknownField, zsimdjson.typed.parseTyped(Config, &parser, "{\"mode\":\"safe\",\"extra\":1}", allocator, .{ .ignore_unknown_fields = false }));
}
