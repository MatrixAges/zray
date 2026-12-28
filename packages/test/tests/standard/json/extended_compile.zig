const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    try @import("compile.zig").main(init);

    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    try emitFixture(init, "extended.zx", args[5..7]);
    try emitFixture(init, "conformance.zx", args[7..9]);
    try emitTypedPilot(init, args[9..11]);
}

fn emitTypedPilot(init: std.process.Init, paths: []const []const u8) !void {
    const allocator = init.arena.allocator();

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "typed_pilot.zx", .source = @embedFile("fixtures/typed_pilot.zx") },
        .{ .path = "typed_pilot_models.zx", .source = @embedFile("fixtures/typed_pilot_models.zx") },
    }, .{ .entry = "typed_pilot.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print("typed_pilot.zx {d}..{d} {t}: {s}\n", .{ d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    const program = analysis.value.ir;

    if (try compiler.validateIr(allocator, program) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[0], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[1], .data = bundle.types });
}

fn emitFixture(init: std.process.Init, comptime name: []const u8, paths: []const []const u8) !void {
    const allocator = init.arena.allocator();

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = name, .source = @embedFile("fixtures/" ++ name) },
    }, .{ .entry = name, .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print(name ++ " {d}..{d} {t}: {s}\n", .{ d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    const program = analysis.value.ir;

    if (try compiler.validateIr(allocator, program) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[0], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[1], .data = bundle.types });
}
