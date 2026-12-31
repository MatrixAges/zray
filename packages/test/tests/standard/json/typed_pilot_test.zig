const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");
const expect = std.testing.expect;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

fn UnwrapPayload(comptime T: type) type {
    const payload = @typeInfo(T).error_union.payload;

    return if (@typeInfo(payload) == .pointer) @typeInfo(payload).pointer.child else payload;
}

fn execute(
    arena: *std.heap.ArenaAllocator,
    op: []const u8,
    text: []const u8,
    num: f64,
) !UnwrapPayload(@TypeOf(program.execute(undefined, .{ .op = op, .text = text, .num = num }))) {
    const raw = try program.execute(arena, .{ .op = op, .text = text, .num = num });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn inSlice(haystack: []const u8, needle: []const u8) bool {
    const h_start = @intFromPtr(haystack.ptr);
    const h_end = h_start + haystack.len;
    const n_start = @intFromPtr(needle.ptr);
    const n_end = n_start + needle.len;

    return needle.len > 0 and n_start >= h_start and n_end <= h_end;
}

test "zero-copy decode borrows >23B strings and skips large unknown nested values with 0 allocations" {
    var counting: allocation_testing.CountingAllocator = .{ .child = std.testing.allocator };
    var arena = std.heap.ArenaAllocator.init(counting.allocator());

    defer arena.deinit();

    const input =
        \\{"extra":{"deep":[{"a":[1,2,3,4,5,{"skip":"ignored_long_nested_string_0123456789"}]}]},"id":"event_id_over_23_bytes_0001","ignored":[true,false,null,42],"type":"PushEventKindOver23BytesValue","public":true,"trailing":{"k":"v"},"created_at":"2026-12-28T16:00:00Z_over23b"}
    ;

    const out = try execute(&arena, "event_one_zerocopy", input, 0);

    try expect(counting.alloc_count == 0);
    try expect(out.flag);
    try expectEqualStrings("event_id_over_23_bytes_0001", out.first_id);
    try expectEqualStrings("PushEventKindOver23BytesValue", out.first_type);
    try expectEqualStrings("2026-12-28T16:00:00Z_over23b", out.first_created_at);
    try expect(inSlice(input, out.first_id));
    try expect(inSlice(input, out.first_type));
    try expect(inSlice(input, out.first_created_at));

    const empty_out = try execute(&arena, "empty_obj_zerocopy", "{\"ignored\":{\"deep\":[1,2,3,\"abc\"]}}", 0);

    try expect(counting.alloc_count == 0);
    try expect(empty_out.flag);
}

test "Event[] supports decl order, reversed fields, escapes, UTF-16 surrogates, u8[] and round-trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const decl_order =
        \\[{"id":"event_id_over_23_bytes_alpha","type":"IssueCommentEventLongName","public":true,"created_at":"2026-12-28T12:00:00Z_extra"}]
    ;
    const reversed =
        \\[{"created_at":"2026-12-28T12:00:00Z_extra","public":true,"unknown":[1,2,{"z":"skip"}],"type":"IssueCommentEventLongName","id":"event_id_over_23_bytes_alpha"}]
    ;

    const out1 = try execute(&arena, "events", decl_order, 0);
    const out2 = try execute(&arena, "events", reversed, 0);
    const out_bytes = try execute(&arena, "events_bytes", reversed, 0);

    try expect(out1.count == 1 and out2.count == 1 and out_bytes.count == 1);
    try expect(inSlice(decl_order, out1.first_id));
    try expect(inSlice(reversed, out2.first_id));
    try expectEqualStrings(out1.compact, out2.compact);
    try expectEqualStrings(out1.compact, out_bytes.compact);
    try expectEqualStrings(out1.pretty, out2.pretty);

    const escaped_valid =
        \\[{"\u0069\u0064":"k\"a\\b\nc","type":"\uD83D\uDE00","public":false,"created_at":"now"}]
    ;
    const esc_out = try execute(&arena, "events", escaped_valid, 0);

    try expect(esc_out.count == 1);
    try expectEqualStrings("k\"a\\b\nc", esc_out.first_id);
    try expectEqualStrings("😀", esc_out.first_type);

    const empty_out = try execute(&arena, "events", "[]", 0);

    try expect(empty_out.count == 0);
    try expectEqualStrings("[]", empty_out.compact);
    try expectEqualStrings("[]", empty_out.pretty);
}

