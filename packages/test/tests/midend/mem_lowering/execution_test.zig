const std = @import("std");
const program = @import("program");
const program_abi = @import("program_abi");
const allocation_testing = @import("allocation_testing");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;
const ZxMem = program_abi.zx.mem;
const generated_program_src = @embedFile("generated_program_src");
const generated_program_abi = @embedFile("generated_program_abi");

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) raw.* else raw;
}

const ProgramInput = @typeInfo(@TypeOf(program.execute)).@"fn".param_types[1].?;

const ProgramOutput = blk: {
    const ret = @typeInfo(@TypeOf(program.execute)).@"fn".return_type.?;
    const payload = @typeInfo(ret).error_union.payload;

    break :blk if (@typeInfo(payload) == .pointer) @typeInfo(payload).pointer.child else payload;
};

fn run(arena: *Arena, input: ProgramInput) !ProgramOutput {
    const raw = try program.execute(arena, input);

    return unwrapResult(raw);
}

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

        try testing.expectEqual(expected, buf[i]);
    }

    for (start + len..start + len + guard) |i| {
        const expected: u8 = @truncate(0xA5 ^ (i *% 29));

        try testing.expectEqual(expected, buf[i]);
    }
}

fn expectBool(arena: *Arena, input: ProgramInput, expected: bool) !void {
    _ = arena.reset(.retain_capacity);

    const out = try run(arena, input);

    switch (out) {
        .Bool => |b| try testing.expectEqual(expected, b),
        else => return error.UnexpectedOutputVariant,
    }
}

fn expectBytes(arena: *Arena, input: ProgramInput, expected: []const u8) !void {
    _ = arena.reset(.retain_capacity);

    const out = try run(arena, input);

    switch (out) {
        .Bytes => |b| try testing.expectEqualSlices(u8, expected, b),
        else => return error.UnexpectedOutputVariant,
    }
}

fn expectText(arena: *Arena, input: ProgramInput, expected: []const u8) !void {
    _ = arena.reset(.retain_capacity);

    const out = try run(arena, input);

    switch (out) {
        .Text => |t| try testing.expectEqualSlices(u8, expected, t),
        else => return error.UnexpectedOutputVariant,
    }
}

test "codegen: program.zig uses zx.mem lowering and program_abi.zig exposes tiered helpers" {
    try testing.expect(std.mem.indexOf(u8, generated_program_src, ").mem).eql(") != null);
    try testing.expect(std.mem.indexOf(u8, generated_program_src, ").mem).lessThanBytes(") != null);
    try testing.expect(std.mem.indexOf(u8, generated_program_src, ").mem).copy(") != null);
    try testing.expect(std.mem.indexOf(u8, generated_program_src, "std.mem.eql(u8") == null);
    try testing.expect(std.mem.indexOf(u8, generated_program_src, "std.mem.lessThan(u8") == null);
    try testing.expect(std.mem.indexOf(u8, generated_program_abi, "copyBytesLarge") != null);
    try testing.expect(std.mem.indexOf(u8, generated_program_abi, "eqlBytesLarge") != null);
    try testing.expect(std.mem.indexOf(u8, generated_program_abi, "lessThanBytesLarge") != null);
}

test "exhaustive 0..520 byte equality and mismatch at 0/1/mid/len-2/len-1 across unaligned offsets" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    var a_backing: [560]u8 = undefined;
    var b_backing: [560]u8 = undefined;

    fillPattern(&a_backing, 0x3C);

    const offsets = [_]usize{ 0, 1, 3, 7, 15 };

    for (0..521) |len| {
        for (offsets) |a_off| {
            for (offsets) |b_off| {
                const a = a_backing[a_off .. a_off + len];
                const b = b_backing[b_off .. b_off + len];

                @memcpy(b, a);

                try expectBool(&arena, .{ .StrEq = .{ .a = a, .b = b } }, true);
                try expectBool(&arena, .{ .StrNeq = .{ .a = a, .b = b } }, false);
                try testing.expect(ZxMem.eqlBytes(a, b));

                if (len > 0) {
                    try expectBool(&arena, .{ .StrEq = .{ .a = a[0 .. len - 1], .b = b } }, false);
                    try expectBool(&arena, .{ .StrNeq = .{ .a = a, .b = b[0 .. len - 1] } }, true);
                }

                if (a_off == 1 and b_off == 7 and len > 0) {
                    const positions = [_]usize{
                        0,
                        @min(1, len - 1),
                        len / 2,
                        if (len >= 2) len - 2 else 0,
                        len - 1,
                    };

                    for (positions) |pos| {
                        b[pos] ^= 0x5A;

                        try expectBool(&arena, .{ .StrEq = .{ .a = a, .b = b } }, false);
                        try expectBool(&arena, .{ .StrNeq = .{ .a = a, .b = b } }, true);
                        try testing.expect(!ZxMem.eqlBytes(a, b));

                        b[pos] ^= 0x5A;
                    }
                }
            }
        }
    }
}

