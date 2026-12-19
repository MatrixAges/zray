const std = @import("std");

// CAP = 4 holds ReleaseSmall zxc-bootstrap <= 13.00 MB until per-partition ABI duplication shrinks.
fn defaultGeneratedPartitions(target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) u32 {
    if (!target.query.isNative()) return 0;
    if (optimize == .debug) return 64;

    if (optimize == .safe or optimize == .small) {
        const cpus: u32 = @intCast(std.Thread.getCpuCount() catch 4);

        return @min(@max(cpus, 4), 4);
    }

    return 0;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const stage0 = b.option([]const u8, "stage0", "Pinned bootstrap generator executable") orelse "";
    const partitions = b.option(u32, "generated-partitions", "Generated compiler partitions (default 64 in Debug, min(max(cpus, 4), 4) in native Safe/Small, otherwise 0 = one unit)") orelse defaultGeneratedPartitions(target, optimize);
    const share_standard = b.option(bool, "share-compiler-standard", "Link with the compiler standard module when both are in the same executable") orelse false;
    const compiler = b.dependency("compiler", .{ .target = target, .optimize = optimize, .stage0 = stage0, .@"generated-partitions" = partitions });
    const core = b.dependency("core", .{ .target = target, .optimize = optimize });
    const files = b.addWriteFiles();

    for ([_][]const u8{ "json", "version", "workspace", "metadata", "graph", "registry", "lock", "install" }) |dir| {
        _ = files.addCopyDirectory(b.path(b.fmt("src/{s}", .{dir})), dir, .{ .include_extensions = &.{ ".zx", ".rx" } });
    }

    for ([_][]const u8{ "const.zx", "ascii/const.zx", "bytes/borrow_text.zx", "bytes/map/capacity.zx", "column_view/u32.zx" }) |file| {
        _ = files.addCopyFile(core.path(b.fmt("src/{s}", .{file})), b.fmt("core/{s}", .{file}));
    }

    _ = files.addCopyDirectory(core.path("src/column_view/list"), "core/column_view/list", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(core.path("src/bytes/index"), "core/bytes/index", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(core.path("src/row_buffer"), "core/row_buffer", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(compiler.path("src/zx/modules/path"), "compiler_path", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyFile(compiler.namedLazyPath("memory_interface"), "memory/index.d.zx");
    _ = files.addCopyFile(compiler.namedLazyPath("memory_columns_interface"), "memory/columns.d.zx");
    const run = std.Build.Step.Run.create(b, "generate package dependency rules");

    run.addFileArg2(compiler.namedLazyPath("source_generator"), .{ .make_absolute = true });
    run.setCwd(files.getDirectory());
    run.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");
    run.addArg("--manifest");
    run.addFileArg2(files.addCopyFile(b.path("build/pkg.yaml"), "pkg.yaml"), .{ .make_absolute = true });

    const generated = run.addOutputDirectoryArg("pkgs");

    run.addDirectoryArg2(std.Build.LazyPath.cache_root.path(b, "pkgs-functions"), .{ .make_absolute = true });

    const standard = compiler.module(if (share_standard) "generated_standard" else "standard");

    const rules = b.createModule(.{
        .root_source_file = generated.path(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = b.createModule(.{ .root_source_file = generated.path(b, "types.zig") }) },
            .{ .name = "memory", .module = core.module("memory") },
            .{ .name = "zxc_standard", .module = standard },
            .{ .name = "zxc_string", .module = compiler.module("generated_string") },
            .{ .name = "memory/columns", .module = core.module("memory") },
        },
    });

    const module = b.addModule("pkgs", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pkgs_source", .module = rules },
            .{ .name = "memory", .module = core.module("memory") },
        },
    });

    b.installArtifact(b.addLibrary(.{ .name = "zxc_pkgs", .root_module = module }));
    b.addNamedLazyPath("index", b.path("index.json"));
}
