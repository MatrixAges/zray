const std = @import("std");
const rt = @import("debug_rt.zig");
const guard = @import("guard_pages.zig");

pub fn freshMode(len: usize) ?bool {
    const flags = rt.flags();

    if (guard.supported and flags & rt.guard_bit != 0 and len >= std.heap.pageSize()) return true;
    if (flags & rt.nocache_bit != 0) return false;

    return null;
}

pub fn fresh(self: anytype, header: usize, len: usize, alignment: std.mem.Alignment, guarded: bool) ?[*]u8 {
    const padding = alignment.toByteUnits() - 1;
    const size = std.math.add(usize, header + padding, len) catch return null;

    const memory = if (guard.supported and guarded)
        guard.allocate(size) orelse return null

    else
        (self.child.rawAlloc(size, .@"16", @returnAddress()) orelse return null)[0..size];

    const chunk: @TypeOf(self.first.?) = @ptrCast(@alignCast(memory.ptr));
    const base = @intFromPtr(memory.ptr) + header;
    const limit = @intFromPtr(memory.ptr) + memory.len;
    const start = alignment.backward(limit - len);

    rt.poison(memory[header..]);

    const link = if (self.current) |current| &current.next else &self.first;

    chunk.* = .{ .next = link.*, .size = limit - base };
    link.* = chunk;
    self.current = chunk;
    self.end = start + len - base;
    self.min_addr = @min(self.min_addr, base);
    self.max_addr = @max(self.max_addr, limit);

    return @ptrFromInt(start);
}
