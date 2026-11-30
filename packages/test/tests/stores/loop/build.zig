const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const imports: []const std.Build.Module.Import = &.{
        .{ .name = "compiler", .module = compiler.module("compiler") },
        .{ .name = "rx", .module = compiler.module("rx") },
        .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
    };

    const emitter = b.createModule(.{
        .root_source_file = b.path("tests/rx/runtime/store/dual/emit_state.zig"),
        .target = target,
        .optimize = optimize,
        .imports = imports,
    });

    const root = b.createModule(.{
        .root_source_file = b.path("tests/stores/loop/compile.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe) true else null,
        .imports = imports,
    });

    root.addImport("emit_state", emitter);

    const tool = b.addExecutable(.{ .name = "compile-rx-store-loop", .root_module = root });
    const generate = b.addRunArtifact(tool);
    const directory = generate.addOutputDirectoryArg("generated");
    const consumer = b.addSystemCommand(&.{"node"});

    consumer.addFileArg(b.path("tests/rx/runtime/store/memory/run_test.ts"));
    consumer.addFileInput(b.path("tests/support/allocation_testing.zig"));
    consumer.addArg(b.graph.zig_exe);
    consumer.setEnvironmentVariable("ZXC_TEST_OPTIMIZE", @tagName(optimize));
    consumer.addDirectoryArg(directory);
    consumer.addFileArg(b.path("tests/stores/loop/request_test.zig"));

    const sparse_generate = b.addRunArtifact(tool);
    const sparse_directory = sparse_generate.addOutputDirectoryArg("sparse");

    sparse_generate.addArg("sparse");

    const sparse_check = b.addSystemCommand(&.{"node"});

    sparse_check.addFileArg(b.path("tests/stores/loop/sparse_test.ts"));
    sparse_check.addFileInput(b.path("tests/rx/runtime/store/memory/run_test.ts"));
    sparse_check.addFileInput(b.path("tests/support/allocation_testing.zig"));
    sparse_check.addArg(b.graph.zig_exe);
    sparse_check.setEnvironmentVariable("ZXC_TEST_OPTIMIZE", @tagName(optimize));
    sparse_check.addDirectoryArg(sparse_directory);
    sparse_check.addFileArg(b.path("tests/stores/loop/sparse_observe.zig"));
    sparse_check.addFileArg(b.path("tests/stores/loop/sparse_request_test.zig"));

    const cli_check = b.addSystemCommand(&.{"node"});

    cli_check.addFileArg(b.path("tests/stores/loop/run_test.ts"));
    cli_check.addArtifactArg(cli.artifact("zxc"));
    cli_check.addDirectoryArg(b.path("tests/stores/loop/fixtures"));

    const step = b.step("test-rx-store-loop", "Validate linked and executed Store loops through both adapters");

    step.dependOn(&consumer.step);
    step.dependOn(&sparse_check.step);
    step.dependOn(&cli_check.step);

    return step;
}
