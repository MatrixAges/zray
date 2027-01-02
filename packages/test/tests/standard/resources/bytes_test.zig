const std = @import("std");
const allocation_testing = @import("allocation_testing");
const bytes = @import("bytes_zx");

test "bytes.indexOfAny covers empty, scalar, <=4 SIMD, and >4 fallback paths" {
    const long = "0123456789abcdef0123456789abcdefX\nY\tZ";

    try std.testing.expectEqual(@as(?u64, null), bytes.indexOfAny("", 0, "\n\r"));
    try std.testing.expectEqual(@as(?u64, null), bytes.indexOfAny("abc", 3, "a"));
    try std.testing.expectEqual(@as(?u64, null), bytes.indexOfAny("abc", 0, ""));
    try std.testing.expectEqual(@as(?u64, 2), bytes.indexOfAny("abc", 0, "c"));
    try std.testing.expectEqual(@as(?u64, 33), bytes.indexOfAny(long, 0, "\r\n"));
    try std.testing.expectEqual(@as(?u64, 35), bytes.indexOfAny(long, 34, "\t\r"));
    try std.testing.expectEqual(@as(?u64, 32), bytes.indexOfAny(long, 0, "VWXYZ"));
    try std.testing.expectEqual(@as(?u64, null), bytes.indexOfAny(long, 0, "?!@#"));
}

test "bytes.spanAsciiWhitespace spans spaces tabs CR LF across SIMD chunks" {
    const spaces = @as([40]u8, @splat(' ')) ++ "\t\n\r end";

    try std.testing.expectEqual(@as(u64, 0), bytes.spanAsciiWhitespace("", 0));
    try std.testing.expectEqual(@as(u64, 4), bytes.spanAsciiWhitespace("abcd", 4));
    try std.testing.expectEqual(@as(u64, 0), bytes.spanAsciiWhitespace("abc", 0));
    try std.testing.expectEqual(@as(u64, 44), bytes.spanAsciiWhitespace(spaces, 0));
    try std.testing.expectEqual(@as(u64, 44), bytes.spanAsciiWhitespace(spaces, 31));
    try std.testing.expectEqual(@as(u64, 44), bytes.spanAsciiWhitespace(spaces, 40));
}

test "bytes.readU32Le and readU64Le handle boundaries and little-endian decoding" {
    const raw = [_]u8{ 0x78, 0x56, 0x34, 0x12, 0xef, 0xcd, 0xab, 0x90, 0x01 };

    try std.testing.expectEqual(@as(u32, 0x12345678), try bytes.readU32Le(&raw, 0));
    try std.testing.expectEqual(@as(u64, 0x90abcdef12345678), try bytes.readU64Le(&raw, 0));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU32Le(&raw, 6));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU64Le(&raw, 2));
}

test "bytes.readU16, readU16Le, and readU*Native handle endianness and boundaries" {
    const raw = [_]u8{ 0x78, 0x56, 0x34, 0x12, 0xef, 0xcd, 0xab, 0x90, 0x01 };
    const native = @import("builtin").target.cpu.arch.endian();

    try std.testing.expectEqual(@as(u16, 0x5678), try bytes.readU16(&raw, 0, true));
    try std.testing.expectEqual(@as(u16, 0x7856), try bytes.readU16(&raw, 0, false));
    try std.testing.expectEqual(@as(u16, 0x5678), try bytes.readU16Le(&raw, 0));
    try std.testing.expectEqual(std.mem.readInt(u16, raw[0..2], native), try bytes.readU16Native(&raw, 0));
    try std.testing.expectEqual(std.mem.readInt(u32, raw[0..4], native), try bytes.readU32Native(&raw, 0));
    try std.testing.expectEqual(std.mem.readInt(u64, raw[0..8], native), try bytes.readU64Native(&raw, 0));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU16(&raw, 8, true));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU16Le(&raw, 8));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU16Native(&raw, 8));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU32Native(&raw, 6));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU64Native(&raw, 2));
}

test "bytes.concatAll releases allocations on success and OOM" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            const chunks = [_][]const u8{ "alpha", "-", "beta", "", "-gamma" };
            const joined = try bytes.concatAll(allocator, &chunks);

            defer allocator.free(joined);

            try std.testing.expectEqualStrings("alpha-beta-gamma", joined);
        }
    }.run, .{});
}

