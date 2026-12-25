const std = @import("std");
const target = @import("simd_with_abi.zig").target;
const Allocator = std.mem.Allocator;
pub const simd = @import("simd_with_abi.zig").Bind(@import("zxc_abi"));
pub const resolvePathParts = std.fs.path.resolve;
pub const pathParent = std.fs.path.dirname;
pub const pathBasename = std.fs.path.basename;

pub const Sha256 = struct {
    pub const digest_length = 32;

    pub fn hash(input: []const u8, out: *[32]u8, _: struct {}) void {
        if (@inComptime()) return std.crypto.hash.sha2.Sha256.hash(input, out, .{});

        const hashFn = @extern(*const fn ([*]const u8, usize, *[32]u8) callconv(.c) void, .{
            .name = "zxc_rt_sha256_hash",
            .visibility = .hidden,
        });

        hashFn(input.ptr, input.len, out);
    }
};

pub const os = root_os;

const root_os = struct {
    pub const SimdTier = enum(u8) {
        Scalar,
        Neon,
        NeonAes,
        Sse42,
        Avx2,
        Avx512,
    };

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

    pub fn cpuFeatureBits() u32 {
        const probe = @extern(*const fn () callconv(.c) u32, .{
            .name = "zxc_rt_os_cpu_feature_bits",
            .visibility = .hidden,
        });

        return probe();
    }

    pub fn probeCallCount() u32 {
        const count = @extern(*const fn () callconv(.c) u32, .{
            .name = "zxc_rt_os_probe_call_count",
            .visibility = .hidden,
        });

        return count();
    }

    pub fn simdTierValue(comptime Tier: type) Tier {
        const bits = cpuFeatureBits();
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
};

pub const sys = struct {
    pub const os = root_os;
    pub const crypto = struct {
        const Snapshot = [2048]u8;

        pub const Blake3FileError = error{
            AccessDenied, BadPathName, Canceled, FileNotFound, InputOutput,
            InvalidPath, InvalidUtf8, IsDir, NameTooLong, NotDir,
            OutOfMemory, PermissionDenied, SystemResources, Unexpected,
        };

        fn abi() type {
            return @import("zxc_abi").native.@"std:sys/crypto";
        }
        pub fn blake3(allocator: Allocator, data: []const u8) Allocator.Error![]const u8 {
            const hash = @extern(*const fn ([*]const u8, usize, *[32]u8) callconv(.c) void, .{
                .name = "zxc_rt_blake3_hash",
                .visibility = .hidden,
            });

            var digest: [32]u8 = undefined;

            hash(data.ptr, data.len, &digest);

            return allocator.dupe(u8, &digest);
        }
        pub fn blake3Init(allocator: Allocator, input: []const u8) Allocator.Error!abi().Blake3State {
            const init = @extern(*const fn ([*]const u8, usize, *Snapshot, *usize) callconv(.c) void, .{
                .name = "zxc_rt_blake3_init",
                .visibility = .hidden,
            });

            var buf: Snapshot = undefined;
            var len: usize = undefined;

            init(input.ptr, input.len, &buf, &len);

            return .{ .bytes = try allocator.dupe(u8, buf[0..len]) };
        }
        pub fn blake3Update(
            allocator: Allocator,
            input: abi().blake3Update.Input,
        ) error{ InputTooLong, InvalidState, OutOfMemory }!abi().Blake3State {
            const update = @extern(*const fn ([*]const u8, usize, [*]const u8, usize, *Snapshot, *usize) callconv(.c) u8, .{
                .name = "zxc_rt_blake3_update",
                .visibility = .hidden,
            });

            const state = input.state.bytes;
            var buf: Snapshot = undefined;
            var len: usize = undefined;

            switch (update(state.ptr, state.len, input.data.ptr, input.data.len, &buf, &len)) {
                0 => return .{ .bytes = try allocator.dupe(u8, buf[0..len]) },
                1 => return error.InvalidState,
                2 => return error.InputTooLong,
                3 => return input.state,
                else => unreachable,
            }
        }
        pub fn blake3FinalHex(allocator: Allocator, state: abi().Blake3State) error{ InvalidState, OutOfMemory }![]const u8 {
            const final = @extern(*const fn ([*]const u8, usize, *[64]u8) callconv(.c) u8, .{
                .name = "zxc_rt_blake3_final_hex",
                .visibility = .hidden,
            });

            var hex: [64]u8 = undefined;

            if (final(state.bytes.ptr, state.bytes.len, &hex) != 0) return error.InvalidState;

            return allocator.dupe(u8, &hex);
        }
    };
};
