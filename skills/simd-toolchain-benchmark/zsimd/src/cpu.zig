const std = @import("std");
const builtin = @import("builtin");

pub const Arch = enum {
    aarch64,
    x86_64,
    other,
};

pub const DispatchTier = enum(u8) {
    scalar = 0,
    neon = 1,
    neon_aes = 2,
    sse42 = 3,
    avx2 = 4,
    avx512 = 5,
    pub fn name(self: DispatchTier) []const u8 {
        return switch (self) {
            .scalar => "scalar",
            .neon => "neon",
            .neon_aes => "neon+aes/pmull",
            .sse42 => "sse4.2",
            .avx2 => "avx2+pclmul",
            .avx512 => "avx512",
        };
    }
};

pub const Features = struct {
    arch: Arch,
    neon: bool = false,
    arm_aes: bool = false,
    arm_pmull: bool = false,
    arm_crc32: bool = false,
    arm_sha3: bool = false,
    arm_dotprod: bool = false,
    arm_sve: bool = false,
    ssse3: bool = false,
    sse4_2: bool = false,
    pclmulqdq: bool = false,
    avx: bool = false,
    avx2: bool = false,
    bmi1: bool = false,
    bmi2: bool = false,
    avx512f: bool = false,
    avx512bw: bool = false,
    avx512dq: bool = false,
    avx512vl: bool = false,
    avx512vbmi: bool = false,
    pub fn bestTier(self: Features) DispatchTier {
        return switch (self.arch) {
            .aarch64 => if (self.neon and self.arm_pmull) .neon_aes else if (self.neon) .neon else .scalar,
            .x86_64 => if (self.avx512f and self.avx512bw and self.avx512vl and self.pclmulqdq)
                .avx512
            else if (self.avx2 and self.pclmulqdq)
                .avx2
            else if (self.sse4_2)
                .sse42
            else
                .scalar,
            .other => .scalar,
        };
    }
};

fn sysctlBool(comptime key: [:0]const u8) bool {
    if (builtin.os.tag != .macos) return false;

    var val: c_int = 0;
    var size: usize = @sizeOf(c_int);
    const rc = std.c.sysctlbyname(key.ptr, &val, &size, null, 0);

    return rc == 0 and val != 0;
}

const CpuidRegs = struct {
    eax: u32,
    ebx: u32,
    ecx: u32,
    edx: u32,
};

inline fn cpuid(leaf: u32, subleaf: u32) CpuidRegs {
    if (comptime builtin.cpu.arch != .x86_64) return .{ .eax = 0, .ebx = 0, .ecx = 0, .edx = 0 };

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
    if (comptime builtin.cpu.arch != .x86_64) return 0;

    var lo: u32 = undefined;
    var hi: u32 = undefined;

    asm volatile ("xgetbv"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
        : [ecx] "{ecx}" (@as(u32, 0)),
    );

    return (@as(u64, hi) << 32) | @as(u64, lo);
}

pub fn detectRuntime() Features {
    if (comptime builtin.cpu.arch == .aarch64) {
        var f = Features{ .arch = .aarch64 };

        if (comptime builtin.os.tag == .macos) {
            f.neon = sysctlBool("hw.optional.neon") or true;
            f.arm_aes = sysctlBool("hw.optional.arm.FEAT_AES");
            f.arm_pmull = sysctlBool("hw.optional.arm.FEAT_PMULL") or f.arm_aes;
            f.arm_crc32 = sysctlBool("hw.optional.armv8_crc32");
            f.arm_sha3 = sysctlBool("hw.optional.arm.FEAT_SHA3");
            f.arm_dotprod = sysctlBool("hw.optional.arm.FEAT_DotProd");
            f.arm_sve = false;
        } else if (comptime builtin.os.tag == .linux) {
            const hwcap = std.os.linux.getauxval(std.elf.AT_HWCAP);
            const hwcap2 = std.os.linux.getauxval(std.elf.AT_HWCAP2);

            f.neon = (hwcap & (1 << 1)) != 0; // HWCAP_ASIMD
            f.arm_aes = (hwcap & (1 << 3)) != 0; // HWCAP_AES
            f.arm_pmull = (hwcap & (1 << 4)) != 0; // HWCAP_PMULL
            f.arm_crc32 = (hwcap & (1 << 7)) != 0; // HWCAP_CRC32
            f.arm_sha3 = (hwcap & (1 << 17)) != 0; // HWCAP_SHA3
            f.arm_dotprod = (hwcap & (1 << 20)) != 0; // HWCAP_ASIMDDP
            f.arm_sve = (hwcap & (1 << 22)) != 0 or (hwcap2 & 1) != 0;
        } else {
            f.neon = std.Target.aarch64.featureSetHas(builtin.cpu.features, .neon);
            f.arm_aes = std.Target.aarch64.featureSetHas(builtin.cpu.features, .aes);
            f.arm_pmull = f.arm_aes;
        }

        return f;
    } else if (comptime builtin.cpu.arch == .x86_64) {
        var f = Features{ .arch = .x86_64 };
        const max_leaf = cpuid(0, 0).eax;

        if (max_leaf >= 1) {
            const r1 = cpuid(1, 0);

            f.ssse3 = (r1.ecx & (1 << 9)) != 0;
            f.pclmulqdq = (r1.ecx & (1 << 1)) != 0;
            f.sse4_2 = (r1.ecx & (1 << 20)) != 0;

            const osxsave = (r1.ecx & (1 << 27)) != 0;
            const avx_hw = (r1.ecx & (1 << 28)) != 0;

            if (osxsave and avx_hw) {
                const xcr0 = xgetbv0();
                const ymm_os = (xcr0 & 0x6) == 0x6;
                const zmm_os = (xcr0 & 0xE6) == 0xE6;

                f.avx = ymm_os;

                if (max_leaf >= 7) {
                    const r7 = cpuid(7, 0);

                    f.bmi1 = (r7.ebx & (1 << 3)) != 0;
                    f.avx2 = ymm_os and ((r7.ebx & (1 << 5)) != 0);
                    f.bmi2 = (r7.ebx & (1 << 8)) != 0;

                    if (zmm_os) {
                        f.avx512f = (r7.ebx & (1 << 16)) != 0;
                        f.avx512dq = (r7.ebx & (1 << 17)) != 0;
                        f.avx512bw = (r7.ebx & (1 << 30)) != 0;
                        f.avx512vl = (r7.ebx & (1 << 31)) != 0;
                        f.avx512vbmi = (r7.ecx & (1 << 1)) != 0;
                    }
                }
            }
        }

        return f;
    } else {
        return .{ .arch = .other };
    }
}

/// Thread-safe, zero-C Function Multi-Versioning (FMV) cached dispatcher pattern.
pub fn Dispatcher(comptime FnType: type, comptime selector: fn (Features) FnType) type {
    return struct {
        var cached_addr = std.atomic.Value(usize).init(0);

        pub inline fn get() FnType {
            const addr = cached_addr.load(.acquire);

            if (addr != 0) return @ptrFromInt(addr);

            return resolveSlow();
        }

        fn resolveSlow() FnType {
            @branchHint(.cold);

            const resolved = selector(detectRuntime());

            cached_addr.store(@intFromPtr(resolved), .release);

            return resolved;
        }
    };
}
