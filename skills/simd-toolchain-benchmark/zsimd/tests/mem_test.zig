const std = @import("std");
const zsimd = @import("zsimd");
const MemSimd = zsimd.mem.Mem(false);
const MemScalar = zsimd.mem.Mem(true);

fn fillPattern(buf: []u8, seed: u8) void {
    for (buf, 0..) |*b, i| {
        b.* = @truncate((i *% 73) ^ (i >> 5) ^ seed);
    }
}

fn fillCanary(buf: []u8) void {
    for (buf, 0..) |*b, i| {
        b.* = @truncate(0xA5 ^ (i *% 29));
    }
}

fn expectCanariesIntact(buf: []const u8, start: usize, len: usize) !void {
    const guard: usize = 16;

    std.debug.assert(start >= guard);
    std.debug.assert(start + len + guard <= buf.len);

    for (start - guard..start) |i| {
        const expected: u8 = @truncate(0xA5 ^ (i *% 29));

        try std.testing.expectEqual(expected, buf[i]);
    }

    for (start + len..start + len + guard) |i| {
        const expected: u8 = @truncate(0xA5 ^ (i *% 29));

        try std.testing.expectEqual(expected, buf[i]);
    }
}

fn runExhaustiveCopyTests(comptime MemImpl: type) !void {
    const guard: usize = 16;
    var src_buf: [600]u8 = undefined;
    var dst_buf: [600]u8 = undefined;

    fillPattern(&src_buf, 0x3C);

    // Exhaustive 0..200 + boundary 255..520 across unaligned offsets 0..17
    const Range = struct { lo: usize, hi: usize };

    const ranges = [_]Range{
        .{ .lo = 0, .hi = 201 },
        .{ .lo = 255, .hi = 521 },
    };

    for (ranges) |r| {
        for (r.lo..r.hi) |len| {
            for (0..18) |src_off| {
                for (0..18) |dst_off| {
                    fillCanary(&dst_buf);

                    const src_start = guard + src_off;
                    const dst_start = guard + dst_off;
                    const src_slice = src_buf[src_start .. src_start + len];
                    const dst_slice = dst_buf[dst_start .. dst_start + len];

                    MemImpl.copyBytes(dst_slice, src_slice);

                    try std.testing.expectEqualSlices(u8, src_slice, dst_slice);
                    try expectCanariesIntact(&dst_buf, dst_start, len);
                }
            }
        }
    }

    // copyBytesSimd64 and copyBytesNonTemporal on sizes 0..260 across unaligned offsets
    for (0..261) |len| {
        for (0..18) |src_off| {
            for (0..18) |dst_off| {
                const src_start = guard + src_off;
                const dst_start = guard + dst_off;
                const src_slice = src_buf[src_start .. src_start + len];
                const dst_slice = dst_buf[dst_start .. dst_start + len];

                fillCanary(&dst_buf);
                MemImpl.copyBytesSimd64(dst_slice, src_slice);

                try std.testing.expectEqualSlices(u8, src_slice, dst_slice);
                try expectCanariesIntact(&dst_buf, dst_start, len);

                fillCanary(&dst_buf);
                MemImpl.copyBytesNonTemporal(dst_slice, src_slice);

                try std.testing.expectEqualSlices(u8, src_slice, dst_slice);
                try expectCanariesIntact(&dst_buf, dst_start, len);
            }
        }
    }
}

fn checkEqlOrder(
    comptime MemImpl: type,
    a: []const u8,
    b: []const u8,
) !void {
    const std_eql = std.mem.eql(u8, a, b);
    const std_ord = std.mem.order(u8, a, b);
    const std_lt = std.mem.lessThan(u8, a, b);

    try std.testing.expectEqual(std_eql, MemImpl.eqlBytes(a, b));
    try std.testing.expectEqual(std_ord, MemImpl.orderBytes(a, b));
    try std.testing.expectEqual(std_lt, MemImpl.lessThanBytes(a, b));
}

