const std = @import("std");
const rt = @import("debug_rt.zig");
const guard = @import("guard_pages.zig");

pub fn reclaim(position: anytype, first: anytype, header: usize, retain: bool) void {
    if (rt.flags() & rt.scrub_bit == 0) return;
    if (!retain and position.chunk == null) return;

    var next = position.chunk orelse first;
    var offset = position.end;

    while (next) |chunk| : (next = chunk.next) {
        const bytes: [*]u8 = @ptrCast(chunk);

        @memset(bytes[header + offset .. header + chunk.size], 0xdd);

        if (!retain) break;

        offset = 0;
    }
}

pub fn release(chunk: *anyopaque, data: []u8) bool {
    rt.poison(data);

    return guard.release(chunk);
}

pub fn grow(chunk: anytype, header: usize, capacity: usize, end: usize, required: usize) void {
    const data = @as([*]u8, @ptrCast(chunk))[header..][0..capacity];

    rt.poison(data[chunk.size..]);
    rt.verify(data[end..required]);
}

pub fn resize(data: []u8, end: usize, required: usize) void {
    if (required < end) rt.poison(data[required..end]) else rt.verify(data[end..required]);
}
