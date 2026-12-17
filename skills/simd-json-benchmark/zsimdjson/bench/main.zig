const std = @import("std");
const zsimdjson = @import("zsimdjson");
const bench_config = @import("bench_config");
const default_examples_dir = "../../../tmp/simdjson-lab/upstream/simdjson-data/jsonexamples";
const default_shuffled_file = "../../../tmp/simdjson-lab/datasets/twitter_shuffled.json";
var g_sink_u64: u64 = 0;
var g_sink_f64: f64 = 0.0;

const BenchResult = struct {
    median_gbps: f64,
    best_gbps: f64,
    median_us: f64,
    iters: usize,
    checksum: u64,
};

fn nowNs(io: std.Io) i128 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

fn runBench(io: std.Io, bytes: usize, ctx: anytype, comptime func: fn (@TypeOf(ctx)) anyerror!u64) !BenchResult {
    for (0..10) |_| {
        g_sink_u64 ^= try func(ctx);
    }

    const rounds = 15;
    var durations_ns: [rounds]f64 = undefined;
    const t0 = nowNs(io);
    var last_sum = try func(ctx);
    const t1 = nowNs(io);
    var single_ns: f64 = @floatFromInt(t1 - t0);

    if (single_ns < 1000.0) single_ns = 1000.0;

    var iters: usize = @intFromFloat(25_000_000.0 / single_ns);

    if (iters < 5) iters = 5;
    if (iters > 5000) iters = 5000;

    for (0..rounds) |r| {
        const s = nowNs(io);
        var acc: u64 = 0;

        for (0..iters) |_| {
            acc ^= try func(ctx);
        }

        const e = nowNs(io);

        std.mem.doNotOptimizeAway(&acc);

        g_sink_u64 ^= acc;
        last_sum = acc;
        const elapsed_ns: f64 = @floatFromInt(e - s);
        durations_ns[r] = elapsed_ns / @as(f64, @floatFromInt(iters));
    }

    std.mem.sort(f64, &durations_ns, {}, comptime std.sort.asc(f64));

    const med_ns = durations_ns[rounds / 2];
    const best_ns = durations_ns[0];
    const b_f64: f64 = @floatFromInt(bytes);

    return .{
        .median_gbps = b_f64 / med_ns,
        .best_gbps = b_f64 / best_ns,
        .median_us = med_ns / 1000.0,
        .iters = iters,
        .checksum = last_sum,
    };
}

fn printRow(cat: []const u8, name: []const u8, bytes: usize, r: BenchResult, note: []const u8) void {
    std.debug.print("{s:<14}{s:<28}{d:>10} B  med={d:>6.3} GB/s  best={d:>6.3} GB/s  ({d:>8.1} us){s}{s}\n", .{
        cat,
        name,
        bytes,
        r.median_gbps,
        r.best_gbps,
        r.median_us,
        if (note.len > 0) "  " else "",
        note,
    });
}

const PartialTweet = struct {
    created_at: []const u8,
    id: u64,
    text: []const u8,
    in_reply_to_status_id: u64,
    user_id: u64,
    user_screen_name: []const u8,
    retweet_count: u64,
    favorite_count: u64,
};

const TypedUser = struct {
    id: u64,
    screen_name: []const u8,
};

const TypedTweet = struct {
    created_at: []const u8,
    id: u64,
    text: []const u8,
    in_reply_to_status_id: ?u64 = null,
    user: TypedUser,
    retweet_count: u64,
    favorite_count: u64,
};

