const std = @import("std");
const Self = @This();

handle: std.Io.net.Socket.Handle,
reader: std.Io.Reader,
writer: std.Io.Writer,
pub fn init(stream: std.Io.net.Stream, input: []u8, output: []u8) Self {
    return .{
        .handle = stream.socket.handle,
        .reader = .{ .vtable = &.{ .stream = read }, .buffer = input, .seek = 0, .end = 0 },
        .writer = .{ .vtable = &.{ .drain = drain }, .buffer = output },
    };
}

// Zig's threaded stream treats EAGAIN as a bug, but it also signals SO_RCVTIMEO/SO_SNDTIMEO.
fn read(reader: *std.Io.Reader, writer: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
    const self: *Self = @alignCast(@fieldParentPtr("reader", reader));
    const dest = if (limit.nonzero()) limit.slice(try writer.writableSliceGreedy(1)) else return 0;

    while (true) {
        const rc = std.c.recv(self.handle, dest.ptr, dest.len, 0);

        switch (std.posix.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return error.EndOfStream;

                writer.advance(@intCast(rc));

                return @intCast(rc);
            },
            .INTR => continue,
            else => return error.ReadFailed,
        }
    }
}

fn drain(writer: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
    const self: *Self = @alignCast(@fieldParentPtr("writer", writer));
    const slices = data[0 .. data.len - @intFromBool(splat == 0)];

    const chunk = if (writer.end > 0) writer.buffered() else for (slices) |slice| {
        if (slice.len > 0) break slice;
    } else return 0;

    while (true) {
        const rc = std.c.send(self.handle, chunk.ptr, chunk.len, std.posix.MSG.NOSIGNAL);

        switch (std.posix.errno(rc)) {
            .SUCCESS => return writer.consume(@intCast(rc)),
            .INTR => continue,
            else => return error.WriteFailed,
        }
    }
}
