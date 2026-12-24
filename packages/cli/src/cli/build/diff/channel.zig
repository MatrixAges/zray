const std = @import("std");
const builtin = @import("builtin");
const Compile = @import("../../compilation/state.zig");
const explicit = @import("explicit.zig");

pub fn isEnabled(env: *const std.process.Environ.Map, key: []const u8) bool {
    const value = env.get(key) orelse return false;

    return std.mem.eql(u8, value, "1") or std.mem.eql(u8, value, "true");
}

pub fn select(options: Compile.Options, env: *const std.process.Environ.Map, stderr: *std.Io.Writer) !?Compile.Options {
    var shadow = options;

    if (env.get("ZXC_BACKEND_DIFF_ALT")) |alt| if (alt.len != 0) {
        if (explicit.apply(&shadow, alt)) return shadow;
        try stderr.print("error[backend-diff]: invalid ZXC_BACKEND_DIFF_ALT '{s}'\n", .{alt});

        return null;
    };

    const x86_host = builtin.cpu.arch == .x86_64 and (options.target == null or std.mem.indexOf(u8, options.target.?, "x86_64") != null or std.mem.indexOf(u8, options.target.?, "linux") != null);

    if (options.backend == .self_hosted or (options.backend == null and options.optimize == .debug and builtin.cpu.arch == .x86_64 and options.target == null)) {
        shadow.backend = .llvm;
    } else if (x86_host) {
        shadow.backend = .self_hosted;
    } else {
        shadow.backend = .llvm;
        shadow.optimize = if (options.optimize == .safe) .fast else .safe;

        try stderr.print("note[backend-diff]: self-hosted backend unavailable on host arch; comparing llvm {s} vs {s}\n", .{ @tagName(shadow.optimize), @tagName(options.optimize) });
    }

    return shadow;
}
