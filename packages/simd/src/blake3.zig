const std = @import("std");
const config = @import("config.zig");
pub const digest_length: usize = 32;
pub const SimdBlake3 = Blake3(false);
const CV = [8]u32;

const iv: CV = .{
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
};

const start = 1;
const end = 2;
const parent = 4;
const root = 8;
const chunk_len = 1024;

fn Compression(comptime T: type) type {
    return struct {
        inline fn broadcast(x: u32) T {
            return if (T == u32) x else @splat(x);
        }

        inline fn rotate(x: T, comptime n: comptime_int) T {
            if (T == u32) return (x >> n) | (x << (32 - n));

            return (x >> @splat(n)) | (x << @splat(32 - n));
        }

        inline fn g(s: *[16]T, comptime a: usize, comptime b: usize, comptime c: usize, comptime d: usize, x: T, y: T) void {
            s[a] +%= s[b] +% x;
            s[d] = rotate(s[d] ^ s[a], 16);
            s[c] +%= s[d];
            s[b] = rotate(s[b] ^ s[c], 12);
            s[a] +%= s[b] +% y;
            s[d] = rotate(s[d] ^ s[a], 8);
            s[c] +%= s[d];
            s[b] = rotate(s[b] ^ s[c], 7);
        }

        fn compress(cv: [8]T, block: [16]T, low: T, high: T, len: u32, flags: u32) [8]T {
            @setEvalBranchQuota(10000);

            var s: [16]T = undefined;
            s[0..8].* = cv;

            inline for (0..4) |i| s[8 + i] = broadcast(iv[i]);

            s[12] = low;
            s[13] = high;
            s[14] = broadcast(len);
            s[15] = broadcast(flags);
            const permutation = [16]u8{ 2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8 };
            var m = block;

            inline for (0..7) |round| {
                g(&s, 0, 4, 8, 12, m[0], m[1]);
                g(&s, 1, 5, 9, 13, m[2], m[3]);
                g(&s, 2, 6, 10, 14, m[4], m[5]);
                g(&s, 3, 7, 11, 15, m[6], m[7]);
                g(&s, 0, 5, 10, 15, m[8], m[9]);
                g(&s, 1, 6, 11, 12, m[10], m[11]);
                g(&s, 2, 7, 8, 13, m[12], m[13]);
                g(&s, 3, 4, 9, 14, m[14], m[15]);

                if (round != 6) {
                    const prev = m;

                    inline for (permutation, 0..) |from, i| m[i] = prev[from];
                }
            }

            inline for (0..8) |i| s[i] ^= s[i + 8];

            return s[0..8].*;
        }
    };
}

const Output = struct {
    cv: CV,
    block: [16]u32,
    counter: u64,
    len: u32,
    flags: u32,
    fn value(self: *const Output) CV {
        return Compression(u32).compress(self.cv, self.block, @truncate(self.counter), @truncate(self.counter >> 32), self.len, self.flags);
    }
    fn pair(left: CV, right: CV) Output {
        return .{ .cv = iv, .block = left ++ right, .counter = 0, .len = 64, .flags = parent };
    }
};

fn chunkOutput(data: []const u8, counter: u64) Output {
    var cv = iv;
    var offset: usize = 0;

    while (true) : (offset += 64) {
        const len = @min(data.len - offset, 64);
        const last = offset + len == data.len;
        var bytes: [64]u8 = @splat(0);

        @memcpy(bytes[0..len], data[offset..][0..len]);

        var block: [16]u32 = undefined;

        inline for (0..16) |i| block[i] = std.mem.readInt(u32, bytes[i * 4 ..][0..4], .little);

        const flags: u32 = if (offset == 0) start else 0;

        const out = Output{
            .cv = cv,
            .block = block,
            .counter = counter,
            .len = @intCast(len),
            .flags = flags | @as(u32, if (last) end else 0),
        };

        if (last) return out;

        cv = out.value();
    }
}

