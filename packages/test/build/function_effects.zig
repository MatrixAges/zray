const std = @import("std");
const source_inputs = @import("source_inputs.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-function-effects", "Validate generated function effects, program purity and allocation ownership");
    const frontend = compiler.module("frontend");
    const core = frontend.import_table.get("zx").?;
    const prepare = b.addSystemCommand(&.{"node"});

    prepare.addFileArg(b.path("tests/ir/effects/manifest.ts"));
    prepare.addFileArg(compiler.namedLazyPath("generation_manifest"));

    const generate = std.Build.Step.Run.create(b, "generate-function-effects");

    generate.addFileArg(compiler.namedLazyPath("source_generator"));
    generate.addArg("--manifest");
    generate.addFileArg(prepare.addOutputFileArg("function_effects.json"));

    const output = generate.addOutputDirectoryArg("function_effects");

    _ = generate.addOutputDirectoryArg("cache");

    generate.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");
    generate.has_side_effects = true;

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

    for ([_][]const u8{ "functions", "program", "resources" }) |name| {
        const tests = b.addTest(.{ .name = b.fmt("function-effects-{s}", .{name}), .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/ir/effects/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe) true else null,
            .imports = &.{
                .{ .name = "function_effects", .module = generated },
                .{ .name = "frontend", .module = frontend },
                .{ .name = "zx", .module = core },
            },
        }) });

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    return step;
}
