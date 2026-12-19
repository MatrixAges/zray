const std = @import("std");
const zsimd = @import("zsimd");
const deflate = zsimd.deflate;
const checksum = deflate.checksum;
const flate = std.compress.flate;

fn toStdContainer(container: deflate.Container) flate.Container {
    return switch (container) {
        .raw => .raw,
        .zlib => .zlib,
        .gzip => .gzip,
    };
}

fn stdCompress(
    allocator: std.mem.Allocator,
    input: []const u8,
    container: deflate.Container,
    options: flate.Compress.Options,
) ![]u8 {
    var output = try std.Io.Writer.Allocating.initCapacity(allocator, 4096);

    defer output.deinit();

    const window_buf = try allocator.alloc(u8, flate.max_window_len);

    defer allocator.free(window_buf);

    var comp = try flate.Compress.init(&output.writer, window_buf, toStdContainer(container), options);

    try comp.writer.writeAll(input);
    try comp.finish();

    return try output.toOwnedSlice();
}

fn stdDecompress(
    allocator: std.mem.Allocator,
    compressed: []const u8,
    container: deflate.Container,
) ![]u8 {
    var in: std.Io.Reader = .fixed(compressed);

    switch (container) {
        .raw, .zlib => {
            var aw: std.Io.Writer.Allocating = .init(allocator);

            errdefer aw.deinit();

            var decomp: flate.Decompress = .init(&in, toStdContainer(container), &.{});

            _ = decomp.reader.streamRemaining(&aw.writer) catch |err| switch (err) {
                error.ReadFailed => return decomp.err orelse error.ReadFailed,
                else => |e| return e,
            };

            try std.testing.expectEqual(in.end, in.seek);

            const out = try aw.toOwnedSlice();

            errdefer allocator.free(out);

            if (container == .zlib) {
                try std.testing.expectEqual(
                    std.hash.Adler32.hash(out),
                    decomp.container_metadata.zlib.adler,
                );
            }

            return out;
        },
        .gzip => {
            try std.testing.expect(compressed.len > 0);

            var combined: std.ArrayList(u8) = .empty;

            errdefer combined.deinit(allocator);

            var member_aw: std.Io.Writer.Allocating = .init(allocator);

            defer member_aw.deinit();

            while (in.seek < in.end) {
                member_aw.clearRetainingCapacity();

                var decomp: flate.Decompress = .init(&in, .gzip, &.{});

                _ = decomp.reader.streamRemaining(&member_aw.writer) catch |err| switch (err) {
                    error.ReadFailed => return decomp.err orelse error.ReadFailed,
                    else => |e| return e,
                };

                const member = member_aw.written();

                try std.testing.expectEqual(
                    std.hash.Crc32.hash(member),
                    decomp.container_metadata.gzip.crc,
                );

                try std.testing.expectEqual(
                    @as(u32, @truncate(member.len)),
                    decomp.container_metadata.gzip.count,
                );

                try combined.appendSlice(allocator, member);
            }

            return try combined.toOwnedSlice(allocator);
        },
    }
}

const TestBitWriter = struct {
    list: std.ArrayList(u8) = .empty,
    bitbuf: u64 = 0,
    bitcount: u6 = 0,
    fn deinit(self: *TestBitWriter, allocator: std.mem.Allocator) void {
        self.list.deinit(allocator);
    }
    fn writeBits(self: *TestBitWriter, allocator: std.mem.Allocator, val: u64, nbits: u6) !void {
        const mask: u64 = if (nbits == 64) std.math.maxInt(u64) else (@as(u64, 1) << nbits) - 1;
        self.bitbuf |= (val & mask) << self.bitcount;
        self.bitcount += nbits;

        while (self.bitcount >= 8) {
            try self.list.append(allocator, @truncate(self.bitbuf));
            self.bitbuf >>= 8;
            self.bitcount -= 8;
        }
    }
    fn writeHuffCode(self: *TestBitWriter, allocator: std.mem.Allocator, msb_code: u16, len: u4) !void {
        const rev16: u16 = @bitReverse(msb_code);
        const lsb_code: u16 = rev16 >> @intCast(16 - @as(u5, len));

        try self.writeBits(allocator, lsb_code, len);
    }
    fn alignToByte(self: *TestBitWriter, allocator: std.mem.Allocator) !void {
        if (self.bitcount > 0) {
            try self.list.append(allocator, @truncate(self.bitbuf));

            self.bitbuf = 0;
            self.bitcount = 0;
        }
    }
    fn toOwnedSlice(self: *TestBitWriter, allocator: std.mem.Allocator) ![]u8 {
        try self.alignToByte(allocator);

        return try self.list.toOwnedSlice(allocator);
    }
};

fn makeMixedJson(allocator: std.mem.Allocator, target_len: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, "{\"items\":[");

    var i: usize = 0;

    while (out.items.len < target_len) : (i += 1) {
        if (i > 0) try out.append(allocator, ',');

        var buf: [160]u8 = undefined;

        const entry = std.fmt.bufPrint(
            &buf,
            "{{\"id\":{d},\"tag\":\"alpha_{d}\",\"active\":{s},\"score\":{d}.{d}}}",
            .{
                i,
                i % 17,
                if (i % 3 == 0) "true" else "false",
                (i * 37) % 1000,
                (i * 13) % 100,
            },
        ) catch unreachable;

        try out.appendSlice(allocator, entry);
    }

    try out.appendSlice(allocator, "]}");

    return try out.toOwnedSlice(allocator);
}

fn makePeriodic(allocator: std.mem.Allocator, pattern: []const u8, total_len: usize) ![]u8 {
    const out = try allocator.alloc(u8, total_len);
    var pos: usize = 0;

    while (pos < total_len) {
        const take = @min(pattern.len, total_len - pos);

        @memcpy(out[pos..][0..take], pattern[0..take]);

        pos += take;
    }

    return out;
}

fn makeRandom(allocator: std.mem.Allocator, len: usize, seed: u64) ![]u8 {
    const out = try allocator.alloc(u8, len);
    var prng = std.Random.DefaultPrng.init(seed);

    prng.random().bytes(out);

    return out;
}

