const std = @import("std");

pub const Steps = struct { loop: *std.Build.Step, batch: *std.Build.Step };

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) Steps {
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
        .strip = if (optimize == .safe or optimize == .fast) true else null,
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
    cli_check.addFileArg(cli.namedLazyPath("zxc"));
    cli_check.addDirectoryArg(b.path("tests/stores/loop/fixtures"));

    const step = b.step("test-rx-store-loop", "Validate linked and executed Store loops through both adapters");

    step.dependOn(&consumer.step);
    step.dependOn(&sparse_check.step);
    step.dependOn(&cli_check.step);

    const batch_generate = b.addRunArtifact(tool);
    const batch_directory = batch_generate.addOutputDirectoryArg("batch");

    batch_generate.addArg("batch");

    const batch_check = b.addSystemCommand(&.{"node"});

    batch_check.addFileArg(b.path("tests/stores/loop/sparse_test.ts"));
    batch_check.addFileInput(b.path("tests/rx/runtime/store/memory/run_test.ts"));
    batch_check.addFileInput(b.path("tests/support/allocation_testing.zig"));
    batch_check.addArg(b.graph.zig_exe);
    batch_check.setEnvironmentVariable("ZXC_TEST_OPTIMIZE", @tagName(optimize));
    batch_check.addDirectoryArg(batch_directory);
    batch_check.addFileArg(b.path("tests/stores/loop/batch_observe.zig"));
    batch_check.addFileArg(b.path("tests/stores/loop/batch_test.zig"));
    step.dependOn(&batch_check.step);

    return .{ .loop = step, .batch = &batch_check.step };
}
