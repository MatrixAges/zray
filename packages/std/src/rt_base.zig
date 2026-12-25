const blake3 = @import("sys/crypto_blake3_core.zig");
const os = @import("sys/os.zig");
const Sha256 = @import("crypto/sha256.zig").Sha256;
const bytes = @import("bytes/fast.zig");

comptime {
    _ = @import("memory_rt");

    @export(&blake3Hash, .{ .name = "zxc_rt_blake3_hash", .visibility = .hidden });
    @export(&blake3Init, .{ .name = "zxc_rt_blake3_init", .visibility = .hidden });
    @export(&blake3Update, .{ .name = "zxc_rt_blake3_update", .visibility = .hidden });
    @export(&blake3FinalHex, .{ .name = "zxc_rt_blake3_final_hex", .visibility = .hidden });
    @export(&cpuFeatureBits, .{ .name = "zxc_rt_os_cpu_feature_bits", .visibility = .hidden });
    @export(&probeCallCount, .{ .name = "zxc_rt_os_probe_call_count", .visibility = .hidden });
    @export(&isValidUtf8, .{ .name = "zxc_rt_bytes_is_valid_utf8", .visibility = .hidden });
    @export(&bytesHash, .{ .name = "zxc_rt_bytes_hash", .visibility = .hidden });
    @export(&sha256Hash, .{ .name = "zxc_rt_sha256_hash", .visibility = .hidden });
}

fn blake3Hash(data_ptr: [*]const u8, data_len: usize, out: *[32]u8) callconv(.c) void {
    blake3.hash32(data_ptr[0..data_len], out);
}

fn blake3Init(
    input_ptr: [*]const u8,
    input_len: usize,
    out_buf: *[blake3.max_snapshot_bytes]u8,
    out_len: *usize,
) callconv(.c) void {
    out_len.* = blake3.initSnapshotBuf(input_ptr[0..input_len], out_buf);
}

fn blake3Update(
    state_ptr: [*]const u8,
    state_len: usize,
    data_ptr: [*]const u8,
    data_len: usize,
    out_buf: *[blake3.max_snapshot_bytes]u8,
    out_len: *usize,
) callconv(.c) u8 {
    return @backingInt(blake3.updateSnapshotBuf(state_ptr[0..state_len], data_ptr[0..data_len], out_buf, out_len));
}

fn blake3FinalHex(state_ptr: [*]const u8, state_len: usize, out_64: *[64]u8) callconv(.c) u8 {
    return @backingInt(blake3.finalHexBuf(state_ptr[0..state_len], out_64));
}

fn cpuFeatureBits() callconv(.c) u32 {
    return os.cpuFeatureBits();
}

fn probeCallCount() callconv(.c) u32 {
    return os.probeCallCount();
}

fn isValidUtf8(ptr: [*]const u8, len: usize) callconv(.c) bool {
    return bytes.isValidUtf8(ptr[0..len]);
}

fn bytesHash(seed: u64, ptr: [*]const u8, len: usize) callconv(.c) u64 {
    return bytes.hash(seed, ptr[0..len]);
}

fn sha256Hash(ptr: [*]const u8, len: usize, out: *[32]u8) callconv(.c) void {
    Sha256.hash(ptr[0..len], out, .{});
}
