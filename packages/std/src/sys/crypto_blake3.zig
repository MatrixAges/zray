const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("crypto_blake3_core.zig");
const update_file_buffer_size = 16 * 1024;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/crypto";
}

pub const Blake3UpdateFileError = core.Blake3UpdateFileError;
pub const hash32 = core.hash32;
pub const SimdBlake3 = core.SimdBlake3;

fn mapUpdateFileError(err: anyerror) Blake3UpdateFileError {
    inline for (@typeInfo(Blake3UpdateFileError).error_set.error_names.?) |name| {
        if (err == @field(Blake3UpdateFileError, name)) return @field(Blake3UpdateFileError, name);
    }

    return error.Unexpected;
}

fn snapshot(allocator: Allocator, hash: *const std.crypto.hash.Blake3) Allocator.Error!abi().Blake3State {
    const bytes = try allocator.alloc(u8, core.snapshotLen(hash));

    _ = core.snapshotInto(hash, bytes);

    return .{ .bytes = bytes };
}

pub fn blake3Init(allocator: Allocator, input: []const u8) error{OutOfMemory}!abi().Blake3State {
    const hash = core.initHasher(input);

    return snapshot(allocator, &hash);
}

pub fn blake3Update(allocator: Allocator, input: abi().blake3Update.Input) error{ InputTooLong, InvalidState, OutOfMemory }!abi().Blake3State {
    var hash: std.crypto.hash.Blake3 = undefined;

    if (!try core.updateHasher(input.state.bytes, input.data, &hash)) return input.state;

    return snapshot(allocator, &hash);
}

pub fn blake3UpdateFile(allocator: Allocator, io: std.Io, input: abi().__zx_cap_SysCrypto__blake3UpdateFile.Input) Blake3UpdateFileError!abi().Blake3State {
    var hash = try core.restore(input.state.bytes);
    const prefix = input.prefix orelse &.{};
    const added = std.math.add(u64, input.size, prefix.len) catch return error.InputTooLong;

    try core.checkLength(&hash, added);

    if (std.mem.indexOfScalar(u8, input.path, 0) != null) return error.InvalidPath;

    const file = std.Io.Dir.cwd().openFile(io, input.path, .{ .allow_directory = false }) catch |err| return mapUpdateFileError(err);

    defer file.close(io);

    if ((file.length(io) catch |err| return mapUpdateFileError(err)) != input.size) return error.FileChanged;

    hash.update(prefix);

    var buffer: [update_file_buffer_size]u8 = undefined;
    var offset: u64 = 0;

    while (offset < input.size) {
        const length: usize = @intCast(@min(buffer.len, input.size - offset));
        const block = buffer[0..length];

        if ((file.readPositionalAll(io, block, offset) catch |err| return mapUpdateFileError(err)) != length) return error.FileChanged;

        hash.update(block);

        offset += length;
    }

    if ((file.length(io) catch |err| return mapUpdateFileError(err)) != input.size) return error.FileChanged;
    if (added == 0) return input.state;

    return snapshot(allocator, &hash);
}

pub fn blake3FinalHex(allocator: Allocator, state: abi().Blake3State) error{ InvalidState, OutOfMemory }![]const u8 {
    var hex: [64]u8 = undefined;

    if (core.finalHexBuf(state.bytes, &hex) != .ok) return error.InvalidState;

    return allocator.dupe(u8, &hex);
}
