const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-type-resolution", "Validate generated type resolution depth state and source views");
    const frontend = compiler.module("frontend");

    for ([_][]const u8{ "initialization", "names", "nodes", "ordering", "views", "resources" }) |name| {
        step.dependOn(consolidate.addTestRun(b, b.fmt("type-resolution-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/language/types/resolution/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "frontend", .module = frontend },
                .{ .name = "compiler", .module = compiler.module("compiler") },
                .{ .name = "zx", .module = frontend.import_table.get("zx").? },
            },
        })));
    }

    return step;
}
