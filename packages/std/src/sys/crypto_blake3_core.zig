const std = @import("std");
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

pub const max_snapshot_bytes: usize = 2048;

comptime {
    if (stack_offset + stack_capacity * cv_bytes > max_snapshot_bytes) @compileError("Blake3 snapshot exceeds buffer");
}

pub const Status = enum(u8) {
    ok = 0,
    invalid_state = 1,
    input_too_long = 2,
    unchanged = 3,
};

pub const Blake3UpdateFileError = error{
    AccessDenied, AntivirusInterference, BadPathName, Canceled, DeviceBusy,
    FileBusy, FileChanged, FileLocksUnsupported, FileNotFound, FileTooBig,
    InputOutput, InputTooLong, InvalidPath, InvalidState, IsDir,
    LockViolation, NameTooLong, NetworkNotFound, NoDevice, NoSpaceLeft,
    NotDir, NotOpenForReading, OutOfMemory, PathAlreadyExists, PermissionDenied,
    PipeBusy, ProcessFdQuotaExceeded, ReadOnlyFileSystem, Streaming, SymLinkLoop,
    SystemFdQuotaExceeded, SystemResources, Unseekable, Unexpected, WouldBlock,
};

pub fn hash32(data: []const u8, out: *[32]u8) void {
    Blake3.hash(data, out, .{});
}

pub fn initHasher(input: []const u8) Blake3 {
    var hash = Blake3.init(.{});

    hash.update(input);

    return hash;
}

pub fn updateHasher(state: []const u8, data: []const u8, hash: *Blake3) error{ InvalidState, InputTooLong }!bool {
    hash.* = try restore(state);

    try checkLength(hash, data.len);

    if (data.len == 0) return false;

    hash.update(data);

    return true;
}

pub fn initSnapshotBuf(input: []const u8, out: *[max_snapshot_bytes]u8) usize {
    const hash = initHasher(input);

    return snapshotInto(&hash, out);
}

pub fn updateSnapshotBuf(
    state: []const u8,
    data: []const u8,
    out: *[max_snapshot_bytes]u8,
    out_len: *usize,
) Status {
    var hash: Blake3 = undefined;

    const updated = updateHasher(state, data, &hash) catch |err| return switch (err) {
        error.InvalidState => .invalid_state,
        error.InputTooLong => .input_too_long,
    };

    if (!updated) return .unchanged;

    out_len.* = snapshotInto(&hash, out);

    return .ok;
}

pub fn finalHexBuf(state: []const u8, out: *[64]u8) Status {
    const hash = restore(state) catch return .invalid_state;
    var digest: [Blake3.digest_length]u8 = undefined;

    hash.final(&digest);

    out.* = std.fmt.bytesToHex(digest, .lower);

    return .ok;
}

pub fn checkLength(hash: *const Blake3, added: u64) error{InputTooLong}!void {
    const used = @as(u128, hash.chunk.chunk_counter) * chunk_bytes +
        @as(u64, hash.chunk.blocks_compressed) * Blake3.block_length + hash.chunk.buf_len;

    if (used + added > std.math.maxInt(u64)) return error.InputTooLong;
}

pub fn snapshotLen(hash: *const Blake3) usize {
    return stack_offset + @as(usize, hash.cv_stack_len) * cv_bytes;
}

pub fn snapshotInto(hash: *const Blake3, bytes: []u8) usize {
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

    return snapshotLen(hash);
}

pub fn restore(bytes: []const u8) error{InvalidState}!Blake3 {
    if (bytes.len < stack_offset) return error.InvalidState;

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
