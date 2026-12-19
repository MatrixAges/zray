const std = @import("std");
const builtin = @import("builtin");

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
    bitmap,
    run,
};

pub const Stats = struct {
    array_containers: usize,
    bitmap_containers: usize,
    run_containers: usize,
    cardinality: u64,
    bytes_used: usize,
};

const use_avx2 = builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .avx2);
const simd_u64_lanes: comptime_int = if (use_avx2) 4 else 2;
const simd_u8_lanes: comptime_int = simd_u64_lanes * 8;
const VecU64 = @Vector(simd_u64_lanes, u64);
const VecU8 = @Vector(simd_u8_lanes, u8);
const VecU16 = @Vector(simd_u8_lanes, u16);
const VecU32 = @Vector(simd_u8_lanes, u32);
const Vec8u16 = @Vector(8, u16);

const AlignedWords = struct {
    data: [BITMAP_WORDS]u64 align(64),
};

const ArrayContainer = struct {
    items: std.ArrayList(u16) = .empty,
    fn deinit(self: *ArrayContainer, allocator: std.mem.Allocator) void {
        self.items.deinit(allocator);
    }
    fn clone(self: *const ArrayContainer, allocator: std.mem.Allocator) std.mem.Allocator.Error!ArrayContainer {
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
    fn allocZero(allocator: std.mem.Allocator) std.mem.Allocator.Error!BitmapContainer {
        const block = try allocator.create(AlignedWords);

        @memset(&block.data, 0);

        return .{
            .words = &block.data,
            .card = 0,
        };
    }
    fn allocUninit(allocator: std.mem.Allocator) std.mem.Allocator.Error!BitmapContainer {
        const block = try allocator.create(AlignedWords);

        return .{
            .words = &block.data,
            .card = 0,
        };
    }
    fn deinit(self: *BitmapContainer, allocator: std.mem.Allocator) void {
        const block: *AlignedWords = @fieldParentPtr("data", self.words);

        allocator.destroy(block);
    }
    fn clone(self: *const BitmapContainer, allocator: std.mem.Allocator) std.mem.Allocator.Error!BitmapContainer {
        var out = try allocUninit(allocator);

        @memcpy(out.words, self.words);

        out.card = self.card;

        return out;
    }
    inline fn contains(self: *const BitmapContainer, val: u16) bool {
        const w = val >> 6;
        const bit = @as(u64, 1) << @truncate(val);

        return (self.words[w] & bit) != 0;
    }

    inline fn addBit(self: *BitmapContainer, val: u16) void {
        const w = val >> 6;
        const bit = @as(u64, 1) << @truncate(val);
        const old = self.words[w];
        self.words[w] = old | bit;
        self.card += @intFromBool((old & bit) == 0);
    }

    inline fn removeBit(self: *BitmapContainer, val: u16) void {
        const w = val >> 6;
        const bit = @as(u64, 1) << @truncate(val);
        const old = self.words[w];
        self.words[w] = old & ~bit;
        self.card -= @intFromBool((old & bit) != 0);
    }

    inline fn toggleBit(self: *BitmapContainer, val: u16) void {
        const w = val >> 6;
        const bit = @as(u64, 1) << @truncate(val);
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
        const mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (val & 63));
        total += @popCount(self.words[w] & mask);

        return total;
    }
    fn select(self: *const BitmapContainer, idx: u32) u16 {
        var rem = idx;

        for (self.words, 0..) |w, wi| {
            const p: u32 = @popCount(w);

            if (rem < p) {
                return selectInWord(wi, w, rem);
            }

            rem -= p;
        }

        unreachable;
    }
};

const RunContainer = struct {
    runs: std.ArrayList(Run) = .empty,
    fn deinit(self: *RunContainer, allocator: std.mem.Allocator) void {
        self.runs.deinit(allocator);
    }
    fn clone(self: *const RunContainer, allocator: std.mem.Allocator) std.mem.Allocator.Error!RunContainer {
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

            if (rem < c) {
                return @intCast(@as(u32, r.start) + rem);
            }

            rem -= c;
        }

        unreachable;
    }
};

const Container = union(ContainerKind) {
    array: ArrayContainer,
    bitmap: BitmapContainer,
    run: RunContainer,
    fn deinit(self: *Container, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .array => |*a| a.deinit(allocator),
            .bitmap => |*b| b.deinit(allocator),
            .run => |*r| r.deinit(allocator),
        }
    }
    fn clone(self: *const Container, allocator: std.mem.Allocator) std.mem.Allocator.Error!Container {
        return switch (self.*) {
            .array => |*a| .{ .array = try a.clone(allocator) },
            .bitmap => |*b| .{ .bitmap = try b.clone(allocator) },
            .run => |*r| .{ .run = try r.clone(allocator) },
        };
    }
    fn cardinality(self: *const Container) u32 {
        return switch (self.*) {
            .array => |*a| @intCast(a.items.items.len),
            .bitmap => |*b| b.card,
            .run => |*r| r.cardinality(),
        };
    }

    fn contains(self: *const Container, val: u16) bool {
        return switch (self.*) {
            .array => |*a| a.contains(val),
            .bitmap => |*b| b.contains(val),
            .run => |*r| r.contains(val),
        };
    }
    fn rank(self: *const Container, val: u16) u32 {
        return switch (self.*) {
            .array => |*a| a.rank(val),
            .bitmap => |*b| b.rank(val),
            .run => |*r| r.rank(val),
        };
    }
    fn select(self: *const Container, idx: u32) u16 {
        return switch (self.*) {
            .array => |*a| a.select(idx),
            .bitmap => |*b| b.select(idx),
            .run => |*r| r.select(idx),
        };
    }
    fn byteSize(self: *const Container) usize {
        return switch (self.*) {
            .array => |*a| 2 + a.items.items.len * 2,
            .bitmap => BITMAP_WORDS * 8,
            .run => |*r| 2 + r.runs.items.len * 4,
        };
    }
};

// ============================================================================
// SIMD Bitwise & Popcount Kernels
// ============================================================================

const BitmapBinOp = enum {
    bit_or,
    bit_and,
    bit_andnot,
    bit_xor,
};

fn popcountWordsSlice(words: []const u64) u32 {
    var total: u32 = 0;

    for (words) |w| {
        total += @popCount(w);
    }

    return total;
}

fn popcountBitmap(words: *const align(64) [BITMAP_WORDS]u64) u32 {
    var total_u16: VecU16 = @splat(0);
    const bytes_ptr: [*]const u8 = @ptrCast(words);
    var off: usize = 0;
    const chunks_per_block = 256 / simd_u8_lanes;

    while (off < BITMAP_WORDS * 8) : (off += 256) {
        var acc: VecU8 = @splat(0);

        inline for (0..chunks_per_block) |k| {
            const chunk: VecU8 = bytes_ptr[off + k * simd_u8_lanes ..][0..simd_u8_lanes].*;
            acc += @popCount(chunk);
        }

        total_u16 += @as(VecU16, acc);
    }

    return @reduce(.Add, @as(VecU32, total_u16));
}

fn bitmapBinOp(
    comptime op: BitmapBinOp,
    dst: ?*align(64) [BITMAP_WORDS]u64,
    a: *const align(64) [BITMAP_WORDS]u64,
    b: *const align(64) [BITMAP_WORDS]u64,
) u32 {
    var total_u16: VecU16 = @splat(0);
    var i: usize = 0;
    const steps_per_block = 32 / simd_u64_lanes;

    while (i < BITMAP_WORDS) : (i += 32) {
        var acc: VecU8 = @splat(0);

        inline for (0..steps_per_block) |s| {
            const idx = i + s * simd_u64_lanes;
            const va: VecU64 = a[idx..][0..simd_u64_lanes].*;
            const vb: VecU64 = b[idx..][0..simd_u64_lanes].*;

            const vr: VecU64 = switch (op) {
                .bit_or => va | vb,
                .bit_and => va & vb,
                .bit_andnot => va & ~vb,
                .bit_xor => va ^ vb,
            };

            if (dst) |d| {
                d[idx..][0..simd_u64_lanes].* = vr;
            }

            acc += @popCount(@as(VecU8, @bitCast(vr)));
        }

        total_u16 += @as(VecU16, acc);
    }

    return @reduce(.Add, @as(VecU32, total_u16));
}

