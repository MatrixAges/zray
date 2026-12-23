const std = @import("std");

pub fn add(b: *std.Build, cli: *std.Build.Dependency) *std.Build.Step {
    const step = b.step("test-standard-bt9-test-tier", "Test 5-level TestTier classification, verdict cache and 1-hop incremental routing");
    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/standard/bt9_test_tier/bt9_test_tier_test.ts"));
    run.addFileArg(cli.namedLazyPath("zxc"));

    _ = run.addOutputDirectoryArg("bt9_test_tier");
    run.has_side_effects = true;

    step.dependOn(&run.step);

    return step;
}
