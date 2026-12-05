const std = @import("std");
const Suite = @import("catalog.zig").RuntimeSuite;
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, suites: []const Suite) *std.Build.Step {
    const step = b.step("test-map-traces", "Execute map callback ordering and single visits through source and compiled consumers");

    const check = consolidate.addBatchCheck(
        b,
        "map_traces_check.ok",
        &.{"src/generate_map_trace.ts"},
        &.{ "src/models/map_trace.ts", "src/data/map_trace.jsonl", "tests/built_ins/list/callbacks/map/trace/cursor.jsonl", "tests/built_ins/list/callbacks/map/trace/violations.jsonl", "upstream/reviews/built_ins/array/map_trace.jsonl" },
    );

    step.dependOn(&check.step);

    const module = b.createModule(.{
        .root_source_file = b.path("tests/collections/predicates/compile.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    });

    module.addAnonymousImport("library_output", .{ .root_source_file = b.path("tests/library/runtime/save.zig"), .target = target, .optimize = optimize });

    const tool = b.addExecutable(.{ .name = "compile-map-traces", .root_module = module });

    for (suites) |suite| {
        if (suite.kind != .map_trace) continue;

        const mode = std.fs.path.basename(suite.path);
        const emit = b.addSystemCommand(&.{"node"});

        emit.addFileArg(b.path("src/emit_map_tests.ts"));
        emit.addFileInput(b.path("src/models/map_trace.ts"));
        emit.addFileInput(b.path("src/shared/json.ts"));
        emit.addFileInput(b.path("src/shared/zig_literal.ts"));
        emit.addFileInput(b.path("src/zig_string.ts"));
        emit.addFileArg(b.path(b.fmt("tests/{s}.jsonl", .{suite.path})));
        emit.addFileArg(b.path("tests/collections/map_trace/check.zig"));

        const tests = emit.addOutputFileArg("cases.zig");

        for ([_][]const u8{ "source", "library" }) |route| {
            const compile = b.addRunArtifact(tool);

            compile.addFileArg(b.path(b.fmt("tests/{s}.zx", .{suite.path})));
            compile.addFileArg(b.path("tests/collections/callback_arguments/fixtures/host.d.zx"));
            compile.addArg(route);

            const directory = compile.addOutputDirectoryArg(b.fmt("{s}-{s}", .{ mode, route }));
            const run = b.addSystemCommand(&.{"node"});

            run.addFileArg(b.path("tests/collections/callback_arguments/run_test.ts"));
            run.addArg(b.graph.zig_exe);
            run.addDirectoryArg(directory);
            run.addFileArg(tests);
            run.addArg(@tagName(optimize));
            run.addFileArg(b.path("tests/collections/map_trace/host.zig"));
            run.addFileArg(b.path("tests/collections/context_effects/oracle.zig"));
            run.addArg("map");
            step.dependOn(&run.step);
        }
    }

    return step;
}
