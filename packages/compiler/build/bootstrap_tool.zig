const std = @import("std");

pub fn create(b: *std.Build, optimize: std.builtin.OptimizeMode, stage0: []const u8) ?std.Build.LazyPath {
    if (stage0.len != 0) return null;

    std.debug.print("warning: building without -Dstage0=...; falling back to bootstrap/seed.tar.gz (pass -Dstage0=<path/to/zxc-bootstrap> to avoid stale seed parser errors)\n", .{});

    const run = b.addSystemCommand(&.{
        "/bin/sh",
        "-c",
        "set -e; echo \"warning: compiling bootstrap/seed.tar.gz fallback generator (pass -Dstage0=<path/to/zxc-bootstrap> to use current stage0)\" >&2; out=$(mkdir -p \"$3\" && cd \"$3\" && pwd); mkdir -p \"$out/src\" \"$out/out\"; tar -xzf \"$1\" -C \"$out/src\"; cd \"$out/src/packages/compiler\"; ZXC_RESIDENT_GENERATOR=0 \"$2\" build --build-file seed_build.zig \"$4\" --prefix \"$out/out\"",
        "build-seed",
    });

    run.addFileArg(b.path("bootstrap/seed.tar.gz"));
    run.addArg(b.graph.zig_exe);

    const out = run.addOutputDirectoryArg("seed-stage0");

    run.addArg(switch (optimize) {
        .debug => "-Doptimize=ReleaseFast",
        .safe => "-Doptimize=ReleaseSafe",
        .fast => "-Doptimize=ReleaseFast",
        .small => "-Doptimize=ReleaseSmall",
    });

    run.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");

    return out.path(b, "out/bin/generate-parser");
}
