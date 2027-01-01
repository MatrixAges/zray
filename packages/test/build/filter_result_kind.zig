const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-filter-result-kind", "Validate actual generated filter list results and upstream container observations");

    const tool = b.addExecutable(.{ .name = "compile-filter-result-kind", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/collections/filter_result_kind/compile.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    }) });

    const generate = b.addRunArtifact(tool);

    generate.addFileArg(b.path("tests/built_ins/list/callbacks/filter/constant_false/cases.zx"));

    const source = generate.addOutputFileArg("filter.zig");
    const program = b.createModule(.{ .root_source_file = source, .target = target, .optimize = optimize });

    step.dependOn(consolidate.addTestRun(b, "filter-result-kind", optimize, b.createModule(.{
        .root_source_file = b.path("tests/collections/filter_result_kind/result_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "program", .module = program }},
    })));

    return step;
}
