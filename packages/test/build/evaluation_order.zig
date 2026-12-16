const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, logical_paths: []const []const u8) *std.Build.Step {
    const template_step = b.step("test-template-evaluation-order", "Observe template calls and early failures");
    const switch_step = b.step("test-switch-evaluation-order", "Observe switch subject and branch calls");
    const if_step = b.step("test-if-evaluation-order", "Observe if branches, early returns and unused binding initializers");
    const object_step = b.step("test-object-evaluation-order", "Observe object fields and spread evaluation order");
    const array_step = b.step("test-array-evaluation-order", "Observe array element calls and early failures");
    const step = b.step("test-evaluation-order", "Observe generated operand calls and early failure");

    const tool = b.addExecutable(.{
        .name = "compile-evaluation-order",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/runtime/evaluation_order/compile.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    const probe = b.createModule(.{
        .root_source_file = b.path("tests/runtime/evaluation_order/probe.zig"),
        .target = target,
        .optimize = optimize,
    });

    const paths = b.allocator.alloc([]const u8, logical_paths.len + 1) catch @panic("out of memory");

    paths[0] = "runtime/evaluation_order/program";

    @memcpy(paths[1..], logical_paths);

    var entries: std.ArrayList(consolidate.SuiteEntry) = .empty;

    entries.ensureTotalCapacity(b.allocator, paths.len) catch @panic("out of memory");

    for (paths, 0..) |path, index| {
        const logical = index != 0;
        const compile = b.addRunArtifact(tool);

        compile.addFileArg(b.path(b.fmt("tests/{s}.zx", .{path})));

        const generated = compile.addOutputFileArg("program.zig");
        const types = compile.addOutputFileArg("abi.zig");
        const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

        const program = b.createModule(.{
            .root_source_file = generated,
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "probe", .module = probe },
                .{ .name = "zxc_abi", .module = abi },
            },
        });

        var test_source = b.path("tests/runtime/evaluation_order/trace_test.zig");

        const suite_mod = if (logical) blk: {
            const emit = b.addSystemCommand(&.{"node"});

            emit.addFileArg(b.path("src/emit_logical_trace_tests.ts"));
            emit.addFileInput(b.path("src/shared/json.ts"));
            emit.addFileInput(b.path("src/shared/zig_literal.ts"));
            emit.addFileInput(b.path("src/zig_string.ts"));
            emit.addFileArg(b.path(b.fmt("tests/{s}.jsonl", .{path})));

            test_source = emit.addOutputFileArg("logical_test.zig");

            const check_copy = b.addWriteFiles();

            const check_src = check_copy.addCopyFile(
                b.path("tests/runtime/evaluation_order/logical_check.zig"),
                b.fmt("{d}/logical_check.zig", .{index}),
            );

            const trace_check = b.createModule(.{
                .root_source_file = check_src,
                .target = target,
                .optimize = optimize,
                .imports = &.{ .{ .name = "program", .module = program }, .{ .name = "probe", .module = probe } },
            });

            break :blk b.createModule(.{
                .root_source_file = test_source,
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "program", .module = program },
                    .{ .name = "probe", .module = probe },
                    .{ .name = "trace_check", .module = trace_check },
                },
            });
        } else b.createModule(.{
            .root_source_file = test_source,
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "program", .module = program }, .{ .name = "probe", .module = probe } },
        });

        entries.appendAssumeCapacity(.{ .name = path, .module = suite_mod });
    }

    const run = consolidate.addMultiTestRun(b, "evaluation-order-tests", optimize, entries.items);

    step.dependOn(run);
    template_step.dependOn(run);
    switch_step.dependOn(run);
    if_step.dependOn(run);
    object_step.dependOn(run);
    array_step.dependOn(run);

    return step;
}
