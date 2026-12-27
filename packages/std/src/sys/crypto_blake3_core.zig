const std = @import("std");
const builtin = @import("builtin");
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

pub const hash32 = SimdBlake3.hash;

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

pub const SimdBlake3 = struct {
    const lanes = if (builtin.zig_backend != .stage2_llvm) 1 else switch (builtin.cpu.arch) {
        .x86, .x86_64 => if (builtin.cpu.has(.x86, .avx2)) 8 else if (builtin.cpu.has(.x86, .sse4_1)) 4 else 1,
        .aarch64 => if (builtin.cpu.has(.aarch64, .neon)) 8 else 1,
        else => 1,
    };

    const width = lanes * chunk_bytes;
    const max_level = 12;
    const V = @Vector(lanes, u32);
    const Quad = @Vector(4, u32);
    const iv: Cv = Blake3.init(.{}).chunk.cv;
    const start = 1;
    const end = 2;
    const parent = 4;
    const root = 8;

    const msg_schedule: [7][16]u8 = schedule: {
        const permutation = [16]i32{ 2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8 };
        var rows: [7][16]u8 = undefined;
        rows[0] = std.simd.iota(u8, 16);

        for (1..7) |r| rows[r] = @shuffle(u8, rows[r - 1], undefined, permutation);

        break :schedule rows;
    };

    stack: [stack_capacity]Cv = undefined,
    depth: usize = 0,
    chunks: u64 = 0,
    pending: ?Cv = null,
    pending_level: u6 = 0,
    buffer: [chunk_bytes]u8 = undefined,
    used: usize = 0,
    pub fn init() SimdBlake3 {
        return .{};
    }

    inline fn broadcast(comptime T: type, word: u32) T {
        return if (T == u32) word else @splat(word);
    }

    inline fn rotate(comptime T: type, x: T, comptime bits: u32) T {
        if (T == u32 or builtin.cpu.arch.endian() != .little) return std.math.rotr(T, x, bits);

        const Unit = if (bits == 16) u16 else u8;
        const n = lanes * (32 / bits);
        const offsets = if (bits == 16) [2]i32{ 1, -1 } else [4]i32{ 1, 1, 1, -3 };
        const mask = comptime std.simd.iota(i32, n) + std.simd.repeat(n, offsets);

        return @bitCast(@shuffle(Unit, @as(@Vector(n, Unit), @bitCast(x)), undefined, mask));
    }

    inline fn mix(comptime T: type, s: *[16]T, comptime a: usize, comptime b: usize, comptime c: usize, comptime d: usize, x: T, y: T) void {
        s[a] = (s[a] +% x) +% s[b];
        s[d] = rotate(T, s[d] ^ s[a], 16);
        s[c] +%= s[d];
        s[b] = std.math.rotr(T, s[b] ^ s[c], 12);
        s[a] = (s[a] +% y) +% s[b];
        s[d] = rotate(T, s[d] ^ s[a], 8);
        s[c] +%= s[d];
        s[b] = std.math.rotr(T, s[b] ^ s[c], 7);
    }

    fn compress(comptime T: type, cv: [8]T, block: anytype, low: T, high: T, len: u32, flags: u32) [8]T {
        @setEvalBranchQuota(30000);

        const from_batch = @TypeOf(block) == BatchBlock;
        var loaded: [16]T = undefined;
        const words: *const [16]T = if (from_batch) &loaded else block;
        var s: [16]T = undefined;
        s[0..8].* = cv;

        inline for (0..4) |i| s[8 + i] = broadcast(T, iv[i]);

        s[12..16].* = .{ low, high, broadcast(T, len), broadcast(T, flags) };

        inline for (msg_schedule, 0..) |row, round| {
            inline for (0..2) |diagonal| {
                inline for (0..4) |i| {
                    const j = 8 * diagonal + 2 * i;

                    // Round zero uses consecutive words. Consume each transpose in two mixes.
                    if (comptime from_batch and round == 0 and i % 2 == 0)
                        loaded[j..][0..4].* = block.loadGroup(j / 4);

                    const b = 4 + (i + diagonal) % 4;
                    const c = 8 + (i + 2 * diagonal) % 4;
                    const d = 12 + (i + 3 * diagonal) % 4;

                    mix(T, &s, i, b, c, d, words[row[j]], words[row[j + 1]]);
                }
            }
        }

        inline for (0..8) |i| s[i] ^= s[i + 8];

        return s[0..8].*;
    }

    inline fn transpose(rows: [4]Quad) [4]Quad {
        var columns: [4]Quad = undefined;

        inline for (.{ [4]i32{ 0, -1, 1, -2 }, [4]i32{ 2, -3, 3, -4 } }, 0..) |mask, i| {
            const ab = @shuffle(u32, rows[0], rows[1], mask);
            const cd = @shuffle(u32, rows[2], rows[3], mask);
            columns[2 * i] = @shuffle(u32, ab, cd, [4]i32{ 0, 1, -1, -2 });
            columns[2 * i + 1] = @shuffle(u32, ab, cd, [4]i32{ 2, 3, -3, -4 });
        }

        return columns;
    }

    const vector_iv: [8]V = initial: {
        var words: [8]V = undefined;

        for (iv, 0..) |word, i| words[i] = @splat(word);

        break :initial words;
    };
    const BatchBlock = struct {
        data: *const [width]u8,
        index: usize,
        inline fn loadGroup(self: BatchBlock, comptime group: usize) [4]V {
            const offset = self.index * 64 + group * 16;
            var words: [4]V = undefined;

            if (builtin.cpu.arch.endian() == .little) {
                var columns: [4][lanes / 4]Quad = undefined;

                inline for (0..lanes / 4) |half| {
                    var rows: [4]Quad = undefined;

                    inline for (0..4) |i| {
                        const pos = (half * 4 + i) * chunk_bytes + offset;
                        rows[i] = @as(*align(1) const Quad, @ptrCast(self.data[pos..][0..16])).*;
                    }

                    inline for (transpose(rows), 0..) |col, i| columns[i][half] = col;
                }

                inline for (columns, 0..) |col, i| words[i] = @bitCast(col);
            } else {
                inline for (0..4) |i| {
                    inline for (0..lanes) |lane| {
                        const pos = lane * chunk_bytes + offset + i * 4;
                        words[i][lane] = std.mem.readInt(u32, self.data[pos..][0..4], .little);
                    }
                }
            }

            return words;
        }
    };
    inline fn batchBlock(data: *const [width]u8, index: usize, cv: [8]V, low: V, high: V, comptime flags: u32) [8]V {
        const block = BatchBlock{ .data = data, .index = index };

        return @call(.always_inline, compress, .{ V, cv, block, low, high, 64, flags });
    }

    noinline fn batch(data: *const [width]u8, counter: u64) [8]V {
        const counters = @as(@Vector(lanes, u64), @splat(counter)) + std.simd.iota(u64, lanes);
        const low: V = @truncate(counters);
        const high: V = @truncate(counters >> @splat(32));
        var cv = batchBlock(data, 0, vector_iv, low, high, start);

        for (1..15) |i| cv = batchBlock(data, i, cv, low, high, 0);

        return batchBlock(data, 15, cv, low, high, end);
    }

    const even_mask: [lanes]i32 = mask: {
        var mask: [lanes]i32 = undefined;

        for (0..lanes / 2) |k| {
            mask[k] = @intCast(2 * k);
            mask[lanes / 2 + k] = -@as(i32, @intCast(2 * k + 1));
        }

        break :mask mask;
    };

    const odd_mask: [lanes]i32 = mask: {
        var mask: [lanes]i32 = undefined;

        for (0..lanes / 2) |k| {
            mask[k] = @intCast(2 * k + 1);
            mask[lanes / 2 + k] = -@as(i32, @intCast(2 * k + 2));
        }

        break :mask mask;
    };

    noinline fn mergeParent(left: [8]V, right: [8]V) [8]V {
        var words: [16]V = undefined;

        inline for (0..8) |i| {
            words[i] = @shuffle(u32, left[i], right[i], even_mask);
            words[i + 8] = @shuffle(u32, left[i], right[i], odd_mask);
        }

        const zero: V = @splat(0);

        return @call(.always_inline, compress, .{ V, vector_iv, &words, zero, zero, 64, parent });
    }
    fn subtree(data: []const u8, counter: u64) [8]V {
        var gstack: [max_level + 1][8]V = undefined;

        for (0..data.len / width) |i| {
            var cv = batch(data[i * width ..][0..width], counter + i * lanes);
            const level = @ctz(i + 1);

            for (0..level) |j| cv = mergeParent(gstack[j], cv);

            gstack[level] = cv;
        }

        return gstack[@ctz(data.len / width)];
    }
    fn unpack(cv: [8]V) [lanes]Cv {
        const halves: [8][lanes / 4]Quad = @bitCast(cv);
        var result: [lanes]Cv = undefined;

        inline for (0..lanes / 4) |half| {
            inline for (0..2) |g| {
                var rows: [4]Quad = undefined;

                inline for (0..4) |i| rows[i] = halves[4 * g + i][half];

                inline for (transpose(rows), 0..) |col, i| {
                    result[4 * half + i][g * 4 ..][0..4].* = col;
                }
            }
        }

        return result;
    }
    fn chunk(data: []const u8, counter: u64, root_flag: u32) Cv {
        var cv = iv;
        var rest = data;
        var flags: u32 = start;

        while (true) {
            const len = @min(rest.len, 64);
            var padded: [64]u8 = @splat(0);

            if (len < 64) @memcpy(padded[0..len], rest);

            const bytes = if (len == 64) rest[0..64] else &padded;
            rest = rest[len..];

            var words: [16]u32 = undefined;

            inline for (0..16) |i| words[i] = std.mem.readInt(u32, bytes[i * 4 ..][0..4], .little);

            if (rest.len == 0) flags |= end | root_flag;

            cv = compress(u32, cv, &words, @truncate(counter), @truncate(counter >> 32), @intCast(len), flags);

            if (rest.len == 0) return cv;

            flags = 0;
        }
    }
    fn push(self: *SimdBlake3, node: Cv, level: u6) void {
        self.chunks += @as(u64, 1) << level;

        var cv = node;

        for (level..@ctz(self.chunks)) |_| {
            self.depth -= 1;
            cv = compress(u32, iv, &(self.stack[self.depth] ++ cv), 0, 0, 64, parent);
        }

        self.stack[self.depth] = cv;
        self.depth += 1;
    }
    pub fn update(self: *SimdBlake3, data: []const u8) void {
        var rest = data;

        while (rest.len != 0) {
            // Only another byte proves the pending subtree's parent isn't the root.
            if (self.pending) |cv| {
                self.push(cv, self.pending_level);

                self.pending = null;
            }

            if (lanes > 1 and self.used == 0 and rest.len >= width) {
                // Each lane covers 2^level chunks. Only merge aligned, complete groups.
                const level: u6 = if (self.chunks % lanes == 0)
                    @intCast(@min(max_level, @ctz(self.chunks / lanes), std.math.log2_int(usize, rest.len / width)))

                else
                    0;

                const size = @as(usize, width) << @intCast(level);

                const values = unpack(if (level == 0)
                    batch(rest[0..width], self.chunks)
                else
                    subtree(rest[0..size], self.chunks));

                for (values[0 .. lanes - 1]) |cv| self.push(cv, level);

                self.pending = values[lanes - 1];
                self.pending_level = level;
                rest = rest[size..];
            } else if (self.used == 0 and rest.len > chunk_bytes) {
                self.push(chunk(rest[0..chunk_bytes], self.chunks, 0), 0);

                rest = rest[chunk_bytes..];
            } else {
                const take = @min(chunk_bytes - self.used, rest.len);

                @memcpy(self.buffer[self.used..][0..take], rest[0..take]);

                self.used += take;
                rest = rest[take..];

                if (rest.len == 0) return;

                self.push(chunk(&self.buffer, self.chunks, 0), 0);

                self.used = 0;
            }
        }
    }

    pub fn final(self: *const SimdBlake3, out: *[32]u8) void {
        var depth = self.depth;
        var cv = self.pending orelse chunk(self.buffer[0..self.used], self.chunks, if (depth == 0) root else 0);

        while (depth != 0) {
            depth -= 1;
            const flags: u32 = if (depth == 0) parent | root else parent;
            cv = compress(u32, iv, &(self.stack[depth] ++ cv), 0, 0, 64, flags);
        }

        writeCv(out, cv);
    }

    pub fn hash(data: []const u8, out: *[32]u8) void {
        if (data.len <= chunk_bytes) return writeCv(out, chunk(data, 0, root));

        var h = init();

        h.update(data);
        h.final(out);
    }
};