fn makeMultiBlockPayload(allocator: std.mem.Allocator) ![]u8 {
    const part_json = try makeMixedJson(allocator, 50 * 1024);

    defer allocator.free(part_json);

    const part_rand = try makeRandom(allocator, 68 * 1024, 0xCAFE_BABE_1234_5678);

    defer allocator.free(part_rand);

    const part_per = try makePeriodic(allocator, "zsimd_deflate_block_boundary_0123456789\n", 42 * 1024);

    defer allocator.free(part_per);

    const out = try allocator.alloc(u8, part_json.len + part_rand.len + part_per.len);

    @memcpy(out[0..part_json.len], part_json);
    @memcpy(out[part_json.len..][0..part_rand.len], part_rand);
    @memcpy(out[part_json.len + part_rand.len ..][0..part_per.len], part_per);

    return out;
}

fn fillFuzzPayload(buf: []u8, rng: std.Random, profile: usize) void {
    if (buf.len == 0) return;

    switch (profile % 5) {
        0 => {
            const b = rng.int(u8);

            @memset(buf, b);
        },
        1 => {
            var pat: [16]u8 = undefined;
            const pat_len = rng.intRangeAtMost(usize, 1, pat.len);

            rng.bytes(pat[0..pat_len]);

            var pos: usize = 0;

            while (pos < buf.len) {
                const take = @min(pat_len, buf.len - pos);

                @memcpy(buf[pos..][0..take], pat[0..take]);

                pos += take;
            }
        },
        2 => {
            const alphabet_len = rng.intRangeAtMost(usize, 2, 16);
            var alphabet: [16]u8 = undefined;

            rng.bytes(alphabet[0..alphabet_len]);

            for (buf) |*dst| {
                const r = rng.uintLessThan(usize, alphabet_len * alphabet_len);
                const idx = if (r < alphabet_len) r else r % @min(alphabet_len, 4);

                dst.* = alphabet[idx];
            }
        },
        3 => {
            const tokens = [_][]const u8{
                "{\"k\":",
                "\"val\",",
                "\"n\":123,",
                "true,",
                "false,",
                "[1,2,3],",
                "\n",
            };

            var pos: usize = 0;

            while (pos < buf.len) {
                const tok = tokens[rng.uintLessThan(usize, tokens.len)];
                const take = @min(tok.len, buf.len - pos);

                @memcpy(buf[pos..][0..take], tok[0..take]);

                pos += take;
            }
        },
        4 => {
            rng.bytes(buf);
        },
        else => unreachable,
    }
}

fn verifyChecksumsForSlice(slice: []const u8) !void {
    const expected_adler = std.hash.Adler32.hash(slice);

    try std.testing.expectEqual(expected_adler, checksum.adler32Scalar(1, slice));
    try std.testing.expectEqual(expected_adler, deflate.adler32(slice));
    try std.testing.expectEqual(expected_adler, deflate.adler32Update(1, slice));

    const expected_crc = std.hash.Crc32.hash(slice);

    try std.testing.expectEqual(expected_crc, checksum.crc32Scalar(0, slice));
    try std.testing.expectEqual(expected_crc, deflate.crc32(slice));
    try std.testing.expectEqual(expected_crc, deflate.crc32Update(0, slice));
}

test "checksums: Adler-32 and CRC-32 parity across lengths, alignments 0..15, and multi-chunk updates" {
    const allocator = std.testing.allocator;
    const max_len: usize = 100_000;
    const backing = try allocator.alloc(u8, max_len + 16);

    defer allocator.free(backing);

    var prng = std.Random.DefaultPrng.init(0xA1E4_C8C3_2026_0001);

    prng.random().bytes(backing);

    // Lengths 0..130 across all alignments 0..15
    for (0..131) |len| {
        for (0..16) |al| {
            try verifyChecksumsForSlice(backing[al .. al + len]);
        }
    }

    // Adler nmax boundary lengths 5551..5555, 16384, 100000 across all alignments 0..15
    const special_lens = [_]usize{ 5551, 5552, 5553, 5554, 5555, 16384, 100_000 };

    for (special_lens) |len| {
        for (0..16) |al| {
            try verifyChecksumsForSlice(backing[al .. al + len]);
        }
    }

    // Multi-chunk incremental updates across irregular and SIMD/nmax-crossing boundaries
    const chunk_schedules = [_][]const usize{
        &.{ 0, 1, 0, 7, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129, 5551, 5552, 5553 },
        &.{ 3, 13, 29, 47, 101, 511, 2048, 5550, 9999 },
        &.{ 64, 128, 256, 512, 1024, 4096, 16384 },
    };

    for (chunk_schedules, 0..) |sched, s_idx| {
        const total = backing[s_idx .. s_idx + 100_000];
        var adler_simd: u32 = 1;
        var adler_scal: u32 = 1;
        var adler_std = std.hash.Adler32{};
        var crc_simd: u32 = 0;
        var crc_scal: u32 = 0;
        var crc_std = std.hash.Crc32.init();
        var off: usize = 0;
        var k: usize = 0;

        while (off < total.len) : (k += 1) {
            const step = @min(sched[k % sched.len], total.len - off);
            const chunk = total[off .. off + step];
            adler_simd = deflate.adler32Update(adler_simd, chunk);
            adler_scal = checksum.adler32Scalar(adler_scal, chunk);

            adler_std.update(chunk);

            crc_simd = deflate.crc32Update(crc_simd, chunk);
            crc_scal = checksum.crc32Scalar(crc_scal, chunk);

            crc_std.update(chunk);

            try std.testing.expectEqual(adler_std.adler, adler_simd);
            try std.testing.expectEqual(adler_std.adler, adler_scal);
            try std.testing.expectEqual(crc_std.final(), crc_simd);
            try std.testing.expectEqual(crc_std.final(), crc_scal);

            off += step;
        }

        try std.testing.expectEqual(std.hash.Adler32.hash(total), adler_simd);
        try std.testing.expectEqual(std.hash.Crc32.hash(total), crc_simd);
    }
}

