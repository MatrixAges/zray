const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    _ = b.option(bool, "standalone", "Keep the initial native IR layout in a separate module instance");

    const standard = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });
    const simd = b.dependency("zxc_simd", .{ .target = target, .optimize = optimize }).module("simd");

    const column_transfer_impl = b.createModule(.{
        .root_source_file = b.path("src/memory/column_transfer.zig"),
        .target = target,
        .optimize = optimize,
    });

    const memory = b.addModule("memory", .{
        .root_source_file = b.path("src/memory/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "column_transfer_impl", .module = column_transfer_impl }},
    });

    _ = b.addModule("core", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "sha256_backend", .module = standard.module("sha256_backend") },
            .{ .name = "bytes_backend", .module = standard.module("bytes_backend") },
            .{ .name = "simd", .module = simd },
            .{ .name = "memory", .module = memory },
            .{ .name = "ir_abi", .module = b.addOptions().createModule() },
        },
    });
}
