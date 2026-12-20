const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    _ = b.addModule("resources", .{ .root_source_file = b.path("src/resources.zig"), .target = target, .optimize = optimize });
}
