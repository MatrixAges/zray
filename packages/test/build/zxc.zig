const std = @import("std");

pub fn run(b: *std.Build, cli: *std.Build.Dependency) *std.Build.Step.Run {
    const cmd = std.Build.Step.Run.create(b, "run zxc");

    cmd.addFileArg(cli.namedLazyPath("zxc"));

    return cmd;
}
