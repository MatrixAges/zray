const std = @import("std");
const columns = @import("zx").columns;
const layout = @import("generated_semantic_cache_layout");
const opening = @import("generated_semantic_cache_open");
const sealing = @import("generated_semantic_cache_seal");

pub fn encodeInto(out: *std.Io.Writer.Allocating, payload: anytype, compiler_digest: [32]u8) std.mem.Allocator.Error!void {
    const compiler_hex = std.fmt.bytesToHex(compiler_digest, .lower);
    const payload_start = headerSize(compiler_hex.len);

    try @import("../../artifact_codec/json_writer.zig").writeInto(out, payload, payload_start);

    const encoded = out.writer.buffered();

    seal(encoded[0..payload_start], encoded[payload_start..], &compiler_hex);
}

fn headerSize(compiler_width: usize) usize {
    var empty = std.heap.FixedBufferAllocator.init(&.{});
    const shape = layout.executeValue(empty.allocator(), compiler_width) catch unreachable;

    return @intCast(shape.payload_start);
}

fn seal(header: []u8, payload: []const u8, compiler: []const u8) void {
    var buffer: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const input: std.meta.Child(sealing.Input) = .{
        .compiler = compiler,
        .payload = payload,
    };

    const encoded = sealing.executeIn(scratch.allocator(), &input) catch |err| {
        std.debug.panic("semantic cache header could not be written: {s}", .{@errorName(err)});
    };

    std.debug.assert(encoded.len == header.len);
    @memcpy(header, encoded);
}

pub const Payload = struct {
    bytes: []const u8,
    maximum_depth: usize,
    current_ir: bool,
};

pub fn open(source: []const u8, compiler_digest: [32]u8) ?Payload {
    const compiler_hex = std.fmt.bytesToHex(compiler_digest, .lower);
    var buffer: [256]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const input: std.meta.Child(opening.Input) = .{
        .source = source,
        .compiler = &compiler_hex,
        .ir_version = @import("zx").ir_version,
    };

    const payload = (columns.invoke(opening.executeValue, scratch.allocator(), &input) catch |err| {
        std.debug.panic("semantic cache header could not be checked: {s}", .{@errorName(err)});
    }) orelse return null;

    return .{
        .bytes = source[@intCast(payload.start)..],
        .maximum_depth = @intCast(payload.maximum_depth),
        .current_ir = payload.current_ir,
    };
}
