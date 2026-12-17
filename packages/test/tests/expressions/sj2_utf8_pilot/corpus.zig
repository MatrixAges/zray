const std = @import("std");

pub const samples = [_]struct { name: []const u8, file: []const u8, pattern: []const u8 }{
    .{ .name = "CANADA", .file = "canada", .pattern = "[-65.612,44.82]," },
    .{ .name = "GSOC", .file = "gsoc-2018", .pattern = "{\"project\":\"Open source\"}," },
    .{ .name = "TWITTER", .file = "twitter", .pattern = "{\"text\":\"café 日本語 🐦\"}," },
};

pub fn read(io: std.Io, allocator: std.mem.Allocator, comptime sample: @TypeOf(samples[0])) ![]u8 {
    const path = "../../tmp/simdjson-lab/upstream/simdjson-data/jsonexamples/" ++ sample.file ++ ".json";

    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch |err| {
        if (err != error.FileNotFound) return err;

        const data = try allocator.alloc(u8, 2 * 1024 * 1024);
        var pos: usize = 0;

        while (pos + sample.pattern.len <= data.len) : (pos += sample.pattern.len) {
            @memcpy(data[pos..][0..sample.pattern.len], sample.pattern);
        }

        @memset(data[pos..], ' ');

        return data;
    };
}
