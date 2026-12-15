const std = @import("std");

pub const ReadAction = enum {
    need_more_read,
    send_ready,
    close_now,
};

pub const WriteAction = enum {
    continue_write,
    send_ready,
    need_read,
    close_now,
};

pub const BackendMode = enum {
    auto,
    primary,
    fallback,
};

pub const ListenAddr = union(enum) {
    v4: struct {
        addr: [4]u8,
        port: u16,
    },
    v6: struct {
        addr: [16]u8,
        port: u16,
    },
    pub fn parse(text: []const u8) !ListenAddr {
        const trimmed = std.mem.trim(u8, text, " \t\r\n");

        if (trimmed.len == 0) return error.InvalidListenAddress;

        if (trimmed[0] == '[') {
            const close_idx = std.mem.indexOfScalar(u8, trimmed, ']') orelse return error.InvalidListenAddress;

            if (close_idx + 2 > trimmed.len or trimmed[close_idx + 1] != ':') {
                return error.InvalidListenAddress;
            }

            const host_bytes = trimmed[1..close_idx];
            const port = try parsePort(trimmed[close_idx + 2 ..]);
            const ip6 = try parseIpv6(host_bytes);

            return .{ .v6 = .{ .addr = ip6, .port = port } };
        }

        const colon_idx = std.mem.lastIndexOfScalar(u8, trimmed, ':') orelse return error.InvalidListenAddress;
        const host_part = trimmed[0..colon_idx];
        const port = try parsePort(trimmed[colon_idx + 1 ..]);

        if (host_part.len == 0) {
            return .{ .v4 = .{ .addr = .{ 0, 0, 0, 0 }, .port = port } };
        }

        if (std.mem.eql(u8, host_part, "localhost")) {
            return .{ .v4 = .{ .addr = .{ 127, 0, 0, 1 }, .port = port } };
        }

        const ip4 = try parseIpv4(host_part);

        return .{ .v4 = .{ .addr = ip4, .port = port } };
    }
};

fn parsePort(text: []const u8) !u16 {
    if (text.len == 0) return error.InvalidListenAddress;

    return std.fmt.parseInt(u16, text, 10) catch return error.InvalidListenAddress;
}

fn parseIpv4(text: []const u8) ![4]u8 {
    var out: [4]u8 = undefined;
    var iter = std.mem.splitScalar(u8, text, '.');
    var idx: usize = 0;

    while (iter.next()) |part| {
        if (idx >= 4 or part.len == 0) return error.InvalidListenAddress;

        out[idx] = std.fmt.parseInt(u8, part, 10) catch return error.InvalidListenAddress;
        idx += 1;
    }

    if (idx != 4) return error.InvalidListenAddress;

    return out;
}

fn parseIpv6(text: []const u8) ![16]u8 {
    if (text.len == 0) return error.InvalidListenAddress;

    var out: [16]u8 = @splat(0);

    if (std.mem.eql(u8, text, "::")) return out;

    if (std.mem.eql(u8, text, "::1")) {
        out[15] = 1;

        return out;
    }

    const dc = std.mem.indexOf(u8, text, "::");

    if (dc) |dc_idx| {
        if (std.mem.indexOfPos(u8, text, dc_idx + 2, "::") != null) return error.InvalidListenAddress;

        const left = text[0..dc_idx];
        const right = text[dc_idx + 2 ..];
        var left_groups: [8]u16 = undefined;
        var right_groups: [8]u16 = undefined;
        const left_n = if (left.len > 0) try parseIpv6Groups(left, &left_groups) else 0;
        const right_n = if (right.len > 0) try parseIpv6Groups(right, &right_groups) else 0;

        if (left_n + right_n >= 8) return error.InvalidListenAddress;

        var idx: usize = 0;

        while (idx < left_n) : (idx += 1) {
            std.mem.writeInt(u16, out[idx * 2 ..][0..2], left_groups[idx], .big);
        }

        const right_start = 8 - right_n;
        var r: usize = 0;

        while (r < right_n) : (r += 1) {
            std.mem.writeInt(u16, out[(right_start + r) * 2 ..][0..2], right_groups[r], .big);
        }

        return out;
    }

    var groups: [8]u16 = undefined;
    const count = try parseIpv6Groups(text, &groups);

    if (count != 8) return error.InvalidListenAddress;

    for (groups, 0..) |g, i| {
        std.mem.writeInt(u16, out[i * 2 ..][0..2], g, .big);
    }

    return out;
}

fn parseIpv6Groups(text: []const u8, out: *[8]u16) !usize {
    var iter = std.mem.splitScalar(u8, text, ':');
    var idx: usize = 0;

    while (iter.next()) |part| {
        if (idx >= 8 or part.len == 0 or part.len > 4) return error.InvalidListenAddress;

        out[idx] = std.fmt.parseInt(u16, part, 16) catch return error.InvalidListenAddress;
        idx += 1;
    }

    return idx;
}

pub const ServerControl = struct {
    stop_requested: std.atomic.Value(bool) = .init(false),
    actual_port: std.atomic.Value(u16) = .init(0),
    pub fn requestStop(self: *ServerControl) void {
        self.stop_requested.store(true, .release);
    }

    pub fn isStopped(self: *const ServerControl) bool {
        return self.stop_requested.load(.acquire);
    }

    pub fn setPort(self: *ServerControl, port: u16) void {
        self.actual_port.store(port, .release);
    }

    pub fn boundPort(self: *const ServerControl) u16 {
        return self.actual_port.load(.acquire);
    }
};

pub const ReadyCallback = *const fn (
    ctx: ?*anyopaque,
    actual_port: u16,
    backend: []const u8,
    workers: usize,
) void;

pub const ListenConfig = struct {
    listen: []const u8,
    worker_count: usize = 0,
    max_connections: usize = 4096,
    backend_mode: BackendMode = .auto,
    ready_cb: ?ReadyCallback = null,
    ready_ctx: ?*anyopaque = null,
    control: ?*ServerControl = null,
    pub fn resolveWorkerCount(self: ListenConfig) usize {
        if (self.worker_count > 0) return self.worker_count;

        const cpus = std.Thread.getCpuCount() catch 4;

        return @max(@as(usize, 1), @min(cpus, @as(usize, 12)));
    }
};
