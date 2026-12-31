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
    const step = b.step("test-standard-regex", "Check std:regex single/set/streaming/anti-ReDoS parity, RX pipeline, and E2E app");
    const bench_step = b.step("bench-st11-regex", "Build isolated std:regex vs zsimd.regex benchmark binary");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-regex",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/regex/compile.zig"),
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
    const rx_source = compile.addOutputFileArg("regex_rx.zig");
    const rx_types = compile.addOutputFileArg("regex_rx_abi.zig");
    const bench_source = compile.addOutputFileArg("bench_entry.zig");
    const bench_types = compile.addOutputFileArg("bench_entry_abi.zig");
    const std_dep = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });
    const program = createGeneratedProgramModule(b, std_dep, source, types, target, optimize);
    const regex_rx = createGeneratedProgramModule(b, std_dep, rx_source, rx_types, target, optimize);
    const bench_opt: std.builtin.OptimizeMode = .fast;

    const is_native = target.result.cpu.arch == @import("builtin").cpu.arch and
        target.result.os.tag == @import("builtin").os.tag;

    const bench_target = if (is_native) b.resolveTargetQuery(.{ .cpu_model = .native }) else target;
    const bench_std_dep = b.dependency("zxc_std", .{ .target = bench_target, .optimize = bench_opt });
    const bench_entry = createGeneratedProgramModule(b, bench_std_dep, bench_source, bench_types, bench_target, bench_opt);

    const bench_zsimd_mod = b.createModule(.{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/root.zig"),
        .target = bench_target,
        .optimize = bench_opt,
    });

    const tests = b.addTest(.{
        .name = "standard-regex",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/regex/execution_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "program", .module = program },
            },
        }),
    });

    tests.root_module.addAnonymousImport("zsimd", .{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    tests.root_module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    const run_tests = b.addRunArtifact(tests);

    run_tests.setCwd(b.path("."));

    run_tests.has_side_effects = true;

    step.dependOn(&run_tests.step);

    const rx_tests = b.addTest(.{
        .name = "standard-regex-rx",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/regex/rx_execution_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "pipeline_rx", .module = regex_rx },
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

    const app = b.step("test-standard-regex-app", "Build and execute std:regex single/Teddy8/streaming/anti-ReDoS pipeline through an RX application");
    const build_app = @import("zxc.zig").run(b, cli);

    build_app.addArg("build");
    build_app.addFileArg(b.path("tests/standard/regex/app_e2e/main.rx"));
    build_app.addFileInput(b.path("tests/standard/regex/app_e2e/scan_step.zx"));
    build_app.addFileInput(b.path("tests/standard/regex/app_e2e/verify_step.zx"));
    build_app.addArgs(&.{ "--mode", "app", "--optimize", "safe", "--result", "json", "--out" });

    const exe = build_app.addOutputFileArg("regex-app");

    for ([_][]const u8{
        "\"single\"",
        "\"set\"",
        "\"redos\"",
        "\"all\"",
    }) |input| {
        const run = std.Build.Step.Run.create(b, "check std:regex application output");

        run.addFileArg(exe);
        run.addArg(input);
        run.expectStdOutEqual("true\n");
        app.dependOn(&run.step);
    }

    step.dependOn(app);

    const bench_exe = b.addExecutable(.{
        .name = "bench-st11-regex",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/regex/bench.zig"),
            .target = bench_target,
            .optimize = bench_opt,
            .imports = &.{
                .{ .name = "bench_entry", .module = bench_entry },
                .{ .name = "zsimd", .module = bench_zsimd_mod },
            },
        }),
    });

    const install_bench = b.addInstallArtifact(bench_exe, .{});

    bench_step.dependOn(&install_bench.step);

    return step;
}
