const std = @import("std");
const builtin = @import("builtin");

// Bit layout returned by `cpuFeatureBits()` (bits 30..31 are internal cache flags and masked out):
//   bits  0..1 : arch code (0 = Aarch64, 1 = X86_64, 2 = Other)
//   bits  2..4 : SIMD tier (0 = Scalar, 1 = Neon, 2 = NeonAes, 3 = Sse42, 4 = Avx2, 5 = Avx512)
//   bit   5    : neon
//   bit   6    : arm_aes
//   bit   7    : arm_pmull
//   bit   8    : arm_crc32
//   bit   9    : arm_sha3
//   bit  10    : arm_dotprod
//   bit  11    : arm_sve
//   bit  12    : ssse3
//   bit  13    : sse4_2
//   bit  14    : pclmulqdq
//   bit  15    : avx
//   bit  16    : avx2
//   bit  17    : bmi1
//   bit  18    : bmi2
//   bit  19    : avx512f
//   bit  20    : avx512bw
//   bit  21    : avx512dq
//   bit  22    : avx512vl
//   bit  23    : avx512vbmi
//   bits 24..29: reserved (0)
const ready_bit: u32 = 1 << 31;
const probing_bit: u32 = 1 << 30;
const feature_mask: u32 = ~(ready_bit | probing_bit);
const bit_neon: u32 = 1 << 5;
const bit_arm_aes: u32 = 1 << 6;
const bit_arm_pmull: u32 = 1 << 7;
const bit_arm_crc32: u32 = 1 << 8;
const bit_arm_sha3: u32 = 1 << 9;
const bit_arm_dotprod: u32 = 1 << 10;
const bit_arm_sve: u32 = 1 << 11;
const bit_ssse3: u32 = 1 << 12;
const bit_sse4_2: u32 = 1 << 13;
const bit_pclmulqdq: u32 = 1 << 14;
const bit_avx: u32 = 1 << 15;
const bit_avx2: u32 = 1 << 16;
const bit_bmi1: u32 = 1 << 17;
const bit_bmi2: u32 = 1 << 18;
const bit_avx512f: u32 = 1 << 19;
const bit_avx512bw: u32 = 1 << 20;
const bit_avx512dq: u32 = 1 << 21;
const bit_avx512vl: u32 = 1 << 22;
const bit_avx512vbmi: u32 = 1 << 23;
var cached_bits: std.atomic.Value(u32) = .init(0);
var probe_calls: std.atomic.Value(u32) = .init(0);

pub const SimdTier = enum(u8) {
    Scalar,
    Neon,
    NeonAes,
    Sse42,
    Avx2,
    Avx512,
};

pub fn arch() []const u8 {
    return switch (builtin.cpu.arch) {
        .x86 => "ia32",
        .x86_64 => "x64",
        .aarch64, .aarch64_be => "arm64",
        .arm, .armeb, .thumb, .thumbeb => "arm",
        .loongarch64 => "loong64",
        .powerpc64, .powerpc64le => "ppc64",
        else => @tagName(builtin.cpu.arch),
    };
}

pub fn platform() []const u8 {
    if (builtin.abi.isAndroid()) return "android";

    return switch (builtin.os.tag) {
        .macos => "darwin",
        .windows => "win32",
        .illumos => "sunos",
        else => @tagName(builtin.os.tag),
    };
}

pub fn endianness() []const u8 {
    return switch (builtin.cpu.arch.endian()) {
        .big => "BE",
        .little => "LE",
    };
}

const CpuidRegs = struct {
    eax: u32,
    ebx: u32,
    ecx: u32,
    edx: u32,
};

fn sysctlBool(comptime key: [:0]const u8) bool {
    if (comptime builtin.os.tag != .macos) return false;

    var val: c_int = 0;
    var size: usize = @sizeOf(c_int);
    const rc = std.c.sysctlbyname(key.ptr, &val, &size, null, 0);

    return rc == 0 and val != 0;
}