fn countRunsInBitmap(words: *const align(64) [BITMAP_WORDS]u64) u32 {
    const carry_mask: [simd_u64_lanes]i32 = comptime blk: {
        var m: [simd_u64_lanes]i32 = undefined;
        m[0] = -@as(i32, simd_u64_lanes);

        for (1..simd_u64_lanes) |k| {
            m[k] = @intCast(k - 1);
        }

        break :blk m;
    };

    const shift_one: VecU64 = @splat(1);
    const shift_msb: VecU64 = @splat(63);
    var prev_v: VecU64 = @splat(0);
    var total_u16: VecU16 = @splat(0);
    var i: usize = 0;
    const steps_per_block = 32 / simd_u64_lanes;

    while (i < BITMAP_WORDS) : (i += 32) {
        var acc: VecU8 = @splat(0);

        inline for (0..steps_per_block) |s| {
            const idx = i + s * simd_u64_lanes;
            const v: VecU64 = words[idx..][0..simd_u64_lanes].*;
            const carry = @shuffle(u64, v, prev_v, carry_mask) >> shift_msb;
            const transitions = v & ~((v << shift_one) | carry);

            prev_v = v;
            acc += @popCount(@as(VecU8, @bitCast(transitions)));
        }

        total_u16 += @as(VecU16, acc);
    }

    return @reduce(.Add, @as(VecU32, total_u16));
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

// ============================================================================
// Binary Search & Scalar Helpers
// ============================================================================

inline fn selectInWord(word_idx: usize, word: u64, rem: u32) u16 {
    var x = word;
    var k = rem;

    while (k > 0) : (k -= 1) {
        x &= x - 1;
    }

    return @intCast((word_idx << 6) | @ctz(x));
}

fn lowerBoundU16(items: []const u16, target: u16) usize {
    var lo: usize = 0;
    var hi: usize = items.len;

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
    var hi: usize = items.len;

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
    var hi: usize = runs.len;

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

fn arrayToBitmap(allocator: std.mem.Allocator, arr: *const ArrayContainer) std.mem.Allocator.Error!BitmapContainer {
    var bmp = try BitmapContainer.allocZero(allocator);

    for (arr.items.items) |v| {
        const w = v >> 6;
        const bit = @as(u64, 1) << @truncate(v);
        bmp.words[w] |= bit;
    }

    bmp.card = @intCast(arr.items.items.len);

    return bmp;
}

fn bitmapToArray(allocator: std.mem.Allocator, bmp: *const BitmapContainer) std.mem.Allocator.Error!ArrayContainer {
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

fn arrayToRun(allocator: std.mem.Allocator, arr: *const ArrayContainer) std.mem.Allocator.Error!RunContainer {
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

fn bitmapToRun(allocator: std.mem.Allocator, bmp: *const BitmapContainer, known_runs: ?u32) std.mem.Allocator.Error!RunContainer {
    const num_runs = known_runs orelse countRunsInBitmap(bmp.words);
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

fn runToArray(allocator: std.mem.Allocator, run: *const RunContainer, card: u32) std.mem.Allocator.Error!ArrayContainer {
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

fn runToBitmap(allocator: std.mem.Allocator, run: *const RunContainer) std.mem.Allocator.Error!BitmapContainer {
    var bmp = try BitmapContainer.allocZero(allocator);

    for (run.runs.items) |r| {
        bmp.setRange(r.start, @intCast(r.end32()));
    }

    return bmp;
}

fn runToNonRun(allocator: std.mem.Allocator, run: *const RunContainer, card: u32) std.mem.Allocator.Error!Container {
    if (card <= ARRAY_MAX_CARDINALITY) {
        return .{ .array = try runToArray(allocator, run, card) };
    }

    return .{ .bitmap = try runToBitmap(allocator, run) };
}

fn normalizeBitmap(allocator: std.mem.Allocator, bmp: *BitmapContainer) std.mem.Allocator.Error!?Container {
    if (bmp.card == 0) {
        bmp.deinit(allocator);

        return null;
    }

    if (bmp.card <= ARRAY_MAX_CARDINALITY) {
        const arr = try bitmapToArray(allocator, bmp);

        bmp.deinit(allocator);

        return .{ .array = arr };
    }

    return .{ .bitmap = bmp.* };
}

fn normalizeRun(allocator: std.mem.Allocator, run: *RunContainer) std.mem.Allocator.Error!?Container {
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

fn createContainerFromValue(allocator: std.mem.Allocator, val: u16) std.mem.Allocator.Error!Container {
    var list: std.ArrayList(u16) = .empty;

    errdefer list.deinit(allocator);

    try list.append(allocator, val);

    return .{ .array = .{ .items = list } };
}

fn createContainerFromRange(allocator: std.mem.Allocator, min16: u16, max16: u16) std.mem.Allocator.Error!Container {
    const count: u32 = @as(u32, max16) - @as(u32, min16) + 1;

    if (count <= ARRAY_MAX_CARDINALITY) {
        var list = try std.ArrayList(u16).initCapacity(allocator, count);

        errdefer list.deinit(allocator);

        var v: u32 = min16;

        while (v <= max16) : (v += 1) {
            list.appendAssumeCapacity(@intCast(v));
        }

        return .{ .array = .{ .items = list } };
    }

    var bmp = try BitmapContainer.allocZero(allocator);

    bmp.setRange(min16, max16);

    return .{ .bitmap = bmp };
}

fn containerAdd(c: *Container, allocator: std.mem.Allocator, val: u16) std.mem.Allocator.Error!void {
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

            c.* = .{ .bitmap = bmp };
        },
        .bitmap => |*bmp| {
            bmp.addBit(val);
        },
        .run => |*run| {
            try runAdd(c, run, allocator, val);
        },
    }
}

fn runAdd(c: *Container, run: *RunContainer, allocator: std.mem.Allocator, val: u16) std.mem.Allocator.Error!void {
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

fn containerAddRange(c: *Container, allocator: std.mem.Allocator, min16: u16, max16: u16) std.mem.Allocator.Error!void {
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

            c.* = .{ .bitmap = bmp };
        },
        .bitmap => |*bmp| {
            bmp.setRange(min16, max16);
        },
        .run => |*run| {
            try runAddRange(c, run, allocator, min16, max16);
        },
    }
}

fn runAddRange(
    c: *Container,
    run: *RunContainer,
    allocator: std.mem.Allocator,
    min16: u16,
    max16: u16,
) std.mem.Allocator.Error!void {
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

/// Removes `val` from `c`. Returns `true` if `c` became empty (caller must deinit & remove).
fn containerRemove(c: *Container, allocator: std.mem.Allocator, val: u16) bool {
    switch (c.*) {
        .array => |*arr| {
            const idx = binarySearchU16(arr.items.items, val) orelse return false;

            _ = arr.items.orderedRemove(idx);

            return arr.items.items.len == 0;
        },
        .bitmap => |*bmp| {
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
        .run => |*run| {
            return runRemove(c, run, allocator, val);
        },
    }
}

fn runRemove(c: *Container, run: *RunContainer, allocator: std.mem.Allocator, val: u16) bool {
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

    const left = Run{
        .start = r.start,
        .length = @intCast(val32 - r.start - 1),
    };

    const right = Run{
        .start = val + 1,
        .length = @intCast(r_end - val32 - 1),
    };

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
    allocator: std.mem.Allocator,
    min16: u16,
    max16: u16,
) std.mem.Allocator.Error!bool {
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
        .bitmap => |*bmp| {
            bmp.clearRange(min16, max16);

            if (bmp.card == 0) return true;

            if (bmp.card <= ARRAY_MAX_CARDINALITY) {
                const arr = try bitmapToArray(allocator, bmp);

                bmp.deinit(allocator);

                c.* = .{ .array = arr };
            }

            return false;
        },
        .run => |*run| {
            return runRemoveRange(c, run, allocator, min16, max16);
        },
    }
}

fn runRemoveRange(
    c: *Container,
    run: *RunContainer,
    allocator: std.mem.Allocator,
    min16: u16,
    max16: u16,
) std.mem.Allocator.Error!bool {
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

        const left = Run{
            .start = old_r.start,
            .length = @intCast(min32 - old_r.start - 1),
        };

        const right = Run{
            .start = max16 + 1,
            .length = @intCast(old_r.end32() - max32 - 1),
        };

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

fn containerEquals(a: *const Container, b: *const Container) bool {
    const tag_a = std.meta.activeTag(a.*);
    const tag_b = std.meta.activeTag(b.*);

    if (tag_a == tag_b) {
        return switch (a.*) {
            .array => |*aa| std.mem.eql(u16, aa.items.items, b.array.items.items),
            .bitmap => |*ab| ab.card == b.bitmap.card and std.mem.eql(u64, ab.words, b.bitmap.words),
            .run => |*ar| runsEql(ar.runs.items, b.run.runs.items),
        };
    }

    return switch (a.*) {
        .array => |*arr| switch (b.*) {
            .bitmap => |*bmp| arrayEqualsBitmap(arr, bmp),
            .run => |*run| arrayEqualsRun(arr, run),
            .array => unreachable,
        },
        .bitmap => |*bmp| switch (b.*) {
            .array => |*arr| arrayEqualsBitmap(arr, bmp),
            .run => |*run| bitmapEqualsRun(bmp, run),
            .bitmap => unreachable,
        },
        .run => |*run| switch (b.*) {
            .array => |*arr| arrayEqualsRun(arr, run),
            .bitmap => |*bmp| bitmapEqualsRun(bmp, run),
            .run => unreachable,
        },
    };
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

fn bitmapEqualsRun(bmp: *const BitmapContainer, run: *const RunContainer) bool {
    if (bmp.card != run.cardinality()) return false;

    for (run.runs.items) |r| {
        if (!bitmapHasAllBitsInRange(bmp.words, r.start, @intCast(r.end32()))) return false;
    }

    return true;
}

fn bitmapHasAllBitsInRange(words: *const [BITMAP_WORDS]u64, min16: u16, max16: u16) bool {
    const w0: usize = min16 >> 6;
    const w1: usize = max16 >> 6;
    const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
    const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));

    if (w0 == w1) {
        const mask = first_mask & last_mask;

        return (words[w0] & mask) == mask;
    }

    if ((words[w0] & first_mask) != first_mask) return false;

    for (words[w0 + 1 .. w1]) |w| {
        if (w != ~@as(u64, 0)) return false;
    }

    return (words[w1] & last_mask) == last_mask;
}

fn containerAndCardinality(a: *const Container, b: *const Container) u64 {
    return switch (a.*) {
        .array => |*aa| switch (b.*) {
            .array => |*ba| arrayAndCardinality(aa.items.items, ba.items.items),
            .bitmap => |*bb| arrayBitmapAndCardinality(aa.items.items, bb),
            .run => |*br| arrayRunAndCardinality(aa.items.items, br.runs.items),
        },
        .bitmap => |*ab| switch (b.*) {
            .array => |*ba| arrayBitmapAndCardinality(ba.items.items, ab),
            .bitmap => |*bb| bitmapBinOp(.bit_and, null, ab.words, bb.words),
            .run => |*br| bitmapRunAndCardinality(ab, br.runs.items),
        },
        .run => |*ar| switch (b.*) {
            .array => |*ba| arrayRunAndCardinality(ba.items.items, ar.runs.items),
            .bitmap => |*bb| bitmapRunAndCardinality(bb, ar.runs.items),
            .run => |*br| runAndCardinality(ar.runs.items, br.runs.items),
        },
    };
}

fn containerOrCardinality(a: *const Container, b: *const Container) u64 {
    if (a.* == .bitmap and b.* == .bitmap) {
        return bitmapBinOp(.bit_or, null, a.bitmap.words, b.bitmap.words);
    }

    const ca: u64 = a.cardinality();
    const cb: u64 = b.cardinality();

    return ca + cb - containerAndCardinality(a, b);
}

fn arrayAndCardinality(a: []const u16, b: []const u16) u64 {
    const short = if (a.len <= b.len) a else b;
    const long = if (a.len <= b.len) b else a;

    if (short.len == 0) return 0;

    var count: u64 = 0;

    if (long.len >= short.len * 64) {
        var pos: usize = 0;

        for (short) |v| {
            const res = gallopFindU16(long, pos, v);

            pos = res.pos;

            if (res.found) {
                count += 1;
                pos += 1;
            }

            if (pos >= long.len) break;
        }

        return count;
    }

    var i: usize = 0;
    var j: usize = 0;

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
            count += 1;
        }

        j += 1;
    }

    while (i < short.len and j < long.len) {
        if (short[i] == long[j]) {
            count += 1;
            i += 1;
            j += 1;
        } else if (short[i] < long[j]) {
            i += 1;
        } else {
            j += 1;
        }
    }

    return count;
}

fn arrayBitmapAndCardinality(arr: []const u16, bmp: *const BitmapContainer) u64 {
    var count: u64 = 0;

    for (arr) |v| {
        count += @intFromBool(bmp.contains(v));
    }

    return count;
}

fn arrayRunAndCardinality(arr: []const u16, runs: []const Run) u64 {
    var count: u64 = 0;
    var ai: usize = 0;
    var ri: usize = 0;

    while (ai < arr.len and ri < runs.len) {
        const v: u32 = arr[ai];
        const r_end = runs[ri].end32();

        if (v < runs[ri].start) {
            ai += 1;
        } else if (v <= r_end) {
            count += 1;
            ai += 1;
        } else {
            ri += 1;
        }
    }

    return count;
}

fn bitmapRunAndCardinality(bmp: *const BitmapContainer, runs: []const Run) u64 {
    var count: u64 = 0;

    for (runs) |r| {
        const min16 = r.start;
        const max16: u16 = @intCast(r.end32());
        const w0: usize = min16 >> 6;
        const w1: usize = max16 >> 6;
        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min16);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max16 & 63));

        if (w0 == w1) {
            count += @popCount(bmp.words[w0] & (first_mask & last_mask));
        } else {
            count += @popCount(bmp.words[w0] & first_mask);
            count += popcountWordsSlice(bmp.words[w0 + 1 .. w1]);
            count += @popCount(bmp.words[w1] & last_mask);
        }
    }

    return count;
}

