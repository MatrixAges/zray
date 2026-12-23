const std = @import("std");
const builtin = @import("builtin");
pub const enabled = builtin.mode == .debug or builtin.mode == .safe;
pub const scrub_bit: u8 = 1;
pub const nocache_bit: u8 = 2;
pub const guard_bit: u8 = 4;
var cached = std.atomic.Value(u8).init(0);

threadlocal var test_mask: ?u8 = null;

pub fn setTestOverride(mask: ?u8) void {
    if (comptime builtin.is_test) test_mask = mask;
}

pub fn flags() u8 {
    if (comptime !enabled) return 0;
    if (comptime builtin.is_test) if (test_mask) |mask| return mask;

    const value = cached.load(.monotonic);

    if (value != 0) return value & 0x7f;

    var mask: u8 = 0;

    if (comptime builtin.os.tag == .macos or builtin.link_libc) {
        inline for (.{ "ZXC_RT_SCRUB", "ZXC_RT_NOCACHE", "ZXC_RT_GUARD" }, .{ scrub_bit, nocache_bit, guard_bit }) |name, bit| {
            if (std.c.getenv(name)) |val| {
                if (val[0] != 0 and val[0] != '0') mask |= bit;
            }
        }
    }

    cached.store(0x80 | mask, .monotonic);

    return mask;
}

pub fn poison(memory: []u8) void {
    if (flags() & scrub_bit != 0) @memset(memory, 0xdd);
}

pub fn verify(memory: []const u8) void {
    if (flags() & scrub_bit == 0) return;

    for (memory) |byte| if (byte != 0xdd) @panic("ZXC_RT_SCRUB: corrupted reclaimed ScratchArena memory");
}
