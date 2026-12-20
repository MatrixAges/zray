const std = @import("std");
const Allocator = std.mem.Allocator;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/http";
}

pub fn validate(name: []const u8, value: []const u8) error{InvalidHttpHeader}!void {
    if (name.len == 0) return error.InvalidHttpHeader;

    for (name) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) == null) {
            return error.InvalidHttpHeader;
        }
    }

    for (value) |byte| {
        if ((byte < 0x20 and byte != '\t') or byte == 0x7f) return error.InvalidHttpHeader;
    }
}

pub fn prepare(allocator: Allocator, input: []const abi().Header) ![]std.http.Header {
    const output = try allocator.alloc(std.http.Header, input.len);

    errdefer allocator.free(output);

    for (input, output) |entry, *header| {
        try validate(entry.name, entry.value);

        for ([_][]const u8{ "host", "content-length", "transfer-encoding", "connection", "expect", "upgrade" }) |name| {
            if (std.ascii.eqlIgnoreCase(entry.name, name)) return error.ManagedHttpHeader;
        }

        header.* = .{ .name = entry.name, .value = entry.value };
    }

    return output;
}

pub fn copy(allocator: Allocator, head: std.http.Client.Response.Head) ![]const abi().Header {
    var output: std.ArrayList(abi().Header) = .empty;

    errdefer {
        for (output.items) |entry| release(allocator, entry);

        output.deinit(allocator);
    }

    var iterator = head.iterateHeaders();

    while (iterator.next()) |header| {
        try validate(header.name, header.value);

        const name = try allocator.dupe(u8, header.name);

        errdefer allocator.free(name);

        const value = try allocator.dupe(u8, header.value);

        errdefer allocator.free(value);

        try output.append(allocator, .{ .name = name, .value = value });
    }

    return output.toOwnedSlice(allocator);
}

pub fn release(allocator: Allocator, entry: abi().Header) void {
    allocator.free(entry.name);
    allocator.free(entry.value);
}

pub fn deinit(allocator: Allocator, values: []const abi().Header) void {
    for (values) |entry| release(allocator, entry);

    allocator.free(values);
}

pub fn releaseResponse(allocator: Allocator, resp: abi().Response) void {
    deinit(allocator, resp.headers);
    allocator.free(resp.body);
}
