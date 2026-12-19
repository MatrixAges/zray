const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const oracle_dir = b.option([]const u8, "oracle-dir", "Path to C++ batch1 oracle directory") orelse "";
    const examples_dir = b.option([]const u8, "examples-dir", "Path to jsonexamples corpus directory") orelse "";
    const zx_corpus_dir = b.option([]const u8, "zx-corpus-dir", "Path to repository ZX source directory for lexer differential tests") orelse "";
    const opts = b.addOptions();

    opts.addOption([]const u8, "oracle_dir", oracle_dir);
    opts.addOption([]const u8, "examples_dir", examples_dir);
    opts.addOption([]const u8, "zx_corpus_dir", zx_corpus_dir);

    const bench_config_mod = opts.createModule();

    const zsimd_mod = b.addModule("zsimd", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests_step = b.step("test", "Run Batch 1 SIMD unit and oracle conformance tests");

    for ([_][]const u8{
        "tests/utf_test.zig",
        "tests/encoding_test.zig",
        "tests/bytes_test.zig",
        "tests/mem_test.zig",
        "tests/hash_keywords_test.zig",
        "tests/float_dragonbox_test.zig",
        "tests/prng_cpu_test.zig",
        "tests/lexer_test.zig",
        "tests/csv_test.zig",
        "tests/roaring_test.zig",
        "tests/deflate_test.zig",
        "tests/regex_test.zig",
    }) |test_path| {
        const unit = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(test_path),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "zsimd", .module = zsimd_mod },
                    .{ .name = "bench_config", .module = bench_config_mod },
                },
            }),
        });

        tests_step.dependOn(&b.addRunArtifact(unit).step);
    }

    const bench_exe = b.addExecutable(.{
        .name = "zsimd_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zsimd", .module = zsimd_mod },
                .{ .name = "bench_config", .module = bench_config_mod },
            },
        }),
    });

    b.installArtifact(bench_exe);

    const run_bench = b.addRunArtifact(bench_exe);

    b.step("bench", "Run Batch 1 SIMD benchmarks").dependOn(&run_bench.step);
}
