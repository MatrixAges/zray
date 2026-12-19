const std = @import("std");
const config = @import("config.zig");
const Allocator = std.mem.Allocator;
pub const ARRAY_MAX_CARDINALITY: usize = 4096;
pub const BITMAP_WORDS: usize = 1024;
pub const RUN_MAX_COUNT: usize = 2048;

pub const Run = struct {
    start: u16,
    length: u16,
    pub inline fn end32(self: Run) u32 {
        return @as(u32, self.start) + @as(u32, self.length);
    }
    pub inline fn card32(self: Run) u32 {
        return @as(u32, self.length) + 1;
    }
};

pub const ContainerKind = enum {
    array,
    bitset,
    run,
};

pub const Stats = struct {
    array_containers: usize,
    bitmap_containers: usize,
    run_containers: usize,
    cardinality: u64,
    bytes_used: usize,
};

pub const Entry = struct {
    key: u16,
    chunk: Container,
};

pub const DenseBitSet = Dense(false);
pub const SimdBitSet = BitSet(false);

const BinOp = enum {
    bit_or,
    bit_and,
    bit_andnot,
    bit_xor,
};

inline fn bitMask(bit: usize) u64 {
    return @as(u64, 1) << @truncate(bit);
}

fn Words(comptime force_scalar: bool) type {
    return struct {
        const enabled = config.simdEnabled(force_scalar);
        const u64_lanes: comptime_int = config.vector_bytes / 8;
        const u8_lanes: comptime_int = config.vector_bytes;
        const VecU64 = @Vector(u64_lanes, u64);
        const VecU8 = @Vector(u8_lanes, u8);
        const VecU16 = @Vector(u8_lanes, u16);
        const VecU32 = @Vector(u8_lanes, u32);
        const Vec8u16 = @Vector(8, u16);

        inline fn combine(comptime op: BinOp, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
            return switch (op) {
                .bit_or => a | b,
                .bit_and => a & b,
                .bit_andnot => a & ~b,
                .bit_xor => a ^ b,
            };
        }
        fn apply(comptime op: BinOp, dst: []u64, src: []const u64) void {
            const len = @min(dst.len, src.len);
            var i: usize = 0;

            if (enabled) {
                const step4 = 4 * u64_lanes;

                while (i + step4 <= len) : (i += step4) {
                    inline for (0..4) |k| {
                        const off = i + k * u64_lanes;
                        const a: VecU64 = dst[off..][0..u64_lanes].*;
                        const b: VecU64 = src[off..][0..u64_lanes].*;
                        dst[off..][0..u64_lanes].* = combine(op, a, b);
                    }
                }

                while (i + u64_lanes <= len) : (i += u64_lanes) {
                    const a: VecU64 = dst[i..][0..u64_lanes].*;
                    const b: VecU64 = src[i..][0..u64_lanes].*;
                    dst[i..][0..u64_lanes].* = combine(op, a, b);
                }
            }

            while (i < len) : (i += 1) {
                dst[i] = combine(op, dst[i], src[i]);
            }

            if (op == .bit_and) @memset(dst[len..], 0);
        }
        fn equal(a: []const u64, b: []const u64) bool {
            const len = @min(a.len, b.len);
            var i: usize = 0;

            if (enabled) {
                while (i + u64_lanes <= len) : (i += u64_lanes) {
                    const x: VecU64 = a[i..][0..u64_lanes].*;
                    const y: VecU64 = b[i..][0..u64_lanes].*;

                    if (@reduce(.Or, x != y)) return false;
                }
            }

            while (i < len) : (i += 1) {
                if (a[i] != b[i]) return false;
            }

            for (a[len..]) |x| {
                if (x != 0) return false;
            }

            for (b[len..]) |x| {
                if (x != 0) return false;
            }

            return true;
        }
        fn popCountWords(words: []const u64) usize {
            var total: usize = 0;
            var i: usize = 0;

            if (enabled) {
                const block_words: usize = 32;
                const steps_per_block = block_words / u64_lanes;

                // Flush u16 lanes every 256 blocks (max 128 per block -> 32768 < 65535).
                while (i + block_words <= words.len) {
                    var total_u16: VecU16 = @splat(0);
                    var blocks: usize = 0;

                    while (blocks < 256 and i + block_words <= words.len) : ({
                        blocks += 1;
                        i += block_words;
                    }) {
                        var acc: VecU8 = @splat(0);

                        inline for (0..steps_per_block) |s| {
                            const v: VecU64 = words[i + s * u64_lanes ..][0..u64_lanes].*;
                            acc += @popCount(@as(VecU8, @bitCast(v)));
                        }

                        total_u16 += @as(VecU16, acc);
                    }

                    total += @reduce(.Add, @as(VecU32, total_u16));
                }

                if (i + u64_lanes <= words.len) {
                    var acc: VecU8 = @splat(0);

                    while (i + u64_lanes <= words.len) : (i += u64_lanes) {
                        const v: VecU64 = words[i..][0..u64_lanes].*;
                        acc += @popCount(@as(VecU8, @bitCast(v)));
                    }

                    total += @reduce(.Add, @as(VecU16, acc));
                }
            }

            for (words[i..]) |word| total += @popCount(word);

            return total;
        }
        fn binOpAndCount(
            comptime op: BinOp,
            dst: ?*align(64) [BITMAP_WORDS]u64,
            a: *const align(64) [BITMAP_WORDS]u64,
            b: *const align(64) [BITMAP_WORDS]u64,
        ) u32 {
            if (!enabled) {
                var total: u32 = 0;

                for (0..BITMAP_WORDS) |idx| {
                    const vr = combine(op, a[idx], b[idx]);

                    if (dst) |d| d[idx] = vr;

                    total += @popCount(vr);
                }

                return total;
            }

            var total_u16: VecU16 = @splat(0);
            var i: usize = 0;
            const steps_per_block = 32 / u64_lanes;

            while (i < BITMAP_WORDS) : (i += 32) {
                var acc: VecU8 = @splat(0);

                inline for (0..steps_per_block) |s| {
                    const idx = i + s * u64_lanes;
                    const va: VecU64 = a[idx..][0..u64_lanes].*;
                    const vb: VecU64 = b[idx..][0..u64_lanes].*;
                    const vr = combine(op, va, vb);

                    if (dst) |d| {
                        d[idx..][0..u64_lanes].* = vr;
                    }

                    acc += @popCount(@as(VecU8, @bitCast(vr)));
                }

                total_u16 += @as(VecU16, acc);
            }

            return @reduce(.Add, @as(VecU32, total_u16));
        }
        fn countRuns(words: *const align(64) [BITMAP_WORDS]u64) u32 {
            if (!enabled) {
                var runs: u32 = 0;
                var prev_msb: u64 = 0;

                for (words) |w| {
                    const transitions = w & ~((w << 1) | prev_msb);

                    runs += @popCount(transitions);
                    prev_msb = w >> 63;
                }

                return runs;
            }

            const carry_mask: [u64_lanes]i32 = comptime blk: {
                var m: [u64_lanes]i32 = undefined;
                m[0] = -@as(i32, u64_lanes);

                for (1..u64_lanes) |k| {
                    m[k] = @intCast(k - 1);
                }

                break :blk m;
            };

            const shift_one: VecU64 = @splat(1);
            const shift_msb: VecU64 = @splat(63);
            var prev_v: VecU64 = @splat(0);
            var total_u16: VecU16 = @splat(0);
            var i: usize = 0;
            const steps_per_block = 32 / u64_lanes;

            while (i < BITMAP_WORDS) : (i += 32) {
                var acc: VecU8 = @splat(0);

                inline for (0..steps_per_block) |s| {
                    const idx = i + s * u64_lanes;
                    const v: VecU64 = words[idx..][0..u64_lanes].*;
                    const carry = @shuffle(u64, v, prev_v, carry_mask) >> shift_msb;
                    const transitions = v & ~((v << shift_one) | carry);
                    prev_v = v;
                    acc += @popCount(@as(VecU8, @bitCast(transitions)));
                }

                total_u16 += @as(VecU16, acc);
            }

            return @reduce(.Add, @as(VecU32, total_u16));
        }
        fn arrayAndCardinality(a: []const u16, b: []const u16) u64 {
            const short = if (a.len <= b.len) a else b;
            const long = if (a.len <= b.len) b else a;

            if (short.len == 0) return 0;

            var hits: u64 = 0;

            if (long.len >= short.len * 64) {
                var pos: usize = 0;

                for (short) |v| {
                    const res = gallopFindU16(long, pos, v);

                    pos = res.pos;

                    if (res.found) {
                        hits += 1;
                        pos += 1;
                    }

                    if (pos >= long.len) break;
                }

                return hits;
            }

            var i: usize = 0;
            var j: usize = 0;

            if (enabled) {
                while (i + 8 <= short.len and j < long.len) {
                    if (short[i + 7] < long[j]) {
                        i += 8;

                        continue;
                    }

                    if (j + 8 <= long.len and long[j + 7] < short[i]) {
                        j += 8;

                        continue;
                    }

                    const va: Vec8u16 = short[i..][0..8].*;
                    const bj = long[j];

                    if (@reduce(.Or, va == @as(Vec8u16, @splat(bj)))) {
                        hits += 1;
                    }

                    j += 1;
                }
            }

            while (i < short.len and j < long.len) {
                if (short[i] == long[j]) {
                    hits += 1;
                    i += 1;
                    j += 1;
                } else if (short[i] < long[j]) {
                    i += 1;
                } else {
                    j += 1;
                }
            }

            return hits;
        }
        fn arrayIntersectArray(allocator: Allocator, a: []const u16, b: []const u16) Allocator.Error!?Container {
            const short = if (a.len <= b.len) a else b;
            const long = if (a.len <= b.len) b else a;

            if (short.len == 0) return null;

            var list: std.ArrayList(u16) = .empty;

            errdefer list.deinit(allocator);

            if (long.len >= short.len * 64) {
                var pos: usize = 0;

                for (short) |v| {
                    const res = gallopFindU16(long, pos, v);

                    pos = res.pos;

                    if (res.found) {
                        try list.append(allocator, v);

                        pos += 1;
                    }

                    if (pos >= long.len) break;
                }
            } else {
                var i: usize = 0;
                var j: usize = 0;

                if (enabled) {
                    while (i + 8 <= short.len and j < long.len) {
                        if (short[i + 7] < long[j]) {
                            i += 8;

                            continue;
                        }

                        if (j + 8 <= long.len and long[j + 7] < short[i]) {
                            j += 8;

                            continue;
                        }

                        const va: Vec8u16 = short[i..][0..8].*;
                        const bj = long[j];

                        if (@reduce(.Or, va == @as(Vec8u16, @splat(bj)))) {
                            try list.append(allocator, bj);
                        }

                        j += 1;
                    }
                }

                while (i < short.len and j < long.len) {
                    if (short[i] == long[j]) {
                        try list.append(allocator, short[i]);

                        i += 1;
                        j += 1;
                    } else if (short[i] < long[j]) {
                        i += 1;
                    } else {
                        j += 1;
                    }
                }
            }

            if (list.items.len == 0) {
                list.deinit(allocator);

                return null;
            }

            return .{ .array = .{ .items = list } };
        }
    };
}

pub fn Dense(comptime force_scalar: bool) type {
    return struct {
        const Self = @This();
        const W = Words(force_scalar);

        words: []u64 = &.{},
        pub fn init() Self {
            return .{};
        }
        pub fn initZero(allocator: Allocator, bit_capacity: usize) !Self {
            var result = init();

            try result.ensureBits(allocator, bit_capacity);

            return result;
        }
        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.words);

            self.* = .{};
        }
        pub fn ensureBits(self: *Self, allocator: Allocator, bit_capacity: usize) !void {
            try self.ensureWords(allocator, bit_capacity / 64 + @intFromBool(bit_capacity % 64 != 0));
        }
        fn ensureWords(self: *Self, allocator: Allocator, len: usize) !void {
            const old = self.words.len;

            if (old >= len) return;

            self.words = try allocator.realloc(self.words, len);

            @memset(self.words[old..], 0);
        }
        pub fn set(self: *Self, allocator: Allocator, bit: usize) !void {
            try self.ensureWords(allocator, bit / 64 + 1);

            self.words[bit / 64] |= bitMask(bit);
        }

        pub fn unset(self: *Self, bit: usize) void {
            if (bit / 64 < self.words.len) self.words[bit / 64] &= ~bitMask(bit);
        }

        pub fn isSet(self: *const Self, bit: usize) bool {
            return bit / 64 < self.words.len and self.words[bit / 64] & bitMask(bit) != 0;
        }

        pub fn setAssumeCapacity(self: *Self, bit: usize) void {
            std.debug.assert(bit < self.words.len * 64);

            self.words[bit >> 6] |= @as(u64, 1) << @intCast(bit & 63);
        }

        pub fn clear(self: *Self) void {
            @memset(self.words, 0);
        }
        pub fn count(self: *const Self) usize {
            return W.popCountWords(self.words);
        }

        pub fn isEmpty(self: *const Self) bool {
            return W.equal(self.words, &.{});
        }
        pub fn equals(self: *const Self, other: *const Self) bool {
            return W.equal(self.words, other.words);
        }
        pub fn unionWith(self: *Self, allocator: Allocator, other: *const Self) !void {
            try self.ensureWords(allocator, other.words.len);

            W.apply(.bit_or, self.words, other.words);
        }
        pub fn intersectWith(self: *Self, other: *const Self) void {
            W.apply(.bit_and, self.words, other.words);
        }
        pub fn differenceWith(self: *Self, other: *const Self) void {
            W.apply(.bit_andnot, self.words, other.words);
        }
    };
}

