const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-scalar-wrapper", "Validate zero-cost single-scalar-field wrapper unboxing, isolation, and codegen");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-scalar-wrapper",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/language/types/scalar_wrapper/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);

    for ([_][]const u8{ "source", "library" }) |route| {
        const source = compile.addOutputFileArg(b.fmt("{s}.zig", .{route}));
        const types = compile.addOutputFileArg(b.fmt("{s}_abi.zig", .{route}));
        const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

        const program = b.createModule(.{
            .root_source_file = source,
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zxc_abi", .module = abi }},
        });

        const tests = b.addTest(.{
            .name = b.fmt("scalar-wrapper-{s}", .{route}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/language/types/scalar_wrapper/execution_test.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "program", .module = program }},
            }),
        });

        step.dependOn(&b.addRunArtifact(tests).step);
    }

    for ([_][]const u8{ "codegen", "isolation" }) |name| {
        const tests = b.addTest(.{
            .name = b.fmt("scalar-wrapper-{s}", .{name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("tests/language/types/scalar_wrapper/{s}_test.zig", .{name})),
                .target = target,
                .optimize = optimize,
                .strip = if (optimize == .safe or optimize == .fast) true else null,
                .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
            }),
        });

        if (generated_objects) |objects| tests.root_module.addImport("zxc_generated_objects", objects);

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