test "interop: zsimd compress (levels 0,1,3,6,9,12,-1) -> std.compress.flate & zsimd decompress" {
    const allocator = std.testing.allocator;
    const rle = try allocator.alloc(u8, 8192);

    defer allocator.free(rle);
    @memset(rle, 0x41);

    const json_payload = try makeMixedJson(allocator, 10 * 1024);

    defer allocator.free(json_payload);

    const periodic = try makePeriodic(allocator, "abcd1234", 8 * 2048);

    defer allocator.free(periodic);

    const rand_16k = try makeRandom(allocator, 16 * 1024, 0x5555_AAAA_1111_9999);

    defer allocator.free(rand_16k);

    const multi_block = try makeMultiBlockPayload(allocator);

    defer allocator.free(multi_block);

    try std.testing.expect(multi_block.len > 140 * 1024);

    const payloads = [_][]const u8{
        "",
        "x",
        rle,
        json_payload,
        periodic,
        rand_16k,
        multi_block,
    };

    const levels = [_]i32{ 0, 1, 3, 6, 9, 12, -1 };
    const containers = [_]deflate.Container{ .raw, .zlib, .gzip };

    for (payloads) |payload| {
        const exact_buf = try allocator.alloc(u8, payload.len);

        defer allocator.free(exact_buf);

        for (containers) |container| {
            for (levels) |level| {
                const compressed = try deflate.compress(allocator, payload, container, level);

                defer allocator.free(compressed);

                try std.testing.expect(compressed.len <= deflate.compressBound(payload.len, container));

                // Cross-check with std.compress.flate.Decompress
                const std_out = try stdDecompress(allocator, compressed, container);

                defer allocator.free(std_out);

                try std.testing.expectEqualSlices(u8, payload, std_out);

                // Round-trip with zsimd allocating decompress
                const z_out = try deflate.decompress(allocator, compressed, container, payload.len + 64);

                defer allocator.free(z_out);

                try std.testing.expectEqualSlices(u8, payload, z_out);

                // Round-trip with zsimd decompressInto (exact output capacity)
                const n = try deflate.decompressInto(compressed, exact_buf, container);

                try std.testing.expectEqual(payload.len, n);
                try std.testing.expectEqualSlices(u8, payload, exact_buf);
            }
        }
    }

    // Exercise container-specific wrappers explicitly
    for (levels[0..6]) |level| {
        const raw_c = try deflate.compressRaw(allocator, json_payload, level);

        defer allocator.free(raw_c);

        const raw_d = try deflate.decompressRaw(allocator, raw_c, json_payload.len);

        defer allocator.free(raw_d);

        try std.testing.expectEqualSlices(u8, json_payload, raw_d);

        const zlib_c = try deflate.compressZlib(allocator, json_payload, level);

        defer allocator.free(zlib_c);

        const zlib_d = try deflate.decompressZlib(allocator, zlib_c, json_payload.len);

        defer allocator.free(zlib_d);

        try std.testing.expectEqualSlices(u8, json_payload, zlib_d);

        const gzip_c = try deflate.compressGzip(allocator, json_payload, level);

        defer allocator.free(gzip_c);

        const gzip_d = try deflate.decompressGzip(allocator, gzip_c, json_payload.len);

        defer allocator.free(gzip_d);

        try std.testing.expectEqualSlices(u8, json_payload, gzip_d);

        var out_buf: [12 * 1024]u8 = undefined;
        var comp_buf: [14 * 1024]u8 = undefined;
        const rc_len = try deflate.compressRawInto(json_payload, &comp_buf, level);
        const rd_len = try deflate.decompressRawInto(comp_buf[0..rc_len], &out_buf);

        try std.testing.expectEqualSlices(u8, json_payload, out_buf[0..rd_len]);

        const zc_len = try deflate.compressZlibInto(json_payload, &comp_buf, level);
        const zd_len = try deflate.decompressZlibInto(comp_buf[0..zc_len], &out_buf);

        try std.testing.expectEqualSlices(u8, json_payload, out_buf[0..zd_len]);

        const gc_len = try deflate.compressGzipInto(json_payload, &comp_buf, level);
        const gd_len = try deflate.decompressGzipInto(comp_buf[0..gc_len], &out_buf);

        try std.testing.expectEqualSlices(u8, json_payload, out_buf[0..gd_len]);
    }
}

test "interop: std.compress.flate.Compress (levels 1,4,6,9) -> zsimd decompress & decompressInto" {
    const allocator = std.testing.allocator;
    const rle = try allocator.alloc(u8, 8192);

    defer allocator.free(rle);
    @memset(rle, 0x41);

    const json_payload = try makeMixedJson(allocator, 10 * 1024);

    defer allocator.free(json_payload);

    const periodic = try makePeriodic(allocator, "abcd1234", 8 * 2048);

    defer allocator.free(periodic);

    const rand_16k = try makeRandom(allocator, 16 * 1024, 0x9E37_79B9_7F4A_7C15);

    defer allocator.free(rand_16k);

    const multi_block = try makeMultiBlockPayload(allocator);

    defer allocator.free(multi_block);

    const payloads = [_][]const u8{
        "",
        "x",
        rle,
        json_payload,
        periodic,
        rand_16k,
        multi_block,
    };

    const std_levels = [_]flate.Compress.Options{
        .level_1,
        .level_4,
        .level_6,
        .level_9,
    };

    const containers = [_]deflate.Container{ .raw, .zlib, .gzip };

    for (payloads) |payload| {
        const exact_buf = try allocator.alloc(u8, payload.len);

        defer allocator.free(exact_buf);

        for (containers) |container| {
            for (std_levels) |opts| {
                const compressed = try stdCompress(allocator, payload, container, opts);

                defer allocator.free(compressed);

                const z_out = try deflate.decompress(allocator, compressed, container, payload.len + 128);

                defer allocator.free(z_out);

                try std.testing.expectEqualSlices(u8, payload, z_out);

                const written = try deflate.decompressInto(compressed, exact_buf, container);

                try std.testing.expectEqual(payload.len, written);
                try std.testing.expectEqualSlices(u8, payload, exact_buf);
            }
        }
    }
}

