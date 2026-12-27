const std = @import("std");

fn createGeneratedProgramModule(
    b: *std.Build,
    std_dep: *std.Build.Dependency,
    source: std.Build.LazyPath,
    types: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Module {
    const abi = b.createModule(.{
        .root_source_file = types,
        .target = target,
        .optimize = optimize,
    });

    const standard = b.createModule(.{
        .root_source_file = std_dep.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zxc_abi", .module = abi }},
    });

    standard.addImport("sha256_backend", std_dep.module("sha256_backend"));
    standard.addImport("bytes_backend", std_dep.module("bytes_backend"));

    return b.createModule(.{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = standard },
        },
    });
}

pub fn add(
    b: *std.Build,
    compiler: *std.Build.Dependency,
    cli: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step {
    const step = b.step("test-standard-bitset", "Check std:bitset RoaringBitmap parity, RX liveness/interference pipeline, and E2E app");
    const bench_step = b.step("bench-st9-roaring", "Build isolated std:bitset vs zsimd.roaring vs packages/simd benchmark binary");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-bitset",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/bitset/compile.zig"),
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
    const rx_source = compile.addOutputFileArg("bitset_rx.zig");
    const rx_types = compile.addOutputFileArg("bitset_rx_abi.zig");
    const bench_source = compile.addOutputFileArg("bench_entry.zig");
    const bench_types = compile.addOutputFileArg("bench_entry_abi.zig");
    const std_dep = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });
    const program = createGeneratedProgramModule(b, std_dep, source, types, target, optimize);
    const bitset_rx = createGeneratedProgramModule(b, std_dep, rx_source, rx_types, target, optimize);
    const bench_opt: std.builtin.OptimizeMode = .fast;
    const bench_target = b.resolveTargetQuery(.{ .cpu_model = .native });
    const bench_std_dep = b.dependency("zxc_std", .{ .target = bench_target, .optimize = bench_opt });
    const bench_entry = createGeneratedProgramModule(b, bench_std_dep, bench_source, bench_types, bench_target, bench_opt);

    const bench_zsimd_mod = b.createModule(.{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/root.zig"),
        .target = bench_target,
        .optimize = bench_opt,
    });

    const bench_simd_mod = b.createModule(.{
        .root_source_file = b.path("../simd/src/root.zig"),
        .target = bench_target,
        .optimize = bench_opt,
    });

    const test_opt: std.builtin.OptimizeMode = if (optimize == .debug) .safe else optimize;
    const test_std_dep = if (test_opt == optimize) std_dep else b.dependency("zxc_std", .{ .target = target, .optimize = test_opt });
    const test_program = if (test_opt == optimize) program else createGeneratedProgramModule(b, test_std_dep, source, types, target, test_opt);

    const tests = b.addTest(.{
        .name = "standard-bitset",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/bitset/execution_test.zig"),
            .target = target,
            .optimize = test_opt,
            .imports = &.{
                .{ .name = "program", .module = test_program },
            },
        }),
    });

    tests.root_module.addAnonymousImport("zsimd", .{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/root.zig"),
        .target = target,
        .optimize = test_opt,
    });

    tests.root_module.addAnonymousImport("simd", .{
        .root_source_file = b.path("../simd/src/root.zig"),
        .target = target,
        .optimize = test_opt,
    });

    tests.root_module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = test_opt,
    });

    const run_tests = b.addRunArtifact(tests);

    run_tests.setCwd(b.path("."));

    run_tests.has_side_effects = true;

    step.dependOn(&run_tests.step);

    const rx_tests = b.addTest(.{
        .name = "standard-bitset-rx",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/bitset/rx_execution_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "bitset_rx", .module = bitset_rx },
            },
        }),
    });

    rx_tests.root_module.addAnonymousImport("zsimd", .{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    rx_tests.root_module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    const run_rx_tests = b.addRunArtifact(rx_tests);

    run_rx_tests.setCwd(b.path("."));

    run_rx_tests.has_side_effects = true;

    step.dependOn(&run_rx_tests.step);

    const app = b.step("test-standard-bitset-app", "Build and execute std:bitset liveness pipeline through an RX application");
    const build_app = @import("zxc.zig").run(b, cli);

    build_app.addArg("build");
    build_app.addFileArg(b.path("tests/standard/bitset/app_e2e/main.rx"));
    build_app.addFileInput(b.path("tests/standard/bitset/app_e2e/build_cfg.zx"));
    build_app.addFileInput(b.path("tests/standard/bitset/app_e2e/liveness.zx"));
    build_app.addFileInput(b.path("tests/standard/bitset/app_e2e/verify.zx"));
    build_app.addArgs(&.{ "--mode", "app", "--optimize", "safe", "--result", "json", "--out" });

    const exe = build_app.addOutputFileArg("bitset-app");

    for ([_][]const u8{
        "\"dense\"",
        "\"runs\"",
    }) |input| {
        const run = std.Build.Step.Run.create(b, "check std:bitset application output");

        run.addFileArg(exe);
        run.addArg(input);
        run.expectStdOutEqual("true\n");
        app.dependOn(&run.step);
    }

    step.dependOn(app);

    const bench_exe = b.addExecutable(.{
        .name = "bench-st9-roaring",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/bitset/bench.zig"),
            .target = bench_target,
            .optimize = bench_opt,
            .imports = &.{
                .{ .name = "bench_entry", .module = bench_entry },
                .{ .name = "zsimd", .module = bench_zsimd_mod },
                .{ .name = "simd", .module = bench_simd_mod },
            },
        }),
    });

    const install_bench = b.addInstallArtifact(bench_exe, .{});

    bench_step.dependOn(&install_bench.step);

    return step;
}
