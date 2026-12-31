const core = @import("simd_core.zig");

pub fn Bind(comptime Abi: type) type {
    return struct {
        const Vec16 = Vec(16, u8);
        pub const Vec = core.Vec;
        pub const loadU32Le = core.loadU32Le;
        pub const loadU64Le = core.loadU64Le;
        pub const loadVec16 = core.loadVec16;
        pub const loadVec16Padded = core.loadVec16Padded;
        pub const loadVec32 = core.loadVec32;
        pub const loadVec32Padded = core.loadVec32Padded;
        pub const loadVec64 = core.loadVec64;
        pub const loadVec64Padded = core.loadVec64Padded;
        pub const tableLookup16 = core.tableLookup16;
        pub const tableLookup16Or = core.tableLookup16Or;
        pub const pairAdd16 = core.pairAdd16;
        pub const shufflePrev16 = core.shufflePrev16;
        pub const movemask16 = core.movemask16;
        pub const boolMask16 = core.boolMask16;
        pub const boolMask32 = core.boolMask32;
        pub const boolMaskBulk64 = core.boolMaskBulk64;
        pub const movemaskBulk64 = core.movemaskBulk64;
        pub const prefixXor64 = core.prefixXor64;
        pub const bytePopCount64 = core.bytePopCount64;
        pub const low8 = core.low8;
        pub const Lanes3 = core.Lanes3;
        pub const Lanes3Low8 = core.Lanes3Low8;
        pub const Lanes4 = core.Lanes4;
        pub const Bytes24 = core.Bytes24;
        pub const loadVec8U16 = core.loadVec8U16;
        pub const loadVec4U32 = core.loadVec4U32;
        pub const loadVec2U64 = core.loadVec2U64;
        pub const loadVec4U64 = core.loadVec4U64;
        pub const popCountU64x4 = core.popCountU64x4;
        pub const signedLteq16 = core.signedLteq16;
        pub const widenU8ToU16Vec16 = core.widenU8ToU16Vec16;
        pub const widenU8ToU16Vec8 = core.widenU8ToU16Vec8;
        pub const widenU8ToU32Vec16 = core.widenU8ToU32Vec16;
        pub const truncateU16ToU8Vec8 = core.truncateU16ToU8Vec8;
        pub const truncateU32ToU8Vec4 = core.truncateU32ToU8Vec4;
        pub const zipLo16 = core.zipLo16;
        pub const zipHi16 = core.zipHi16;
        pub const unzipEven16 = core.unzipEven16;
        pub const unzipOdd16 = core.unzipOdd16;
        pub const tableLookup64Raw = core.tableLookup64Raw;
        pub const tableLookup128Raw = core.tableLookup128Raw;
        pub const tableLookup64 = core.tableLookup64;
        pub const tableLookup128 = core.tableLookup128;
        pub const loadDeinterleave3Raw = core.loadDeinterleave3Raw;
        pub const loadDeinterleave3Low8Raw = core.loadDeinterleave3Low8Raw;
        pub const loadDeinterleave4Raw = core.loadDeinterleave4Raw;
        pub const interleave3Raw = core.interleave3Raw;
        pub const interleave4Raw = core.interleave4Raw;
        pub const interleave3Low8Raw = core.interleave3Low8Raw;
        pub const u64x4ToBytesLe = core.u64x4ToBytesLe;
        pub const widenU16ToU32Vec16 = core.widenU16ToU32Vec16;
        pub const u32ToBytesLe = core.u32ToBytesLe;
        pub const u64ToBytesLe = core.u64ToBytesLe;
        pub const loadVec8 = core.loadVec8;
        pub const loadVec2U64FromBytes = core.loadVec2U64FromBytes;
        pub const hasHardwareClmul = core.hasHardwareClmul;
        pub const hasHardwareCrc32 = core.hasHardwareCrc32;
        pub const hasHardwareSha256 = core.hasHardwareSha256;
        pub const clmulLoLo = core.clmulLoLo;
        pub const clmulHiHi = core.clmulHiHi;
        pub const crc32Hw = core.crc32Hw;
        pub const sha256BlocksHw = core.sha256BlocksHw;

        pub inline fn loadDeinterleave3(source: []const u8, offset: u64) Abi.native.@"std:simd".Vec16x3 {
            if (offset > source.len or source.len - offset < 48) {
                return .{ .a = @splat(0), .b = @splat(0), .c = @splat(0) };
            }

            const v = loadDeinterleave3Raw(source[@intCast(offset)..].ptr);

            return .{ .a = v.a, .b = v.b, .c = v.c };
        }
        pub inline fn loadDeinterleave3Low8(source: []const u8, offset: u64) Abi.native.@"std:simd".Vec8x3 {
            if (offset > source.len or source.len - offset < 24) {
                return .{ .a = @splat(0), .b = @splat(0), .c = @splat(0) };
            }

            const v = loadDeinterleave3Low8Raw(source[@intCast(offset)..].ptr);

            return .{ .a = v.a, .b = v.b, .c = v.c };
        }
        pub inline fn loadDeinterleave4(source: []const u8, offset: u64) Abi.native.@"std:simd".Vec16x4 {
            if (offset > source.len or source.len - offset < 64) {
                return .{ .a = @splat(0), .b = @splat(0), .c = @splat(0), .d = @splat(0) };
            }

            const v = loadDeinterleave4Raw(source[@intCast(offset)..].ptr);

            return .{ .a = v.a, .b = v.b, .c = v.c, .d = v.d };
        }
        pub inline fn interleave3(a: Vec16, b: Vec16, c: Vec16) Abi.native.@"std:simd".Vec16x3 {
            const v = interleave3Raw(a, b, c);

            return .{ .a = v.a, .b = v.b, .c = v.c };
        }
        pub inline fn interleave4(a: Vec16, b: Vec16, c: Vec16, d: Vec16) Abi.native.@"std:simd".Vec16x4 {
            const v = interleave4Raw(a, b, c, d);

            return .{ .a = v.a, .b = v.b, .c = v.c, .d = v.d };
        }

        pub inline fn interleave3Low8(a: Vec(8, u8), b: Vec(8, u8), c: Vec(8, u8)) Abi.native.@"std:simd".Vec24 {
            const v = interleave3Low8Raw(a, b, c);

            return .{ .lo = v.lo, .hi = v.hi };
        }
    };
}