test "differential fuzz: 200 PRNG cases across sizes 0..16384, entropy profiles, compressBound, and std interop" {
    const allocator = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xD1FF_F022_2026_0200);
    const rng = prng.random();
    const max_src = 16384;
    const src_storage = try allocator.alloc(u8, max_src);

    defer allocator.free(src_storage);

    const comp_bound_max = deflate.compressBound(max_src, .gzip);
    const comp_buf = try allocator.alloc(u8, comp_bound_max);

    defer allocator.free(comp_buf);

    const out_buf = try allocator.alloc(u8, max_src);

    defer allocator.free(out_buf);

    const containers = [_]deflate.Container{ .raw, .zlib, .gzip };
    const levels = [_]i32{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, -1 };

    for (0..200) |case_idx| {
        const len: usize = switch (case_idx) {
            0 => 0,
            1 => 1,
            2 => 2,
            3 => 3,
            4 => 4,
            5 => max_src,
            else => rng.intRangeAtMost(usize, 0, max_src),
        };

        const src = src_storage[0..len];

        fillFuzzPayload(src, rng, case_idx);

        const container = containers[case_idx % containers.len];
        const level = levels[case_idx % levels.len];
        const bound = deflate.compressBound(src.len, container);
        const written = try deflate.compressInto(src, comp_buf[0..bound], container, level);

        try std.testing.expect(written <= bound);

        const compressed = comp_buf[0..written];
        // 1. zsimd decompressInto (exact length)
        const dec_n = try deflate.decompressInto(compressed, out_buf[0..src.len], container);

        try std.testing.expectEqual(src.len, dec_n);
        try std.testing.expectEqualSlices(u8, src, out_buf[0..dec_n]);

        // 2. zsimd allocating decompress
        const dec_alloc = try deflate.decompress(allocator, compressed, container, src.len);

        defer allocator.free(dec_alloc);

        try std.testing.expectEqualSlices(u8, src, dec_alloc);

        // 3. std.compress.flate.Decompress differential check
        const std_dec = try stdDecompress(allocator, compressed, container);

        defer allocator.free(std_dec);

        try std.testing.expectEqualSlices(u8, src, std_dec);
    }
}

test "multi-member concatenated gzip streams (2..4 members via zsimd and std.compress.flate)" {
    const allocator = std.testing.allocator;
    const m0 = "first gzip member payload - repeated repeated repeated!";
    const m1 = "";
    const m2 = try makeMixedJson(allocator, 2048);

    defer allocator.free(m2);

    const m3 = try makeRandom(allocator, 1024, 0x4444_3333_2222_1111);

    defer allocator.free(m3);

    const members = [_][]const u8{ m0, m1, m2, m3 };

    // Case A: all members compressed by zsimd (2, 3, and 4 members)
    for ([_]usize{ 2, 3, 4 }) |count| {
        var stream: std.ArrayList(u8) = .empty;

        defer stream.deinit(allocator);

        var expected: std.ArrayList(u8) = .empty;

        defer expected.deinit(allocator);

        const z_levels = [_]i32{ 0, 1, 6, 9 };

        for (0..count) |i| {
            const gz = try deflate.compressGzip(allocator, members[i], z_levels[i]);

            defer allocator.free(gz);

            try stream.appendSlice(allocator, gz);
            try expected.appendSlice(allocator, members[i]);
        }

        const dec_z = try deflate.decompressGzip(allocator, stream.items, expected.items.len + 64);

        defer allocator.free(dec_z);

        try std.testing.expectEqualSlices(u8, expected.items, dec_z);

        const exact = try allocator.alloc(u8, expected.items.len);

        defer allocator.free(exact);

        const n = try deflate.decompressGzipInto(stream.items, exact);

        try std.testing.expectEqual(expected.items.len, n);
        try std.testing.expectEqualSlices(u8, expected.items, exact);

        const dec_std = try stdDecompress(allocator, stream.items, .gzip);

        defer allocator.free(dec_std);

        try std.testing.expectEqualSlices(u8, expected.items, dec_std);
    }

    // Case B: all members compressed by std.compress.flate (2..4 members)
    for ([_]usize{ 2, 3, 4 }) |count| {
        var stream: std.ArrayList(u8) = .empty;

        defer stream.deinit(allocator);

        var expected: std.ArrayList(u8) = .empty;

        defer expected.deinit(allocator);

        const std_opts = [_]flate.Compress.Options{ .level_1, .level_4, .level_6, .level_9 };

        for (0..count) |i| {
            const gz = try stdCompress(allocator, members[i], .gzip, std_opts[i]);

            defer allocator.free(gz);

            try stream.appendSlice(allocator, gz);
            try expected.appendSlice(allocator, members[i]);
        }

        const dec_z = try deflate.decompressGzip(allocator, stream.items, expected.items.len + 64);

        defer allocator.free(dec_z);

        try std.testing.expectEqualSlices(u8, expected.items, dec_z);

        const exact = try allocator.alloc(u8, expected.items.len);

        defer allocator.free(exact);

        const n = try deflate.decompressGzipInto(stream.items, exact);

        try std.testing.expectEqual(expected.items.len, n);
        try std.testing.expectEqualSlices(u8, expected.items, exact);
    }

    // Case C: mixed 4 members alternating zsimd and std.compress.flate
    {
        var stream: std.ArrayList(u8) = .empty;

        defer stream.deinit(allocator);

        var expected: std.ArrayList(u8) = .empty;

        defer expected.deinit(allocator);

        for (members, 0..) |m, i| {
            const gz = if (i % 2 == 0)
                try deflate.compressGzip(allocator, m, 6)
            else
                try stdCompress(allocator, m, .gzip, .level_6);

            defer allocator.free(gz);

            try stream.appendSlice(allocator, gz);
            try expected.appendSlice(allocator, m);
        }

        const dec_z = try deflate.decompressGzip(allocator, stream.items, expected.items.len);

        defer allocator.free(dec_z);

        try std.testing.expectEqualSlices(u8, expected.items, dec_z);

        const dec_std = try stdDecompress(allocator, stream.items, .gzip);

        defer allocator.free(dec_std);

        try std.testing.expectEqualSlices(u8, expected.items, dec_std);
    }
}

