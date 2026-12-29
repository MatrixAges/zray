const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, paths: []const []const u8) *std.Build.Step {
    const step = b.step("test-frontend", "Verify conformance diagnostic phases and positions");
    const filter = b.option([]const u8, "frontend-filter", "Run frontend cases whose names contain this text");

    const boolean_assignment_check = consolidate.addBatchCheck(
        b,
        "boolean_assignment_frontend_check.ok",
        &.{"src/generate_boolean_assignment.ts"},
        &.{},
    );

    step.dependOn(&boolean_assignment_check.step);

    const support = b.createModule(.{
        .root_source_file = b.path("tests/support/frontend.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    });

    const generate = b.addSystemCommand(&.{"node"});

    generate.addFileArg(b.path("src/emit_frontend_tests.ts"));
    generate.addFileInput(b.path("src/zig_string.ts"));
    generate.addFileInput(b.path("src/shared/json.ts"));

    for (paths) |path| {
        generate.addFileArg(b.path(b.fmt("tests/{s}.jsonl", .{path})));
    }

    const source = generate.addOutputFileArg("cases.zig");

    const tests = b.addTest(.{
        .name = "conformance-frontend",
        .filters = if (filter) |name| &.{name} else &.{},
        .root_module = b.createModule(.{
            .root_source_file = source,
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "support", .module = support }},
        }),
    });

    const run = b.addRunArtifact(tests);

    step.dependOn(&run.step);

    return step;
}
