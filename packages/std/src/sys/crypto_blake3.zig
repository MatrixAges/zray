const std = @import("std");
const Allocator = std.mem.Allocator;
const Blake3 = std.crypto.hash.Blake3;
const Cv = [8]u32;
const cv_bytes = @sizeOf(Cv);
const counter_offset = cv_bytes;
const block_offset = counter_offset + @sizeOf(u64);
const block_len_offset = block_offset + Blake3.block_length;
const blocks_offset = block_len_offset + 1;
const stack_len_offset = blocks_offset + 1;
const stack_offset = stack_len_offset + 1;
const stack_capacity = @typeInfo(@FieldType(Blake3, "cv_stack")).array.len;
const chunk_bytes = 1024;
const update_file_buffer_size = 16 * 1024;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/crypto";
}

pub const Blake3UpdateFileError = error{
    AccessDenied, AntivirusInterference, BadPathName, Canceled, DeviceBusy,
    FileBusy, FileChanged, FileLocksUnsupported, FileNotFound, FileTooBig,
    InputOutput, InputTooLong, InvalidPath, InvalidState, IsDir,
    LockViolation, NameTooLong, NetworkNotFound, NoDevice, NoSpaceLeft,
    NotDir, NotOpenForReading, OutOfMemory, PathAlreadyExists, PermissionDenied,
    PipeBusy, ProcessFdQuotaExceeded, ReadOnlyFileSystem, Streaming, SymLinkLoop,
    SystemFdQuotaExceeded, SystemResources, Unseekable, Unexpected, WouldBlock,
};

fn mapUpdateFileError(err: anyerror) Blake3UpdateFileError {
    inline for (@typeInfo(Blake3UpdateFileError).error_set.error_names.?) |name| {
        if (err == @field(Blake3UpdateFileError, name)) return @field(Blake3UpdateFileError, name);
    }

    return error.Unexpected;
}

pub fn blake3Init(allocator: Allocator, input: []const u8) error{OutOfMemory}!abi().Blake3State {
    var hash = Blake3.init(.{});

    hash.update(input);

    return snapshot(allocator, &hash);
}

pub fn blake3Update(allocator: Allocator, input: abi().blake3Update.Input) error{ InputTooLong, InvalidState, OutOfMemory }!abi().Blake3State {
    var hash = try restore(input.state);

    try checkLength(&hash, input.data.len);

    if (input.data.len == 0) return input.state;

    hash.update(input.data);

    return snapshot(allocator, &hash);
}

pub fn blake3UpdateFile(allocator: Allocator, io: std.Io, input: abi().__zx_cap_SysCrypto__blake3UpdateFile.Input) Blake3UpdateFileError!abi().Blake3State {
    var hash = restore(input.state) catch |err| return err;
    const prefix = input.prefix orelse &.{};
    const added = std.math.add(u64, input.size, prefix.len) catch return error.InputTooLong;

    checkLength(&hash, added) catch |err| return err;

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
    const hash = try restore(state);
    var digest: [Blake3.digest_length]u8 = undefined;

    hash.final(&digest);

    const hex = try allocator.create([digest.len * 2]u8);

    hex.* = std.fmt.bytesToHex(digest, .lower);

    return hex;
}

fn checkLength(hash: *const Blake3, added: u64) error{InputTooLong}!void {
    const used = @as(u128, hash.chunk.chunk_counter) * chunk_bytes +
        @as(u64, hash.chunk.blocks_compressed) * Blake3.block_length + hash.chunk.buf_len;

    if (used + added > std.math.maxInt(u64)) return error.InputTooLong;
}

fn snapshot(allocator: Allocator, hash: *const Blake3) error{OutOfMemory}!abi().Blake3State {
    const total_len = stack_offset + @as(usize, hash.cv_stack_len) * cv_bytes;
    const bytes = try allocator.alloc(u8, total_len);

    errdefer allocator.free(bytes);
    writeCv(bytes[0..cv_bytes], hash.chunk.cv);
    std.mem.writeInt(u64, bytes[counter_offset..][0..8], hash.chunk.chunk_counter, .little);
    @memcpy(bytes[block_offset..][0..hash.chunk.buf_len], hash.chunk.buf[0..hash.chunk.buf_len]);
    @memset(bytes[block_offset + hash.chunk.buf_len .. block_len_offset], 0);

    bytes[block_len_offset] = hash.chunk.buf_len;
    bytes[blocks_offset] = hash.chunk.blocks_compressed;
    bytes[stack_len_offset] = hash.cv_stack_len;

    for (0..hash.cv_stack_len) |index| {
        writeCv(bytes[stack_offset + index * cv_bytes ..][0..cv_bytes], hash.cv_stack[index]);
    }

    return .{ .bytes = bytes };
}

fn restore(state: abi().Blake3State) error{InvalidState}!Blake3 {
    if (state.bytes.len < stack_offset) return error.InvalidState;

    const bytes = state.bytes;
    const counter = std.mem.readInt(u64, bytes[counter_offset..][0..8], .little);
    const block_len = bytes[block_len_offset];
    const blocks = bytes[blocks_offset];
    const stack_len = bytes[stack_len_offset];

    if (block_len > Blake3.block_length or blocks >= chunk_bytes / Blake3.block_length or
        stack_len > stack_capacity) return error.InvalidState;

    if (bytes.len != stack_offset + @as(usize, stack_len) * cv_bytes) return error.InvalidState;

    // With an empty partial chunk after complete subtrees, std.crypto.hash.Blake3 defers
    // cv_stack merging until the next push or final, leaving 1..@ctz(counter) extra nodes.
    const pop_count: u8 = @popCount(counter);

    const valid_stack = if (block_len == 0)
        blocks == 0 and counter % 2 == 0 and if (counter == 0)
            stack_len == 0
        else
            stack_len >= pop_count + 1 and stack_len <= pop_count + @as(u8, @ctz(counter))

    else
        stack_len == pop_count;

    if (!valid_stack) return error.InvalidState;

    var hash = Blake3.init(.{});

    hash.chunk.cv = readCv(bytes[0..cv_bytes]);
    hash.chunk.chunk_counter = counter;
    hash.chunk.buf_len = block_len;
    hash.chunk.blocks_compressed = blocks;

    @memcpy(hash.chunk.buf[0..block_len], bytes[block_offset..][0..block_len]);

    hash.cv_stack_len = stack_len;

    for (0..stack_len) |index| {
        hash.cv_stack[index] = readCv(bytes[stack_offset + index * cv_bytes ..][0..cv_bytes]);
    }

    checkLength(&hash, 0) catch return error.InvalidState;

    return hash;
}

fn writeCv(out: *[cv_bytes]u8, cv: Cv) void {
    for (cv, 0..) |word, index| {
        std.mem.writeInt(u32, out[index * 4 ..][0..4], word, .little);
    }
}

fn readCv(bytes: *const [cv_bytes]u8) Cv {
    var cv: Cv = undefined;

    for (&cv, 0..) |*word, index| {
        word.* = std.mem.readInt(u32, bytes[index * 4 ..][0..4], .little);
    }

    return cv;
}
