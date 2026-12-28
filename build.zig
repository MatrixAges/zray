const std = @import("std");

// CAP = 4 keeps ReleaseSmall zxc-bootstrap compact and fast without excessive per-partition ABI duplication.
fn defaultGeneratedPartitions(target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) u32 {
    if (!target.query.isNative()) return 0;
    if (optimize == .debug) return 64;

    if (optimize == .safe or optimize == .small or optimize == .fast) {
        const cpus: u32 = @intCast(std.Thread.getCpuCount() catch 4);

        return @min(@max(cpus, 4), 4);
    }

    return 0;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const stage0 = b.option([]const u8, "stage0", "Pinned bootstrap generator executable") orelse "";

    const optimize = b.option(
        std.builtin.OptimizeMode,
        "optimize",
        "Prioritize performance, safety, or binary size",
    ) orelse .safe;

    const partitions = b.option(u32, "generated-partitions", "Compile generated bootstrap functions as this many separately cached objects (default 64 in Debug, min(max(cpus, 4), 4) in native Safe/Small/Fast, otherwise 0 = one unit)") orelse defaultGeneratedPartitions(target, optimize);
    const test_step = b.step("test", "Run package unit tests");
    const zig_archive = b.option([]const u8, "zig-archive", "Official Zig archive for the zxc host");
    const embed_zig = b.option(bool, "embed-zig", "Embed the official Zig archive in zxc, as release packages do") orelse false;
    const zxc = b.option([]const u8, "zxc", "Reuse an existing prebuilt zxc executable for conformance tests") orelse "";

    const resolved_zxc = if (zxc.len == 0 or std.fs.path.isAbsolute(zxc))
        zxc

    else blk: {
        const cwd = std.process.currentPathAlloc(b.graph.io, b.allocator) catch @panic("unable to read the working directory");

        break :blk std.fs.path.resolve(b.allocator, &.{ cwd, zxc }) catch @panic("OOM");
    };

    const simd_dependency = b.dependency("simd", .{ .target = target, .optimize = optimize });
    const compiler_dependency = b.dependency("compiler", .{ .target = target, .optimize = optimize, .stage0 = stage0, .@"generated-partitions" = partitions });
    const cli_dependency = if (zig_archive) |path| b.dependency("cli", .{ .target = target, .optimize = optimize, .stage0 = stage0, .@"generated-partitions" = partitions, .@"zig-archive" = path, .@"embed-zig" = embed_zig }) else b.dependency("cli", .{ .target = target, .optimize = optimize, .stage0 = stage0, .@"generated-partitions" = partitions, .@"embed-zig" = embed_zig });

    test_step.dependOn(&simd_dependency.builder.top_level_steps.get("test").?.step);
    test_step.dependOn(&compiler_dependency.builder.top_level_steps.get("test").?.step);
    test_step.dependOn(&cli_dependency.builder.top_level_steps.get("test").?.step);

    const conformance = if (zig_archive) |path| b.dependency("conformance", .{ .target = target, .optimize = optimize, .stage0 = stage0, .zxc = resolved_zxc, .@"generated-partitions" = partitions, .@"zig-archive" = path }) else b.dependency("conformance", .{ .target = target, .optimize = optimize, .stage0 = stage0, .zxc = resolved_zxc, .@"generated-partitions" = partitions });

    b.step("check-catalogs", "Check generated conformance catalogs").dependOn(&conformance.builder.top_level_steps.get("check-catalogs").?.step);
    test_step.dependOn(&conformance.builder.top_level_steps.get("test").?.step);
    b.getInstallStep().dependOn(&b.addInstallBinFile(cli_dependency.namedLazyPath("zxc"), "zxc").step);
    b.getInstallStep().dependOn(&b.addInstallFile(cli_dependency.namedLazyPath("yaml_license"), "share/zxc/licenses/libyaml.txt").step);
    b.getInstallStep().dependOn(&b.addInstallFile(cli_dependency.namedLazyPath("zig_license"), "share/zxc/licenses/zig.txt").step);
    b.getInstallStep().dependOn(&b.addInstallFile(cli_dependency.namedLazyPath("std_bundle"), "share/zxc/std.zxcir").step);

    const dist_step = b.step("dist", "Install the standalone compiler and licenses");

    dist_step.dependOn(&b.addInstallBinFile(cli_dependency.namedLazyPath("zxc"), "zxc").step);
    dist_step.dependOn(&b.addInstallFile(cli_dependency.namedLazyPath("yaml_license"), "share/zxc/licenses/libyaml.txt").step);
    dist_step.dependOn(&b.addInstallFile(cli_dependency.namedLazyPath("zig_license"), "share/zxc/licenses/zig.txt").step);
    dist_step.dependOn(&b.addInstallFile(cli_dependency.namedLazyPath("std_bundle"), "share/zxc/std.zxcir").step);
    dist_step.dependOn(&b.addInstallFile(b.path("LICENSE"), "LICENSE").step);

    const run_zx_example = b.addRunArtifact(cli_dependency.artifact("zx-example"));
    const zx_step = b.step("zx-example", "Compile and run the ZX package example");

    zx_step.dependOn(&run_zx_example.step);
}
