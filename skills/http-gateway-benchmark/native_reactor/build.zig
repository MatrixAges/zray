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

    const reactor_suite = b.path("../../../packages/test/tests/standard/gateway/reactor_test.zig");

    const test_mod = b.createModule(.{
        .root_source_file = reactor_suite,
        .target = target,
        .optimize = optimize,
    });

    test_mod.addImport("standard", std_dep.module("zxc_std"));
    linkTests(test_mod, os_tag);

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

    if (os_tag == .linux or os_tag == .windows) {
        const fallback = b.createModule(.{
            .root_source_file = b.path("src/fallback.zig"),
            .target = target,
            .optimize = optimize,
        });

        fallback.addImport("zxc_gateway", gateway_mod);

        const loopback = b.createModule(.{
            .root_source_file = reactor_suite,
            .target = target,
            .optimize = optimize,
        });

        loopback.addImport("standard", fallback);
        linkTests(loopback, os_tag);

        const fallback_tests = b.addTest(.{
            .name = "gateway_fallback_test",
            .root_module = loopback,
            .filters = &.{"Reactor(Http1Handler)"},
        });

        test_bin_step.dependOn(&b.addInstallArtifact(fallback_tests, .{}).step);
        test_step.dependOn(&b.addRunArtifact(fallback_tests).step);
    }
}

fn linkTests(module: *std.Build.Module, os: std.Target.Os.Tag) void {
    if (os == .windows) {
        module.linkSystemLibrary("ws2_32", .{});
        module.linkSystemLibrary("kernel32", .{});
    } else {
        module.link_libc = true;
    }
}