// ============================================================================
// Container Representations
// ============================================================================

const AlignedWords = struct {
    data: [BITMAP_WORDS]u64 align(64),
};

const ArrayContainer = struct {
    items: std.ArrayList(u16) = .empty,
    fn deinit(self: *ArrayContainer, allocator: Allocator) void {
        self.items.deinit(allocator);
    }
    fn clone(self: *const ArrayContainer, allocator: Allocator) Allocator.Error!ArrayContainer {
        return .{ .items = try self.items.clone(allocator) };
    }

    fn contains(self: *const ArrayContainer, val: u16) bool {
        return binarySearchU16(self.items.items, val) != null;
    }

    fn rank(self: *const ArrayContainer, val: u16) u32 {
        return @intCast(upperBoundU16(self.items.items, val));
    }

    fn select(self: *const ArrayContainer, idx: u32) u16 {
        return self.items.items[idx];
    }
};

const BitmapContainer = struct {
    words: *align(64) [BITMAP_WORDS]u64,
    card: u32,
    fn allocZero(allocator: Allocator) Allocator.Error!BitmapContainer {
        const block = try allocator.create(AlignedWords);

        @memset(&block.data, 0);

        return .{
            .words = &block.data,
            .card = 0,
        };
    }
    fn allocUninit(allocator: Allocator) Allocator.Error!BitmapContainer {
        const block = try allocator.create(AlignedWords);

        return .{
            .words = &block.data,
            .card = 0,
        };
    }
    fn deinit(self: *BitmapContainer, allocator: Allocator) void {
        const block: *AlignedWords = @fieldParentPtr("data", self.words);

        allocator.destroy(block);
    }
    fn clone(self: *const BitmapContainer, allocator: Allocator) Allocator.Error!BitmapContainer {
        const out = try allocUninit(allocator);

        @memcpy(out.words, self.words);

        return .{
            .words = out.words,
            .card = self.card,
        };
    }

    inline fn contains(self: *const BitmapContainer, val: u16) bool {
        const w = val >> 6;

        return (self.words[w] & bitMask(val)) != 0;
    }

    inline fn addBit(self: *BitmapContainer, val: u16) void {
        const w = val >> 6;
        const bit = bitMask(val);
        const old = self.words[w];
        self.words[w] = old | bit;
        self.card += @intFromBool((old & bit) == 0);
    }

    inline fn removeBit(self: *BitmapContainer, val: u16) void {
        const w = val >> 6;
        const bit = bitMask(val);
        const old = self.words[w];
        self.words[w] = old & ~bit;
        self.card -= @intFromBool((old & bit) != 0);
    }

    inline fn toggleBit(self: *BitmapContainer, val: u16) void {
        const w = val >> 6;
        const bit = bitMask(val);
        const old = self.words[w];

        self.words[w] = old ^ bit;

        if ((old & bit) != 0) {
            self.card -= 1;
        } else {
            self.card += 1;
        }
    }

    fn setRange(self: *BitmapContainer, min16: u16, max16: u16) void {
        if (min16 == 0 and max16 == 65535) {
            @memset(self.words, ~@as(u64, 0));

            self.card = 65536;

            return;
        }

        const w0: usize = min16 >> 6;
        const w1: usize = max16 >> 6;
        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));
        const before = popcountWordsSlice(self.words[w0 .. w1 + 1]);

        if (w0 == w1) {
            self.words[w0] |= (first_mask & last_mask);
        } else {
            self.words[w0] |= first_mask;

            @memset(self.words[w0 + 1 .. w1], ~@as(u64, 0));

            self.words[w1] |= last_mask;
        }

        const after = popcountWordsSlice(self.words[w0 .. w1 + 1]);

        self.card = self.card - before + after;
    }

    fn clearRange(self: *BitmapContainer, min16: u16, max16: u16) void {
        if (min16 == 0 and max16 == 65535) {
            @memset(self.words, 0);

            self.card = 0;

            return;
        }

        const w0: usize = min16 >> 6;
        const w1: usize = max16 >> 6;
        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));
        const before = popcountWordsSlice(self.words[w0 .. w1 + 1]);

        if (w0 == w1) {
            self.words[w0] &= ~(first_mask & last_mask);
        } else {
            self.words[w0] &= ~first_mask;

            @memset(self.words[w0 + 1 .. w1], 0);

            self.words[w1] &= ~last_mask;
        }

        const after = popcountWordsSlice(self.words[w0 .. w1 + 1]);

        self.card = self.card - before + after;
    }
    /// Caller must recompute `self.card` after toggling all desired ranges.
    fn toggleRange(self: *BitmapContainer, min16: u16, max16: u16) void {
        const w0: usize = min16 >> 6;
        const w1: usize = max16 >> 6;
        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));

        if (w0 == w1) {
            self.words[w0] ^= (first_mask & last_mask);
        } else {
            self.words[w0] ^= first_mask;

            for (self.words[w0 + 1 .. w1]) |*w| {
                w.* = ~w.*;
            }

            self.words[w1] ^= last_mask;
        }
    }

    fn rank(self: *const BitmapContainer, val: u16) u32 {
        const w: usize = val >> 6;
        var total = popcountWordsSlice(self.words[0..w]);
        const end_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (val & 63));
        total += @popCount(self.words[w] & end_mask);

        return total;
    }
    fn select(self: *const BitmapContainer, idx: u32) u16 {
        var rem = idx;

        for (self.words, 0..) |w, wi| {
            const p: u32 = @popCount(w);

            if (rem < p) return selectInWord(wi, w, rem);

            rem -= p;
        }

        unreachable;
    }
};

const RunContainer = struct {
    runs: std.ArrayList(Run) = .empty,
    fn deinit(self: *RunContainer, allocator: Allocator) void {
        self.runs.deinit(allocator);
    }
    fn clone(self: *const RunContainer, allocator: Allocator) Allocator.Error!RunContainer {
        return .{ .runs = try self.runs.clone(allocator) };
    }
    fn cardinality(self: *const RunContainer) u32 {
        var total: u32 = 0;

        for (self.runs.items) |r| {
            total += r.card32();
        }

        return total;
    }

    fn contains(self: *const RunContainer, val: u16) bool {
        const pos = upperBoundRunStart(self.runs.items, val);

        if (pos == 0) return false;

        return @as(u32, val) <= self.runs.items[pos - 1].end32();
    }
    fn rank(self: *const RunContainer, val: u16) u32 {
        const v32: u32 = val;
        var total: u32 = 0;

        for (self.runs.items) |r| {
            if (r.start > v32) break;

            const e = r.end32();

            if (e <= v32) {
                total += r.card32();
            } else {
                total += v32 - @as(u32, r.start) + 1;

                break;
            }
        }

        return total;
    }
    fn select(self: *const RunContainer, idx: u32) u16 {
        var rem = idx;

        for (self.runs.items) |r| {
            const c = r.card32();

            if (rem < c) return @intCast(@as(u32, r.start) + rem);

            rem -= c;
        }

        unreachable;
    }
};

const Container = union(ContainerKind) {
    array: ArrayContainer,
    bitset: BitmapContainer,
    run: RunContainer,
    fn deinit(self: *Container, allocator: Allocator) void {
        switch (self.*) {
            .array => |*a| a.deinit(allocator),
            .bitset => |*b| b.deinit(allocator),
            .run => |*r| r.deinit(allocator),
        }
    }
    fn clone(self: *const Container, allocator: Allocator) Allocator.Error!Container {
        return switch (self.*) {
            .array => |*a| .{ .array = try a.clone(allocator) },
            .bitset => |*b| .{ .bitset = try b.clone(allocator) },
            .run => |*r| .{ .run = try r.clone(allocator) },
        };
    }
    fn cardinality(self: *const Container) u32 {
        return switch (self.*) {
            .array => |*a| @intCast(a.items.items.len),
            .bitset => |*b| b.card,
            .run => |*r| r.cardinality(),
        };
    }
    fn contains(self: *const Container, val: u16) bool {
        return switch (self.*) {
            .array => |*a| a.contains(val),
            .bitset => |*b| b.contains(val),
            .run => |*r| r.contains(val),
        };
    }
    fn rank(self: *const Container, val: u16) u32 {
        return switch (self.*) {
            .array => |*a| a.rank(val),
            .bitset => |*b| b.rank(val),
            .run => |*r| r.rank(val),
        };
    }
    fn select(self: *const Container, idx: u32) u16 {
        return switch (self.*) {
            .array => |*a| a.select(idx),
            .bitset => |*b| b.select(idx),
            .run => |*r| r.select(idx),
        };
    }
    fn byteSize(self: *const Container) usize {
        return switch (self.*) {
            .array => |*a| 2 + a.items.items.len * 2,
            .bitset => BITMAP_WORDS * 8,
            .run => |*r| 2 + r.runs.items.len * 4,
        };
    }
};

// ============================================================================
// Binary Search & Scalar Helpers
// ============================================================================

fn popcountWordsSlice(words: []const u64) u32 {
    var total: u32 = 0;

    for (words) |w| {
        total += @popCount(w);
    }

    return total;
}

fn countRunsInArray(items: []const u16) u32 {
    if (items.len == 0) return 0;

    var runs: u32 = 1;
    var prev: u32 = items[0];

    for (items[1..]) |v| {
        const v32: u32 = v;

        runs += @intFromBool(v32 != prev + 1);
        prev = v32;
    }

    return runs;
}

inline fn selectInWord(word_idx: usize, word: u64, rem: u32) u16 {
    var x = word;
    var k = rem;

    while (k > 0) : (k -= 1) {
        x &= x - 1;
    }

    return @intCast((word_idx << 6) | @ctz(x));
}

