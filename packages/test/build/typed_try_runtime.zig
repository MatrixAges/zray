const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-typed-try-runtime", "Execute typed captures with statically linked native modules");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{ .name = "compile-typed-try-runtime", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/language/expressions/typed_try/runtime/compile.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    }) });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    for ([_][]const u8{ "scalar", "optional", "void", "infallible", "empty", "before", "after", "nested", "index", "compound", "propagate_value", "propagate_helper", "propagate_statement", "propagate_whitespace" }) |name| {
        const compile = b.addRunArtifact(tool);

        compile.addFileArg(b.path(b.fmt("tests/language/expressions/typed_try/runtime/{s}/main.zx", .{name})));

        const source = compile.addOutputFileArg("program.zig");
        const types = compile.addOutputFileArg("abi.zig");

        if (std.mem.eql(u8, name, "propagate_helper")) {
            compile.addFileArg(b.path("tests/language/expressions/typed_try/runtime/propagate_helper/helper.zx"));
        }

        const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });
        const host = b.createModule(.{ .root_source_file = b.path("tests/language/expressions/typed_try/runtime/native/host.zig"), .target = target, .optimize = optimize });

        const program = b.createModule(.{
            .root_source_file = source,
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "zxc_abi", .module = abi }, .{ .name = "host", .module = host } },
        });

        const check = b.createModule(.{
            .root_source_file = b.path("tests/language/expressions/typed_try/runtime/check.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "program", .module = program }, .{ .name = "host", .module = host } },
        });

        const tests = b.addTest(.{ .name = b.fmt("typed-try-{s}", .{name}), .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/language/expressions/typed_try/runtime/{s}/execution_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "program", .module = program }, .{ .name = "host", .module = host }, .{ .name = "capture_check", .module = check } },
        }) });

        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
