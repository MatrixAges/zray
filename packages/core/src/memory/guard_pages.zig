const std = @import("std");
const builtin = @import("builtin");
const registry = @import("guard_registry.zig");
const rt = @import("debug_rt.zig");
const os = builtin.os.tag;
pub const supported = os != .windows and os != .wasi and os != .freestanding;

pub fn allocate(size: usize) ?[]u8 {
    const page = std.heap.pageSize();

    if (size > std.math.maxInt(usize) - 3 * page) return null;

    const usable = std.mem.alignForward(usize, size, page);
    const flags: std.posix.MAP = .{ .TYPE = .PRIVATE, .ANONYMOUS = true };
    const mapping = std.posix.mmap(null, usable + 2 * page, .{}, flags, -1, 0) catch return null;
    const middle: registry.Mapping = @alignCast(mapping[page..][0..usable]);
    const rw: std.posix.PROT = .{ .READ = true, .WRITE = true };

    if (std.posix.system.mprotect(middle.ptr, usable, rw) != 0) {
        std.posix.munmap(mapping);

        return null;
    }

    registry.register(@ptrCast(middle.ptr), mapping) catch {
        std.posix.munmap(mapping);

        return null;
    };

    return middle;
}

pub fn contains(chunk: *anyopaque) bool {
    return supported and (builtin.is_test or rt.flags() & rt.guard_bit != 0) and registry.lookup(chunk, false) != null;
}

pub fn release(chunk: *anyopaque) bool {
    if (comptime !supported) return false;
    if (!builtin.is_test and rt.flags() & rt.guard_bit == 0) return false;

    const mapping = registry.lookup(chunk, true) orelse return false;

    std.posix.munmap(mapping);

    return true;
}
