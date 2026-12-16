const std = @import("std");
const config = @import("config.zig");
const Allocator = std.mem.Allocator;
pub const DenseBitSet = Dense(false);
pub const SimdBitSet = BitSet(false);
const Op = enum { merge, overlap, subtract };

fn mask(bit: usize) u64 {
    return @as(u64, 1) << @truncate(bit);
}

fn Words(comptime force_scalar: bool) type {
    return struct {
        const enabled = config.simdEnabled(force_scalar);
        const n = if (config.vector_bytes >= 32) 4 else 2;
        const V = @Vector(n, u64);

        fn combine(comptime op: Op, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
            return switch (op) {
                .merge => a | b,
                .overlap => a & b,
                .subtract => a & ~b,
            };
        }
        fn apply(comptime op: Op, dst: []u64, src: []const u64) void {
            const len = @min(dst.len, src.len);
            var i: usize = 0;

            if (enabled) {
                while (i + n <= len) : (i += n) {
                    const a: V = dst[i..][0..n].*;
                    const b: V = src[i..][0..n].*;
                    dst[i..][0..n].* = combine(op, a, b);
                }
            }

            while (i < len) : (i += 1) dst[i] = combine(op, dst[i], src[i]);
            if (op == .overlap) @memset(dst[len..], 0);
        }
        fn equal(a: []const u64, b: []const u64) bool {
            const len = @min(a.len, b.len);
            var i: usize = 0;

            if (enabled) {
                while (i + n <= len) : (i += n) {
                    const x: V = a[i..][0..n].*;
                    const y: V = b[i..][0..n].*;

                    if (@reduce(.Or, x != y)) return false;
                }
            }

            while (i < len) : (i += 1) if (a[i] != b[i]) return false;
            for (a[len..]) |x| if (x != 0) return false;
            for (b[len..]) |x| if (x != 0) return false;

            return true;
        }
        fn population(words: []const u64) usize {
            var total: usize = 0;
            var i: usize = 0;

            if (enabled) {
                var sums: V = @splat(0);

                while (i + n <= words.len) : (i += n) {
                    const v: V = words[i..][0..n].*;
                    sums += @intCast(@popCount(v));
                }

                total = @intCast(@reduce(.Add, sums));
            }

            for (words[i..]) |word| total += @popCount(word);

            return total;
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

            self.words[bit / 64] |= mask(bit);
        }

        pub fn unset(self: *Self, bit: usize) void {
            if (bit / 64 < self.words.len) self.words[bit / 64] &= ~mask(bit);
        }

        pub fn isSet(self: *const Self, bit: usize) bool {
            return bit / 64 < self.words.len and self.words[bit / 64] & mask(bit) != 0;
        }

        pub fn setAssumeCapacity(self: *Self, bit: usize) void {
            std.debug.assert(bit < self.words.len * 64);

            self.words[bit >> 6] |= @as(u64, 1) << @intCast(bit & 63);
        }

        pub fn clear(self: *Self) void {
            @memset(self.words, 0);
        }
        pub fn count(self: *const Self) usize {
            return W.population(self.words);
        }

        pub fn isEmpty(self: *const Self) bool {
            return W.equal(self.words, &.{});
        }
        pub fn equals(self: *const Self, other: *const Self) bool {
            return W.equal(self.words, other.words);
        }
        pub fn unionWith(self: *Self, allocator: Allocator, other: *const Self) !void {
            try self.ensureWords(allocator, other.words.len);

            W.apply(.merge, self.words, other.words);
        }
        pub fn intersectWith(self: *Self, other: *const Self) void {
            W.apply(.overlap, self.words, other.words);
        }
        pub fn differenceWith(self: *Self, other: *const Self) void {
            W.apply(.subtract, self.words, other.words);
        }
    };
}

const limit = 4096;
const ArrayChunk = std.array_list.Aligned(u16, .@"8");
const Block = [1024]u64;
const BitsetChunk = struct { words: *Block, size: usize };
const Entry = struct { key: u16, chunk: Container };

fn lowerBound(items: anytype, value: u16) usize {
    var lo: usize = 0;
    var hi = items.len;

    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const key = if (@TypeOf(items[mid]) == Entry) items[mid].key else items[mid];

        if (key < value) lo = mid + 1 else hi = mid;
    }

    return lo;
}