test "RFC negative matrix: truncated inputs, headers, flags, and trailers" {
    const allocator = std.testing.allocator;
    var scratch: [256]u8 = undefined;

    // Empty inputs across all containers
    for ([_]deflate.Container{ .raw, .zlib, .gzip }) |container| {
        try std.testing.expectError(error.TruncatedInput, deflate.decompressInto(&.{}, &scratch, container));
        try std.testing.expectError(error.TruncatedInput, deflate.decompress(allocator, &.{}, container, 256));
    }

    // Raw truncated stored & fixed blocks
    try std.testing.expectError(error.TruncatedInput, deflate.decompressRawInto(&.{ 0x01, 0x01, 0x00 }, &scratch));
    try std.testing.expectError(error.TruncatedInput, deflate.decompressRawInto(&.{ 0x01, 0x05, 0x00, 0xfa, 0xff, 'a', 'b' }, &scratch));
    try std.testing.expectError(error.TruncatedInput, deflate.decompressRawInto(&.{0x03}, &scratch));

    // Zlib truncated header & truncated trailer
    try std.testing.expectError(error.TruncatedInput, deflate.decompressZlibInto(&.{0x78}, &scratch));
    try std.testing.expectError(error.TruncatedInput, deflate.decompressZlibInto(&.{ 0x78, 0x9c, 0x03, 0x00, 0x00, 0x00 }, &scratch));
    // Zlib invalid CM, CINFO, FCHECK, and FDICT
    try std.testing.expectError(error.InvalidHeader, deflate.decompressZlibInto(&.{ 0x79, 0x94, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01 }, &scratch));
    try std.testing.expectError(error.InvalidHeader, deflate.decompressZlibInto(&.{ 0x88, 0x98, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01 }, &scratch));
    try std.testing.expectError(error.InvalidHeader, deflate.decompressZlibInto(&.{ 0x78, 0x9d, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01 }, &scratch));
    // 0x78bb % 31 == 0 with FDICT bit (0x20) set
    try std.testing.expectError(error.UnsupportedDictionary, deflate.decompressZlibInto(&.{ 0x78, 0xbb, 0x00, 0x00, 0x00, 0x01 }, &scratch));
    // Gzip truncated header, invalid magic, invalid method, reserved flags
    try std.testing.expectError(error.TruncatedInput, deflate.decompressGzipInto(&.{ 0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, &scratch));
    try std.testing.expectError(error.InvalidHeader, deflate.decompressGzipInto(&.{ 0x1f, 0x8a, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03 }, &scratch));
    try std.testing.expectError(error.InvalidHeader, deflate.decompressGzipInto(&.{ 0x1f, 0x8b, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03 }, &scratch));

    for ([_]u8{ 0x20, 0x40, 0x80 }) |bad_flag| {
        try std.testing.expectError(error.InvalidHeader, deflate.decompressGzipInto(&.{ 0x1f, 0x8b, 0x08, bad_flag, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03 }, &scratch));
    }

    // Valid gzip with FTEXT | FHCRC | FEXTRA | FNAME | FCOMMENT (0x1f)
    const msg = "hello gzip optional headers";
    const raw_msg = try deflate.compressRaw(allocator, msg, 6);

    defer allocator.free(raw_msg);

    var full_gz: std.ArrayList(u8) = .empty;

    defer full_gz.deinit(allocator);

    try full_gz.appendSlice(allocator, &.{ 0x1f, 0x8b, 0x08, 0x1f, 0x11, 0x22, 0x33, 0x44, 0x02, 0x03 });

    // FEXTRA: XLEN=4, 4 bytes
    try full_gz.appendSlice(allocator, &.{ 0x04, 0x00, 'A', 'B', 0x02, 0x00 });

    // FNAME: "test.txt\0"
    try full_gz.appendSlice(allocator, "test.txt\x00");
    // FCOMMENT: "comment\0"
    try full_gz.appendSlice(allocator, "comment\x00");

    // FHCRC: CRC16 of header so far
    const hcrc: u16 = @truncate(deflate.crc32(full_gz.items));

    try full_gz.append(allocator, @truncate(hcrc));
    try full_gz.append(allocator, @truncate(hcrc >> 8));

    const hcrc_offset = full_gz.items.len - 2;

    // Deflate payload + trailer
    try full_gz.appendSlice(allocator, raw_msg);

    const body_crc = deflate.crc32(msg);
    var trailer: [8]u8 = undefined;

    std.mem.writeInt(u32, trailer[0..4], body_crc, .little);
    std.mem.writeInt(u32, trailer[4..8], @intCast(msg.len), .little);

    try full_gz.appendSlice(allocator, &trailer);

    const ok_gz = try deflate.decompressGzip(allocator, full_gz.items, msg.len);

    defer allocator.free(ok_gz);

    try std.testing.expectEqualStrings(msg, ok_gz);

    // Corrupt FHCRC -> InvalidHeaderChecksum
    full_gz.items[hcrc_offset] ^= 0x01;

    try std.testing.expectError(error.InvalidHeaderChecksum, deflate.decompressGzipInto(full_gz.items, &scratch));

    full_gz.items[hcrc_offset] ^= 0x01;

    // Truncated FEXTRA / FNAME / FCOMMENT / FHCRC / trailer
    try std.testing.expectError(error.TruncatedInput, deflate.decompressGzipInto(full_gz.items[0..11], &scratch));
    try std.testing.expectError(error.TruncatedInput, deflate.decompressGzipInto(full_gz.items[0..14], &scratch));
    try std.testing.expectError(error.TruncatedInput, deflate.decompressGzipInto(full_gz.items[0..20], &scratch));
    try std.testing.expectError(error.TruncatedInput, deflate.decompressGzipInto(full_gz.items[0..29], &scratch));
    try std.testing.expectError(error.TruncatedInput, deflate.decompressGzipInto(full_gz.items[0 .. hcrc_offset + 1], &scratch));
    try std.testing.expectError(error.TruncatedInput, deflate.decompressGzipInto(full_gz.items[0 .. full_gz.items.len - 1], &scratch));

    // Truncated 2nd member in multi-member gzip
    const valid_gz = try deflate.compressGzip(allocator, "ok", 1);

    defer allocator.free(valid_gz);

    var bad_multi: std.ArrayList(u8) = .empty;

    defer bad_multi.deinit(allocator);

    try bad_multi.appendSlice(allocator, valid_gz);
    try bad_multi.appendSlice(allocator, &.{ 0x1f, 0x8b, 0x08, 0x00 });
    try std.testing.expectError(error.TruncatedInput, deflate.decompressGzipInto(bad_multi.items, &scratch));
}

test "RFC negative matrix: stored NLEN, BTYPE 3, dynamic headers, Huffman trees, codes, and matches" {
    const allocator = std.testing.allocator;
    var scratch: [256]u8 = undefined;

    // Stored block with wrong NLEN
    try std.testing.expectError(
        error.WrongStoredBlockNlen,
        deflate.decompressRawInto(&.{ 0x01, 0x05, 0x00, 0x00, 0x00, 'a', 'b', 'c', 'd', 'e' }, &scratch),
    );

    // BTYPE == 3 (invalid block type)
    try std.testing.expectError(
        error.InvalidBlockType,
        deflate.decompressRawInto(&.{0x07}, &scratch),
    );

    // Dynamic block: HLIT > 286 (hlit_code = 30 -> 287)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1); // BFINAL
        try bw.writeBits(allocator, 2, 2); // BTYPE = dynamic
        try bw.writeBits(allocator, 30, 5); // HLIT = 287 > 286
        try bw.writeBits(allocator, 0, 5); // HDIST = 1
        try bw.writeBits(allocator, 0, 4); // HCLEN = 4

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.InvalidDynamicBlockHeader, deflate.decompressRawInto(bytes, &scratch));
    }

    // Dynamic block: HDIST > 30 (hdist_code = 30 -> 31)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5); // HLIT = 257
        try bw.writeBits(allocator, 30, 5); // HDIST = 31 > 30
        try bw.writeBits(allocator, 0, 4);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.InvalidDynamicBlockHeader, deflate.decompressRawInto(bytes, &scratch));
    }

    // Dynamic block: oversubscribed precode tree (precode_order[0..4] = {16, 17, 18, 0} -> 1,1,1,0)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5); // HLIT = 257
        try bw.writeBits(allocator, 0, 5); // HDIST = 1
        try bw.writeBits(allocator, 0, 4); // HCLEN = 4
        try bw.writeBits(allocator, 1, 3); // sym 16 -> len 1
        try bw.writeBits(allocator, 1, 3); // sym 17 -> len 1
        try bw.writeBits(allocator, 1, 3); // sym 18 -> len 1
        try bw.writeBits(allocator, 0, 3); // sym 0 -> len 0

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.OversubscribedHuffmanTree, deflate.decompressRawInto(bytes, &scratch));
    }

    // Dynamic block: incomplete precode tree (single sym 16 -> len 1)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 4);
        try bw.writeBits(allocator, 1, 3); // sym 16 -> len 1
        try bw.writeBits(allocator, 0, 3);
        try bw.writeBits(allocator, 0, 3);
        try bw.writeBits(allocator, 0, 3);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.IncompleteHuffmanTree, deflate.decompressRawInto(bytes, &scratch));
    }

    // Dynamic block: repeat-16 at index 0 (precode: sym 16 = len 1, sym 0 = len 1 -> 0 has code 0, 16 has code 1)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 4); // HCLEN = 4: {16, 17, 18, 0}
        try bw.writeBits(allocator, 1, 3); // sym 16 = 1
        try bw.writeBits(allocator, 0, 3); // sym 17 = 0
        try bw.writeBits(allocator, 0, 3); // sym 18 = 0
        try bw.writeBits(allocator, 1, 3); // sym 0 = 1
        try bw.writeBits(allocator, 1, 1); // sym 16 at index 0!
        try bw.writeBits(allocator, 0, 2);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.InvalidDynamicBlockHeader, deflate.decompressRawInto(bytes, &scratch));
    }
    // Dynamic block: repeat-18 overflowing total_syms (precode {18=1, 0=1} -> 0 has code 0, 18 has code 1)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5); // HLIT = 257
        try bw.writeBits(allocator, 0, 5); // HDIST = 1 (total = 258)
        try bw.writeBits(allocator, 0, 4); // HCLEN = 4: {16, 17, 18, 0}
        try bw.writeBits(allocator, 0, 3); // sym 16 = 0
        try bw.writeBits(allocator, 0, 3); // sym 17 = 0
        try bw.writeBits(allocator, 1, 3); // sym 18 = 1
        try bw.writeBits(allocator, 1, 3); // sym 0 = 1
        // 138 + 138 = 276 > 258
        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 127, 7);
        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 127, 7);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.InvalidDynamicBlockHeader, deflate.decompressRawInto(bytes, &scratch));
    }

    // Precode with {0: len 2, 1: len 2, 2: len 2, 18: len 2} -> canonical codes: 0->00, 1->01, 2->10, 18->11
    // precode_order = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}
    // So HCLEN = 18 (code 14 -> 18 items, ending at sym 1) covers {18, 0, 2, 1}.
    // Oversubscribed litlen tree (lens[0]=1, lens[1]=1, lens[2]=1, lens[256]=1)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5); // HLIT = 257
        try bw.writeBits(allocator, 0, 5); // HDIST = 1
        try bw.writeBits(allocator, 14, 4); // HCLEN = 18

        for (deflate.tables.precode_order[0..18]) |p| {
            const plen: u64 = if (p == 0 or p == 1 or p == 2 or p == 18) 2 else 0;

            try bw.writeBits(allocator, plen, 3);
        }

        try bw.writeHuffCode(allocator, 0b01, 2); // lens[0] = 1
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[1] = 1
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[2] = 1
        // 253 zeros: 138 + 115
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 115 - 11, 7);
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[256] = 1
        try bw.writeHuffCode(allocator, 0b00, 2); // dist[0] = 0

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.OversubscribedHuffmanTree, deflate.decompressRawInto(bytes, &scratch));
    }
    // MissingEndOfBlockCode (lens[0]=1, lens[1]=1, lens[2..256]=0, dist[0]=0)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5); // HLIT = 257
        try bw.writeBits(allocator, 0, 5); // HDIST = 1
        try bw.writeBits(allocator, 14, 4); // HCLEN = 18

        for (deflate.tables.precode_order[0..18]) |p| {
            const plen: u64 = if (p == 0 or p == 1 or p == 2 or p == 18) 2 else 0;

            try bw.writeBits(allocator, plen, 3);
        }

        try bw.writeHuffCode(allocator, 0b01, 2); // lens[0] = 1
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[1] = 1
        // 256 zeros (254..256 + dist[0]): 138 + 118
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 118 - 11, 7);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.MissingEndOfBlockCode, deflate.decompressRawInto(bytes, &scratch));
    }
    // IncompleteHuffmanTree on litlen (lens[0]=2, lens[256]=2, max_len=2, left=2 > 0)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 14, 4);

        for (deflate.tables.precode_order[0..18]) |p| {
            const plen: u64 = if (p == 0 or p == 1 or p == 2 or p == 18) 2 else 0;

            try bw.writeBits(allocator, plen, 3);
        }

        try bw.writeHuffCode(allocator, 0b10, 2); // lens[0] = 2
        // 255 zeros: 138 + 117
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 117 - 11, 7);
        try bw.writeHuffCode(allocator, 0b10, 2); // lens[256] = 2
        try bw.writeHuffCode(allocator, 0b00, 2); // dist[0] = 0

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.IncompleteHuffmanTree, deflate.decompressRawInto(bytes, &scratch));
    }
    // IncompleteHuffmanTree on dist (valid litlen: lens[0]=1, lens[256]=1; dist[0]=2, dist[1]=2)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5); // HLIT = 257
        try bw.writeBits(allocator, 1, 5); // HDIST = 2
        try bw.writeBits(allocator, 14, 4);

        for (deflate.tables.precode_order[0..18]) |p| {
            const plen: u64 = if (p == 0 or p == 1 or p == 2 or p == 18) 2 else 0;

            try bw.writeBits(allocator, plen, 3);
        }

        try bw.writeHuffCode(allocator, 0b01, 2); // lens[0] = 1
        try bw.writeHuffCode(allocator, 0b11, 2); // 138 zeros
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2); // 117 zeros (total 255 zeros -> idx 256)
        try bw.writeBits(allocator, 117 - 11, 7);
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[256] = 1
        try bw.writeHuffCode(allocator, 0b10, 2); // dist[0] = 2
        try bw.writeHuffCode(allocator, 0b10, 2); // dist[1] = 2

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.IncompleteHuffmanTree, deflate.decompressRawInto(bytes, &scratch));
    }

    // Single-symbol litlen tree (EOB=1: code 0 is EOB, code 1 is InvalidCode)
    for ([_]bool{ true, false }) |emit_valid_eob| {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5); // HLIT = 257
        try bw.writeBits(allocator, 0, 5); // HDIST = 1
        try bw.writeBits(allocator, 14, 4);

        for (deflate.tables.precode_order[0..18]) |p| {
            const plen: u64 = if (p == 0 or p == 1 or p == 2 or p == 18) 2 else 0;

            try bw.writeBits(allocator, plen, 3);
        }

        // 256 zeros: 138 + 118
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 118 - 11, 7);
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[256] = 1
        try bw.writeHuffCode(allocator, 0b00, 2); // dist[0] = 0
        try bw.writeBits(allocator, if (emit_valid_eob) 0 else 1, 1);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        if (emit_valid_eob) {
            try std.testing.expectEqual(@as(usize, 0), try deflate.decompressRawInto(bytes, &scratch));
        } else {
            try std.testing.expectError(error.InvalidCode, deflate.decompressRawInto(bytes, &scratch));
        }
    }

    // Single-symbol distance tree: valid code 0 ("AAAA") vs invalid code 1 (InvalidCode)
    // Litlen: lens[65]=2, lens[256]=2, lens[257]=1 -> codes: 257->0, 65->10, 256->11
    // Dist: dist[0]=1 -> code 0 is dist 1, code 1 is invalid
    for ([_]bool{ true, false }) |emit_valid_dist| {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 1, 5); // HLIT = 258 (0..257)
        try bw.writeBits(allocator, 0, 5); // HDIST = 1
        try bw.writeBits(allocator, 14, 4);

        for (deflate.tables.precode_order[0..18]) |p| {
            const plen: u64 = if (p == 0 or p == 1 or p == 2 or p == 18) 2 else 0;

            try bw.writeBits(allocator, plen, 3);
        }

        // 65 zeros: 18 (65)
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 65 - 11, 7);
        try bw.writeHuffCode(allocator, 0b10, 2); // lens[65] = 2
        // 190 zeros (66..255): 138 + 52
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 52 - 11, 7);
        try bw.writeHuffCode(allocator, 0b10, 2); // lens[256] = 2
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[257] = 1
        try bw.writeHuffCode(allocator, 0b01, 2); // dist[0] = 1
        // Stream: 'A' (10), len 3 (0), dist (0 or 1), EOB (11)
        try bw.writeHuffCode(allocator, 0b10, 2);
        try bw.writeHuffCode(allocator, 0b0, 1);
        try bw.writeBits(allocator, if (emit_valid_dist) 0 else 1, 1);
        try bw.writeHuffCode(allocator, 0b11, 2);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        if (emit_valid_dist) {
            const n = try deflate.decompressRawInto(bytes, &scratch);

            try std.testing.expectEqualStrings("AAAA", scratch[0..n]);
        } else {
            try std.testing.expectError(error.InvalidCode, deflate.decompressRawInto(bytes, &scratch));
        }
    }

    // Fixed block invalid litlen code 286 (8-bit MSB 11000110)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 1, 2); // BTYPE = fixed
        try bw.writeHuffCode(allocator, 0b11000110, 8); // sym 286
        try bw.writeHuffCode(allocator, 0b0000000, 7); // EOB

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.InvalidCode, deflate.decompressRawInto(bytes, &scratch));
    }

    // Fixed block invalid dist code 30 (5-bit MSB 11110) after 'A' + len 3
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 1, 2); // BTYPE = fixed
        try bw.writeHuffCode(allocator, 0b00110000 + 'A', 8); // 'A'
        try bw.writeHuffCode(allocator, 0b0000001, 7); // len 3 (sym 257)
        try bw.writeHuffCode(allocator, 0b11110, 5); // dist sym 30 (invalid)
        try bw.writeHuffCode(allocator, 0b0000000, 7); // EOB

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.InvalidCode, deflate.decompressRawInto(bytes, &scratch));
    }

    // InvalidMatch: dist 1 at out_pos == 0
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 1, 2);
        try bw.writeHuffCode(allocator, 0b0000001, 7); // len 3
        try bw.writeHuffCode(allocator, 0b00000, 5); // dist 1 > out_pos 0
        try bw.writeHuffCode(allocator, 0b0000000, 7);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.InvalidMatch, deflate.decompressRawInto(bytes, &scratch));
    }

    // InvalidMatch: dist 3 at out_pos == 2
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 1, 2);
        try bw.writeHuffCode(allocator, 0b00110000 + 'A', 8);
        try bw.writeHuffCode(allocator, 0b00110000 + 'B', 8);
        try bw.writeHuffCode(allocator, 0b0000001, 7); // len 3
        try bw.writeHuffCode(allocator, 0b00010, 5); // dist 3 > out_pos 2
        try bw.writeHuffCode(allocator, 0b0000000, 7);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try std.testing.expectError(error.InvalidMatch, deflate.decompressRawInto(bytes, &scratch));
    }
}

