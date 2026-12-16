const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const os_tag = target.result.os.tag;

    const std_dep = b.dependency("zxc_std", .{
        .target = target,
        .optimize = optimize,
    });

    const gateway_mod = std_dep.module("gateway");

    const reactor_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    reactor_mod.addImport("zxc_gateway", gateway_mod);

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

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/gateway_test.zig"),
        .target = target,
        .optimize = optimize,
    });

    test_mod.addImport("zxc_gateway", gateway_mod);

    if (os_tag == .windows) {
        test_mod.linkSystemLibrary("ws2_32", .{});
        test_mod.linkSystemLibrary("kernel32", .{});
    } else {
        test_mod.link_libc = true;
    }

    const gateway_tests = b.addTest(.{
        .name = "gateway_test",
        .root_module = test_mod,
    });

    const install_tests = b.addInstallArtifact(gateway_tests, .{});
    const test_bin_step = b.step("test-bin", "Build and install gateway_test executable");

    test_bin_step.dependOn(&install_tests.step);

    const run_gateway_tests = b.addRunArtifact(gateway_tests);
    const test_step = b.step("test", "Run production std.gateway cross-platform unit & loopback tests");

    test_step.dependOn(&run_gateway_tests.step);
}
