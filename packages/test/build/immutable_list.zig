const std = @import("std");
const Suite = @import("catalog.zig").RuntimeSuite;
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, suites: []const Suite) *std.Build.Step {
    const step = b.step("test-immutable-list", "Verify source preservation and new storage for immutable list operations");

    const check = consolidate.addBatchCheck(
        b,
        "immutable_list_check.ok",
        &.{"src/generate_immutable_list.ts"},
        &.{"src/immutable_list/cases.ts"},
    );

    step.dependOn(&check.step);

    const tool = b.addExecutable(.{ .name = "compile-immutable-list", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/collections/reverse_ownership/compile.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
    }) });

    const allocation_testing = consolidate.createAllocationTesting(b, target, optimize);
    var entries: std.ArrayList(consolidate.SuiteEntry) = .empty;

    for (suites) |suite| {
        if (suite.kind != .immutable_list) continue;

        const operation = std.fs.path.basename(suite.path);
        const emit = b.addSystemCommand(&.{"node"});

        emit.addFileArg(b.path("src/emit_immutable_list.ts"));
        emit.addFileInput(b.path("src/immutable_list/cases.ts"));
        emit.addFileInput(b.path("src/shared/json.ts"));
        emit.addFileInput(b.path("src/shared/zig_literal.ts"));
        emit.addFileInput(b.path("src/zig_string.ts"));
        emit.addFileArg(b.path(b.fmt("tests/{s}.jsonl", .{suite.path})));
        emit.addArg(operation);

        const cases = emit.addOutputFileArg("cases.zig");
        const generate = b.addRunArtifact(tool);

        generate.addFileArg(b.path(b.fmt("tests/{s}.zx", .{suite.path})));

        for ([_][]const u8{ "source", "library" }) |route| {
            const source = generate.addOutputFileArg(b.fmt("{s}.zig", .{route}));
            const types = generate.addOutputFileArg(b.fmt("{s}_abi.zig", .{route}));
            const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });
            const program = b.createModule(.{ .root_source_file = source, .target = target, .optimize = optimize, .imports = &.{.{ .name = "zxc_abi", .module = abi }} });
            const copy_files = b.addWriteFiles();
            const prefix = b.fmt("{s}_{s}", .{ operation, route });
            _ = copy_files.addCopyFile(b.path("tests/collections/immutable_list/storage.zig"), b.fmt("{s}/storage.zig", .{prefix}));

            const support_src = copy_files.addCopyFile(b.path("tests/collections/immutable_list/check.zig"), b.fmt("{s}/check.zig", .{prefix}));
            const cases_src = copy_files.addCopyFile(cases, b.fmt("{s}/cases.zig", .{prefix}));

            const support = b.createModule(.{
                .root_source_file = support_src,
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "program", .module = program },
                    .{ .name = "allocation_testing", .module = allocation_testing },
                },
            });

            const suite_mod = b.createModule(.{
                .root_source_file = cases_src,
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "support", .module = support }},
            });

            entries.append(b.allocator, .{ .name = b.fmt("immutable-list-{s}-{s}", .{ operation, route }), .module = suite_mod }) catch @panic("out of memory");
        }
    }

    if (entries.items.len > 0) {
        step.dependOn(&b.addRunArtifact(consolidate.addConsolidatedTest(b, "immutable-list-tests", target, optimize, entries.items)).step);
    }

    return step;
}
