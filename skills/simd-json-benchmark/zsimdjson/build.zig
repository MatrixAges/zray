const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const data_dir = b.option([]const u8, "data-dir", "Path to simdjson-data directory") orelse "";
    const oracle_file = b.option([]const u8, "oracle-file", "Path to C++ simdjson oracle.txt") orelse "";
    const shuffled_file = b.option([]const u8, "shuffled-file", "Path to twitter_shuffled.json") orelse "";
    const opts = b.addOptions();

    opts.addOption([]const u8, "data_dir", data_dir);
    opts.addOption([]const u8, "oracle_file", oracle_file);
    opts.addOption([]const u8, "shuffled_file", shuffled_file);

    const bench_config_mod = opts.createModule();

    const zsimdjson_mod = b.addModule("zsimdjson", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests_step = b.step("test", "Run zsimdjson unit and conformance tests");

    for ([_][]const u8{
        "tests/simd_stage1_test.zig",
        "tests/conformance_test.zig",
        "tests/zimdjson_ported_test.zig",
        "tests/typed_test.zig",
        "tests/zray_compat_test.zig",
    }) |test_path| {
        const unit = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(test_path),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "zsimdjson", .module = zsimdjson_mod },
                    .{ .name = "bench_config", .module = bench_config_mod },
                },
            }),
        });

        tests_step.dependOn(&b.addRunArtifact(unit).step);
    }

    const bench_exe = b.addExecutable(.{
        .name = "zsimdjson_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zsimdjson", .module = zsimdjson_mod },
                .{ .name = "bench_config", .module = bench_config_mod },
            },
        }),
    });

    b.installArtifact(bench_exe);

    const run_bench = b.addRunArtifact(bench_exe);

    b.step("bench", "Run zsimdjson benchmarks").dependOn(&run_bench.step);
}
