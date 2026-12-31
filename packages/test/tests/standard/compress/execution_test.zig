const std = @import("std");
const program = @import("program");
const zsimd = @import("zsimd");
const allocation_testing = @import("allocation_testing");
const deflate = zsimd.deflate;
const checksum = deflate.checksum;
const flate = std.compress.flate;
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

const CaseSpec = struct {
    op: []const u8,
    data: []const u8 = &.{},
    extra: []const u8 = &.{},
    level: i32 = 6,
    init_check: u32 = 0,
};

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) raw.* else raw;
}

const ProgramOutput = blk: {
    const ret = @typeInfo(@TypeOf(program.execute)).@"fn".return_type.?;
    const payload = @typeInfo(ret).error_union.payload;

    break :blk if (@typeInfo(payload) == .pointer) @typeInfo(payload).pointer.child else payload;
};

fn runZx(arena: *Arena, spec: CaseSpec) !ProgramOutput {
    const raw = try program.execute(arena, .{
        .op = spec.op,
        .data = spec.data,
        .extra = spec.extra,
        .level = spec.level,
        .init_check = spec.init_check,
    });

    return unwrapResult(raw);
}

fn containerOps(container: deflate.Container) struct {
    bound: []const u8,
    compress: []const u8,
    decompress: []const u8,
    roundtrip: []const u8,
} {
    return switch (container) {
        .raw => .{
            .bound = "compressBoundRaw",
            .compress = "compressRaw",
            .decompress = "decompressRaw",
            .roundtrip = "roundtripRaw",
        },
        .zlib => .{
            .bound = "compressBoundZlib",
            .compress = "compressZlib",
            .decompress = "decompressZlib",
            .roundtrip = "roundtripZlib",
        },
        .gzip => .{
            .bound = "compressBoundGzip",
            .compress = "compressGzip",
            .decompress = "decompressGzip",
            .roundtrip = "roundtripGzip",
        },
    };
}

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

            try testing.expectEqual(in.end, in.seek);

            const out = try aw.toOwnedSlice();

            errdefer allocator.free(out);

            if (container == .zlib) {
                try testing.expectEqual(
                    std.hash.Adler32.hash(out),
                    decomp.container_metadata.zlib.adler,
                );
            }

            return out;
        },
        .gzip => {
            try testing.expect(compressed.len > 0);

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

                try testing.expectEqual(
                    std.hash.Crc32.hash(member),
                    decomp.container_metadata.gzip.crc,
                );

                try testing.expectEqual(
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

fn makeShortMatchPayload(allocator: std.mem.Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    // Exercise match distances 1..16 with lengths >= 3..64
    for (1..17) |dist| {
        var unit: [16]u8 = undefined;

        for (0..dist) |j| {
            unit[j] = @intCast('A' + ((dist * 7 + j * 3) % 26));
        }

        const reps: usize = @max(64 / dist, 4) + 3;

        for (0..reps) |_| {
            try out.appendSlice(allocator, unit[0..dist]);
        }

        try out.append(allocator, '|');
    }

    return try out.toOwnedSlice(allocator);
}

fn makeRandom(allocator: std.mem.Allocator, len: usize, seed: u64) ![]u8 {
    const out = try allocator.alloc(u8, len);
    var prng = std.Random.DefaultPrng.init(seed);

    prng.random().bytes(out);

    return out;
}

fn fillFuzzPayload(buf: []u8, rng: std.Random, profile: usize) void {
    if (buf.len == 0) return;

    switch (profile % 5) {
        0 => @memset(buf, rng.int(u8)),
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
        4 => rng.bytes(buf),
        else => unreachable,
    }
}

fn verifyZxRoundtripAndInterop(
    allocator: std.mem.Allocator,
    arena: *Arena,
    payload: []const u8,
    container: deflate.Container,
    level: i32,
) !void {
    const ops = containerOps(container);

    _ = arena.reset(.retain_capacity);

    const bound_out = try runZx(arena, .{ .op = ops.bound, .data = payload });

    try testing.expectEqual(@as(u64, deflate.compressBound(payload.len, container)), bound_out.bound);

    _ = arena.reset(.retain_capacity);

    const comp_out = try runZx(arena, .{ .op = ops.compress, .data = payload, .level = level });

    try testing.expect(comp_out.bytes.len <= bound_out.bound);

    const compressed = try allocator.dupe(u8, comp_out.bytes);

    defer allocator.free(compressed);

    // 1. ZX decompress of ZX compressed output
    _ = arena.reset(.retain_capacity);

    const dec_zx = try runZx(arena, .{ .op = ops.decompress, .data = compressed });

    try testing.expectEqualSlices(u8, payload, dec_zx.bytes);

    // 2. ZX built-in roundtrip op
    _ = arena.reset(.retain_capacity);

    const rt_zx = try runZx(arena, .{ .op = ops.roundtrip, .data = payload, .level = level });

    try testing.expectEqualSlices(u8, payload, rt_zx.bytes);

    // 3. zsimd.deflate decompress of ZX compressed output
    const dec_zsimd = try deflate.decompress(allocator, compressed, container, payload.len + 64);

    defer allocator.free(dec_zsimd);

    try testing.expectEqualSlices(u8, payload, dec_zsimd);

    // 4. std.compress.flate decompress of ZX compressed output
    const dec_std = try stdDecompress(allocator, compressed, container);

    defer allocator.free(dec_std);

    try testing.expectEqualSlices(u8, payload, dec_std);

    // 5. zsimd.deflate compress -> ZX decompress
    const z_comp = try deflate.compress(allocator, payload, container, level);

    defer allocator.free(z_comp);

    _ = arena.reset(.retain_capacity);

    const zx_from_z = try runZx(arena, .{ .op = ops.decompress, .data = z_comp });

    try testing.expectEqualSlices(u8, payload, zx_from_z.bytes);
}

test "std:compress Adler-32 and CRC-32 parity across lengths, unaligned offsets 1..15, and chunked updates" {
    const allocator = testing.allocator;
    const max_len: usize = 65536;
    const backing = try allocator.alloc(u8, max_len + 16);

    defer allocator.free(backing);

    var prng = std.Random.DefaultPrng.init(0xA1E4_C8C3_2026_0010);

    prng.random().bytes(backing);

    var arena = Arena.init(allocator);

    defer arena.deinit();

    const lengths = [_]usize{
        0,   1,   2,    3,    7,    8,    15,    16,
        17,  31,  32,   33,   63,   64,   65,    127,
        128, 255, 5551, 5552, 5553, 8192, 65536,
    };

    for (lengths) |len| {
        for (0..16) |offset| {
            const slice = backing[offset .. offset + len];
            const exp_adler = std.hash.Adler32.hash(slice);
            const exp_crc = std.hash.Crc32.hash(slice);

            try testing.expectEqual(exp_adler, deflate.adler32(slice));
            try testing.expectEqual(exp_crc, deflate.crc32(slice));

            _ = arena.reset(.retain_capacity);

            const a_out = try runZx(&arena, .{ .op = "adler32", .data = slice });

            try testing.expectEqual(exp_adler, a_out.checksum);

            _ = arena.reset(.retain_capacity);

            const au_out = try runZx(&arena, .{ .op = "adler32Update", .data = slice, .init_check = 1 });

            try testing.expectEqual(exp_adler, au_out.checksum);

            _ = arena.reset(.retain_capacity);

            const c_out = try runZx(&arena, .{ .op = "crc32", .data = slice });

            try testing.expectEqual(exp_crc, c_out.checksum);

            _ = arena.reset(.retain_capacity);

            const cu_out = try runZx(&arena, .{ .op = "crc32Update", .data = slice, .init_check = 0 });

            try testing.expectEqual(exp_crc, cu_out.checksum);
        }
    }

    // Chunked multi-call updates across irregular and nmax-crossing boundaries
    const chunk_schedules = [_][]const usize{
        &.{ 0, 1, 0, 7, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 255, 5551, 5552, 5553 },
        &.{ 3, 13, 29, 47, 101, 511, 2048, 5550, 8192 },
    };

    for (chunk_schedules, 0..) |sched, s_idx| {
        const total = backing[s_idx + 1 .. s_idx + 1 + max_len];
        var adler_zx: u32 = 1;
        var adler_zsimd: u32 = 1;
        var adler_std = std.hash.Adler32{};
        var crc_zx: u32 = 0;
        var crc_zsimd: u32 = 0;
        var crc_std = std.hash.Crc32.init();
        var off: usize = 0;
        var k: usize = 0;

        while (off < total.len) : (k += 1) {
            const step = @min(sched[k % sched.len], total.len - off);
            const chunk = total[off .. off + step];
            _ = arena.reset(.retain_capacity);
            adler_zx = (try runZx(&arena, .{ .op = "adler32Update", .data = chunk, .init_check = adler_zx })).checksum;
            adler_zsimd = deflate.adler32Update(adler_zsimd, chunk);

            adler_std.update(chunk);

            _ = arena.reset(.retain_capacity);
            crc_zx = (try runZx(&arena, .{ .op = "crc32Update", .data = chunk, .init_check = crc_zx })).checksum;
            crc_zsimd = deflate.crc32Update(crc_zsimd, chunk);

            crc_std.update(chunk);

            try testing.expectEqual(adler_std.adler, adler_zx);
            try testing.expectEqual(adler_std.adler, adler_zsimd);
            try testing.expectEqual(crc_std.final(), crc_zx);
            try testing.expectEqual(crc_std.final(), crc_zsimd);

            off += step;
        }

        try testing.expectEqual(std.hash.Adler32.hash(total), adler_zx);
        try testing.expectEqual(std.hash.Crc32.hash(total), crc_zx);
    }
}

test "std:compress bidirectional roundtrip and interop with zsimd.deflate and std.compress.flate" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const rle_64k = try allocator.alloc(u8, 64 * 1024);

    defer allocator.free(rle_64k);
    @memset(rle_64k, 0x41);

    const rand_16k = try makeRandom(allocator, 16 * 1024, 0x5555_AAAA_1111_9999);

    defer allocator.free(rand_16k);

    const json_10k = try makeMixedJson(allocator, 10 * 1024);

    defer allocator.free(json_10k);

    const short_match = try makeShortMatchPayload(allocator);

    defer allocator.free(short_match);

    const stored_70k = try makeRandom(allocator, 70_000, 0xCAFE_BABE_1234_5678);

    defer allocator.free(stored_70k);

    const containers = [_]deflate.Container{ .raw, .zlib, .gzip };
    const all_levels = [_]i32{ -1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 };
    const core_levels = [_]i32{ 0, 1, 6, 9 };

    // All 14 levels on compact & structural payloads
    const all_level_payloads = [_][]const u8{
        "",
        "x",
        short_match,
        json_10k[0..@min(json_10k.len, 4096)],
        rand_16k[0..4096],
    };

    for (all_level_payloads) |payload| {
        for (containers) |container| {
            for (all_levels) |level| {
                try verifyZxRoundtripAndInterop(allocator, &arena, payload, container, level);
            }
        }
    }

    // Large payloads: 64KB RLE, 16KB incompressible PRNG, 10KB JSON, >65535B stored blocks
    const large_payloads = [_][]const u8{
        rle_64k,
        rand_16k,
        json_10k,
        stored_70k,
    };

    for (large_payloads) |payload| {
        for (containers) |container| {
            for (core_levels) |level| {
                try verifyZxRoundtripAndInterop(allocator, &arena, payload, container, level);
            }
        }
    }

    // std.compress.flate.Compress -> std:compress decompress across all payloads
    const std_payloads = [_][]const u8{
        "",
        "x",
        short_match,
        rle_64k,
        json_10k,
        rand_16k,
        stored_70k,
    };

    const std_opts = [_]flate.Compress.Options{
        .level_1,
        .level_4,
        .level_6,
        .level_9,
    };

    for (std_payloads) |payload| {
        for (containers) |container| {
            const ops = containerOps(container);

            for (std_opts) |opts| {
                const std_comp = try stdCompress(allocator, payload, container, opts);

                defer allocator.free(std_comp);

                _ = arena.reset(.retain_capacity);

                const zx_out = try runZx(&arena, .{ .op = ops.decompress, .data = std_comp });

                try testing.expectEqualSlices(u8, payload, zx_out.bytes);
            }
        }
    }
}

test "std:compress 200-case deterministic PRNG fuzz matrix across containers and levels 0..9" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    var prng = std.Random.DefaultPrng.init(0xD1FF_F022_2026_0200);
    const rng = prng.random();
    const max_src: usize = 16384;
    const src_storage = try allocator.alloc(u8, max_src);

    defer allocator.free(src_storage);

    const containers = [_]deflate.Container{ .raw, .zlib, .gzip };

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
        const level: i32 = @intCast(case_idx % 10);
        const ops = containerOps(container);

        _ = arena.reset(.retain_capacity);

        const bound_out = try runZx(&arena, .{ .op = ops.bound, .data = src });
        _ = arena.reset(.retain_capacity);

        const comp_out = try runZx(&arena, .{ .op = ops.compress, .data = src, .level = level });

        try testing.expect(comp_out.bytes.len <= bound_out.bound);

        const compressed = try allocator.dupe(u8, comp_out.bytes);

        defer allocator.free(compressed);

        _ = arena.reset(.retain_capacity);

        const zx_dec = try runZx(&arena, .{ .op = ops.decompress, .data = compressed });

        try testing.expectEqualSlices(u8, src, zx_dec.bytes);

        const z_dec = try deflate.decompress(allocator, compressed, container, src.len);

        defer allocator.free(z_dec);

        try testing.expectEqualSlices(u8, src, z_dec);

        const z_comp = try deflate.compress(allocator, src, container, level);

        defer allocator.free(z_comp);

        _ = arena.reset(.retain_capacity);

        const zx_from_z = try runZx(&arena, .{ .op = ops.decompress, .data = z_comp });

        try testing.expectEqualSlices(u8, src, zx_from_z.bytes);
    }
}

