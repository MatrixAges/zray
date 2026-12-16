const std = @import("std");
const source_inputs = @import("source_inputs.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-types-sharding", "Verify type shards, native partition cache hits, and linked ABI behavior");
    const prepare = b.addSystemCommand(&.{"node"});

    prepare.addFileArg(b.path("tests/incremental/types_sharding/manifest.ts"));
    prepare.addFileArg(compiler.namedLazyPath("generation_manifest"));

    const generate = std.Build.Step.Run.create(b, "generate-types-sharding");

    generate.setCwd(compiler.path("src"));
    generate.addFileArg(compiler.namedLazyPath("source_generator"));
    generate.addArg("--manifest");
    generate.addFileArg(prepare.addOutputFileArg("shards_manifest.pkg.yaml"));

    const output = generate.addOutputDirectoryArg("types_sharder");

    _ = generate.addOutputDirectoryArg("cache");

    generate.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");
    source_inputs.add(b, generate, compiler, "src/backends/zig/output/type_shards") catch @panic("unable to track type sharding sources");

    const abi = b.createModule(.{ .root_source_file = output.path(b, "types.zig"), .target = target, .optimize = optimize });
    const sharder = b.createModule(.{ .root_source_file = output.path(b, "root.zig"), .target = target, .optimize = optimize });
    const native = compiler.module("standard");
    const standard = b.createModule(.{ .root_source_file = native.root_source_file, .target = target, .optimize = optimize });

    standard.addImport("zxc_abi", abi);
    inline for (.{ "sha256_backend", "bytes_backend" }) |name| standard.addImport(name, native.import_table.get(name).?);
    sharder.addImport("zxc_abi", abi);
    sharder.addImport("zxc_standard", standard);
    sharder.addImport("zxc_string", compiler.module("generated_string"));

    const tool = b.addExecutable(.{ .name = "check-types-sharding", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/incremental/types_sharding/check.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe) true else null,
        .imports = &.{.{ .name = "type_shards", .module = sharder }},
    }) });

    const run = b.addRunArtifact(tool);

    run.addFileArg(compiler.namedLazyPath("partition_object_tool"));
    run.addArg(b.graph.zig_exe);
    run.addDirectoryArg(b.path("tests/incremental/types_sharding"));

    _ = run.addOutputDirectoryArg("types-sharding");

    run.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");
    step.dependOn(&run.step);

    return step;
}