fn runAndCardinality(a: []const Run, b: []const Run) u64 {
    var count: u64 = 0;
    var i: usize = 0;
    var j: usize = 0;

    while (i < a.len and j < b.len) {
        const ae = a[i].end32();
        const be = b[j].end32();
        const lo = @max(@as(u32, a[i].start), @as(u32, b[j].start));
        const hi = @min(ae, be);

        if (lo <= hi) {
            count += hi - lo + 1;
        }

        if (ae < be) {
            i += 1;
        } else {
            j += 1;
        }
    }

    return count;
}

fn containerUnion(
    allocator: std.mem.Allocator,
    a: *const Container,
    b: *const Container,
) std.mem.Allocator.Error!Container {
    return switch (a.*) {
        .array => |*aa| switch (b.*) {
            .array => |*ba| arrayUnionArray(allocator, aa.items.items, ba.items.items),
            .bitmap => |*bb| arrayUnionBitmap(allocator, aa.items.items, bb),
            .run => |*br| runUnionArray(allocator, br.runs.items, aa.items.items),
        },
        .bitmap => |*ab| switch (b.*) {
            .array => |*ba| arrayUnionBitmap(allocator, ba.items.items, ab),
            .bitmap => |*bb| blk: {
                var dst = try BitmapContainer.allocUninit(allocator);

                dst.card = bitmapBinOp(.bit_or, dst.words, ab.words, bb.words);

                break :blk .{ .bitmap = dst };
            },
            .run => |*br| bitmapUnionRun(allocator, ab, br.runs.items),
        },
        .run => |*ar| switch (b.*) {
            .array => |*ba| runUnionArray(allocator, ar.runs.items, ba.items.items),
            .bitmap => |*bb| bitmapUnionRun(allocator, bb, ar.runs.items),
            .run => |*br| runUnionRun(allocator, ar.runs.items, br.runs.items),
        },
    };
}

fn arrayUnionArray(allocator: std.mem.Allocator, a: []const u16, b: []const u16) std.mem.Allocator.Error!Container {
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

    return .{ .bitmap = bmp };
}

fn arrayUnionBitmap(
    allocator: std.mem.Allocator,
    arr: []const u16,
    bmp: *const BitmapContainer,
) std.mem.Allocator.Error!Container {
    var dst = try bmp.clone(allocator);

    for (arr) |v| {
        dst.addBit(v);
    }

    return .{ .bitmap = dst };
}

fn bitmapUnionRun(
    allocator: std.mem.Allocator,
    bmp: *const BitmapContainer,
    runs: []const Run,
) std.mem.Allocator.Error!Container {
    var dst = try bmp.clone(allocator);

    for (runs) |r| {
        dst.setRange(r.start, @intCast(r.end32()));
    }

    return .{ .bitmap = dst };
}