test "std:compress gzip ISIZE sizes stored binary output without the eightfold estimate" {
    const allocator = testing.allocator;
    const binary = try makeRandom(allocator, 64 * 1024, 0xfab1_510e);

    defer allocator.free(binary);

    const gz = try deflate.compressGzip(allocator, binary, 0);

    defer allocator.free(gz);

    const storage = try allocator.alloc(u8, 256 * 1024);

    defer allocator.free(storage);

    var fixed = std.heap.FixedBufferAllocator.init(storage);
    var arena = Arena.init(fixed.allocator());

    defer arena.deinit();

    const decoded = try runZx(&arena, .{ .op = "decompressGzip", .data = gz });

    try testing.expectEqualSlices(u8, binary, decoded.bytes);
}

test "std:compress gzip ISIZE is a hint only for concatenated text, empty and binary members" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const text = try makeMixedJson(allocator, 8192);

    defer allocator.free(text);

    const binary = "\x00\xff\x80";
    var stream: std.ArrayList(u8) = .empty;

    defer stream.deinit(allocator);

    for ([_][]const u8{ text, "", binary }) |payload| {
        const gz = try deflate.compressGzip(allocator, payload, 6);

        defer allocator.free(gz);

        try stream.appendSlice(allocator, gz);

        _ = arena.reset(.retain_capacity);

        const member = try runZx(&arena, .{ .op = "decompressGzip", .data = gz });

        try testing.expectEqualSlices(u8, payload, member.bytes);
    }

    _ = arena.reset(.retain_capacity);

    const decoded = try runZx(&arena, .{ .op = "decompressGzip", .data = stream.items });

    try testing.expectEqual(text.len + binary.len, decoded.bytes.len);
    try testing.expectEqualSlices(u8, text, decoded.bytes[0..text.len]);
    try testing.expectEqualSlices(u8, binary, decoded.bytes[text.len..]);
}

