const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-deep-state-updates", "Validate loop.next deep static paths and nested indexed writes across source and library routes");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-deep-state-updates",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/language/statements/deep_state_updates/compile.zig"),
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

        const module = b.createModule(.{
            .root_source_file = b.path("tests/language/statements/deep_state_updates/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "program", .module = program }},
        });

        module.addAnonymousImport("allocation_testing", .{
            .root_source_file = b.path("tests/support/allocation_testing.zig"),
            .target = target,
            .optimize = optimize,
        });

        step.dependOn(&b.addRunArtifact(b.addTest(.{
            .name = b.fmt("deep-state-updates-{s}", .{route}),
            .root_module = module,
        })).step);
    }

    return step;
}
