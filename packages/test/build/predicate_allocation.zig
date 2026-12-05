const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-predicate-allocation", "Verify pure predicates execute without allocating captured state");

    const module = b.createModule(.{
        .root_source_file = b.path("tests/ownership/field_facts/runtime/compile.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    });

    module.addAnonymousImport("library_output", .{ .root_source_file = b.path("tests/library/runtime/save.zig"), .target = target, .optimize = optimize });

    const tool = b.addExecutable(.{ .name = "compile-predicate-allocation", .root_module = module });

    for ([_][]const u8{ "every", "some" }) |method| {
        for ([_][]const u8{ "plain", "scalar", "object", "source", "scalar_source", "list" }) |variant| {
            for ([_][]const u8{ "source", "library" }) |route| {
                const generate = b.addRunArtifact(tool);

                generate.addFileArg(b.path(b.fmt("tests/collections/predicate_allocation/{s}/{s}.zx", .{ method, variant })));
                generate.addArg(route);

                const directory = generate.addOutputDirectoryArg(b.fmt("{s}-{s}-{s}", .{ method, variant, route }));
                const run = b.addSystemCommand(&.{"node"});

                run.addFileArg(b.path("tests/collections/predicate_allocation/run_test.ts"));
                run.addArg(b.graph.zig_exe);
                run.addDirectoryArg(directory);
                run.addFileArg(b.path("tests/collections/predicate_allocation/root.zig"));
                run.addArg(@tagName(optimize));
                run.addFileArg(b.path("tests/support/allocation_testing.zig"));
                run.addArg(method);
                run.addArg(variant);
                run.addFileInput(b.path("tests/collections/predicate_allocation/check.zig"));
                run.addFileInput(b.path("tests/ownership/field_facts/runtime/arguments.ts"));
                step.dependOn(&run.step);
            }
        }
    }

    return step;
}
