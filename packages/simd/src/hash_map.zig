const builtin = @import("builtin");
const std = @import("std");
const config = @import("config.zig");
const Allocator = std.mem.Allocator;
const width = config.group_width;
const empty_byte = 0x80;
const deleted = 0xfe;

pub const BytesContext = struct {
    pub fn hash(_: BytesContext, key: []const u8) u64 {
        return std.hash.Wyhash.hash(0, key);
    }
    pub fn eql(_: BytesContext, a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }
};

pub const U64Context = struct {
    pub fn hash(_: U64Context, key: u64) u64 {
        var x = key +% 0x9e3779b97f4a7c15;
        x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
        x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;

        return x ^ (x >> 31);
    }
    pub fn eql(_: U64Context, a: u64, b: u64) bool {
        return a == b;
    }
};

pub const U32Context = struct {
    pub fn hash(_: U32Context, key: u32) u64 {
        return U64Context.hash(.{}, @as(u64, key));
    }

    pub fn eql(_: U32Context, a: u32, b: u32) bool {
        return a == b;
    }
};

pub fn ControlGroup(comptime force_scalar: bool) type {
    return struct {
        const nibble_mask = config.simdEnabled(force_scalar) and
            builtin.cpu.arch == .aarch64 and builtin.cpu.arch.endian() == .little;

        const Mask = if (nibble_mask) u64 else u16;
        const mask_shift = if (nibble_mask) 2 else 0;

        pub inline fn hasByte(group: *const [width]u8, byte: u8) bool {
            if (comptime nibble_mask) return matches(group, byte) != 0;

            if (comptime config.simdEnabled(force_scalar)) {
                const bytes: @Vector(width, u8) = group.*;

                return @reduce(.Or, bytes == @as(@Vector(width, u8), @splat(byte)));
            }

            for (group) |b| {
                if (b == byte) return true;
            }

            return false;
        }
        pub inline fn matches(group: *const [width]u8, byte: u8) Mask {
            if (comptime config.simdEnabled(force_scalar)) {
                const bytes: @Vector(width, u8) = group.*;
                const eq = bytes == @as(@Vector(width, u8), @splat(byte));

                if (comptime nibble_mask) {
                    const raw_bytes: @Vector(width, u8) = @select(
                        u8,
                        eq,
                        @as(@Vector(width, u8), @splat(0xff)),
                        @as(@Vector(width, u8), @splat(0)),
                    );

                    const pairs: @Vector(8, u16) = @bitCast(raw_bytes);
                    const narrowed: @Vector(8, u8) = @truncate(pairs >> @as(@Vector(8, u16), @splat(4)));
                    const packed64: u64 = @bitCast(narrowed);

                    return packed64 & 0x1111_1111_1111_1111;
                }

                const mask: u16 = @bitCast(eq);

                return if (builtin.cpu.arch.endian() == .little) mask else @bitReverse(mask);
            }

            var mask: u16 = 0;

            for (group, 0..) |b, i| {
                mask |= @as(u16, @intFromBool(b == byte)) << @intCast(i);
            }

            return mask;
        }
        pub inline fn firstLane(mask: Mask) usize {
            return @ctz(mask) >> mask_shift;
        }
    };
}

pub fn SimdMap(comptime K: type, comptime V: type, comptime Context: type) type {
    return SimdMapWithMode(K, V, Context, false);
}