test "BLAKE3 one-shot and unaligned updates agree at block, chunk and batch boundaries" {
    const data = try std.testing.allocator.alloc(u8, 4 * 1024 * 1024 + 4096);

    defer std.testing.allocator.free(data);

    for (data, 0..) |*byte, i| byte.* = @truncate(i * 37 + i / 251);

    for ([_]usize{ 0, 1, 63, 64, 65, 1023, 1024, 1025, 4095, 4096, 4097, 8192, 16384, 16385, 65536, 131072, 524288, data.len }) |len| {
        var expected: [32]u8 = undefined;
        var actual: [32]u8 = undefined;

        Blake3.hash(data[0..len], &expected, .{});
        hash32(data[0..len], &actual);

        try std.testing.expectEqual(expected, actual);

        var h = SimdBlake3.init();
        var pos: usize = 0;

        for ([_]usize{ 1, 62, 966, 9211, 0, 8193, 14335, 32768, 1, data.len }) |size| {
            const next = @min(pos + size, len);

            h.update(data[pos..next]);

            pos = next;
        }

        h.final(&actual);

        try std.testing.expectEqual(expected, actual);

        if (len < data.len) {
            const unaligned = data[1..][0..len];

            Blake3.hash(unaligned, &expected, .{});
            hash32(unaligned, &actual);

            try std.testing.expectEqual(expected, actual);
        }
    }
}