fn lowerBoundEntry(entries: []const Entry, key: u16) usize {
    var lo: usize = 0;
    var hi = entries.len;

    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;

        if (entries[mid].key < key) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

fn binarySearchEntry(entries: []const Entry, key: u16) ?usize {
    const idx = lowerBoundEntry(entries, key);

    if (idx < entries.len and entries[idx].key == key) return idx;

    return null;
}

fn lowerBoundU16(items: []const u16, target: u16) usize {
    var lo: usize = 0;
    var hi = items.len;

    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;

        if (items[mid] < target) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

fn upperBoundU16(items: []const u16, target: u16) usize {
    var lo: usize = 0;
    var hi = items.len;

    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;

        if (items[mid] <= target) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

fn binarySearchU16(items: []const u16, target: u16) ?usize {
    const idx = lowerBoundU16(items, target);

    if (idx < items.len and items[idx] == target) return idx;

    return null;
}

fn upperBoundRunStart(runs: []const Run, target: u16) usize {
    var lo: usize = 0;
    var hi = runs.len;

    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;

        if (runs[mid].start <= target) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

fn gallopFindU16(items: []const u16, start: usize, target: u16) struct { pos: usize, found: bool } {
    var lo = start;

    if (lo >= items.len) return .{ .pos = items.len, .found = false };

    if (items[lo] >= target) {
        return .{ .pos = lo, .found = items[lo] == target };
    }

    var step: usize = 1;

    while (lo + step < items.len and items[lo + step] < target) {
        lo += step;
        step <<= 1;
    }

    var hi = @min(lo + step + 1, items.len);

    lo += 1;

    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;

        if (items[mid] < target) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return .{ .pos = lo, .found = lo < items.len and items[lo] == target };
}

// ============================================================================
// Container Conversions
// ============================================================================

fn arrayToBitmap(allocator: Allocator, arr: *const ArrayContainer) Allocator.Error!BitmapContainer {
    var bmp = try BitmapContainer.allocZero(allocator);

    for (arr.items.items) |v| {
        const w = v >> 6;
        bmp.words[w] |= bitMask(v);
    }

    bmp.card = @intCast(arr.items.items.len);

    return bmp;
}

fn bitmapToArray(allocator: Allocator, bmp: *const BitmapContainer) Allocator.Error!ArrayContainer {
    var list = try std.ArrayList(u16).initCapacity(allocator, bmp.card);

    errdefer list.deinit(allocator);

    for (bmp.words, 0..) |w, wi| {
        var word = w;
        const base: u16 = @intCast(wi << 6);

        while (word != 0) {
            const bit: u16 = @intCast(@ctz(word));

            list.appendAssumeCapacity(base | bit);

            word &= word - 1;
        }
    }

    return .{ .items = list };
}

fn arrayToRun(allocator: Allocator, arr: *const ArrayContainer) Allocator.Error!RunContainer {
    const items = arr.items.items;
    const num_runs = countRunsInArray(items);
    var runs = try std.ArrayList(Run).initCapacity(allocator, num_runs);

    errdefer runs.deinit(allocator);

    if (items.len > 0) {
        var start: u16 = items[0];
        var prev: u32 = start;

        for (items[1..]) |v| {
            const v32: u32 = v;

            if (v32 == prev + 1) {
                prev = v32;
            } else {
                runs.appendAssumeCapacity(.{ .start = start, .length = @intCast(prev - start) });

                start = v;
                prev = v32;
            }
        }

        runs.appendAssumeCapacity(.{ .start = start, .length = @intCast(prev - start) });
    }

    return .{ .runs = runs };
}

fn bitmapToRun(allocator: Allocator, bmp: *const BitmapContainer, num_runs: u32) Allocator.Error!RunContainer {
    var runs = try std.ArrayList(Run).initCapacity(allocator, num_runs);

    errdefer runs.deinit(allocator);

    var in_run = false;
    var run_start: u16 = 0;

    for (bmp.words, 0..) |word_val, wi| {
        const w_base: u32 = @intCast(wi << 6);

        if (word_val == 0) {
            if (in_run) {
                runs.appendAssumeCapacity(.{
                    .start = run_start,
                    .length = @intCast(w_base - 1 - run_start),
                });

                in_run = false;
            }

            continue;
        }

        if (word_val == ~@as(u64, 0)) {
            if (!in_run) {
                in_run = true;
                run_start = @intCast(w_base);
            }

            continue;
        }

        var w = word_val;
        var bit: u32 = 0;

        if (in_run) {
            const ones: u32 = @ctz(~w);

            if (ones == 0) {
                runs.appendAssumeCapacity(.{
                    .start = run_start,
                    .length = @intCast(w_base - 1 - run_start),
                });

                in_run = false;
            } else {
                const end = w_base + ones - 1;

                runs.appendAssumeCapacity(.{
                    .start = run_start,
                    .length = @intCast(end - run_start),
                });

                in_run = false;

                w >>= @intCast(ones);
                bit += ones;
            }
        }

        while (w != 0) {
            const zeros: u32 = @ctz(w);
            w >>= @intCast(zeros);
            bit += zeros;

            const ones: u32 = @ctz(~w);

            if (bit + ones == 64) {
                in_run = true;
                run_start = @intCast(w_base + bit);

                break;
            }

            runs.appendAssumeCapacity(.{
                .start = @intCast(w_base + bit),
                .length = @intCast(ones - 1),
            });

            w >>= @intCast(ones);
            bit += ones;
        }
    }

    if (in_run) {
        runs.appendAssumeCapacity(.{
            .start = run_start,
            .length = @intCast(65535 - run_start),
        });
    }

    return .{ .runs = runs };
}

fn runToArray(allocator: Allocator, run: *const RunContainer, card: u32) Allocator.Error!ArrayContainer {
    var list = try std.ArrayList(u16).initCapacity(allocator, card);

    errdefer list.deinit(allocator);

    for (run.runs.items) |r| {
        var v: u32 = r.start;
        const end = r.end32();

        while (v <= end) : (v += 1) {
            list.appendAssumeCapacity(@intCast(v));
        }
    }

    return .{ .items = list };
}

fn runToBitmap(allocator: Allocator, run: *const RunContainer) Allocator.Error!BitmapContainer {
    var bmp = try BitmapContainer.allocZero(allocator);

    for (run.runs.items) |r| {
        bmp.setRange(r.start, @intCast(r.end32()));
    }

    return bmp;
}

fn runToNonRun(allocator: Allocator, run: *const RunContainer, card: u32) Allocator.Error!Container {
    if (card <= ARRAY_MAX_CARDINALITY) {
        return .{ .array = try runToArray(allocator, run, card) };
    }

    return .{ .bitset = try runToBitmap(allocator, run) };
}

fn normalizeBitmap(allocator: Allocator, bmp: *BitmapContainer) Allocator.Error!?Container {
    if (bmp.card == 0) {
        bmp.deinit(allocator);

        return null;
    }

    if (bmp.card <= ARRAY_MAX_CARDINALITY) {
        const arr = try bitmapToArray(allocator, bmp);

        bmp.deinit(allocator);

        return .{ .array = arr };
    }

    return .{ .bitset = bmp.* };
}

fn normalizeRun(allocator: Allocator, run: *RunContainer) Allocator.Error!?Container {
    if (run.runs.items.len == 0) {
        run.deinit(allocator);

        return null;
    }

    if (run.runs.items.len > RUN_MAX_COUNT) {
        const card = run.cardinality();
        const converted = try runToNonRun(allocator, run, card);

        run.deinit(allocator);

        return converted;
    }

    return .{ .run = run.* };
}

// ============================================================================
// Single-Container Mutations
// ============================================================================

fn createContainerFromValue(allocator: Allocator, val: u16) Allocator.Error!Container {
    var list: std.ArrayList(u16) = .empty;

    errdefer list.deinit(allocator);

    try list.append(allocator, val);

    return .{ .array = .{ .items = list } };
}

fn createContainerFromRange(allocator: Allocator, min16: u16, max16: u16) Allocator.Error!Container {
    const len: u32 = @as(u32, max16) - @as(u32, min16) + 1;

    if (len <= ARRAY_MAX_CARDINALITY) {
        var list = try std.ArrayList(u16).initCapacity(allocator, len);

        errdefer list.deinit(allocator);

        var v: u32 = min16;

        while (v <= max16) : (v += 1) {
            list.appendAssumeCapacity(@intCast(v));
        }

        return .{ .array = .{ .items = list } };
    }

    var bmp = try BitmapContainer.allocZero(allocator);

    bmp.setRange(min16, max16);

    return .{ .bitset = bmp };
}

fn containerAdd(c: *Container, allocator: Allocator, val: u16) Allocator.Error!void {
    switch (c.*) {
        .array => |*arr| {
            const idx = lowerBoundU16(arr.items.items, val);

            if (idx < arr.items.items.len and arr.items.items[idx] == val) return;

            if (arr.items.items.len < ARRAY_MAX_CARDINALITY) {
                try arr.items.insert(allocator, idx, val);

                return;
            }

            var bmp = try arrayToBitmap(allocator, arr);

            bmp.addBit(val);
            arr.deinit(allocator);

            c.* = .{ .bitset = bmp };
        },
        .bitset => |*bmp| bmp.addBit(val),
        .run => |*run| try runAdd(c, run, allocator, val),
    }
}

fn runAdd(c: *Container, run: *RunContainer, allocator: Allocator, val: u16) Allocator.Error!void {
    const runs = &run.runs;
    const pos = upperBoundRunStart(runs.items, val);
    const val32: u32 = val;

    if (pos > 0) {
        const prev = &runs.items[pos - 1];
        const prev_end = prev.end32();

        if (val32 <= prev_end) return;

        if (val32 == prev_end + 1) {
            if (pos < runs.items.len and val32 + 1 == runs.items[pos].start) {
                prev.length = @intCast(runs.items[pos].end32() - prev.start);
                _ = runs.orderedRemove(pos);

                return;
            }

            prev.length += 1;

            return;
        }
    }

    if (pos < runs.items.len and val32 + 1 == runs.items[pos].start) {
        runs.items[pos].start = val;
        runs.items[pos].length += 1;

        return;
    }

    if (runs.items.len >= RUN_MAX_COUNT) {
        const card = run.cardinality();
        var next_c = try runToNonRun(allocator, run, card);

        errdefer next_c.deinit(allocator);

        try containerAdd(&next_c, allocator, val);

        run.deinit(allocator);

        c.* = next_c;

        return;
    }

    try runs.insert(allocator, pos, .{ .start = val, .length = 0 });
}

fn containerAddRange(c: *Container, allocator: Allocator, min16: u16, max16: u16) Allocator.Error!void {
    switch (c.*) {
        .array => |*arr| {
            const lo = lowerBoundU16(arr.items.items, min16);
            const hi = upperBoundU16(arr.items.items, max16);
            const range_len: usize = @as(u32, max16) - @as(u32, min16) + 1;
            const existing = hi - lo;

            if (existing == range_len) return;

            const new_card = arr.items.items.len - existing + range_len;

            if (new_card <= ARRAY_MAX_CARDINALITY) {
                try arr.items.ensureTotalCapacity(allocator, new_card);

                const old_len = arr.items.items.len;
                const tail_len = old_len - hi;

                arr.items.items.len = new_card;

                if (tail_len > 0) {
                    std.mem.copyBackwards(
                        u16,
                        arr.items.items[lo + range_len .. new_card],
                        arr.items.items[hi..old_len],
                    );
                }

                for (0..range_len) |k| {
                    arr.items.items[lo + k] = @intCast(@as(u32, min16) + k);
                }

                return;
            }

            var bmp = try arrayToBitmap(allocator, arr);

            bmp.setRange(min16, max16);
            arr.deinit(allocator);

            c.* = .{ .bitset = bmp };
        },
        .bitset => |*bmp| bmp.setRange(min16, max16),
        .run => |*run| try runAddRange(c, run, allocator, min16, max16),
    }
}

fn runAddRange(
    c: *Container,
    run: *RunContainer,
    allocator: Allocator,
    min16: u16,
    max16: u16,
) Allocator.Error!void {
    const min32: u32 = min16;
    const max32: u32 = max16;
    const runs = &run.runs;
    var lo: usize = 0;

    while (lo < runs.items.len and runs.items[lo].end32() + 1 < min32) : (lo += 1) {}

    var hi: usize = lo;

    while (hi < runs.items.len and runs.items[hi].start <= max32 + 1) : (hi += 1) {}

    const merged_start: u16 = if (lo < hi) @min(min16, runs.items[lo].start) else min16;
    const merged_end32: u32 = if (lo < hi) @max(max32, runs.items[hi - 1].end32()) else max32;
    const merged = Run{ .start = merged_start, .length = @intCast(merged_end32 - merged_start) };

    if (lo < hi) {
        runs.items[lo] = merged;

        const remove_count = hi - lo - 1;

        if (remove_count > 0) {
            const tail_len = runs.items.len - hi;

            if (tail_len > 0) {
                std.mem.copyForwards(Run, runs.items[lo + 1 .. lo + 1 + tail_len], runs.items[hi..]);
            }

            runs.items.len -= remove_count;
        }

        return;
    }

    if (runs.items.len >= RUN_MAX_COUNT) {
        const card = run.cardinality();
        var next_c = try runToNonRun(allocator, run, card);

        errdefer next_c.deinit(allocator);

        try containerAddRange(&next_c, allocator, min16, max16);

        run.deinit(allocator);

        c.* = next_c;

        return;
    }

    try runs.insert(allocator, lo, merged);
}

/// Removes `val` from `c`. Returns `true` if `c` became empty.
fn containerRemove(c: *Container, allocator: Allocator, val: u16) bool {
    switch (c.*) {
        .array => |*arr| {
            const idx = binarySearchU16(arr.items.items, val) orelse return false;

            _ = arr.items.orderedRemove(idx);

            return arr.items.items.len == 0;
        },
        .bitset => |*bmp| {
            bmp.removeBit(val);

            if (bmp.card == 0) return true;

            if (bmp.card <= ARRAY_MAX_CARDINALITY) {
                if (bitmapToArray(allocator, bmp)) |arr| {
                    bmp.deinit(allocator);

                    c.* = .{ .array = arr };
                } else |_| {}
            }

            return false;
        },
        .run => |*run| return runRemove(c, run, allocator, val),
    }
}

fn runRemove(c: *Container, run: *RunContainer, allocator: Allocator, val: u16) bool {
    const runs = &run.runs;
    const pos = upperBoundRunStart(runs.items, val);

    if (pos == 0) return false;

    const i = pos - 1;
    const r = runs.items[i];
    const val32: u32 = val;
    const r_end = r.end32();

    if (val32 > r_end) return false;

    if (r.length == 0) {
        _ = runs.orderedRemove(i);

        return runs.items.len == 0;
    }

    if (val == r.start) {
        runs.items[i].start += 1;
        runs.items[i].length -= 1;

        return false;
    }

    if (val32 == r_end) {
        runs.items[i].length -= 1;

        return false;
    }

    const left = Run{ .start = r.start, .length = @intCast(val32 - r.start - 1) };
    const right = Run{ .start = val + 1, .length = @intCast(r_end - val32 - 1) };

    if (runs.items.len >= RUN_MAX_COUNT) {
        const card = run.cardinality();

        if (runToNonRun(allocator, run, card)) |converted| {
            var next_c = converted;

            _ = containerRemove(&next_c, allocator, val);

            run.deinit(allocator);

            c.* = next_c;

            return false;
        } else |_| {}
    }

    runs.items[i] = left;

    runs.insert(allocator, i + 1, right) catch @panic("OutOfMemory");

    return false;
}

/// Removes `[min16, max16]` from `c`. Returns `true` if `c` became empty.
fn containerRemoveRange(
    c: *Container,
    allocator: Allocator,
    min16: u16,
    max16: u16,
) Allocator.Error!bool {
    switch (c.*) {
        .array => |*arr| {
            const lo = lowerBoundU16(arr.items.items, min16);
            const hi = upperBoundU16(arr.items.items, max16);

            if (lo < hi) {
                const tail = arr.items.items[hi..];

                if (tail.len > 0) {
                    std.mem.copyForwards(u16, arr.items.items[lo .. lo + tail.len], tail);
                }

                arr.items.items.len -= (hi - lo);
            }

            return arr.items.items.len == 0;
        },
        .bitset => |*bmp| {
            bmp.clearRange(min16, max16);

            if (bmp.card == 0) return true;

            if (bmp.card <= ARRAY_MAX_CARDINALITY) {
                const arr = try bitmapToArray(allocator, bmp);

                bmp.deinit(allocator);

                c.* = .{ .array = arr };
            }

            return false;
        },
        .run => |*run| return runRemoveRange(c, run, allocator, min16, max16),
    }
}

fn runRemoveRange(
    c: *Container,
    run: *RunContainer,
    allocator: Allocator,
    min16: u16,
    max16: u16,
) Allocator.Error!bool {
    const runs = &run.runs;
    const min32: u32 = min16;
    const max32: u32 = max16;
    var lo: usize = 0;

    while (lo < runs.items.len and runs.items[lo].end32() < min32) : (lo += 1) {}

    var hi: usize = lo;

    while (hi < runs.items.len and runs.items[hi].start <= max32) : (hi += 1) {}
    if (lo == hi) return false;

    if (lo + 1 == hi and runs.items[lo].start < min32 and runs.items[lo].end32() > max32) {
        const old_r = runs.items[lo];
        const left = Run{ .start = old_r.start, .length = @intCast(min32 - old_r.start - 1) };
        const right = Run{ .start = max16 + 1, .length = @intCast(old_r.end32() - max32 - 1) };

        if (runs.items.len >= RUN_MAX_COUNT) {
            const card = run.cardinality();
            var next_c = try runToNonRun(allocator, run, card);

            errdefer next_c.deinit(allocator);

            const became_empty = try containerRemoveRange(&next_c, allocator, min16, max16);

            run.deinit(allocator);

            c.* = next_c;

            return became_empty;
        }

        try runs.insert(allocator, lo + 1, right);

        runs.items[lo] = left;

        return false;
    }

    var del_start = lo;

    if (runs.items[lo].start < min32) {
        runs.items[lo].length = @intCast(min32 - runs.items[lo].start - 1);
        del_start = lo + 1;
    }

    var del_end = hi;

    if (hi > del_start and runs.items[hi - 1].end32() > max32) {
        const last = &runs.items[hi - 1];
        const old_end = last.end32();

        last.start = max16 + 1;
        last.length = @intCast(old_end - max32 - 1);
        del_end = hi - 1;
    }

    if (del_start < del_end) {
        const tail = runs.items[del_end..];

        if (tail.len > 0) {
            std.mem.copyForwards(Run, runs.items[del_start .. del_start + tail.len], tail);
        }

        runs.items.len -= (del_end - del_start);
    }

    return runs.items.len == 0;
}

// ============================================================================
// Binary Container Set Operations (All 9 Container-Pair Combinations)
// ============================================================================

fn runsEql(a: []const Run, b: []const Run) bool {
    if (a.len != b.len) return false;

    for (a, b) |x, y| {
        if (x.start != y.start or x.length != y.length) return false;
    }

    return true;
}

fn arrayEqualsBitmap(arr: *const ArrayContainer, bmp: *const BitmapContainer) bool {
    if (arr.items.items.len != bmp.card) return false;

    for (arr.items.items) |v| {
        if (!bmp.contains(v)) return false;
    }

    return true;
}

fn arrayEqualsRun(arr: *const ArrayContainer, run: *const RunContainer) bool {
    const items = arr.items.items;

    if (items.len != run.cardinality()) return false;

    var pos: usize = 0;

    for (run.runs.items) |r| {
        const len: usize = r.card32();

        if (pos + len > items.len) return false;

        var expected: u32 = r.start;

        for (items[pos .. pos + len]) |v| {
            if (v != expected) return false;

            expected += 1;
        }

        pos += len;
    }

    return pos == items.len;
}

fn bitmapHasAllBitsInRange(words: *const [BITMAP_WORDS]u64, min16: u16, max16: u16) bool {
    const w0: usize = min16 >> 6;
    const w1: usize = max16 >> 6;
    const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
    const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));

    if (w0 == w1) {
        const combined_mask = first_mask & last_mask;

        return (words[w0] & combined_mask) == combined_mask;
    }

    if ((words[w0] & first_mask) != first_mask) return false;

    for (words[w0 + 1 .. w1]) |w| {
        if (w != ~@as(u64, 0)) return false;
    }

    return (words[w1] & last_mask) == last_mask;
}

fn bitmapEqualsRun(bmp: *const BitmapContainer, run: *const RunContainer) bool {
    if (bmp.card != run.cardinality()) return false;

    for (run.runs.items) |r| {
        if (!bitmapHasAllBitsInRange(bmp.words, r.start, @intCast(r.end32()))) return false;
    }

    return true;
}

fn arrayBitmapAndCardinality(arr: []const u16, bmp: *const BitmapContainer) u64 {
    var hits: u64 = 0;

    for (arr) |v| {
        hits += @intFromBool(bmp.contains(v));
    }

    return hits;
}

fn arrayRunAndCardinality(arr: []const u16, runs: []const Run) u64 {
    var hits: u64 = 0;
    var ai: usize = 0;
    var ri: usize = 0;

    while (ai < arr.len and ri < runs.len) {
        const v: u32 = arr[ai];
        const r_end = runs[ri].end32();

        if (v < runs[ri].start) {
            ai += 1;
        } else if (v <= r_end) {
            hits += 1;
            ai += 1;
        } else {
            ri += 1;
        }
    }

    return hits;
}

fn bitmapRunAndCardinality(bmp: *const BitmapContainer, runs: []const Run) u64 {
    var hits: u64 = 0;

    for (runs) |r| {
        const min16 = r.start;
        const max16: u16 = @intCast(r.end32());
        const w0: usize = min16 >> 6;
        const w1: usize = max16 >> 6;
        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));

        if (w0 == w1) {
            hits += @popCount(bmp.words[w0] & (first_mask & last_mask));
        } else {
            hits += @popCount(bmp.words[w0] & first_mask);
            hits += popcountWordsSlice(bmp.words[w0 + 1 .. w1]);
            hits += @popCount(bmp.words[w1] & last_mask);
        }
    }

    return hits;
}