test "RFC negative matrix: checksums, lengths, trailing data, bounds, levels, and allocator zero-leak" {
    const allocator = std.testing.allocator;
    const sample = "The quick brown fox jumps over the lazy dog repeated repeated repeated!";

    // Corrupt Adler-32 in zlib
    {
        const zlib_c = try deflate.compressor.compress(allocator, sample, .zlib, 6);

        defer allocator.free(zlib_c);

        zlib_c[zlib_c.len - 1] ^= 0x01;

        try std.testing.expectError(error.InvalidChecksum, deflate.decompressor.decompress(allocator, zlib_c, .zlib, 1024));
    }

    // Corrupt CRC-32 and ISIZE in gzip
    {
        const gzip_c = try deflate.compressor.compress(allocator, sample, .gzip, 6);

        defer allocator.free(gzip_c);

        gzip_c[gzip_c.len - 8] ^= 0x01;

        try std.testing.expectError(error.InvalidChecksum, deflate.decompressor.decompress(allocator, gzip_c, .gzip, 1024));

        gzip_c[gzip_c.len - 8] ^= 0x01;
        gzip_c[gzip_c.len - 1] ^= 0x01;

        try std.testing.expectError(error.InvalidLength, deflate.decompressor.decompress(allocator, gzip_c, .gzip, 1024));
    }

    // TrailingData on .raw and .zlib
    for ([_]deflate.Container{ .raw, .zlib }) |container| {
        const c = try deflate.compress(allocator, sample, container, 6);

        defer allocator.free(c);

        const with_extra = try allocator.alloc(u8, c.len + 1);

        defer allocator.free(with_extra);

        @memcpy(with_extra[0..c.len], c);

        with_extra[c.len] = 0xAA;

        var out: [256]u8 = undefined;

        try std.testing.expectError(error.TrailingData, deflate.decompressInto(with_extra, &out, container));
        try std.testing.expectError(error.TrailingData, deflate.decompress(allocator, with_extra, container, 256));
    }

    // OutputTooLarge for decompress & decompressInto across all containers and levels (stored + dynamic)
    for ([_]i32{ 0, 6 }) |lvl| {
        for ([_]deflate.Container{ .raw, .zlib, .gzip }) |container| {
            const c = try deflate.compress(allocator, sample, container, lvl);

            defer allocator.free(c);

            var small_out: [sample.len - 1]u8 = undefined;

            try std.testing.expectError(error.OutputTooLarge, deflate.decompressInto(c, &small_out, container));
            try std.testing.expectError(error.OutputTooLarge, deflate.decompress(allocator, c, container, sample.len - 1));
            try std.testing.expectError(error.OutputTooLarge, deflate.decompressInto(c, &.{}, container));
        }
    }

    // InvalidCompressionLevel
    var comp_buf: [512]u8 = undefined;

    for ([_]i32{ -2, -100, 13, 99 }) |bad_lvl| {
        for ([_]deflate.Container{ .raw, .zlib, .gzip }) |container| {
            try std.testing.expectError(error.InvalidCompressionLevel, deflate.compressor.compress(allocator, sample, container, bad_lvl));
            try std.testing.expectError(error.InvalidCompressionLevel, deflate.compressInto(sample, &comp_buf, container, bad_lvl));
        }
    }

    // OutputTooSmall
    for ([_]i32{ 0, 1, 6 }) |lvl| {
        for ([_]deflate.Container{ .raw, .zlib, .gzip }) |container| {
            const full = try deflate.compress(allocator, sample, container, lvl);

            defer allocator.free(full);

            try std.testing.expectError(error.OutputTooSmall, deflate.compressInto(sample, &.{}, container, lvl));
            try std.testing.expectError(error.OutputTooSmall, deflate.compressInto(sample, comp_buf[0..1], container, lvl));
            try std.testing.expectError(error.OutputTooSmall, deflate.compressInto(sample, comp_buf[0 .. full.len - 1], container, lvl));
        }
    }

    // Success & error round-trip under std.testing.allocator via compressor/decompressor namespaces
    for ([_]deflate.Container{ .raw, .zlib, .gzip }) |container| {
        const comp = try deflate.compressor.compress(allocator, sample, container, 9);

        defer allocator.free(comp);

        const dec = try deflate.decompressor.decompress(allocator, comp, container, sample.len);

        defer allocator.free(dec);

        try std.testing.expectEqualStrings(sample, dec);
    }
}
