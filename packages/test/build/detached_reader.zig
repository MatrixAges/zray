const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-detached-reader", "Validate detached product readers across list growth and retained calls");
    const views_step = b.step("test-borrowed-call-views", "Execute borrowed prefix and offset views returned by ordinary module calls");

    const tool = b.addExecutable(.{ .name = "compile-detached-reader", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/collections/detached_reader/compile.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    }) });

    const allocation_testing = consolidate.createAllocationTesting(b, target, optimize);
    var entries: std.ArrayList(consolidate.SuiteEntry) = .empty;

    for ([_][]const u8{ "object", "tuple", "optional", "projection", "nested", "concat", "reference", "reverse", "prefix", "offset" }) |mode| {
        const compile = b.addRunArtifact(tool);

        compile.addArg(mode);

        for ([_][]const u8{ "source", "library" }) |route| {
            const source = compile.addOutputFileArg(b.fmt("{s}.zig", .{route}));
            const types = compile.addOutputFileArg(b.fmt("{s}_abi.zig", .{route}));
            const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });
            const program = b.createModule(.{ .root_source_file = source, .target = target, .optimize = optimize, .imports = &.{.{ .name = "zxc_abi", .module = abi }} });
            const copy_files = b.addWriteFiles();
            const dir = copy_files.addCopyDirectory(b.path("tests/collections/detached_reader"), "src", .{});
            const entry_file = if (std.mem.eql(u8, mode, "prefix") or std.mem.eql(u8, mode, "offset")) "views_test.zig" else "root.zig";

            const module = b.createModule(.{
                .root_source_file = dir.path(b, entry_file),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "program", .module = program },
                    .{ .name = "allocation_testing", .module = allocation_testing },
                },
            });

            const options = b.addOptions();

            options.addOption([]const u8, "mode", mode);
            module.addOptions("options", options);
            entries.append(b.allocator, .{ .name = b.fmt("detached-reader-{s}-{s}", .{ mode, route }), .module = module }) catch @panic("out of memory");
        }
    }

    const run = &b.addRunArtifact(consolidate.addConsolidatedTest(b, "detached-reader-tests", target, optimize, entries.items)).step;

    step.dependOn(run);
    views_step.dependOn(run);

    return step;
}
