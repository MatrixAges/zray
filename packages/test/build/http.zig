const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-http", "Validate bounded HTTP requests and response ownership");
    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-http-zx",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/resources/http/compile_zx_http.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);
    const source = compile.addOutputFileArg("source.zig");
    const types = compile.addOutputFileArg("source_abi.zig");
    const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

    const http_standard = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zxc_abi", .module = abi }},
    });

    http_standard.addImport("sha256_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("sha256_backend"));
    http_standard.addImport("bytes_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("bytes_backend"));

    const program = b.createModule(.{
        .root_source_file = source,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = http_standard },
        },
    });

    const http_zx = b.createModule(.{
        .root_source_file = b.path("tests/standard/resources/http/zx_impl.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "program", .module = program },
            .{ .name = "standard", .module = http_standard },
        },
    });

    for ([_][]const u8{ "validation", "sending", "request", "allocations" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("http-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/standard/resources/http/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "http_zx", .module = http_zx },
                .{ .name = "standard", .module = http_standard },
            },
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/runtime/http/run_test.ts"));
    run.addFileInput(b.path("tests/runtime/http/application.ts"));
    run.addFileInput(b.path("tests/runtime/http/server.ts"));
    run.addFileArg(cli.namedLazyPath("zxc"));
    run.addDirectoryArg(b.path("tests/runtime/http/fixtures"));
    run.addArg(@tagName(optimize));
    step.dependOn(&run.step);

    return step;
}
