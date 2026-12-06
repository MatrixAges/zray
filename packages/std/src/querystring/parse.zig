const std = @import("std");
const abi = @import("zxc_abi").native.@"std:querystring";
const abi_helper = @import("../abi.zig");
const percent = @import("percent.zig");

pub fn parse(allocator: std.mem.Allocator, input: abi.ParseOptions) ![]const abi.Entry {
    const separator = if (input.separator.len == 0) "&" else input.separator;
    const assignment = if (input.assignment.len == 0) "=" else input.assignment;
    var output: std.ArrayList(abi.Entry) = .empty;

    errdefer {
        for (output.items) |entry| {
            freeIfOwned(allocator, entry.key, input.query);
            freeIfOwned(allocator, entry.value, input.query);
            abi_helper.free(abi.Entry, allocator, entry);
        }

        output.deinit(allocator);
    }

    var parts = std.mem.splitSequence(u8, input.query, separator);
    var count: usize = 0;

    while (parts.next()) |part| {
        if (input.max_keys != 0 and count >= input.max_keys) break;

        count += 1;

        if (part.len == 0) continue;

        const boundary = std.mem.indexOf(u8, part, assignment);
        const key = try percent.decode(allocator, part[0 .. boundary orelse part.len], true);

        errdefer freeIfOwned(allocator, key, input.query);

        const value = try percent.decode(allocator, if (boundary) |index| part[index + assignment.len ..] else "", true);

        errdefer freeIfOwned(allocator, value, input.query);

        const entry = try abi_helper.box(abi.Entry, allocator, .{ .key = key, .value = value });

        errdefer abi_helper.free(abi.Entry, allocator, entry);

        try output.append(allocator, entry);
    }

    return output.toOwnedSlice(allocator);
}

fn freeIfOwned(allocator: std.mem.Allocator, slice: []const u8, source: []const u8) void {
    if (slice.len == 0) return;

    if (source.len != 0) {
        const slice_addr = @intFromPtr(slice.ptr);
        const source_addr = @intFromPtr(source.ptr);

        if (slice_addr >= source_addr and slice_addr < source_addr + source.len) return;
    }

    allocator.free(slice);
}
