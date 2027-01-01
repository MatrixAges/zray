const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-native-runtime", "Execute original relinked and decoded native ABI bundles");

    const tool = b.addExecutable(.{
        .name = "compile-native-runtime",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/incremental/native_runtime/compile.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    for ([_][]const u8{ "basic", "mixed", "loops" }) |fixture| {
        const compile = b.addRunArtifact(tool);
        const prefix = if (std.mem.eql(u8, fixture, "basic")) "" else b.fmt("{s}/", .{fixture});

        compile.addArg(fixture);

        for ([_][]const u8{ "original", "linked", "cached" }) |name| {
            const source = compile.addOutputFileArg(b.fmt("{s}.zig", .{name}));
            const types = compile.addOutputFileArg(b.fmt("{s}_abi.zig", .{name}));
            const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

            const host = b.createModule(.{
                .root_source_file = b.path(b.fmt("tests/incremental/native_runtime/{s}choice.zig", .{prefix})),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "zxc_abi", .module = abi }},
            });

            const program = b.createModule(.{
                .root_source_file = source,
                .target = target,
                .optimize = optimize,
                .imports = &.{ .{ .name = "zxc_abi", .module = abi }, .{ .name = "choice", .module = host } },
            });

            const tests = consolidate.addTestExecutable(b, b.fmt("native-{s}-{s}", .{ fixture, name }), optimize, b.createModule(.{
                .root_source_file = b.path(b.fmt("tests/incremental/native_runtime/{s}runtime_test.zig", .{prefix})),
                .target = target,
                .optimize = optimize,
                .imports = &.{ .{ .name = "program", .module = program }, .{ .name = "host", .module = host } },
            }));

            if (!std.mem.eql(u8, fixture, "basic")) tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });

            step.dependOn(&b.addRunArtifact(tests).step);
        }
    }

    return step;
}
