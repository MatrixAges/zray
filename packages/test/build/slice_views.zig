const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-slice-views", "Validate zero-copy array.slice, UTF-8 string.slice, and COW alias safety");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-slice-views",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/language/types/slice_views/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);
    const standard = compiler.module("standard");
    const zero_copy_src = compile.addOutputFileArg("zero_copy.zig");
    const zero_copy_types = compile.addOutputFileArg("zero_copy_abi.zig");
    const zero_copy_abi = b.createModule(.{ .root_source_file = zero_copy_types, .target = target, .optimize = optimize });

    const zero_copy_prog = b.createModule(.{
        .root_source_file = zero_copy_src,
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "zxc_abi", .module = zero_copy_abi }, .{ .name = "zxc_standard", .module = standard } },
    });

    for ([_][]const u8{ "source", "library" }) |route| {
        const source = compile.addOutputFileArg(b.fmt("{s}.zig", .{route}));
        const types = compile.addOutputFileArg(b.fmt("{s}_abi.zig", .{route}));
        const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

        const program = b.createModule(.{
            .root_source_file = source,
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "zxc_abi", .module = abi }, .{ .name = "zxc_standard", .module = standard } },
        });

        const tests = b.addTest(.{
            .name = b.fmt("slice-views-{s}", .{route}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/language/types/slice_views/execution_test.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{ .{ .name = "program", .module = program }, .{ .name = "zero_copy", .module = zero_copy_prog } },
            }),
        });

        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
