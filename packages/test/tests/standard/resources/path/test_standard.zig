const shared = @import("real_standard");

pub var force_windows: bool = false;

pub const os = struct {
    pub const arch = shared.os.arch;
    pub const endianness = shared.os.endianness;
    pub const cpuFeatures = shared.os.cpuFeatures;
    pub const simdTier = shared.os.simdTier;
    pub const simdTierName = shared.os.simdTierName;

    pub fn platform() []const u8 {
        return if (force_windows) "win32" else "darwin";
    }
};

pub const encoding = shared.encoding;
pub const bytes = shared.bytes;
pub const simd = shared.simd;
pub const integer = shared.integer;
pub const float = shared.float;
pub const math = shared.math;
pub const crypto = shared.crypto;
pub const fs = shared.fs;
pub const child_process = shared.child_process;
pub const process = shared.process;
pub const http = shared.http;
pub const time = shared.time;
pub const random = shared.random;
pub const log = shared.log;
pub const request_context = shared.request_context;
pub const gateway = shared.gateway;
pub const Sha256 = shared.Sha256;
pub const resolvePathParts = shared.resolvePathParts;
pub const pathParent = shared.pathParent;
pub const pathBasename = shared.pathBasename;
