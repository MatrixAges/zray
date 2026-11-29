//! The compiler identity that names persistent caches. It covers every compiler source, so a partitioned
//! build defines it in the executable's entry unit: editing compiler sources then relinks the host object
//! instead of recompiling it.
const options = @import("cache_identity_options");
pub const bytes = @as(*const [32]u8, @embedFile("cache_identity_bytes")).*;

pub fn digest() [32]u8 {
    if (options.embed) return bytes;

    return @extern(*const [32]u8, .{ .name = "zxc_cache_identity" }).*;
}