test "try json.decode destructure and json.tryDecode handle errors vs OOM" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const valid =
        \\[{"id":"1","type":"Push","public":true,"created_at":"t"}]
    ;

    const ok_d = try execute(&arena, "events_try_destruct", valid, 0);

    try expect(!ok_d.had_err and ok_d.count == 1);
    try expectEqualStrings("1", ok_d.first_id);

    const err_d = try execute(&arena, "events_try_destruct", "{\"bad\":", 0);

    try expect(err_d.had_err);

    const try_ok = try execute(&arena, "events_try", valid, 0);

    try expect(try_ok.try_ok and try_ok.count == 1);

    for ([_][]const u8{
        "{\"bad\":",
        "[{\"id\":\"1\"}]",
        "[{\"id\":123,\"type\":\"P\",\"public\":true,\"created_at\":\"t\"}]",
        "[{\"id\":\"1\",\"type\":\"P\",\"public\":true,\"created_at\":\"t\"},]",
    }) |bad| {
        const try_bad = try execute(&arena, "events_try", bad, 0);

        try expect(!try_bad.try_ok);
    }

    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    var oom_arena = std.heap.ArenaAllocator.init(failing.allocator());

    defer oom_arena.deinit();

    try expectError(error.OutOfMemory, execute(&oom_arena, "events_try", valid, 0));
}

fn checkEventsAllocFailure(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const valid =
        \\[{"id":"alpha_long_id_over_23_bytes","type":"WatchEventLongTypeName","public":true,"created_at":"2026-12-28T00:00:00Z"}]
    ;
    const out = try execute(&arena, "events", valid, 0);

    try expect(out.count == 1);
}

fn checkNestedAllocFailure(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const sample =
        \\{"flag":true,"small_u":7,"mid_u":500,"count":42,"big_u":9000,"signed_i":-12,"big_i":-999,"f32_v":1.5,"ratio":2.25,"note":"hi","num":null,"pair":[77,"pair_text"],"status":"Pending","shape":{"Circle":3.5},"counts":{"alpha":11},"extra":[1,true,null],"events":[{"id":"e1","type":"Push","public":false,"created_at":"now"}]}
    ;
    const out = try execute(&arena, "nested", sample, 0);

    try expect(out.flag and out.map_hits == 11);
}

test "typed decode and encode release all allocations cleanly on OOM" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkEventsAllocFailure, .{});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkNestedAllocFailure, .{});
}