const TypedTwitterDoc = struct {
    statuses: []const TypedTweet,
};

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

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.page_allocator;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    const default_dir = if (bench_config.data_dir.len > 0)
        try std.fmt.allocPrint(init.arena.allocator(), "{s}/jsonexamples", .{bench_config.data_dir})
    else
        default_examples_dir;

    const default_shuf = if (bench_config.shuffled_file.len > 0)
        bench_config.shuffled_file

    else
        default_shuffled_file;

    const examples_dir = if (args.len >= 2) args[1] else default_dir;
    const shuffled_path = if (args.len >= 3) args[2] else default_shuf;

    std.debug.print("zsimdjson backend: {s}\n\n", .{@tagName(zsimdjson.simd.active_backend)});

    const dom_files = [_][]const u8{
        "twitter.json",
        "canada.json",
        "citm_catalog.json",
        "gsoc-2018.json",
        "mesh.json",
        "twitterescaped.json",
        "random.json",
        "apache_builds.json",
        "github_events.json",
        "instruments.json",
        "marine_ik.json",
        "numbers.json",
        "update-center.json",
    };

    const four_files = [_][]const u8{
        "twitter.json",
        "canada.json",
        "citm_catalog.json",
        "gsoc-2018.json",
    };

    // 1. UTF-8
    std.debug.print("--- Zig zsimdjson::validateUtf8 ---\n", .{});

    for (four_files) |name| {
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ examples_dir, name });

        defer gpa.free(path);

        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(32 * 1024 * 1024));

        defer gpa.free(bytes);

        const Ctx = struct { data: []const u8 };

        const r = try runBench(io, bytes.len, Ctx{ .data = bytes }, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(zsimdjson.utf8.validateUtf8(c.data));
            }
        }.f);

        printRow("utf8", name, bytes.len, r, "");
    }

    // 2. Stage 1 only
    std.debug.print("\n--- Zig zsimdjson::stage1 (indexUnpadded) ---\n", .{});

    {
        const indices = try gpa.alloc(u32, 16 * 1024 * 1024);

        defer gpa.free(indices);

        for (four_files) |name| {
            const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ examples_dir, name });

            defer gpa.free(path);

            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(32 * 1024 * 1024));

            defer gpa.free(bytes);

            const Ctx = struct { data: []const u8, idx: [*]u32 };

            const r = try runBench(io, bytes.len, Ctx{ .data = bytes, .idx = indices.ptr }, struct {
                fn f(c: Ctx) !u64 {
                    return try zsimdjson.stage1.Indexer(.{}).indexUnpadded(c.data, c.idx);
                }
            }.f);

            printRow("stage1", name, bytes.len, r, "");
        }
    }

    // 3. DOM Flat Tape (padded)
    std.debug.print("\n--- Zig zsimdjson::tape_dom (parsePadded) ---\n", .{});
    {
        var dom_parser = zsimdjson.tape_dom.Parser.init(gpa);

        defer dom_parser.deinit();

        for (dom_files) |name| {
            const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ examples_dir, name });

            defer gpa.free(path);

            const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(32 * 1024 * 1024)) catch continue;

            defer gpa.free(bytes);

            var padded = try zsimdjson.PaddedBuffer.initFromSlice(gpa, bytes);

            defer padded.deinit(gpa);

            const Ctx = struct { parser: *zsimdjson.tape_dom.Parser, buf: zsimdjson.PaddedBuffer };

            const r = try runBench(io, bytes.len, Ctx{ .parser = &dom_parser, .buf = padded }, struct {
                fn f(c: Ctx) !u64 {
                    const doc = try c.parser.parsePadded(c.buf);

                    return @intFromEnum(doc.root().kind());
                }
            }.f);

            printRow("dom_padded", name, bytes.len, r, "");
        }
    }

    // 4. DOM Flat Tape (unpadded) on 4 core files
    std.debug.print("\n--- Zig zsimdjson::tape_dom (parseUnpadded) ---\n", .{});
    {
        var dom_parser = zsimdjson.tape_dom.Parser.init(gpa);

        defer dom_parser.deinit();

        for (four_files) |name| {
            const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ examples_dir, name });

            defer gpa.free(path);

            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(32 * 1024 * 1024));

            defer gpa.free(bytes);

            const Ctx = struct { parser: *zsimdjson.tape_dom.Parser, data: []const u8 };

            const r = try runBench(io, bytes.len, Ctx{ .parser = &dom_parser, .data = bytes }, struct {
                fn f(c: Ctx) !u64 {
                    const doc = try c.parser.parseUnpadded(c.data);

                    return @intFromEnum(doc.root().kind());
                }
            }.f);

            printRow("dom_unpadded", name, bytes.len, r, "");
        }
    }

    // 5. Zig std.json.parseFromSlice(std.json.Value) baseline
    std.debug.print("\n--- Zig std.json.parseFromSlice(std.json.Value) ---\n", .{});

    for (four_files) |name| {
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ examples_dir, name });

        defer gpa.free(path);

        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(32 * 1024 * 1024));

        defer gpa.free(bytes);

        var arena = std.heap.ArenaAllocator.init(gpa);

        defer arena.deinit();

        const Ctx = struct { arena: *std.heap.ArenaAllocator, data: []const u8 };

        const r = try runBench(io, bytes.len, Ctx{ .arena = &arena, .data = bytes }, struct {
            fn f(c: Ctx) !u64 {
                _ = c.arena.reset(.retain_capacity);
                const parsed = try std.json.parseFromSliceLeaky(std.json.Value, c.arena.allocator(), c.data, .{});

                return @intFromEnum(parsed);
            }
        }.f);

        printRow("std.json", name, bytes.len, r, "");
    }

    // 6. On-Demand workloads (matching C++ simdjson_bench exact checksums)
    std.debug.print("\n--- Zig zsimdjson::ondemand workloads ---\n", .{});
    {
        var od_parser = zsimdjson.ondemand.Parser.init(gpa);

        defer od_parser.deinit();

        const tw_path = try std.fmt.allocPrint(gpa, "{s}/twitter.json", .{examples_dir});

        defer gpa.free(tw_path);

        const tw_bytes = try std.Io.Dir.cwd().readFileAlloc(io, tw_path, gpa, .limited(32 * 1024 * 1024));

        defer gpa.free(tw_bytes);

        var tw_padded = try zsimdjson.PaddedBuffer.initFromSlice(gpa, tw_bytes);

        defer tw_padded.deinit(gpa);
        // 6a. twitter_distinct_uid
        {
            var ids_list: std.ArrayList(u64) = .empty;

            defer ids_list.deinit(gpa);

            try ids_list.ensureTotalCapacity(gpa, 256);

            var unique_cnt: usize = 0;
            var id_xor: u64 = 0;

            const Ctx = struct {
                parser: *zsimdjson.ondemand.Parser,
                buf: zsimdjson.PaddedBuffer,
                ids: *std.ArrayList(u64),
                unique_cnt: *usize,
                id_xor: *u64,
            };

            const r = try runBench(io, tw_bytes.len, Ctx{
                .parser = &od_parser,
                .buf = tw_padded,
                .ids = &ids_list,
                .unique_cnt = &unique_cnt,
                .id_xor = &id_xor,
            }, struct {
                fn f(c: Ctx) !u64 {
                    c.ids.clearRetainingCapacity();

                    var doc = try c.parser.iteratePadded(c.buf);
                    var arr = try (try doc.findField("statuses")).getArray();

                    while (try arr.next()) |tweet_val| {
                        var tweet = try tweet_val.getObject();
                        const u_val = (try tweet.findField("user")).?;
                        var u_obj = try u_val.getObject();
                        const uid = try (try u_obj.findField("id")).?.getUint64();

                        c.ids.appendAssumeCapacity(uid);

                        if (try tweet.findField("retweeted_status")) |rt_val| {
                            var rt_obj = try rt_val.getObject();
                            var rtu = try (try rt_obj.findField("user")).?.getObject();
                            const ruid = try (try rtu.findField("id")).?.getUint64();

                            c.ids.appendAssumeCapacity(ruid);
                        }
                    }

                    std.mem.sort(u64, c.ids.items, {}, comptime std.sort.asc(u64));

                    var write: usize = 0;

                    for (c.ids.items) |v| {
                        if (write == 0 or c.ids.items[write - 1] != v) {
                            c.ids.items[write] = v;
                            write += 1;
                        }
                    }

                    var h: u64 = 0;

                    for (c.ids.items[0..write]) |v| h ^= v;

                    c.unique_cnt.* = write;
                    c.id_xor.* = h;

                    return h ^ write;
                }
            }.f);

            const note = try std.fmt.allocPrint(gpa, "unique={d} xor={d}", .{ unique_cnt, id_xor });

            defer gpa.free(note);
            printRow("ondemand", "twitter_distinct_uid", tw_bytes.len, r, note);
        }

        // 6b. twitter_partial_ordered
        {
            var tweets: std.ArrayList(PartialTweet) = .empty;

            defer tweets.deinit(gpa);

            try tweets.ensureTotalCapacity(gpa, 128);

            var n_tw: usize = 0;
            var text_b: usize = 0;
            var uid_sum: u64 = 0;

            const Ctx = struct {
                parser: *zsimdjson.ondemand.Parser,
                buf: zsimdjson.PaddedBuffer,
                out: *std.ArrayList(PartialTweet),
                n_tw: *usize,
                text_b: *usize,
                uid_sum: *u64,
            };

            const r = try runBench(io, tw_bytes.len, Ctx{
                .parser = &od_parser,
                .buf = tw_padded,
                .out = &tweets,
                .n_tw = &n_tw,
                .text_b = &text_b,
                .uid_sum = &uid_sum,
            }, struct {
                fn f(c: Ctx) !u64 {
                    c.out.clearRetainingCapacity();

                    var doc = try c.parser.iteratePadded(c.buf);
                    var arr = try (try doc.findField("statuses")).getArray();

                    while (try arr.next()) |t_val| {
                        var t = try t_val.getObject();
                        const ca = try (try t.findField("created_at")).?.getString();
                        const id = try (try t.findField("id")).?.getUint64();
                        const txt = try (try t.findField("text")).?.getString();
                        const ir_val = (try t.findField("in_reply_to_status_id")).?;
                        const ir: u64 = if (try ir_val.isNull()) 0 else try ir_val.getUint64();
                        var u = try (try t.findField("user")).?.getObject();
                        const uid = try (try u.findField("id")).?.getUint64();
                        const sn = try (try u.findField("screen_name")).?.getString();
                        const rc = try (try t.findField("retweet_count")).?.getUint64();
                        const fc = try (try t.findField("favorite_count")).?.getUint64();

                        c.out.appendAssumeCapacity(.{
                            .created_at = ca,
                            .id = id,
                            .text = txt,
                            .in_reply_to_status_id = ir,
                            .user_id = uid,
                            .user_screen_name = sn,
                            .retweet_count = rc,
                            .favorite_count = fc,
                        });
                    }

                    var tb: usize = 0;
                    var us: u64 = 0;

                    for (c.out.items) |x| {
                        tb += x.text.len;
                        us +%= x.user_id +% x.id;
                    }

                    c.n_tw.* = c.out.items.len;
                    c.text_b.* = tb;
                    c.uid_sum.* = us;

                    return tb ^ us;
                }
            }.f);

            const note = try std.fmt.allocPrint(gpa, "n={d} text_b={d} sum={d}", .{ n_tw, text_b, uid_sum });

            defer gpa.free(note);
            printRow("ondemand", "twitter_partial_ordered", tw_bytes.len, r, note);
        }

        // 6c. twitter_find_tweet
        {
            const target_id: u64 = 505874901689851904;
            var found_len: usize = 0;

            const Ctx = struct {
                parser: *zsimdjson.ondemand.Parser,
                buf: zsimdjson.PaddedBuffer,
                target_id: u64,
                found_len: *usize,
            };

            const r = try runBench(io, tw_bytes.len, Ctx{
                .parser = &od_parser,
                .buf = tw_padded,
                .target_id = target_id,
                .found_len = &found_len,
            }, struct {
                fn f(c: Ctx) !u64 {
                    var doc = try c.parser.iteratePadded(c.buf);
                    var arr = try (try doc.findField("statuses")).getArray();

                    while (try arr.next()) |t_val| {
                        var t = try t_val.getObject();

                        if (try (try t.findField("id")).?.getUint64() == c.target_id) {
                            const txt = try (try t.findField("text")).?.getString();

                            c.found_len.* = txt.len;

                            return txt.len;
                        }
                    }

                    return error.NotFound;
                }
            }.f);

            const note = try std.fmt.allocPrint(gpa, "text_len={d}", .{found_len});

            defer gpa.free(note);
            printRow("ondemand", "twitter_find_tweet", tw_bytes.len, r, note);
        }
        // 6d. Typed struct ordered & shuffled (vs C++ simdjson::ondemand & std.json)
        std.debug.print("\n--- Zig zsimdjson::typed (Comptime O(1) Dispatcher) vs std.json ---\n", .{});
        {
            var arena = std.heap.ArenaAllocator.init(gpa);

            defer arena.deinit();

            var n_tw: usize = 0;
            var text_b: usize = 0;
            var uid_sum: u64 = 0;

            const Ctx = struct {
                parser: *zsimdjson.ondemand.Parser,
                buf: zsimdjson.PaddedBuffer,
                arena: *std.heap.ArenaAllocator,
                n_tw: *usize,
                text_b: *usize,
                uid_sum: *u64,
            };

            const r = try runBench(io, tw_bytes.len, Ctx{
                .parser = &od_parser,
                .buf = tw_padded,
                .arena = &arena,
                .n_tw = &n_tw,
                .text_b = &text_b,
                .uid_sum = &uid_sum,
            }, struct {
                fn f(c: Ctx) !u64 {
                    _ = c.arena.reset(.retain_capacity);
                    const doc = try zsimdjson.typed.parseTypedPadded(TypedTwitterDoc, c.parser, c.buf, c.arena.allocator(), .{});
                    var tb: usize = 0;
                    var us: u64 = 0;

                    for (doc.statuses) |x| {
                        tb += x.text.len;
                        us +%= x.user.id +% x.id;
                    }

                    c.n_tw.* = doc.statuses.len;
                    c.text_b.* = tb;
                    c.uid_sum.* = us;

                    return tb ^ us;
                }
            }.f);

            const note = try std.fmt.allocPrint(gpa, "n={d} text_b={d} sum={d}", .{ n_tw, text_b, uid_sum });

            defer gpa.free(note);
            printRow("typed", "twitter_partial_ordered", tw_bytes.len, r, note);
        }

        if (std.Io.Dir.cwd().readFileAlloc(io, shuffled_path, gpa, .limited(32 * 1024 * 1024))) |shuf_bytes| {
            defer gpa.free(shuf_bytes);

            var shuf_padded = try zsimdjson.PaddedBuffer.initFromSlice(gpa, shuf_bytes);

            defer shuf_padded.deinit(gpa);

            var arena = std.heap.ArenaAllocator.init(gpa);

            defer arena.deinit();

            var n_tw: usize = 0;
            var text_b: usize = 0;
            var uid_sum: u64 = 0;

            const Ctx = struct {
                parser: *zsimdjson.ondemand.Parser,
                buf: zsimdjson.PaddedBuffer,
                arena: *std.heap.ArenaAllocator,
                n_tw: *usize,
                text_b: *usize,
                uid_sum: *u64,
            };

            const r = try runBench(io, shuf_bytes.len, Ctx{
                .parser = &od_parser,
                .buf = shuf_padded,
                .arena = &arena,
                .n_tw = &n_tw,
                .text_b = &text_b,
                .uid_sum = &uid_sum,
            }, struct {
                fn f(c: Ctx) !u64 {
                    _ = c.arena.reset(.retain_capacity);
                    const doc = try zsimdjson.typed.parseTypedPadded(TypedTwitterDoc, c.parser, c.buf, c.arena.allocator(), .{});
                    var tb: usize = 0;
                    var us: u64 = 0;

                    for (doc.statuses) |x| {
                        tb += x.text.len;
                        us +%= x.user.id +% x.id;
                    }

                    c.n_tw.* = doc.statuses.len;
                    c.text_b.* = tb;
                    c.uid_sum.* = us;

                    return tb ^ us;
                }
            }.f);

            const note = try std.fmt.allocPrint(gpa, "n={d} text_b={d} sum={d}", .{ n_tw, text_b, uid_sum });

            defer gpa.free(note);

            printRow("typed", "twitter_partial_shuffled", shuf_bytes.len, r, note);

            const CtxStd = struct { data: []const u8, arena: *std.heap.ArenaAllocator };

            const r_std = try runBench(io, shuf_bytes.len, CtxStd{ .data = shuf_bytes, .arena = &arena }, struct {
                fn f(c: CtxStd) !u64 {
                    _ = c.arena.reset(.retain_capacity);
                    const doc = try std.json.parseFromSliceLeaky(TypedTwitterDoc, c.arena.allocator(), c.data, .{ .ignore_unknown_fields = true });
                    var tb: usize = 0;
                    var us: u64 = 0;

                    for (doc.statuses) |x| {
                        tb += x.text.len;
                        us +%= x.user.id +% x.id;
                    }

                    return tb ^ us;
                }
            }.f);

            printRow("std.json", "twitter_partial_shuffled", shuf_bytes.len, r_std, "");
        } else |_| {}

        // 6e. canada_coords
        std.debug.print("\n--- Zig zsimdjson::ondemand canada & citm ---\n", .{});
        {
            const can_path = try std.fmt.allocPrint(gpa, "{s}/canada.json", .{examples_dir});

            defer gpa.free(can_path);

            const can_bytes = try std.Io.Dir.cwd().readFileAlloc(io, can_path, gpa, .limited(32 * 1024 * 1024));

            defer gpa.free(can_bytes);

            var can_padded = try zsimdjson.PaddedBuffer.initFromSlice(gpa, can_bytes);

            defer can_padded.deinit(gpa);

            var cnt: u64 = 0;
            var sum_out: f64 = 0;

            const Ctx = struct {
                parser: *zsimdjson.ondemand.Parser,
                buf: zsimdjson.PaddedBuffer,
                cnt: *u64,
                sum_out: *f64,
            };

            const r = try runBench(io, can_bytes.len, Ctx{
                .parser = &od_parser,
                .buf = can_padded,
                .cnt = &cnt,
                .sum_out = &sum_out,
            }, struct {
                fn f(c: Ctx) !u64 {
                    var sum: f64 = 0.0;
                    var n: u64 = 0;
                    var doc = try c.parser.iteratePadded(c.buf);
                    var features = try (try doc.findField("features")).getArray();

                    while (try features.next()) |feat_val| {
                        var feat = try feat_val.getObject();
                        var geom = try (try feat.findField("geometry")).?.getObject();
                        var coords = try (try geom.findField("coordinates")).?.getArray();

                        while (try coords.next()) |ring_val| {
                            var ring = try ring_val.getArray();

                            while (try ring.next()) |pt_val| {
                                var pt = try pt_val.getArray();

                                while (try pt.next()) |num_val| {
                                    sum += try num_val.getDouble();
                                    n += 1;
                                }
                            }
                        }
                    }

                    c.cnt.* = n;
                    c.sum_out.* = sum;
                    g_sink_f64 = sum;

                    return n ^ @as(u64, @bitCast(sum));
                }
            }.f);

            const note = try std.fmt.allocPrint(gpa, "cnt={d} sum={d:.5}", .{ cnt, sum_out });

            defer gpa.free(note);
            printRow("ondemand", "canada_coords", can_bytes.len, r, note);
        }

        // 6f. citm_performances
        {
            const citm_path = try std.fmt.allocPrint(gpa, "{s}/citm_catalog.json", .{examples_dir});

            defer gpa.free(citm_path);

            const citm_bytes = try std.Io.Dir.cwd().readFileAlloc(io, citm_path, gpa, .limited(32 * 1024 * 1024));

            defer gpa.free(citm_bytes);

            var citm_padded = try zsimdjson.PaddedBuffer.initFromSlice(gpa, citm_bytes);

            defer citm_padded.deinit(gpa);

            var cnt: u64 = 0;
            var id_sum: u64 = 0;

            const Ctx = struct {
                parser: *zsimdjson.ondemand.Parser,
                buf: zsimdjson.PaddedBuffer,
                cnt: *u64,
                id_sum: *u64,
            };

            const r = try runBench(io, citm_bytes.len, Ctx{
                .parser = &od_parser,
                .buf = citm_padded,
                .cnt = &cnt,
                .id_sum = &id_sum,
            }, struct {
                fn f(c: Ctx) !u64 {
                    var n: u64 = 0;
                    var sum: u64 = 0;
                    var doc = try c.parser.iteratePadded(c.buf);
                    var perfs = try (try doc.findField("performances")).getArray();

                    while (try perfs.next()) |p_val| {
                        var p = try p_val.getObject();
                        sum += try (try p.findField("eventId")).?.getUint64();
                        n += 1;
                    }

                    c.cnt.* = n;
                    c.id_sum.* = sum;

                    return n ^ sum;
                }
            }.f);

            const note = try std.fmt.allocPrint(gpa, "cnt={d} sum={d}", .{ cnt, id_sum });

            defer gpa.free(note);
            printRow("ondemand", "citm_performances", citm_bytes.len, r, note);
        }
    }

    // 7. value_dom, stringify, and minify
    std.debug.print("\n--- Zig zsimdjson value_dom, stringify, and minify ---\n", .{});

    for ([_][]const u8{ "twitter.json", "canada.json" }) |name| {
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ examples_dir, name });

        defer gpa.free(path);

        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(32 * 1024 * 1024));

        defer gpa.free(bytes);

        var arena = std.heap.ArenaAllocator.init(gpa);

        defer arena.deinit();

        const CtxV = struct { arena: *std.heap.ArenaAllocator, data: []const u8 };

        const rv = try runBench(io, bytes.len, CtxV{ .arena = &arena, .data = bytes }, struct {
            fn f(c: CtxV) !u64 {
                _ = c.arena.reset(.retain_capacity);

                const v = try zsimdjson.value_dom.parseInto(JsonValue, JsonMember, c.arena.allocator(), c.data);

                return @intFromEnum(v);
            }
        }.f);

        printRow("value_dom", name, bytes.len, rv, "");

        _ = arena.reset(.retain_capacity);
        const val = try zsimdjson.value_dom.parseInto(JsonValue, JsonMember, arena.allocator(), bytes);
        var out_arena = std.heap.ArenaAllocator.init(gpa);

        defer out_arena.deinit();

        const CtxS = struct { arena: *std.heap.ArenaAllocator, val: JsonValue };

        const rs = try runBench(io, bytes.len, CtxS{ .arena = &out_arena, .val = val }, struct {
            fn f(c: CtxS) !u64 {
                _ = c.arena.reset(.retain_capacity);

                const s = try zsimdjson.stringify.stringifyInto(JsonValue, c.arena.allocator(), c.val, null);

                return s.len;
            }
        }.f);

        printRow("stringify", name, bytes.len, rs, "");

        const min_buf = try gpa.alloc(u8, bytes.len + 64);

        defer gpa.free(min_buf);

        const CtxM = struct { data: []const u8, dst: [*]u8 };

        const rm = try runBench(io, bytes.len, CtxM{ .data = bytes, .dst = min_buf.ptr }, struct {
            fn f(c: CtxM) !u64 {
                return try zsimdjson.stringify.minifyInto(c.data, c.dst);
            }
        }.f);

        printRow("minify", name, bytes.len, rm, "");
    }
}