test "std:compress gzip clamps forged maximum ISIZE before allocating and reports InvalidLength" {
    const allocator = testing.allocator;
    const gz = try deflate.compressGzip(allocator, "tiny", 6);

    defer allocator.free(gz);
    @memset(gz[gz.len - 4 ..], 0xff);

    const storage = try allocator.alloc(u8, 32 * 1024 * 1024);

    defer allocator.free(storage);

    var fixed = std.heap.FixedBufferAllocator.init(storage);
    var arena = Arena.init(fixed.allocator());

    defer arena.deinit();

    try testing.expectError(error.InvalidLength, runZx(&arena, .{ .op = "decompressGzip", .data = gz }));
}

test "std:compress fixed matches at distances 1..16 across vector and length boundaries" {
    const allocator = testing.allocator;
    const tables = deflate.tables;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    for (1..17) |dist| {
        for ([_]usize{ 3, 4, 7, 15, 16, 17, 32, 64, 258 }) |len| {
            var bw: TestBitWriter = .{};

            defer bw.deinit(allocator);

            // Leave enough encoded literals after the match to stay in the fast decoder.
            const suffix = "0123456789abcdef0123456789abcdef";
            var expected: [16 + 258 + suffix.len]u8 = undefined;

            try bw.writeBits(allocator, 0b011, 3);

            for (0..dist) |j| {
                expected[j] = @intCast('A' + j);

                try bw.writeHuffCode(allocator, 0x30 + @as(u16, expected[j]), 8);
            }

            const slot = tables.len_to_slot[len];
            const sym: u16 = 257 + @as(u16, slot);

            if (sym < 280) {
                try bw.writeHuffCode(allocator, sym - 256, 7);
            } else {
                try bw.writeHuffCode(allocator, 0xc0 + (sym - 280), 8);
            }

            try bw.writeBits(allocator, len - tables.len_base[slot], @intCast(tables.len_extra[slot]));

            const dslot = tables.distToSlot(@intCast(dist));

            try bw.writeHuffCode(allocator, dslot, 5);
            try bw.writeBits(allocator, dist - tables.dist_base[dslot], @intCast(tables.dist_extra[dslot]));
            for (0..len) |j| expected[dist + j] = expected[j % dist];
            for (suffix) |b| try bw.writeHuffCode(allocator, 0x30 + @as(u16, b), 8);

            @memcpy(expected[dist + len ..][0..suffix.len], suffix);

            try bw.writeHuffCode(allocator, 0, 7);
            try bw.alignToByte(allocator);

            _ = arena.reset(.retain_capacity);

            const decoded = try runZx(&arena, .{ .op = "decompressRaw", .data = bw.list.items });

            try testing.expectEqualSlices(u8, expected[0 .. dist + len + suffix.len], decoded.bytes);
        }
    }
}

