const std = @import("std");

const generated_rules = [_][]const u8{
    "lint_layout",
    "lint_rx",
    "lint_config",
    "lint_source",
    "naming",
    "condition_policy",
    "loop_postfix",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const generated = b.option(std.Build.LazyPath, "generated", "Generated RX/ZX lint directory");
    const directory = generated orelse @panic("lint requires generated directory");

    const module = b.addModule("lint", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "dsl", .module = b.dependency("dsl", .{ .target = target, .optimize = optimize }).module("dsl") },
            .{ .name = "zx", .module = b.dependency("core", .{ .target = target, .optimize = optimize }).module("core") },
        },
    });

    for (generated_rules) |name| {
        module.addImport(name, b.createModule(.{
            .root_source_file = directory.path(b, b.fmt("{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
        }));
    }

    const library = b.addLibrary(.{ .name = "zxc_lint", .root_module = module });

    b.installArtifact(library);
}
