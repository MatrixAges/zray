const std = @import("std");
const builtin = @import("builtin");
const protocol = @import("backend_protocol");
const Native = @import("cli_abi").layouts.@"zig:native_build_host";
const Message = std.zig.Server.Message;
pub const Frame = struct { tag: Message.Tag, body: []const u8 };
pub const version: Frame = .{ .tag = .zig_version, .body = builtin.zig_version_string };
pub const finish: Frame = .{ .tag = .error_bundle, .body = &(@as([8]u8, @splat(0))) };
pub const digest: Frame = .{ .tag = .emit_digest, .body = &(@as([(1 + std.Build.Cache.bin_digest_len)]u8, @splat(0))) };
pub const inputs: Frame = .{ .tag = .file_system_inputs, .body = &.{ 1, 'a', '.', 'z', 'i', 'g', 0 } };

const Result = struct {
    arena: std.heap.ArenaAllocator,
    response: Native.DecodedResponse,
    stderr: []const u8,
    termination: std.process.Child.Term,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();
    }

    pub fn diagnostics(self: *const Result) std.zig.ErrorBundle {
        const bundle = self.response.diagnostics.?;

        return .{ .extra = bundle.words, .string_bytes = bundle.strings };
    }
};

pub fn decode(
    allocator: std.mem.Allocator,
    bytes: []const u8,
    stderr: []const u8,
    termination: std.process.Child.Term,
) !Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    // Decoded slices may borrow the captured process output.
    const owned = arena.allocator();

    const capture: protocol.Capture = .{
        .stdout = try owned.dupe(u8, bytes),
        .stderr = try owned.dupe(u8, stderr),
        .exited = termination == .exited and termination.exited == 0,
    };

    const response = try @import("cli_source").backend_frames_decode.executeIn(owned, .{
        .bytes = capture.stdout,
        .version = builtin.zig_version_string,
        .config_size = @sizeOf(Message.Config),
        .digest_size = std.Build.Cache.bin_digest_len,
        .translation = false,
        .exited = capture.exited,
    });

    switch (response.status) {
        .Success, .SuccessWithInputs, .BackendFailed => {},
        .InvalidBackendProtocol => return error.InvalidBackendProtocol,
        .BackendVersionMismatch => return error.BackendVersionMismatch,
        .BackendDiagnosticsTooComplex => return error.BackendDiagnosticsTooComplex,
        .IncompleteBackendResponse => return error.IncompleteBackendResponse,
    }

    return .{
        .arena = arena,
        .response = response,
        .stderr = capture.stderr,
        .termination = termination,
    };
}

pub fn encode(allocator: std.mem.Allocator, frames: []const Frame) ![]u8 {
    var bytes: std.ArrayList(u8) = .empty;

    errdefer bytes.deinit(allocator);

    for (frames) |frame| {
        var header: [8]u8 = undefined;

        std.mem.writeInt(u32, header[0..4], @backingInt(frame.tag), .little);
        std.mem.writeInt(u32, header[4..8], @intCast(frame.body.len), .little);

        try bytes.appendSlice(allocator, &header);
        try bytes.appendSlice(allocator, frame.body);
    }

    return bytes.toOwnedSlice(allocator);
}

pub fn errorBody(allocator: std.mem.Allocator, extra: []const u32, strings: []const u8) ![]u8 {
    const bytes = try allocator.alloc(u8, 8 + extra.len * 4 + strings.len);

    std.mem.writeInt(u32, bytes[0..4], @intCast(extra.len), .little);
    std.mem.writeInt(u32, bytes[4..8], @intCast(strings.len), .little);

    for (extra, 0..) |value, index| {
        std.mem.writeInt(u32, bytes[8 + index * 4 ..][0..4], value, .little);
    }

    @memcpy(bytes[8 + extra.len * 4 ..], strings);

    return bytes;
}