fn runExhaustiveCmpTests(comptime MemImpl: type, gpa: std.mem.Allocator) !void {
    const max_len: usize = 65536;
    const offsets = [_]usize{ 0, 1, 3, 7, 15 };
    const a_backing = try gpa.alloc(u8, max_len + 32);

    defer gpa.free(a_backing);

    const b_backing = try gpa.alloc(u8, max_len + 32);

    defer gpa.free(b_backing);

    fillPattern(a_backing, 0x5A);

    const diff_pairs = [_][2]u8{
        .{ 0x00, 0x01 },
        .{ 0x7f, 0x80 },
        .{ 0xfe, 0xff },
    };

    // Exact exhaustive lengths 0..135 + boundary lengths 256, 513, 4096, 65536
    var len_list_buf: [140]usize = undefined;
    var n_lens: usize = 0;

    for (0..136) |l| {
        len_list_buf[n_lens] = l;
        n_lens += 1;
    }

    for ([_]usize{ 256, 513, 4096, 65536 }) |l| {
        len_list_buf[n_lens] = l;
        n_lens += 1;
    }

    for (len_list_buf[0..n_lens]) |len| {
        // Equal pairs across unaligned offsets
        for (offsets) |a_off| {
            for (offsets) |b_off| {
                const a = a_backing[a_off .. a_off + len];
                const b = b_backing[b_off .. b_off + len];

                @memcpy(b, a);

                try checkEqlOrder(MemImpl, a, b);

                // Prefix / different-length tiebreaks (only on a subset of offsets for huge lens)
                if (len <= 513 or (a_off == 1 and b_off == 7) or (a_off == 0 and b_off == 0)) {
                    if (len > 0) {
                        try checkEqlOrder(MemImpl, a[0 .. len - 1], b);
                        try checkEqlOrder(MemImpl, a, b[0 .. len - 1]);
                    }

                    if (len > 17) {
                        try checkEqlOrder(MemImpl, a[0 .. len - 17], b);
                        try checkEqlOrder(MemImpl, a, b[0 .. len - 17]);
                    }

                    try checkEqlOrder(MemImpl, a[0..0], b);
                    try checkEqlOrder(MemImpl, a, b[0..0]);
                }
            }
        }

        // Single-byte mismatch positions
        if (len == 0) continue;

        const a_off: usize = if (len <= 513) 3 else 7;
        const b_off: usize = if (len <= 513) 15 else 1;
        const a = a_backing[a_off .. a_off + len];
        const b = b_backing[b_off .. b_off + len];

        @memcpy(b, a);

        if (len <= 4096) {
            for (0..len) |pos| {
                const orig_a = a[pos];
                const orig_b = b[pos];

                for (diff_pairs) |pair| {
                    a[pos] = pair[0];
                    b[pos] = pair[1];

                    try checkEqlOrder(MemImpl, a, b);

                    a[pos] = pair[1];
                    b[pos] = pair[0];

                    try checkEqlOrder(MemImpl, a, b);
                }

                a[pos] = orig_a;
                b[pos] = orig_b;
            }
        } else {
            // For 65536: exhaustive head 0..512, tail len-512..len, plus prime stride 37 across entire buffer
            var pos: usize = 0;

            while (pos < len) {
                const orig_a = a[pos];
                const orig_b = b[pos];

                for (diff_pairs) |pair| {
                    a[pos] = pair[0];
                    b[pos] = pair[1];

                    try checkEqlOrder(MemImpl, a, b);

                    a[pos] = pair[1];
                    b[pos] = pair[0];

                    try checkEqlOrder(MemImpl, a, b);
                }

                a[pos] = orig_a;
                b[pos] = orig_b;

                if (pos < 511 or pos >= len - 512) {
                    pos += 1;
                } else {
                    const next = pos + 37;

                    pos = if (next > len - 512) len - 512 else next;
                }
            }
        }
    }
}

