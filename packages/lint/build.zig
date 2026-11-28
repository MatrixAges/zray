const std = @import("std");

const seed_rules = .{
    .naming = "bootstrap/naming.zig",
    .condition_policy = "bootstrap/condition_policy.zig",
    .loop_postfix = "bootstrap/loop_postfix.zig",
};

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
    const seed = b.option(bool, "seed", "Use the initial Zig lint implementations") orelse false;
    const generated = b.option(std.Build.LazyPath, "generated", "Generated RX/ZX lint directory");
    const options = b.addOptions();

    options.addOption(bool, "seed", seed);

    if (seed and generated != null) @panic("seed lint cannot use generated rules");
    if (!seed and generated == null) @panic("lint requires generated directory; seed is only for bootstrap");

    const module = b.addModule("lint", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "dsl", .module = b.dependency("dsl", .{ .target = target, .optimize = optimize }).module("dsl") },
            .{ .name = "zx", .module = b.dependency("core", .{ .target = target, .optimize = optimize }).module("core") },
        },
    });

    module.addOptions("lint_options", options);

    if (generated) |directory| {
        for (generated_rules) |name| {
            module.addImport(name, b.createModule(.{
                .root_source_file = directory.path(b, b.fmt("{s}.zig", .{name})),
                .target = target,
                .optimize = optimize,
            }));
        }
    } else {
        inline for (@typeInfo(@TypeOf(seed_rules)).@"struct".field_names) |name| {
            module.addImport(name, b.createModule(.{
                .root_source_file = b.path(@field(seed_rules, name)),
                .target = target,
                .optimize = optimize,
            }));
        }
    }

    const library = b.addLibrary(.{ .name = "zxc_lint", .root_module = module });

    b.installArtifact(library);
}
