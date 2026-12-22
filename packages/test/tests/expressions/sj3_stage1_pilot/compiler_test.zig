const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const testing = std.testing;

fn compileVerified(source: []const u8) !compiler.Result {
    var sink: std.Io.Writer.Discarding = .init(&.{});
    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    return compiler.compileProjectVerified(testing.allocator, .{
        .io = testing.io,
        .sources = &.{.{ .path = "external.zx", .source = source }},
        .project = .{ .entry = "external.zx", .root_dir = "/project" },
        .writer = &sink.writer,
        .type_output = &type_sink.writer,
    });
}

test "scalar input and output allow a unique local buffer" {
    const result = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u64[] = Array.withCapacity(2)
        \\    const first = buf.appendAssumeCapacity(in)
        \\    const both = first.appendAssumeCapacity(0)
        \\    const prefix = both.assumeCapacitySlice(1)
        \\
        \\    return prefix[0]
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "ownership-conflict") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
}

test "a retained alias prevents writing into spare capacity" {
    const result = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = { before: u8[], after: u8[] }
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = Array.withCapacity(in + 2)
        \\    const before = buf.appendAssumeCapacity(1)
        \\    const after = buf.appendAssumeCapacity(2)
        \\
        \\    return { before, after }
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .diagnostic);
    try testing.expectEqual(.ownership, result.diagnostic.code);
    try testing.expect(std.mem.indexOf(u8, result.diagnostic.message, "error[ownership-conflict]") != null);
}

test "internal exports require a system source even under a forged standard path" {
    const source =
        \\import encoding from "std:encoding"
        \\
        \\export type Input = u8[]
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return encoding.trustValidatedUtf8Slice(in)
        \\}
    ;

    for ([_][]const u8{ "external.zx", "std/src/json/internal.zx" }) |path| {
        const sources = [_]compiler.project.Source{.{ .path = path, .source = source }};

        var analysis = try compiler.project.analyze(testing.allocator, &sources, .{
            .entry = path,
            .root_dir = "/project",
        });

        defer analysis.deinit();

        try testing.expect(analysis.value == .diagnostic);
        try testing.expectEqual(.capability, analysis.value.diagnostic.code);
        try testing.expect(std.mem.indexOf(u8, analysis.value.diagnostic.message, "internal") != null);

        var policy = try lint.source.analyzePolicy(testing.allocator, path, source);

        defer policy.deinit();

        try testing.expect(policy.parsed);

        for (policy.items) |item| {
            try testing.expect(!std.mem.startsWith(u8, item.text, "trustValidatedUtf8Slice"));
        }
    }
}

test "a comment mentioning std:encoding does not restrict a local function" {
    const result = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    // "std:encoding"
        \\    return trustValidatedUtf8Slice(in)
        \\}
        \\
        \\function trustValidatedUtf8Slice(value: u64): u64 {
        \\    return value + 1
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
}

test "appending a byte vector copies its lanes into a unique buffer" {
    const result = try compileVerified(
        \\export type Input = Vec<u8, 16>
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = Array.withCapacity(16)
        \\    const appended = buf.appendSliceAssumeCapacity(in)
        \\
        \\    return appended.assumeCapacitySlice(6)
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "ownership-conflict") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);

    const cast = std.mem.indexOf(u8, result.source, "@as([16]u8,");

    try testing.expect(cast != null);
    try testing.expect(std.mem.indexOf(u8, result.source[cast.?..], "@memcpy(") != null);
}

test "a masked offset alias proves a vector load fits the constant table" {
    const table: [2056]u8 = @splat('x');

    const result = try compileVerified(
        \\import simd from "std:simd"
        \\
        \\export type Input = u64
        \\
        \\export type Output = Vec<u8, 16>
        \\
    ++ "\nexport const table: string =\n    \"" ++ table ++ "\"\n" ++
        \\
        \\export default function (in: Input): Output {
        \\    const mask = in
        \\    const bits = mask & 255
        \\    const row = simd.loadVec16(table.bytes, bits << 3)
        \\
        \\    return row
        \\}
    );

    defer result.deinit(testing.allocator);

    if (result == .diagnostic) {
        std.debug.print("masked offset diagnostic: {s}: {s}\n", .{ @tagName(result.diagnostic.code), result.diagnostic.message });
    }

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, ".vec).load16(") != null);
    try testing.expect(std.mem.indexOf(u8, result.source, "loadVec16(") == null);
}

