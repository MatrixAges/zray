const std = @import("std");
const zx = @import("zx");
const model = @import("root.zig");
const compiled = @import("frontend").project.compiled;
const ExportIndex = @import("frontend").project.compiled.ExportIndex;
const generated = @import("parser_options").generated_parser;
const marker = "zxc.library.v2\n";
const legacy_marker = "zxc.library.v1\n";
const layout = @import("generated_library_envelope_layout");
const opening = @import("generated_library_envelope_open");
const sealing = @import("generated_library_envelope_seal");
const header = @import("generated_library_envelope_header");
const versions_rule = @import("generated_library_envelope_versions");

const Frame = struct {
    bytes: []const u8,
    maximum_depth: usize,
    legacy: bool,
    current_ir: bool = false,
};

const Versions = struct { ir_version: u32, program: struct { version: u32 } };

const Payload = struct {
    ir_version: u32,
    program: zx.ir.Program,
    exports: []const model.Export,
    nominal_types: @FieldType(model.Result, "nominal_types"),
    store_initializers: @FieldType(model.Result, "store_initializers") = &.{},
};

pub const Error = std.mem.Allocator.Error || error{ InvalidLibrary, IncompatibleLibraryVersion };

pub fn encode(allocator: std.mem.Allocator, library: *const model.Result) Error![]u8 {
    try compiled.validate(allocator, library.graph());

    const value = payloadOf(library);

    if (comptime generated) {
        const width = headerSize();
        var out = try @import("frontend").artifact_json.write(allocator, value, width);

        errdefer out.deinit();

        const encoded = out.writer.buffered();
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const text = sealing.executeValue(scratch.allocator(), encoded[width..]) catch |err| {
            std.debug.panic("library header could not be written: {s}", .{@errorName(err)});
        };

        std.debug.assert(text.len == width);
        @memcpy(encoded[0..width], text);

        return out.toOwnedSlice();
    }

    const payload = try std.json.Stringify.valueAlloc(allocator, value, .{});

    defer allocator.free(payload);

    var digest: [32]u8 = undefined;

    @import("zx").Sha256.hash(payload, &digest, .{});

    return std.fmt.allocPrint(allocator, marker ++ "{s}\n{s}", .{ std.fmt.bytesToHex(digest, .lower), payload });
}

pub fn writeFile(io: std.Io, file: std.Io.File, allocator: std.mem.Allocator, library: *const model.Result) !void {
    if (comptime !generated) {
        const bytes = try encode(allocator, library);

        defer allocator.free(bytes);

        return file.writeStreamingAll(io, bytes);
    }

    try compiled.validate(allocator, library.graph());

    const width = headerSize();
    var writer = file.writer(io, &.{});

    try writer.seekToUnbuffered(width);

    var buffer: [16 * 1024]u8 = undefined;
    var hashed = writer.interface.hashed(zx.Sha256.init(.{}), &buffer);

    std.json.Stringify.value(payloadOf(library), .{}, &hashed.writer) catch return writer.err.?;
    hashed.writer.flush() catch return writer.err.?;

    const digest = hashed.hasher.finalResult();
    var scratch_buffer: [256]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&scratch_buffer);
    const text = header.executeValue(scratch.allocator(), &digest) catch unreachable;

    std.debug.assert(text.len == width);

    try file.writePositionalAll(io, text, 0);
}

fn headerSize() usize {
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return @intCast(layout.executeValue(empty.allocator(), {}) catch unreachable);
}

fn payloadOf(library: *const model.Result) Payload {
    return .{
        .ir_version = zx.ir_version,
        .program = library.program,
        .exports = library.exports,
        .nominal_types = library.nominal_types,
        .store_initializers = library.store_initializers,
    };
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) Error!model.Result {
    return decodePayload(allocator, bytes, null);
}

pub const Indexed = struct {
    library: model.Result,
    names: ExportIndex,
};

/// The validated name index is owned by the returned library's arena.
pub fn decodeIndexed(allocator: std.mem.Allocator, bytes: []const u8) Error!Indexed {
    var names: ExportIndex = undefined;
    const library = try decodePayload(allocator, bytes, &names);

    return .{ .library = library, .names = names };
}

