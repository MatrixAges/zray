const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-loop-policy", "Reject retired iteration APIs while preserving loop imports and independent void calls");

    for ([_][]const u8{ "analysis", "standalone" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("loop-policy-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/language/expressions/loop_policy/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/language/expressions/loop_policy/cli_test.ts"));
    run.addFileArg(cli.namedLazyPath("zxc"));
    run.addArg(@tagName(optimize));
    step.dependOn(&run.step);

    return step;
}
