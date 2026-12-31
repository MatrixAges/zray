const std = @import("std");

pub fn add(b: *std.Build, cli: *std.Build.Dependency) *std.Build.Step {
    const step = b.step("test-standard-test-doubles", "Run native apps with stateful standard capability providers");
    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/standard/test_doubles/test_doubles_test.ts"));
    run.addFileArg(cli.namedLazyPath("zxc"));

    _ = run.addOutputDirectoryArg("test_doubles");
    run.has_side_effects = true;

    step.dependOn(&run.step);

    return step;
}
