const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-bytes-index", "Validate pure-value BytesIndex interning, resizing, zero-copy lookups, and allocation safety");

    const tool = b.addExecutable(.{
        .name = "compile-bytes-index",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/core/bytes_index/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    const compile = b.addRunArtifact(tool);
    const source = compile.addOutputFileArg("bytes_index.zig");
    const types = compile.addOutputFileArg("bytes_index_abi.zig");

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
        .root_source_file = b.path("tests/core/bytes_index/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "program", .module = program },
            .{ .name = "abi", .module = abi },
        },
    });

    module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    step.dependOn(consolidate.addTestRun(b, "core-bytes-index", optimize, module));

    return step;
}
