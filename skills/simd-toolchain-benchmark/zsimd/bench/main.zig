const std = @import("std");
const zsimd = @import("zsimd");
const bench_config = @import("bench_config");
const Utf = zsimd.utf.Utf(false);
const Enc = zsimd.encoding.Encoding(false);
const Bytes = zsimd.bytes.Bytes(false);
const hash = zsimd.hash;
const keywords = zsimd.keywords;
const float_parse = zsimd.float_parse;
const dragonbox = zsimd.dragonbox;
const prng = zsimd.prng;
const cpu = zsimd.cpu;
const default_examples_dir = "../../../tmp/simdjson-lab/upstream/simdjson-data/jsonexamples";
var g_sink_u64: u64 = 0;

const BenchResult = struct {
    median_gbps: f64,
    best_gbps: f64,
    median_us: f64,
    iters: usize,
    checksum: u64,
};

inline fn blackBoxPtr(comptime T: type, p: T) T {
    var v = p;

    asm volatile (""
        : [val] "+r" (v),
        :
        : .{ .memory = true });

    return v;
}

inline fn blackBoxSlice(s: []const u8) []const u8 {
    return blackBoxPtr([*]const u8, s.ptr)[0..blackBoxPtr(usize, s.len)];
}

inline fn blackBoxMutSlice(s: []u8) []u8 {
    return blackBoxPtr([*]u8, s.ptr)[0..blackBoxPtr(usize, s.len)];
}

fn splitmix64(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var z = state.*;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;

    return z ^ (z >> 31);
}

fn nowNs(io: std.Io) i128 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

fn runBench(io: std.Io, bytes: usize, ctx: anytype, comptime func: fn (@TypeOf(ctx)) anyerror!u64) !BenchResult {
    for (0..8) |_| {
        g_sink_u64 ^= try func(ctx);
    }

    const rounds = 15;
    var durations_ns: [rounds]f64 = undefined;
    const t0 = nowNs(io);
    var last_sum = try func(ctx);
    const t1 = nowNs(io);
    var single_ns: f64 = @floatFromInt(t1 - t0);

    if (single_ns < 500.0) single_ns = 500.0;

    var iters: usize = @intFromFloat(25_000_000.0 / single_ns);

    if (iters < 5) iters = 5;
    if (iters > 4000) iters = 4000;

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
        .median_gbps = if (med_ns > 0) b_f64 / med_ns else 0,
        .best_gbps = if (best_ns > 0) b_f64 / best_ns else 0,
        .median_us = med_ns / 1000.0,
        .iters = iters,
        .checksum = last_sum,
    };
}

