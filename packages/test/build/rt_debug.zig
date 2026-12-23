const std = @import("std");

pub fn add(
    b: *std.Build,
    cli: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    memory: *std.Build.Module,
    allocation_testing: *std.Build.Module,
) *std.Build.Step {
    const step = b.step("test-rt-debug", "Check allocation and copy budgets and runtime memory diagnostics");

    // Probe the safety-enabled implementation even when the parent build uses ReleaseSmall.
    const debug_memory = b.createModule(.{
        .root_source_file = memory.root_source_file,
        .target = target,
        .optimize = .debug,
    });

    const root = b.createModule(.{
        .root_source_file = b.path("tests/runtime/rt_debug_test.zig"),
        .target = target,
        .optimize = .debug,
        .link_libc = true,
        .imports = &.{
            .{ .name = "memory", .module = debug_memory },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    });

    const tests = b.addTest(.{ .name = "rt-debug-budgets", .root_module = root });

    step.dependOn(&b.addRunArtifact(tests).step);

    const probe = b.addExecutable(.{ .name = "rt-debug-probe", .root_module = root });
    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/runtime/rt_debug_test.ts"));
    run.addArtifactArg(probe);
    run.addFileArg(cli.namedLazyPath("zxc"));
    step.dependOn(&run.step);

    return step;
}
