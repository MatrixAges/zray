const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const generated = b.option(std.Build.LazyPath, "generated", "Generated RX/ZX lint directory") orelse @panic("lint requires generated directory");

    const module = b.addModule("lint", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "dsl", .module = b.dependency("dsl", .{ .target = target, .optimize = optimize }).module("dsl") },
            .{ .name = "zx", .module = b.dependency("core", .{ .target = target, .optimize = optimize }).module("core") },
        },
    });

    module.addImport("lint_facade", b.createModule(.{
        .root_source_file = generated.path(b, "lint_facade.zig"),
        .target = target,
        .optimize = optimize,
    }));

    module.addImport("lint_cli_facade", b.createModule(.{
        .root_source_file = generated.path(b, "lint_cli_facade.zig"),
        .target = target,
        .optimize = optimize,
    }));

    const library = b.addLibrary(.{ .name = "zxc_lint", .root_module = module });

    b.installArtifact(library);
}
