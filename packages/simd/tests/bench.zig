const std = @import("std");
const simd = @import("simd");
const Scanner = simd.SimdScanner;
const slots = 65_536;
const source_size = 1024 * 1024;

fn now(io: std.Io) i128 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

fn elapsed(io: std.Io, begin: i128) f64 {
    return @floatFromInt(now(io) - begin);
}

fn keyAt(i: usize) u64 {
    var x: u64 = i + 1;
    x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;

    return x ^ (x >> 31);
}

fn identifierLen(index: usize) usize {
    return 16 + index % 16;
}

fn identifier(buf: *[31]u8, index: usize) []const u8 {
    const len = identifierLen(index);
    var id = index;

    for (buf[0..4]) |*c| {
        c.* = 'a' + @as(u8, @intCast(id % 26));
        id /= 26;
    }

    for (buf[4..len], 0..) |*c, i| {
        c.* = 'a' + @as(u8, @intCast(keyAt(index * 31 + i) % 26));
    }

    return buf[0..len];
}

fn LinearMap(comptime K: type, comptime V: type, comptime Context: type) type {
    return struct {
        const Self = @This();
        const Slot = struct { key: K = undefined, value: V = 0 };
        table: []Slot,
        fn locate(self: Self, key: K) *Slot {
            const hash = if (@typeInfo(@TypeOf(Context.hash)).@"fn".param_types.len == 1)
                Context.hash(key)

            else
                (Context{}).hash(key);

            var i: usize = @intCast(hash & (slots - 1));

            while (self.table[i].value != 0) {
                const stored = self.table[i].key;
                const equal = if (K == u64) stored == key else std.mem.eql(u8, stored, key);

                if (equal) break;

                i = (i + 1) & (slots - 1);
            }

            return &self.table[i];
        }
        fn get(self: Self, key: K) ?V {
            const value = self.locate(key).value;

            return if (value == 0) null else value;
        }
    };
}

fn probeTime(io: std.Io, map: anytype, probes: anytype, hit_count: usize, expected: u64) !f64 {
    var sum: u64 = 0;
    var hits: usize = 0;
    const begin = now(io);

    for (probes) |key| {
        const result = map.get(key);

        hits += @intFromBool(result != null);
        sum += result orelse 0;
    }

    std.mem.doNotOptimizeAway(sum);
    std.mem.doNotOptimizeAway(hits);

    const ns = elapsed(io, begin);

    if (hits != hit_count or sum != expected) return error.IncorrectProbeResult;

    return ns / @as(f64, @floatFromInt(probes.len));
}

fn compareMaps(
    init: std.process.Init,
    out: *std.Io.Writer,
    comptime K: type,
    comptime label: []const u8,
    comptime entries: usize,
    comptime lookups: usize,
) !void {
    const V = if (K == u64) u64 else u32;
    const Context = if (K == u64) simd.U64Context else simd.BytesContext;
    const Map = simd.SimdMap(K, V, Context);
    const Linear = LinearMap(K, V, Context);
    const allocator = init.gpa;
    var map = Map.init();

    defer map.deinit(allocator);

    try map.ensureTotalCapacity(allocator, entries);

    if (comptime @hasDecl(Map, "capacity")) {
        if (map.capacity() != slots) return error.UnexpectedMapCapacity;
    }

    const linear = Linear{ .table = try allocator.alloc(Linear.Slot, slots) };

    defer allocator.free(linear.table);
    @memset(linear.table, .{});

    // Give byte probes separate backing storage so hits require content equality.
    const storage = try allocator.alloc([31]u8, if (K == u64) 0 else entries * 3);

    defer allocator.free(storage);

    for (0..entries) |i| {
        const key = if (K == u64) keyAt(i) else identifier(&storage[i], i);
        const value: V = @intCast(i + 1);
        _ = try map.put(allocator, key, value);

        linear.locate(key).* = .{ .key = key, .value = value };
    }

    if (K != u64) {
        for (storage[entries..], 0..) |*buf, id| _ = identifier(buf, id);
    }

    const probes = try allocator.alloc(K, lookups);

    defer allocator.free(probes);

    var hit_count: usize = 0;
    var expected: u64 = 0;

    for (probes, 0..) |*probe, i| {
        const hit = (keyAt(i + 99_991) & 1) == 0;
        const index: usize = @intCast(keyAt(i) % entries);
        const id = if (hit) index else entries + index;

        if (hit) {
            hit_count += 1;
            expected += index + 1;
        }

        probe.* = if (K == u64) keyAt(id) else storage[entries + id][0..identifierLen(id)];
    }

    const scalar = try probeTime(init.io, &linear, probes, hit_count, expected);
    const fast = try probeTime(init.io, &map, probes, hit_count, expected);

    try out.print("Map probe({s}) SIMD {d:.2} ns/op linear {d:.2} ns/op {d:.2}x\n", .{
        label, fast, scalar, scalar / fast,
    });
}

fn benchmarkMap(init: std.process.Init, out: *std.Io.Writer) !void {
    try compareMaps(init, out, u64, "u64 82% load", 54_000, 1_000_000);
    try compareMaps(init, out, []const u8, "bytes 80% load", 52_000, 500_000);
    try compareMaps(init, out, []const u8, "bytes 85% load", 55_700, 500_000);
}

const Scan = enum { indexOfScalar, skipWhitespace, findXmlDelimiter, isAsciiOnly };

