const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-process-stdio", "Validate standard stream boundaries and failure cleanup");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-stdio-zx",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/resources/stdio/compile_zx_stdio.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);
    const source = compile.addOutputFileArg("source.zig");
    const types = compile.addOutputFileArg("source_abi.zig");
    const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

    const stdio_standard = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zxc_abi", .module = abi }},
    });

    stdio_standard.addImport("sha256_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("sha256_backend"));
    stdio_standard.addImport("bytes_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("bytes_backend"));

    const program = b.createModule(.{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = stdio_standard },
        },
    });

    const stdio_zx = b.createModule(.{
        .root_source_file = b.path("tests/standard/resources/stdio/zx_impl.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "program", .module = program }},
    });

    for ([_][]const u8{ "read", "write" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("process-stdio-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/standard/resources/stdio/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "stdio_zx", .module = stdio_zx },
                .{ .name = "standard", .module = stdio_standard },
            },
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/runtime/stdio/run_test.ts"));
    run.addFileInput(b.path("tests/runtime/stdio/fixture.ts"));
    run.addFileArg(cli.namedLazyPath("zxc"));
    run.addDirectoryArg(b.path("tests/runtime/stdio/fixtures"));
    run.addArg(@tagName(optimize));
    step.dependOn(&run.step);

    return step;
}
