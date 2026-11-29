const std = @import("std");
const Memory = @import("memory/maps");
const builtin = @import("builtin");
const Message = std.zig.Server.Message;
pub const Input = struct { prefix: Message.PathPrefix, path: []const u8 };
pub const Mode = enum { application, translation };
pub const process = struct { pub const run = runProcess; };
pub const constants = source.process_constants.@"zx.constants";

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    inputs: []const Input,
    diagnostics: std.zig.ErrorBundle,
    digest: ?[std.Build.Cache.bin_digest_len]u8,
    cached: bool,
    succeeded: bool,
    inputs_complete: bool,
    termination: std.process.Child.Term,
    stderr: []const u8 = "",
    captured_stderr: []u8 = &.{},
    pub fn deinit(self: *Result) void {
        self.arena.child_allocator.free(self.captured_stderr);
        self.arena.deinit();

        self.* = undefined;
    }
    pub fn report(self: *const Result, writer: *std.Io.Writer) !void {
        try writer.writeAll(self.stderr);
        try self.diagnostics.renderToWriter(.{}, writer);
    }
};

pub fn decode(allocator: std.mem.Allocator, stdout: []const u8, stderr: []const u8, termination: std.process.Child.Term) !Result {
    var result = try decodeFrames(allocator, stdout, termination, .application);

    errdefer result.deinit();

    result.stderr = try result.arena.allocator().dupe(u8, stderr);

    return result;
}

const source = @import("cli_source");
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

pub fn decodeFrames(allocator: std.mem.Allocator, stdout: []const u8, termination: std.process.Child.Term, mode: Mode) !Result {
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    var metrics: Memory.U64U32Map = .empty;
    const table = &metrics;

    const outcome = try source.decode.executeIn(scratch.allocator(), &.{
        .bytes = stdout,
        .metrics = @ptrCast(&table),
        .version = builtin.zig_version_string,
        .config_size = @sizeOf(Message.Config),
        .digest_size = std.Build.Cache.bin_digest_len,
        .translation = mode == .translation,
        .exited = termination == .exited and termination.exited == 0,
    });

    switch (outcome.status) {
        .InvalidBackendProtocol => return error.InvalidBackendProtocol,
        .BackendDiagnosticsTooComplex => return error.BackendDiagnosticsTooComplex,
        .BackendVersionMismatch => return error.BackendVersionMismatch,
        .IncompleteBackendResponse => return error.IncompleteBackendResponse,
        .Success, .SuccessWithInputs, .BackendFailed => {},
    }

    const rows = outcome.paths.rows;
    const inputs = try owned.alloc(Input, rows.len);
    const path_bytes = try owned.alloc(u8, @intCast(outcome.paths.length));
    var offset: usize = 0;

    for (inputs, rows) |*input, row| {
        const path = path_bytes[offset..][0..row.path.len];

        @memcpy(path, row.path);

        input.* = .{ .prefix = @fromBackingInt(@intCast(row.kind)), .path = path };
        offset += path.len;
    }

    const bundle: std.zig.ErrorBundle = if (outcome.diagnostics) |value| .{
        .extra = try owned.dupe(u32, value.words),
        .string_bytes = try owned.dupe(u8, value.strings),
    } else .empty;

    return .{
        .arena = arena,
        .inputs = inputs,
        .diagnostics = bundle,
        .digest = if (outcome.digest) |digest| digest[0..std.Build.Cache.bin_digest_len].* else null,
        .cached = outcome.cached,
        .succeeded = outcome.status != .BackendFailed,
        .inputs_complete = outcome.status == .SuccessWithInputs,
        .termination = termination,
    };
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

fn runProcess(io: std.Io, allocator: std.mem.Allocator, arguments: []const []const u8, environment: *const std.process.Environ.Map, mode: Mode) !Result {
    var child = try std.process.spawn(io, .{
        .argv = arguments,
        .environ_map = environment,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });

    defer child.kill(io);

    var scratch_buffer: [128]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&scratch_buffer);
    const request = try source.request.executeValue(scratch.allocator(), {});

    std.debug.assert(request.len == 2 * @sizeOf(ClientMessage.Header));

    try child.stdin.?.writeStreamingAll(io, request);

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

    var result = try decodeFrames(allocator, reader.reader(0).buffered(), try child.wait(io), mode);
    const stderr = reader.reader(1);

    if (stderr.bufferedLen() != 0) {
        const storage = stderr.buffer;
        result.stderr = stderr.buffered();
        result.captured_stderr = if (allocator.resize(storage, stderr.end)) storage[0..stderr.end] else storage;
        stderr.buffer = &.{};
    }

    return result;
}