test "nested struct with all scalars, optionals, tuple, enum, tagged union, Map, JsonValue round-trips" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const full_json =
        \\{"flag":true,"small_u":255,"mid_u":65535,"count":400000,"big_u":18446744073709551615,"signed_i":-42,"big_i":-9223372036854775808,"f32_v":1.25,"ratio":3.5,"note":"hello","num":99,"pair":[77,"ok"],"status":"Pending","shape":{"Rect":{"w":10,"h":20}},"counts":{"alpha":12,"beta":34},"extra":[1,{"k":"v"},null],"events":[{"id":"e1","type":"Push","public":true,"created_at":"t0"}]}
    ;

    const out = try execute(&arena, "nested", full_json, 0);

    try expect(out.flag);
    try expect(out.big_i == std.math.minInt(i64));
    try expect(out.unsigned_sum == std.math.maxInt(u64));
    try expect(out.has_note and out.has_num and out.num_val == 99);
    try expectEqualStrings("hello", out.note_val);
    try expect(out.pair_num == 77);
    try expectEqualStrings("ok", out.pair_str);
    try expectEqualStrings("Pending", out.status_name);
    try expectEqualStrings("Rect", out.shape_name);
    try expect(out.map_hits == 12);
    try expect(out.jv_is_array);
    try expect(out.count == 1);

    const rt_compact = try execute(&arena, "nested", out.compact, 0);
    const rt_pretty = try execute(&arena, "nested", out.pretty, 0);

    try expectEqualStrings(out.compact, rt_compact.compact);
    try expectEqualStrings(out.compact, rt_pretty.compact);

    const omitted_opt =
        \\{"flag":false,"small_u":1,"mid_u":2,"count":3,"big_u":4,"signed_i":5,"big_i":6,"f32_v":0.5,"ratio":0.25,"note":null,"pair":[8,"s"],"status":"Open","shape":"Empty","counts":{},"extra":"hi","events":[]}
    ;
    const opt_out = try execute(&arena, "nested_try", omitted_opt, 0);

    try expect(opt_out.try_ok);
    try expect(!opt_out.has_note and !opt_out.has_num);
    try expectEqualStrings("Open", opt_out.status_name);
    try expectEqualStrings("Empty", opt_out.shape_name);
    try expect(!opt_out.jv_is_array);
}

test "unit tagged union variants, EmptyObj, recursive Node and 70-field Wide70" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const shapes_in =
        \\["Empty",{"Circle":2.5},{"Rect":{"w":3,"h":4}}]
    ;
    const shapes_canonical =
        \\["Empty",{"Circle":2.5},{"Rect":{"h":4,"w":3}}]
    ;
    const shapes_out = try execute(&arena, "unit_shapes", shapes_in, 2.5);

    try expect(shapes_out.count == 3);
    try expectEqualStrings(shapes_canonical, shapes_out.compact);
    try expectEqualStrings(shapes_canonical, shapes_out.pretty);

    const emp = try execute(&arena, "empty_obj", "{}", 0);

    try expectEqualStrings("{}", emp.compact);
    try expectEqualStrings("{}", emp.pretty);

    const emp_skip = try execute(&arena, "empty_obj", "{\"extra\":[1,2,{\"z\":true}]}", 0);

    try expectEqualStrings("{}", emp_skip.compact);

    const node_in =
        \\{"val":10,"children":[{"val":20,"children":[]},{"val":30,"children":[]}]}
    ;
    const node_canonical =
        \\{"children":[{"children":[],"val":20},{"children":[],"val":30}],"val":10}
    ;
    const node_out = try execute(&arena, "node", node_in, 0);

    try expect(node_out.depth_val == 10 and node_out.count == 2);
    try expectEqualStrings(node_canonical, node_out.compact);

    var decl_buf: std.ArrayList(u8) = .empty;
    var rev_buf: std.ArrayList(u8) = .empty;

    try decl_buf.append(std.testing.allocator, '{');
    try rev_buf.append(std.testing.allocator, '{');

    var idx: usize = 0;

    while (idx < 70) : (idx += 1) {
        if (idx > 0) try decl_buf.append(std.testing.allocator, ',');

        const line = if (idx == 69)
            try std.fmt.allocPrint(arena.allocator(), "\"f69\":true", .{})
        else
            try std.fmt.allocPrint(arena.allocator(), "\"f{d}\":{d}", .{ idx, idx });
        try decl_buf.appendSlice(std.testing.allocator, line);
    }

    idx = 70;

    while (idx > 0) {
        idx -= 1;

        if (idx < 69) try rev_buf.append(std.testing.allocator, ',');

        const line = if (idx == 69)
            try std.fmt.allocPrint(arena.allocator(), "\"f69\":true", .{})
        else
            try std.fmt.allocPrint(arena.allocator(), "\"f{d}\":{d}", .{ idx, idx });
        try rev_buf.appendSlice(std.testing.allocator, line);
    }

    try decl_buf.append(std.testing.allocator, '}');
    try rev_buf.append(std.testing.allocator, '}');

    defer decl_buf.deinit(std.testing.allocator);
    defer rev_buf.deinit(std.testing.allocator);

    const w1 = try execute(&arena, "wide", decl_buf.items, 0);
    const w2 = try execute(&arena, "wide", rev_buf.items, 0);

    try expect(w1.flag and w2.flag);
    try expect(w1.unsigned_sum == 69 and w2.unsigned_sum == 69);
    try expectEqualStrings(w1.compact, w2.compact);
}

