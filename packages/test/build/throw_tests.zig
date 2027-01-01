const std = @import("std");
const consolidate = @import("consolidate.zig");
const directory = "tests/language/statements/throw";

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-throw", "Check typed throw diagnostics and execute generated ZX and RX programs");

    const analysis = consolidate.addTestExecutable(b, "throw-analysis", optimize, b.createModule(.{
        .root_source_file = b.path(directory ++ "/rejection_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    }));

    const tool = b.addExecutable(.{ .name = "compile-throw", .root_module = b.createModule(.{
        .root_source_file = b.path(directory ++ "/compile.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler.module("compiler") },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    }) });

    if (compiler.builder.modules.get("generated_objects")) |objects| {
        analysis.root_module.addImport("zxc_generated_objects", objects);
        tool.root_module.addImport("zxc_generated_objects", objects);
    }

    step.dependOn(&b.addRunArtifact(analysis).step);

    const generate = b.addRunArtifact(tool);

    const runtime = consolidate.addTestExecutable(b, "throw-runtime", optimize, b.createModule(.{
        .root_source_file = b.path(directory ++ "/execution_test.zig"),
        .target = target,
        .optimize = optimize,
    }));

    runtime.root_module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    inline for (.{ "workflow", "borrowed" }) |name| {
        const source = generate.addOutputFileArg(name ++ ".zig");
        const types = generate.addOutputFileArg(name ++ "_abi.zig");
        const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

        runtime.root_module.addImport(name, b.createModule(.{
            .root_source_file = source,
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zxc_abi", .module = abi }},
        }));
    }

    step.dependOn(&b.addRunArtifact(runtime).step);

    return step;
}