test "fixed literal equality checks across 0..64 lengths and unaligned buffers" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const Cases = struct {
        fn checkLit(a: *Arena, comptime variant: []const u8, lit: []const u8) !void {
            var buf: [96]u8 = undefined;

            for ([_]usize{ 0, 1, 3, 7, 15 }) |off| {
                const slice = buf[off .. off + lit.len];

                @memcpy(slice, lit);

                try expectBool(a, @unionInit(program.Input, variant, slice), true);

                if (lit.len > 0) {
                    const positions = [_]usize{
                        0,
                        @min(1, lit.len - 1),
                        lit.len / 2,
                        if (lit.len >= 2) lit.len - 2 else 0,
                        lit.len - 1,
                    };

                    for (positions) |pos| {
                        slice[pos] ^= 0x01;

                        try expectBool(a, @unionInit(program.Input, variant, slice), false);

                        slice[pos] ^= 0x01;
                    }

                    try expectBool(a, @unionInit(program.Input, variant, slice[0 .. lit.len - 1]), false);
                }

                var longer: [96]u8 = undefined;

                @memcpy(longer[0..lit.len], lit);

                longer[lit.len] = '!';

                try expectBool(a, @unionInit(program.Input, variant, longer[0 .. lit.len + 1]), false);
            }
        }
    };

    try Cases.checkLit(&arena, "StrEqLit0", "");
    try Cases.checkLit(&arena, "StrEqLit1", "a");
    try Cases.checkLit(&arena, "StrEqLit3", "abc");
    try Cases.checkLit(&arena, "StrEqLit5", "hello");
    try Cases.checkLit(&arena, "StrEqLit8", "abcdefgh");
    try Cases.checkLit(&arena, "StrEqLit16", "0123456789abcdef");
    try Cases.checkLit(&arena, "StrEqLit24", "0123456789abcdefghijklmn");
    try Cases.checkLit(&arena, "StrEqLit32", "0123456789abcdef0123456789abcdef");
    try Cases.checkLit(&arena, "StrEqLit64", "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
}