inline fn cpuid(leaf: u32, subleaf: u32) CpuidRegs {
    if (comptime builtin.cpu.arch != .x86_64 or builtin.zig_backend != .stage2_llvm) {
        return .{ .eax = 0, .ebx = 0, .ecx = 0, .edx = 0 };
    }

    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;

    asm volatile ("cpuid"
        : [eax] "={eax}" (eax),
          [ebx] "={ebx}" (ebx),
          [ecx] "={ecx}" (ecx),
          [edx] "={edx}" (edx),
        : [in_eax] "{eax}" (leaf),
          [in_ecx] "{ecx}" (subleaf),
    );

    return .{ .eax = eax, .ebx = ebx, .ecx = ecx, .edx = edx };
}

inline fn xgetbv0() u64 {
    if (comptime builtin.cpu.arch != .x86_64 or builtin.zig_backend != .stage2_llvm) return 0;

    var lo: u32 = undefined;
    var hi: u32 = undefined;

    asm volatile ("xgetbv"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
        : [ecx] "{ecx}" (@as(u32, 0)),
    );

    return (@as(u64, hi) << 32) | @as(u64, lo);
}

fn detectBits() u32 {
    if (comptime builtin.cpu.arch == .aarch64) {
        var bits: u32 = 0; // arch = 0 (Aarch64)

        if (comptime builtin.os.tag == .macos) {
            if (sysctlBool("hw.optional.neon") or true) bits |= bit_neon;
            if (sysctlBool("hw.optional.arm.FEAT_AES")) bits |= bit_arm_aes;
            if (sysctlBool("hw.optional.arm.FEAT_PMULL") or (bits & bit_arm_aes) != 0) bits |= bit_arm_pmull;
            if (sysctlBool("hw.optional.armv8_crc32")) bits |= bit_arm_crc32;
            if (sysctlBool("hw.optional.arm.FEAT_SHA3")) bits |= bit_arm_sha3;
            if (sysctlBool("hw.optional.arm.FEAT_DotProd")) bits |= bit_arm_dotprod;
        } else if (comptime builtin.os.tag == .linux) {
            const hwcap = std.os.linux.getauxval(std.elf.AT_HWCAP);
            const hwcap2 = std.os.linux.getauxval(std.elf.AT_HWCAP2);

            if ((hwcap & (1 << 1)) != 0) bits |= bit_neon;
            if ((hwcap & (1 << 3)) != 0) bits |= bit_arm_aes;
            if ((hwcap & (1 << 4)) != 0) bits |= bit_arm_pmull;
            if ((hwcap & (1 << 7)) != 0) bits |= bit_arm_crc32;
            if ((hwcap & (1 << 17)) != 0) bits |= bit_arm_sha3;
            if ((hwcap & (1 << 20)) != 0) bits |= bit_arm_dotprod;
            if ((hwcap & (1 << 22)) != 0 or (hwcap2 & 1) != 0) bits |= bit_arm_sve;
        } else {
            if (std.Target.aarch64.featureSetHas(builtin.cpu.features, .neon)) bits |= bit_neon;
            if (std.Target.aarch64.featureSetHas(builtin.cpu.features, .aes)) bits |= bit_arm_aes | bit_arm_pmull;
        }

        const tier: u32 = if ((bits & bit_neon) != 0 and (bits & bit_arm_pmull) != 0)
            2 // NeonAes

        else if ((bits & bit_neon) != 0)
            1 // Neon
        else
            0; // Scalar

        return bits | (tier << 2);
    } else if (comptime builtin.cpu.arch == .x86_64) {
        var bits: u32 = 1; // arch = 1 (X86_64)

        if (comptime builtin.zig_backend == .stage2_llvm) {
            const max_leaf = cpuid(0, 0).eax;

            if (max_leaf >= 1) {
                const r1 = cpuid(1, 0);

                if ((r1.ecx & (1 << 9)) != 0) bits |= bit_ssse3;
                if ((r1.ecx & (1 << 1)) != 0) bits |= bit_pclmulqdq;
                if ((r1.ecx & (1 << 20)) != 0) bits |= bit_sse4_2;

                const osxsave = (r1.ecx & (1 << 27)) != 0;
                const avx_hw = (r1.ecx & (1 << 28)) != 0;

                if (osxsave and avx_hw) {
                    const xcr0 = xgetbv0();
                    const ymm_os = (xcr0 & 0x6) == 0x6;
                    const zmm_os = (xcr0 & 0xE6) == 0xE6;

                    if (ymm_os) bits |= bit_avx;

                    if (max_leaf >= 7) {
                        const r7 = cpuid(7, 0);

                        if ((r7.ebx & (1 << 3)) != 0) bits |= bit_bmi1;
                        if (ymm_os and ((r7.ebx & (1 << 5)) != 0)) bits |= bit_avx2;
                        if ((r7.ebx & (1 << 8)) != 0) bits |= bit_bmi2;

                        if (zmm_os) {
                            if ((r7.ebx & (1 << 16)) != 0) bits |= bit_avx512f;
                            if ((r7.ebx & (1 << 17)) != 0) bits |= bit_avx512dq;
                            if ((r7.ebx & (1 << 30)) != 0) bits |= bit_avx512bw;
                            if ((r7.ebx & (1 << 31)) != 0) bits |= bit_avx512vl;
                            if ((r7.ecx & (1 << 1)) != 0) bits |= bit_avx512vbmi;
                        }
                    }
                }
            }
        } else {
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .ssse3)) bits |= bit_ssse3;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .sse4_2)) bits |= bit_sse4_2;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .pclmul)) bits |= bit_pclmulqdq;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx)) bits |= bit_avx;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx2)) bits |= bit_avx2;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .bmi)) bits |= bit_bmi1;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .bmi2)) bits |= bit_bmi2;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx512f)) bits |= bit_avx512f;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx512bw)) bits |= bit_avx512bw;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx512dq)) bits |= bit_avx512dq;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx512vl)) bits |= bit_avx512vl;
            if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx512vbmi)) bits |= bit_avx512vbmi;
        }

        const tier: u32 = if ((bits & bit_avx512f) != 0 and (bits & bit_avx512bw) != 0 and (bits & bit_avx512vl) != 0 and (bits & bit_pclmulqdq) != 0)
            5 // Avx512

        else if ((bits & bit_avx2) != 0 and (bits & bit_pclmulqdq) != 0)
            4 // Avx2
        else if ((bits & bit_sse4_2) != 0)
            3 // Sse42
        else
            0; // Scalar

        return bits | (tier << 2);
    } else {
        return 2; // arch = 2 (Other), tier = 0 (Scalar)
    }
}

