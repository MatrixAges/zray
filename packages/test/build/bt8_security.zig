const std = @import("std");

pub fn add(b: *std.Build, cli: *std.Build.Dependency) *std.Build.Step {
    const step = b.step("test-standard-bt8-security", "Test native I/O errors, byte paths, SipHash and secure maps");
    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/standard/bt8_security/bt8_security_test.ts"));
    run.addFileArg(cli.namedLazyPath("zxc"));

    _ = run.addOutputDirectoryArg("bt8_security");
    run.has_side_effects = true;

    step.dependOn(&run.step);

    return step;
}
