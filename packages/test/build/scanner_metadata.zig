const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-scanner-metadata", "Validate generated scanner scalar token metadata");
    const frontend = compiler.module("frontend");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    for ([_][]const u8{ "boundaries", "words", "symbols", "templates", "resources", "flow" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("scanner-metadata-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/language/lexical/scanner_metadata/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "scanner", .module = frontend.import_table.get("generated_parser").? }},
        }));

        if (generated_objects) |objects| tests.root_module.addImport("zxc_generated_objects", objects);

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