test "std:compress levels 0..9 preserve gzip framing, CRC, determinism and interop" {
    const allocator = testing.allocator;
    const payload = try makeShortMatchPayload(allocator);

    defer allocator.free(payload);

    var arena = Arena.init(allocator);

    defer arena.deinit();

    for (0..10) |i| {
        const level: i32 = @intCast(i);
        const expected = try deflate.compressGzip(allocator, payload, level);

        defer allocator.free(expected);

        _ = arena.reset(.retain_capacity);

        const encoded = try runZx(&arena, .{ .op = "compressGzip", .data = payload, .level = level });
        const encoded_again = try runZx(&arena, .{ .op = "compressGzip", .data = payload, .level = level });
        const trailer = encoded.bytes[encoded.bytes.len - 8 ..];

        try testing.expectEqualSlices(u8, encoded.bytes, encoded_again.bytes);
        try testing.expectEqualSlices(u8, expected[0..10], encoded.bytes[0..10]);

        if (level <= 1) {
            try testing.expectEqualSlices(u8, expected, encoded.bytes);
        } else {
            try testing.expect(encoded.bytes.len <= expected.len + 16);
        }

        try testing.expectEqual(std.hash.Crc32.hash(payload), std.mem.readInt(u32, trailer[0..4], .little));
        try testing.expectEqual(@as(u32, @truncate(payload.len)), std.mem.readInt(u32, trailer[4..8], .little));

        const decoded = try runZx(&arena, .{ .op = "decompressGzip", .data = encoded.bytes });

        try testing.expectEqualSlices(u8, payload, decoded.bytes);

        const decoded_zsimd = try deflate.decompressGzip(allocator, encoded.bytes, payload.len + 64);

        defer allocator.free(decoded_zsimd);

        try testing.expectEqualSlices(u8, payload, decoded_zsimd);

        const decoded_std = try stdDecompress(allocator, encoded.bytes, .gzip);

        defer allocator.free(decoded_std);

        try testing.expectEqualSlices(u8, payload, decoded_std);
    }
}

