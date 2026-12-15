const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const os_tag = target.result.os.tag;

    const reactor_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    if (os_tag == .windows) {
        reactor_mod.linkSystemLibrary("ws2_32", .{});
        reactor_mod.linkSystemLibrary("kernel32", .{});
    } else if (os_tag.isDarwin() or os_tag == .freebsd) {
        reactor_mod.link_libc = true;
    }

    const reactor_exe = b.addExecutable(.{
        .name = "zray_reactor",
        .root_module = reactor_mod,
    });

    b.installArtifact(reactor_exe);

    const baseline_mod = b.createModule(.{
        .root_source_file = b.path("src/zig_std_baseline.zig"),
        .target = target,
        .optimize = optimize,
    });

    if (os_tag == .windows) {
        baseline_mod.linkSystemLibrary("ws2_32", .{});
    }

    const baseline_exe = b.addExecutable(.{
        .name = "zig_std_baseline",
        .root_module = baseline_mod,
    });

    b.installArtifact(baseline_exe);

    const core_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/http_core.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const run_core_tests = b.addRunArtifact(core_tests);
    const test_step = b.step("test", "Run HTTP core unit tests");

    test_step.dependOn(&run_core_tests.step);
}