test "zx.mem primitives copyBytes/copyBytesFixed/eqlBytesFixed/lessThanBytes parity and canaries" {
    const guard: usize = 16;
    var src_buf: [600]u8 = undefined;
    var dst_buf: [600]u8 = undefined;

    fillPattern(&src_buf, 0x71);

    for (0..521) |len| {
        for ([_]usize{ 0, 1, 3, 7, 15 }) |src_off| {
            for ([_]usize{ 0, 1, 3, 7, 15 }) |dst_off| {
                fillCanary(&dst_buf);

                const src_start = guard + src_off;
                const dst_start = guard + dst_off;
                const src_slice = src_buf[src_start .. src_start + len];
                const dst_slice = dst_buf[dst_start .. dst_start + len];

                ZxMem.copyBytes(dst_slice, src_slice);

                try testing.expectEqualSlices(u8, src_slice, dst_slice);
                try expectCanariesIntact(&dst_buf, dst_start, len);
            }
        }
    }

    inline for (.{ 0, 1, 2, 3, 4, 7, 8, 15, 16, 17, 24, 32, 48, 64 }) |N| {
        for ([_]usize{ 0, 1, 3, 7 }) |src_off| {
            for ([_]usize{ 0, 1, 3, 7 }) |dst_off| {
                fillCanary(&dst_buf);

                const src_start = guard + src_off;
                const dst_start = guard + dst_off;
                const sp: *const [N]u8 = @ptrCast(src_buf[src_start..].ptr);
                const dp: *[N]u8 = @ptrCast(dst_buf[dst_start..].ptr);

                ZxMem.copyBytesFixed(N, dp, sp);

                try testing.expectEqualSlices(u8, sp[0..], dp[0..]);
                try expectCanariesIntact(&dst_buf, dst_start, N);
                try testing.expect(ZxMem.eqlBytesFixed(N, dp[0..], sp));

                if (N > 0) {
                    dp[N - 1] ^= 0x01;

                    try testing.expect(!ZxMem.eqlBytesFixed(N, dp[0..], sp));

                    dp[N - 1] ^= 0x01;
                    dp[0] ^= 0x01;

                    try testing.expect(!ZxMem.eqlBytesFixed(N, dp[0..], sp));

                    dp[0] ^= 0x01;
                }
            }
        }
    }

    var a_buf: [600]u8 = undefined;
    var b_buf: [600]u8 = undefined;

    fillPattern(&a_buf, 0x22);

    const diff_pairs = [_][2]u8{
        .{ 0x00, 0x01 },
        .{ 0x7f, 0x80 },
        .{ 0xfe, 0xff },
    };

    for ([_]usize{ 0, 1, 2, 3, 4, 7, 8, 15, 16, 17, 31, 32, 33, 63, 64, 65, 128, 255, 513, 520 }) |len| {
        const a = a_buf[1 .. 1 + len];
        const b = b_buf[7 .. 7 + len];

        @memcpy(b, a);

        try testing.expectEqual(std.mem.lessThan(u8, a, b), ZxMem.lessThanBytes(a, b));

        if (len > 0) {
            try testing.expectEqual(std.mem.lessThan(u8, a[0 .. len - 1], b), ZxMem.lessThanBytes(a[0 .. len - 1], b));
            try testing.expectEqual(std.mem.lessThan(u8, a, b[0 .. len - 1]), ZxMem.lessThanBytes(a, b[0 .. len - 1]));

            for (diff_pairs) |pair| {
                for ([_]usize{ 0, len / 2, len - 1 }) |pos| {
                    const orig_a = a[pos];
                    const orig_b = b[pos];
                    a[pos] = pair[0];
                    b[pos] = pair[1];

                    try testing.expectEqual(std.mem.lessThan(u8, a, b), ZxMem.lessThanBytes(a, b));
                    try testing.expectEqual(std.mem.lessThan(u8, b, a), ZxMem.lessThanBytes(b, a));

                    a[pos] = orig_a;
                    b[pos] = orig_b;
                }
            }
        }
    }
}

test "large 4KB, 64KB, 256KB, and 1MB concatBytes and strEq parity" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const sizes = [_]usize{ 4096, 65536, 262144, 1048576 };

    for (sizes) |len| {
        const a = try allocator.alloc(u8, len + 16);

        defer allocator.free(a);

        const b = try allocator.alloc(u8, len + 16);

        defer allocator.free(b);
        fillPattern(a, 0x19);
        fillPattern(b, 0x83);

        const a_slice = a[3 .. 3 + len];
        const b_slice = b[11 .. 11 + len];
        const expected = try allocator.alloc(u8, len * 2);

        defer allocator.free(expected);
        @memcpy(expected[0..len], a_slice);
        @memcpy(expected[len..], b_slice);

        try expectBytes(&arena, .{ .ConcatBytes = .{ .a = a_slice, .b = b_slice } }, expected);

        @memcpy(b_slice, a_slice);

        try expectBool(&arena, .{ .StrEq = .{ .a = a_slice, .b = b_slice } }, true);
        try expectBool(&arena, .{ .StrNeq = .{ .a = a_slice, .b = b_slice } }, false);
        try testing.expect(ZxMem.eqlBytes(a_slice, b_slice));

        for ([_]usize{ 0, len / 2, len - 1 }) |pos| {
            b_slice[pos] ^= 0x01;

            try expectBool(&arena, .{ .StrEq = .{ .a = a_slice, .b = b_slice } }, false);
            try expectBool(&arena, .{ .StrNeq = .{ .a = a_slice, .b = b_slice } }, true);
            try testing.expect(!ZxMem.eqlBytes(a_slice, b_slice));
            try testing.expectEqual(std.mem.lessThan(u8, a_slice, b_slice), ZxMem.lessThanBytes(a_slice, b_slice));

            b_slice[pos] ^= 0x01;
        }
    }
}