inline fn cachedBits() u32 {
    const raw = cached_bits.load(.acquire);

    if ((raw & ready_bit) != 0) return raw;

    return probeOnce();
}

fn probeOnce() u32 {
    @branchHint(.cold);

    if (cached_bits.cmpxchgStrong(0, probing_bit, .acq_rel, .acquire) == null) {
        _ = probe_calls.fetchAdd(1, .monotonic);

        const bits = detectBits() | ready_bit;

        cached_bits.store(bits, .release);

        return bits;
    }

    while (true) {
        const current = cached_bits.load(.acquire);

        if ((current & ready_bit) != 0) return current;

        std.atomic.spinLoopHint();
    }
}

pub fn probeCallCount() u32 {
    return probe_calls.load(.acquire);
}

pub fn simdTierValue(comptime Tier: type) Tier {
    const bits = cachedBits();
    const raw: u3 = @truncate(bits >> 2);

    return switch (raw) {
        1 => .Neon,
        2 => .NeonAes,
        3 => .Sse42,
        4 => .Avx2,
        5 => .Avx512,
        else => .Scalar,
    };
}

pub fn simdTier() SimdTier {
    return simdTierValue(SimdTier);
}

pub fn Dispatcher(comptime FnType: type, comptime selector: anytype) type {
    const info = @typeInfo(@TypeOf(selector));
    const fn_info = if (info == .pointer) @typeInfo(info.pointer.child).@"fn" else info.@"fn";
    const Tier = fn_info.param_types[0].?;

    return struct {
        var cached_addr: std.atomic.Value(usize) = .init(0);

        pub inline fn get() FnType {
            const addr = cached_addr.load(.acquire);

            if (addr != 0) return @ptrFromInt(addr);

            return resolveSlow();
        }

        fn resolveSlow() FnType {
            @branchHint(.cold);

            const resolved: FnType = selector(simdTierValue(Tier));

            cached_addr.store(@intFromPtr(resolved), .release);

            return resolved;
        }
    };
}

pub fn cpuFeatureBits() u32 {
    return cachedBits() & feature_mask;
}
