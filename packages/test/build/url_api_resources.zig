const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, url_zx: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-url-api-resources", "Validate public URL record ownership and allocation failure propagation");

    const tests = consolidate.addTestExecutable(b, "url-api-resources", optimize, b.createModule(.{
        .root_source_file = b.path("tests/standard/resources/url/api/record_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "implementation", .module = url_zx }},
    }));

    tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
    step.dependOn(&b.addRunArtifact(tests).step);

    return step;
}