const Container = union(enum) {
    array: ArrayChunk,
    bitset: BitsetChunk,
    fn free(chunk: *Container, allocator: Allocator) void {
        switch (chunk.*) {
            .array => |*a| a.deinit(allocator),
            .bitset => |b| allocator.destroy(b.words),
        }
    }
    fn copy(chunk: *const Container, allocator: Allocator) !Container {
        switch (chunk.*) {
            .array => |a| return .{ .array = try a.clone(allocator) },
            .bitset => |b| {
                const words = try allocator.create(Block);

                words.* = b.words.*;

                return .{ .bitset = .{ .words = words, .size = b.size } };
            },
        }
    }
    fn size(chunk: *const Container) usize {
        return switch (chunk.*) {
            .array => |a| a.items.len,
            .bitset => |b| b.size,
        };
    }

    fn contains(chunk: *const Container, bit: u16) bool {
        switch (chunk.*) {
            .array => |a| {
                const i = lowerBound(a.items, bit);

                return i < a.items.len and a.items[i] == bit;
            },
            .bitset => |b| return b.words[bit / 64] & mask(bit) != 0,
        }
    }
    fn promote(chunk: *Container, allocator: Allocator) !void {
        const words = try allocator.create(Block);

        @memset(words, 0);

        const len = chunk.array.items.len;

        for (chunk.array.items) |bit| words[bit / 64] |= mask(bit);

        chunk.array.deinit(allocator);

        chunk.* = .{ .bitset = .{ .words = words, .size = len } };
    }
    fn add(chunk: *Container, allocator: Allocator, bit: u16) !void {
        if (chunk.* == .array) {
            const items = chunk.array.items;
            const i = lowerBound(items, bit);

            if (i < items.len and items[i] == bit) return;
            if (items.len < limit) return chunk.array.insert(allocator, i, bit);
            try chunk.promote(allocator);
        }

        const word = &chunk.bitset.words[bit / 64];
        chunk.bitset.size += @intFromBool(word.* & mask(bit) == 0);
        word.* |= mask(bit);
    }

    // Both representations fit the same aligned allocation. Snapshot before overwriting.
    fn demote(chunk: *Container) void {
        const b = chunk.bitset;

        if (b.size > limit) return;

        const snapshot = b.words.*;
        var a = ArrayChunk.fromOwnedSlice(std.mem.bytesAsSlice(u16, std.mem.asBytes(b.words)));

        a.clearRetainingCapacity();

        for (snapshot, 0..) |word, i| {
            var bits = word;

            while (bits != 0) : (bits &= bits - 1) {
                a.appendAssumeCapacity(@intCast(i * 64 + @ctz(bits)));
            }
        }

        chunk.* = .{ .array = a };
    }

    fn remove(chunk: *Container, bit: u16) void {
        switch (chunk.*) {
            .array => |*a| {
                const i = lowerBound(a.items, bit);

                if (i < a.items.len and a.items[i] == bit) _ = a.orderedRemove(i);
            },
            .bitset => |*b| {
                const word = &b.words[bit / 64];
                b.size -= @intFromBool(word.* & mask(bit) != 0);
                word.* &= ~mask(bit);

                chunk.demote();
            },
        }
    }
};

