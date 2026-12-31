const std = @import("std");

pub fn add(b: *std.Build, cli: *std.Build.Dependency) *std.Build.Step {
    const step = b.step("test-verify", "Run pure ZX property testing, SIMD-vs-scalar differential and FSM Explore suites");
    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/verify/verify_test.ts"));
    run.addFileArg(cli.namedLazyPath("zxc"));
    run.addDirectoryArg(b.path("src/verify"));
    run.addDirectoryArg(b.path("tests/standard"));

    _ = run.addOutputDirectoryArg("verify_work");
    run.has_side_effects = true;

    step.dependOn(&run.step);

    return step;
}
