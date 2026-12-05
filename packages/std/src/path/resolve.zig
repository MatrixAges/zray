const std = @import("std");
const syntax = @import("syntax.zig");
const Allocator = std.mem.Allocator;

pub fn equal(windows: bool, left: []const u8, right: []const u8) bool {
    if (!windows) return std.mem.eql(u8, left, right);

    return @import("lowercase.zig").equal(left, right);
}

const stack_segment_capacity = 64;

const SegmentStack = struct {
    stack: [stack_segment_capacity][]const u8 = undefined,
    len: usize = 0,
    heap: std.ArrayList([]const u8) = .empty,
    using_heap: bool = false,
    fn deinit(self: *SegmentStack, allocator: Allocator) void {
        self.heap.deinit(allocator);
    }

    fn items(self: *const SegmentStack) []const []const u8 {
        return if (self.using_heap) self.heap.items else self.stack[0..self.len];
    }
    fn push(self: *SegmentStack, allocator: Allocator, segment: []const u8) Allocator.Error!void {
        if (self.using_heap) {
            try self.heap.append(allocator, segment);

            return;
        }

        if (self.len < self.stack.len) {
            self.stack[self.len] = segment;
            self.len += 1;

            return;
        }

        try self.heap.ensureTotalCapacity(allocator, self.stack.len * 2);

        self.heap.appendSliceAssumeCapacity(self.stack[0..self.len]);
        self.heap.appendAssumeCapacity(segment);

        self.using_heap = true;
    }

    fn pop(self: *SegmentStack) void {
        if (self.using_heap) {
            _ = self.heap.pop();
        } else if (self.len > 0) {
            self.len -= 1;
        }
    }
};

pub fn resolve(allocator: Allocator, windows: bool, cwd: []const u8, paths: []const []const u8) ![]const u8 {
    const cwd_root = syntax.root(windows, cwd);

    if (!cwd_root.absolute or (windows and cwd_root.device_end == 0)) return error.InvalidWorkingDirectory;

    var tails: SegmentStack = .{};

    defer tails.deinit(allocator);

    var device: []const u8 = "";
    var device_root: syntax.Root = .{};
    var absolute = false;
    var offset = paths.len + 1;

    while (offset > 0) {
        offset -= 1;

        const path = if (offset == 0) cwd else paths[offset - 1];

        if (path.len == 0) continue;

        const root = syntax.root(windows, path);

        if (root.device_end != 0) {
            const candidate = path[0..root.device_end];

            if (device.len != 0 and !sameDevice(windows, device, candidate)) continue;

            device = candidate;
            device_root = root;
        }

        if (!absolute) {
            const tail = path[root.end..];

            if (tail.len != 0) try tails.push(allocator, tail);

            absolute = root.absolute;
        }

        if (absolute and (!windows or device.len != 0)) break;
    }

    if (!absolute or (windows and device.len == 0)) return error.MissingDriveDirectory;

    var segments: SegmentStack = .{};

    defer segments.deinit(allocator);

    const collected_tails = tails.items();
    var tail_index = collected_tails.len;

    while (tail_index > 0) {
        tail_index -= 1;
        const slice = collected_tails[tail_index];
        var begin: usize = 0;
        var index: usize = 0;

        while (index <= slice.len) : (index += 1) {
            if (index != slice.len and !syntax.separator(windows, slice[index])) continue;

            const part = slice[begin..index];

            begin = index + 1;

            if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;

            if (std.mem.eql(u8, part, "..")) {
                segments.pop();
            } else try segments.push(allocator, part);
        }
    }

    const separator: u8 = if (windows) '\\' else '/';
    const resolved_segments = segments.items();

    const prefix_len = if (device_root.server.len != 0)
        2 + device_root.server.len + 1 + device_root.share.len + 1

    else
        device.len + 1;

    var total_len = prefix_len;

    for (resolved_segments, 0..) |segment, i| {
        if (i != 0) total_len += 1;

        total_len += segment.len;
    }

    const output = try allocator.alloc(u8, total_len);
    var pos: usize = 0;

    if (device_root.server.len != 0) {
        output[pos] = '\\';
        output[pos + 1] = '\\';
        pos += 2;

        @memcpy(output[pos..][0..device_root.server.len], device_root.server);

        pos += device_root.server.len;
        output[pos] = '\\';
        pos += 1;

        @memcpy(output[pos..][0..device_root.share.len], device_root.share);

        pos += device_root.share.len;
        output[pos] = '\\';
        pos += 1;
    } else {
        @memcpy(output[pos..][0..device.len], device);

        pos += device.len;
        output[pos] = separator;
        pos += 1;
    }

    for (resolved_segments, 0..) |segment, i| {
        if (i != 0) {
            output[pos] = separator;
            pos += 1;
        }

        @memcpy(output[pos..][0..segment.len], segment);

        pos += segment.len;
    }

    return output;
}

fn sameDevice(windows: bool, left: []const u8, right: []const u8) bool {
    const a = syntax.root(windows, left);
    const b = syntax.root(windows, right);

    if (a.server.len != 0 and b.server.len != 0) return equal(windows, a.server, b.server) and equal(windows, a.share, b.share);

    return equal(windows, left, right);
}

pub fn relative(allocator: Allocator, windows: bool, cwd: []const u8, from_path: []const u8, to_path: []const u8) ![]const u8 {
    const from = try resolve(allocator, windows, cwd, &.{from_path});

    defer allocator.free(from);

    const to = try resolve(allocator, windows, cwd, &.{to_path});

    defer allocator.free(to);

    const from_root = syntax.root(windows, from);
    const to_root = syntax.root(windows, to);

    if (!equal(windows, from[0..from_root.device_end], to[0..to_root.device_end])) return allocator.dupe(u8, to);

    var left: std.ArrayList([]const u8) = .empty;
    var right: std.ArrayList([]const u8) = .empty;

    defer left.deinit(allocator);
    defer right.deinit(allocator);

    const separator: u8 = if (windows) '\\' else '/';
    var from_parts = std.mem.splitScalar(u8, from[from_root.end..], separator);
    var to_parts = std.mem.splitScalar(u8, to[to_root.end..], separator);

    while (from_parts.next()) |part| if (part.len != 0) {
        try left.append(allocator, part);
    };

    while (to_parts.next()) |part| if (part.len != 0) {
        try right.append(allocator, part);
    };

    var common: usize = 0;

    while (common < left.items.len and common < right.items.len and equal(windows, left.items[common], right.items[common])) : (common += 1) {}

    var output: std.Io.Writer.Allocating = .init(allocator);

    errdefer output.deinit();

    for (common..left.items.len) |_| {
        if (output.written().len > 0) try output.writer.writeByte(separator);
        try output.writer.writeAll("..");
    }

    for (right.items[common..]) |part| {
        if (output.written().len > 0) try output.writer.writeByte(separator);
        try output.writer.writeAll(part);
    }

    return output.toOwnedSlice();
}
