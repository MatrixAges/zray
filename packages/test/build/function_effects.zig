const std = @import("std");
const source_inputs = @import("source_inputs.zig");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-function-effects", "Validate generated function effects, program purity and allocation ownership");
    const frontend = compiler.module("frontend");
    const core = frontend.import_table.get("zx").?;
    const prepare = b.addSystemCommand(&.{"node"});

    prepare.addFileArg(b.path("tests/ir/effects/manifest.ts"));
    prepare.addFileArg(compiler.namedLazyPath("generation_manifest"));

    const generate = std.Build.Step.Run.create(b, "generate-function-effects");

    generate.setCwd(compiler.path("src"));
    generate.addFileArg(compiler.namedLazyPath("source_generator"));
    generate.addArg("--manifest");
    generate.addFileArg(prepare.addOutputFileArg("function_effects.pkg.yaml"));

    const output = generate.addOutputDirectoryArg("function_effects");

    _ = generate.addOutputDirectoryArg("cache");

    generate.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");
    source_inputs.add(b, generate, compiler, "src/zx/ir/canonical/functions") catch @panic("unable to track function effect sources");

    const abi = b.createModule(.{ .root_source_file = output.path(b, "types.zig"), .target = target, .optimize = optimize });

    const generated = b.createModule(.{
        .root_source_file = output.path(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = compiler.module("generated_standard") },
        },
    });

    const allocation_testing = consolidate.createAllocationTesting(b, target, optimize);

    const effects_mod = consolidate.addDirectoryTestModule(b, "tests/ir/effects", &.{ "functions", "program", "resources" }, target, optimize, &.{
        .{ .name = "function_effects", .module = generated },
        .{ .name = "frontend", .module = frontend },
        .{ .name = "zx", .module = core },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    step.dependOn(&b.addRunArtifact(consolidate.addConsolidatedTest(b, "function-effects-tests", target, optimize, &.{
        .{ .name = "function-effects", .module = effects_mod },
    })).step);

    return step;
}