fn runFixedTests(comptime MemImpl: type) !void {
    const fixed_sizes = [_]usize{ 0, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 24, 31, 32, 33, 48, 63, 64, 65, 128 };
    const guard: usize = 16;
    const offsets = [_]usize{ 0, 1, 3, 7, 15 };

    const diff_pairs = [_][2]u8{
        .{ 0x00, 0x01 },
        .{ 0x7f, 0x80 },
        .{ 0xfe, 0xff },
    };

    var src_buf: [256]u8 = undefined;
    var dst_buf: [256]u8 = undefined;
    var a_buf: [256]u8 = undefined;

    fillPattern(&src_buf, 0x91);

    inline for (fixed_sizes) |N| {
        for (offsets) |src_off| {
            for (offsets) |dst_off| {
                const src_start = guard + src_off;
                const dst_start = guard + dst_off;
                const src_ptr: *const [N]u8 = @ptrCast(src_buf[src_start .. src_start + N].ptr);
                const dst_ptr: *[N]u8 = @ptrCast(dst_buf[dst_start .. dst_start + N].ptr);

                fillCanary(&dst_buf);
                MemImpl.copyBytesFixed(N, dst_ptr, src_ptr);

                try std.testing.expectEqualSlices(u8, src_ptr[0..], dst_ptr[0..]);
                try expectCanariesIntact(&dst_buf, dst_start, N);

                // eqlBytesFixed exact match
                const a_start = guard + src_off;
                const a_slice = a_buf[a_start .. a_start + N];

                @memcpy(a_slice, src_ptr[0..]);

                try std.testing.expect(MemImpl.eqlBytesFixed(N, a_slice, dst_ptr));

                // Length mismatches
                if (N > 0) {
                    try std.testing.expect(!MemImpl.eqlBytesFixed(N, a_buf[a_start .. a_start + N - 1], dst_ptr));
                    try std.testing.expect(!MemImpl.eqlBytesFixed(N, a_buf[a_start..a_start], dst_ptr));
                }

                a_buf[a_start + N] = 0x42;

                try std.testing.expect(!MemImpl.eqlBytesFixed(N, a_buf[a_start .. a_start + N + 1], dst_ptr));

                // Every single byte difference
                for (0..N) |pos| {
                    const orig_a = a_slice[pos];
                    const orig_d = dst_ptr[pos];

                    for (diff_pairs) |pair| {
                        a_slice[pos] = pair[0];
                        dst_ptr[pos] = pair[1];

                        try std.testing.expect(!MemImpl.eqlBytesFixed(N, a_slice, dst_ptr));

                        a_slice[pos] = pair[1];
                        dst_ptr[pos] = pair[0];

                        try std.testing.expect(!MemImpl.eqlBytesFixed(N, a_slice, dst_ptr));
                    }

                    a_slice[pos] = orig_a;
                    dst_ptr[pos] = orig_d;
                }
            }
        }
    }
}

