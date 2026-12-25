const std = @import("std");
const Bytes = []const u8;

const reserve = @extern(*const fn ([*]const u8, usize, u64, *u64) callconv(.c) bool, .{
    .name = "zxc_rt_ct_reserve_one",
    .visibility = .hidden,
});

const copy = @extern(*const fn ([*]const u8, usize, u64, u64, u64) callconv(.c) void, .{
    .name = "zxc_rt_ct_copy_range",
    .visibility = .hidden,
});

const retain = @extern(*const fn ([*]const u8, usize, u64, u64, ?[*]const Bytes, usize, bool) callconv(.c) bool, .{
    .name = "zxc_rt_ct_retain_item",
    .visibility = .hidden,
});

const release = @extern(*const fn ([*]const u8, usize, u64) callconv(.c) void, .{
    .name = "zxc_rt_ct_release_item",
    .visibility = .hidden,
});

const advance = @extern(*const fn ([*]const u8, usize, u64) callconv(.c) void, .{
    .name = "zxc_rt_ct_advance_length",
    .visibility = .hidden,
});

pub fn reserveOne(target: Bytes, count: u64) std.mem.Allocator.Error!u64 {
    var pos: u64 = undefined;
    const ok = reserve(target.ptr, target.len, count, &pos);

    if (!ok) return error.OutOfMemory;

    return pos;
}

pub inline fn copyRange(target: Bytes, offset: u64, row: u64, count: u64) void {
    copy(target.ptr, target.len, offset, row, count);
}

pub fn retainItem(target: Bytes, from: u64, to: u64, texts: ?[]const Bytes) bool {
    const items: []const Bytes = texts orelse &.{};
    const data = if (items.len == 0) null else items.ptr;

    return retain(target.ptr, target.len, from, to, data, items.len, texts != null);
}

pub inline fn releaseItem(target: Bytes, row: u64) void {
    release(target.ptr, target.len, row);
}

pub inline fn advanceLength(target: Bytes, added: u64) void {
    advance(target.ptr, target.len, added);
}