pub fn BitSet(comptime force_scalar: bool) type {
    return struct {
        const Self = @This();
        const W = Words(force_scalar);

        entries: std.ArrayList(Entry) = .empty,
        pub fn init() Self {
            return .{};
        }
        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.clearRetainingCapacity(allocator);
            self.entries.deinit(allocator);
        }

        pub fn clearRetainingCapacity(self: *Self, allocator: Allocator) void {
            for (self.entries.items) |*e| e.chunk.free(allocator);

            self.entries.clearRetainingCapacity();
        }
        pub fn clone(self: *const Self, allocator: Allocator) !Self {
            var result = init();

            errdefer result.deinit(allocator);

            try result.entries.ensureTotalCapacity(allocator, self.entries.items.len);

            for (self.entries.items) |*e| {
                result.entries.appendAssumeCapacity(.{ .key = e.key, .chunk = try e.chunk.copy(allocator) });
            }

            return result;
        }
        fn lookup(self: *const Self, key: u16) ?usize {
            const items = self.entries.items;
            const i = lowerBound(items, key);

            return if (i < items.len and items[i].key == key) i else null;
        }
        pub fn set(self: *Self, allocator: Allocator, bit: u32) !void {
            const key: u16 = @truncate(bit >> 16);
            const i = lowerBound(self.entries.items, key);

            if (i < self.entries.items.len and self.entries.items[i].key == key) {
                return self.entries.items[i].chunk.add(allocator, @truncate(bit));
            }

            try self.entries.ensureUnusedCapacity(allocator, 1);

            var chunk = Container{ .array = .empty };

            try chunk.add(allocator, @truncate(bit));

            self.entries.insertAssumeCapacity(i, .{ .key = key, .chunk = chunk });
        }
        fn drop(self: *Self, allocator: Allocator, i: usize) void {
            self.entries.items[i].chunk.free(allocator);

            _ = self.entries.orderedRemove(i);
        }
        pub fn unset(self: *Self, allocator: Allocator, bit: u32) void {
            const i = self.lookup(@truncate(bit >> 16)) orelse return;
            const chunk = &self.entries.items[i].chunk;

            chunk.remove(@truncate(bit));

            if (chunk.size() == 0) self.drop(allocator, i);
        }

        pub fn isSet(self: *const Self, bit: u32) bool {
            const i = self.lookup(@truncate(bit >> 16)) orelse return false;

            return self.entries.items[i].chunk.contains(@truncate(bit));
        }
        pub fn count(self: *const Self) u64 {
            var total: u64 = 0;

            for (self.entries.items) |*e| total += e.chunk.size();

            return total;
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.entries.items.len == 0;
        }
        pub fn equals(self: *const Self, other: *const Self) bool {
            if (self.entries.items.len != other.entries.items.len) return false;

            for (self.entries.items, other.entries.items) |a, b| {
                if (a.key != b.key or a.chunk.size() != b.chunk.size()) return false;

                switch (a.chunk) {
                    .array => |arr| if (!std.mem.eql(u16, arr.items, b.chunk.array.items)) return false,
                    .bitset => |bits| if (!W.equal(bits.words, b.chunk.bitset.words)) return false,
                }
            }

            return true;
        }
        pub fn unionWith(self: *Self, allocator: Allocator, other: *const Self) !void {
            if (self == other) return;

            for (other.entries.items) |*e| {
                const i = lowerBound(self.entries.items, e.key);

                if (i == self.entries.items.len or self.entries.items[i].key != e.key) {
                    try self.entries.ensureUnusedCapacity(allocator, 1);

                    self.entries.insertAssumeCapacity(i, .{ .key = e.key, .chunk = try e.chunk.copy(allocator) });

                    continue;
                }

                const chunk = &self.entries.items[i].chunk;

                switch (e.chunk) {
                    .array => |a| for (a.items) |bit| try chunk.add(allocator, bit),
                    .bitset => |b| {
                        if (chunk.* == .array) try chunk.promote(allocator);

                        W.apply(.merge, chunk.bitset.words, b.words);

                        chunk.bitset.size = W.population(chunk.bitset.words);
                    },
                }
            }
        }
        fn filter(self: *Self, allocator: Allocator, other: *const Self, comptime op: Op) void {
            if (self == other) {
                if (op == .subtract) self.clearRetainingCapacity(allocator);

                return;
            }

            var i = self.entries.items.len;

            while (i > 0) {
                i -= 1;
                const e = &self.entries.items[i];

                const j = other.lookup(e.key) orelse {
                    if (op == .overlap) self.drop(allocator, i);

                    continue;
                };

                const rhs = &other.entries.items[j].chunk;
                const chunk = &e.chunk;

                switch (chunk.*) {
                    .array => |*a| {
                        var len: usize = 0;

                        for (a.items) |bit| {
                            if (rhs.contains(bit) == (op == .overlap)) {
                                a.items[len] = bit;
                                len += 1;
                            }
                        }

                        a.items.len = len;
                    },
                    .bitset => |b| {
                        switch (rhs.*) {
                            .bitset => |r| W.apply(op, b.words, r.words),
                            .array => |a| {
                                if (op == .overlap) {
                                    var kept: Block = @splat(0);

                                    for (a.items) |bit| kept[bit / 64] |= b.words[bit / 64] & mask(bit);

                                    b.words.* = kept;
                                } else {
                                    for (a.items) |bit| b.words[bit / 64] &= ~mask(bit);
                                }
                            },
                        }

                        chunk.bitset.size = W.population(b.words);

                        chunk.demote();
                    },
                }

                if (chunk.size() == 0) self.drop(allocator, i);
            }
        }
        pub fn intersectWith(self: *Self, allocator: Allocator, other: *const Self) !void {
            self.filter(allocator, other, .overlap);
        }
        pub fn differenceWith(self: *Self, allocator: Allocator, other: *const Self) void {
            self.filter(allocator, other, .subtract);
        }
    };
}
