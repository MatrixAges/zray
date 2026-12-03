const std = @import("std");
pub const sentinel = "__ZXC_END__";

pub const Pipe = struct {
    child: std.process.Child,
    solver: []u8,
    pending: std.ArrayListUnmanaged(u8) = .empty,
    pub fn spawn(io: std.Io, allocator: std.mem.Allocator, solver: []const u8) !Pipe {
        const owned = try allocator.dupe(u8, solver);

        errdefer allocator.free(owned);

        const child = try std.process.spawn(io, .{ .argv = &.{ solver, "-in", "-smt2" }, .stdin = .pipe, .stdout = .pipe, .stderr = .ignore });

        return .{ .child = child, .solver = owned };
    }
    pub fn close(self: *Pipe, io: std.Io, allocator: std.mem.Allocator) void {
        if (self.child.stdin) |f| { f.close(io); self.child.stdin = null; }

        self.child.kill(io);
        allocator.free(self.solver);
        self.pending.deinit(allocator);
    }
    pub fn send(self: *Pipe, io: std.Io, bytes: []const u8) !void {
        try self.child.stdin.?.writeStreamingAll(io, bytes);
    }
    pub fn query(self: *Pipe, io: std.Io, allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
        try self.send(io, bytes);
        try self.send(io, "\n(echo \"" ++ sentinel ++ "\")\n");

        var chunk: [4096]u8 = undefined;

        while (true) {
            if (findSentinel(self.pending.items)) |cut| {
                const reply = try allocator.dupe(u8, std.mem.trim(u8, self.pending.items[0..cut.body_end], " \r\n\t"));
                const rest = self.pending.items.len - cut.after;

                if (rest > 0) std.mem.copyForwards(u8, self.pending.items[0..rest], self.pending.items[cut.after..]);

                self.pending.items.len = rest;

                return reply;
            }

            const n = try self.child.stdout.?.readStreaming(io, &.{&chunk});

            if (n == 0) return error.EndOfStream;
            try self.pending.appendSlice(std.heap.smp_allocator, chunk[0..n]);
        }
    }
};

fn findSentinel(buf: []const u8) ?struct { body_end: usize, after: usize } {
    const marker = sentinel ++ "\n";

    if (std.mem.startsWith(u8, buf, marker)) return .{ .body_end = 0, .after = marker.len };

    const idx = std.mem.indexOf(u8, buf, "\n" ++ marker) orelse return null;

    return .{ .body_end = idx, .after = idx + 1 + marker.len };
}