fn printRow(cat: []const u8, name: []const u8, bytes: usize, r: BenchResult, note: []const u8) void {
    std.debug.print("{s:<14}{s:<28}{d:>10} B  med={d:>6.3} GB/s  best={d:>6.3} GB/s  ({d:>8.2} us){s}{s}\n", .{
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

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var examples_dir: []const u8 = if (bench_config.examples_dir.len > 0)
        bench_config.examples_dir

    else
        default_examples_dir;

    var args_it = try init.minimal.args.iterateAllocator(gpa);

    defer args_it.deinit();

    _ = args_it.next();

    while (args_it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--examples-dir")) {
            if (args_it.next()) |val| examples_dir = val;
        }
    }

    const feat = cpu.detectRuntime();

    std.debug.print("zsimd CPU runtime: arch={s} tier={s} neon={} pclmul={}\n", .{
        @tagName(feat.arch),
        feat.bestTier().name(),
        feat.neon,
        feat.pclmulqdq,
    });

    const tw_path = try std.fmt.allocPrint(gpa, "{s}/twitter.json", .{examples_dir});

    defer gpa.free(tw_path);

    const can_path = try std.fmt.allocPrint(gpa, "{s}/canada.json", .{examples_dir});

    defer gpa.free(can_path);

    const gsoc_path = try std.fmt.allocPrint(gpa, "{s}/gsoc-2018.json", .{examples_dir});

    defer gpa.free(gsoc_path);

    const tw = try std.Io.Dir.cwd().readFileAlloc(io, tw_path, gpa, .limited(32 * 1024 * 1024));

    defer gpa.free(tw);

    const can = try std.Io.Dir.cwd().readFileAlloc(io, can_path, gpa, .limited(32 * 1024 * 1024));

    defer gpa.free(can);

    const gsoc = try std.Io.Dir.cwd().readFileAlloc(io, gsoc_path, gpa, .limited(32 * 1024 * 1024));

    defer gpa.free(gsoc);

    var cjk_list: std.ArrayList(u8) = .empty;

    defer cjk_list.deinit(gpa);

    const cjk_chunk = "编译原理与数据流优化_Compiler_🚀_1234567890_αβγδ_日本語テスト\n";

    while (cjk_list.items.len < 1024 * 1024) try cjk_list.appendSlice(gpa, cjk_chunk);

    const cjk = cjk_list.items;
    const SliceCtx = struct { s: []const u8 };
    const CopyCtx = struct { src: []const u8, dst: []u8 };
    const U16Ctx = struct { src: []const u8, dst: []u16 };
    const U16ToU8Ctx = struct { src: []const u16, dst: []u8 };
    const U32Ctx = struct { src: []const u8, dst: []u32 };

    std.debug.print("\n--- Pure Zig SIMD: UTF & Base64 / Hex ---\n", .{});

    printRow("zsimd_utf", "validate_ascii_canada", can.len, try runBench(io, can.len, SliceCtx{ .s = can }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (Utf.validateAscii(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("zsimd_utf", "validate_utf8_canada", can.len, try runBench(io, can.len, SliceCtx{ .s = can }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (Utf.validateUtf8(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("zsimd_utf", "validate_utf8_twitter", tw.len, try runBench(io, tw.len, SliceCtx{ .s = tw }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (Utf.validateUtf8(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("zsimd_utf", "validate_utf8_cjk_1mb", cjk.len, try runBench(io, cjk.len, SliceCtx{ .s = cjk }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (Utf.validateUtf8(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("stdlib_utf", "validate_utf8_twitter", tw.len, try runBench(io, tw.len, SliceCtx{ .s = tw }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (std.unicode.utf8ValidateSlice(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("stdlib_utf", "validate_utf8_cjk_1mb", cjk.len, try runBench(io, cjk.len, SliceCtx{ .s = cjk }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (std.unicode.utf8ValidateSlice(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("zsimd_utf", "count_utf8_twitter", tw.len, try runBench(io, tw.len, SliceCtx{ .s = tw }, struct {
        fn f(c: SliceCtx) !u64 {
            return Utf.countUtf8(blackBoxSlice(c.s));
        }
    }.f), "");

    printRow("zsimd_utf", "count_utf16_twitter", tw.len, try runBench(io, tw.len, SliceCtx{ .s = tw }, struct {
        fn f(c: SliceCtx) !u64 {
            return Utf.countUtf16FromUtf8(blackBoxSlice(c.s));
        }
    }.f), "");

    {
        const out_can = try gpa.alloc(u16, can.len + 16);

        defer gpa.free(out_can);

        printRow("zsimd_utf", "utf8_to_utf16_canada", can.len, try runBench(io, can.len, U16Ctx{ .src = can, .dst = out_can }, struct {
            fn f(c: U16Ctx) !u64 {
                return try Utf.utf8ToUtf16Le(blackBoxSlice(c.src), c.dst);
            }
        }.f), "");

        const out_cjk = try gpa.alloc(u16, cjk.len + 16);

        defer gpa.free(out_cjk);

        const w16 = try Utf.utf8ToUtf16Le(cjk, out_cjk);

        printRow("zsimd_utf", "utf8_to_utf16_cjk", cjk.len, try runBench(io, cjk.len, U16Ctx{ .src = cjk, .dst = out_cjk }, struct {
            fn f(c: U16Ctx) !u64 {
                return try Utf.utf8ToUtf16Le(blackBoxSlice(c.src), c.dst);
            }
        }.f), "");

        const back_cjk = try gpa.alloc(u8, w16 * 3 + 16);

        defer gpa.free(back_cjk);

        printRow("zsimd_utf", "utf16_to_utf8_cjk", w16 * 2, try runBench(io, w16 * 2, U16ToU8Ctx{ .src = out_cjk[0..w16], .dst = back_cjk }, struct {
            fn f(c: U16ToU8Ctx) !u64 {
                return try Utf.utf16LeToUtf8(c.src, blackBoxMutSlice(c.dst));
            }
        }.f), "");

        const out32 = try gpa.alloc(u32, can.len + 16);

        defer gpa.free(out32);

        printRow("zsimd_utf", "utf8_to_utf32_canada", can.len, try runBench(io, can.len, U32Ctx{ .src = can, .dst = out32 }, struct {
            fn f(c: U32Ctx) !u64 {
                return try Utf.utf8ToUtf32(blackBoxSlice(c.src), c.dst);
            }
        }.f), "");
    }

    {
        const bin = try gpa.alloc(u8, 1024 * 1024);

        defer gpa.free(bin);

        var rng: u64 = 0x1122334455667788;
        var i: usize = 0;

        while (i < bin.len) : (i += 8) {
            const v = splitmix64(&rng);

            @memcpy(bin[i..][0..8], std.mem.asBytes(&v));
        }

        const b64_buf = try gpa.alloc(u8, zsimd.encoding.base64EncodeLen(bin.len) + 64);

        defer gpa.free(b64_buf);

        const enc = try Enc.base64Encode(bin, b64_buf, false);
        const dec_buf = try gpa.alloc(u8, bin.len + 64);

        defer gpa.free(dec_buf);

        printRow("zsimd_b64", "encode_1mb", bin.len, try runBench(io, bin.len, CopyCtx{ .src = bin, .dst = b64_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return (try Enc.base64Encode(blackBoxSlice(c.src), c.dst, false)).len;
            }
        }.f), "");

        printRow("stdlib_b64", "encode_1mb", bin.len, try runBench(io, bin.len, CopyCtx{ .src = bin, .dst = b64_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return std.base64.standard.Encoder.encode(c.dst, blackBoxSlice(c.src)).len;
            }
        }.f), "");

        printRow("zsimd_b64", "decode_1mb", enc.len, try runBench(io, enc.len, CopyCtx{ .src = enc, .dst = dec_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return (try Enc.base64Decode(blackBoxSlice(c.src), c.dst, false)).len;
            }
        }.f), "");

        printRow("stdlib_b64", "decode_1mb", enc.len, try runBench(io, enc.len, CopyCtx{ .src = enc, .dst = dec_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                const s = blackBoxSlice(c.src);
                const len = try std.base64.standard.Decoder.calcSizeForSlice(s);

                try std.base64.standard.Decoder.decode(c.dst[0..len], s);

                return len;
            }
        }.f), "");

        const hex_buf = try gpa.alloc(u8, bin.len * 2 + 16);

        defer gpa.free(hex_buf);

        const hex_s = try Enc.hexEncode(bin, hex_buf, false);

        printRow("zsimd_hex", "hex_encode_1mb", bin.len, try runBench(io, bin.len, CopyCtx{ .src = bin, .dst = hex_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return (try Enc.hexEncode(blackBoxSlice(c.src), c.dst, false)).len;
            }
        }.f), "");

        printRow("zsimd_hex", "hex_decode_2mb", hex_s.len, try runBench(io, hex_s.len, CopyCtx{ .src = hex_s, .dst = dec_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return (try Enc.hexDecode(blackBoxSlice(c.src), c.dst)).len;
            }
        }.f), "");
    }

    std.debug.print("\n--- Pure Zig SIMD: StringZilla Primitives ---\n", .{});
    {
        printRow("zsimd_bytes", "count_newlines_gsoc", gsoc.len, try runBench(io, gsoc.len, SliceCtx{ .s = gsoc }, struct {
            fn f(c: SliceCtx) !u64 {
                return Bytes.countScalar(blackBoxSlice(c.s), '\n');
            }
        }.f), "");

        const line_offsets = try gpa.alloc(u32, 200_000);

        defer gpa.free(line_offsets);

        const LineCtx = struct { s: []const u8, out: []u32 };

        printRow("zsimd_bytes", "build_line_offsets_gsoc", gsoc.len, try runBench(io, gsoc.len, LineCtx{ .s = gsoc, .out = line_offsets }, struct {
            fn f(c: LineCtx) !u64 {
                return Bytes.buildLineOffsets(blackBoxSlice(c.s), '\n', c.out);
            }
        }.f), "");

        const FindSubCtx = struct { s: []const u8, n: []const u8 };

        printRow("zsimd_bytes", "find_substr_gsoc_miss", gsoc.len, try runBench(io, gsoc.len, FindSubCtx{ .s = gsoc, .n = "\x01\x02zxc_never_exists" }, struct {
            fn f(c: FindSubCtx) !u64 {
                return Bytes.indexOf(blackBoxSlice(c.s), 0, c.n) orelse 0;
            }
        }.f), "");

        printRow("stdlib_mem", "find_substr_gsoc_miss", gsoc.len, try runBench(io, gsoc.len, FindSubCtx{ .s = gsoc, .n = "\x01\x02zxc_never_exists" }, struct {
            fn f(c: FindSubCtx) !u64 {
                return std.mem.indexOf(u8, blackBoxSlice(c.s), c.n) orelse 0;
            }
        }.f), "");

        const tw_needle = "\"is_translator\"";

        printRow("zsimd_bytes", "find_substr_twitter_all", tw.len, try runBench(io, tw.len, FindSubCtx{ .s = tw, .n = tw_needle }, struct {
            fn f(c: FindSubCtx) !u64 {
                const hay = blackBoxSlice(c.s);
                var pos: usize = 0;
                var cnt: u64 = 0;

                while (Bytes.indexOf(hay, pos, c.n)) |idx| {
                    cnt += 1;
                    pos = idx + c.n.len;
                }

                return cnt;
            }
        }.f), "");

        printRow("stdlib_mem", "find_substr_twitter_all", tw.len, try runBench(io, tw.len, FindSubCtx{ .s = tw, .n = tw_needle }, struct {
            fn f(c: FindSubCtx) !u64 {
                const hay = blackBoxSlice(c.s);
                var pos: usize = 0;
                var cnt: u64 = 0;

                while (std.mem.indexOfPos(u8, hay, pos, c.n)) |idx| {
                    cnt += 1;
                    pos = idx + c.n.len;
                }

                return cnt;
            }
        }.f), "");

        const bset = zsimd.bytes.ByteSet.init("{}[]:,");
        const BSetCtx = struct { s: []const u8, set: *const zsimd.bytes.ByteSet };

        printRow("zsimd_bytes", "find_byteset_twitter", tw.len, try runBench(io, tw.len, BSetCtx{ .s = tw, .set = &bset }, struct {
            fn f(c: BSetCtx) !u64 {
                const hay = blackBoxSlice(c.s);
                var pos: usize = 0;
                var cnt: u64 = 0;

                while (Bytes.findAnyBitset(hay, pos, c.set)) |idx| {
                    cnt += 1;
                    pos = idx + 1;
                }

                return cnt;
            }
        }.f), "");

        const lower_dst = try gpa.alloc(u8, tw.len);

        defer gpa.free(lower_dst);

        printRow("zsimd_bytes", "to_lower_ascii_twitter", tw.len, try runBench(io, tw.len, CopyCtx{ .src = tw, .dst = lower_dst }, struct {
            fn f(c: CopyCtx) !u64 {
                return Bytes.toLowerAscii(blackBoxSlice(c.src), c.dst).len;
            }
        }.f), "");
    }

    std.debug.print("\n--- Pure Zig SIMD: rapidhash & SWAR Keywords ---\n", .{});
    {
        const hbuf = try gpa.alloc(u8, 1024 * 1024);

        defer gpa.free(hbuf);

        var rng: u64 = 0xabcdef0123456789;
        var i: usize = 0;

        while (i < hbuf.len) : (i += 8) {
            const v = splitmix64(&rng);

            @memcpy(hbuf[i..][0..8], std.mem.asBytes(&v));
        }

        const HashCtx = struct { s: []const u8, klen: usize };

        for ([_]usize{ 8, 16, 32 }) |klen| {
            const label = switch (klen) {
                8 => "short_8B",
                16 => "short_16B",
                else => "short_32B",
            };

            printRow("zsimd_hash", label, 65536, try runBench(io, 65536, HashCtx{ .s = hbuf, .klen = klen }, struct {
                fn f(c: HashCtx) !u64 {
                    const ptr = blackBoxPtr([*]const u8, c.s.ptr);
                    const count = 65536 / c.klen;
                    var acc: u64 = 0;

                    for (0..count) |idx| {
                        const h = hash.rapidhash(ptr[idx * c.klen ..][0..c.klen]);

                        std.mem.doNotOptimizeAway(&h);

                        acc ^= h;
                    }

                    return acc;
                }
            }.f), "");
        }

        printRow("stdlib_wyhash", "short_16B", 65536, try runBench(io, 65536, SliceCtx{ .s = hbuf }, struct {
            fn f(c: SliceCtx) !u64 {
                const ptr = blackBoxPtr([*]const u8, c.s.ptr);
                const count = 65536 / 16;
                var acc: u64 = 0;

                for (0..count) |idx| {
                    const h = std.hash.Wyhash.hash(0, ptr[idx * 16 ..][0..16]);

                    std.mem.doNotOptimizeAway(&h);

                    acc ^= h;
                }

                return acc;
            }
        }.f), "");

        printRow("zsimd_hash", "bulk_64kb", 65536, try runBench(io, 65536, SliceCtx{ .s = hbuf[0..65536] }, struct {
            fn f(c: SliceCtx) !u64 {
                return hash.rapidhash(blackBoxSlice(c.s));
            }
        }.f), "");

        printRow("zsimd_hash", "bulk_1mb", hbuf.len, try runBench(io, hbuf.len, SliceCtx{ .s = hbuf }, struct {
            fn f(c: SliceCtx) !u64 {
                return hash.rapidhash(blackBoxSlice(c.s));
            }
        }.f), "");

        printRow("stdlib_wyhash", "bulk_1mb", hbuf.len, try runBench(io, hbuf.len, SliceCtx{ .s = hbuf }, struct {
            fn f(c: SliceCtx) !u64 {
                return std.hash.Wyhash.hash(0, blackBoxSlice(c.s));
            }
        }.f), "");

        // SWAR keywords benchmark (65,536 mixed tokens in flat 16B padded arena)
        const kw_samples = [_][]const u8{
            "const",    "fn",       "return",   "struct",   "switch",   "if",
            "else",     "comptime", "myIdent1", "fooBar",   "varName",  "import",
            "export",   "inline",   "while",    "continue",
        };

        const num_toks: usize = 4096;
        const tok_buf = try gpa.alloc(u8, num_toks * 16);

        defer gpa.free(tok_buf);

        var tok_lens = try gpa.alloc(u8, num_toks);

        defer gpa.free(tok_lens);

        var tot_kw_bytes: usize = 0;

        for (0..num_toks) |idx| {
            const w = kw_samples[(idx * 7 + 3) % kw_samples.len];

            @memset(tok_buf[idx * 16 ..][0..16], 0);
            @memcpy(tok_buf[idx * 16 ..][0..w.len], w);

            tok_lens[idx] = @intCast(w.len);
            tot_kw_bytes += w.len;
        }

        const KwCtx = struct { buf: []const u8, lens: []const u8 };

        printRow("zsimd_kw", "swar_keywords_4k", tot_kw_bytes, try runBench(io, tot_kw_bytes, KwCtx{ .buf = tok_buf, .lens = tok_lens }, struct {
            fn f(c: KwCtx) !u64 {
                const base = blackBoxPtr([*]const u8, c.buf.ptr);
                var acc: u64 = 0;

                for (0..c.lens.len) |idx| {
                    if (keywords.matchKeywordFast8(base + idx * 16, c.lens[idx])) |kw| {
                        acc +%= @intFromEnum(kw);
                    }
                }

                return acc;
            }
        }.f), "");

        printRow("zsimd_kw", "baseline_keywords_4k", tot_kw_bytes, try runBench(io, tot_kw_bytes, KwCtx{ .buf = tok_buf, .lens = tok_lens }, struct {
            fn f(c: KwCtx) !u64 {
                const base = blackBoxPtr([*]const u8, c.buf.ptr);
                var acc: u64 = 0;

                for (0..c.lens.len) |idx| {
                    if (keywords.matchKeywordBaseline((base + idx * 16)[0..c.lens[idx]])) |kw| {
                        acc +%= @intFromEnum(kw);
                    }
                }

                return acc;
            }
        }.f), "");
    }

    std.debug.print("\n--- Pure Zig SIMD: fast_float & Dragonbox ---\n", .{});

    {
        var toks: std.ArrayList([]const u8) = .empty;

        defer toks.deinit(gpa);

        var tok_bytes: usize = 0;
        var pos: usize = 0;

        while (pos < can.len) {
            const c = can[pos];

            if (c == '-' or (c >= '0' and c <= '9')) {
                const s = pos;

                while (pos < can.len) {
                    const ch = can[pos];

                    if ((ch >= '0' and ch <= '9') or ch == '-' or ch == '+' or ch == '.' or ch == 'e' or ch == 'E') {
                        pos += 1;
                    } else break;
                }

                try toks.append(gpa, can[s..pos]);

                tok_bytes += (pos - s);
            } else {
                pos += 1;
            }
        }

        const floats = try gpa.alloc(f64, toks.items.len);

        defer gpa.free(floats);

        for (toks.items, 0..) |t, idx| {
            floats[idx] = try float_parse.parseF64(t);
        }

        const ToksCtx = struct { items: []const []const u8 };
        const FloatsCtx = struct { items: []const f64 };
        const note_buf = try std.fmt.allocPrint(gpa, "n={d}", .{toks.items.len});

        defer gpa.free(note_buf);

        printRow("zsimd_float", "parse_canada_floats", tok_bytes, try runBench(io, tok_bytes, ToksCtx{ .items = toks.items }, struct {
            fn f(c: ToksCtx) !u64 {
                var acc: u64 = 0;

                for (c.items) |t| {
                    const v = try float_parse.parseF64(blackBoxSlice(t));

                    acc ^= @as(u64, @bitCast(v));
                }

                return acc;
            }
        }.f), note_buf);

        printRow("stdlib_float", "parse_canada_floats", tok_bytes, try runBench(io, tok_bytes, ToksCtx{ .items = toks.items }, struct {
            fn f(c: ToksCtx) !u64 {
                var acc: u64 = 0;

                for (c.items) |t| {
                    const v = try std.fmt.parseFloat(f64, blackBoxSlice(t));
                    acc ^= @as(u64, @bitCast(v));
                }

                return acc;
            }
        }.f), note_buf);

        printRow("zsimd_dbox", "format_canada_floats", tok_bytes, try runBench(io, tok_bytes, FloatsCtx{ .items = floats }, struct {
            fn f(c: FloatsCtx) !u64 {
                var out: [64]u8 = undefined;
                var total: u64 = 0;

                for (c.items) |v| {
                    total += dragonbox.f64ToChars(blackBoxPtr(f64, v), &out).len;
                }

                return total;
            }
        }.f), note_buf);

        printRow("stdlib_fmt", "format_canada_floats", tok_bytes, try runBench(io, tok_bytes, FloatsCtx{ .items = floats }, struct {
            fn f(c: FloatsCtx) !u64 {
                var out: [64]u8 = undefined;
                var total: u64 = 0;

                for (c.items) |v| {
                    const s = try std.fmt.bufPrint(&out, "{d}", .{blackBoxPtr(f64, v)});
                    total += s.len;
                }

                return total;
            }
        }.f), note_buf);
    }

    std.debug.print("\n--- Pure Zig SIMD: Vectorized PRNG (Xoshiro256++) ---\n", .{});

    {
        const rand_buf = try gpa.alloc(u8, 1024 * 1024);

        defer gpa.free(rand_buf);

        const Rng4Ctx = struct { gen: *prng.Xoshiro256PlusPlus4, buf: []u8 };
        const Rng8Ctx = struct { gen: *prng.Xoshiro256PlusPlus8, buf: []u8 };
        const RngStdCtx = struct { gen: *std.Random.Xoshiro256, buf: []u8 };
        var rng4 = prng.Xoshiro256PlusPlus4.init(0xdeadbeefcafebabe);
        var rng8 = prng.Xoshiro256PlusPlus8.init(0xdeadbeefcafebabe);
        var rng_std = std.Random.Xoshiro256.init(0xdeadbeefcafebabe);

        printRow("zsimd_prng", "xoshiro4x_fill_1mb", rand_buf.len, try runBench(io, rand_buf.len, Rng4Ctx{ .gen = &rng4, .buf = rand_buf }, struct {
            fn f(c: Rng4Ctx) !u64 {
                const dst = blackBoxMutSlice(c.buf);

                c.gen.fillBytes(dst);

                return dst[0] ^ dst[dst.len - 1];
            }
        }.f), "");

        printRow("zsimd_prng", "xoshiro8x_fill_1mb", rand_buf.len, try runBench(io, rand_buf.len, Rng8Ctx{ .gen = &rng8, .buf = rand_buf }, struct {
            fn f(c: Rng8Ctx) !u64 {
                const dst = blackBoxMutSlice(c.buf);

                c.gen.fillBytes(dst);

                return dst[0] ^ dst[dst.len - 1];
            }
        }.f), "");

        printRow("stdlib_prng", "xoshiro1x_fill_1mb", rand_buf.len, try runBench(io, rand_buf.len, RngStdCtx{ .gen = &rng_std, .buf = rand_buf }, struct {
            fn f(c: RngStdCtx) !u64 {
                const dst = blackBoxMutSlice(c.buf);

                c.gen.fill(dst);

                return dst[0] ^ dst[dst.len - 1];
            }
        }.f), "");
    }
}
