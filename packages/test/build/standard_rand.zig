const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-standard-rand", "Check std:rand Xoshiro256++, std:os CPU detection, and FMV dispatch");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-rand",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/rand/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{
                .{ .name = "compiler", .module = compiler.module("compiler") },
                .{ .name = "rx", .module = compiler.module("rx") },
                .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            },
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);
    const source = compile.addOutputFileArg("program.zig");
    const types = compile.addOutputFileArg("program_abi.zig");
    const rx_source = compile.addOutputFileArg("fmv_rx.zig");
    const rx_types = compile.addOutputFileArg("fmv_rx_abi.zig");
    const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });
    const std_dep = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });

    const standard = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zxc_abi", .module = abi }},
    });

    standard.addImport("sha256_backend", std_dep.module("sha256_backend"));
    standard.addImport("bytes_backend", std_dep.module("bytes_backend"));

    const program = b.createModule(.{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "zxc_abi", .module = abi }, .{ .name = "zxc_standard", .module = standard } },
    });

    const rx_abi = b.createModule(.{ .root_source_file = rx_types, .target = target, .optimize = optimize });

    const rx_standard = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zxc_abi", .module = rx_abi }},
    });

    rx_standard.addImport("sha256_backend", std_dep.module("sha256_backend"));
    rx_standard.addImport("bytes_backend", std_dep.module("bytes_backend"));

    const fmv_rx = b.createModule(.{
        .root_source_file = rx_source,
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "zxc_abi", .module = rx_abi }, .{ .name = "zxc_standard", .module = rx_standard } },
    });

    const tests = b.addTest(.{
        .name = "standard-rand",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/rand/execution_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "program", .module = program },
                .{ .name = "standard", .module = standard },
            },
        }),
    });

    tests.root_module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    tests.root_module.addAnonymousImport("reference", .{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/prng.zig"),
        .target = target,
        .optimize = optimize,
    });

    tests.root_module.addAnonymousImport("program_source", .{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
    });

    const run_tests = b.addRunArtifact(tests);

    run_tests.setCwd(b.path("."));

    run_tests.has_side_effects = true;

    step.dependOn(&run_tests.step);

    const rx_tests = b.addTest(.{
        .name = "standard-rand-rx",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/rand/rx_execution_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "fmv_rx", .module = fmv_rx },
                .{ .name = "rx_standard", .module = rx_standard },
            },
        }),
    });

    rx_tests.root_module.addAnonymousImport("reference", .{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/prng.zig"),
        .target = target,
        .optimize = optimize,
    });

    rx_tests.root_module.addAnonymousImport("fmv_rx_source", .{
        .root_source_file = rx_source,
        .target = target,
        .optimize = optimize,
    });

    const run_rx_tests = b.addRunArtifact(rx_tests);

    run_rx_tests.setCwd(b.path("."));

    run_rx_tests.has_side_effects = true;

    step.dependOn(&run_rx_tests.step);

    const app = b.step("test-standard-rand-app", "Build and execute std:rand and RX FMV dispatch through an RX application");
    const build_app = @import("zxc.zig").run(b, cli);

    build_app.addArg("build");
    build_app.addFileArg(b.path("tests/standard/rand/app_e2e/main.rx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/fmv.rx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/tier.zx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/run.zx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/kernel_scalar.zx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/kernel_neon.zx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/kernel_neon_aes.zx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/kernel_sse42.zx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/kernel_avx2.zx"));
    build_app.addFileInput(b.path("tests/standard/rand/app_e2e/kernel_avx512.zx"));
    build_app.addArgs(&.{ "--mode", "app", "--optimize", "safe", "--result", "json", "--out" });

    const exe = build_app.addOutputFileArg("rand-app");

    for ([_][]const u8{ "0", "42", "16045690984503098046" }) |input| {
        const run = std.Build.Step.Run.create(b, "check std:rand application output");

        run.addFileArg(exe);
        run.addArg(input);
        run.expectStdOutEqual("true\n");
        app.dependOn(&run.step);
    }

    step.dependOn(app);

    return step;
}
