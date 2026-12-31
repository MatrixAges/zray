const std = @import("std");
const Compile = @import("../../compilation/state.zig");

pub fn apply(shadow: *Compile.Options, alt: []const u8) bool {
    if (std.mem.eql(u8, alt, "llvm")) {
        shadow.backend = .llvm;
    } else if (std.mem.eql(u8, alt, "self-hosted") or std.mem.eql(u8, alt, "self_hosted")) {
        shadow.backend = .self_hosted;
    } else if (std.mem.eql(u8, alt, "safe") or std.mem.eql(u8, alt, "fast")) {
        shadow.backend = .llvm;
        shadow.optimize = if (std.mem.eql(u8, alt, "safe")) .safe else .fast;
    } else {
        return false;
    }

    return true;
}
