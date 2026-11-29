const std = @import("std");
const builtin = @import("builtin");
const Message = std.zig.Server.Message;

pub const protocol = .{
    .version = builtin.zig_version_string,
    .config_size = @sizeOf(Message.Config),
    .digest_size = std.Build.Cache.bin_digest_len,
};

const source = @import("cli_source");
const constants = source.process_constants.@"zx.constants";
const frame_constants = source.frame_constants.@"zx.constants";
const diagnostic_constants = source.diagnostic_constants.@"zx.constants";

comptime {
    checkLayout(std.zig.ErrorBundle.ErrorMessageList, &.{ "len", "start", "compile_log_text" }, diagnostic_constants.root_words);
    checkLayout(std.zig.ErrorBundle.ErrorMessage, &.{ "msg", "count", "src_loc", "notes_len" }, diagnostic_constants.message_words);
    checkLayout(std.zig.ErrorBundle.SourceLocation, &.{ "src_path", "line", "column", "span_start", "span_main", "span_end", "source_line", "reference_trace_len" }, diagnostic_constants.source_words);
    checkLayout(std.zig.ErrorBundle.ReferenceTrace, &.{ "decl_name", "src_loc" }, diagnostic_constants.trace_words);

    if (@sizeOf(Message.Header) != frame_constants.frame_header_size or
        @sizeOf(Message.ErrorBundle) != frame_constants.error_bundle_header_size or
        @sizeOf(u32) != frame_constants.word_size or
        @backingInt(Message.Tag.zig_version) != frame_constants.version_tag or
        @backingInt(Message.Tag.error_bundle) != frame_constants.error_bundle_tag or
        @backingInt(Message.Tag.emit_digest) != frame_constants.emit_digest_tag or
        @backingInt(Message.Tag.file_system_inputs) != frame_constants.inputs_tag or
        @backingInt(Message.Tag.config) != frame_constants.config_tag)
    {
        @compileError("Unexpected Zig backend frame layout");
    }

    const prefixes = @typeInfo(Message.PathPrefix).@"enum";

    if (prefixes.field_names.len != frame_constants.path_prefix_limit) @compileError("Unexpected Zig backend path prefix count");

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
        @backingInt(ClientMessage.Tag.update) != constants.update_tag or
        @backingInt(ClientMessage.Tag.exit) != constants.exit_tag)
    {
        @compileError("Unexpected Zig client frame layout");
    }
}

pub fn checkStatus(status: anytype) !void {
    switch (status) {
        .InvalidBackendProtocol => return error.InvalidBackendProtocol,
        .BackendDiagnosticsTooComplex => return error.BackendDiagnosticsTooComplex,
        .BackendVersionMismatch => return error.BackendVersionMismatch,
        .IncompleteBackendResponse => return error.IncompleteBackendResponse,
        .Success, .SuccessWithInputs, .BackendFailed => {},
    }
}

pub fn report(response: anytype, writer: *std.Io.Writer) !void {
    try writer.writeAll(response.stderr);

    if (response.response.diagnostics) |diagnostic| {
        const bundle: std.zig.ErrorBundle = .{ .extra = diagnostic.words, .string_bytes = diagnostic.strings };

        try bundle.renderToWriter(.{}, writer);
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
            reader.fill(constants.reserve_bytes, .none) catch |err| switch (err) {
                error.EndOfStream => break :read null,
                else => return err,
            };

            break :read @max(reader.reader(0).bufferedLen(), reader.reader(1).bufferedLen());
        };

        switch (try source.backend_capture.executeValue(allocator, length)) {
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
