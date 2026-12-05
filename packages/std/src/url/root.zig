pub const host = @import("host/root.zig");
pub const Url = @import("model.zig").Url;
pub const serialize = @import("serialize.zig").serialize;
pub const serializePath = @import("serialize.zig").path;
pub const origin = @import("origin.zig").origin;
pub const fileUrlToPath = @import("file/to_path.zig").toPath;
pub const fileUrlToBytes = @import("file/to_path.zig").toBytes;
pub const pathToFileUrl = @import("file/from_path.zig").fromPath;
pub const canParse = @import("parser/validate.zig").canParse;
const std = @import("std");
const parser = @import("parser/root.zig");
const stack_buffer_capacity = 512;

pub const Packed = struct {
    buffer: []u8,
    path_storage: [][]const u8,
    value: Url,
};

pub const Parsed = struct {
    allocator: std.mem.Allocator,
    buffer: []u8,
    path_storage: [][]const u8,
    value: Url,
    pub fn deinit(self: *Parsed) void {
        if (self.path_storage.len != 0) self.allocator.free(self.path_storage);
        if (self.buffer.len != 0) self.allocator.free(self.buffer);
    }
};

pub fn parse(allocator: std.mem.Allocator, input: []const u8, base: ?[]const u8) !Parsed {
    var stack_buf: [stack_buffer_capacity]u8 = undefined;
    var fallback = std.heap.ArenaAllocator.init(allocator);

    defer fallback.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&stack_buf, fallback.allocator());
    const memory = scratch.allocator();
    const parent = if (base) |text| try parser.parse(memory, text, null) else null;
    const value = try parser.parse(memory, input, parent);
    const packed_url = try pack(allocator, value);

    return .{
        .allocator = allocator,
        .buffer = packed_url.buffer,
        .path_storage = packed_url.path_storage,
        .value = packed_url.value,
    };
}

pub fn totalTextBytes(input: Url) usize {
    var total: usize = input.scheme.len + input.username.len + input.password.len;

    if (input.host) |h| total += h.len;
    if (input.opaque_path) |p| total += p.len;
    if (input.query) |q| total += q.len;
    if (input.fragment) |f| total += f.len;
    for (input.path) |segment| total += segment.len;

    return total;
}

pub fn pack(allocator: std.mem.Allocator, input: Url) !Packed {
    const total = totalTextBytes(input);
    var stack_buf: [stack_buffer_capacity]u8 = undefined;

    const staging: []u8 = if (total <= stack_buf.len)
        stack_buf[0..total]
    else
        try allocator.alloc(u8, total);

    errdefer if (total > stack_buf.len) allocator.free(staging);

    var cursor: usize = 0;
    const scheme_off = cursor;

    @memcpy(staging[cursor..][0..input.scheme.len], input.scheme);

    cursor += input.scheme.len;

    const user_off = cursor;

    @memcpy(staging[cursor..][0..input.username.len], input.username);

    cursor += input.username.len;

    const pass_off = cursor;

    @memcpy(staging[cursor..][0..input.password.len], input.password);

    cursor += input.password.len;

    const host_off = cursor;

    if (input.host) |h| {
        @memcpy(staging[cursor..][0..h.len], h);

        cursor += h.len;
    }

    const opaque_off = cursor;

    if (input.opaque_path) |p| {
        @memcpy(staging[cursor..][0..p.len], p);

        cursor += p.len;
    }

    const query_off = cursor;

    if (input.query) |q| {
        @memcpy(staging[cursor..][0..q.len], q);

        cursor += q.len;
    }

    const frag_off = cursor;

    if (input.fragment) |f| {
        @memcpy(staging[cursor..][0..f.len], f);

        cursor += f.len;
    }

    const path_start_off = cursor;

    for (input.path) |segment| {
        @memcpy(staging[cursor..][0..segment.len], segment);

        cursor += segment.len;
    }

    const buffer: []u8 = if (total == 0)
        &.{}

    else if (total <= stack_buf.len)
        try allocator.dupe(u8, staging)
    else
        staging;

    errdefer if (total > 0 and total <= stack_buf.len) allocator.free(buffer);

    const path_storage: [][]const u8 = if (input.path.len == 0)
        &.{}

    else
        try allocator.alloc([]const u8, input.path.len);

    var seg_cursor = path_start_off;

    for (input.path, path_storage) |segment, *slot| {
        slot.* = buffer[seg_cursor..][0..segment.len];
        seg_cursor += segment.len;
    }

    return .{
        .buffer = buffer,
        .path_storage = path_storage,
        .value = .{
            .scheme = buffer[scheme_off..][0..input.scheme.len],
            .username = buffer[user_off..][0..input.username.len],
            .password = buffer[pass_off..][0..input.password.len],
            .host = if (input.host) |h| buffer[host_off..][0..h.len] else null,
            .port = input.port,
            .path = path_storage,
            .opaque_path = if (input.opaque_path) |p| buffer[opaque_off..][0..p.len] else null,
            .query = if (input.query) |q| buffer[query_off..][0..q.len] else null,
            .fragment = if (input.fragment) |f| buffer[frag_off..][0..f.len] else null,
        },
    };
}