test "encodePretty respects default 2, explicit 4, and clamped 32->16 indents" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const one =
        \\[{"id":"a","type":"b","public":true,"created_at":"c"}]
    ;

    const p2 = try execute(&arena, "events", one, 0);
    const p4 = try execute(&arena, "events_pretty4", one, 0);
    const p32 = try execute(&arena, "events_pretty32", one, 0);

    try expect(std.mem.indexOf(u8, p2.pretty, "\n  {\n    \"created_at\": \"c\"") != null);
    try expect(std.mem.indexOf(u8, p4.pretty, "\n    {\n        \"created_at\": \"c\"") != null);
    try expect(std.mem.indexOf(u8, p32.pretty, "\n                {\n                                \"created_at\": \"c\"") != null);
}

test "float encoding normalizes -0.0 and rejects NaN/Inf, depth checks reject >128 on decode and encode" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const neg_zero = try execute(&arena, "encode_num", "", -0.0);

    try expectEqualStrings("0", neg_zero.compact);
    try expectError(error.NonFiniteNumber, execute(&arena, "encode_num", "", std.math.nan(f64)));
    try expectError(error.NonFiniteNumber, execute(&arena, "encode_num", "", std.math.inf(f64)));
    try expectError(error.DepthLimitExceeded, execute(&arena, "depth_encode", "", 0));

    var deep_in: std.ArrayList(u8) = .empty;

    defer deep_in.deinit(std.testing.allocator);

    var d: usize = 0;

    while (d < 129) : (d += 1) {
        try deep_in.appendSlice(std.testing.allocator, "{\"val\":1,\"children\":[");
    }

    try deep_in.appendSlice(std.testing.allocator, "{\"val\":0,\"children\":[]}");

    d = 0;

    while (d < 129) : (d += 1) {
        try deep_in.appendSlice(std.testing.allocator, "]}");
    }

    try expectError(error.DepthLimitExceeded, execute(&arena, "node", deep_in.items, 0));
}

test "all decode error categories map cleanly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    try expectError(error.InvalidJson, execute(&arena, "node", "{\"val\":01,\"children\":[]}", 0));
    try expectError(error.InvalidJson, execute(&arena, "events", "[{\"id\":\"a\x01b\",\"type\":\"t\",\"public\":true,\"created_at\":\"c\"}]", 0));
    try expectError(error.UnexpectedEndOfInput, execute(&arena, "events", "[{\"id\":\"a\"", 0));
    try expectError(error.UnexpectedToken, execute(&arena, "events", "[{\"id\":\"a\" \"type\":\"b\",\"public\":true,\"created_at\":\"c\"}]", 0));
    try expectError(error.DuplicateField, execute(&arena, "events", "[{\"id\":\"a\",\"id\":\"b\",\"type\":\"t\",\"public\":true,\"created_at\":\"c\"}]", 0));
    try expectError(error.MissingField, execute(&arena, "events", "[{\"id\":\"a\",\"type\":\"t\",\"public\":true}]", 0));
    try expectError(error.IncorrectType, execute(&arena, "events", "[{\"id\":42,\"type\":\"t\",\"public\":true,\"created_at\":\"c\"}]", 0));

    try expectError(
        error.IntegerOverflow,
        execute(&arena, "nested", "{\"flag\":true,\"small_u\":256,\"mid_u\":1,\"count\":1,\"big_u\":1,\"signed_i\":1,\"big_i\":1,\"f32_v\":1,\"ratio\":1,\"pair\":[1,\"a\"],\"status\":\"Open\",\"shape\":\"Empty\",\"counts\":{},\"extra\":null,\"events\":[]}", 0),
    );

    try expectError(error.InvalidUnicodeEscape, execute(&arena, "events", "[{\"id\":\"\\uZZZZ\",\"type\":\"t\",\"public\":true,\"created_at\":\"c\"}]", 0));
}