test "std:compress multi-member gzip (2 and 3 members) and optional gzip header fields" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const m0 = "first gzip member payload - repeated repeated repeated!";
    const m1 = "";
    const m2 = try makeMixedJson(allocator, 2048);

    defer allocator.free(m2);

    const members = [_][]const u8{ m0, m1, m2 };
    const levels = [_]i32{ 0, 1, 6 };

    for ([_]usize{ 2, 3 }) |count| {
        var stream: std.ArrayList(u8) = .empty;

        defer stream.deinit(allocator);

        var expected: std.ArrayList(u8) = .empty;

        defer expected.deinit(allocator);

        for (0..count) |i| {
            const gz = if (i % 2 == 0)
                try deflate.compressGzip(allocator, members[i], levels[i])
            else
                try stdCompress(allocator, members[i], .gzip, .level_6);

            defer allocator.free(gz);

            try stream.appendSlice(allocator, gz);
            try expected.appendSlice(allocator, members[i]);
        }

        _ = arena.reset(.retain_capacity);

        const dec_zx = try runZx(&arena, .{ .op = "decompressGzip", .data = stream.items });

        try testing.expectEqualSlices(u8, expected.items, dec_zx.bytes);

        const dec_z = try deflate.decompressGzip(allocator, stream.items, expected.items.len + 64);

        defer allocator.free(dec_z);

        try testing.expectEqualSlices(u8, expected.items, dec_z);
    }

    // Synthetic gzip with FTEXT | FHCRC | FEXTRA | FNAME | FCOMMENT (0x1f)
    const msg = "hello gzip optional headers: FEXTRA + FNAME + FCOMMENT + FHCRC";
    const raw_msg = try deflate.compressRaw(allocator, msg, 6);

    defer allocator.free(raw_msg);

    var full_gz: std.ArrayList(u8) = .empty;

    defer full_gz.deinit(allocator);

    try full_gz.appendSlice(allocator, &.{ 0x1f, 0x8b, 0x08, 0x1f, 0x11, 0x22, 0x33, 0x44, 0x02, 0x03 });
    try full_gz.appendSlice(allocator, &.{ 0x04, 0x00, 'A', 'B', 0x02, 0x00 }); // FEXTRA
    try full_gz.appendSlice(allocator, "test.txt\x00"); // FNAME
    try full_gz.appendSlice(allocator, "comment\x00"); // FCOMMENT

    const hcrc: u16 = @truncate(deflate.crc32(full_gz.items));

    try full_gz.append(allocator, @truncate(hcrc));
    try full_gz.append(allocator, @truncate(hcrc >> 8));

    const hcrc_offset = full_gz.items.len - 2;

    try full_gz.appendSlice(allocator, raw_msg);

    var trailer: [8]u8 = undefined;

    std.mem.writeInt(u32, trailer[0..4], deflate.crc32(msg), .little);
    std.mem.writeInt(u32, trailer[4..8], @intCast(msg.len), .little);

    try full_gz.appendSlice(allocator, &trailer);

    _ = arena.reset(.retain_capacity);

    const ok_zx = try runZx(&arena, .{ .op = "decompressGzip", .data = full_gz.items });

    try testing.expectEqualStrings(msg, ok_zx.bytes);

    // Corrupt FHCRC -> InvalidHeaderChecksum
    full_gz.items[hcrc_offset] ^= 0x01;
    _ = arena.reset(.retain_capacity);

    try testing.expectError(error.InvalidHeaderChecksum, runZx(&arena, .{ .op = "decompressGzip", .data = full_gz.items }));

    full_gz.items[hcrc_offset] ^= 0x01;

    // Truncated optional header fields and truncated trailer
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = full_gz.items[0..11] }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = full_gz.items[0..14] }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = full_gz.items[0..20] }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = full_gz.items[0..29] }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = full_gz.items[0 .. hcrc_offset + 1] }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = full_gz.items[0 .. full_gz.items.len - 1] }));

    // Truncated 2nd member in multi-member gzip
    const valid_gz = try deflate.compressGzip(allocator, "ok", 1);

    defer allocator.free(valid_gz);

    var bad_multi: std.ArrayList(u8) = .empty;

    defer bad_multi.deinit(allocator);

    try bad_multi.appendSlice(allocator, valid_gz);
    try bad_multi.appendSlice(allocator, &.{ 0x1f, 0x8b, 0x08, 0x00 });

    _ = arena.reset(.retain_capacity);

    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = bad_multi.items }));
}

