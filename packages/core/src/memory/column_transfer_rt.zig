const std = @import("std");
const column_transfer = @import("column_transfer.zig");

comptime {
    @export(&reserveOne, .{ .name = "zxc_rt_ct_reserve_one", .visibility = .hidden });
    @export(&copyRange, .{ .name = "zxc_rt_ct_copy_range", .visibility = .hidden });
    @export(&retainItem, .{ .name = "zxc_rt_ct_retain_item", .visibility = .hidden });
    @export(&releaseItem, .{ .name = "zxc_rt_ct_release_item", .visibility = .hidden });
    @export(&advanceLength, .{ .name = "zxc_rt_ct_advance_length", .visibility = .hidden });
}

fn reserveOne(target_ptr: [*]const u8, target_len: usize, count: u64, out_pos: *u64) callconv(.c) bool {
    out_pos.* = column_transfer.reserveOne(target_ptr[0..target_len], count) catch return false;

    return true;
}

fn copyRange(target_ptr: [*]const u8, target_len: usize, offset: u64, row: u64, count: u64) callconv(.c) void {
    column_transfer.copyRange(target_ptr[0..target_len], offset, row, count);
}

fn retainItem(
    target_ptr: [*]const u8,
    target_len: usize,
    from: u64,
    to: u64,
    texts_data: ?[*]const []const u8,
    texts_len: usize,
    has_texts: bool,
) callconv(.c) bool {
    const texts: ?[]const []const u8 = if (has_texts)
        (if (texts_data) |ptr| ptr[0..texts_len] else &.{})

    else
        null;

    return column_transfer.retainItem(target_ptr[0..target_len], from, to, texts);
}

fn releaseItem(target_ptr: [*]const u8, target_len: usize, row: u64) callconv(.c) void {
    column_transfer.releaseItem(target_ptr[0..target_len], row);
}

fn advanceLength(target_ptr: [*]const u8, target_len: usize, added: u64) callconv(.c) void {
    column_transfer.advanceLength(target_ptr[0..target_len], added);
}
