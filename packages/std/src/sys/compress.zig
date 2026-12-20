const std = @import("std");
const flate = std.compress.flate;
const Allocator = std.mem.Allocator;

pub const InflateError = error{
    InvalidCompressedData,
    OutOfMemory,
    OutputTooBig,
};

fn inflate(allocator: Allocator, data: []const u8, max_output_bytes: u64, container: flate.Container) InflateError![]const u8 {
    const window = allocator.alloc(u8, flate.max_window_len) catch return error.OutOfMemory;

    defer allocator.free(window);

    var input_reader: std.Io.Reader = .fixed(data);
    var decompress: flate.Decompress = .init(&input_reader, container, window);
    var output: std.ArrayList(u8) = .empty;

    errdefer output.deinit(allocator);

    var chunk: [8192]u8 = undefined;

    while (true) {
        const n = decompress.reader.readSliceShort(&chunk) catch return error.InvalidCompressedData;

        if (n == 0) break;

        const next_len = std.math.add(u64, output.items.len, n) catch return error.OutputTooBig;

        if (next_len > max_output_bytes) return error.OutputTooBig;

        output.appendSlice(allocator, chunk[0..n]) catch return error.OutOfMemory;
    }

    if (decompress.err != null) return error.InvalidCompressedData;

    return output.toOwnedSlice(allocator) catch return error.OutOfMemory;
}

pub fn inflateRaw(allocator: Allocator, input: anytype) InflateError![]const u8 {
    return inflate(allocator, input.data, input.max_output_bytes, .raw);
}

pub fn inflateZlib(allocator: Allocator, input: anytype) InflateError![]const u8 {
    return inflate(allocator, input.data, input.max_output_bytes, .zlib);
}

pub fn inflateGzip(allocator: Allocator, input: anytype) InflateError![]const u8 {
    return inflate(allocator, input.data, input.max_output_bytes, .gzip);
}