fn scan(comptime mode: Scan, source: []const u8) usize {
    switch (mode) {
        .indexOfScalar => return Scanner.indexOfScalar(source, 0) orelse source.len,
        .isAsciiOnly => return @intFromBool(Scanner.isAsciiOnly(source)),
        .skipWhitespace => {
            var i: usize = 0;
            var spaces: usize = 0;

            while (i < source.len) {
                const line = source[i..];

                const n = if (@typeInfo(@TypeOf(Scanner.skipWhitespace)).@"fn".param_types.len == 1)
                    Scanner.skipWhitespace(line)
                else
                    Scanner.skipWhitespace(line, 0);

                spaces += n;
                i += 128;
            }

            return spaces;
        },
        .findXmlDelimiter => {
            var i: usize = 0;
            var hits: usize = 0;

            while (i < source.len) {
                const pos = if (@typeInfo(@TypeOf(Scanner.findXmlDelimiter)).@"fn".param_types.len == 1)
                    Scanner.findXmlDelimiter(source[i..])

                else
                    Scanner.findXmlDelimiter(source[i..], 0);

                const offset = if (@typeInfo(@TypeOf(pos)) == .optional) pos orelse break else pos;

                if (offset == source.len - i) break;

                i += offset + 1;
                hits += 1;
            }

            return hits;
        },
    }
}

fn benchmarkScan(io: std.Io, out: *std.Io.Writer, source: []const u8, comptime mode: Scan) !void {
    const runs = 64;
    const begin = now(io);
    var sum: usize = 0;

    for (0..runs) |_| {
        std.mem.doNotOptimizeAway(source.ptr);

        sum += scan(mode, source);
    }

    std.mem.doNotOptimizeAway(sum);

    const ns = elapsed(io, begin);
    // Whitespace only scans indentation, not the entire line.
    const bytes = if (mode == .skipWhitespace) sum else runs * source.len;

    try out.print("Scanner {s}  {d:.3} GB/s\n", .{ @tagName(mode), @as(f64, @floatFromInt(bytes)) / ns });
}

fn setRate(init: std.process.Init, comptime dense: bool, comptime scalar: bool, stride: usize) !f64 {
    const Set = if (dense)
        (if (scalar) simd.Dense(true) else simd.DenseBitSet)

    else
        (if (scalar) simd.BitSet(true) else simd.SimdBitSet);

    const allocator = init.gpa;
    var a = Set.init();

    defer a.deinit(allocator);

    var b = Set.init();

    defer b.deinit(allocator);

    var original = Set.init();

    defer original.deinit(allocator);

    var i: usize = 0;

    while (i < 10000) : (i += stride) {
        try a.set(allocator, @intCast(i));
        try original.set(allocator, @intCast(i));
        try b.set(allocator, @intCast(i + 1));
    }

    const runs = 20000;
    const begin = now(init.io);

    for (0..runs) |_| {
        try a.unionWith(allocator, &b);

        std.mem.doNotOptimizeAway(&a);

        if (dense) a.intersectWith(&original) else try a.intersectWith(allocator, &original);

        std.mem.doNotOptimizeAway(&a);
    }

    return (2.0e9 * runs) / elapsed(init.io, begin);
}

fn hashRate(io: std.Io, data: []const u8, comptime fast: bool) f64 {
    const bytes = 64 * 1024 * 1024;
    var digest: [32]u8 = undefined;
    const begin = now(io);

    for (0..bytes / data.len) |_| {
        if (fast) simd.SimdBlake3.hash(data, &digest) else std.crypto.hash.Blake3.hash(data, &digest, .{});

        std.mem.doNotOptimizeAway(&digest);
    }

    return bytes / elapsed(io, begin);
}

pub fn main(init: std.process.Init) !void {
    var buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buf);
    const out = &stdout.interface;

    try benchmarkMap(init, out);

    const source = try init.gpa.alloc(u8, source_size);

    defer init.gpa.free(source);

    const lines = [_][]const u8{
        "export function transform(input: Bytes): Bytes {",
        "    const token = input.offset + input.length",
        "    <Call fn=\"scan\" in={input} out=\"token\" />",
        "    return input",
        "}",
    };

    for (0..source.len / 128) |i| {
        const line = source[i * 128 ..][0..128];
        const text = lines[i % lines.len];
        const indent = (i % 9) * 4;

        @memset(line, ' ');
        @memcpy(line[indent..][0..text.len], text);

        line[127] = '\n';
    }

    inline for (.{ Scan.indexOfScalar, Scan.skipWhitespace, Scan.findXmlDelimiter, Scan.isAsciiOnly }) |mode| {
        try benchmarkScan(init.io, out, source, mode);
    }

    inline for (.{ false, true }) |dense| {
        for ([_]usize{ 100, 2 }) |stride| {
            const scalar = try setRate(init, dense, true, stride);
            const fast = try setRate(init, dense, false, stride);

            try out.print("{s} stride {d}  union/intersection  {d:.0} ops/s  scalar {d:.0} ops/s  {d:.2}x\n", .{
                if (dense) "Dense" else "Roaring", stride, fast, scalar, fast / scalar,
            });
        }
    }

    for ([_]usize{ 65536, source_size }) |len| {
        const scalar = hashRate(init.io, source[0..len], false);
        const fast = hashRate(init.io, source[0..len], true);

        try out.print("BLAKE3 {d} KiB  {d:.3} GB/s  std {d:.3} GB/s  {d:.2}x\n", .{ len / 1024, fast, scalar, fast / scalar });
    }

    try stdout.interface.flush();
}