test "bytes.lastIndexOfSlice covers empty, single, two-byte, overlapping, boundary, and binary needles" {
    const raw = [_]u8{ 0x00, 0xff, 0x10, 0x00, 0xff, 0x20, 0x00, 0xff };

    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfSlice("", ""));
    try std.testing.expectEqual(@as(?u64, 3), bytes.lastIndexOfSlice("abc", ""));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfSlice("", "a"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfSlice("ab", "abc"));
    try std.testing.expectEqual(@as(?u64, 4), bytes.lastIndexOfSlice("ababa", "a"));
    try std.testing.expectEqual(@as(?u64, 3), bytes.lastIndexOfSlice("ababa", "b"));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfSlice("a", "a"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfSlice("ababa", "z"));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfSlice("ab", "ab"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfSlice("ab", "cd"));
    try std.testing.expectEqual(@as(?u64, 4), bytes.lastIndexOfSlice("abxxab", "ab"));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfSlice("abxxxx", "ab"));
    try std.testing.expectEqual(@as(?u64, 4), bytes.lastIndexOfSlice("xxxxab", "ab"));
    try std.testing.expectEqual(@as(?u64, 1), bytes.lastIndexOfSlice("aaa", "aa"));
    try std.testing.expectEqual(@as(?u64, 16), bytes.lastIndexOfSlice("foo-bar-foo-baz-foo", "foo"));
    try std.testing.expectEqual(@as(?u64, 2), bytes.lastIndexOfSlice("aaaaa", "aaa"));
    try std.testing.expectEqual(@as(?u64, 4), bytes.lastIndexOfSlice("abababa", "aba"));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfSlice("prefix_tail", "prefix"));
    try std.testing.expectEqual(@as(?u64, 5), bytes.lastIndexOfSlice("head_suffix", "suffix"));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfSlice("exact", "exact"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfSlice("axb_ayb", "azb"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfSlice("abc_abd", "abe"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfSlice("xbc_ybc", "zbc"));
    try std.testing.expectEqual(@as(?u64, 6), bytes.lastIndexOfSlice(&raw, &[_]u8{ 0x00, 0xff }));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfSlice(&raw, &[_]u8{ 0x00, 0xff, 0x10 }));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfSlice(&raw, &[_]u8{ 0x00, 0xff, 0x30 }));
}

test "bytes.lastIndexOfText covers ASCII, overlapping, boundaries, missing, and UTF-8 needles" {
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfText("", ""));
    try std.testing.expectEqual(@as(?u64, 3), bytes.lastIndexOfText("abc", ""));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfText("", "a"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfText("ab", "abc"));
    try std.testing.expectEqual(@as(?u64, 4), bytes.lastIndexOfText("ababa", "a"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfText("ababa", "z"));
    try std.testing.expectEqual(@as(?u64, 16), bytes.lastIndexOfText("foo-bar-foo-baz-foo", "foo"));
    try std.testing.expectEqual(@as(?u64, 2), bytes.lastIndexOfText("aaaaa", "aaa"));
    try std.testing.expectEqual(@as(?u64, 4), bytes.lastIndexOfText("abababa", "aba"));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfText("prefix_tail", "prefix"));
    try std.testing.expectEqual(@as(?u64, 5), bytes.lastIndexOfText("head_suffix", "suffix"));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfText("exact", "exact"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfText("axb_ayb", "azb"));
    try std.testing.expectEqual(@as(?u64, 5), bytes.lastIndexOfText("a你b你c", "你"));
    try std.testing.expectEqual(@as(?u64, 12), bytes.lastIndexOfText("你好世界你好", "你好"));
    try std.testing.expectEqual(@as(?u64, 0), bytes.lastIndexOfText("你好世界", "你好"));
    try std.testing.expectEqual(@as(?u64, null), bytes.lastIndexOfText("你好世界", "再见"));
}

