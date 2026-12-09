const std = @import("std");

pub fn module(b: *std.Build, frontend: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("tests/support/lexer.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zx", .module = frontend.import_table.get("zx").? },
            .{ .name = "generated", .module = frontend.import_table.get("generated_parser").? },
        },
    });
}
