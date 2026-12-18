const std = @import("std");
const fast = @import("bytes_backend");
const simd = @import("simd.zig");
const llvm = @import("builtin").zig_backend == .stage2_llvm;
const Allocator = std.mem.Allocator;
const Vec16 = simd.Vec(16, u8);
const shift2: @Vector(16, u3) = @splat(2);
const shift4: @Vector(16, u3) = @splat(4);
const shift6: @Vector(16, u3) = @splat(6);
const hex_alphabet = "0123456789abcdef";

inline fn encodeSextets(indices: Vec16) Vec16 {
    const alphabet = std.base64.standard_alphabet_chars;

    return simd.tableLookup64Raw(
        alphabet[0..16].*, alphabet[16..32].*,
        alphabet[32..48].*, alphabet[48..64].*, indices,
    );
}

const decode_table = blk: {
    var table: [128]u8 = @splat(0xff);

    for (std.base64.standard_alphabet_chars, 0..) |ch, i| table[ch] = @intCast(i);

    break :blk table;
};

inline fn decodeSextets(chars: Vec16) Vec16 {
    const t = decode_table;

    // Out-of-table bytes map to zero. Retain their high bit as an error flag.
    return simd.tableLookup128Raw(
        t[0..16].*, t[16..32].*, t[32..48].*, t[48..64].*,
        t[64..80].*, t[80..96].*, t[96..112].*, t[112..128].*, chars,
    ) | (chars & @as(Vec16, @splat(128)));
}

pub fn encodeBase64(allocator: Allocator, bytes: []const u8) Allocator.Error![]const u8 {
    const encoder = std.base64.standard.Encoder;
    const output = try allocator.alloc(u8, encoder.calcSize(bytes.len));
    var i: usize = 0;
    var j: usize = 0;

    if (comptime llvm) {
        const mask: Vec16 = @splat(63);

        while (bytes.len - i >= 48) : (i += 48) {
            const v = simd.loadDeinterleave3Raw(bytes.ptr + i);

            const block = simd.interleave4Raw(
                encodeSextets(v.a >> shift2),
                encodeSextets(((v.a << shift4) | (v.b >> shift4)) & mask),
                encodeSextets(((v.b << shift2) | (v.c >> shift6)) & mask),
                encodeSextets(v.c & mask),
            );

            output[j..][0..16].* = block.a;
            output[j..][16..32].* = block.b;
            output[j..][32..48].* = block.c;
            output[j..][48..64].* = block.d;
            j += 64;
        }
    }

    _ = encoder.encode(output[j..], bytes[i..]);

    return output;
}

pub fn decodeBase64(allocator: Allocator, text: []const u8) ![]const u8 {
    const decoder = std.base64.standard.Decoder;
    const output = try allocator.alloc(u8, try decoder.calcSizeForSlice(text));

    errdefer allocator.free(output);

    // Leave the padded quartet to the standard decoder for pad-bit checks.
    const body_len = if (text.len > 0 and text[text.len - 1] == '=') text.len - 4 else text.len;
    var i: usize = 0;
    var j: usize = 0;

    if (comptime llvm) {
        while (body_len - i >= 64) : (i += 64) {
            const v = simd.loadDeinterleave4Raw(text.ptr + i);
            const a = decodeSextets(v.a);
            const b = decodeSextets(v.b);
            const c = decodeSextets(v.c);
            const d = decodeSextets(v.d);

            if (@reduce(.Max, (a | b) | (c | d)) >= 128) {
                if (std.mem.indexOfScalar(u8, text[i..][0..64], '=') != null) return error.InvalidPadding;

                return error.InvalidCharacter;
            }

            const block = simd.interleave3Raw(
                (a << shift2) | (b >> shift4),
                (b << shift4) | (c >> shift2),
                (c << shift6) | d,
            );

            output[j..][0..16].* = block.a;
            output[j..][16..32].* = block.b;
            output[j..][32..48].* = block.c;
            j += 48;
        }
    }

    if (std.mem.indexOfScalar(u8, text[i..body_len], '=') != null) return error.InvalidPadding;
    try decoder.decode(output[j..], text[i..]);

    return output;
}

pub fn encodeHex(allocator: Allocator, bytes: []const u8) ![]const u8 {
    const output = try allocator.alloc(u8, try std.math.mul(usize, bytes.len, 2));
    var i: usize = 0;

    if (comptime llvm) {
        while (bytes.len - i >= 16) : (i += 16) {
            const v: Vec16 = bytes[i..][0..16].*;
            const hi = simd.tableLookup16(hex_alphabet.*, v >> shift4);
            const lo = simd.tableLookup16(hex_alphabet.*, v & @as(Vec16, @splat(15)));
            output[i * 2 ..][0..16].* = simd.zipLo16(hi, lo);
            output[i * 2 ..][16..32].* = simd.zipHi16(hi, lo);
        }
    }

    for (bytes[i..], i..) |byte, index| {
        output[index * 2] = hex_alphabet[byte >> 4];
        output[index * 2 + 1] = hex_alphabet[byte & 15];
    }

    return output;
}

inline fn hexValues(chars: Vec16) Vec16 {
    const digit = chars -% @as(Vec16, @splat('0'));
    const letter = (chars & @as(Vec16, @splat(0xdf))) -% @as(Vec16, @splat('A'));
    const alpha = @select(u8, letter < @as(Vec16, @splat(6)), letter +% @as(Vec16, @splat(10)), @as(Vec16, @splat(255)));

    return @select(u8, digit < @as(Vec16, @splat(10)), digit, alpha);
}

pub fn decodeHex(allocator: Allocator, text: []const u8) ![]const u8 {
    if (text.len % 2 != 0) return error.InvalidHex;

    const output = try allocator.alloc(u8, text.len / 2);

    errdefer allocator.free(output);

    var i: usize = 0;

    if (comptime llvm) {
        while (text.len - i >= 32) : (i += 32) {
            const a: Vec16 = text[i..][0..16].*;
            const b: Vec16 = text[i..][16..32].*;
            const hi = hexValues(simd.unzipEven16(a, b));
            const lo = hexValues(simd.unzipOdd16(a, b));

            if (@reduce(.Max, hi | lo) > 15) return error.InvalidCharacter;

            output[i / 2 ..][0..16].* = (hi << shift4) | lo;
        }
    }

    _ = try std.fmt.hexToBytes(output[i / 2 ..], text[i..]);

    return output;
}

pub fn encodeUtf8(text: []const u8) ![]const u8 {
    if (!fast.isValidUtf8(text)) return error.InvalidUtf8;

    return text;
}

pub fn decodeUtf8(bytes: []const u8) ![]const u8 {
    if (!fast.isValidUtf8(bytes)) return error.InvalidUtf8;

    return bytes;
}

pub inline fn trustValidatedUtf8Slice(bytes: []const u8) []const u8 {
    return bytes;
}

pub fn sliceBytes(text: []const u8, start: u64, end: u64) error{InvalidRange}![]const u8 {
    if (start > end or end > text.len) return error.InvalidRange;
    if (!fast.isUtf8Boundary(text, @intCast(start)) or !fast.isUtf8Boundary(text, @intCast(end))) return error.InvalidRange;

    return text[@intCast(start)..@intCast(end)];
}
