const shared = @import("real_standard");
const test_standard = @This();
pub var force_windows: bool = false;

pub const os = struct {
    pub const arch = shared.os.arch;
    pub const endianness = shared.os.endianness;
    pub const cpuFeatureBits = shared.os.cpuFeatureBits;
    pub const SimdTier = shared.os.SimdTier;
    pub const simdTierValue = shared.os.simdTierValue;
    pub const simdTier = shared.os.simdTier;
    pub const probeCallCount = shared.os.probeCallCount;
    pub const Dispatcher = shared.os.Dispatcher;

    pub fn platform() []const u8 {
        return if (force_windows) "win32" else "darwin";
    }
};

pub const simd = shared.simd;

pub const sys = struct {
    pub const io = shared.sys.io;
    pub const http = shared.sys.http;
    pub const crypto = shared.sys.crypto;
    pub const process = shared.sys.process;
    pub const context = shared.sys.context;
    pub const os = test_standard.os;
};

pub const request_context = shared.request_context;
pub const gateway = shared.gateway;
pub const Sha256 = shared.Sha256;
pub const resolvePathParts = shared.resolvePathParts;
pub const pathParent = shared.pathParent;
pub const pathBasename = shared.pathBasename;
