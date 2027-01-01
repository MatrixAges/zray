const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, cli: *std.Build.Dependency, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-std-bundle", "Validate precompiled std.zxcir bundle integrity, parity, security, and --no-std-bundle fallback");

    const unit_mod = b.createModule(.{
        .root_source_file = b.path("tests/std_bundle/integrity_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler.module("compiler") },
        },
    });

    if (compiler.builder.modules.get("generated_objects")) |objects| {
        unit_mod.addImport("zxc_generated_objects", objects);
    }

    const opts = b.addOptions();

    opts.addOptionPath("std_bundle_path", cli.namedLazyPath("std_bundle"));
    opts.addOption([]const u8, "root", std.Io.Dir.cwd().realPathFileAlloc(b.graph.io, ".", b.allocator) catch @panic("OOM"));
    unit_mod.addOptions("bundle_config", opts);
    step.dependOn(consolidate.addTestRun(b, "std-bundle-integrity", optimize, unit_mod));

    const run_runtime = b.addSystemCommand(&.{"node"});

    run_runtime.addFileArg(b.path("tests/std_bundle/runtime_test.ts"));
    run_runtime.addFileArg(cli.namedLazyPath("zxc"));
    run_runtime.addFileArg(cli.namedLazyPath("std_bundle"));
    step.dependOn(&run_runtime.step);

    return step;
}