fn batch(comptime lanes: usize, data: []const u8, counter: u64) [lanes]CV {
    const V = @Vector(lanes, u32);
    var cv: [8]V = undefined;

    inline for (iv, 0..) |word, i| cv[i] = @splat(word);

    var low: V = undefined;
    var high: V = undefined;

    inline for (0..lanes) |lane| {
        low[lane] = @truncate(counter + lane);
        high[lane] = @truncate((counter + lane) >> 32);
    }

    for (0..16) |block_index| {
        var words: [16]V = undefined;

        inline for (0..16) |i| {
            inline for (0..lanes) |lane| {
                const offset = lane * chunk_len + block_index * 64 + i * 4;
                words[i][lane] = std.mem.readInt(u32, data[offset..][0..4], .little);
            }
        }

        const flags: u32 = if (block_index == 0) start else if (block_index == 15) end else 0;

        cv = Compression(V).compress(cv, words, low, high, 64, flags);
    }

    var result: [lanes]CV = undefined;

    inline for (0..lanes) |lane| {
        inline for (0..8) |i| result[lane][i] = cv[i][lane];
    }

    return result;
}

pub fn Blake3(comptime force_scalar: bool) type {
    return struct {
        const Self = @This();
        const lanes = config.blake3_lanes;
        pub const digest_length: usize = 32;
        pub const Options = struct {};
        stack: [54]CV = undefined,
        depth: usize = 0,
        chunks: u64 = 0,
        buffer: [chunk_len]u8 = undefined,
        used: usize = 0,
        pending: ?CV = null,
        pub fn init(_: Options) Self {
            return .{};
        }
        fn push(self: *Self, value: CV) void {
            var cv = value;
            self.chunks += 1;

            var total = self.chunks;

            while (total & 1 == 0) : (total >>= 1) {
                self.depth -= 1;
                cv = Output.pair(self.stack[self.depth], cv).value();
            }

            self.stack[self.depth] = cv;
            self.depth += 1;
        }
        pub fn update(self: *Self, data: []const u8) void {
            if (data.len == 0) return;

            if (self.pending) |cv| {
                self.push(cv);

                self.pending = null;
            }

            var rest = data;

            if (self.used != 0) {
                const take = @min(chunk_len - self.used, rest.len);

                @memcpy(self.buffer[self.used..][0..take], rest[0..take]);

                self.used += take;
                rest = rest[take..];

                if (rest.len == 0) return;

                self.push(chunkOutput(&self.buffer, self.chunks).value());

                self.used = 0;
            }

            if (comptime config.simdEnabled(force_scalar) and lanes > 1) {
                while (rest.len >= lanes * chunk_len) {
                    const values = batch(lanes, rest, self.chunks);

                    rest = rest[lanes * chunk_len ..];

                    for (values[0 .. lanes - 1]) |cv| self.push(cv);

                    // Keep the last leaf separate until we know whether its parent is the root.
                    if (rest.len == 0) {
                        self.pending = values[lanes - 1];

                        return;
                    }

                    self.push(values[lanes - 1]);
                }
            }

            while (rest.len > chunk_len) {
                self.push(chunkOutput(rest[0..chunk_len], self.chunks).value());

                rest = rest[chunk_len..];
            }

            @memcpy(self.buffer[0..rest.len], rest);

            self.used = rest.len;
        }
        pub fn final(self: *const Self, out: *[Self.digest_length]u8) void {
            var depth = self.depth;

            var output = if (self.pending) |cv| blk: {
                depth -= 1;

                break :blk Output.pair(self.stack[depth], cv);
            } else chunkOutput(self.buffer[0..self.used], self.chunks);

            while (depth != 0) {
                depth -= 1;
                output = Output.pair(self.stack[depth], output.value());
            }

            output.flags |= root;

            inline for (output.value(), 0..) |word, i| std.mem.writeInt(u32, out[i * 4 ..][0..4], word, .little);
        }
        pub fn hash(data: []const u8, out: *[Self.digest_length]u8) void {
            var state = init(.{});

            state.update(data);
            state.final(out);
        }
    };
}