test "concatU64, spliceBytes, appendStr, sortStrings, and mapLookup correctness" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();
    // concatU64
    {
        const u_a = [_]u64{ 10, 20, 30, 0xdeadbeefcafebabe };
        const u_b = [_]u64{ 40, 50, 0x0123456789abcdef };
        const expected = u_a ++ u_b;
        _ = arena.reset(.retain_capacity);

        const out = try run(&arena, .{ .ConcatU64 = .{ .a = &u_a, .b = &u_b } });

        switch (out) {
            .U64List => |xs| try testing.expectEqualSlices(u64, &expected, xs),
            else => return error.UnexpectedOutputVariant,
        }

        _ = arena.reset(.retain_capacity);

        const empty_out = try run(&arena, .{ .ConcatU64 = .{ .a = &.{}, .b = &u_b } });

        switch (empty_out) {
            .U64List => |xs| try testing.expectEqualSlices(u64, &u_b, xs),
            else => return error.UnexpectedOutputVariant,
        }
    }

    // spliceBytes
    {
        const base = "0123456789abcdef";

        try expectBytes(&arena, .{ .SpliceBytes = .{ .a = base, .start = 4, .count = 4, .rep = "WXYZ" } }, "0123WXYZ89abcdef");
        try expectBytes(&arena, .{ .SpliceBytes = .{ .a = base, .start = 0, .count = 3, .rep = "AB" } }, "AB3456789abcdef");
        try expectBytes(&arena, .{ .SpliceBytes = .{ .a = base, .start = 16, .count = 0, .rep = "tail" } }, "0123456789abcdeftail");
        try expectBytes(&arena, .{ .SpliceBytes = .{ .a = base, .start = 2, .count = 10, .rep = "" } }, "01cdef");
        try expectBytes(&arena, .{ .SpliceBytes = .{ .a = "", .start = 0, .count = 0, .rep = "fresh" } }, "fresh");
    }

    // appendStr
    {
        try expectText(&arena, .{ .AppendStr = .{ .a = "", .b = "" } }, "");
        try expectText(&arena, .{ .AppendStr = .{ .a = "", .b = "abc" } }, "abc");
        try expectText(&arena, .{ .AppendStr = .{ .a = "hello", .b = "" } }, "hello");
        try expectText(&arena, .{ .AppendStr = .{ .a = "hello ", .b = "world!" } }, "hello world!");

        const large_a = try allocator.alloc(u8, 4096);

        defer allocator.free(large_a);

        const large_b = try allocator.alloc(u8, 4096);

        defer allocator.free(large_b);
        @memset(large_a, 'A');
        @memset(large_b, 'B');

        const large_expected = try allocator.alloc(u8, 8192);

        defer allocator.free(large_expected);
        @memset(large_expected[0..4096], 'A');
        @memset(large_expected[4096..], 'B');

        try expectText(&arena, .{ .AppendStr = .{ .a = large_a, .b = large_b } }, large_expected);
    }

    // sortStrings matching std.mem.lessThan
    {
        const long_prefix = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        const long_a = long_prefix ++ "a_tail_0001";
        const long_b = long_prefix ++ "b_tail_0001";
        const long_c = long_prefix ++ "a_tail_0001_longer";

        const raw_items = [_][]const u8{
            "zeta",
            "\xff",
            "alpha",
            "",
            "\x80",
            "ab",
            "\x7f",
            "a",
            long_b,
            long_c,
            "abc",
            long_a,
            "alpha",
            "\x00",
        };
        var expected_items = raw_items;

        std.mem.sort([]const u8, &expected_items, {}, struct {
            fn lt(_: void, lhs: []const u8, rhs: []const u8) bool {
                return std.mem.lessThan(u8, lhs, rhs);
            }
        }.lt);

        _ = arena.reset(.retain_capacity);

        const out = try run(&arena, .{ .SortStrings = &raw_items });

        switch (out) {
            .Strings => |sorted| {
                try testing.expectEqual(expected_items.len, sorted.len);

                for (expected_items, sorted) |exp, act| {
                    try testing.expectEqualSlices(u8, exp, act);
                }
            },
            else => return error.UnexpectedOutputVariant,
        }
    }

    // mapLookup
    {
        const keys = [_][]const u8{
            "k1",
            "medium_key_16_bytes",
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef_end_a",
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef_end_b",
            "k1",
        };

        const vals = [_]u64{ 11, 22, 33, 44, 99 };

        const Checks = struct {
            fn check(a: *Arena, ks: []const []const u8, vs: []const u64, q: []const u8, exp: u64) !void {
                _ = a.reset(.retain_capacity);

                const res = try run(a, .{ .MapLookup = .{ .keys = ks, .vals = vs, .query = q } });

                switch (res) {
                    .U64Val => |v| try testing.expectEqual(exp, v),
                    else => return error.UnexpectedOutputVariant,
                }
            }
        };

        try Checks.check(&arena, &.{}, &.{}, "k1", 0);
        try Checks.check(&arena, &keys, &vals, "k1", 99);
        try Checks.check(&arena, &keys, &vals, "medium_key_16_bytes", 22);
        try Checks.check(&arena, &keys, &vals, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef_end_a", 33);
        try Checks.check(&arena, &keys, &vals, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef_end_b", 44);
        try Checks.check(&arena, &keys, &vals, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef_end_c", 0);
    }
}

test "OOM allocation failure cleanup across all zx.mem paths" {
    const OomSuite = struct {
        fn exercise(memory: std.mem.Allocator) !void {
            var arena = Arena.init(memory);

            defer arena.deinit();

            const eq_out = try run(&arena, .{ .StrEq = .{ .a = "0123456789abcdef", .b = "0123456789abcdef" } });

            switch (eq_out) {
                .Bool => |b| try testing.expect(b),
                else => return error.UnexpectedOutputVariant,
            }

            const lit_out = try run(&arena, .{ .StrEqLit16 = "0123456789abcdef" });

            switch (lit_out) {
                .Bool => |b| try testing.expect(b),
                else => return error.UnexpectedOutputVariant,
            }

            const app_out = try run(&arena, .{ .AppendStr = .{ .a = "alpha_", .b = "omega_0123456789" } });

            switch (app_out) {
                .Text => |t| try testing.expectEqualStrings("alpha_omega_0123456789", t),
                else => return error.UnexpectedOutputVariant,
            }

            const cat_out = try run(&arena, .{ .ConcatBytes = .{ .a = "0123456789", .b = "abcdef" } });

            switch (cat_out) {
                .Bytes => |bs| try testing.expectEqualStrings("0123456789abcdef", bs),
                else => return error.UnexpectedOutputVariant,
            }

            const u64_out = try run(&arena, .{ .ConcatU64 = .{ .a = &.{ 1, 2 }, .b = &.{ 3, 4 } } });

            switch (u64_out) {
                .U64List => |xs| try testing.expectEqualSlices(u64, &.{ 1, 2, 3, 4 }, xs),
                else => return error.UnexpectedOutputVariant,
            }

            const spl_out = try run(&arena, .{ .SpliceBytes = .{ .a = "abcdef", .start = 2, .count = 2, .rep = "XY" } });

            switch (spl_out) {
                .Bytes => |bs| try testing.expectEqualStrings("abXYef", bs),
                else => return error.UnexpectedOutputVariant,
            }

            const sort_out = try run(&arena, .{ .SortStrings = &.{ "charlie", "alpha", "bravo" } });

            switch (sort_out) {
                .Strings => |ss| {
                    try testing.expectEqual(@as(usize, 3), ss.len);
                    try testing.expectEqualStrings("alpha", ss[0]);
                    try testing.expectEqualStrings("bravo", ss[1]);
                    try testing.expectEqualStrings("charlie", ss[2]);
                },
                else => return error.UnexpectedOutputVariant,
            }

            const map_out = try run(&arena, .{ .MapLookup = .{
                .keys = &.{ "one", "two" },
                .vals = &.{ 1, 2 },
                .query = "two",
            } });

            switch (map_out) {
                .U64Val => |v| try testing.expectEqual(@as(u64, 2), v),
                else => return error.UnexpectedOutputVariant,
            }
        }
    };

    try allocation_testing.checkAllAllocationFailures(testing.allocator, OomSuite.exercise, .{});
}
