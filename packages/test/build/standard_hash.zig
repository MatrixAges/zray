const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-standard-hash", "Check std:hash rapidhash conformance and application execution");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-hash",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/hash/compile.zig"),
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

    const tests = consolidate.addTestExecutable(b, "standard-hash", optimize, b.createModule(.{
        .root_source_file = b.path("tests/standard/hash/execution_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "program", .module = program }},
    }));

    tests.root_module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    const run_tests = b.addRunArtifact(tests);

    run_tests.setCwd(b.path("."));

    run_tests.has_side_effects = true;

    step.dependOn(&run_tests.step);

    const app = b.step("test-standard-hash-app", "Build and execute std:hash through an RX application");
    const build_app = @import("zxc.zig").run(b, cli);

    build_app.addArg("build");
    build_app.addFileArg(b.path("tests/standard/hash/app_e2e/main.rx"));
    build_app.addFileInput(b.path("tests/standard/hash/app_e2e/run.zx"));
    build_app.addArgs(&.{ "--mode", "app", "--optimize", "safe", "--result", "json", "--out" });

    const exe = build_app.addOutputFileArg("hash-app");

    const long_input = "\"" ++
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" ++
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" ++
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" ++
        "0123456789abcdef" ++
        "\"";

    for ([_][]const u8{ "\"\"", "\"hello rapidhash\"", long_input }) |input| {
        const run = std.Build.Step.Run.create(b, "check std:hash application output");

        run.addFileArg(exe);
        run.addArg(input);
        run.expectStdOutEqual("true\n");
        app.dependOn(&run.step);
    }

    step.dependOn(app);

    return step;
}