pub fn SimdMapWithMode(comptime K: type, comptime V: type, comptime Context: type, comptime force_scalar: bool) type {
    return struct {
        const Self = @This();
        const ctx: Context = .{};
        const Entry = struct { key: K, value: V };
        const Group = ControlGroup(force_scalar);
        pub const empty: Self = .{};
        pub const GetOrPutResult = struct {
            key_ptr: *K,
            value_ptr: *V,
            found_existing: bool,
        };

        controls: []u8 = &.{},
        entries: []Entry = &.{},
        len: usize = 0,
        tombstones: usize = 0,
        pub fn init() Self {
            return .{};
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.controls);
            allocator.free(self.entries);

            self.* = .{};
        }

        pub fn count(self: *const Self) usize {
            return self.len;
        }
        pub fn capacity(self: *const Self) usize {
            return self.entries.len;
        }

        pub fn clearRetainingCapacity(self: *Self) void {
            @memset(self.controls, empty_byte);

            self.len = 0;
            self.tombstones = 0;
        }
        fn limit(cap: usize) usize {
            return cap - cap / 8;
        }
        pub fn ensureUnusedCapacity(self: *Self, allocator: Allocator, additional: usize) !void {
            if (additional > std.math.maxInt(usize) - self.len) return error.OutOfMemory;
            try self.ensureTotalCapacity(allocator, self.len + additional);
        }
        pub fn ensureTotalCapacity(self: *Self, allocator: Allocator, new_capacity: usize) !void {
            if (@max(self.len, new_capacity) <= limit(self.capacity()) - self.tombstones) return;

            var cap = @max(width, self.capacity());

            while (limit(cap) < new_capacity) {
                if (cap > std.math.maxInt(usize) / 2) return error.OutOfMemory;

                cap *= 2;
            }

            var next: Self = .{};

            errdefer next.deinit(allocator);

            next.controls = try allocator.alloc(u8, cap + width);
            next.entries = try allocator.alloc(Entry, cap);

            @memset(next.controls, empty_byte);

            for (0..self.capacity()) |i| {
                if (self.controls[i] >= empty_byte) continue;

                const key = self.entries[i].key;
                const hash = ctx.hash(key);
                const slot = next.probe(key, hash, true);

                next.insert(slot, hash, key);

                next.entries[slot].value = self.entries[i].value;
            }

            self.deinit(allocator);

            self.* = next;
        }
        fn setControl(self: *Self, i: usize, byte: u8) void {
            self.controls[i] = byte;

            if (i < width) self.controls[self.capacity() + i] = byte;
        }

        // A group is searched in full before an empty lane ends the probe.
        // A tombstone may precede an existing key in a later group.
        fn probe(self: *const Self, key: K, hash: u64, comptime inserting: bool) usize {
            const cap = self.capacity();
            const wrap = cap - 1;
            var base = @as(usize, @truncate(hash)) & wrap;
            var stride: usize = 0;
            var reuse = cap;

            // Triangular offsets visit every group once for power-of-two capacities.
            while (true) : ({
                stride += width;
                base = (base + stride) & wrap;
            }) {
                const group = self.controls[base..][0..width];
                var tags = Group.matches(group, @intCast(hash >> 57));

                while (tags != 0) : (tags &= tags - 1) {
                    const i = (base + Group.firstLane(tags)) & wrap;

                    if (ctx.eql(self.entries[i].key, key)) return i;
                }

                if (!inserting) {
                    if (Group.hasByte(group, empty_byte)) return cap;

                    continue;
                }

                if (self.tombstones != 0 and reuse == cap) {
                    const holes = Group.matches(group, deleted);

                    if (holes != 0) reuse = (base + Group.firstLane(holes)) & wrap;
                }

                const free = Group.matches(group, empty_byte);

                if (free != 0) {
                    if (reuse != cap) return reuse;

                    return (base + Group.firstLane(free)) & wrap;
                }
            }
        }
        fn lookup(self: *const Self, key: K) ?usize {
            if (self.len == 0) return null;

            const i = self.probe(key, ctx.hash(key), false);

            return if (i == self.capacity()) null else i;
        }
        pub fn get(self: *const Self, key: K) ?V {
            return self.entries[self.lookup(key) orelse return null].value;
        }
        pub fn getPtr(self: *Self, key: K) ?*V {
            return &self.entries[self.lookup(key) orelse return null].value;
        }

        pub fn contains(self: *const Self, key: K) bool {
            return self.lookup(key) != null;
        }

        pub fn remove(self: *Self, key: K) bool {
            const i = self.lookup(key) orelse return false;

            self.setControl(i, deleted);

            self.len -= 1;
            self.tombstones += 1;

            return true;
        }
        fn insert(self: *Self, i: usize, hash: u64, key: K) void {
            if (self.controls[i] == deleted) self.tombstones -= 1;

            self.setControl(i, @intCast(hash >> 57));

            self.entries[i].key = key;
            self.len += 1;
        }
        pub fn getOrPut(self: *Self, allocator: Allocator, key: K) !GetOrPutResult {
            if (self.capacity() == 0) try self.ensureTotalCapacity(allocator, 1);

            const hash = ctx.hash(key);
            const i = self.probe(key, hash, true);

            if (self.controls[i] == empty_byte and self.len + self.tombstones == limit(self.capacity())) {
                try self.ensureUnusedCapacity(allocator, 1);

                return self.finishPut(self.probe(key, hash, true), hash, key);
            }

            return self.finishPut(i, hash, key);
        }

        pub fn getOrPutAssumeCapacity(self: *Self, key: K) GetOrPutResult {
            std.debug.assert(self.capacity() > 0);

            const hash = ctx.hash(key);

            return self.finishPut(self.probe(key, hash, true), hash, key);
        }
        fn finishPut(self: *Self, i: usize, hash: u64, key: K) GetOrPutResult {
            const found = self.controls[i] < empty_byte;

            if (!found) {
                std.debug.assert(self.controls[i] == deleted or self.len + self.tombstones < limit(self.capacity()));
                self.insert(i, hash, key);
            }

            return .{
                .key_ptr = &self.entries[i].key,
                .value_ptr = &self.entries[i].value,
                .found_existing = found,
            };
        }
        pub fn put(self: *Self, allocator: Allocator, key: K, value: V) !void {
            const entry = try self.getOrPut(allocator, key);

            entry.value_ptr.* = value;
        }
    };
}
