const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, url_zx: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-url-parser", "Validate complete pinned WPT URL parsing and serialization corpus");

    for (0..9) |group| {
        step.dependOn(consolidate.addTestRun(b, b.fmt("url-parser-group-{d}", .{group}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/standard/resources/url/parser/group_{d}_test.zig", .{group})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "implementation", .module = url_zx }},
        })));
    }

    return step;
}