test "std:compress negative error matrix across Raw, Zlib, Gzip, and compression levels" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    // Raw: truncated input, btype=3, stored NLEN mismatch
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressRaw", .data = &.{} }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressRaw", .data = &.{ 0x01, 0x01, 0x00 } }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressRaw", .data = &.{ 0x01, 0x05, 0x00, 0xfa, 0xff, 'a', 'b' } }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressRaw", .data = &.{0x03} }));
    try testing.expectError(error.InvalidBlockType, runZx(&arena, .{ .op = "decompressRaw", .data = &.{0x07} }));

    try testing.expectError(
        error.WrongStoredBlockNlen,
        runZx(&arena, .{ .op = "decompressRaw", .data = &.{ 0x01, 0x05, 0x00, 0x00, 0x00, 'a', 'b', 'c', 'd', 'e' } }),
    );

    // Raw: invalid dynamic header (HLIT > 286, HDIST > 30, repeat-16 at idx 0, repeat-18 overflow)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 30, 5); // HLIT = 287 > 286
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 4);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.InvalidDynamicBlockHeader, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 30, 5); // HDIST = 31 > 30
        try bw.writeBits(allocator, 0, 4);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.InvalidDynamicBlockHeader, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 4);
        try bw.writeBits(allocator, 1, 3); // sym 16 = 1
        try bw.writeBits(allocator, 0, 3);
        try bw.writeBits(allocator, 0, 3);
        try bw.writeBits(allocator, 1, 3); // sym 0 = 1
        try bw.writeBits(allocator, 1, 1); // sym 16 at index 0
        try bw.writeBits(allocator, 0, 2);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.InvalidDynamicBlockHeader, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5); // HLIT = 257
        try bw.writeBits(allocator, 0, 5); // HDIST = 1 (total = 258)
        try bw.writeBits(allocator, 0, 4);
        try bw.writeBits(allocator, 0, 3);
        try bw.writeBits(allocator, 0, 3);
        try bw.writeBits(allocator, 1, 3); // sym 18 = 1
        try bw.writeBits(allocator, 1, 3); // sym 0 = 1
        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 127, 7);
        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 127, 7);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.InvalidDynamicBlockHeader, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    // Raw: oversubscribed precode & oversubscribed litlen Huffman trees
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 4);
        try bw.writeBits(allocator, 1, 3);
        try bw.writeBits(allocator, 1, 3);
        try bw.writeBits(allocator, 1, 3);
        try bw.writeBits(allocator, 0, 3);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.OversubscribedHuffmanTree, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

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

        try bw.writeHuffCode(allocator, 0b01, 2); // lens[0] = 1
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[1] = 1
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[2] = 1
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 115 - 11, 7);
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[256] = 1
        try bw.writeHuffCode(allocator, 0b00, 2);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.OversubscribedHuffmanTree, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }
    // Raw: incomplete Huffman trees (precode, litlen, dist)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 0, 4);
        try bw.writeBits(allocator, 1, 3);
        try bw.writeBits(allocator, 0, 3);
        try bw.writeBits(allocator, 0, 3);
        try bw.writeBits(allocator, 0, 3);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.IncompleteHuffmanTree, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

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
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 117 - 11, 7);
        try bw.writeHuffCode(allocator, 0b10, 2); // lens[256] = 2
        try bw.writeHuffCode(allocator, 0b00, 2);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.IncompleteHuffmanTree, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 2, 2);
        try bw.writeBits(allocator, 0, 5);
        try bw.writeBits(allocator, 1, 5); // HDIST = 2
        try bw.writeBits(allocator, 14, 4);

        for (deflate.tables.precode_order[0..18]) |p| {
            const plen: u64 = if (p == 0 or p == 1 or p == 2 or p == 18) 2 else 0;

            try bw.writeBits(allocator, plen, 3);
        }

        try bw.writeHuffCode(allocator, 0b01, 2); // lens[0] = 1
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 117 - 11, 7);
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[256] = 1
        try bw.writeHuffCode(allocator, 0b10, 2); // dist[0] = 2
        try bw.writeHuffCode(allocator, 0b10, 2); // dist[1] = 2

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.IncompleteHuffmanTree, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    // Raw: MissingEndOfBlockCode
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

        try bw.writeHuffCode(allocator, 0b01, 2); // lens[0] = 1
        try bw.writeHuffCode(allocator, 0b01, 2); // lens[1] = 1
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 138 - 11, 7);
        try bw.writeHuffCode(allocator, 0b11, 2);
        try bw.writeBits(allocator, 118 - 11, 7);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.MissingEndOfBlockCode, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }
    // Raw: InvalidCode (fixed litlen 286, fixed dist 30, single-symbol litlen/dist)
    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 1, 2);
        try bw.writeHuffCode(allocator, 0b11000110, 8); // sym 286
        try bw.writeHuffCode(allocator, 0b0000000, 7);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.InvalidCode, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    {
        var bw: TestBitWriter = .{};

        defer bw.deinit(allocator);

        try bw.writeBits(allocator, 1, 1);
        try bw.writeBits(allocator, 1, 2);
        try bw.writeHuffCode(allocator, 0b00110000 + 'A', 8);
        try bw.writeHuffCode(allocator, 0b0000001, 7); // len 3
        try bw.writeHuffCode(allocator, 0b11110, 5); // dist sym 30
        try bw.writeHuffCode(allocator, 0b0000000, 7);

        const bytes = try bw.toOwnedSlice(allocator);

        defer allocator.free(bytes);

        try testing.expectError(error.InvalidCode, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    // Raw: InvalidMatch (dist > output pos)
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

        try testing.expectError(error.InvalidMatch, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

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

        try testing.expectError(error.InvalidMatch, runZx(&arena, .{ .op = "decompressRaw", .data = bytes }));
    }

    const sample = "The quick brown fox jumps over the lazy dog repeated repeated repeated!";

    // TrailingData in Raw and Zlib
    for ([_]deflate.Container{ .raw, .zlib }) |container| {
        const c = try deflate.compress(allocator, sample, container, 6);

        defer allocator.free(c);

        const with_extra = try allocator.alloc(u8, c.len + 1);

        defer allocator.free(with_extra);

        @memcpy(with_extra[0..c.len], c);

        with_extra[c.len] = 0xAA;
        _ = arena.reset(.retain_capacity);

        try testing.expectError(error.TrailingData, runZx(&arena, .{ .op = containerOps(container).decompress, .data = with_extra }));
    }

    // Zlib negative matrix: truncated (<6B), bad CM/CINFO, bad FCHECK, FDICT set, bad Adler-32
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressZlib", .data = &.{} }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressZlib", .data = &.{0x78} }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressZlib", .data = &.{ 0x78, 0x9c, 0x03, 0x00, 0x00 } }));
    try testing.expectError(error.InvalidHeader, runZx(&arena, .{ .op = "decompressZlib", .data = &.{ 0x79, 0x94, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01 } }));
    try testing.expectError(error.InvalidHeader, runZx(&arena, .{ .op = "decompressZlib", .data = &.{ 0x88, 0x98, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01 } }));
    try testing.expectError(error.InvalidHeaderChecksum, runZx(&arena, .{ .op = "decompressZlib", .data = &.{ 0x78, 0x9d, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01 } }));
    try testing.expectError(error.UnsupportedDictionary, runZx(&arena, .{ .op = "decompressZlib", .data = &.{ 0x78, 0xbb, 0x00, 0x00, 0x00, 0x01 } }));

    {
        const zlib_c = try deflate.compressZlib(allocator, sample, 6);

        defer allocator.free(zlib_c);

        zlib_c[zlib_c.len - 1] ^= 0x01;
        _ = arena.reset(.retain_capacity);

        try testing.expectError(error.InvalidChecksum, runZx(&arena, .{ .op = "decompressZlib", .data = zlib_c }));
    }

    // Gzip negative matrix: truncated (<18B), bad magic/CM/reserved flags, bad CRC-32, bad ISIZE
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = &.{} }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = &.{ 0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 } }));
    try testing.expectError(error.TruncatedInput, runZx(&arena, .{ .op = "decompressGzip", .data = &.{ 0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 } }));
    try testing.expectError(error.InvalidHeader, runZx(&arena, .{ .op = "decompressGzip", .data = &.{ 0x1f, 0x8a, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03 } }));
    try testing.expectError(error.InvalidHeader, runZx(&arena, .{ .op = "decompressGzip", .data = &.{ 0x1f, 0x8b, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03 } }));

    for ([_]u8{ 0x20, 0x40, 0x80 }) |bad_flag| {
        try testing.expectError(error.InvalidHeader, runZx(&arena, .{ .op = "decompressGzip", .data = &.{ 0x1f, 0x8b, 0x08, bad_flag, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03 } }));
    }

    {
        const gzip_c = try deflate.compressGzip(allocator, sample, 6);

        defer allocator.free(gzip_c);

        gzip_c[gzip_c.len - 8] ^= 0x01;
        _ = arena.reset(.retain_capacity);

        try testing.expectError(error.InvalidChecksum, runZx(&arena, .{ .op = "decompressGzip", .data = gzip_c }));

        gzip_c[gzip_c.len - 8] ^= 0x01;
        gzip_c[gzip_c.len - 1] ^= 0x01;
        _ = arena.reset(.retain_capacity);

        try testing.expectError(error.InvalidLength, runZx(&arena, .{ .op = "decompressGzip", .data = gzip_c }));
    }

    // InvalidCompressionLevel: -2 and 13
    for ([_]i32{ -2, 13 }) |bad_lvl| {
        for (containers_slice()) |op_name| {
            _ = arena.reset(.retain_capacity);

            try testing.expectError(error.InvalidCompressionLevel, runZx(&arena, .{ .op = op_name, .data = sample, .level = bad_lvl }));
        }
    }
}

