const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-type-query", "Validate generated type query propagation prefixes and allocation ownership");
    const frontend = compiler.module("frontend");
    const zx = frontend.import_table.get("zx").?;

    const query = b.createModule(.{
        .root_source_file = b.path("build/query_facade_adapter.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zx", .module = zx },
            .{ .name = "facade", .module = frontend.import_table.get("generated_frontend_modules_facade").? },
        },
    });

    for ([_][]const u8{ "propagation", "prefix", "growth", "resources" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("type-query-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/ir/types/query/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "frontend", .module = frontend },
                .{ .name = "query", .module = query },
                .{ .name = "zx", .module = zx },
            },
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
