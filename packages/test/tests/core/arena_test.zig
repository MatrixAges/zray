const std = @import("std");
const Arena = @import("zx").Arena;

test "ScratchArena resize and remap grow last allocation in place" {
    const MockChild = struct {
        reserved: [16384]u8 align(16) = undefined,
        used: bool = false,
        resize_calls: usize = 0,
        limit: usize = 16384,
        fn allocator(self: *@This()) std.mem.Allocator {
            return .{
                .ptr = self,
                .vtable = &.{
                    .alloc = rawAlloc,
                    .resize = rawResize,
                    .remap = rawRemap,
                    .free = rawFree,
                },
            };
        }
        fn rawAlloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            if (self.used or alignment.toByteUnits() > 16 or len > @min(self.reserved.len, self.limit)) return null;

            self.used = true;

            return self.reserved[0..len].ptr;
        }
        fn rawResize(ctx: *anyopaque, memory: []u8, _: std.mem.Alignment, new_len: usize, _: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            self.resize_calls += 1;

            if (@intFromPtr(memory.ptr) != @intFromPtr(&self.reserved)) return false;

            return new_len <= @min(self.reserved.len, self.limit);
        }
        fn rawRemap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
            return null;
        }
        fn rawFree(ctx: *anyopaque, memory: []u8, _: std.mem.Alignment, _: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            if (@intFromPtr(memory.ptr) == @intFromPtr(&self.reserved)) self.used = false;
        }
    };

    // 1. minimum_chunk == 0: last allocation grows in place (and falls back from 1.5x to exact required)
    {
        var mock: MockChild = .{};
        var arena = Arena.initSmall(mock.allocator());

        defer arena.deinit();

        const a = arena.allocator();
        const first = try a.alloc(u8, 32);

        @memset(first, 0xAB);

        const last = try a.alloc(u8, 2500);

        @memset(last, 0xCD);

        // Non-last allocation cannot grow in place
        const calls_before = mock.resize_calls;

        try std.testing.expect(!a.resize(first, 64));
        try std.testing.expectEqual(calls_before, mock.resize_calls);

        // Cap child limit below 1.5x growth target (~3750+) but above exact required (~3232 + header <= 3400)
        mock.limit = 3400;

        const grown = a.remap(last, 3200) orelse return error.TestUnexpectedResult;

        try std.testing.expectEqual(last.ptr, grown.ptr);
        try std.testing.expectEqual(calls_before + 2, mock.resize_calls);

        const expected_cd: [2500]u8 = @splat(0xCD);
        const expected_ab: [32]u8 = @splat(0xAB);

        try std.testing.expectEqualSlices(u8, &expected_cd, grown[0..2500]);
        try std.testing.expectEqualSlices(u8, &expected_ab, first);
    }
    // 2. minimum_chunk > 0 (default): last allocation also grows in place via rawResize
    {
        var mock: MockChild = .{};
        var arena = Arena.init(mock.allocator());

        defer arena.deinit();

        const a = arena.allocator();
        const buf = try a.alloc(u8, 64);

        @memset(buf, 0x5A);

        const initial_cap = arena.queryCapacity();
        const grown = a.remap(buf, initial_cap + 256) orelse return error.TestUnexpectedResult;

        try std.testing.expectEqual(buf.ptr, grown.ptr);
        try std.testing.expect(mock.resize_calls >= 1);
        try std.testing.expect(arena.queryCapacity() >= initial_cap + 256);

        const expected_5a: [64]u8 = @splat(0x5A);

        try std.testing.expectEqualSlices(u8, &expected_5a, grown[0..64]);
    }
}
