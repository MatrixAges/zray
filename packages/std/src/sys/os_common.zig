const std = @import("std");
const target = @import("builtin").target;
const Common = @This();

pub const SimdTier = enum(u8) {
    Scalar,
    Neon,
    NeonAes,
    Sse42,
    Avx2,
    Avx512,
};

pub fn WithProbe(comptime Probe: type) type {
    return struct {
        pub const SimdTier = Common.SimdTier;
        pub const cpuFeatureBits = Probe.cpuFeatureBits;
        pub const probeCallCount = Probe.probeCallCount;

        pub fn arch() []const u8 {
            return switch (target.cpu.arch) {
                .x86 => "ia32",
                .x86_64 => "x64",
                .aarch64, .aarch64_be => "arm64",
                .arm, .armeb, .thumb, .thumbeb => "arm",
                .loongarch64 => "loong64",
                .powerpc64, .powerpc64le => "ppc64",
                else => @tagName(target.cpu.arch),
            };
        }

        pub fn platform() []const u8 {
            if (target.abi.isAndroid()) return "android";

            return switch (target.os.tag) {
                .macos => "darwin",
                .windows => "win32",
                .illumos => "sunos",
                else => @tagName(target.os.tag),
            };
        }

        pub fn endianness() []const u8 {
            return switch (target.cpu.arch.endian()) {
                .big => "BE",
                .little => "LE",
            };
        }

        pub fn simdTierValue(comptime Tier: type) Tier {
            const bits = Probe.cpuFeatureBits();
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

        pub fn simdTier() Common.SimdTier {
            return simdTierValue(Common.SimdTier);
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
    };
}
