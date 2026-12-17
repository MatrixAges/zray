const std = @import("std");

pub fn add(b: *std.Build, url_zx: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-url-parser", "Validate complete pinned WPT URL parsing and serialization corpus");

    for (0..9) |group| {
        const tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/standard/resources/url/parser/group_{d}_test.zig", .{group})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "implementation", .module = url_zx }},
        }) });

        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
