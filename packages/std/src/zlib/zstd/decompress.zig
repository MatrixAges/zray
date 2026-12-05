const std = @import("std");
const zstd = std.compress.zstd;
const abi = @import("zxc_abi").native.@"std:zlib";
const frame = @import("frame.zig");
const ChecksumWriter = @import("../checksum_writer.zig").ChecksumWriter;

pub fn decompress(allocator: std.mem.Allocator, input: abi.ZstdDecompressOptions) ![]const u8 {
    if (input.data.len == 0) return error.InvalidCompressedData;

    var combined: std.ArrayList(u8) = .empty;

    errdefer combined.deinit(allocator);

    var total_len: usize = 0;
    var offset: usize = 0;
    var has_prior_output = false;

    while (offset < input.data.len) {
        const member = try frame.read(input.data[offset..], input.max_window_length);
        const data = input.data[offset..][0..member.length];

        offset += member.length;

        if (member.skippable) continue;

        const remaining = input.max_output_length - total_len;

        if (member.content_size) |size| {
            if (size > remaining) return error.OutputTooLarge;
        }

        const initial_cap = if (member.content_size) |size|
            @min(size, remaining)
        else
            @min(remaining, @min(member.window_length, 4096));

        var source = std.Io.Reader.fixed(data);
        var decoder = zstd.Decompress.init(&source, &.{}, .{ .window_len = member.window_length });

        if (member.checksum) |expected_checksum| {
            var cw = try ChecksumWriter(std.hash.XxHash64).initCapacity(allocator, .init(0), initial_cap);

            errdefer cw.deinit();

            while (true) {
                _ = decoder.reader.stream(&cw.writer, .unlimited) catch |err| switch (err) {
                    error.EndOfStream => break,
                    error.ReadFailed => return decoder.err orelse error.InvalidCompressedData,
                    error.WriteFailed => return cw.err orelse error.OutOfMemory,
                };

                if (cw.writer.end > remaining) return error.OutputTooLarge;

                cw.sync();
            }

            cw.sync();

            const actual: u32 = @truncate(cw.hasher.final());

            if (actual != expected_checksum) return error.InvalidChecksum;

            const member_bytes = cw.written();

            total_len += member_bytes.len;

            if (offset == input.data.len and !has_prior_output) return cw.toOwnedSlice();
            try combined.appendSlice(allocator, member_bytes);

            cw.deinit();

            has_prior_output = true;
        } else {
            var cw = try ChecksumWriter(void).initCapacity(allocator, {}, initial_cap);

            errdefer cw.deinit();

            while (true) {
                _ = decoder.reader.stream(&cw.writer, .unlimited) catch |err| switch (err) {
                    error.EndOfStream => break,
                    error.ReadFailed => return decoder.err orelse error.InvalidCompressedData,
                    error.WriteFailed => return cw.err orelse error.OutOfMemory,
                };

                if (cw.writer.end > remaining) return error.OutputTooLarge;
            }

            const member_bytes = cw.written();

            total_len += member_bytes.len;

            if (offset == input.data.len and !has_prior_output) return cw.toOwnedSlice();
            try combined.appendSlice(allocator, member_bytes);

            cw.deinit();

            has_prior_output = true;
        }
    }

    return combined.toOwnedSlice(allocator);
}
