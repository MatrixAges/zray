const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-standard-bytes-scan", "Check byte scanning, ASCII conversion and source locations");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-bytes-scan",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/bytes_scan/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);
    const source = compile.addOutputFileArg("program.zig");
    const types = compile.addOutputFileArg("program_abi.zig");
    const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

    const standard = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zxc_abi", .module = abi }},
    });

    standard.addImport("sha256_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("sha256_backend"));
    standard.addImport("bytes_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("bytes_backend"));

    const program = b.createModule(.{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "zxc_abi", .module = abi }, .{ .name = "zxc_standard", .module = standard } },
    });

    const tests = b.addTest(.{
        .name = "standard-bytes-scan",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/bytes_scan/execution_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "program", .module = program }},
        }),
    });

    tests.root_module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    step.dependOn(&b.addRunArtifact(tests).step);

    const memory = b.createModule(.{
        .root_source_file = b.path("../core/src/memory/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    memory.addAnonymousImport("column_transfer_impl", .{
        .root_source_file = b.path("../core/src/memory/column_transfer.zig"),
        .target = target,
        .optimize = optimize,
    });

    const core_source = b.createModule(.{
        .root_source_file = b.path("../core/src/source.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "memory", .module = memory }},
    });

    const bytes_zx = @import("bytes_zx_impl.zig").create(b, compiler, target, optimize);

    const native = b.addTest(.{
        .name = "native-bytes-scan",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/bytes_scan/native_bytes_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "bytes_zx", .module = bytes_zx },
                .{ .name = "core_source", .module = core_source },
            },
        }),
    });

    step.dependOn(&b.addRunArtifact(native).step);

    const app = b.step("test-standard-bytes-scan-app", "Build and execute std:bytes/scan through an RX application");
    const build_app = @import("zxc.zig").run(b, cli);

    build_app.addArg("build");
    build_app.addFileArg(b.path("tests/standard/bytes_scan/app_e2e/main.rx"));
    build_app.addFileInput(b.path("tests/standard/bytes_scan/app_e2e/run.zx"));
    build_app.addArgs(&.{ "--mode", "app", "--optimize", "safe", "--result", "json", "--out" });

    const exe = build_app.addOutputFileArg("bytes-scan-app");

    for ([_][]const u8{ "\"\"", "\"AaZz\"", "\"编译\\nTest🚀\"", "\"" ++ "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\\nend" ++ "\"" }) |input| {
        const run = std.Build.Step.Run.create(b, "check std:bytes/scan application output");

        run.addFileArg(exe);
        run.addArg(input);
        run.expectStdOutEqual("true\n");
        app.dependOn(&run.step);
    }

    step.dependOn(app);

    return step;
}
