const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-standard-cli", "Validate pure-ZX std:cli Brocli parsing, rules, help, and RX integration");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-cli",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/cli/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe) true else null,
            .imports = &.{
                .{ .name = "compiler", .module = compiler.module("compiler") },
                .{ .name = "rx", .module = compiler.module("rx") },
                .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            },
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
                .{ .name = "zxc_standard", .module = standard },
                .{ .name = "zxc_string", .module = string_mod },
            },
        });

        const tests = b.addTest(.{
            .name = b.fmt("standard-cli-{s}", .{route}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/standard/cli/execution_test.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{ .{ .name = "program", .module = program } },
            }),
        });

        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
