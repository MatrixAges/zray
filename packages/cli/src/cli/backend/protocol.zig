const std = @import("std");
const Message = std.zig.Server.Message;
const source = @import("cli_source");
const constants = source.cli_constants.@"zx.constants";

comptime {
    checkLayout(std.zig.ErrorBundle.ErrorMessageList, &.{ "len", "start", "compile_log_text" }, constants.diagnostic_root_words);
    checkLayout(std.zig.ErrorBundle.ErrorMessage, &.{ "msg", "count", "src_loc", "notes_len" }, constants.diagnostic_message_words);
    checkLayout(std.zig.ErrorBundle.SourceLocation, &.{ "src_path", "line", "column", "span_start", "span_main", "span_end", "source_line", "reference_trace_len" }, constants.diagnostic_source_words);
    checkLayout(std.zig.ErrorBundle.ReferenceTrace, &.{ "decl_name", "src_loc" }, constants.diagnostic_trace_words);

    if (@sizeOf(Message.Header) != constants.frame_header_size or
        @sizeOf(Message.Config) != constants.frame_config_size or

        std.Build.Cache.bin_digest_len != constants.frame_digest_size or

        @sizeOf(Message.ErrorBundle) != constants.frame_error_bundle_header_size or
        @sizeOf(u32) != constants.frame_word_size or
        @backingInt(Message.Tag.zig_version) != constants.frame_version_tag or
        @backingInt(Message.Tag.error_bundle) != constants.frame_error_bundle_tag or
        @backingInt(Message.Tag.emit_digest) != constants.frame_emit_digest_tag or
        @backingInt(Message.Tag.file_system_inputs) != constants.frame_inputs_tag or
        @backingInt(Message.Tag.config) != constants.frame_config_tag)
    {
        @compileError("Unexpected Zig backend frame layout");
    }

    const prefixes = @typeInfo(Message.PathPrefix).@"enum";

    if (prefixes.field_names.len != constants.frame_path_prefix_limit) @compileError("Unexpected Zig backend path prefix count");

    for (prefixes.field_values, 0..) |value, index| {
        if (value != index) @compileError("Unexpected Zig backend path prefix order");
    }
}

fn checkLayout(comptime T: type, comptime names: []const []const u8, comptime width: u64) void {
    const fields = @typeInfo(T).@"struct".field_names;

    if (fields.len != width or fields.len != names.len) @compileError("Unexpected Zig diagnostic record width");

    inline for (fields, names) |actual, expected| {
        if (!std.mem.eql(u8, actual, expected)) @compileError("Unexpected Zig diagnostic record field order");
    }
}

const ClientMessage = std.zig.Client.Message;

comptime {
    if (@sizeOf(ClientMessage.Header) != 2 * @sizeOf(u32) or
        @backingInt(ClientMessage.Tag.update) != constants.process_update_tag or
        @backingInt(ClientMessage.Tag.exit) != constants.process_exit_tag)
    {
        @compileError("Unexpected Zig client frame layout");
    }
}

pub fn report(parts: anytype, writer: *std.Io.Writer) !void {
    for (parts) |part| {
        if (part.spaces) |spaces| try writer.splatByteAll(' ', @intCast(spaces));
        if (part.tildes) |tildes| try writer.splatByteAll('~', @intCast(tildes));
        if (part.text) |part_text| try writer.writeAll(part_text);
    }
}

pub const Capture = struct {
    stdout: []const u8 = "",
    stderr: []const u8 = "",
    exited: bool,
};

pub fn spawn(io: std.Io, allocator: std.mem.Allocator, arguments: []const []const u8, environment: *const std.process.Environ.Map, request: ?[]const u8) !Capture {
    const message = request orelse {
        var child = try std.process.spawn(io, .{ .argv = arguments, .environ_map = environment });
        const termination = try child.wait(io);

        return .{ .exited = termination == .exited and termination.exited == 0 };
    };

    var child = try std.process.spawn(io, .{
        .argv = arguments,
        .environ_map = environment,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });

    defer child.kill(io);

    std.debug.assert(message.len == 2 * @sizeOf(ClientMessage.Header));

    try child.stdin.?.writeStreamingAll(io, message);

    child.stdin.?.close(io);

    child.stdin = null;
    var buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var reader: std.Io.File.MultiReader = undefined;

    reader.init(allocator, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();

    while (true) {
        const length: ?u64 = read: {
            reader.fill(constants.process_reserve_bytes, .none) catch |err| switch (err) {
                error.EndOfStream => break :read null,
                else => return err,
            };

            break :read @max(reader.reader(0).bufferedLen(), reader.reader(1).bufferedLen());
        };

        switch (try source.watch_exports.backend_capture(allocator, length)) {
            .Done => break,
            .More => continue,
            .Limit => return error.BackendOutputTooLarge,
        }
    }

    try reader.checkAnyError();

    const termination = try child.wait(io);
    const stdout = reader.reader(0);
    const stderr = reader.reader(1);

    const result: Capture = .{
        .stdout = stdout.buffered(),
        .stderr = stderr.buffered(),
        .exited = termination == .exited and termination.exited == 0,
    };

    if (result.stdout.len != 0) stdout.buffer = &.{};
    if (result.stderr.len != 0) stderr.buffer = &.{};

    return result;
}