fn buildNestedNodeJson(allocator: std.mem.Allocator, wrappers: usize) !std.ArrayList(u8) {
    var buf: std.ArrayList(u8) = .empty;

    errdefer buf.deinit(allocator);

    var i: usize = 0;

    while (i < wrappers) : (i += 1) {
        try buf.appendSlice(allocator, "{\"val\":1,\"children\":[");
    }

    try buf.appendSlice(allocator, "{\"val\":0,\"children\":[]}");

    i = 0;

    while (i < wrappers) : (i += 1) {
        try buf.appendSlice(allocator, "]}");
    }

    return buf;
}

test "GH Archive 64-event batch decode is zero-copy across >23B strings and large unknown payloads" {
    var input_buf: std.ArrayList(u8) = .empty;

    defer input_buf.deinit(std.testing.allocator);

    try input_buf.append(std.testing.allocator, '[');

    var i: usize = 0;

    while (i < 64) : (i += 1) {
        if (i > 0) try input_buf.append(std.testing.allocator, ',');

        const is_public = (i % 2 == 0);

        const entry = try std.fmt.allocPrint(
            std.testing.allocator,
            "{{\"created_at\":\"2026-12-28T22:18:{d:0>2}.123456Z\",\"actor\":{{\"id\":{d},\"login\":\"gh_archive_bot_user_long_login_name\",\"display_login\":\"gh_archive_bot_user\",\"gravatar_id\":\"\",\"url\":\"https://api.github.com/users/gh_archive_bot_user\",\"avatar_url\":\"https://avatars.githubusercontent.com/u/{d}?\"}},\"id\":\"10000000-0000-4000-8000-0000000000{d:0>2}\",\"repo\":{{\"id\":{d},\"name\":\"matrixages/zray_compiler_repository_name\",\"url\":\"https://api.github.com/repos/matrixages/zray_compiler_repository_name\"}},\"public\":{s},\"type\":\"PullRequestReviewCommentEvent\",\"payload\":{{\"action\":\"created\",\"comment\":{{\"id\":{d},\"body\":\"Large nested unknown payload body exceeding 23 bytes for skipValueAt verification\",\"user\":{{\"id\":{d},\"type\":\"User\",\"site_admin\":false}},\"reactions\":{{\"total_count\":3,\"+1\":2,\"heart\":1}}}},\"pull_request\":{{\"number\":{d},\"labels\":[{{\"name\":\"json\"}},{{\"name\":\"zero-copy\"}}],\"commits\":5}}}}}}",
            .{ i % 60, 1000 + i, 1000 + i, i, 2000 + i, if (is_public) "true" else "false", 9000 + i, 1000 + i, 40 + i },
        );

        defer std.testing.allocator.free(entry);

        try input_buf.appendSlice(std.testing.allocator, entry);
    }

    try input_buf.append(std.testing.allocator, ']');

    var counting: allocation_testing.CountingAllocator = .{ .child = std.testing.allocator };
    var arena = std.heap.ArenaAllocator.init(counting.allocator());

    defer arena.deinit();

    const out = try execute(&arena, "events_decode_only", input_buf.items, 0);

    try expect(out.count == 64);
    try expect(counting.alloc_count <= 10);
    try expect(out.flag);
    try expect(!out.has_note);
    try expectEqualStrings("10000000-0000-4000-8000-000000000000", out.first_id);
    try expectEqualStrings("PullRequestReviewCommentEvent", out.first_type);
    try expectEqualStrings("2026-12-28T22:18:00.123456Z", out.first_created_at);
    try expectEqualStrings("10000000-0000-4000-8000-000000000063", out.note_val);
    try expectEqualStrings("PullRequestReviewCommentEvent", out.pair_str);
    try expectEqualStrings("2026-12-28T22:18:03.123456Z", out.status_name);
    try expect(inSlice(input_buf.items, out.first_id));
    try expect(inSlice(input_buf.items, out.first_type));
    try expect(inSlice(input_buf.items, out.first_created_at));
    try expect(inSlice(input_buf.items, out.note_val));
    try expect(inSlice(input_buf.items, out.pair_str));
    try expect(inSlice(input_buf.items, out.status_name));
}

