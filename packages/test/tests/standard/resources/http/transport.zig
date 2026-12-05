const std = @import("std");
const Transport = @This();

response: []const u8 = @import("fixture.zig").empty_response,
responses: []const []const u8 = &.{},
response_index: usize = 0,
position: usize = 0,
chunk: usize = 11,
request: [32768]u8 = undefined,
request_len: usize = 0,
requests: [4][4096]u8 = undefined,
request_lens: [4]usize = .{ 0, 0, 0, 0 },
request_count: usize = 0,
in_request: bool = false,
lookups: usize = 0,
connections: usize = 0,
closed: usize = 0,
refuse: bool = false,
read_failure: bool = false,
read_fail_after: ?usize = null,
write_failure: bool = false,
allow_any_host: bool = false,
enable_clock: bool = false,
clock_ns: i96 = 1_000_000_000,
vtable: std.Io.VTable = undefined,
pub fn io(self: *Transport) std.Io {
    self.vtable = std.Io.failing.vtable.*;
    self.vtable.netLookup = lookup;
    self.vtable.netConnectIp = connect;
    self.vtable.operate = operate;
    self.vtable.netClose = close;

    if (self.enable_clock) {
        self.vtable.now = clockNow;
    }

    return .{ .userdata = self, .vtable = &self.vtable };
}

pub fn recordedRequest(self: *const Transport, index: usize) []const u8 {
    return self.requests[index][0..self.request_lens[index]];
}

fn clockNow(data: ?*anyopaque, _: std.Io.Clock) std.Io.Timestamp {
    const self: *Transport = @ptrCast(@alignCast(data.?));

    return .{ .nanoseconds = self.clock_ns };
}

fn lookup(data: ?*anyopaque, host: std.Io.net.HostName, queue: *std.Io.Queue(std.Io.net.HostName.LookupResult), options: std.Io.net.HostName.LookupOptions) std.Io.net.HostName.LookupError!void {
    const self: *Transport = @ptrCast(@alignCast(data.?));

    defer queue.close(.{ .userdata = self, .vtable = &self.vtable });

    self.lookups += 1;

    if (!self.allow_any_host) {
        std.debug.assert(std.mem.eql(u8, host.bytes, "127.0.0.1"));
    }

    const address = std.Io.net.IpAddress.parse("127.0.0.1", options.port) catch unreachable;

    queue.putOneUncancelable(.{ .userdata = self, .vtable = &self.vtable }, .{ .address = address }) catch unreachable;
}

fn connect(data: ?*anyopaque, address: *const std.Io.net.IpAddress, _: std.Io.net.IpAddress.ConnectOptions) std.Io.net.IpAddress.ConnectError!std.Io.net.Socket {
    const self: *Transport = @ptrCast(@alignCast(data.?));

    if (self.refuse) return error.ConnectionRefused;

    self.connections += 1;

    return .{ .handle = 42, .address = address.* };
}

fn operate(data: ?*anyopaque, operation: std.Io.Operation) std.Io.Cancelable!std.Io.Operation.Result {
    const self: *Transport = @ptrCast(@alignCast(data.?));

    return switch (operation) {
        .net_read => |args| .{ .net_read = self.read(args) },
        .net_write => |args| .{ .net_write = self.write(args) },
        else => @panic("unexpected HTTP transport operation"),
    };
}

fn read(self: *Transport, args: std.Io.Operation.NetRead) std.Io.Operation.NetRead.Result {
    if (self.read_failure) return error.ConnectionResetByPeer;

    if (self.in_request) {
        self.in_request = false;
        self.request_count += 1;

        if (self.responses.len > 0) {
            self.response = self.responses[self.response_index];
            self.position = 0;

            if (self.response_index + 1 < self.responses.len) {
                self.response_index += 1;
            }
        }
    }

    if (self.read_fail_after) |limit| if (self.position >= limit) return error.ConnectionResetByPeer;

    var count: usize = 0;

    for (args.data) |buffer| {
        const length = @min(buffer.len, self.chunk - count, self.response.len - self.position);

        @memcpy(buffer[0..length], self.response[self.position..][0..length]);

        self.position += length;
        count += length;

        if (count == self.chunk or self.position == self.response.len) break;
    }

    return .{ .data_len = count };
}

fn write(self: *Transport, args: std.Io.Operation.NetWrite) std.Io.Operation.NetWrite.Result {
    if (self.write_failure) return error.ConnectionResetByPeer;

    if (!self.in_request) {
        self.in_request = true;
    }

    var count = self.append(args.header, 0);

    for (args.data, 0..) |bytes, index| {
        const repetitions = if (index + 1 == args.data.len) args.splat else 1;

        for (0..repetitions) |_| {
            count += self.append(bytes, count);

            if (count == self.chunk) return count;
        }
    }

    return count;
}

fn append(self: *Transport, bytes: []const u8, written: usize) usize {
    const length = @min(bytes.len, self.chunk - written);

    if (self.request_len + length <= self.request.len) {
        @memcpy(self.request[self.request_len..][0..length], bytes[0..length]);

        self.request_len += length;
    }

    if (self.request_count < self.requests.len) {
        const slot = &self.request_lens[self.request_count];
        const copy_len = @min(length, self.requests[self.request_count].len - slot.*);

        if (copy_len > 0) {
            @memcpy(self.requests[self.request_count][slot.*..][0..copy_len], bytes[0..copy_len]);

            slot.* += copy_len;
        }
    }

    return length;
}

fn close(data: ?*anyopaque, sockets: []const std.Io.net.Socket) void {
    const self: *Transport = @ptrCast(@alignCast(data.?));

    self.closed += sockets.len;
}