fn runAndCardinality(a: []const Run, b: []const Run) u64 {
    var hits: u64 = 0;
    var i: usize = 0;
    var j: usize = 0;

    while (i < a.len and j < b.len) {
        const ae = a[i].end32();
        const be = b[j].end32();
        const lo = @max(@as(u32, a[i].start), @as(u32, b[j].start));
        const hi = @min(ae, be);

        if (lo <= hi) {
            hits += hi - lo + 1;
        }

        if (ae < be) {
            i += 1;
        } else {
            j += 1;
        }
    }

    return hits;
}

fn arrayUnionArray(allocator: Allocator, a: []const u16, b: []const u16) Allocator.Error!Container {
    if (a.len + b.len <= ARRAY_MAX_CARDINALITY) {
        var list = try std.ArrayList(u16).initCapacity(allocator, a.len + b.len);

        errdefer list.deinit(allocator);

        var i: usize = 0;
        var j: usize = 0;

        while (i < a.len and j < b.len) {
            if (a[i] < b[j]) {
                list.appendAssumeCapacity(a[i]);

                i += 1;
            } else if (b[j] < a[i]) {
                list.appendAssumeCapacity(b[j]);

                j += 1;
            } else {
                list.appendAssumeCapacity(a[i]);

                i += 1;
                j += 1;
            }
        }

        if (i < a.len) list.appendSliceAssumeCapacity(a[i..]);
        if (j < b.len) list.appendSliceAssumeCapacity(b[j..]);

        return .{ .array = .{ .items = list } };
    }

    var bmp = try BitmapContainer.allocZero(allocator);

    errdefer bmp.deinit(allocator);

    for (a) |v| bmp.addBit(v);
    for (b) |v| bmp.addBit(v);

    if (bmp.card <= ARRAY_MAX_CARDINALITY) {
        const arr = try bitmapToArray(allocator, &bmp);

        bmp.deinit(allocator);

        return .{ .array = arr };
    }

    return .{ .bitset = bmp };
}

fn arrayUnionBitmap(allocator: Allocator, arr: []const u16, bmp: *const BitmapContainer) Allocator.Error!Container {
    var dst = try bmp.clone(allocator);

    for (arr) |v| {
        dst.addBit(v);
    }

    return .{ .bitset = dst };
}

fn bitmapUnionRun(allocator: Allocator, bmp: *const BitmapContainer, runs: []const Run) Allocator.Error!Container {
    var dst = try bmp.clone(allocator);

    for (runs) |r| {
        dst.setRange(r.start, @intCast(r.end32()));
    }

    return .{ .bitset = dst };
}

fn appendOrMergeRun(runs: *std.ArrayList(Run), allocator: Allocator, start: u16, end32: u32) Allocator.Error!void {
    if (runs.items.len > 0) {
        const last = &runs.items[runs.items.len - 1];
        const last_end = last.end32();

        if (start <= last_end + 1) {
            if (end32 > last_end) {
                last.length = @intCast(end32 - last.start);
            }

            return;
        }
    }

    try runs.append(allocator, .{ .start = start, .length = @intCast(end32 - start) });
}

fn runUnionRun(allocator: Allocator, a: []const Run, b: []const Run) Allocator.Error!Container {
    var out = RunContainer{};

    errdefer out.deinit(allocator);

    try out.runs.ensureTotalCapacity(allocator, @min(a.len + b.len, RUN_MAX_COUNT));

    var i: usize = 0;
    var j: usize = 0;

    while (i < a.len and j < b.len) {
        if (a[i].start <= b[j].start) {
            try appendOrMergeRun(&out.runs, allocator, a[i].start, a[i].end32());

            i += 1;
        } else {
            try appendOrMergeRun(&out.runs, allocator, b[j].start, b[j].end32());

            j += 1;
        }
    }

    while (i < a.len) : (i += 1) {
        try appendOrMergeRun(&out.runs, allocator, a[i].start, a[i].end32());
    }

    while (j < b.len) : (j += 1) {
        try appendOrMergeRun(&out.runs, allocator, b[j].start, b[j].end32());
    }

    return (try normalizeRun(allocator, &out)) orelse .{ .array = .{} };
}

fn runUnionArray(allocator: Allocator, runs: []const Run, arr: []const u16) Allocator.Error!Container {
    var out = RunContainer{};

    errdefer out.deinit(allocator);

    try out.runs.ensureTotalCapacity(allocator, @min(runs.len + arr.len, RUN_MAX_COUNT));

    var ri: usize = 0;
    var ai: usize = 0;

    while (ri < runs.len and ai < arr.len) {
        if (runs[ri].start <= arr[ai]) {
            try appendOrMergeRun(&out.runs, allocator, runs[ri].start, runs[ri].end32());

            ri += 1;
        } else {
            try appendOrMergeRun(&out.runs, allocator, arr[ai], arr[ai]);

            ai += 1;
        }
    }

    while (ri < runs.len) : (ri += 1) {
        try appendOrMergeRun(&out.runs, allocator, runs[ri].start, runs[ri].end32());
    }

    while (ai < arr.len) : (ai += 1) {
        try appendOrMergeRun(&out.runs, allocator, arr[ai], arr[ai]);
    }

    return (try normalizeRun(allocator, &out)) orelse .{ .array = .{} };
}

fn arrayIntersectBitmap(allocator: Allocator, arr: []const u16, bmp: *const BitmapContainer) Allocator.Error!?Container {
    var list: std.ArrayList(u16) = .empty;

    errdefer list.deinit(allocator);

    for (arr) |v| {
        if (bmp.contains(v)) {
            try list.append(allocator, v);
        }
    }

    if (list.items.len == 0) {
        list.deinit(allocator);

        return null;
    }

    return .{ .array = .{ .items = list } };
}

fn arrayIntersectRun(allocator: Allocator, arr: []const u16, runs: []const Run) Allocator.Error!?Container {
    var list: std.ArrayList(u16) = .empty;

    errdefer list.deinit(allocator);

    var ai: usize = 0;
    var ri: usize = 0;

    while (ai < arr.len and ri < runs.len) {
        const v: u32 = arr[ai];
        const r_end = runs[ri].end32();

        if (v < runs[ri].start) {
            ai += 1;
        } else if (v <= r_end) {
            try list.append(allocator, arr[ai]);

            ai += 1;
        } else {
            ri += 1;
        }
    }

    if (list.items.len == 0) {
        list.deinit(allocator);

        return null;
    }

    return .{ .array = .{ .items = list } };
}

