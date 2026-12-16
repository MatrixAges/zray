const builtin = @import("builtin");
const avx2 = builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .avx2);

pub const group_width: comptime_int = 16;
pub const vector_bytes: comptime_int = if (avx2) 32 else 16;

pub const has_working_vector_reduce: bool = builtin.cpu.arch != .aarch64 or
    builtin.zig_backend == .stage2_llvm;

pub const blake3_lanes: comptime_int = if (!has_working_vector_reduce) 1 else vector_bytes / 4;

pub fn simdEnabled(comptime force_scalar: bool) bool {
    return !force_scalar and has_working_vector_reduce;
}
