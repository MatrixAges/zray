const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-process-context", "Validate process context APIs and independent IO capability forwarding");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    for ([_][]const u8{ "argv", "environment", "cwd" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("process-context-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/standard/resources/process/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "standard", .module = compiler.module("standard") }},
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    const tool = b.addExecutable(.{ .name = "compile-process-context", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/standard/resources/process/compile.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    }) });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    for ([_][]const u8{ "none", "io", "process", "both" }) |mode| {
        const compile = b.addRunArtifact(tool);

        compile.addArg(mode);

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

            const options = b.addOptions();

            options.addOption(bool, "io", std.mem.eql(u8, mode, "io") or std.mem.eql(u8, mode, "both"));
            options.addOption(bool, "process", std.mem.eql(u8, mode, "process") or std.mem.eql(u8, mode, "both"));

            const module = b.createModule(.{
                .root_source_file = b.path("tests/standard/resources/process/runtime.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{ .{ .name = "program", .module = program }, .{ .name = "standard", .module = standard } },
            });

            module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
            module.addOptions("options", options);
            step.dependOn(consolidate.addTestRun(b, b.fmt("process-context-{s}-{s}", .{ mode, route }), optimize, module));
        }
    }

    return step;
}
