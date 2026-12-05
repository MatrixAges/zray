const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-reverse-ownership", "Verify owned reverse buffers borrowed values and shared aliases");
    const directory = "tests/collections/reverse_ownership";

    const tool = b.addExecutable(.{ .name = "compile-reverse-ownership", .root_module = b.createModule(.{
        .root_source_file = b.path(directory ++ "/compile.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    }) });

    for ([_][]const u8{ "map_unique", "map_shared", "filter_unique", "filter_shared", "borrowed", "literal", "object_unique", "tuple_unique", "loop_unique", "loop_shared" }) |mode| {
        const generate = b.addRunArtifact(tool);

        generate.addFileArg(b.path(b.fmt(directory ++ "/fixtures/{s}.zx", .{mode})));

        for ([_][]const u8{ "source", "library" }) |route| {
            const source = generate.addOutputFileArg(b.fmt("{s}.zig", .{route}));
            const types = generate.addOutputFileArg(b.fmt("{s}_abi.zig", .{route}));
            const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });
            const program = b.createModule(.{ .root_source_file = source, .target = target, .optimize = optimize, .imports = &.{.{ .name = "zxc_abi", .module = abi }} });
            const tests = b.createModule(.{ .root_source_file = b.path(directory ++ "/root.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "program", .module = program }} });
            const options = b.addOptions();

            options.addOption([]const u8, "mode", mode);
            tests.addOptions("options", options);
            tests.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });

            const run = b.addRunArtifact(b.addTest(.{ .name = b.fmt("reverse-ownership-{s}-{s}", .{ mode, route }), .root_module = tests }));

            step.dependOn(&run.step);

            if (std.mem.eql(u8, mode, "map_unique")) {
                const capacity = b.createModule(.{ .root_source_file = b.path(directory ++ "/capacity_test.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "program", .module = program }} });
                const run_capacity = b.addRunArtifact(b.addTest(.{ .name = b.fmt("reverse-capacity-{s}", .{route}), .root_module = capacity }));

                step.dependOn(&run_capacity.step);
            }
        }
    }

    return step;
}