fn appendOrMergeRun(
    runs: *std.ArrayList(Run),
    allocator: std.mem.Allocator,
    start: u16,
    end32: u32,
) std.mem.Allocator.Error!void {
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

fn runUnionRun(
    allocator: std.mem.Allocator,
    a: []const Run,
    b: []const Run,
) std.mem.Allocator.Error!Container {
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

    return (try normalizeRun(allocator, &out)).?;
}

fn runUnionArray(
    allocator: std.mem.Allocator,
    runs: []const Run,
    arr: []const u16,
) std.mem.Allocator.Error!Container {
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

    return (try normalizeRun(allocator, &out)).?;
}

fn containerIntersect(
    allocator: std.mem.Allocator,
    a: *const Container,
    b: *const Container,
) std.mem.Allocator.Error!?Container {
    return switch (a.*) {
        .array => |*aa| switch (b.*) {
            .array => |*ba| arrayIntersectArray(allocator, aa.items.items, ba.items.items),
            .bitmap => |*bb| arrayIntersectBitmap(allocator, aa.items.items, bb),
            .run => |*br| arrayIntersectRun(allocator, aa.items.items, br.runs.items),
        },
        .bitmap => |*ab| switch (b.*) {
            .array => |*ba| arrayIntersectBitmap(allocator, ba.items.items, ab),
            .bitmap => |*bb| blk: {
                var dst = try BitmapContainer.allocUninit(allocator);

                errdefer dst.deinit(allocator);

                dst.card = bitmapBinOp(.bit_and, dst.words, ab.words, bb.words);

                break :blk try normalizeBitmap(allocator, &dst);
            },
            .run => |*br| bitmapIntersectRun(allocator, ab, br),
        },
        .run => |*ar| switch (b.*) {
            .array => |*ba| arrayIntersectRun(allocator, ba.items.items, ar.runs.items),
            .bitmap => |*bb| bitmapIntersectRun(allocator, bb, ar),
            .run => |*br| runIntersectRun(allocator, ar.runs.items, br.runs.items),
        },
    };
}

fn arrayIntersectArray(allocator: std.mem.Allocator, a: []const u16, b: []const u16) std.mem.Allocator.Error!?Container {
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

fn arrayIntersectBitmap(
    allocator: std.mem.Allocator,
    arr: []const u16,
    bmp: *const BitmapContainer,
) std.mem.Allocator.Error!?Container {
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

fn arrayIntersectRun(
    allocator: std.mem.Allocator,
    arr: []const u16,
    runs: []const Run,
) std.mem.Allocator.Error!?Container {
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

fn runIntersectRun(
    allocator: std.mem.Allocator,
    a: []const Run,
    b: []const Run,
) std.mem.Allocator.Error!?Container {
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

fn bitmapIntersectRun(
    allocator: std.mem.Allocator,
    bmp: *const BitmapContainer,
    run: *const RunContainer,
) std.mem.Allocator.Error!?Container {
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
                var mask: u64 = ~@as(u64, 0);

                if (wi == w0) mask &= first_mask;
                if (wi == w1) mask &= last_mask;

                var word = bmp.words[wi] & mask;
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

    dst.card = popcountBitmap(dst.words);

    return try normalizeBitmap(allocator, &dst);
}

fn containerDifference(
    allocator: std.mem.Allocator,
    a: *const Container,
    b: *const Container,
) std.mem.Allocator.Error!?Container {
    return switch (a.*) {
        .array => |*aa| switch (b.*) {
            .array => |*ba| arrayDiffArray(allocator, aa.items.items, ba.items.items),
            .bitmap => |*bb| arrayDiffBitmap(allocator, aa.items.items, bb),
            .run => |*br| arrayDiffRun(allocator, aa.items.items, br.runs.items),
        },
        .bitmap => |*ab| switch (b.*) {
            .array => |*ba| bitmapDiffArray(allocator, ab, ba.items.items),
            .bitmap => |*bb| blk: {
                var dst = try BitmapContainer.allocUninit(allocator);

                errdefer dst.deinit(allocator);

                dst.card = bitmapBinOp(.bit_andnot, dst.words, ab.words, bb.words);

                break :blk try normalizeBitmap(allocator, &dst);
            },
            .run => |*br| bitmapDiffRun(allocator, ab, br.runs.items),
        },
        .run => |*ar| switch (b.*) {
            .array => |*ba| runDiffArray(allocator, ar.runs.items, ba.items.items),
            .bitmap => |*bb| runDiffBitmap(allocator, ar, bb),
            .run => |*br| runDiffRun(allocator, ar.runs.items, br.runs.items),
        },
    };
}

fn arrayDiffArray(allocator: std.mem.Allocator, a: []const u16, b: []const u16) std.mem.Allocator.Error!?Container {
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

fn arrayDiffBitmap(
    allocator: std.mem.Allocator,
    arr: []const u16,
    bmp: *const BitmapContainer,
) std.mem.Allocator.Error!?Container {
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

fn bitmapDiffArray(
    allocator: std.mem.Allocator,
    bmp: *const BitmapContainer,
    arr: []const u16,
) std.mem.Allocator.Error!?Container {
    var dst = try bmp.clone(allocator);

    errdefer dst.deinit(allocator);

    for (arr) |v| {
        dst.removeBit(v);
    }

    return try normalizeBitmap(allocator, &dst);
}

fn arrayDiffRun(
    allocator: std.mem.Allocator,
    arr: []const u16,
    runs: []const Run,
) std.mem.Allocator.Error!?Container {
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

fn runDiffArray(
    allocator: std.mem.Allocator,
    runs: []const Run,
    arr: []const u16,
) std.mem.Allocator.Error!?Container {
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

fn runDiffRun(
    allocator: std.mem.Allocator,
    a: []const Run,
    b: []const Run,
) std.mem.Allocator.Error!?Container {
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

fn bitmapDiffRun(
    allocator: std.mem.Allocator,
    bmp: *const BitmapContainer,
    runs: []const Run,
) std.mem.Allocator.Error!?Container {
    var dst = try bmp.clone(allocator);

    errdefer dst.deinit(allocator);

    for (runs) |r| {
        dst.clearRange(r.start, @intCast(r.end32()));
    }

    return try normalizeBitmap(allocator, &dst);
}

fn runDiffBitmap(
    allocator: std.mem.Allocator,
    run: *const RunContainer,
    bmp: *const BitmapContainer,
) std.mem.Allocator.Error!?Container {
    var dst = try runToBitmap(allocator, run);

    errdefer dst.deinit(allocator);

    dst.card = bitmapBinOp(.bit_andnot, dst.words, dst.words, bmp.words);

    return try normalizeBitmap(allocator, &dst);
}

fn containerXor(
    allocator: std.mem.Allocator,
    a: *const Container,
    b: *const Container,
) std.mem.Allocator.Error!?Container {
    return switch (a.*) {
        .array => |*aa| switch (b.*) {
            .array => |*ba| arrayXorArray(allocator, aa.items.items, ba.items.items),
            .bitmap => |*bb| arrayXorBitmap(allocator, aa.items.items, bb),
            .run => |*br| runXorArray(allocator, br.runs.items, aa.items.items),
        },
        .bitmap => |*ab| switch (b.*) {
            .array => |*ba| arrayXorBitmap(allocator, ba.items.items, ab),
            .bitmap => |*bb| blk: {
                var dst = try BitmapContainer.allocUninit(allocator);

                errdefer dst.deinit(allocator);

                dst.card = bitmapBinOp(.bit_xor, dst.words, ab.words, bb.words);

                break :blk try normalizeBitmap(allocator, &dst);
            },
            .run => |*br| bitmapXorRun(allocator, ab, br.runs.items),
        },
        .run => |*ar| switch (b.*) {
            .array => |*ba| runXorArray(allocator, ar.runs.items, ba.items.items),
            .bitmap => |*bb| bitmapXorRun(allocator, bb, ar.runs.items),
            .run => |*br| runXorRun(allocator, ar.runs.items, br.runs.items),
        },
    };
}

fn arrayXorArray(allocator: std.mem.Allocator, a: []const u16, b: []const u16) std.mem.Allocator.Error!?Container {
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

fn arrayXorBitmap(
    allocator: std.mem.Allocator,
    arr: []const u16,
    bmp: *const BitmapContainer,
) std.mem.Allocator.Error!?Container {
    var dst = try bmp.clone(allocator);

    errdefer dst.deinit(allocator);

    for (arr) |v| {
        dst.toggleBit(v);
    }

    return try normalizeBitmap(allocator, &dst);
}

fn bitmapXorRun(
    allocator: std.mem.Allocator,
    bmp: *const BitmapContainer,
    runs: []const Run,
) std.mem.Allocator.Error!?Container {
    var dst = try bmp.clone(allocator);

    errdefer dst.deinit(allocator);

    for (runs) |r| {
        dst.toggleRange(r.start, @intCast(r.end32()));
    }

    dst.card = popcountBitmap(dst.words);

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

fn sweepXor(allocator: std.mem.Allocator, iter_a: anytype, iter_b: anytype) std.mem.Allocator.Error!?Container {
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

fn runXorRun(
    allocator: std.mem.Allocator,
    a: []const Run,
    b: []const Run,
) std.mem.Allocator.Error!?Container {
    var ia = RunEventIter{ .runs = a };
    var ib = RunEventIter{ .runs = b };

    return sweepXor(allocator, &ia, &ib);
}

fn runXorArray(
    allocator: std.mem.Allocator,
    runs: []const Run,
    arr: []const u16,
) std.mem.Allocator.Error!?Container {
    var ia = RunEventIter{ .runs = runs };
    var ib = ArrayEventIter{ .items = arr };

    return sweepXor(allocator, &ia, &ib);
}

// ============================================================================
// RoaringBitmap Public Struct
// ============================================================================

pub const RoaringBitmap = struct {
    keys: std.ArrayList(u16) = .empty,
    containers: std.ArrayList(Container) = .empty,
    pub const empty: RoaringBitmap = .{};

    pub fn init() RoaringBitmap {
        return .{};
    }
    pub fn deinit(self: *RoaringBitmap, allocator: std.mem.Allocator) void {
        for (self.containers.items) |*c| {
            c.deinit(allocator);
        }

        self.keys.deinit(allocator);
        self.containers.deinit(allocator);
    }

    pub fn clearRetainingCapacity(self: *RoaringBitmap, allocator: std.mem.Allocator) void {
        for (self.containers.items) |*c| {
            c.deinit(allocator);
        }

        self.keys.clearRetainingCapacity();
        self.containers.clearRetainingCapacity();
    }
    pub fn clone(self: *const RoaringBitmap, allocator: std.mem.Allocator) std.mem.Allocator.Error!RoaringBitmap {
        var out = RoaringBitmap.empty;

        errdefer out.deinit(allocator);

        try out.keys.ensureTotalCapacity(allocator, self.keys.items.len);
        try out.containers.ensureTotalCapacity(allocator, self.containers.items.len);

        for (self.keys.items, self.containers.items) |k, *c| {
            const cloned = try c.clone(allocator);

            out.keys.appendAssumeCapacity(k);
            out.containers.appendAssumeCapacity(cloned);
        }

        return out;
    }
    pub fn add(self: *RoaringBitmap, allocator: std.mem.Allocator, value: u32) std.mem.Allocator.Error!void {
        const key: u16 = @intCast(value >> 16);
        const low: u16 = @truncate(value);
        const idx = lowerBoundU16(self.keys.items, key);

        if (idx < self.keys.items.len and self.keys.items[idx] == key) {
            try containerAdd(&self.containers.items[idx], allocator, low);

            return;
        }

        var c = try createContainerFromValue(allocator, low);

        errdefer c.deinit(allocator);

        try self.insertContainerAt(allocator, idx, key, c);
    }
    pub fn addMany(self: *RoaringBitmap, allocator: std.mem.Allocator, values: []const u32) std.mem.Allocator.Error!void {
        if (values.len == 0) return;

        var cached_idx: usize = 0;
        var has_cache = false;

        for (values) |value| {
            const key: u16 = @intCast(value >> 16);
            const low: u16 = @truncate(value);

            if (has_cache and cached_idx < self.keys.items.len and self.keys.items[cached_idx] == key) {
                try containerAdd(&self.containers.items[cached_idx], allocator, low);

                continue;
            }

            const idx = lowerBoundU16(self.keys.items, key);

            if (idx < self.keys.items.len and self.keys.items[idx] == key) {
                try containerAdd(&self.containers.items[idx], allocator, low);

                cached_idx = idx;
                has_cache = true;
            } else {
                var c = try createContainerFromValue(allocator, low);

                errdefer c.deinit(allocator);

                try self.insertContainerAt(allocator, idx, key, c);

                cached_idx = idx;
                has_cache = true;
            }
        }
    }
    pub fn addRange(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        min: u32,
        max_exclusive: u32,
    ) std.mem.Allocator.Error!void {
        if (min >= max_exclusive) return;

        return self.addRangeClosed(allocator, min, max_exclusive - 1);
    }
    pub fn addRangeClosed(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        min: u32,
        max_inclusive: u32,
    ) std.mem.Allocator.Error!void {
        if (min > max_inclusive) return;

        const key_lo: u16 = @intCast(min >> 16);
        const key_hi: u16 = @intCast(max_inclusive >> 16);
        const low_min: u16 = @truncate(min);
        const low_max: u16 = @truncate(max_inclusive);
        var idx = lowerBoundU16(self.keys.items, key_lo);
        var k32: u32 = key_lo;

        while (k32 <= key_hi) : (k32 += 1) {
            const k: u16 = @intCast(k32);
            const c_min: u16 = if (k == key_lo) low_min else 0;
            const c_max: u16 = if (k == key_hi) low_max else 65535;

            if (idx < self.keys.items.len and self.keys.items[idx] == k) {
                try containerAddRange(&self.containers.items[idx], allocator, c_min, c_max);
            } else {
                var c = try createContainerFromRange(allocator, c_min, c_max);

                errdefer c.deinit(allocator);

                try self.insertContainerAt(allocator, idx, k, c);
            }

            idx += 1;
        }
    }
    pub fn remove(self: *RoaringBitmap, allocator: std.mem.Allocator, value: u32) void {
        const key: u16 = @intCast(value >> 16);
        const idx = binarySearchU16(self.keys.items, key) orelse return;
        const low: u16 = @truncate(value);

        if (containerRemove(&self.containers.items[idx], allocator, low)) {
            self.containers.items[idx].deinit(allocator);

            _ = self.keys.orderedRemove(idx);
            _ = self.containers.orderedRemove(idx);
        }
    }
    pub fn removeRange(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        min: u32,
        max_exclusive: u32,
    ) std.mem.Allocator.Error!void {
        if (min >= max_exclusive or self.keys.items.len == 0) return;

        const max_inclusive: u32 = max_exclusive - 1;
        const key_lo: u16 = @intCast(min >> 16);
        const key_hi: u16 = @intCast(max_inclusive >> 16);
        const low_min: u16 = @truncate(min);
        const low_max: u16 = @truncate(max_inclusive);
        var i = lowerBoundU16(self.keys.items, key_lo);
        var write_idx = i;

        errdefer {
            const rem = self.containers.items.len - i;

            if (write_idx < i and rem > 0) {
                std.mem.copyForwards(u16, self.keys.items[write_idx .. write_idx + rem], self.keys.items[i..]);
                std.mem.copyForwards(Container, self.containers.items[write_idx .. write_idx + rem], self.containers.items[i..]);
            }

            self.keys.items.len = write_idx + rem;
            self.containers.items.len = write_idx + rem;
        }

        while (i < self.keys.items.len and self.keys.items[i] <= key_hi) : (i += 1) {
            const k = self.keys.items[i];
            const c_min: u16 = if (k == key_lo) low_min else 0;
            const c_max: u16 = if (k == key_hi) low_max else 65535;

            if (c_min == 0 and c_max == 65535) {
                self.containers.items[i].deinit(allocator);

                continue;
            }

            if (try containerRemoveRange(&self.containers.items[i], allocator, c_min, c_max)) {
                self.containers.items[i].deinit(allocator);
            } else {
                self.keys.items[write_idx] = k;
                self.containers.items[write_idx] = self.containers.items[i];
                write_idx += 1;
            }
        }

        const rem = self.containers.items.len - i;

        if (write_idx < i and rem > 0) {
            std.mem.copyForwards(u16, self.keys.items[write_idx .. write_idx + rem], self.keys.items[i..]);
            std.mem.copyForwards(Container, self.containers.items[write_idx .. write_idx + rem], self.containers.items[i..]);
        }

        self.keys.items.len = write_idx + rem;
        self.containers.items.len = write_idx + rem;
    }
    pub fn runOptimize(self: *RoaringBitmap, allocator: std.mem.Allocator) std.mem.Allocator.Error!bool {
        var has_run = false;

        for (self.containers.items) |*c| {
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
                .bitmap => |*bmp| {
                    const nr = countRunsInBitmap(bmp.words);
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
    pub fn removeRunCompression(self: *RoaringBitmap, allocator: std.mem.Allocator) std.mem.Allocator.Error!bool {
        var changed = false;

        for (self.containers.items) |*c| {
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

    pub fn contains(self: *const RoaringBitmap, value: u32) bool {
        const key: u16 = @intCast(value >> 16);
        const idx = binarySearchU16(self.keys.items, key) orelse return false;

        return self.containers.items[idx].contains(@truncate(value));
    }
    pub fn cardinality(self: *const RoaringBitmap) u64 {
        var total: u64 = 0;

        for (self.containers.items) |*c| {
            total += c.cardinality();
        }

        return total;
    }

    pub fn isEmpty(self: *const RoaringBitmap) bool {
        return self.keys.items.len == 0;
    }
    pub fn equals(self: *const RoaringBitmap, other: *const RoaringBitmap) bool {
        if (self == other) return true;
        if (self.keys.items.len != other.keys.items.len) return false;
        if (!std.mem.eql(u16, self.keys.items, other.keys.items)) return false;

        for (self.containers.items, other.containers.items) |*ca, *cb| {
            if (!containerEquals(ca, cb)) return false;
        }

        return true;
    }
    pub fn rank(self: *const RoaringBitmap, value: u32) u64 {
        const key: u16 = @intCast(value >> 16);
        const low: u16 = @truncate(value);
        var total: u64 = 0;

        for (self.keys.items, self.containers.items) |k, *c| {
            if (k < key) {
                total += c.cardinality();
            } else if (k == key) {
                total += c.rank(low);

                break;
            } else {
                break;
            }
        }

        return total;
    }
    pub fn select(self: *const RoaringBitmap, idx: u64) ?u32 {
        var rem = idx;

        for (self.keys.items, self.containers.items) |k, *c| {
            const card: u64 = c.cardinality();

            if (rem < card) {
                const low = c.select(@intCast(rem));

                return (@as(u32, k) << 16) | @as(u32, low);
            }

            rem -= card;
        }

        return null;
    }
    pub fn toArray(self: *const RoaringBitmap, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u32 {
        const total = self.cardinality();
        const out = try allocator.alloc(u32, @intCast(total));
        var pos: usize = 0;

        for (self.keys.items, self.containers.items) |k, *c| {
            const prefix: u32 = @as(u32, k) << 16;

            switch (c.*) {
                .array => |*arr| {
                    for (arr.items.items) |v| {
                        out[pos] = prefix | v;
                        pos += 1;
                    }
                },
                .bitmap => |*bmp| {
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
    pub fn stats(self: *const RoaringBitmap) Stats {
        var s = Stats{
            .array_containers = 0,
            .bitmap_containers = 0,
            .run_containers = 0,
            .cardinality = 0,
            .bytes_used = self.keys.items.len * @sizeOf(u16),
        };

        for (self.containers.items) |*c| {
            switch (c.*) {
                .array => s.array_containers += 1,
                .bitmap => s.bitmap_containers += 1,
                .run => s.run_containers += 1,
            }

            s.cardinality += c.cardinality();
            s.bytes_used += c.byteSize();
        }

        return s;
    }
    pub fn containerKindForKey(self: *const RoaringBitmap, key: u16) ?ContainerKind {
        const idx = binarySearchU16(self.keys.items, key) orelse return null;

        return std.meta.activeTag(self.containers.items[idx]);
    }
    pub fn unionOf(
        allocator: std.mem.Allocator,
        a: *const RoaringBitmap,
        b: *const RoaringBitmap,
    ) std.mem.Allocator.Error!RoaringBitmap {
        var out = RoaringBitmap.empty;

        errdefer out.deinit(allocator);

        var i: usize = 0;
        var j: usize = 0;

        while (i < a.keys.items.len and j < b.keys.items.len) {
            const ka = a.keys.items[i];
            const kb = b.keys.items[j];

            if (ka < kb) {
                var c = try a.containers.items[i].clone(allocator);

                errdefer c.deinit(allocator);

                try out.appendOwned(allocator, ka, c);

                i += 1;
            } else if (kb < ka) {
                var c = try b.containers.items[j].clone(allocator);

                errdefer c.deinit(allocator);

                try out.appendOwned(allocator, kb, c);

                j += 1;
            } else {
                var c = try containerUnion(allocator, &a.containers.items[i], &b.containers.items[j]);

                errdefer c.deinit(allocator);

                try out.appendOwned(allocator, ka, c);

                i += 1;
                j += 1;
            }
        }

        while (i < a.keys.items.len) : (i += 1) {
            var c = try a.containers.items[i].clone(allocator);

            errdefer c.deinit(allocator);

            try out.appendOwned(allocator, a.keys.items[i], c);
        }

        while (j < b.keys.items.len) : (j += 1) {
            var c = try b.containers.items[j].clone(allocator);

            errdefer c.deinit(allocator);

            try out.appendOwned(allocator, b.keys.items[j], c);
        }

        return out;
    }
    pub fn intersectOf(
        allocator: std.mem.Allocator,
        a: *const RoaringBitmap,
        b: *const RoaringBitmap,
    ) std.mem.Allocator.Error!RoaringBitmap {
        var out = RoaringBitmap.empty;

        errdefer out.deinit(allocator);

        var i: usize = 0;
        var j: usize = 0;

        while (i < a.keys.items.len and j < b.keys.items.len) {
            const ka = a.keys.items[i];
            const kb = b.keys.items[j];

            if (ka < kb) {
                i += 1;
            } else if (kb < ka) {
                j += 1;
            } else {
                if (try containerIntersect(allocator, &a.containers.items[i], &b.containers.items[j])) |res| {
                    var c = res;

                    errdefer c.deinit(allocator);

                    try out.appendOwned(allocator, ka, c);
                }

                i += 1;
                j += 1;
            }
        }

        return out;
    }
    pub fn differenceOf(
        allocator: std.mem.Allocator,
        a: *const RoaringBitmap,
        b: *const RoaringBitmap,
    ) std.mem.Allocator.Error!RoaringBitmap {
        var out = RoaringBitmap.empty;

        errdefer out.deinit(allocator);

        var i: usize = 0;
        var j: usize = 0;

        while (i < a.keys.items.len and j < b.keys.items.len) {
            const ka = a.keys.items[i];
            const kb = b.keys.items[j];

            if (ka < kb) {
                var c = try a.containers.items[i].clone(allocator);

                errdefer c.deinit(allocator);

                try out.appendOwned(allocator, ka, c);

                i += 1;
            } else if (kb < ka) {
                j += 1;
            } else {
                if (try containerDifference(allocator, &a.containers.items[i], &b.containers.items[j])) |res| {
                    var c = res;

                    errdefer c.deinit(allocator);

                    try out.appendOwned(allocator, ka, c);
                }

                i += 1;
                j += 1;
            }
        }

        while (i < a.keys.items.len) : (i += 1) {
            var c = try a.containers.items[i].clone(allocator);

            errdefer c.deinit(allocator);

            try out.appendOwned(allocator, a.keys.items[i], c);
        }

        return out;
    }
    pub fn xorOf(
        allocator: std.mem.Allocator,
        a: *const RoaringBitmap,
        b: *const RoaringBitmap,
    ) std.mem.Allocator.Error!RoaringBitmap {
        var out = RoaringBitmap.empty;

        errdefer out.deinit(allocator);

        var i: usize = 0;
        var j: usize = 0;

        while (i < a.keys.items.len and j < b.keys.items.len) {
            const ka = a.keys.items[i];
            const kb = b.keys.items[j];

            if (ka < kb) {
                var c = try a.containers.items[i].clone(allocator);

                errdefer c.deinit(allocator);

                try out.appendOwned(allocator, ka, c);

                i += 1;
            } else if (kb < ka) {
                var c = try b.containers.items[j].clone(allocator);

                errdefer c.deinit(allocator);

                try out.appendOwned(allocator, kb, c);

                j += 1;
            } else {
                if (try containerXor(allocator, &a.containers.items[i], &b.containers.items[j])) |res| {
                    var c = res;

                    errdefer c.deinit(allocator);

                    try out.appendOwned(allocator, ka, c);
                }

                i += 1;
                j += 1;
            }
        }

        while (i < a.keys.items.len) : (i += 1) {
            var c = try a.containers.items[i].clone(allocator);

            errdefer c.deinit(allocator);

            try out.appendOwned(allocator, a.keys.items[i], c);
        }

        while (j < b.keys.items.len) : (j += 1) {
            var c = try b.containers.items[j].clone(allocator);

            errdefer c.deinit(allocator);

            try out.appendOwned(allocator, b.keys.items[j], c);
        }

        return out;
    }
    pub fn unionWith(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        other: *const RoaringBitmap,
    ) std.mem.Allocator.Error!void {
        if (self == other or other.isEmpty()) return;

        if (self.isEmpty()) {
            self.* = try other.clone(allocator);

            return;
        }

        const merged_len = countUnionKeys(self.keys.items, other.keys.items);
        var new_keys = try std.ArrayList(u16).initCapacity(allocator, merged_len);

        errdefer new_keys.deinit(allocator);

        var new_containers = try std.ArrayList(Container).initCapacity(allocator, merged_len);

        errdefer {
            for (new_containers.items) |*c| c.deinit(allocator);

            new_containers.deinit(allocator);
        }

        var i: usize = 0;
        var j: usize = 0;

        while (i < self.keys.items.len and j < other.keys.items.len) {
            const ka = self.keys.items[i];
            const kb = other.keys.items[j];

            if (ka < kb) {
                new_keys.appendAssumeCapacity(ka);
                new_containers.appendAssumeCapacity(self.containers.items[i]);

                self.containers.items[i] = .{ .array = .{} };
                i += 1;
            } else if (kb < ka) {
                const c = try other.containers.items[j].clone(allocator);

                new_keys.appendAssumeCapacity(kb);

                new_containers.appendAssumeCapacity(c);

                j += 1;
            } else {
                const merged = try unionContainerInPlace(
                    allocator,
                    &self.containers.items[i],
                    &other.containers.items[j],
                );

                new_keys.appendAssumeCapacity(ka);
                new_containers.appendAssumeCapacity(merged);

                i += 1;
                j += 1;
            }
        }

        while (i < self.keys.items.len) : (i += 1) {
            new_keys.appendAssumeCapacity(self.keys.items[i]);
            new_containers.appendAssumeCapacity(self.containers.items[i]);

            self.containers.items[i] = .{ .array = .{} };
        }

        while (j < other.keys.items.len) : (j += 1) {
            const c = try other.containers.items[j].clone(allocator);

            new_keys.appendAssumeCapacity(other.keys.items[j]);
            new_containers.appendAssumeCapacity(c);
        }

        self.keys.deinit(allocator);
        self.containers.deinit(allocator);

        self.keys = new_keys;
        self.containers = new_containers;
    }

    pub fn intersectWith(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        other: *const RoaringBitmap,
    ) std.mem.Allocator.Error!void {
        if (self == other or self.isEmpty()) return;

        if (other.isEmpty()) {
            self.clearRetainingCapacity(allocator);

            return;
        }

        var i: usize = 0;
        var j: usize = 0;
        var write_idx: usize = 0;

        errdefer {
            const rem = self.containers.items.len - i;

            if (write_idx < i and rem > 0) {
                std.mem.copyForwards(u16, self.keys.items[write_idx .. write_idx + rem], self.keys.items[i..]);
                std.mem.copyForwards(Container, self.containers.items[write_idx .. write_idx + rem], self.containers.items[i..]);
            }

            self.keys.items.len = write_idx + rem;
            self.containers.items.len = write_idx + rem;
        }

        while (i < self.keys.items.len and j < other.keys.items.len) {
            const ka = self.keys.items[i];
            const kb = other.keys.items[j];

            if (ka < kb) {
                self.containers.items[i].deinit(allocator);

                i += 1;
            } else if (kb < ka) {
                j += 1;
            } else {
                if (try intersectContainerInPlace(
                    allocator,
                    &self.containers.items[i],
                    &other.containers.items[j],
                )) |kept| {
                    self.keys.items[write_idx] = ka;
                    self.containers.items[write_idx] = kept;
                    write_idx += 1;
                }

                i += 1;
                j += 1;
            }
        }

        while (i < self.keys.items.len) : (i += 1) {
            self.containers.items[i].deinit(allocator);
        }

        self.keys.items.len = write_idx;
        self.containers.items.len = write_idx;
    }

    pub fn differenceWith(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        other: *const RoaringBitmap,
    ) std.mem.Allocator.Error!void {
        if (self == other) {
            self.clearRetainingCapacity(allocator);

            return;
        }

        if (self.isEmpty() or other.isEmpty()) return;

        var i: usize = 0;
        var j: usize = 0;
        var write_idx: usize = 0;

        errdefer {
            const rem = self.containers.items.len - i;

            if (write_idx < i and rem > 0) {
                std.mem.copyForwards(u16, self.keys.items[write_idx .. write_idx + rem], self.keys.items[i..]);
                std.mem.copyForwards(Container, self.containers.items[write_idx .. write_idx + rem], self.containers.items[i..]);
            }

            self.keys.items.len = write_idx + rem;
            self.containers.items.len = write_idx + rem;
        }

        while (i < self.keys.items.len and j < other.keys.items.len) {
            const ka = self.keys.items[i];
            const kb = other.keys.items[j];

            if (ka < kb) {
                self.keys.items[write_idx] = ka;
                self.containers.items[write_idx] = self.containers.items[i];
                write_idx += 1;
                i += 1;
            } else if (kb < ka) {
                j += 1;
            } else {
                if (try diffContainerInPlace(
                    allocator,
                    &self.containers.items[i],
                    &other.containers.items[j],
                )) |kept| {
                    self.keys.items[write_idx] = ka;
                    self.containers.items[write_idx] = kept;
                    write_idx += 1;
                }

                i += 1;
                j += 1;
            }
        }

        while (i < self.keys.items.len) : (i += 1) {
            self.keys.items[write_idx] = self.keys.items[i];
            self.containers.items[write_idx] = self.containers.items[i];
            write_idx += 1;
        }

        self.keys.items.len = write_idx;
        self.containers.items.len = write_idx;
    }

    pub fn xorWith(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        other: *const RoaringBitmap,
    ) std.mem.Allocator.Error!void {
        if (self == other) {
            self.clearRetainingCapacity(allocator);

            return;
        }

        if (other.isEmpty()) return;

        if (self.isEmpty()) {
            self.* = try other.clone(allocator);

            return;
        }

        const max_len = countUnionKeys(self.keys.items, other.keys.items);
        var new_keys = try std.ArrayList(u16).initCapacity(allocator, max_len);

        errdefer new_keys.deinit(allocator);

        var new_containers = try std.ArrayList(Container).initCapacity(allocator, max_len);

        errdefer {
            for (new_containers.items) |*c| c.deinit(allocator);

            new_containers.deinit(allocator);
        }

        var i: usize = 0;
        var j: usize = 0;

        while (i < self.keys.items.len and j < other.keys.items.len) {
            const ka = self.keys.items[i];
            const kb = other.keys.items[j];

            if (ka < kb) {
                new_keys.appendAssumeCapacity(ka);
                new_containers.appendAssumeCapacity(self.containers.items[i]);

                self.containers.items[i] = .{ .array = .{} };
                i += 1;
            } else if (kb < ka) {
                const c = try other.containers.items[j].clone(allocator);

                new_keys.appendAssumeCapacity(kb);

                new_containers.appendAssumeCapacity(c);

                j += 1;
            } else {
                if (try xorContainerInPlace(
                    allocator,
                    &self.containers.items[i],
                    &other.containers.items[j],
                )) |kept| {
                    new_keys.appendAssumeCapacity(ka);
                    new_containers.appendAssumeCapacity(kept);
                }

                i += 1;
                j += 1;
            }
        }

        while (i < self.keys.items.len) : (i += 1) {
            new_keys.appendAssumeCapacity(self.keys.items[i]);
            new_containers.appendAssumeCapacity(self.containers.items[i]);

            self.containers.items[i] = .{ .array = .{} };
        }

        while (j < other.keys.items.len) : (j += 1) {
            const c = try other.containers.items[j].clone(allocator);

            new_keys.appendAssumeCapacity(other.keys.items[j]);
            new_containers.appendAssumeCapacity(c);
        }

        self.keys.deinit(allocator);
        self.containers.deinit(allocator);

        self.keys = new_keys;
        self.containers = new_containers;
    }
    pub fn andCardinality(a: *const RoaringBitmap, b: *const RoaringBitmap) u64 {
        var total: u64 = 0;
        var i: usize = 0;
        var j: usize = 0;

        while (i < a.keys.items.len and j < b.keys.items.len) {
            const ka = a.keys.items[i];
            const kb = b.keys.items[j];

            if (ka < kb) {
                i += 1;
            } else if (kb < ka) {
                j += 1;
            } else {
                total += containerAndCardinality(&a.containers.items[i], &b.containers.items[j]);
                i += 1;
                j += 1;
            }
        }

        return total;
    }
    pub fn orCardinality(a: *const RoaringBitmap, b: *const RoaringBitmap) u64 {
        var total: u64 = 0;
        var i: usize = 0;
        var j: usize = 0;

        while (i < a.keys.items.len and j < b.keys.items.len) {
            const ka = a.keys.items[i];
            const kb = b.keys.items[j];

            if (ka < kb) {
                total += a.containers.items[i].cardinality();
                i += 1;
            } else if (kb < ka) {
                total += b.containers.items[j].cardinality();
                j += 1;
            } else {
                total += containerOrCardinality(&a.containers.items[i], &b.containers.items[j]);
                i += 1;
                j += 1;
            }
        }

        while (i < a.keys.items.len) : (i += 1) {
            total += a.containers.items[i].cardinality();
        }

        while (j < b.keys.items.len) : (j += 1) {
            total += b.containers.items[j].cardinality();
        }

        return total;
    }
    fn insertContainerAt(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        idx: usize,
        key: u16,
        c: Container,
    ) std.mem.Allocator.Error!void {
        try self.keys.ensureTotalCapacity(allocator, self.keys.items.len + 1);
        try self.containers.ensureTotalCapacity(allocator, self.containers.items.len + 1);

        self.keys.insertAssumeCapacity(idx, key);
        self.containers.insertAssumeCapacity(idx, c);
    }

    fn appendOwned(
        self: *RoaringBitmap,
        allocator: std.mem.Allocator,
        key: u16,
        c: Container,
    ) std.mem.Allocator.Error!void {
        try self.keys.ensureTotalCapacity(allocator, self.keys.items.len + 1);
        try self.containers.ensureTotalCapacity(allocator, self.containers.items.len + 1);

        self.keys.appendAssumeCapacity(key);
        self.containers.appendAssumeCapacity(c);
    }
};

fn countUnionKeys(a: []const u16, b: []const u16) usize {
    var count: usize = 0;
    var i: usize = 0;
    var j: usize = 0;

    while (i < a.len and j < b.len) {
        if (a[i] < b[j]) {
            count += 1;
            i += 1;
        } else if (b[j] < a[i]) {
            count += 1;
            j += 1;
        } else {
            count += 1;
            i += 1;
            j += 1;
        }
    }

    return count + (a.len - i) + (b.len - j);
}

/// Transfers ownership out of `self_c` (setting `self_c.* = empty` so caller cleanup never double-frees).
fn unionContainerInPlace(
    allocator: std.mem.Allocator,
    self_c: *Container,
    other_c: *const Container,
) std.mem.Allocator.Error!Container {
    if (self_c.* == .bitmap) {
        var bmp = &self_c.bitmap;

        switch (other_c.*) {
            .array => |*ba| {
                for (ba.items.items) |v| bmp.addBit(v);
            },
            .bitmap => |*bb| {
                bmp.card = bitmapBinOp(.bit_or, bmp.words, bmp.words, bb.words);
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
    allocator: std.mem.Allocator,
    self_c: *Container,
    other_c: *const Container,
) std.mem.Allocator.Error!?Container {
    if (self_c.* == .bitmap and other_c.* == .bitmap) {
        var bmp = &self_c.bitmap;
        const new_card = bitmapBinOp(.bit_and, null, bmp.words, other_c.bitmap.words);

        if (new_card == 0) {
            bmp.deinit(allocator);

            return null;
        }

        if (new_card > ARRAY_MAX_CARDINALITY) {
            bmp.card = bitmapBinOp(.bit_and, bmp.words, bmp.words, other_c.bitmap.words);

            return self_c.*;
        }
    }

    const res = try containerIntersect(allocator, self_c, other_c);

    self_c.deinit(allocator);

    return res;
}

fn diffContainerInPlace(
    allocator: std.mem.Allocator,
    self_c: *Container,
    other_c: *const Container,
) std.mem.Allocator.Error!?Container {
    if (self_c.* == .bitmap and other_c.* == .bitmap) {
        var bmp = &self_c.bitmap;
        const new_card = bitmapBinOp(.bit_andnot, null, bmp.words, other_c.bitmap.words);

        if (new_card == 0) {
            bmp.deinit(allocator);

            return null;
        }

        if (new_card > ARRAY_MAX_CARDINALITY) {
            bmp.card = bitmapBinOp(.bit_andnot, bmp.words, bmp.words, other_c.bitmap.words);

            return self_c.*;
        }
    }

    const res = try containerDifference(allocator, self_c, other_c);

    self_c.deinit(allocator);

    return res;
}

fn xorContainerInPlace(
    allocator: std.mem.Allocator,
    self_c: *Container,
    other_c: *const Container,
) std.mem.Allocator.Error!?Container {
    if (self_c.* == .bitmap and other_c.* == .bitmap) {
        var bmp = &self_c.bitmap;
        const new_card = bitmapBinOp(.bit_xor, null, bmp.words, other_c.bitmap.words);

        if (new_card == 0) {
            bmp.deinit(allocator);

            self_c.* = .{ .array = .{} };

            return null;
        }

        if (new_card > ARRAY_MAX_CARDINALITY) {
            bmp.card = bitmapBinOp(.bit_xor, bmp.words, bmp.words, other_c.bitmap.words);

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

// ============================================================================
// ScalarBitSet (Independent Dense []u64 Scalar Baseline, No SIMD, No Roaring)
// ============================================================================

pub const ScalarBitSet = struct {
    words: std.ArrayList(u64) = .empty,
    pub const empty: ScalarBitSet = .{};

    pub fn init() ScalarBitSet {
        return .{};
    }
    pub fn deinit(self: *ScalarBitSet, allocator: std.mem.Allocator) void {
        self.words.deinit(allocator);
    }

    pub fn clearRetainingCapacity(self: *ScalarBitSet) void {
        self.words.clearRetainingCapacity();
    }

    fn ensureWordLen(self: *ScalarBitSet, allocator: std.mem.Allocator, needed_len: usize) std.mem.Allocator.Error!void {
        if (needed_len <= self.words.items.len) return;

        const old_len = self.words.items.len;

        try self.words.resize(allocator, needed_len);

        @memset(self.words.items[old_len..needed_len], 0);
    }
    fn trimTrailingZeros(self: *ScalarBitSet) void {
        var n = self.words.items.len;

        while (n > 0 and self.words.items[n - 1] == 0) : (n -= 1) {}

        self.words.items.len = n;
    }
    pub fn add(self: *ScalarBitSet, allocator: std.mem.Allocator, value: u32) std.mem.Allocator.Error!void {
        const w: usize = @intCast(value >> 6);

        try self.ensureWordLen(allocator, w + 1);

        self.words.items[w] |= @as(u64, 1) << @truncate(value);
    }
    pub fn addRange(
        self: *ScalarBitSet,
        allocator: std.mem.Allocator,
        min: u32,
        max_exclusive: u32,
    ) std.mem.Allocator.Error!void {
        if (min >= max_exclusive) return;

        return self.addRangeClosed(allocator, min, max_exclusive - 1);
    }
    pub fn addRangeClosed(
        self: *ScalarBitSet,
        allocator: std.mem.Allocator,
        min: u32,
        max_inclusive: u32,
    ) std.mem.Allocator.Error!void {
        if (min > max_inclusive) return;

        const w0: usize = @intCast(min >> 6);
        const w1: usize = @intCast(max_inclusive >> 6);

        try self.ensureWordLen(allocator, w1 + 1);

        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max_inclusive & 63));

        if (w0 == w1) {
            self.words.items[w0] |= (first_mask & last_mask);
        } else {
            self.words.items[w0] |= first_mask;

            @memset(self.words.items[w0 + 1 .. w1], ~@as(u64, 0));

            self.words.items[w1] |= last_mask;
        }
    }

    pub fn remove(self: *ScalarBitSet, value: u32) void {
        const w: usize = @intCast(value >> 6);

        if (w >= self.words.items.len) return;

        self.words.items[w] &= ~(@as(u64, 1) << @truncate(value));

        self.trimTrailingZeros();
    }

    pub fn removeRange(self: *ScalarBitSet, min: u32, max_exclusive: u32) void {
        if (min >= max_exclusive or self.words.items.len == 0) return;

        const max_inclusive: u32 = max_exclusive - 1;
        const w0: usize = @intCast(min >> 6);

        if (w0 >= self.words.items.len) return;

        const w1_raw: usize = @intCast(max_inclusive >> 6);
        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max_inclusive & 63));

        if (w1_raw >= self.words.items.len) {
            self.words.items[w0] &= ~first_mask;

            @memset(self.words.items[w0 + 1 ..], 0);
        } else if (w0 == w1_raw) {
            self.words.items[w0] &= ~(first_mask & last_mask);
        } else {
            self.words.items[w0] &= ~first_mask;

            @memset(self.words.items[w0 + 1 .. w1_raw], 0);

            self.words.items[w1_raw] &= ~last_mask;
        }

        self.trimTrailingZeros();
    }

    pub fn contains(self: *const ScalarBitSet, value: u32) bool {
        const w: usize = @intCast(value >> 6);

        if (w >= self.words.items.len) return false;

        return (self.words.items[w] & (@as(u64, 1) << @truncate(value))) != 0;
    }
    pub fn cardinality(self: *const ScalarBitSet) u64 {
        var total: u64 = 0;

        for (self.words.items) |w| {
            total += @popCount(w);
        }

        return total;
    }
    pub fn equals(self: *const ScalarBitSet, other: *const ScalarBitSet) bool {
        const common = @min(self.words.items.len, other.words.items.len);

        for (0..common) |i| {
            if (self.words.items[i] != other.words.items[i]) return false;
        }

        for (self.words.items[common..]) |w| {
            if (w != 0) return false;
        }

        for (other.words.items[common..]) |w| {
            if (w != 0) return false;
        }

        return true;
    }
    pub fn rank(self: *const ScalarBitSet, value: u32) u64 {
        const w: usize = @intCast(value >> 6);

        if (w >= self.words.items.len) return self.cardinality();

        var total: u64 = 0;

        for (self.words.items[0..w]) |word| {
            total += @popCount(word);
        }

        const mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (value & 63));

        total += @popCount(self.words.items[w] & mask);

        return total;
    }
    pub fn select(self: *const ScalarBitSet, idx: u64) ?u32 {
        var rem = idx;

        for (self.words.items, 0..) |w, wi| {
            const p: u64 = @popCount(w);

            if (rem < p) {
                var x = w;
                var k: u32 = @intCast(rem);

                while (k > 0) : (k -= 1) {
                    x &= x - 1;
                }

                return @intCast((wi << 6) | @ctz(x));
            }

            rem -= p;
        }

        return null;
    }
    pub fn toArray(self: *const ScalarBitSet, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u32 {
        const card = self.cardinality();
        const out = try allocator.alloc(u32, @intCast(card));
        var pos: usize = 0;

        for (self.words.items, 0..) |w, wi| {
            var word = w;
            const base: u32 = @intCast(wi << 6);

            while (word != 0) {
                out[pos] = base | @as(u32, @ctz(word));
                pos += 1;
                word &= word - 1;
            }
        }

        return out;
    }

    pub fn unionOf(
        allocator: std.mem.Allocator,
        a: *const ScalarBitSet,
        b: *const ScalarBitSet,
    ) std.mem.Allocator.Error!ScalarBitSet {
        const len = @max(a.words.items.len, b.words.items.len);
        var out = ScalarBitSet.empty;

        errdefer out.deinit(allocator);

        try out.words.resize(allocator, len);

        for (0..len) |i| {
            const wa = if (i < a.words.items.len) a.words.items[i] else 0;
            const wb = if (i < b.words.items.len) b.words.items[i] else 0;

            out.words.items[i] = wa | wb;
        }

        out.trimTrailingZeros();

        return out;
    }
    pub fn intersectOf(
        allocator: std.mem.Allocator,
        a: *const ScalarBitSet,
        b: *const ScalarBitSet,
    ) std.mem.Allocator.Error!ScalarBitSet {
        const len = @min(a.words.items.len, b.words.items.len);
        var out = ScalarBitSet.empty;

        errdefer out.deinit(allocator);

        try out.words.resize(allocator, len);

        for (0..len) |i| {
            out.words.items[i] = a.words.items[i] & b.words.items[i];
        }

        out.trimTrailingZeros();

        return out;
    }
    pub fn differenceOf(
        allocator: std.mem.Allocator,
        a: *const ScalarBitSet,
        b: *const ScalarBitSet,
    ) std.mem.Allocator.Error!ScalarBitSet {
        const len = a.words.items.len;
        var out = ScalarBitSet.empty;

        errdefer out.deinit(allocator);

        try out.words.resize(allocator, len);

        for (0..len) |i| {
            const wb = if (i < b.words.items.len) b.words.items[i] else 0;

            out.words.items[i] = a.words.items[i] & ~wb;
        }

        out.trimTrailingZeros();

        return out;
    }
    pub fn xorOf(
        allocator: std.mem.Allocator,
        a: *const ScalarBitSet,
        b: *const ScalarBitSet,
    ) std.mem.Allocator.Error!ScalarBitSet {
        const len = @max(a.words.items.len, b.words.items.len);
        var out = ScalarBitSet.empty;

        errdefer out.deinit(allocator);

        try out.words.resize(allocator, len);

        for (0..len) |i| {
            const wa = if (i < a.words.items.len) a.words.items[i] else 0;
            const wb = if (i < b.words.items.len) b.words.items[i] else 0;

            out.words.items[i] = wa ^ wb;
        }

        out.trimTrailingZeros();

        return out;
    }
    pub fn andCardinality(a: *const ScalarBitSet, b: *const ScalarBitSet) u64 {
        const len = @min(a.words.items.len, b.words.items.len);
        var total: u64 = 0;

        for (0..len) |i| {
            total += @popCount(a.words.items[i] & b.words.items[i]);
        }

        return total;
    }
    pub fn orCardinality(a: *const ScalarBitSet, b: *const ScalarBitSet) u64 {
        const common = @min(a.words.items.len, b.words.items.len);
        var total: u64 = 0;

        for (0..common) |i| {
            total += @popCount(a.words.items[i] | b.words.items[i]);
        }

        for (a.words.items[common..]) |w| {
            total += @popCount(w);
        }

        for (b.words.items[common..]) |w| {
            total += @popCount(w);
        }

        return total;
    }
};
