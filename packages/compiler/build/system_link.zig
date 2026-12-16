const std = @import("std");
const driver = "/usr/bin/xcrun";

/// Links the partitioned bootstrap generator with the platform toolchain where `available` (Apple `ld` via `xcrun clang`).
pub fn link(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    entry: *std.Build.Step.Compile,
    inputs: []const *std.Build.Step.Compile,
    objects: []const std.Build.LazyPath,
    strip: bool,
) std.Build.LazyPath {
    const minimum = target.result.os.version_range.semver.min;

    const command = b.addSystemCommand(&.{
        driver,
        "clang",
        "-arch",
        if (target.result.cpu.arch == .aarch64) "arm64" else @tagName(target.result.cpu.arch),
        if (minimum.patch == 0)
            b.fmt("-mmacosx-version-min={d}.{d}", .{ minimum.major, minimum.minor })
        else
            b.fmt("-mmacosx-version-min={d}.{d}.{d}", .{ minimum.major, minimum.minor, minimum.patch }),
        "-Wl,-stack_size,0x1000000",
        "-Wl,-reproducible",
    });

    if (strip) {
        command.addArgs(&.{
            "-Wl,-dead_strip",
            "-Wl,-dead_strip_dylibs",
            "-Wl,-x",
            "-Wl,-S",
        });
    }

    command.addArg("-o");

    const output = command.addOutputFileArg("zxc-bootstrap");

    command.addArtifactArg(entry);

    for (inputs) |input| command.addArtifactArg(input);
    for (objects) |object| command.addFileArg(object);

    return output;
}

pub fn available(b: *std.Build, target: std.Build.ResolvedTarget) bool {
    const host = b.graph.host.result;

    if (host.os.tag != .macos or target.result.os.tag != .macos or target.result.cpu.arch != host.cpu.arch) return false;

    std.Io.Dir.cwd().access(b.graph.io, driver, .{}) catch return false;

    return true;
}
