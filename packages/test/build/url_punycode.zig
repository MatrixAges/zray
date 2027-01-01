const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, url_zx: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-url-punycode", "Validate RFC3492 encoding decoding invalid inputs and resource cleanup");

    for ([_][]const u8{ "rfc", "boundary", "properties", "rejection", "allocation" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("url-punycode-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/standard/resources/url/idna/punycode/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "implementation", .module = url_zx }},
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
