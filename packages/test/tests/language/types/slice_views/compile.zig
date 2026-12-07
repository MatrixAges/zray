const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    var zero_copy = try compiler.project.analyze(allocator, &.{
        .{ .path = "zero_copy.zx", .source = @embedFile("fixtures/zero_copy.zx") },
    }, .{
        .entry = "zero_copy.zx",
        .root_dir = "/project",
    });

    defer zero_copy.deinit();

    if (zero_copy.value == .diagnostic) {
        const d = zero_copy.value.diagnostic;

        std.debug.print("zero_copy diag: src_idx={?} span={d}..{d} {t}: {s}\n", .{ d.source_index, d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    try emit(init, zero_copy.value.ir, args[1..3]);

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = @embedFile("fixtures/main.zx") },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print("main diag: src_idx={?} span={d}..{d} {t}: {s}\n", .{ d.source_index, d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    try emit(init, analysis.value.ir, args[3..5]);

    var library = try compiler.library.link(allocator, &.{.{ .name = "run", .analysis = &analysis }});

    defer library.deinit();

    const bytes = try compiler.library.codec.encode(allocator, &library);

    defer allocator.free(bytes);

    var decoded = try compiler.library.codec.decode(allocator, bytes);

    defer decoded.deinit();

    try emit(init, try decoded.module(0), args[5..7]);
}

fn emit(init: std.process.Init, program: compiler.ir.Program, paths: []const []const u8) !void {
    const allocator = init.arena.allocator();

    if (try compiler.validateIr(allocator, program) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[0], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[1], .data = bundle.types });
}
