const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-u64-map", "Validate pure-value U64Map sentinels, collisions, tombstone rehash, resizing, and allocation safety");

    const tool = b.addExecutable(.{
        .name = "compile-u64-map",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/core/u64_map/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    const compile = b.addRunArtifact(tool);
    const source = compile.addOutputFileArg("u64_map.zig");
    const types = compile.addOutputFileArg("u64_map_abi.zig");

    compile.addDirectoryArg(b.path("../core/src"));

    const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

    const program = b.createModule(.{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = compiler.module("standard") },
        },
    });

    const module = b.createModule(.{
        .root_source_file = b.path("tests/core/u64_map/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "program", .module = program }},
    });

    module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    step.dependOn(consolidate.addTestRun(b, "core-u64-map", optimize, module));

    return step;
}
