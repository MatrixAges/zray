const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const simd_mod = b.addModule("simd", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const imports = &[_]std.Build.Module.Import{
        .{ .name = "simd", .module = simd_mod },
    };

    const tests = b.step("test", "Run packages/simd unit tests");

    for ([_][]const u8{
        "tests/hash_map_test.zig",
        "tests/scanner_test.zig",
        "tests/bitset_test.zig",
        "tests/blake3_test.zig",
        "tests/hash_test.zig",
    }) |path| {
        const unit = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(path),
                .target = target,
                .optimize = optimize,
                .imports = imports,
            }),
        });

        tests.dependOn(&b.addRunArtifact(unit).step);
    }

    const bench = b.addExecutable(.{
        .name = "simd-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = imports,
        }),
    });

    b.step("bench", "Run packages/simd microbenchmarks").dependOn(&b.addRunArtifact(bench).step);
}
