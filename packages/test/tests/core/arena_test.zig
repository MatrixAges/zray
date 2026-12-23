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

test "Arena contains and containsSlice track bounding box across single and multi-chunk lifecycles" {
    const rodata: []const u8 = "static-rodata-slice";
    var stack_buf: [64]u8 = @splat(0x11);
    // 1. Empty arena
    {
        var arena = Arena.init(std.testing.allocator);

        defer arena.deinit();

        try std.testing.expectEqual(std.math.maxInt(usize), arena.min_addr);
        try std.testing.expectEqual(@as(usize, 0), arena.max_addr);
        try std.testing.expect(!arena.contains(@intFromPtr(rodata.ptr)));
        try std.testing.expect(!arena.contains(@intFromPtr(&stack_buf)));
        try std.testing.expect(!arena.containsSlice(rodata.ptr, rodata.len));
        try std.testing.expect(!arena.containsSlice(stack_buf[0..0].ptr, 0));
    }

    // 2. initCapacity & single-chunk boundaries
    {
        var arena = try Arena.initCapacity(std.testing.allocator, 256);

        defer arena.deinit();

        try std.testing.expect(arena.min_addr < arena.max_addr);
        try std.testing.expect(!arena.contains(arena.min_addr));

        const a = arena.allocator();
        const s = try a.alloc(u8, 64);

        try std.testing.expect(arena.contains(@intFromPtr(s.ptr)));
        try std.testing.expect(arena.contains(@intFromPtr(s.ptr) + 63));
        try std.testing.expect(!arena.contains(@intFromPtr(s.ptr) + 64));
        try std.testing.expect(!arena.contains(@intFromPtr(s.ptr) - 1));
        try std.testing.expect(arena.containsSlice(s.ptr, s.len));
        try std.testing.expect(!arena.containsSlice(s.ptr, 0));
        try std.testing.expect(!arena.containsSlice(rodata.ptr, rodata.len));
    }

    // 3. Multi-chunk, rewind, rewindRetainingCapacity, reset(limit), reset(0)
    {
        var arena = Arena.init(std.testing.allocator);

        defer arena.deinit();

        const a = arena.allocator();
        const first = try a.alloc(u8, 128);
        const cp = arena.checkpoint();
        const second = try a.alloc(u8, 8192);
        const third = try a.alloc(u8, 16384);

        try std.testing.expect(arena.containsSlice(first.ptr, first.len));
        try std.testing.expect(arena.containsSlice(second.ptr, second.len));
        try std.testing.expect(arena.containsSlice(third.ptr, third.len));
        try std.testing.expect(!arena.containsSlice(rodata.ptr, rodata.len));
        try std.testing.expect(!arena.containsSlice(stack_buf[0..].ptr, stack_buf.len));

        // rewind releases later chunks and recomputes bounding box
        arena.rewind(cp);

        try std.testing.expect(arena.containsSlice(first.ptr, first.len));
        try std.testing.expect(!arena.contains(@intFromPtr(second.ptr)));
        try std.testing.expect(!arena.contains(@intFromPtr(third.ptr)));

        // Re-allocate across chunks and test rewindRetainingCapacity
        const fourth = try a.alloc(u8, 8192);

        try std.testing.expect(arena.containsSlice(fourth.ptr, fourth.len));

        arena.rewindRetainingCapacity(cp);

        try std.testing.expect(arena.containsSlice(first.ptr, first.len));
        try std.testing.expect(!arena.contains(@intFromPtr(fourth.ptr)));

        // reset retaining first chunk: live bytes become 0 so contains returns false
        arena.reset(4096);

        try std.testing.expect(!arena.contains(@intFromPtr(first.ptr)));
        try std.testing.expect(arena.min_addr < arena.max_addr);

        const reused = try a.alloc(u8, 64);

        try std.testing.expect(arena.containsSlice(reused.ptr, reused.len));

        // reset(0) releases all chunks and resets bounding box to empty
        arena.reset(0);

        try std.testing.expectEqual(std.math.maxInt(usize), arena.min_addr);
        try std.testing.expectEqual(@as(usize, 0), arena.max_addr);
        try std.testing.expect(!arena.contains(@intFromPtr(reused.ptr)));
    }
}

test "Arena contains updates bounding box on growChunk" {
    const MockChild = struct {
        reserved: [16384]u8 align(16) = undefined,
        used: bool = false,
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

            if (self.used or alignment.toByteUnits() > 16 or len > self.reserved.len) return null;

            self.used = true;

            return self.reserved[0..len].ptr;
        }
        fn rawResize(ctx: *anyopaque, memory: []u8, _: std.mem.Alignment, new_len: usize, _: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            return @intFromPtr(memory.ptr) == @intFromPtr(&self.reserved) and new_len <= self.reserved.len;
        }
        fn rawRemap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
            return null;
        }
        fn rawFree(ctx: *anyopaque, memory: []u8, _: std.mem.Alignment, _: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            if (@intFromPtr(memory.ptr) == @intFromPtr(&self.reserved)) self.used = false;
        }
    };

    var mock: MockChild = .{};
    var arena = Arena.initSmall(mock.allocator());

    defer arena.deinit();

    const a = arena.allocator();
    const buf = try a.alloc(u8, 64);
    const old_max = arena.max_addr;
    const grown = a.remap(buf, 4096) orelse return error.TestUnexpectedResult;

    try std.testing.expect(arena.max_addr > old_max);
    try std.testing.expect(arena.contains(@intFromPtr(grown.ptr) + 4095));
    try std.testing.expect(!arena.contains(@intFromPtr(grown.ptr) + 4096));
}