fn runIntersectRun(allocator: Allocator, a: []const Run, b: []const Run) Allocator.Error!?Container {
    var out = RunContainer{};

    errdefer out.deinit(allocator);

    var i: usize = 0;
    var j: usize = 0;

    while (i < a.len and j < b.len) {
        const ae = a[i].end32();
        const be = b[j].end32();
        const lo = @max(@as(u32, a[i].start), @as(u32, b[j].start));
        const hi = @min(ae, be);

        if (lo <= hi) {
            try out.runs.append(allocator, .{
                .start = @intCast(lo),
                .length = @intCast(hi - lo),
            });
        }

        if (ae < be) {
            i += 1;
        } else {
            j += 1;
        }
    }

    return try normalizeRun(allocator, &out);
}

fn arrayDiffArray(allocator: Allocator, a: []const u16, b: []const u16) Allocator.Error!?Container {
    var list: std.ArrayList(u16) = .empty;

    errdefer list.deinit(allocator);

    var i: usize = 0;
    var j: usize = 0;

    while (i < a.len and j < b.len) {
        if (a[i] < b[j]) {
            try list.append(allocator, a[i]);

            i += 1;
        } else if (b[j] < a[i]) {
            j += 1;
        } else {
            i += 1;
            j += 1;
        }
    }

    if (i < a.len) {
        try list.appendSlice(allocator, a[i..]);
    }

    if (list.items.len == 0) {
        list.deinit(allocator);

        return null;
    }

    return .{ .array = .{ .items = list } };
}

fn arrayDiffBitmap(allocator: Allocator, arr: []const u16, bmp: *const BitmapContainer) Allocator.Error!?Container {
    var list: std.ArrayList(u16) = .empty;

    errdefer list.deinit(allocator);

    for (arr) |v| {
        if (!bmp.contains(v)) {
            try list.append(allocator, v);
        }
    }

    if (list.items.len == 0) {
        list.deinit(allocator);

        return null;
    }

    return .{ .array = .{ .items = list } };
}

fn bitmapDiffArray(allocator: Allocator, bmp: *const BitmapContainer, arr: []const u16) Allocator.Error!?Container {
    var dst = try bmp.clone(allocator);

    errdefer dst.deinit(allocator);

    for (arr) |v| {
        dst.removeBit(v);
    }

    return try normalizeBitmap(allocator, &dst);
}

fn arrayDiffRun(allocator: Allocator, arr: []const u16, runs: []const Run) Allocator.Error!?Container {
    var list: std.ArrayList(u16) = .empty;

    errdefer list.deinit(allocator);

    var ai: usize = 0;
    var ri: usize = 0;

    while (ai < arr.len) {
        const v: u32 = arr[ai];

        while (ri < runs.len and runs[ri].end32() < v) {
            ri += 1;
        }

        if (ri == runs.len or v < runs[ri].start) {
            try list.append(allocator, arr[ai]);
        }

        ai += 1;
    }

    if (list.items.len == 0) {
        list.deinit(allocator);

        return null;
    }

    return .{ .array = .{ .items = list } };
}

fn runDiffArray(allocator: Allocator, runs: []const Run, arr: []const u16) Allocator.Error!?Container {
    var out = RunContainer{};

    errdefer out.deinit(allocator);

    var bi: usize = 0;

    for (runs) |r| {
        var cur_start: u32 = r.start;
        const cur_end: u32 = r.end32();

        while (bi < arr.len and arr[bi] < cur_start) {
            bi += 1;
        }

        while (bi < arr.len and arr[bi] <= cur_end) {
            const v: u32 = arr[bi];

            if (v > cur_start) {
                try out.runs.append(allocator, .{
                    .start = @intCast(cur_start),
                    .length = @intCast(v - cur_start - 1),
                });
            }

            cur_start = v + 1;
            bi += 1;
        }

        if (cur_start <= cur_end) {
            try out.runs.append(allocator, .{
                .start = @intCast(cur_start),
                .length = @intCast(cur_end - cur_start),
            });
        }
    }

    return try normalizeRun(allocator, &out);
}

fn runDiffRun(allocator: Allocator, a: []const Run, b: []const Run) Allocator.Error!?Container {
    var out = RunContainer{};

    errdefer out.deinit(allocator);

    var bi: usize = 0;

    for (a) |ar| {
        var cur_start: u32 = ar.start;
        const cur_end: u32 = ar.end32();

        while (bi < b.len and b[bi].end32() < cur_start) {
            bi += 1;
        }

        while (bi < b.len and b[bi].start <= cur_end) {
            const bs: u32 = b[bi].start;
            const be: u32 = b[bi].end32();

            if (bs > cur_start) {
                try out.runs.append(allocator, .{
                    .start = @intCast(cur_start),
                    .length = @intCast(bs - cur_start - 1),
                });
            }

            if (be >= cur_end) {
                cur_start = cur_end + 1;

                break;
            }

            cur_start = be + 1;
            bi += 1;
        }

        if (cur_start <= cur_end) {
            try out.runs.append(allocator, .{
                .start = @intCast(cur_start),
                .length = @intCast(cur_end - cur_start),
            });
        }
    }

    return try normalizeRun(allocator, &out);
}

fn bitmapDiffRun(allocator: Allocator, bmp: *const BitmapContainer, runs: []const Run) Allocator.Error!?Container {
    var dst = try bmp.clone(allocator);

    errdefer dst.deinit(allocator);

    for (runs) |r| {
        dst.clearRange(r.start, @intCast(r.end32()));
    }

    return try normalizeBitmap(allocator, &dst);
}

fn arrayXorArray(allocator: Allocator, a: []const u16, b: []const u16) Allocator.Error!?Container {
    if (a.len + b.len <= ARRAY_MAX_CARDINALITY) {
        var list: std.ArrayList(u16) = .empty;

        errdefer list.deinit(allocator);

        var i: usize = 0;
        var j: usize = 0;

        while (i < a.len and j < b.len) {
            if (a[i] < b[j]) {
                try list.append(allocator, a[i]);

                i += 1;
            } else if (b[j] < a[i]) {
                try list.append(allocator, b[j]);

                j += 1;
            } else {
                i += 1;
                j += 1;
            }
        }

        if (i < a.len) try list.appendSlice(allocator, a[i..]);
        if (j < b.len) try list.appendSlice(allocator, b[j..]);

        if (list.items.len == 0) {
            list.deinit(allocator);

            return null;
        }

        return .{ .array = .{ .items = list } };
    }

    var bmp = try BitmapContainer.allocZero(allocator);

    errdefer bmp.deinit(allocator);

    for (a) |v| bmp.addBit(v);
    for (b) |v| bmp.toggleBit(v);

    return try normalizeBitmap(allocator, &bmp);
}

fn arrayXorBitmap(allocator: Allocator, arr: []const u16, bmp: *const BitmapContainer) Allocator.Error!?Container {
    var dst = try bmp.clone(allocator);

    errdefer dst.deinit(allocator);

    for (arr) |v| {
        dst.toggleBit(v);
    }

    return try normalizeBitmap(allocator, &dst);
}

const INF_POS: u32 = 65537;

const RunEventIter = struct {
    runs: []const Run,
    idx: usize = 0,
    at_start: bool = true,
    state: u1 = 0,
    inline fn peek(self: *const RunEventIter) u32 {
        if (self.idx >= self.runs.len) return INF_POS;

        return if (self.at_start) self.runs[self.idx].start else self.runs[self.idx].end32() + 1;
    }

    inline fn advanceAt(self: *RunEventIter, pos: u32) void {
        if (self.peek() == pos) {
            self.state ^= 1;

            if (self.at_start) {
                self.at_start = false;
            } else {
                self.at_start = true;
                self.idx += 1;
            }
        }
    }
};

const ArrayEventIter = struct {
    items: []const u16,
    idx: usize = 0,
    at_start: bool = true,
    state: u1 = 0,
    inline fn peek(self: *const ArrayEventIter) u32 {
        if (self.idx >= self.items.len) return INF_POS;

        const v: u32 = self.items[self.idx];

        return if (self.at_start) v else v + 1;
    }

    inline fn advanceAt(self: *ArrayEventIter, pos: u32) void {
        while (self.peek() == pos) {
            self.state ^= 1;

            if (self.at_start) {
                self.at_start = false;
            } else {
                self.at_start = true;
                self.idx += 1;
            }
        }
    }
};

fn sweepXor(allocator: Allocator, iter_a: anytype, iter_b: anytype) Allocator.Error!?Container {
    var out = RunContainer{};

    errdefer out.deinit(allocator);

    var active: u1 = 0;
    var cur_start: u32 = 0;

    while (true) {
        const pos = @min(iter_a.peek(), iter_b.peek());

        if (pos == INF_POS) break;

        iter_a.advanceAt(pos);
        iter_b.advanceAt(pos);

        const next_active = iter_a.state ^ iter_b.state;

        if (next_active != active) {
            if (next_active == 1) {
                cur_start = pos;
            } else {
                try out.runs.append(allocator, .{
                    .start = @intCast(cur_start),
                    .length = @intCast(pos - 1 - cur_start),
                });
            }

            active = next_active;
        }
    }

    return try normalizeRun(allocator, &out);
}

fn runXorRun(allocator: Allocator, a: []const Run, b: []const Run) Allocator.Error!?Container {
    var ia = RunEventIter{ .runs = a };
    var ib = RunEventIter{ .runs = b };

    return sweepXor(allocator, &ia, &ib);
}

fn runXorArray(allocator: Allocator, runs: []const Run, arr: []const u16) Allocator.Error!?Container {
    var ia = RunEventIter{ .runs = runs };
    var ib = ArrayEventIter{ .items = arr };

    return sweepXor(allocator, &ia, &ib);
}

fn countUnionKeys(a: []const Entry, b: []const Entry) usize {
    var total: usize = 0;
    var i: usize = 0;
    var j: usize = 0;

    while (i < a.len and j < b.len) {
        if (a[i].key < b[j].key) {
            total += 1;
            i += 1;
        } else if (b[j].key < a[i].key) {
            total += 1;
            j += 1;
        } else {
            total += 1;
            i += 1;
            j += 1;
        }
    }

    return total + (a.len - i) + (b.len - j);
}

