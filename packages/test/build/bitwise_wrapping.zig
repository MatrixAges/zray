const std = @import("std");
const dir = "tests/expressions/sj1_number_pilot/";

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-bitwise-wrapping", "Check integer operators and JSON number conversion");
    const bench_step = b.step("bench-sj1-number-pilot", "Compare ZX and zsimdjson number throughput");

    const tool = b.addExecutable(.{
        .name = "compile-sj1",
        .root_module = b.createModule(.{
            .root_source_file = b.path(dir ++ "compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
        }),
    });

    const checks = b.createModule(.{
        .root_source_file = b.path(dir ++ "compiler_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
    });

    for ([_]*std.Build.Module{ tool.root_module, checks }) |mod| {
        mod.addImport("compiler", compiler.module("compiler"));

        if (compiler.builder.modules.get("generated_objects")) |objects| {
            mod.addImport("zxc_generated_objects", objects);
        }
    }

    const run = b.addRunArtifact(tool);
    const operators = Bundle.outputs(run, "ops");
    const pilot = Bundle.outputs(run, "pilot");

    checks.addImport("lint", compiler.module("lint"));

    const ops = b.createModule(.{
        .root_source_file = b.path("tests/expressions/bitwise_wrapping_test.zig"),
        .target = target,
        .optimize = optimize,
    });

    ops.addImport("ops_program", operators.module(b, target, optimize));

    const tests = b.addTest(.{ .name = "bitwise-wrapping", .root_module = ops });
    const check_tests = b.addTest(.{ .name = "bitwise-wrapping-checks", .root_module = checks });

    step.dependOn(&b.addRunArtifact(tests).step);
    step.dependOn(&b.addRunArtifact(check_tests).step);

    inline for (.{ false, true }) |bench| {
        const mode = if (bench) .fast else optimize;

        const root = b.createModule(.{
            .root_source_file = b.path(if (bench) dir ++ "bench.zig" else dir ++ "test.zig"),
            .target = target,
            .optimize = mode,
        });

        root.addImport("pilot_program", pilot.module(b, target, mode));

        root.addAnonymousImport("reference", .{
            .root_source_file = b.path("../../skills/simd-json-benchmark/zsimdjson/src/number.zig"),
            .target = target,
            .optimize = mode,
        });

        const binary = if (bench)
            b.addExecutable(.{ .name = "bench-sj1-number-pilot", .root_module = root })

        else
            b.addTest(.{ .name = "sj1-number", .root_module = root });

        const owner = if (bench) bench_step else step;

        owner.dependOn(&b.addRunArtifact(binary).step);
    }

    return step;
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
