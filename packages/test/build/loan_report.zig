const std = @import("std");
const consolidate = @import("consolidate.zig");
const source_inputs = @import("source_inputs.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, stage0: []const u8) *std.Build.Step {
    const step = b.step("test-loan-source-report", "Evaluate Source loan reports over real typed IR without changing production ownership");
    const prepare = b.addSystemCommand(&.{"node"});

    prepare.addFileArg(b.path("tests/ownership/lifetimes/source_manifest.ts"));
    prepare.addFileArg(compiler.namedLazyPath("generation_manifest"));
    prepare.addDirectoryArg(b.path("tests/ownership/lifetimes/source"));

    const manifest = prepare.addOutputFileArg("loan_manifest.pkg.yaml");
    const tool: std.Build.LazyPath = if (stage0.len == 0) compiler.namedLazyPath("bootstrap_generator") else .{ .cwd_relative = stage0 };
    const generate = std.Build.Step.Run.create(b, "generate-loan-report");

    generate.setCwd(compiler.path("src"));
    generate.addFileArg(tool);
    generate.addArg("--manifest");
    generate.addFileArg(manifest);

    const output = generate.addOutputDirectoryArg("loans");

    _ = generate.addOutputDirectoryArg("cache");

    generate.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");
    source_inputs.addLocal(b, generate, "tests/ownership/lifetimes/source") catch @panic("unable to track loan report sources");
    source_inputs.addLocal(b, generate, "../genz/src/analysis/scope/reads") catch @panic("unable to track scope read sources");

    const abi = b.createModule(.{ .root_source_file = output.path(b, "types.zig"), .target = target, .optimize = optimize });
    const generated = b.createModule(.{ .root_source_file = output.path(b, "root.zig"), .target = target, .optimize = optimize });

    generated.addImport("zxc_abi", abi);
    generated.addImport("zxc_standard", compiler.module("generated_standard"));

    step.dependOn(consolidate.addTestRun(b, "loan-source-report", optimize, b.createModule(.{
        .root_source_file = b.path("tests/ownership/lifetimes/source_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler.module("compiler") },
            .{ .name = "zx", .module = compiler.module("compiler").import_table.get("zx").? },
            .{ .name = "loan_report", .module = generated },
        },
    })));

    return step;
}