fn ContainerOps(comptime force_scalar: bool) type {
    return struct {
        const W = Words(force_scalar);

        fn containerEquals(a: *const Container, b: *const Container) bool {
            const tag_a = std.meta.activeTag(a.*);
            const tag_b = std.meta.activeTag(b.*);

            if (tag_a == tag_b) {
                return switch (a.*) {
                    .array => |*aa| std.mem.eql(u16, aa.items.items, b.array.items.items),
                    .bitset => |*ab| ab.card == b.bitset.card and W.equal(ab.words, b.bitset.words),
                    .run => |*ar| runsEql(ar.runs.items, b.run.runs.items),
                };
            }

            return switch (a.*) {
                .array => |*arr| switch (b.*) {
                    .bitset => |*bmp| arrayEqualsBitmap(arr, bmp),
                    .run => |*run| arrayEqualsRun(arr, run),
                    .array => unreachable,
                },
                .bitset => |*bmp| switch (b.*) {
                    .array => |*arr| arrayEqualsBitmap(arr, bmp),
                    .run => |*run| bitmapEqualsRun(bmp, run),
                    .bitset => unreachable,
                },
                .run => |*run| switch (b.*) {
                    .array => |*arr| arrayEqualsRun(arr, run),
                    .bitset => |*bmp| bitmapEqualsRun(bmp, run),
                    .run => unreachable,
                },
            };
        }
        fn containerAndCardinality(a: *const Container, b: *const Container) u64 {
            return switch (a.*) {
                .array => |*aa| switch (b.*) {
                    .array => |*ba| W.arrayAndCardinality(aa.items.items, ba.items.items),
                    .bitset => |*bb| arrayBitmapAndCardinality(aa.items.items, bb),
                    .run => |*br| arrayRunAndCardinality(aa.items.items, br.runs.items),
                },
                .bitset => |*ab| switch (b.*) {
                    .array => |*ba| arrayBitmapAndCardinality(ba.items.items, ab),
                    .bitset => |*bb| W.binOpAndCount(.bit_and, null, ab.words, bb.words),
                    .run => |*br| bitmapRunAndCardinality(ab, br.runs.items),
                },
                .run => |*ar| switch (b.*) {
                    .array => |*ba| arrayRunAndCardinality(ba.items.items, ar.runs.items),
                    .bitset => |*bb| bitmapRunAndCardinality(bb, ar.runs.items),
                    .run => |*br| runAndCardinality(ar.runs.items, br.runs.items),
                },
            };
        }
        fn containerOrCardinality(a: *const Container, b: *const Container) u64 {
            if (a.* == .bitset and b.* == .bitset) {
                return W.binOpAndCount(.bit_or, null, a.bitset.words, b.bitset.words);
            }

            const ca: u64 = a.cardinality();
            const cb: u64 = b.cardinality();

            return ca + cb - containerAndCardinality(a, b);
        }
        fn containerUnion(allocator: Allocator, a: *const Container, b: *const Container) Allocator.Error!Container {
            return switch (a.*) {
                .array => |*aa| switch (b.*) {
                    .array => |*ba| arrayUnionArray(allocator, aa.items.items, ba.items.items),
                    .bitset => |*bb| arrayUnionBitmap(allocator, aa.items.items, bb),
                    .run => |*br| runUnionArray(allocator, br.runs.items, aa.items.items),
                },
                .bitset => |*ab| switch (b.*) {
                    .array => |*ba| arrayUnionBitmap(allocator, ba.items.items, ab),
                    .bitset => |*bb| blk: {
                        var dst = try BitmapContainer.allocUninit(allocator);

                        dst.card = W.binOpAndCount(.bit_or, dst.words, ab.words, bb.words);

                        break :blk .{ .bitset = dst };
                    },
                    .run => |*br| bitmapUnionRun(allocator, ab, br.runs.items),
                },
                .run => |*ar| switch (b.*) {
                    .array => |*ba| runUnionArray(allocator, ar.runs.items, ba.items.items),
                    .bitset => |*bb| bitmapUnionRun(allocator, bb, ar.runs.items),
                    .run => |*br| runUnionRun(allocator, ar.runs.items, br.runs.items),
                },
            };
        }
        fn bitmapIntersectRun(allocator: Allocator, bmp: *const BitmapContainer, run: *const RunContainer) Allocator.Error!?Container {
            const rc = run.cardinality();

            if (rc <= ARRAY_MAX_CARDINALITY) {
                var list: std.ArrayList(u16) = .empty;

                errdefer list.deinit(allocator);

                for (run.runs.items) |r| {
                    const min16 = r.start;
                    const max16: u16 = @intCast(r.end32());
                    const w0: usize = min16 >> 6;
                    const w1: usize = max16 >> 6;
                    const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
                    const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));
                    var wi = w0;

                    while (wi <= w1) : (wi += 1) {
                        var m: u64 = ~@as(u64, 0);

                        if (wi == w0) m &= first_mask;
                        if (wi == w1) m &= last_mask;

                        var word = bmp.words[wi] & m;
                        const base: u16 = @intCast(wi << 6);

                        while (word != 0) {
                            try list.append(allocator, base | @as(u16, @intCast(@ctz(word))));

                            word &= word - 1;
                        }
                    }
                }

                if (list.items.len == 0) {
                    list.deinit(allocator);

                    return null;
                }

                return .{ .array = .{ .items = list } };
            }

            var dst = try BitmapContainer.allocZero(allocator);

            errdefer dst.deinit(allocator);

            for (run.runs.items) |r| {
                const min16 = r.start;
                const max16: u16 = @intCast(r.end32());
                const w0: usize = min16 >> 6;
                const w1: usize = max16 >> 6;
                const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
                const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));

                if (w0 == w1) {
                    dst.words[w0] |= bmp.words[w0] & (first_mask & last_mask);
                } else {
                    dst.words[w0] |= bmp.words[w0] & first_mask;

                    if (w1 > w0 + 1) {
                        @memcpy(dst.words[w0 + 1 .. w1], bmp.words[w0 + 1 .. w1]);
                    }

                    dst.words[w1] |= bmp.words[w1] & last_mask;
                }
            }

            dst.card = @intCast(W.popCountWords(dst.words));

            return try normalizeBitmap(allocator, &dst);
        }
        fn containerIntersect(allocator: Allocator, a: *const Container, b: *const Container) Allocator.Error!?Container {
            return switch (a.*) {
                .array => |*aa| switch (b.*) {
                    .array => |*ba| W.arrayIntersectArray(allocator, aa.items.items, ba.items.items),
                    .bitset => |*bb| arrayIntersectBitmap(allocator, aa.items.items, bb),
                    .run => |*br| arrayIntersectRun(allocator, aa.items.items, br.runs.items),
                },
                .bitset => |*ab| switch (b.*) {
                    .array => |*ba| arrayIntersectBitmap(allocator, ba.items.items, ab),
                    .bitset => |*bb| blk: {
                        var dst = try BitmapContainer.allocUninit(allocator);

                        errdefer dst.deinit(allocator);

                        dst.card = W.binOpAndCount(.bit_and, dst.words, ab.words, bb.words);

                        break :blk try normalizeBitmap(allocator, &dst);
                    },
                    .run => |*br| bitmapIntersectRun(allocator, ab, br),
                },
                .run => |*ar| switch (b.*) {
                    .array => |*ba| arrayIntersectRun(allocator, ba.items.items, ar.runs.items),
                    .bitset => |*bb| bitmapIntersectRun(allocator, bb, ar),
                    .run => |*br| runIntersectRun(allocator, ar.runs.items, br.runs.items),
                },
            };
        }
        fn runDiffBitmap(allocator: Allocator, run: *const RunContainer, bmp: *const BitmapContainer) Allocator.Error!?Container {
            var dst = try runToBitmap(allocator, run);

            errdefer dst.deinit(allocator);

            dst.card = W.binOpAndCount(.bit_andnot, dst.words, dst.words, bmp.words);

            return try normalizeBitmap(allocator, &dst);
        }
        fn containerDifference(allocator: Allocator, a: *const Container, b: *const Container) Allocator.Error!?Container {
            return switch (a.*) {
                .array => |*aa| switch (b.*) {
                    .array => |*ba| arrayDiffArray(allocator, aa.items.items, ba.items.items),
                    .bitset => |*bb| arrayDiffBitmap(allocator, aa.items.items, bb),
                    .run => |*br| arrayDiffRun(allocator, aa.items.items, br.runs.items),
                },
                .bitset => |*ab| switch (b.*) {
                    .array => |*ba| bitmapDiffArray(allocator, ab, ba.items.items),
                    .bitset => |*bb| blk: {
                        var dst = try BitmapContainer.allocUninit(allocator);

                        errdefer dst.deinit(allocator);

                        dst.card = W.binOpAndCount(.bit_andnot, dst.words, ab.words, bb.words);

                        break :blk try normalizeBitmap(allocator, &dst);
                    },
                    .run => |*br| bitmapDiffRun(allocator, ab, br.runs.items),
                },
                .run => |*ar| switch (b.*) {
                    .array => |*ba| runDiffArray(allocator, ar.runs.items, ba.items.items),
                    .bitset => |*bb| runDiffBitmap(allocator, ar, bb),
                    .run => |*br| runDiffRun(allocator, ar.runs.items, br.runs.items),
                },
            };
        }
        fn bitmapXorRun(allocator: Allocator, bmp: *const BitmapContainer, runs: []const Run) Allocator.Error!?Container {
            var dst = try bmp.clone(allocator);

            errdefer dst.deinit(allocator);

            for (runs) |r| {
                dst.toggleRange(r.start, @intCast(r.end32()));
            }

            dst.card = @intCast(W.popCountWords(dst.words));

            return try normalizeBitmap(allocator, &dst);
        }
        fn containerXor(allocator: Allocator, a: *const Container, b: *const Container) Allocator.Error!?Container {
            return switch (a.*) {
                .array => |*aa| switch (b.*) {
                    .array => |*ba| arrayXorArray(allocator, aa.items.items, ba.items.items),
                    .bitset => |*bb| arrayXorBitmap(allocator, aa.items.items, bb),
                    .run => |*br| runXorArray(allocator, br.runs.items, aa.items.items),
                },
                .bitset => |*ab| switch (b.*) {
                    .array => |*ba| arrayXorBitmap(allocator, ba.items.items, ab),
                    .bitset => |*bb| blk: {
                        var dst = try BitmapContainer.allocUninit(allocator);

                        errdefer dst.deinit(allocator);

                        dst.card = W.binOpAndCount(.bit_xor, dst.words, ab.words, bb.words);

                        break :blk try normalizeBitmap(allocator, &dst);
                    },
                    .run => |*br| bitmapXorRun(allocator, ab, br.runs.items),
                },
                .run => |*ar| switch (b.*) {
                    .array => |*ba| runXorArray(allocator, ar.runs.items, ba.items.items),
                    .bitset => |*bb| bitmapXorRun(allocator, bb, ar.runs.items),
                    .run => |*br| runXorRun(allocator, ar.runs.items, br.runs.items),
                },
            };
        }

        /// Transfers ownership out of `self_c` (resetting it to empty so caller cleanup never double-frees).
        fn unionContainerInPlace(
            allocator: Allocator,
            self_c: *Container,
            other_c: *const Container,
        ) Allocator.Error!Container {
            if (self_c.* == .bitset) {
                var bmp = &self_c.bitset;

                switch (other_c.*) {
                    .array => |*ba| {
                        for (ba.items.items) |v| bmp.addBit(v);
                    },
                    .bitset => |*bb| {
                        bmp.card = W.binOpAndCount(.bit_or, bmp.words, bmp.words, bb.words);
                    },
                    .run => |*br| {
                        for (br.runs.items) |r| bmp.setRange(r.start, @intCast(r.end32()));
                    },
                }

                const res = self_c.*;

                self_c.* = .{ .array = .{} };

                return res;
            }

            const res = try containerUnion(allocator, self_c, other_c);

            self_c.deinit(allocator);

            self_c.* = .{ .array = .{} };

            return res;
        }
        fn intersectContainerInPlace(
            allocator: Allocator,
            self_c: *Container,
            other_c: *const Container,
        ) Allocator.Error!?Container {
            if (self_c.* == .bitset and other_c.* == .bitset) {
                var bmp = &self_c.bitset;
                const new_card = W.binOpAndCount(.bit_and, null, bmp.words, other_c.bitset.words);

                if (new_card == 0) {
                    bmp.deinit(allocator);

                    return null;
                }

                if (new_card > ARRAY_MAX_CARDINALITY) {
                    bmp.card = W.binOpAndCount(.bit_and, bmp.words, bmp.words, other_c.bitset.words);

                    return self_c.*;
                }
            }

            const res = try containerIntersect(allocator, self_c, other_c);

            self_c.deinit(allocator);

            return res;
        }
        fn diffContainerInPlace(
            allocator: Allocator,
            self_c: *Container,
            other_c: *const Container,
        ) Allocator.Error!?Container {
            if (self_c.* == .bitset and other_c.* == .bitset) {
                var bmp = &self_c.bitset;
                const new_card = W.binOpAndCount(.bit_andnot, null, bmp.words, other_c.bitset.words);

                if (new_card == 0) {
                    bmp.deinit(allocator);

                    return null;
                }

                if (new_card > ARRAY_MAX_CARDINALITY) {
                    bmp.card = W.binOpAndCount(.bit_andnot, bmp.words, bmp.words, other_c.bitset.words);

                    return self_c.*;
                }
            }

            const res = try containerDifference(allocator, self_c, other_c);

            self_c.deinit(allocator);

            return res;
        }
        fn xorContainerInPlace(
            allocator: Allocator,
            self_c: *Container,
            other_c: *const Container,
        ) Allocator.Error!?Container {
            if (self_c.* == .bitset and other_c.* == .bitset) {
                var bmp = &self_c.bitset;
                const new_card = W.binOpAndCount(.bit_xor, null, bmp.words, other_c.bitset.words);

                if (new_card == 0) {
                    bmp.deinit(allocator);

                    self_c.* = .{ .array = .{} };

                    return null;
                }

                if (new_card > ARRAY_MAX_CARDINALITY) {
                    bmp.card = W.binOpAndCount(.bit_xor, bmp.words, bmp.words, other_c.bitset.words);

                    const res = self_c.*;
                    self_c.* = .{ .array = .{} };

                    return res;
                }
            }

            const res = try containerXor(allocator, self_c, other_c);

            self_c.deinit(allocator);

            self_c.* = .{ .array = .{} };

            return res;
        }
    };
}

// ============================================================================
// Public Roaring BitSet
// ============================================================================

