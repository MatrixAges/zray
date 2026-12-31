const std = @import("std");

pub fn create(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    strip: ?bool,
    unwind_tables: ?std.builtin.UnwindTables,
    omit_fp: ?bool,
) *std.Build.Step.Compile {
    const standard = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });
    const core = b.dependency("core", .{ .target = target, .optimize = optimize });

    const memory_rt = b.createModule(.{
        .root_source_file = core.path("src/memory/column_transfer_rt.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
    });

    const rt_mod = b.createModule(.{
        .root_source_file = standard.path("src/rt_base.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
        .imports = &.{
            .{ .name = "sha256_backend", .module = standard.module("sha256_backend") },
            .{ .name = "bytes_backend", .module = standard.module("bytes_backend") },
            .{ .name = "memory_rt", .module = memory_rt },
        },
    });

    const lib = b.addLibrary(.{ .name = "zxc_rt_base", .linkage = .static, .root_module = rt_mod });

    if (strip orelse false) {
        lib.link_function_sections = true;
        lib.link_data_sections = true;
    }

    return lib;
}
