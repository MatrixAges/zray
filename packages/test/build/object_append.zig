const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-object-append", "Execute object reduce append semantics ownership and allocation growth");

    const tool = b.addExecutable(.{ .name = "compile-object-append", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/collections/object_append/compile.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    }) });

    for ([_][]const u8{ "push", "concat", "select", "field_select", "index_read", "overwritten", "call_push", "call_concat", "call_chain", "call_foreign", "call_dual", "call_mixed", "call_cached" }) |mode| {
        const compile = b.addRunArtifact(tool);

        compile.addArg(mode);

        for ([_][]const u8{ "source", "library" }) |route| {
            const source = compile.addOutputFileArg(b.fmt("{s}.zig", .{route}));
            const types = compile.addOutputFileArg(b.fmt("{s}_abi.zig", .{route}));
            const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });
            const program = b.createModule(.{ .root_source_file = source, .target = target, .optimize = optimize, .imports = &.{.{ .name = "zxc_abi", .module = abi }} });
            const options = b.addOptions();

            options.addOption([]const u8, "mode", if (std.mem.eql(u8, mode, "call_concat")) "concat" else mode);
            options.addOption(bool, "bounded", !std.mem.eql(u8, mode, "index_read") and !std.mem.eql(u8, mode, "overwritten") and !std.mem.eql(u8, mode, "call_cached"));

            const runner = if (std.mem.eql(u8, mode, "call_foreign")) "foreign" else if (std.mem.eql(u8, mode, "call_dual")) "dual" else if (std.mem.eql(u8, mode, "call_mixed")) "mixed" else "root";
            const module = b.createModule(.{ .root_source_file = b.path(b.fmt("tests/collections/object_append/{s}.zig", .{runner})), .target = target, .optimize = optimize, .imports = &.{.{ .name = "program", .module = program }} });

            module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
            module.addOptions("options", options);
            step.dependOn(consolidate.addTestRun(b, b.fmt("object-append-{s}-{s}", .{ mode, route }), optimize, module));
        }
    }

    return step;
}
