const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, url_zx: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-url-idna", "Validate Unicode18 nontransitional IDNA profile and allocation cleanup");
    const files = b.addWriteFiles();
    _ = files.addCopyFile(b.path("upstream/unicode/18.0.0/IdnaTestV2.txt"), "IdnaTestV2.txt");

    const data = b.createModule(.{
        .root_source_file = files.add("data.zig", "pub const text = @embedFile(\"IdnaTestV2.txt\");\n"),
        .target = target,
        .optimize = optimize,
    });

    for ([_][]const u8{ "corpus", "resources" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("url-idna-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/standard/resources/url/idna/conformance/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "implementation", .module = url_zx }, .{ .name = "idna_data", .module = data } },
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
