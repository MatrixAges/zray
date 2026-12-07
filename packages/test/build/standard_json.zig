const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-standard-json", "Validate RFC 8259 std:json parsing, recursive transformation, and stringification");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-json",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/json/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);

    for ([_][]const u8{ "source", "library" }) |route| {
        const source = compile.addOutputFileArg(b.fmt("{s}.zig", .{route}));
        const types = compile.addOutputFileArg(b.fmt("{s}_abi.zig", .{route}));
        const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

        const standard = b.createModule(.{
            .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zxc_abi", .module = abi }},
        });

        standard.addImport("sha256_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("sha256_backend"));
        standard.addImport("bytes_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("bytes_backend"));

        const program = b.createModule(.{
            .root_source_file = source,
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "zxc_abi", .module = abi }, .{ .name = "zxc_standard", .module = standard } },
        });

        const tests = b.addTest(.{
            .name = b.fmt("standard-json-{s}", .{route}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/standard/json/execution_test.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{ .{ .name = "program", .module = program }, .{ .name = "standard", .module = standard } },
            }),
        });

        step.dependOn(&b.addRunArtifact(tests).step);
    }

    const resource_tests = b.addTest(.{
        .name = "standard-json-resources",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/resources/json_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "standard", .module = compiler.module("standard") }},
        }),
    });

    resource_tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
    step.dependOn(&b.addRunArtifact(resource_tests).step);

    return step;
}