const zx = @import("zx");
const rt = zx.memory.debug_rt;

test "ScratchArena scrubs retained bytes before reuse" {
    if (comptime !rt.enabled) return error.SkipZigTest;

    rt.setTestOverride(rt.scrub_bit);
    defer zx.memory.debug_rt.setTestOverride(null);

    var arena = try Arena.initCapacity(std.testing.allocator, 128);

    defer arena.deinit();

    const allocator = arena.allocator();
    const prefix = try allocator.alloc(u8, 16);

    @memset(prefix, 1);

    const mark = arena.checkpoint();
    const suffix = try allocator.alloc(u8, 32);

    @memset(suffix, 2);
    arena.rewindRetainingCapacity(mark);

    for (prefix) |byte| try std.testing.expectEqual(@as(u8, 1), byte);
    for (suffix) |byte| try std.testing.expectEqual(@as(u8, 0xdd), byte);

    const reused = try allocator.alloc(u8, suffix.len);

    try std.testing.expect(reused.ptr == suffix.ptr);

    @memset(reused, 3);
    arena.reset(4096);

    for (prefix) |byte| try std.testing.expectEqual(@as(u8, 0xdd), byte);
    for (reused) |byte| try std.testing.expectEqual(@as(u8, 0xdd), byte);

    const again = try allocator.alloc(u8, prefix.len + reused.len);

    try std.testing.expect(again.ptr == prefix.ptr);
}

test "ScratchArena nocache allocates separate chunks and releases them on rewind and reset" {
    if (comptime !rt.enabled) return error.SkipZigTest;

    rt.setTestOverride(rt.nocache_bit);
    defer zx.memory.debug_rt.setTestOverride(null);

    var arena = Arena.init(std.testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    const first = try allocator.alloc(u8, 16);
    const mark = arena.checkpoint();
    const capacity = arena.queryCapacity();
    const second = try allocator.alloc(u8, 16);

    try std.testing.expect(arena.checkpoint().chunk != mark.chunk);
    try std.testing.expect(arena.queryCapacity() > capacity);
    try std.testing.expect(arena.containsSlice(second.ptr, second.len));

    arena.rewindRetainingCapacity(mark);

    try std.testing.expectEqual(capacity, arena.queryCapacity());
    try std.testing.expect(arena.containsSlice(first.ptr, first.len));

    arena.reset(4096);

    try std.testing.expectEqual(@as(usize, 0), arena.queryCapacity());
}

test "ScratchArena guarded page ends at a page boundary and bypasses the child" {
    if (comptime !rt.enabled) return error.SkipZigTest;

    switch (@import("builtin").os.tag) {
        .windows, .wasi, .freestanding => return error.SkipZigTest,
        else => {},
    }

    rt.setTestOverride(rt.guard_bit | rt.scrub_bit);
    defer zx.memory.debug_rt.setTestOverride(null);

    var arena = Arena.init(std.mem.Allocator.failing);

    defer arena.deinit();

    const page = std.heap.pageSize();
    const buffer = try arena.allocator().alloc(u8, page);

    try std.testing.expect((@intFromPtr(buffer.ptr) + buffer.len) % page == 0);
    try std.testing.expect(arena.containsSlice(buffer.ptr, buffer.len));

    @memset(buffer, 0x5a);
    for (buffer) |byte| try std.testing.expectEqual(@as(u8, 0x5a), byte);
}

test "ScratchArena scrub.grow verifies poisoned prefix and poisons grown tail" {
    if (comptime !rt.enabled) return error.SkipZigTest;

    const MockChild = struct {
        reserved: [4096]u8 align(16) = undefined,
        used: bool = false,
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

            if (self.used or alignment.toByteUnits() > 16 or len > self.reserved.len) return null;

            self.used = true;

            return self.reserved[0..len].ptr;
        }
        fn rawResize(ctx: *anyopaque, memory: []u8, _: std.mem.Alignment, new_len: usize, _: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            return @intFromPtr(memory.ptr) == @intFromPtr(&self.reserved) and new_len <= self.reserved.len;
        }
        fn rawRemap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
            return null;
        }
        fn rawFree(ctx: *anyopaque, memory: []u8, _: std.mem.Alignment, _: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));

            if (@intFromPtr(memory.ptr) == @intFromPtr(&self.reserved)) self.used = false;
        }
    };

    rt.setTestOverride(rt.scrub_bit);
    defer zx.memory.debug_rt.setTestOverride(null);

    var mock: MockChild = .{};
    var arena = Arena.initSmall(mock.allocator());

    defer arena.deinit();

    const allocator = arena.allocator();
    const buf = try allocator.alloc(u8, 64);

    @memset(buf[0..16], 0x42);

    try std.testing.expect(allocator.resize(buf, 16));

    const grown = allocator.remap(buf[0..16], 96) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(buf.ptr, grown.ptr);

    for (grown[0..16]) |byte| try std.testing.expectEqual(@as(u8, 0x42), byte);
    for (grown[16..]) |byte| try std.testing.expectEqual(@as(u8, 0xdd), byte);
}