fn runCopySliceTests(comptime MemImpl: type) !void {
    const counts = [_]usize{ 0, 1, 3, 7, 16, 33, 129 };
    // u8
    {
        var src: [140]u8 = undefined;
        var dst: [140]u8 = undefined;

        fillPattern(&src, 0x11);

        for (counts) |n| {
            @memset(&dst, 0xCC);
            MemImpl.copySlice(u8, dst[4 .. 4 + n], src[3 .. 3 + n]);

            try std.testing.expectEqualSlices(u8, src[3 .. 3 + n], dst[4 .. 4 + n]);
            try std.testing.expectEqual(@as(u8, 0xCC), dst[3]);
            try std.testing.expectEqual(@as(u8, 0xCC), dst[4 + n]);
        }
    }

    // u16
    {
        var src: [140]u16 = undefined;
        var dst: [140]u16 = undefined;

        for (&src, 0..) |*v, i| v.* = @truncate(i *% 313 ^ 0xBEEF);

        for (counts) |n| {
            @memset(&dst, 0xDEAD);
            MemImpl.copySlice(u16, dst[2 .. 2 + n], src[1 .. 1 + n]);

            try std.testing.expectEqualSlices(u16, src[1 .. 1 + n], dst[2 .. 2 + n]);
            try std.testing.expectEqual(@as(u16, 0xDEAD), dst[1]);
            try std.testing.expectEqual(@as(u16, 0xDEAD), dst[2 + n]);
        }
    }

    // u32
    {
        var src: [140]u32 = undefined;
        var dst: [140]u32 = undefined;

        for (&src, 0..) |*v, i| v.* = @as(u32, @truncate(i)) *% 0x9E3779B1;

        for (counts) |n| {
            @memset(&dst, 0xCAFEBABE);
            MemImpl.copySlice(u32, dst[2 .. 2 + n], src[3 .. 3 + n]);

            try std.testing.expectEqualSlices(u32, src[3 .. 3 + n], dst[2 .. 2 + n]);
            try std.testing.expectEqual(@as(u32, 0xCAFEBABE), dst[1]);
            try std.testing.expectEqual(@as(u32, 0xCAFEBABE), dst[2 + n]);
        }
    }

    // u64
    {
        var src: [140]u64 = undefined;
        var dst: [140]u64 = undefined;

        for (&src, 0..) |*v, i| v.* = @as(u64, i) *% 0x9E3779B97F4A7C15;

        for (counts) |n| {
            @memset(&dst, 0x0123456789ABCDEF);
            MemImpl.copySlice(u64, dst[2 .. 2 + n], src[1 .. 1 + n]);

            try std.testing.expectEqualSlices(u64, src[1 .. 1 + n], dst[2 .. 2 + n]);
            try std.testing.expectEqual(@as(u64, 0x0123456789ABCDEF), dst[1]);
            try std.testing.expectEqual(@as(u64, 0x0123456789ABCDEF), dst[2 + n]);
        }
    }

    // void (0-sized elements)
    {
        var src: [140]void = undefined;
        var dst: [140]void = undefined;

        for (counts) |n| {
            MemImpl.copySlice(void, dst[0..n], src[0..n]);
        }
    }

    // Non-byte-packed struct with internal padding
    {
        const Pair = struct {
            tag: u8,
            val: u64,
        };

        var src: [140]Pair = undefined;
        var dst: [140]Pair = undefined;

        for (&src, 0..) |*v, i| {
            v.* = .{
                .tag = @truncate(i ^ 0x55),
                .val = @as(u64, i) *% 0xBF58476D1CE4E5B9,
            };
        }

        for (counts) |n| {
            for (&dst) |*v| v.* = .{ .tag = 0xAA, .val = 0xAAAAAAAAAAAAAAAA };

            MemImpl.copySlice(Pair, dst[2 .. 2 + n], src[1 .. 1 + n]);

            for (0..n) |i| {
                try std.testing.expectEqual(src[1 + i].tag, dst[2 + i].tag);
                try std.testing.expectEqual(src[1 + i].val, dst[2 + i].val);
            }

            try std.testing.expectEqual(@as(u8, 0xAA), dst[1].tag);
            try std.testing.expectEqual(@as(u8, 0xAA), dst[2 + n].tag);
        }
    }
}