fn containers_slice() [3][]const u8 {
    return .{ "compressRaw", "compressZlib", "compressGzip" };
}

fn checkCompressAllocations(allocator: std.mem.Allocator) !void {
    const sample = "std:compress allocation failure test payload - repeated repeated repeated 0123456789abcdef!";
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const comp_out = try runZx(&arena, .{ .op = "compressZlib", .data = sample, .level = 6 });
    const dec_out = try runZx(&arena, .{ .op = "decompressZlib", .data = comp_out.bytes });

    try testing.expectEqualStrings(sample, dec_out.bytes);
}

test "std:compress zero-alloc checksum/bound and allocation failure zero-leak check" {
    var zero_arena = Arena.init(testing.failing_allocator);

    defer zero_arena.deinit();

    const sample = "zero-alloc-checksum-and-bound-check";
    const a_out = try runZx(&zero_arena, .{ .op = "adler32", .data = sample });
    const c_out = try runZx(&zero_arena, .{ .op = "crc32", .data = sample });
    const b_out = try runZx(&zero_arena, .{ .op = "compressBoundGzip", .data = sample });

    try testing.expectEqual(std.hash.Adler32.hash(sample), a_out.checksum);
    try testing.expectEqual(std.hash.Crc32.hash(sample), c_out.checksum);
    try testing.expectEqual(@as(u64, deflate.compressBound(sample.len, .gzip)), b_out.bound);
    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkCompressAllocations, .{});
}

fn rawRoundTrip(arena: *Arena) !void {
    const data = "one two three one two three";
    var spec = CaseSpec{ .op = "crc32", .data = data };
    const crc = try allocation_testing.expectZeroCopies(program, runZx, .{ arena, spec });

    try testing.expectEqual(std.hash.Crc32.hash(data), crc.checksum);

    inline for (.{ "compressBoundRaw", "compressBoundZlib", "compressBoundGzip" }) |op| {
        spec.op = op;
        const bound = try allocation_testing.expectZeroCopies(program, runZx, .{ arena, spec });

        try testing.expect(bound.bound >= data.len);
    }

    const compressed = try runZx(arena, .{ .op = "compressRaw", .data = data });
    const decode = CaseSpec{ .op = "decompressRaw", .data = compressed.bytes };
    const decoded = try allocation_testing.expectZeroCopies(program, runZx, .{ arena, decode });

    try testing.expectEqualSlices(u8, data, decoded.bytes);
}

test "raw compression reuses the warm arena and bounds, checksum and decoding avoid copies" {
    try allocation_testing.expectWarmArena(rawRoundTrip);
}
