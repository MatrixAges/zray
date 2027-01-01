const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, programs: @import("parser_programs.zig").Programs, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-type-parser", "Validate generated ZX type parser semantics and resources");
    const resources_step = b.step("test-type-parser-resources", "Validate generated ZX type parser allocation failure cleanup and result lifetime");
    const parity_step = b.step("test-type-parser-parity", "Compare generated ZX type grammar with the native parser");
    const frontend = compiler.module("frontend");
    const generated_objects = compiler.builder.modules.get("generated_objects");
    const plain = programs.entry(b, "type_plain");
    const template = programs.entry(b, "type_template");

    for ([_]*std.Build.Module{ plain, template }) |program| {
        const tests = consolidate.addTestExecutable(b, "type-parser-resources", optimize, b.createModule(.{
            .root_source_file = b.path("tests/bootstrap/type_parser/resources_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "program", .module = program }},
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        resources_step.dependOn(&b.addRunArtifact(tests).step);
    }

    for ([_][]const u8{ "parity", "short_tokens" }) |name| {
        const parity = consolidate.addTestExecutable(b, b.fmt("type-parser-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/bootstrap/type_parser/{s}_test.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "plain", .module = plain },
                .{ .name = "template", .module = template },
                .{ .name = "lexer", .module = @import("lexer.zig").module(b, frontend, target, optimize) },
                .{ .name = "zx", .module = frontend.import_table.get("zx").? },
            },
        }));

        if (generated_objects) |objects| parity.root_module.addImport("zxc_generated_objects", objects);

        parity_step.dependOn(&b.addRunArtifact(parity).step);
    }

    step.dependOn(resources_step);
    step.dependOn(parity_step);

    return step;
}
