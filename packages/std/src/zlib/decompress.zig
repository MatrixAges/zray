const std = @import("std");
const flate = std.compress.flate;
const abi = @import("zxc_abi").native.@"std:zlib";
const header = @import("header.zig");
const ChecksumWriter = @import("checksum_writer.zig").ChecksumWriter;
const online_chunk_bytes = 64 * 1024;

pub fn decompress(allocator: std.mem.Allocator, input: abi.DecompressOptions, container: flate.Container) ![]const u8 {
    return switch (container) {
        .raw => decompressTyped(void, allocator, input, .raw),
        .zlib => decompressTyped(std.hash.Adler32, allocator, input, .zlib),
        .gzip => decompressTyped(std.hash.Crc32, allocator, input, .gzip),
    };
}

fn decompressTyped(
    comptime Hasher: type,
    allocator: std.mem.Allocator,
    input: abi.DecompressOptions,
    comptime container: flate.Container,
) ![]const u8 {
    var source = std.Io.Reader.fixed(input.data);
    var combined: std.ArrayList(u8) = .empty;

    errdefer combined.deinit(allocator);

    var total_len: usize = 0;
    var first_member = true;

    while (true) {
        try header.validate(source.buffer[source.seek..source.end], container);

        const remaining = input.max_output_length - total_len;

        const initial_hasher: Hasher = switch (container) {
            .raw => {},
            .zlib => .{},
            .gzip => .init(),
        };

        const initial_cap = @min(remaining, @min(input.data.len * 2, 4096));
        var cw = try ChecksumWriter(Hasher).initCapacity(allocator, initial_hasher, initial_cap);

        errdefer cw.deinit();

        var decoder = flate.Decompress.init(&source, container, &.{});
        var member_remaining = remaining;

        while (member_remaining > 0) {
            const step = @min(member_remaining, online_chunk_bytes);

            const n = decoder.reader.stream(&cw.writer, .limited(step)) catch |err| switch (err) {
                error.EndOfStream => break,
                error.ReadFailed => return decoder.err orelse error.InvalidCompressedData,
                error.WriteFailed => return cw.err orelse error.OutOfMemory,
            };

            cw.sync();

            member_remaining -= n;
        }

        if (member_remaining == 0) {
            while (true) {
                const extra = decoder.reader.stream(&cw.writer, .limited(1)) catch |err| switch (err) {
                    error.EndOfStream => break,
                    error.ReadFailed => return decoder.err orelse error.InvalidCompressedData,
                    error.WriteFailed => return cw.err orelse error.OutOfMemory,
                };

                if (extra > 0) return error.OutputTooLarge;
            }
        }

        cw.sync();

        const member_bytes = cw.written();

        switch (container) {
            .raw => {},
            .zlib => {
                if (decoder.container_metadata.zlib.adler != cw.hasher.adler) return error.InvalidChecksum;
            },
            .gzip => {
                const metadata = decoder.container_metadata.gzip;

                if (metadata.crc != cw.hasher.final()) return error.InvalidChecksum;
                if (metadata.count != @as(u32, @truncate(member_bytes.len))) return error.InvalidLength;
            },
        }

        total_len += member_bytes.len;

        if (source.seek == source.end) {
            if (first_member) return cw.toOwnedSlice();
            try combined.appendSlice(allocator, member_bytes);

            cw.deinit();

            return combined.toOwnedSlice(allocator);
        }

        if (container != .gzip) {
            cw.deinit();

            return error.TrailingData;
        }

        try combined.appendSlice(allocator, member_bytes);

        cw.deinit();

        first_member = false;
    }
}
