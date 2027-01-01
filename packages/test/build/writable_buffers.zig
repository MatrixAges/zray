const std = @import("std");
const consolidate = @import("consolidate.zig");
const dir = "tests/expressions/sj3_stage1_pilot/";
const Target = std.Build.ResolvedTarget;
const Mode = std.builtin.OptimizeMode;

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: Target, optimize: Mode) *std.Build.Step {
    const tests = b.step("test-writable-buffers", "Check local buffers, access restrictions and structural indexes");
    const scalar = b.step("test-writable-buffers-no-llvm", "Check scalar lowering and run on x86_64 hosts");
    const bench = b.step("bench-sj3-stage1-pilot", "Compare ZX and zsimdjson Stage 1 throughput");
    const cross = b.step("check-sj3-x86_64-v3", "Compile the ZX Stage 1 validator for x86-64-v3");

    const tool = b.addExecutable(.{
        .name = "compile-sj3",
        .root_module = compilerRoot(b, compiler, "compile.zig", target, optimize),
    });

    tool.root_module.addAnonymousImport("validator", .{ .root_source_file = b.path("tests/expressions/sj2_utf8_pilot/validate_utf8.zx") });

    const generate = b.addRunArtifact(tool);
    const ops = Bundle.outputs(generate, "ops");
    const pilot = Bundle.outputs(generate, "pilot");
    const checks = compilerRoot(b, compiler, "compiler_test.zig", target, optimize);

    checks.addImport("lint", compiler.module("lint"));

    inline for (.{ true, false }) |llvm| {
        // Zig 0.17.1 can crash linking native AArch64 macOS tests without LLVM.
        // Keep host object coverage and emit complete Linux tests on non-x86_64 hosts.
        const compile_only = !llvm and b.graph.host.result.cpu.arch != .x86_64;

        const cpu = if (compile_only)
            b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu })

        else if (llvm) target else b.graph.host;

        const mode = if (llvm) optimize else .debug;

        const root = b.createModule(.{
            .root_source_file = b.path("tests/expressions/writable_buffers_test.zig"),
            .target = cpu,
            .optimize = mode,
        });

        root.addImport("ops_program", ops.module(b, cpu, mode));

        const stage1 = pilotRoot(b, pilot, "test.zig", cpu, mode);

        if (compile_only) {
            inline for (.{ root, stage1 }, .{ "writable-buffers-no-llvm", "sj3-stage1-no-llvm" }) |module, name| {
                consolidate.applyStrip(mode, module);

                const bin = b.addTest(.{ .name = name, .root_module = module, .use_llvm = false });

                _ = bin.getEmittedBin();

                scalar.dependOn(&bin.step);
            }

            inline for (.{ ops, pilot }, .{ "buffers-host-no-llvm", "scanner-host-no-llvm" }) |bundle, name| {
                const obj = b.addObject(.{
                    .name = name,
                    .root_module = bundle.module(b, b.graph.host, .debug),
                    .use_llvm = false,
                });

                _ = obj.getEmittedBin();

                scalar.dependOn(&obj.step);
            }
        } else {
            var previous = runTest(b, "writable-buffers", mode, root, llvm, null);

            if (llvm) previous = runTest(b, "writable-buffers-checks", optimize, checks, llvm, previous);

            const owner = if (llvm) tests else scalar;

            owner.dependOn(runTest(b, "sj3-stage1", mode, stage1, llvm, previous));
        }
    }

    const binary = b.addExecutable(.{
        .name = "bench-sj3-stage1-pilot",
        .root_module = pilotRoot(b, pilot, "bench.zig", b.graph.host, .fast),
        .use_llvm = true,
    });

    binary.root_module.addAnonymousImport("corpus", .{ .root_source_file = b.path("tests/expressions/sj2_utf8_pilot/corpus.zig") });

    const measure = b.addRunArtifact(binary);

    measure.setCwd(b.path("."));
    bench.dependOn(&measure.step);

    const v3 = b.resolveTargetQuery(.{
        .cpu_arch = .x86_64,
        .cpu_features_add = std.Target.x86.featureSet(&.{ .avx2, .ssse3, .pclmul }),
        .os_tag = .linux,
        .abi = .gnu,
        .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v3 },
    });

    const object = b.addObject(.{
        .name = "sj3-x86_64-v3",
        .root_module = pilotRoot(b, pilot, "object.zig", v3, .fast),
        .use_llvm = true,
    });

    _ = object.getEmittedBin();

    cross.dependOn(&object.step);
    tests.dependOn(cross);
    tests.dependOn(scalar);

    return tests;
}

fn runTest(b: *std.Build, name: []const u8, optimize: Mode, root: *std.Build.Module, llvm: bool, previous: ?*std.Build.Step) *std.Build.Step {
    consolidate.applyStrip(optimize, root);

    const binary = b.addTest(.{ .name = name, .root_module = root, .use_llvm = llvm });

    if (previous) |step| binary.step.dependOn(step);

    const run = b.addRunArtifact(binary);

    run.setCwd(b.path("."));

    return &run.step;
}

fn compilerRoot(b: *std.Build, compiler: *std.Build.Dependency, comptime file: []const u8, target: Target, optimize: Mode) *std.Build.Module {
    const root = b.createModule(.{
        .root_source_file = b.path(dir ++ file),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
    });

    root.addImport("compiler", compiler.module("compiler"));

    if (compiler.builder.modules.get("generated_objects")) |objects| {
        root.addImport("zxc_generated_objects", objects);
    }

    return root;
}

fn pilotRoot(b: *std.Build, pilot: Bundle, comptime file: []const u8, target: Target, optimize: Mode) *std.Build.Module {
    const root = b.createModule(.{
        .root_source_file = b.path(dir ++ file),
        .target = target,
        .optimize = optimize,
    });

    root.addImport("pilot_program", pilot.module(b, target, optimize));

    root.addAnonymousImport("reference", .{
        .root_source_file = b.path("../../skills/simd-json-benchmark/zsimdjson/src/stage1.zig"),
        .target = target,
        .optimize = optimize,
    });

    return root;
}

const Bundle = struct {
    source: std.Build.LazyPath,
    types: std.Build.LazyPath,
    fn outputs(run: *std.Build.Step.Run, comptime name: []const u8) Bundle {
        return .{
            .source = run.addOutputFileArg(name ++ ".zig"),
            .types = run.addOutputFileArg(name ++ "_abi.zig"),
        };
    }

    fn module(self: Bundle, b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
        const abi = b.createModule(.{ .root_source_file = self.types, .target = target, .optimize = optimize });
        const dep = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });

        const standard = b.createModule(.{
            .root_source_file = dep.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        });

        standard.addImport("zxc_abi", abi);
        standard.addImport("sha256_backend", dep.module("sha256_backend"));
        standard.addImport("bytes_backend", dep.module("bytes_backend"));

        const program = b.createModule(.{ .root_source_file = self.source, .target = target, .optimize = optimize });

        program.addImport("zxc_abi", abi);
        program.addImport("zxc_standard", standard);

        return program;
    }
};
