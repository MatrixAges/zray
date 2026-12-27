const std = @import("std");

const GeneratedBundle = struct {
    abi: *std.Build.Module,
    program: *std.Build.Module,
};

fn createGeneratedProgramModule(
    b: *std.Build,
    std_dep: *std.Build.Dependency,
    source: std.Build.LazyPath,
    types: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) GeneratedBundle {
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

    const program = b.createModule(.{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = standard },
        },
    });

    return .{
        .abi = abi,
        .program = program,
    };
}

pub fn add(
    b: *std.Build,
    compiler: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step {
    const step = b.step("test-genz-mem-lowering", "Check genz zx.mem tiered SIMD lowering, codegen, correctness, and OOM cleanup");
    const bench_step = b.step("bench-st12-mem", "Build isolated zx.mem vs zsimd.mem benchmark binary");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-genz-mem-lowering",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/midend/mem_lowering/compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{
                .{ .name = "compiler", .module = compiler.module("compiler") },
            },
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);
    const source = compile.addOutputFileArg("program.zig");
    const types = compile.addOutputFileArg("program_abi.zig");
    const bench_source = compile.addOutputFileArg("bench_entry.zig");
    const bench_types = compile.addOutputFileArg("bench_entry_abi.zig");
    const std_dep = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });
    const prog_bundle = createGeneratedProgramModule(b, std_dep, source, types, target, optimize);
    const bench_opt: std.builtin.OptimizeMode = .fast;

    const is_native = target.result.cpu.arch == @import("builtin").cpu.arch and
        target.result.os.tag == @import("builtin").os.tag;

    const bench_target = if (is_native) b.resolveTargetQuery(.{ .cpu_model = .native }) else target;
    const bench_std_dep = b.dependency("zxc_std", .{ .target = bench_target, .optimize = bench_opt });
    const bench_bundle = createGeneratedProgramModule(b, bench_std_dep, bench_source, bench_types, bench_target, bench_opt);

    const bench_zsimd_mod = b.createModule(.{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/root.zig"),
        .target = bench_target,
        .optimize = bench_opt,
    });

    const tests = b.addTest(.{
        .name = "genz-mem-lowering",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/midend/mem_lowering/execution_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "program", .module = prog_bundle.program },
                .{ .name = "program_abi", .module = prog_bundle.abi },
            },
        }),
    });

    tests.root_module.addAnonymousImport("allocation_testing", .{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });

    tests.root_module.addAnonymousImport("generated_program_src", .{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
    });

    tests.root_module.addAnonymousImport("generated_program_abi", .{
        .root_source_file = types,
        .target = target,
        .optimize = optimize,
    });

    const run_tests = b.addRunArtifact(tests);

    run_tests.setCwd(b.path("."));

    run_tests.has_side_effects = true;

    step.dependOn(&run_tests.step);

    const bench_exe = b.addExecutable(.{
        .name = "bench-st12-mem",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/midend/mem_lowering/bench_main.zig"),
            .target = bench_target,
            .optimize = bench_opt,
            .imports = &.{
                .{ .name = "bench_entry", .module = bench_bundle.program },
                .{ .name = "program_abi", .module = bench_bundle.abi },
                .{ .name = "zsimd", .module = bench_zsimd_mod },
            },
        }),
    });

    const install_bench = b.addInstallArtifact(bench_exe, .{});

    bench_step.dependOn(&install_bench.step);

    return step;
}
