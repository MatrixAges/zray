const std = @import("std");
const consolidate = @import("consolidate.zig");
const source_inputs = @import("source_inputs.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const test_step = b.step("test-compaction-lexer", "Verify live ZX Lexer parity against zsimd reference");
    const bench_step = b.step("bench-st7-lexer-pilot", "Compare live ZX Lexer and zsimd compaction lexer throughput");
    const frontend = compiler.module("frontend");
    const zx_mod = frontend.import_table.get("zx").?;
    const generated = frontend.import_table.get("generated_parser").?;
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const zsimd_mod = b.createModule(.{
        .root_source_file = b.path("../../skills/simd-toolchain-benchmark/zsimd/src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const parity_mod = b.createModule(.{
        .root_source_file = b.path("tests/lexer/parity_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zx", .module = zx_mod },
            .{ .name = "generated", .module = generated },
            .{ .name = "zsimd", .module = zsimd_mod },
        },
    });

    if (generated_objects) |objects| parity_mod.addImport("zxc_generated_objects", objects);

    const parity_test = consolidate.addTestExecutable(b, "compaction-lexer-parity", optimize, parity_mod);
    const run_parity = b.addRunArtifact(parity_test);

    run_parity.setCwd(b.path("."));
    test_step.dependOn(&run_parity.step);

    const prepare = b.addSystemCommand(&.{"node"});

    prepare.addFileArg(b.path("tests/lexer/lexer_manifest.ts"));
    prepare.addFileArg(compiler.namedLazyPath("generation_manifest"));

    const manifest = prepare.addOutputFileArg("lexer_bench.pkg.yaml");
    const generate = std.Build.Step.Run.create(b, "generate-lexer-bench");

    generate.setCwd(compiler.path("src"));
    generate.addFileArg(compiler.namedLazyPath("source_generator"));
    generate.addArg("--manifest");
    generate.addFileArg(manifest);

    const output = generate.addOutputDirectoryArg("lexer_bench");

    _ = generate.addOutputDirectoryArg("cache");

    generate.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");
    generate.addFileInput(compiler.namedLazyPath("memory_interface"));
    generate.addFileInput(compiler.namedLazyPath("memory_columns_interface"));
    generate.addFileInput(b.path("../core/src/const.zx"));
    generate.addFileInput(b.path("../core/src/ascii/const.zx"));
    source_inputs.add(b, generate, compiler, "src/zx/frontend/lexer") catch @panic("unable to track lexer bench sources");

    const bench_abi = b.createModule(.{
        .root_source_file = output.path(b, "types.zig"),
        .target = target,
        .optimize = optimize,
    });

    const zxc_std_dep = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });

    const bench_standard = b.createModule(.{
        .root_source_file = zxc_std_dep.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = bench_abi },
            .{ .name = "sha256_backend", .module = zxc_std_dep.module("sha256_backend") },
            .{ .name = "bytes_backend", .module = zxc_std_dep.module("bytes_backend") },
        },
    });

    const bench_memory = b.createModule(.{
        .root_source_file = b.path("../core/src/memory/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    bench_memory.addAnonymousImport("column_transfer_impl", .{
        .root_source_file = b.path("../core/src/memory/column_transfer.zig"),
        .target = target,
        .optimize = optimize,
    });

    const bench_generated = b.createModule(.{
        .root_source_file = output.path(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = bench_abi },
            .{ .name = "zxc_standard", .module = bench_standard },
            .{ .name = "memory", .module = bench_memory },
            .{ .name = "memory/columns", .module = bench_memory },
        },
    });

    const bench_mod = b.createModule(.{
        .root_source_file = b.path("tests/lexer/bench.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "lexer_bench", .module = bench_generated },
            .{ .name = "zsimd", .module = zsimd_mod },
        },
    });

    const bench_exe = b.addExecutable(.{
        .name = "bench-st7-lexer-pilot",
        .root_module = bench_mod,
    });

    const install_bench = b.addInstallArtifact(bench_exe, .{});

    bench_step.dependOn(&install_bench.step);

    return test_step;
}