fn runLargeStreamTests(comptime MemImpl: type, gpa: std.mem.Allocator) !void {
    const sizes = [_]usize{ 262144, 262145, 524311, 1048577 };

    const offset_pairs = [_][2]usize{
        .{ 0, 0 },
        .{ 1, 1 },
        .{ 1, 7 },
        .{ 7, 15 },
        .{ 15, 0 },
    };

    const guard: usize = 16;
    const max_alloc = 1048577 + 64;
    const src_buf = try gpa.alloc(u8, max_alloc);

    defer gpa.free(src_buf);

    const dst_buf = try gpa.alloc(u8, max_alloc);

    defer gpa.free(dst_buf);
    fillPattern(src_buf, 0x7E);

    for (sizes) |len| {
        for (offset_pairs) |pair| {
            const src_start = guard + pair[0];
            const dst_start = guard + pair[1];
            const src = src_buf[src_start .. src_start + len];
            const dst = dst_buf[dst_start .. dst_start + len];

            // copyBytesLarge
            fillCanary(dst_buf[0 .. dst_start + len + guard]);
            MemImpl.copyBytesLarge(dst, src);

            try std.testing.expectEqualSlices(u8, src, dst);
            try expectCanariesIntact(dst_buf, dst_start, len);

            // copyBytesNonTemporal
            fillCanary(dst_buf[0 .. dst_start + len + guard]);
            MemImpl.copyBytesNonTemporal(dst, src);

            try std.testing.expectEqualSlices(u8, src, dst);
            try expectCanariesIntact(dst_buf, dst_start, len);

            // copyBytesSimd64
            fillCanary(dst_buf[0 .. dst_start + len + guard]);
            MemImpl.copyBytesSimd64(dst, src);

            try std.testing.expectEqualSlices(u8, src, dst);
            try expectCanariesIntact(dst_buf, dst_start, len);
            // eqlBytesLarge / orderBytesLarge equal
            try std.testing.expect(MemImpl.eqlBytesLarge(src, dst));
            try std.testing.expectEqual(std.math.Order.eq, MemImpl.orderBytesLarge(src, dst));
            // Prefix mismatch
            try std.testing.expect(!MemImpl.eqlBytesLarge(src[0 .. len - 1], dst));
            try std.testing.expectEqual(std.math.Order.lt, MemImpl.orderBytesLarge(src[0 .. len - 1], dst));
            try std.testing.expectEqual(std.math.Order.gt, MemImpl.orderBytesLarge(src, dst[0 .. len - 1]));

            // Head, mid, tail single-byte diffs
            const spots = [_]usize{ 0, len / 2, len - 1 };

            for (spots) |pos| {
                const orig_d = dst[pos];
                dst[pos] = if (src[pos] == 0xff) 0xfe else src[pos] + 1;

                try std.testing.expect(!MemImpl.eqlBytesLarge(src, dst));
                try std.testing.expectEqual(std.mem.order(u8, src, dst), MemImpl.orderBytesLarge(src, dst));
                try std.testing.expectEqual(std.mem.order(u8, dst, src), MemImpl.orderBytesLarge(dst, src));

                dst[pos] = if (src[pos] == 0x00) 0x01 else src[pos] - 1;

                try std.testing.expect(!MemImpl.eqlBytesLarge(src, dst));
                try std.testing.expectEqual(std.mem.order(u8, src, dst), MemImpl.orderBytesLarge(src, dst));
                try std.testing.expectEqual(std.mem.order(u8, dst, src), MemImpl.orderBytesLarge(dst, src));

                dst[pos] = orig_d;
            }
        }
    }
}

test "zsimd.mem NT_STREAM_THRESHOLD constant" {
    try std.testing.expectEqual(@as(usize, 256 * 1024), zsimd.mem.NT_STREAM_THRESHOLD);
}

test "zsimd.mem exhaustive small/boundary copyBytes, copyBytesSimd64, copyBytesNonTemporal (SIMD and scalar)" {
    try runExhaustiveCopyTests(MemSimd);
    try runExhaustiveCopyTests(MemScalar);
}

test "zsimd.mem exhaustive eqlBytes, orderBytes, lessThanBytes parity with std.mem (SIMD and scalar)" {
    const gpa = std.testing.allocator;

    try runExhaustiveCmpTests(MemSimd, gpa);
    try runExhaustiveCmpTests(MemScalar, gpa);
}

test "zsimd.mem copyBytesFixed and eqlBytesFixed (SIMD and scalar)" {
    try runFixedTests(MemSimd);
    try runFixedTests(MemScalar);
}

test "zsimd.mem copySlice typed elements including zero-sized void and padded structs" {
    try runCopySliceTests(MemSimd);
    try runCopySliceTests(MemScalar);
}

test "zsimd.mem large and non-temporal stream copy/eql/order at aligned and unaligned offsets" {
    const gpa = std.testing.allocator;

    try runLargeStreamTests(MemSimd, gpa);
    try runLargeStreamTests(MemScalar, gpa);
}
