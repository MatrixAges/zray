const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, url_zx: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-url-file", "Validate target platform file URL conversions and allocation cleanup");
    const platform = if (target.result.os.tag == .windows) "windows" else "posix";

    for ([_][]const u8{ "from_path", "to_path", "to_bytes" }) |operation| {
        const tests = consolidate.addTestExecutable(b, b.fmt("url-file-{s}", .{operation}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/standard/resources/url/file/{s}_{s}_test.zig", .{ operation, platform })),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "implementation", .module = url_zx }},
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    step.dependOn(consolidate.addTestRun(b, "url-file-invalid", optimize, b.createModule(.{
        .root_source_file = b.path("tests/standard/resources/url/file/invalid_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "implementation", .module = url_zx }},
    })));

    return step;
}