test "bytes.writeU16Le, writeU32Le, writeU64Le, and slice writers mutate in-place with bounds and overflow checks" {
    var buf: [40]u8 = @splat(0xaa);

    try bytes.writeU16Le(&buf, 0, 0x1234);
    try bytes.writeU16Le(&buf, 2, 0xabcd);
    try std.testing.expectEqual(@as(u8, 0xaa), buf[4]);
    try std.testing.expectEqual(@as(u16, 0x1234), try bytes.readU16Le(&buf, 0));
    try std.testing.expectEqual(@as(u16, 0xabcd), try bytes.readU16Le(&buf, 2));
    try bytes.writeU32Le(&buf, 0, 0x89abcdef);
    try bytes.writeU32Le(&buf, 5, 0x10203040);
    try std.testing.expectEqual(@as(u8, 0xaa), buf[4]);
    try std.testing.expectEqual(@as(u8, 0xaa), buf[9]);
    try std.testing.expectEqual(@as(u32, 0x89abcdef), try bytes.readU32Le(&buf, 0));
    try std.testing.expectEqual(@as(u32, 0x10203040), try bytes.readU32Le(&buf, 5));
    try bytes.writeU64Le(&buf, 0, 0x0102030405060708);
    try bytes.writeU64Le(&buf, 10, 0x1122334455667788);
    try std.testing.expectEqual(@as(u8, 0xaa), buf[9]);
    try std.testing.expectEqual(@as(u8, 0xaa), buf[18]);
    try std.testing.expectEqual(@as(u64, 0x0102030405060708), try bytes.readU64Le(&buf, 0));
    try std.testing.expectEqual(@as(u64, 0x1122334455667788), try bytes.readU64Le(&buf, 10));

    const vals32 = [_]u32{ 0x11223344, 0x55667788 };

    try bytes.writeU32sLe(&buf, buf.len, &.{});
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU32sLe(&buf, buf.len + 1, &.{}));
    try bytes.writeU32sLe(&buf, 19, &vals32);
    try std.testing.expectEqual(@as(u8, 0xaa), buf[18]);
    try std.testing.expectEqual(@as(u8, 0xaa), buf[27]);
    try std.testing.expectEqual(@as(u32, 0x11223344), try bytes.readU32Le(&buf, 19));
    try std.testing.expectEqual(@as(u32, 0x55667788), try bytes.readU32Le(&buf, 23));

    var qbuf: [24]u8 = @splat(0x55);
    const vals64 = [_]u64{ 0x0102030405060708, 0x1112131415161718 };

    try bytes.writeU64sLe(&qbuf, qbuf.len, &.{});
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU64sLe(&qbuf, qbuf.len + 1, &.{}));
    try bytes.writeU64sLe(&qbuf, 1, &vals64);
    try std.testing.expectEqual(@as(u8, 0x55), qbuf[0]);
    try std.testing.expectEqual(@as(u8, 0x55), qbuf[17]);
    try std.testing.expectEqual(@as(u64, 0x0102030405060708), try bytes.readU64Le(&qbuf, 1));
    try std.testing.expectEqual(@as(u64, 0x1112131415161718), try bytes.readU64Le(&qbuf, 9));
    try bytes.writeBytes(&buf, buf.len, "");
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeBytes(&buf, buf.len + 1, ""));
    try bytes.writeBytes(&buf, 28, "hello!");
    try std.testing.expectEqual(@as(u8, 0xaa), buf[27]);
    try std.testing.expectEqual(@as(u8, 0xaa), buf[34]);
    try std.testing.expectEqualStrings("hello!", buf[28..34]);

    var small: [10]u8 = @splat(0);

    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU16Le(&small, 9, 1));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU16Le(&small, std.math.maxInt(u64), 1));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU32Le(&small, 7, 1));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU32Le(&small, std.math.maxInt(u64), 1));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU64Le(&small, 3, 1));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU64Le(&small, std.math.maxInt(u64), 1));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU32sLe(&small, 3, &vals32));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU32sLe(&small, std.math.maxInt(u64), &vals32));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU64sLe(&small, 0, &vals64));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeU64sLe(&small, std.math.maxInt(u64), &vals64));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeBytes(&small, 5, "hello!"));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.writeBytes(&small, std.math.maxInt(u64), "a"));
}

test "bytes in-place writers perform zero extra heap allocations across repeated calls" {
    const CountingAllocator = struct {
        child: std.mem.Allocator,
        alloc_count: usize = 0,
        alloc_bytes: usize = 0,
        fn allocator(self: *@This()) std.mem.Allocator {
            return .{
                .ptr = self,
                .vtable = &vtable,
            };
        }

        const vtable: std.mem.Allocator.VTable = .{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        };
        fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const ptr = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;

            self.alloc_count += 1;
            self.alloc_bytes += len;

            return ptr;
        }
        fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            if (!self.child.rawResize(memory, alignment, new_len, ret_addr)) return false;

            if (new_len > memory.len) {
                self.alloc_bytes += new_len - memory.len;
            }

            return true;
        }
        fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const ptr = self.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;

            if (new_len > memory.len) {
                self.alloc_bytes += new_len - memory.len;
            }

            return ptr;
        }
        fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            self.child.rawFree(memory, alignment, ret_addr);
        }
    };

    var c1 = CountingAllocator{ .child = std.testing.allocator };
    var c64 = CountingAllocator{ .child = std.testing.allocator };
    const out1 = try bytes.writeBatchInPlace(c1.allocator(), 1, "hello!");

    defer c1.allocator().free(out1);

    const out64 = try bytes.writeBatchInPlace(c64.allocator(), 64, "hello!");

    defer c64.allocator().free(out64);

    try std.testing.expectEqualSlices(u8, out1, out64);
    try std.testing.expectEqual(@as(u16, 0x1234), try bytes.readU16Le(out64, 0));
    try std.testing.expectEqual(@as(u32, 0x89abcdef), try bytes.readU32Le(out64, 2));
    try std.testing.expectEqual(@as(u64, 0x0102030405060708), try bytes.readU64Le(out64, 6));
    try std.testing.expectEqualStrings("hello!", out64[14..20]);
    try std.testing.expectEqual(c1.alloc_count, c64.alloc_count);
    try std.testing.expectEqual(c1.alloc_bytes, c64.alloc_bytes);
}