test "exact MAX_DEPTH 128 boundary succeeds at 128 containers and rejects 129" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var node_128 = try buildNestedNodeJson(std.testing.allocator, 63);

    defer node_128.deinit(std.testing.allocator);

    const ok_128 = try execute(&arena, "node", node_128.items, 0);

    try expect(ok_128.depth_val == 1 and ok_128.count == 1 and ok_128.compact.len > 0);

    var node_129 = try buildNestedNodeJson(std.testing.allocator, 64);

    defer node_129.deinit(std.testing.allocator);

    try expectError(error.DepthLimitExceeded, execute(&arena, "node", node_129.items, 0));
}

test "Layer-1 to Layer-2 handoff catches duplicate fields, escaped keys, and missing required fields" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    try expectError(
        error.DuplicateField,
        execute(&arena, "events_decode_only", "[{\"created_at\":\"2026-12-28T00:00:00Z\",\"extra\":1,\"created_at\":\"2026-12-28T00:00:01Z\",\"id\":\"a\",\"public\":true,\"type\":\"Push\"}]", 0),
    );

    try expectError(
        error.DuplicateField,
        execute(&arena, "events_decode_only", "[{\"created_at\":\"2026-12-28T00:00:00Z\",\"id\":\"a\",\"extra\":1,\"id\":\"b\",\"public\":true,\"type\":\"Push\"}]", 0),
    );

    try expectError(
        error.DuplicateField,
        execute(&arena, "events_decode_only", "[{\"id\":\"a\",\"extra\":1,\"id\":\"b\",\"created_at\":\"2026-12-28T00:00:00Z\",\"public\":true,\"type\":\"Push\"}]", 0),
    );

    const esc_ok = try execute(
        &arena,
        "events_decode_only",
        "[{\"created_at\":\"2026-12-28T00:00:00Z_over23b\",\"\\u0069\\u0064\":\"escaped_key_long_id_over_23_bytes\",\"public\":true,\"type\":\"PushEventKindOver23BytesValue\"}]",
        0,
    );

    try expect(esc_ok.count == 1 and esc_ok.flag);
    try expectEqualStrings("escaped_key_long_id_over_23_bytes", esc_ok.first_id);

    try expectError(
        error.DuplicateField,
        execute(&arena, "events_decode_only", "[{\"created_at\":\"t1\",\"id\":\"a\",\"\\u0069\\u0064\":\"b\",\"public\":true,\"type\":\"Push\"}]", 0),
    );

    try expectError(
        error.DuplicateField,
        execute(&arena, "events_decode_only", "[{\"created_at\":\"t1\",\"\\u0069\\u0064\":\"a\",\"id\":\"b\",\"public\":true,\"type\":\"Push\"}]", 0),
    );

    try expectError(
        error.MissingField,
        execute(&arena, "events_decode_only", "[{\"created_at\":\"t1\",\"id\":\"a\",\"public\":true}]", 0),
    );

    try expectError(
        error.MissingField,
        execute(&arena, "events_decode_only", "[{\"created_at\":\"t1\",\"extra\":1,\"\\u0069\\u0064\":\"a\",\"public\":true}]", 0),
    );
}
