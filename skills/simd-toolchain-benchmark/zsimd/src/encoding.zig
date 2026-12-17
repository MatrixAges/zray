const std = @import("std");
const simd = @import("simd_ops.zig");
const Vec16 = simd.Vec16;
const Vec8u16 = simd.Vec8u16;

pub const EncodingError = error{
    InvalidCharacter,
    InvalidPadding,
    InvalidLength,
    NoSpaceLeft,
};

pub fn base64EncodeLen(input_len: usize) usize {
    return ((input_len + 2) / 3) * 4;
}

pub fn base64DecodeMaxLen(input_len: usize) EncodingError!usize {
    if (input_len % 4 != 0) return error.InvalidLength;

    return (input_len / 4) * 3;
}

pub fn Encoding(comptime force_scalar: bool) type {
    return struct {
        const use_simd = simd.llvmSimdEnabled(force_scalar);
        const std_alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        const url_alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
        const std_enc_lut: Vec16 = .{ 71, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 237, 240, 65, 0, 0 };
        const url_enc_lut: Vec16 = .{ 71, 252, 252, 252, 252, 252, 252, 252, 252, 252, 252, 239, 32, 65, 0, 0 };

        inline fn encode12Bytes(src: *const [16]u8, comptime url_safe: bool) Vec16 {
            const raw: Vec16 = src.*;
            const shuf_mask = [16]i32{ 1, 0, 2, 1, 4, 3, 5, 4, 7, 6, 8, 7, 10, 9, 11, 10 };
            const grouped = @shuffle(u8, raw, undefined, shuf_mask);
            const w: Vec8u16 = @bitCast(grouped);
            const mask_hi: Vec8u16 = .{ 0xFC00, 0x0FC0, 0xFC00, 0x0FC0, 0xFC00, 0x0FC0, 0xFC00, 0x0FC0 };
            const shift_hi: @Vector(8, u4) = .{ 10, 6, 10, 6, 10, 6, 10, 6 };
            const mask_lo: Vec8u16 = .{ 0x03F0, 0x003F, 0x03F0, 0x003F, 0x03F0, 0x003F, 0x03F0, 0x003F };
            const shift_lo: @Vector(8, u4) = .{ 4, 8, 4, 8, 4, 8, 4, 8 };
            const r0 = (w & mask_hi) >> shift_hi;
            const r1 = (w & mask_lo) << shift_lo;
            const idx: Vec16 = @bitCast(r0 | r1);

            const key = @select(
                u8,
                idx < @as(Vec16, @splat(26)),
                @as(Vec16, @splat(13)),
                idx -| @as(Vec16, @splat(51)),
            );

            const lut = if (url_safe) url_enc_lut else std_enc_lut;

            return idx +% simd.tbl16(lut, key, force_scalar);
        }
        pub fn base64Encode(input: []const u8, out: []u8, comptime url_safe: bool) EncodingError![]const u8 {
            const needed = base64EncodeLen(input.len);

            if (out.len < needed) return error.NoSpaceLeft;
            if (needed == 0) return out[0..0];

            var in_pos: usize = 0;
            var out_pos: usize = 0;

            if (comptime use_simd) {
                // Need 4 extra readable bytes on the last 12B chunk, so guard >= 16 bytes remaining.
                while (in_pos + 48 + 4 <= input.len) {
                    out[out_pos..][0..16].* = encode12Bytes(input[in_pos..][0..16], url_safe);
                    out[out_pos + 16 ..][0..16].* = encode12Bytes(input[in_pos + 12 ..][0..16], url_safe);
                    out[out_pos + 32 ..][0..16].* = encode12Bytes(input[in_pos + 24 ..][0..16], url_safe);
                    out[out_pos + 48 ..][0..16].* = encode12Bytes(input[in_pos + 36 ..][0..16], url_safe);
                    in_pos += 48;
                    out_pos += 64;
                }

                while (in_pos + 16 <= input.len) {
                    out[out_pos..][0..16].* = encode12Bytes(input[in_pos..][0..16], url_safe);
                    in_pos += 12;
                    out_pos += 16;
                }
            }

            const alpha = if (url_safe) url_alphabet else std_alphabet;

            while (in_pos + 3 <= input.len) {
                const v: u32 = (@as(u32, input[in_pos]) << 16) |
                    (@as(u32, input[in_pos + 1]) << 8) |
                    @as(u32, input[in_pos + 2]);

                out[out_pos] = alpha[(v >> 18) & 0x3F];
                out[out_pos + 1] = alpha[(v >> 12) & 0x3F];
                out[out_pos + 2] = alpha[(v >> 6) & 0x3F];
                out[out_pos + 3] = alpha[v & 0x3F];
                in_pos += 3;
                out_pos += 4;
            }

            const rem = input.len - in_pos;

            if (rem == 1) {
                const b0 = input[in_pos];
                out[out_pos] = alpha[b0 >> 2];
                out[out_pos + 1] = alpha[(b0 & 0x03) << 4];
                out[out_pos + 2] = '=';
                out[out_pos + 3] = '=';
                out_pos += 4;
            } else if (rem == 2) {
                const b0 = input[in_pos];
                const b1 = input[in_pos + 1];
                out[out_pos] = alpha[b0 >> 2];
                out[out_pos + 1] = alpha[((b0 & 0x03) << 4) | (b1 >> 4)];
                out[out_pos + 2] = alpha[(b1 & 0x0F) << 2];
                out[out_pos + 3] = '=';
                out_pos += 4;
            }

            return out[0..out_pos];
        }
        // Standard decode validation tables:
        // bit0(1): '/' (0x2f), bit1(2): '+' (0x2b), bit2(4): '0'-'9',
        // bit3(8): 'A'-'O', bit4(16): 'P'-'Z', bit5(32): 'a'-'o', bit6(64): 'p'-'z'
        const std_dec_lo: Vec16 = .{
            4 | 16 | 64, // 0: '0','P','p'
            4 | 8 | 16 | 32 | 64, // 1: '1','A','Q','a','q'
            4 | 8 | 16 | 32 | 64, // 2
            4 | 8 | 16 | 32 | 64, // 3
            4 | 8 | 16 | 32 | 64, // 4
            4 | 8 | 16 | 32 | 64, // 5
            4 | 8 | 16 | 32 | 64, // 6
            4 | 8 | 16 | 32 | 64, // 7
            4 | 8 | 16 | 32 | 64, // 8
            4 | 8 | 16 | 32 | 64, // 9: '9','I','Y','i','y'
            8 | 16 | 32 | 64, // A: 'J','Z','j','z'
            2 | 8 | 32, // B: '+','K','k'
            8 | 32, // C: 'L','l'
            8 | 32, // D: 'M','m'
            8 | 32, // E: 'N','n'
            1 | 8 | 32, // F: '/','O','o'
        };

        const std_dec_hi: Vec16 = .{ 0, 0, 1 | 2, 4, 8, 16, 32, 64, 0, 0, 0, 0, 0, 0, 0, 0 };

        const std_dec_roll: Vec16 = .{
            0, 0, 19, 4, 191, 191, 185, 185, 0, 0, 0, 0, 0, 16, 0, 0,
        };
        // URL-safe decode tables:
        // bit0(1): '-' (0x2d), bit7(128): '_' (0x5f)
        const url_dec_lo: Vec16 = .{
            4 | 16 | 64, // 0
            4 | 8 | 16 | 32 | 64, // 1
            4 | 8 | 16 | 32 | 64, // 2
            4 | 8 | 16 | 32 | 64, // 3
            4 | 8 | 16 | 32 | 64, // 4
            4 | 8 | 16 | 32 | 64, // 5
            4 | 8 | 16 | 32 | 64, // 6
            4 | 8 | 16 | 32 | 64, // 7
            4 | 8 | 16 | 32 | 64, // 8
            4 | 8 | 16 | 32 | 64, // 9
            8 | 16 | 32 | 64, // A
            8 | 32, // B
            8 | 32, // C
            1 | 8 | 32, // D: '-' (0x2d)
            8 | 32, // E
            8 | 32 | 128, // F: '_' (0x5f)
        };

        const url_dec_hi: Vec16 = .{ 0, 0, 1, 4, 8, 16 | 128, 32, 64, 0, 0, 0, 0, 0, 0, 0, 0 };

        const url_dec_roll: Vec16 = .{
            0, 0, 17, 4, 191, 191, 185, 185, 0, 0, 0, 0, 0, 224, 0, 0,
        };
        inline fn decode16Unpacked(v: Vec16, valid_acc: *Vec16, comptime url_safe: bool) Vec16 {
            const hi = v >> @as(@Vector(16, u3), @splat(4));
            const lo = v & @as(Vec16, @splat(0x0F));
            const lo_lut = if (url_safe) url_dec_lo else std_dec_lo;
            const hi_lut = if (url_safe) url_dec_hi else std_dec_hi;
            const roll_lut = if (url_safe) url_dec_roll else std_dec_roll;
            const valid_bits = simd.tbl16(lo_lut, lo, force_scalar) & simd.tbl16(hi_lut, hi, force_scalar);

            valid_acc.* = @min(valid_acc.*, valid_bits);

            const special: u8 = if (url_safe) '_' else '/';
            const roll_key = @select(u8, v == @as(Vec16, @splat(special)), @as(Vec16, @splat(13)), hi);
            const sextet = v +% simd.tbl16(roll_lut, roll_key, force_scalar);
            // Pack 4 x 6-bit lanes [a, b, c, d] -> unpacked lanes [x, y, z, 0] at bytes 0,1,2, 4,5,6, 8,9,10, 12,13,14:
            const w: Vec8u16 = @bitCast(sextet);
            const merged = ((w & @as(Vec8u16, @splat(0x00FF))) << @as(@Vector(8, u4), @splat(6))) | (w >> @as(@Vector(8, u4), @splat(8)));
            const m32: @Vector(4, u32) = @bitCast(merged);
            const b0 = ((m32 & @as(@Vector(4, u32), @splat(0x0FF0))) >> @as(@Vector(4, u5), @splat(4)));

            const b1 = ((m32 & @as(@Vector(4, u32), @splat(0x000F))) << @as(@Vector(4, u5), @splat(12))) |
                ((m32 & @as(@Vector(4, u32), @splat(0x0F00_0000))) >> @as(@Vector(4, u5), @splat(16)));

            const b2 = (m32 & @as(@Vector(4, u32), @splat(0x00FF_0000)));

            return @bitCast(b0 | b1 | b2);
        }
        inline fn decode16Bytes(v: Vec16, err_acc: *Vec16, comptime url_safe: bool) Vec16 {
            var valid_min: Vec16 = @splat(0xFF);
            const unpacked = decode16Unpacked(v, &valid_min, url_safe);
            const mask_neg = @as(@Vector(16, i8), @select(i8, valid_min == @as(Vec16, @splat(0)), @as(@Vector(16, i8), @splat(-1)), @as(@Vector(16, i8), @splat(0))));
            err_acc.* |= @as(Vec16, @bitCast(mask_neg));

            const compact_mask = [16]i32{ 0, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 0, 0, 0, 0 };

            return @shuffle(u8, unpacked, undefined, compact_mask);
        }

        const decode_table_std: [256]u8 = buildDecodeTable(false);
        const decode_table_url: [256]u8 = buildDecodeTable(true);

        fn buildDecodeTable(comptime url_safe: bool) [256]u8 {
            var tbl: [256]u8 = @splat(0xFF);
            const alpha = if (url_safe) url_alphabet else std_alphabet;

            for (alpha, 0..) |ch, idx| {
                tbl[ch] = @intCast(idx);
            }

            return tbl;
        }
        pub fn base64Decode(input: []const u8, out: []u8, comptime url_safe: bool) EncodingError![]const u8 {
            if (input.len % 4 != 0) return error.InvalidLength;
            if (input.len == 0) return out[0..0];

            var pad: usize = 0;

            if (input[input.len - 1] == '=') {
                pad += 1;

                if (input[input.len - 2] == '=') pad += 1;
            }

            const decoded_len = (input.len / 4) * 3 - pad;

            if (out.len < decoded_len) return error.NoSpaceLeft;

            // Only SIMD-decode complete non-padded body quads while leaving >= 4 out bytes spare (since SIMD writes 16B for 12B).
            const body_len = if (pad > 0) input.len - 4 else input.len;
            var in_pos: usize = 0;
            var out_pos: usize = 0;

            if (comptime use_simd) {
                var valid_acc: Vec16 = @splat(0xFF);

                // Pack 4 x 12-byte unpacked vectors directly into 3 non-overlapping 16-byte stores (48 bytes total).
                while (in_pos + 64 <= body_len) {
                    const r0 = decode16Unpacked(input[in_pos..][0..16].*, &valid_acc, url_safe);
                    const r1 = decode16Unpacked(input[in_pos + 16 ..][0..16].*, &valid_acc, url_safe);
                    const r2 = decode16Unpacked(input[in_pos + 32 ..][0..16].*, &valid_acc, url_safe);
                    const r3 = decode16Unpacked(input[in_pos + 48 ..][0..16].*, &valid_acc, url_safe);
                    const p0 = @shuffle(u8, r0, r1, [16]i32{ 0, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, -1, -2, -3, -5 });
                    const p1 = @shuffle(u8, r1, r2, [16]i32{ 5, 6, 8, 9, 10, 12, 13, 14, -1, -2, -3, -5, -6, -7, -9, -10 });
                    const p2 = @shuffle(u8, r2, r3, [16]i32{ 10, 12, 13, 14, -1, -2, -3, -5, -6, -7, -9, -10, -11, -13, -14, -15 });
                    out[out_pos..][0..16].* = p0;
                    out[out_pos + 16 ..][0..16].* = p1;
                    out[out_pos + 32 ..][0..16].* = p2;
                    in_pos += 64;
                    out_pos += 48;
                }

                while (in_pos + 16 <= body_len and out_pos + 16 <= out.len) {
                    var v_err: Vec16 = @splat(0);
                    out[out_pos..][0..16].* = decode16Bytes(input[in_pos..][0..16].*, &v_err, url_safe);

                    if (@reduce(.Or, v_err) != 0) return error.InvalidCharacter;

                    in_pos += 16;
                    out_pos += 12;
                }

                if (@reduce(.Min, valid_acc) == 0) return error.InvalidCharacter;
            }

            const tbl = if (url_safe) &decode_table_url else &decode_table_std;

            while (in_pos < body_len) {
                const c0 = tbl[input[in_pos]];
                const c1 = tbl[input[in_pos + 1]];
                const c2 = tbl[input[in_pos + 2]];
                const c3 = tbl[input[in_pos + 3]];

                if ((c0 | c1 | c2 | c3) & 0xC0 != 0) return error.InvalidCharacter;

                const val: u32 = (@as(u32, c0) << 18) | (@as(u32, c1) << 12) | (@as(u32, c2) << 6) | @as(u32, c3);
                out[out_pos] = @intCast((val >> 16) & 0xFF);
                out[out_pos + 1] = @intCast((val >> 8) & 0xFF);
                out[out_pos + 2] = @intCast(val & 0xFF);
                in_pos += 4;
                out_pos += 3;
            }

            if (pad == 1) {
                const c0 = tbl[input[in_pos]];
                const c1 = tbl[input[in_pos + 1]];
                const c2 = tbl[input[in_pos + 2]];

                if ((c0 | c1 | c2) & 0xC0 != 0) return error.InvalidCharacter;
                if ((c2 & 0x03) != 0) return error.InvalidPadding;

                const val: u32 = (@as(u32, c0) << 10) | (@as(u32, c1) << 4) | (@as(u32, c2) >> 2);
                out[out_pos] = @intCast((val >> 8) & 0xFF);
                out[out_pos + 1] = @intCast(val & 0xFF);
            } else if (pad == 2) {
                const c0 = tbl[input[in_pos]];
                const c1 = tbl[input[in_pos + 1]];

                if ((c0 | c1) & 0xC0 != 0) return error.InvalidCharacter;
                if ((c1 & 0x0F) != 0) return error.InvalidPadding;

                out[out_pos] = @intCast((@as(u32, c0) << 2) | (@as(u32, c1) >> 4));
            }

            return out[0..decoded_len];
        }

        const hex_lo_lut: Vec16 = "0123456789abcdef".*;
        const hex_hi_lut: Vec16 = "0123456789ABCDEF".*;

        pub fn hexEncode(input: []const u8, out: []u8, comptime uppercase: bool) EncodingError![]const u8 {
            const needed = input.len * 2;

            if (out.len < needed) return error.NoSpaceLeft;

            var in_pos: usize = 0;
            var out_pos: usize = 0;

            if (comptime use_simd) {
                const lut = if (uppercase) hex_hi_lut else hex_lo_lut;
                const shift4: @Vector(16, u3) = @splat(4);
                const mask0f: Vec16 = @splat(0x0F);
                const zip_lo = [16]i32{ 0, -1, 1, -2, 2, -3, 3, -4, 4, -5, 5, -6, 6, -7, 7, -8 };
                const zip_hi = [16]i32{ 8, -9, 9, -10, 10, -11, 11, -12, 12, -13, 13, -14, 14, -15, 15, -16 };

                while (in_pos + 16 <= input.len) {
                    const v: Vec16 = input[in_pos..][0..16].*;
                    const hi = simd.tbl16(lut, v >> shift4, force_scalar);
                    const lo = simd.tbl16(lut, v & mask0f, force_scalar);
                    out[out_pos..][0..16].* = @shuffle(u8, hi, lo, zip_lo);
                    out[out_pos + 16 ..][0..16].* = @shuffle(u8, hi, lo, zip_hi);
                    in_pos += 16;
                    out_pos += 32;
                }
            }

            const alpha = if (uppercase) "0123456789ABCDEF" else "0123456789abcdef";

            while (in_pos < input.len) : (in_pos += 1) {
                const b = input[in_pos];
                out[out_pos] = alpha[b >> 4];
                out[out_pos + 1] = alpha[b & 0x0F];
                out_pos += 2;
            }

            return out[0..needed];
        }
        pub fn hexDecode(input: []const u8, out: []u8) EncodingError![]const u8 {
            if (input.len % 2 != 0) return error.InvalidLength;

            const needed = input.len / 2;

            if (out.len < needed) return error.NoSpaceLeft;

            var in_pos: usize = 0;
            var out_pos: usize = 0;

            if (comptime use_simd) {
                const uzp_even = [16]i32{ 0, 2, 4, 6, 8, 10, 12, 14, -1, -3, -5, -7, -9, -11, -13, -15 };
                const uzp_odd = [16]i32{ 1, 3, 5, 7, 9, 11, 13, 15, -2, -4, -6, -8, -10, -12, -14, -16 };
                const zero: Vec16 = @splat(0);
                const df_mask: Vec16 = @splat(0xDF);
                const nine: Vec16 = @splat(9);
                const forty_eight: Vec16 = @splat('0');
                const sixty_five: Vec16 = @splat('A');
                const five: Vec16 = @splat(5);
                const ten: Vec16 = @splat(10);

                while (in_pos + 32 <= input.len) {
                    const a: Vec16 = input[in_pos..][0..16].*;
                    const b: Vec16 = input[in_pos + 16 ..][0..16].*;
                    const hi_ch = @shuffle(u8, a, b, uzp_even);
                    const lo_ch = @shuffle(u8, a, b, uzp_odd);
                    const hi_d = hi_ch -% forty_eight;
                    const lo_d = lo_ch -% forty_eight;
                    const hi_is_d = hi_d <= nine;
                    const lo_is_d = lo_d <= nine;
                    const hi_a = (hi_ch & df_mask) -% sixty_five;
                    const lo_a = (lo_ch & df_mask) -% sixty_five;
                    const hi_is_a = hi_a <= five;
                    const lo_is_a = lo_a <= five;
                    const any_hi_ok = hi_is_d | hi_is_a;
                    const any_lo_ok = lo_is_d | lo_is_a;
                    const all_true: @Vector(16, bool) = @splat(true);

                    if (@reduce(.Or, any_hi_ok != all_true) or @reduce(.Or, any_lo_ok != all_true)) {
                        return error.InvalidCharacter;
                    }

                    const hi_val = @select(u8, hi_is_d, hi_d, hi_a +% ten);
                    const lo_val = @select(u8, lo_is_d, lo_d, lo_a +% ten);

                    _ = zero;
                    out[out_pos..][0..16].* = (hi_val << @as(@Vector(16, u3), @splat(4))) | lo_val;
                    in_pos += 32;
                    out_pos += 16;
                }
            }

            while (in_pos < input.len) {
                const hi = hexDigit(input[in_pos]) orelse return error.InvalidCharacter;
                const lo = hexDigit(input[in_pos + 1]) orelse return error.InvalidCharacter;
                out[out_pos] = (hi << 4) | lo;
                in_pos += 2;
                out_pos += 1;
            }

            return out[0..needed];
        }
        inline fn hexDigit(c: u8) ?u8 {
            return switch (c) {
                '0'...'9' => c - '0',
                'a'...'f' => c - 'a' + 10,
                'A'...'F' => c - 'A' + 10,
                else => null,
            };
        }
    };
}