test "bit-count shift upper bound eliminates array index bounds checks" {
    const result = try compileVerified(
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const pow10: u64[] = [
        \\        1,
        \\        10,
        \\        100,
        \\        1000,
        \\        10000,
        \\        100000,
        \\        1000000,
        \\        10000000,
        \\        100000000
        \\    ]
        \\
        \\    const cnt: u64 = in.trailing_zeros >> 3
        \\
        \\    return pow10[cnt]
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "IndexOutOfBounds") == null);
}

test "unsigned minimum preserves the shifted bit-count bound for indexing" {
    const result = try compileVerified(
        \\export type Input = { value: u64, rem: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const pow10: u64[] = [
        \\        1,
        \\        10,
        \\        100,
        \\        1000,
        \\        10000,
        \\        100000,
        \\        1000000,
        \\        10000000,
        \\        100000000
        \\    ]
        \\
        \\    const rem = in.rem
        \\    const digits: u64 = in.value.trailing_zeros >> 3
        \\    const count = digits < rem ? digits : rem
        \\
        \\    return pow10[count]
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "IndexOutOfBounds") == null);
}

test "a strict unsigned lower bound proves the preceding byte is in range" {
    const result = try compileVerified(
        \\export type Input = { raw: u8[], first: u64, limit: u64 }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const raw = in.raw
        \\    const first = in.first
        \\    const limit = in.limit
        \\
        \\    const closed = limit > first && limit <= raw.length && raw[limit - 1] == 34
        \\
        \\    return closed
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "IndexOutOfBounds") == null);
}

test "multi-parameter helper preserves buffer capacity even when sharing tuple shape with native call" {
    const result = try compileVerified(
        \\import bytes from "std:bytes"
        \\
        \\export type Input = u8[]
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = Array.withCapacity(4)
        \\    const next = appendTwo(buf, 65, 66)
        \\
        \\    if (in.length >= 2) {
        \\        return bytes.slice(in, 0, 2)
        \\    }
        \\
        \\    return next
        \\}
        \\
        \\function appendTwo(out: u8[], a: u64, b: u64): u8[] {
        \\    const first = out.appendAssumeCapacity((a & 255).try_u8.or_zero)
        \\
        \\    return first.appendAssumeCapacity((b & 255).try_u8.or_zero)
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "fromSlice((in).@\"0\", 0)") == null);
}

test "chained scalar-struct loops returning identity omit state_changed tracker" {
    const result = try compileVerified(
        \\export type Input = { limit: u64, seed: u64 }
        \\
        \\export type Output = { pos: u64, acc: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const first = loop({
        \\        pos: 0,
        \\        acc: in.seed
        \\    }, {
        \\        while: s => s.pos < in.limit,
        \\        next: s => {
        \\            s.acc = s.acc +% s.pos
        \\            s.pos = s.pos +% 1
        \\        },
        \\        return: s => s
        \\    })
        \\
        \\    return loop({
        \\        pos: first.pos,
        \\        acc: first.acc
        \\    }, {
        \\        while: s => s.pos < in.limit +% 4,
        \\        next: s => {
        \\            s.acc = s.acc *% 2 +% 1
        \\            s.pos = s.pos +% 1
        \\        },
        \\        return: s => s
        \\    })
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "state_changed_") == null);
}

test "early-exit branch preserves length alias for bounds elimination" {
    const result = try compileVerified(
        \\export type Input = { raw: u8[], i: u64 }
        \\
        \\export type Output = u8?
        \\
        \\export default function (in: Input): Output {
        \\    const raw = in.raw
        \\    const i = in.i
        \\    const len = raw.length
        \\
        \\    if (i >= len) {
        \\        return null
        \\    }
        \\
        \\    return raw[i]
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "IndexOutOfBounds") == null);
}

test "readonly flat-slice to scalar helper uses slice ABI instead of value wrapper" {
    const result = try compileVerified(
        \\export type Input = { vals: u8[], count: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const buf: u8[] = Array.withCapacity(8)
        \\    const grown = buf.push(65).value
        \\
        \\    if (in.count.is_zero) {
        \\        return grown.length
        \\    }
        \\
        \\    return sumBytes(in.vals) +% sumBytes(grown)
        \\}
        \\
        \\function sumBytes(raw: u8[]): u64 {
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < raw.length,
        \\        next: s => {
        \\            const b: u64 = raw[s.i]
        \\
        \\            s.acc +%= b
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    );

    defer result.deinit(testing.allocator);

    try testing.expect(result == .source);
    try testing.expect(std.mem.indexOf(u8, result.source, "@compileError") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "_value(") == null);
    try testing.expect(std.mem.indexOf(u8, result.source, "in: []const u8) error{ }!u64") != null);
}