pub fn BitSet(comptime force_scalar: bool) type {
    return struct {
        const Self = @This();
        const W = Words(force_scalar);
        const Ops = ContainerOps(force_scalar);

        entries: std.ArrayList(Entry) = .empty,
        pub const empty: Self = .{};

        pub fn init() Self {
            return .{};
        }
        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.clearRetainingCapacity(allocator);
            self.entries.deinit(allocator);
        }

        pub fn clearRetainingCapacity(self: *Self, allocator: Allocator) void {
            for (self.entries.items) |*e| e.chunk.deinit(allocator);

            self.entries.clearRetainingCapacity();
        }
        pub fn clone(self: *const Self, allocator: Allocator) Allocator.Error!Self {
            var result = init();

            errdefer result.deinit(allocator);

            try result.entries.ensureTotalCapacity(allocator, self.entries.items.len);

            for (self.entries.items) |*e| {
                result.entries.appendAssumeCapacity(.{
                    .key = e.key,
                    .chunk = try e.chunk.clone(allocator),
                });
            }

            return result;
        }
        pub fn set(self: *Self, allocator: Allocator, bit: u32) Allocator.Error!void {
            return self.add(allocator, bit);
        }
        pub fn add(self: *Self, allocator: Allocator, value: u32) Allocator.Error!void {
            const key: u16 = @intCast(value >> 16);
            const low: u16 = @truncate(value);
            const idx = lowerBoundEntry(self.entries.items, key);

            if (idx < self.entries.items.len and self.entries.items[idx].key == key) {
                return containerAdd(&self.entries.items[idx].chunk, allocator, low);
            }

            var c = try createContainerFromValue(allocator, low);

            errdefer c.deinit(allocator);

            try self.entries.insert(allocator, idx, .{ .key = key, .chunk = c });
        }
        pub fn addMany(self: *Self, allocator: Allocator, values: []const u32) Allocator.Error!void {
            if (values.len == 0) return;

            var cached_idx: usize = 0;
            var has_cache = false;

            for (values) |value| {
                const key: u16 = @intCast(value >> 16);
                const low: u16 = @truncate(value);

                if (has_cache and cached_idx < self.entries.items.len and self.entries.items[cached_idx].key == key) {
                    try containerAdd(&self.entries.items[cached_idx].chunk, allocator, low);

                    continue;
                }

                const idx = lowerBoundEntry(self.entries.items, key);

                if (idx < self.entries.items.len and self.entries.items[idx].key == key) {
                    try containerAdd(&self.entries.items[idx].chunk, allocator, low);

                    cached_idx = idx;
                    has_cache = true;
                } else {
                    var c = try createContainerFromValue(allocator, low);

                    errdefer c.deinit(allocator);

                    try self.entries.insert(allocator, idx, .{ .key = key, .chunk = c });

                    cached_idx = idx;
                    has_cache = true;
                }
            }
        }
        pub fn addRange(
            self: *Self,
            allocator: Allocator,
            min: u32,
            max_exclusive: u32,
        ) Allocator.Error!void {
            if (min >= max_exclusive) return;

            return self.addRangeClosed(allocator, min, max_exclusive - 1);
        }
        pub fn addRangeClosed(
            self: *Self,
            allocator: Allocator,
            min: u32,
            max_inclusive: u32,
        ) Allocator.Error!void {
            if (min > max_inclusive) return;

            const key_lo: u16 = @intCast(min >> 16);
            const key_hi: u16 = @intCast(max_inclusive >> 16);
            const low_min: u16 = @truncate(min);
            const low_max: u16 = @truncate(max_inclusive);
            var idx = lowerBoundEntry(self.entries.items, key_lo);
            var k32: u32 = key_lo;

            while (k32 <= key_hi) : (k32 += 1) {
                const k: u16 = @intCast(k32);
                const c_min: u16 = if (k == key_lo) low_min else 0;
                const c_max: u16 = if (k == key_hi) low_max else 65535;

                if (idx < self.entries.items.len and self.entries.items[idx].key == k) {
                    try containerAddRange(&self.entries.items[idx].chunk, allocator, c_min, c_max);
                } else {
                    var c = try createContainerFromRange(allocator, c_min, c_max);

                    errdefer c.deinit(allocator);

                    try self.entries.insert(allocator, idx, .{ .key = k, .chunk = c });
                }

                idx += 1;
            }
        }

        pub fn unset(self: *Self, allocator: Allocator, bit: u32) void {
            self.remove(allocator, bit);
        }
        pub fn remove(self: *Self, allocator: Allocator, value: u32) void {
            const key: u16 = @intCast(value >> 16);
            const idx = binarySearchEntry(self.entries.items, key) orelse return;
            const low: u16 = @truncate(value);

            if (containerRemove(&self.entries.items[idx].chunk, allocator, low)) {
                self.entries.items[idx].chunk.deinit(allocator);

                _ = self.entries.orderedRemove(idx);
            }
        }
        pub fn removeRange(
            self: *Self,
            allocator: Allocator,
            min: u32,
            max_exclusive: u32,
        ) Allocator.Error!void {
            if (min >= max_exclusive or self.entries.items.len == 0) return;

            const max_inclusive: u32 = max_exclusive - 1;
            const key_lo: u16 = @intCast(min >> 16);
            const key_hi: u16 = @intCast(max_inclusive >> 16);
            const low_min: u16 = @truncate(min);
            const low_max: u16 = @truncate(max_inclusive);
            var i = lowerBoundEntry(self.entries.items, key_lo);
            var write_idx = i;

            errdefer {
                const rem = self.entries.items.len - i;

                if (write_idx < i and rem > 0) {
                    std.mem.copyForwards(Entry, self.entries.items[write_idx .. write_idx + rem], self.entries.items[i..]);
                }

                self.entries.items.len = write_idx + rem;
            }

            while (i < self.entries.items.len and self.entries.items[i].key <= key_hi) : (i += 1) {
                const k = self.entries.items[i].key;
                const c_min: u16 = if (k == key_lo) low_min else 0;
                const c_max: u16 = if (k == key_hi) low_max else 65535;

                if (c_min == 0 and c_max == 65535) {
                    self.entries.items[i].chunk.deinit(allocator);

                    continue;
                }

                if (try containerRemoveRange(&self.entries.items[i].chunk, allocator, c_min, c_max)) {
                    self.entries.items[i].chunk.deinit(allocator);
                } else {
                    self.entries.items[write_idx] = self.entries.items[i];
                    write_idx += 1;
                }
            }

            const rem = self.entries.items.len - i;

            if (write_idx < i and rem > 0) {
                std.mem.copyForwards(Entry, self.entries.items[write_idx .. write_idx + rem], self.entries.items[i..]);
            }

            self.entries.items.len = write_idx + rem;
        }
        pub fn runOptimize(self: *Self, allocator: Allocator) Allocator.Error!bool {
            var has_run = false;

            for (self.entries.items) |*e| {
                const c = &e.chunk;

                switch (c.*) {
                    .array => |*arr| {
                        const nr = countRunsInArray(arr.items.items);
                        const run_bytes = 2 + @as(usize, nr) * 4;
                        const arr_bytes = 2 + arr.items.items.len * 2;

                        if (run_bytes < arr_bytes) {
                            const rc = try arrayToRun(allocator, arr);

                            arr.deinit(allocator);

                            c.* = .{ .run = rc };
                            has_run = true;
                        }
                    },
                    .bitset => |*bmp| {
                        const nr = W.countRuns(bmp.words);
                        const run_bytes = 2 + @as(usize, nr) * 4;

                        if (run_bytes < BITMAP_WORDS * 8) {
                            const rc = try bitmapToRun(allocator, bmp, nr);

                            bmp.deinit(allocator);

                            c.* = .{ .run = rc };
                            has_run = true;
                        }
                    },
                    .run => |*run| {
                        const card = run.cardinality();
                        const run_bytes = 2 + run.runs.items.len * 4;
                        const alt_bytes: usize = if (card <= ARRAY_MAX_CARDINALITY) 2 + @as(usize, card) * 2 else BITMAP_WORDS * 8;

                        if (run_bytes >= alt_bytes) {
                            const converted = try runToNonRun(allocator, run, card);

                            run.deinit(allocator);

                            c.* = converted;
                        } else {
                            has_run = true;
                        }
                    },
                }
            }

            return has_run;
        }
        pub fn removeRunCompression(self: *Self, allocator: Allocator) Allocator.Error!bool {
            var changed = false;

            for (self.entries.items) |*e| {
                const c = &e.chunk;

                switch (c.*) {
                    .run => |*run| {
                        const card = run.cardinality();
                        const converted = try runToNonRun(allocator, run, card);

                        run.deinit(allocator);

                        c.* = converted;
                        changed = true;
                    },
                    else => {},
                }
            }

            return changed;
        }

        pub fn isSet(self: *const Self, bit: u32) bool {
            return self.contains(bit);
        }
        pub fn contains(self: *const Self, value: u32) bool {
            const key: u16 = @intCast(value >> 16);
            const idx = binarySearchEntry(self.entries.items, key) orelse return false;

            return self.entries.items[idx].chunk.contains(@truncate(value));
        }
        pub fn count(self: *const Self) u64 {
            return self.cardinality();
        }
        pub fn cardinality(self: *const Self) u64 {
            var total: u64 = 0;

            for (self.entries.items) |*e| {
                total += e.chunk.cardinality();
            }

            return total;
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.entries.items.len == 0;
        }
        pub fn equals(self: *const Self, other: *const Self) bool {
            if (self == other) return true;
            if (self.entries.items.len != other.entries.items.len) return false;

            for (self.entries.items, other.entries.items) |*a, *b| {
                if (a.key != b.key or !Ops.containerEquals(&a.chunk, &b.chunk)) return false;
            }

            return true;
        }
        pub fn rank(self: *const Self, value: u32) u64 {
            const key: u16 = @intCast(value >> 16);
            const low: u16 = @truncate(value);
            var total: u64 = 0;

            for (self.entries.items) |*e| {
                if (e.key < key) {
                    total += e.chunk.cardinality();
                } else if (e.key == key) {
                    total += e.chunk.rank(low);

                    break;
                } else {
                    break;
                }
            }

            return total;
        }
        pub fn select(self: *const Self, idx: u64) ?u32 {
            var rem = idx;

            for (self.entries.items) |*e| {
                const card: u64 = e.chunk.cardinality();

                if (rem < card) {
                    const low = e.chunk.select(@intCast(rem));

                    return (@as(u32, e.key) << 16) | @as(u32, low);
                }

                rem -= card;
            }

            return null;
        }
        pub fn toArray(self: *const Self, allocator: Allocator) Allocator.Error![]u32 {
            const total = self.cardinality();
            const out = try allocator.alloc(u32, @intCast(total));
            var pos: usize = 0;

            for (self.entries.items) |*e| {
                const prefix: u32 = @as(u32, e.key) << 16;

                switch (e.chunk) {
                    .array => |*arr| {
                        for (arr.items.items) |v| {
                            out[pos] = prefix | v;
                            pos += 1;
                        }
                    },
                    .bitset => |*bmp| {
                        for (bmp.words, 0..) |w, wi| {
                            var word = w;
                            const word_base: u32 = prefix | (@as(u32, @intCast(wi)) << 6);

                            while (word != 0) {
                                out[pos] = word_base | @as(u32, @ctz(word));
                                pos += 1;
                                word &= word - 1;
                            }
                        }
                    },
                    .run => |*run| {
                        for (run.runs.items) |r| {
                            var v: u32 = r.start;
                            const end = r.end32();

                            while (v <= end) : (v += 1) {
                                out[pos] = prefix | v;
                                pos += 1;
                            }
                        }
                    },
                }
            }

            return out;
        }
        pub fn stats(self: *const Self) Stats {
            var s = Stats{
                .array_containers = 0,
                .bitmap_containers = 0,
                .run_containers = 0,
                .cardinality = 0,
                .bytes_used = self.entries.items.len * @sizeOf(u16),
            };

            for (self.entries.items) |*e| {
                switch (e.chunk) {
                    .array => s.array_containers += 1,
                    .bitset => s.bitmap_containers += 1,
                    .run => s.run_containers += 1,
                }

                s.cardinality += e.chunk.cardinality();
                s.bytes_used += e.chunk.byteSize();
            }

            return s;
        }
        pub fn containerKindForKey(self: *const Self, key: u16) ?ContainerKind {
            const idx = binarySearchEntry(self.entries.items, key) orelse return null;

            return std.meta.activeTag(self.entries.items[idx].chunk);
        }
        pub fn unionOf(allocator: Allocator, a: *const Self, b: *const Self) Allocator.Error!Self {
            var out = Self.empty;

            errdefer out.deinit(allocator);

            var i: usize = 0;
            var j: usize = 0;

            while (i < a.entries.items.len and j < b.entries.items.len) {
                const ka = a.entries.items[i].key;
                const kb = b.entries.items[j].key;

                if (ka < kb) {
                    var c = try a.entries.items[i].chunk.clone(allocator);

                    errdefer c.deinit(allocator);

                    try out.entries.append(allocator, .{ .key = ka, .chunk = c });

                    i += 1;
                } else if (kb < ka) {
                    var c = try b.entries.items[j].chunk.clone(allocator);

                    errdefer c.deinit(allocator);

                    try out.entries.append(allocator, .{ .key = kb, .chunk = c });

                    j += 1;
                } else {
                    var c = try Ops.containerUnion(allocator, &a.entries.items[i].chunk, &b.entries.items[j].chunk);

                    errdefer c.deinit(allocator);

                    try out.entries.append(allocator, .{ .key = ka, .chunk = c });

                    i += 1;
                    j += 1;
                }
            }

            while (i < a.entries.items.len) : (i += 1) {
                var c = try a.entries.items[i].chunk.clone(allocator);

                errdefer c.deinit(allocator);

                try out.entries.append(allocator, .{ .key = a.entries.items[i].key, .chunk = c });
            }

            while (j < b.entries.items.len) : (j += 1) {
                var c = try b.entries.items[j].chunk.clone(allocator);

                errdefer c.deinit(allocator);

                try out.entries.append(allocator, .{ .key = b.entries.items[j].key, .chunk = c });
            }

            return out;
        }
        pub fn intersectOf(allocator: Allocator, a: *const Self, b: *const Self) Allocator.Error!Self {
            var out = Self.empty;

            errdefer out.deinit(allocator);

            var i: usize = 0;
            var j: usize = 0;

            while (i < a.entries.items.len and j < b.entries.items.len) {
                const ka = a.entries.items[i].key;
                const kb = b.entries.items[j].key;

                if (ka < kb) {
                    i += 1;
                } else if (kb < ka) {
                    j += 1;
                } else {
                    if (try Ops.containerIntersect(allocator, &a.entries.items[i].chunk, &b.entries.items[j].chunk)) |res| {
                        var c = res;

                        errdefer c.deinit(allocator);

                        try out.entries.append(allocator, .{ .key = ka, .chunk = c });
                    }

                    i += 1;
                    j += 1;
                }
            }

            return out;
        }
        pub fn differenceOf(allocator: Allocator, a: *const Self, b: *const Self) Allocator.Error!Self {
            var out = Self.empty;

            errdefer out.deinit(allocator);

            var i: usize = 0;
            var j: usize = 0;

            while (i < a.entries.items.len and j < b.entries.items.len) {
                const ka = a.entries.items[i].key;
                const kb = b.entries.items[j].key;

                if (ka < kb) {
                    var c = try a.entries.items[i].chunk.clone(allocator);

                    errdefer c.deinit(allocator);

                    try out.entries.append(allocator, .{ .key = ka, .chunk = c });

                    i += 1;
                } else if (kb < ka) {
                    j += 1;
                } else {
                    if (try Ops.containerDifference(allocator, &a.entries.items[i].chunk, &b.entries.items[j].chunk)) |res| {
                        var c = res;

                        errdefer c.deinit(allocator);

                        try out.entries.append(allocator, .{ .key = ka, .chunk = c });
                    }

                    i += 1;
                    j += 1;
                }
            }

            while (i < a.entries.items.len) : (i += 1) {
                var c = try a.entries.items[i].chunk.clone(allocator);

                errdefer c.deinit(allocator);

                try out.entries.append(allocator, .{ .key = a.entries.items[i].key, .chunk = c });
            }

            return out;
        }
        pub fn xorOf(allocator: Allocator, a: *const Self, b: *const Self) Allocator.Error!Self {
            var out = Self.empty;

            errdefer out.deinit(allocator);

            var i: usize = 0;
            var j: usize = 0;

            while (i < a.entries.items.len and j < b.entries.items.len) {
                const ka = a.entries.items[i].key;
                const kb = b.entries.items[j].key;

                if (ka < kb) {
                    var c = try a.entries.items[i].chunk.clone(allocator);

                    errdefer c.deinit(allocator);

                    try out.entries.append(allocator, .{ .key = ka, .chunk = c });

                    i += 1;
                } else if (kb < ka) {
                    var c = try b.entries.items[j].chunk.clone(allocator);

                    errdefer c.deinit(allocator);

                    try out.entries.append(allocator, .{ .key = kb, .chunk = c });

                    j += 1;
                } else {
                    if (try Ops.containerXor(allocator, &a.entries.items[i].chunk, &b.entries.items[j].chunk)) |res| {
                        var c = res;

                        errdefer c.deinit(allocator);

                        try out.entries.append(allocator, .{ .key = ka, .chunk = c });
                    }

                    i += 1;
                    j += 1;
                }
            }

            while (i < a.entries.items.len) : (i += 1) {
                var c = try a.entries.items[i].chunk.clone(allocator);

                errdefer c.deinit(allocator);

                try out.entries.append(allocator, .{ .key = a.entries.items[i].key, .chunk = c });
            }

            while (j < b.entries.items.len) : (j += 1) {
                var c = try b.entries.items[j].chunk.clone(allocator);

                errdefer c.deinit(allocator);

                try out.entries.append(allocator, .{ .key = b.entries.items[j].key, .chunk = c });
            }

            return out;
        }
        pub fn unionWith(self: *Self, allocator: Allocator, other: *const Self) Allocator.Error!void {
            if (self == other or other.isEmpty()) return;

            if (self.isEmpty()) {
                const cloned = try other.clone(allocator);

                self.entries.deinit(allocator);

                self.* = cloned;

                return;
            }

            const merged_len = countUnionKeys(self.entries.items, other.entries.items);
            var new_entries = try std.ArrayList(Entry).initCapacity(allocator, merged_len);

            errdefer {
                for (new_entries.items) |*e| e.chunk.deinit(allocator);

                new_entries.deinit(allocator);
            }

            var i: usize = 0;
            var j: usize = 0;

            while (i < self.entries.items.len and j < other.entries.items.len) {
                const ka = self.entries.items[i].key;
                const kb = other.entries.items[j].key;

                if (ka < kb) {
                    new_entries.appendAssumeCapacity(.{ .key = ka, .chunk = self.entries.items[i].chunk });

                    self.entries.items[i].chunk = .{ .array = .{} };
                    i += 1;
                } else if (kb < ka) {
                    const c = try other.entries.items[j].chunk.clone(allocator);

                    new_entries.appendAssumeCapacity(.{ .key = kb, .chunk = c });

                    j += 1;
                } else {
                    const merged = try Ops.unionContainerInPlace(
                        allocator,
                        &self.entries.items[i].chunk,
                        &other.entries.items[j].chunk,
                    );

                    new_entries.appendAssumeCapacity(.{ .key = ka, .chunk = merged });

                    i += 1;
                    j += 1;
                }
            }

            while (i < self.entries.items.len) : (i += 1) {
                new_entries.appendAssumeCapacity(.{
                    .key = self.entries.items[i].key,
                    .chunk = self.entries.items[i].chunk,
                });

                self.entries.items[i].chunk = .{ .array = .{} };
            }

            while (j < other.entries.items.len) : (j += 1) {
                const c = try other.entries.items[j].chunk.clone(allocator);

                new_entries.appendAssumeCapacity(.{ .key = other.entries.items[j].key, .chunk = c });
            }

            self.entries.deinit(allocator);

            self.entries = new_entries;
        }
        pub fn intersectWith(self: *Self, allocator: Allocator, other: *const Self) Allocator.Error!void {
            if (self == other or self.isEmpty()) return;

            if (other.isEmpty()) {
                self.clearRetainingCapacity(allocator);

                return;
            }

            var i: usize = 0;
            var j: usize = 0;
            var write_idx: usize = 0;

            errdefer {
                const rem = self.entries.items.len - i;

                if (write_idx < i and rem > 0) {
                    std.mem.copyForwards(Entry, self.entries.items[write_idx .. write_idx + rem], self.entries.items[i..]);
                }

                self.entries.items.len = write_idx + rem;
            }

            while (i < self.entries.items.len and j < other.entries.items.len) {
                const ka = self.entries.items[i].key;
                const kb = other.entries.items[j].key;

                if (ka < kb) {
                    self.entries.items[i].chunk.deinit(allocator);

                    i += 1;
                } else if (kb < ka) {
                    j += 1;
                } else {
                    if (try Ops.intersectContainerInPlace(
                        allocator,
                        &self.entries.items[i].chunk,
                        &other.entries.items[j].chunk,
                    )) |kept| {
                        self.entries.items[write_idx] = .{ .key = ka, .chunk = kept };
                        write_idx += 1;
                    }

                    i += 1;
                    j += 1;
                }
            }

            while (i < self.entries.items.len) : (i += 1) {
                self.entries.items[i].chunk.deinit(allocator);
            }

            self.entries.items.len = write_idx;
        }
        pub fn differenceWith(self: *Self, allocator: Allocator, other: *const Self) Allocator.Error!void {
            if (self == other) {
                self.clearRetainingCapacity(allocator);

                return;
            }

            if (self.isEmpty() or other.isEmpty()) return;

            var i: usize = 0;
            var j: usize = 0;
            var write_idx: usize = 0;

            errdefer {
                const rem = self.entries.items.len - i;

                if (write_idx < i and rem > 0) {
                    std.mem.copyForwards(Entry, self.entries.items[write_idx .. write_idx + rem], self.entries.items[i..]);
                }

                self.entries.items.len = write_idx + rem;
            }

            while (i < self.entries.items.len and j < other.entries.items.len) {
                const ka = self.entries.items[i].key;
                const kb = other.entries.items[j].key;

                if (ka < kb) {
                    self.entries.items[write_idx] = self.entries.items[i];
                    write_idx += 1;
                    i += 1;
                } else if (kb < ka) {
                    j += 1;
                } else {
                    if (try Ops.diffContainerInPlace(
                        allocator,
                        &self.entries.items[i].chunk,
                        &other.entries.items[j].chunk,
                    )) |kept| {
                        self.entries.items[write_idx] = .{ .key = ka, .chunk = kept };
                        write_idx += 1;
                    }

                    i += 1;
                    j += 1;
                }
            }

            while (i < self.entries.items.len) : (i += 1) {
                self.entries.items[write_idx] = self.entries.items[i];
                write_idx += 1;
            }

            self.entries.items.len = write_idx;
        }
        pub fn xorWith(self: *Self, allocator: Allocator, other: *const Self) Allocator.Error!void {
            if (self == other) {
                self.clearRetainingCapacity(allocator);

                return;
            }

            if (other.isEmpty()) return;

            if (self.isEmpty()) {
                const cloned = try other.clone(allocator);

                self.entries.deinit(allocator);

                self.* = cloned;

                return;
            }

            const max_len = countUnionKeys(self.entries.items, other.entries.items);
            var new_entries = try std.ArrayList(Entry).initCapacity(allocator, max_len);

            errdefer {
                for (new_entries.items) |*e| e.chunk.deinit(allocator);

                new_entries.deinit(allocator);
            }

            var i: usize = 0;
            var j: usize = 0;

            while (i < self.entries.items.len and j < other.entries.items.len) {
                const ka = self.entries.items[i].key;
                const kb = other.entries.items[j].key;

                if (ka < kb) {
                    new_entries.appendAssumeCapacity(.{ .key = ka, .chunk = self.entries.items[i].chunk });

                    self.entries.items[i].chunk = .{ .array = .{} };
                    i += 1;
                } else if (kb < ka) {
                    const c = try other.entries.items[j].chunk.clone(allocator);

                    new_entries.appendAssumeCapacity(.{ .key = kb, .chunk = c });

                    j += 1;
                } else {
                    if (try Ops.xorContainerInPlace(
                        allocator,
                        &self.entries.items[i].chunk,
                        &other.entries.items[j].chunk,
                    )) |kept| {
                        new_entries.appendAssumeCapacity(.{ .key = ka, .chunk = kept });
                    }

                    i += 1;
                    j += 1;
                }
            }

            while (i < self.entries.items.len) : (i += 1) {
                new_entries.appendAssumeCapacity(.{
                    .key = self.entries.items[i].key,
                    .chunk = self.entries.items[i].chunk,
                });

                self.entries.items[i].chunk = .{ .array = .{} };
            }

            while (j < other.entries.items.len) : (j += 1) {
                const c = try other.entries.items[j].chunk.clone(allocator);

                new_entries.appendAssumeCapacity(.{ .key = other.entries.items[j].key, .chunk = c });
            }

            self.entries.deinit(allocator);

            self.entries = new_entries;
        }
        pub fn andCardinality(a: *const Self, b: *const Self) u64 {
            var total: u64 = 0;
            var i: usize = 0;
            var j: usize = 0;

            while (i < a.entries.items.len and j < b.entries.items.len) {
                const ka = a.entries.items[i].key;
                const kb = b.entries.items[j].key;

                if (ka < kb) {
                    i += 1;
                } else if (kb < ka) {
                    j += 1;
                } else {
                    total += Ops.containerAndCardinality(&a.entries.items[i].chunk, &b.entries.items[j].chunk);
                    i += 1;
                    j += 1;
                }
            }

            return total;
        }
        pub fn orCardinality(a: *const Self, b: *const Self) u64 {
            var total: u64 = 0;
            var i: usize = 0;
            var j: usize = 0;

            while (i < a.entries.items.len and j < b.entries.items.len) {
                const ka = a.entries.items[i].key;
                const kb = b.entries.items[j].key;

                if (ka < kb) {
                    total += a.entries.items[i].chunk.cardinality();
                    i += 1;
                } else if (kb < ka) {
                    total += b.entries.items[j].chunk.cardinality();
                    j += 1;
                } else {
                    total += Ops.containerOrCardinality(&a.entries.items[i].chunk, &b.entries.items[j].chunk);
                    i += 1;
                    j += 1;
                }
            }

            while (i < a.entries.items.len) : (i += 1) {
                total += a.entries.items[i].chunk.cardinality();
            }

            while (j < b.entries.items.len) : (j += 1) {
                total += b.entries.items[j].chunk.cardinality();
            }

            return total;
        }
    };
}