fn decodePayload(allocator: std.mem.Allocator, bytes: []const u8, names: ?*ExportIndex) Error!model.Result {
    const frame = (if (generated) open(bytes) else openSeed(bytes)) orelse return error.InvalidLibrary;
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const memory = arena.allocator();

    if (!frame.current_ir) try checkVersions(memory, frame);

    const options: std.json.ParseOptions = .{ .allocate = .alloc_always };

    const parsed = (if (generated)
        @import("frontend").artifact_json.parse(Payload, memory, frame.bytes, frame.maximum_depth, options)
    else
        std.json.parseFromSliceLeaky(Payload, memory, frame.bytes, options)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidLibrary,
    };

    if (frame.legacy and parsed.store_initializers.len != 0) return error.InvalidLibrary;

    const result = model.Result{ .arena = arena, .program = parsed.program, .exports = parsed.exports, .nominal_types = parsed.nominal_types, .store_initializers = parsed.store_initializers };

    if (names) |index| {
        index.* = try ExportIndex.init(memory, parsed.exports.len);

        try compiled.validateIndexed(allocator, result.graph(), index);
    } else {
        try compiled.validate(allocator, result.graph());
    }

    return result;
}

fn checkVersions(allocator: std.mem.Allocator, frame: Frame) Error!void {
    const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true };

    if (!generated) try checkSeedDepth(allocator, frame.bytes, frame.maximum_depth);

    const versions = (if (generated)
        @import("frontend").artifact_json.parse(Versions, allocator, frame.bytes, frame.maximum_depth, options)
    else
        std.json.parseFromSliceLeaky(Versions, allocator, frame.bytes, options)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidLibrary,
    };

    const compatible = if (generated) compatibleVersions(versions) else versions.ir_version == zx.ir_version and versions.program.version == zx.ir_version;

    if (!compatible) return error.IncompatibleLibraryVersion;
}

fn open(source: []const u8) ?Frame {
    var buffer: [256]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const input: std.meta.Child(opening.Input) = .{ .source = source, .ir_version = zx.ir_version };

    const payload = (zx.columns.invoke(opening.executeValue, scratch.allocator(), &input) catch |err| {
        std.debug.panic("library header could not be checked: {s}", .{@errorName(err)});
    }) orelse return null;

    return .{ .bytes = payload.bytes, .maximum_depth = @intCast(payload.maximum_depth), .legacy = payload.legacy, .current_ir = payload.current_ir };
}

fn compatibleVersions(versions: Versions) bool {
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    const input: std.meta.Child(versions_rule.Input) = .{
        .outer = versions.ir_version,
        .program = versions.program.version,
        .expected = zx.ir_version,
    };

    return versions_rule.executeValue(empty.allocator(), &input) catch unreachable;
}

fn openSeed(bytes: []const u8) ?Frame {
    const header_len = marker.len + 65;
    const legacy = std.mem.startsWith(u8, bytes, legacy_marker);

    if (bytes.len < header_len or (!legacy and !std.mem.startsWith(u8, bytes, marker)) or bytes[header_len - 1] != '\n') return null;

    const payload = bytes[header_len..];
    var digest: [32]u8 = undefined;

    zx.Sha256.hash(payload, &digest, .{});

    const expected = std.fmt.bytesToHex(digest, .lower);

    if (!std.mem.eql(u8, bytes[marker.len..][0..64], &expected)) return null;

    return .{ .bytes = payload, .maximum_depth = 2048, .legacy = legacy };
}

fn checkSeedDepth(allocator: std.mem.Allocator, bytes: []const u8, maximum_depth: usize) Error!void {
    var scanner = std.json.Scanner.initCompleteInput(allocator, bytes);

    defer scanner.deinit();

    while (true) {
        const token = scanner.next() catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return error.InvalidLibrary;
        };

        if (scanner.stackHeight() > maximum_depth) return error.InvalidLibrary;
        if (token == .end_of_document) return;
    }
}
