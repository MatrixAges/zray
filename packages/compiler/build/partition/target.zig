const std = @import("std");

pub fn flags(b: *std.Build, target: std.Build.ResolvedTarget, optimize: []const u8, strip: []const []const u8) []const []const u8 {
    var result: std.ArrayList([]const u8) = .empty;
    const allocator = b.allocator;
    const query = target.query;

    result.append(allocator, optimize) catch @panic("out of memory");
    result.appendSlice(allocator, strip) catch @panic("out of memory");

    if (strip.len != 0 and std.mem.eql(u8, strip[0], "-fstrip")) {
        result.appendSlice(allocator, &.{ "-fno-unwind-tables", "-fomit-frame-pointer", "-ffunction-sections", "-fdata-sections" }) catch @panic("out of memory");
    }

    if (!query.isNative()) {
        const triple = query.zigTriple(allocator) catch @panic("out of memory");
        const cpu = query.serializeCpuAlloc(allocator) catch @panic("out of memory");

        result.appendSlice(allocator, &.{ "-target", triple, "-mcpu", cpu }) catch @panic("out of memory");

        if (query.ofmt) |format| result.append(allocator, b.fmt("-ofmt={s}", .{@tagName(format)})) catch @panic("out of memory");
    }

    return result.items;
}
