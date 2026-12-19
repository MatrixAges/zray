const std = @import("std");

pub fn create(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-path-zx",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/resources/path/compile_zx_path.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);
    const source = compile.addOutputFileArg("source.zig");
    const types = compile.addOutputFileArg("source_abi.zig");
    const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

    const real_standard = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zxc_abi", .module = abi }},
    });

    real_standard.addImport("sha256_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("sha256_backend"));
    real_standard.addImport("bytes_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("bytes_backend"));

    const test_standard = b.createModule(.{
        .root_source_file = b.path("tests/standard/resources/path/test_standard.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "real_standard", .module = real_standard }},
    });

    const string_mod = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/string.zig"),
        .target = target,
        .optimize = optimize,
    });

    const program = b.createModule(.{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = test_standard },
            .{ .name = "zxc_string", .module = string_mod },
        },
    });

    return b.createModule(.{
        .root_source_file = b.path("tests/standard/resources/path/zx_impl.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "program", .module = program },
            .{ .name = "test_standard", .module = test_standard },
        },
    });
}
