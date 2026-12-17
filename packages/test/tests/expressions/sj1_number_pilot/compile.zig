const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    try emit(init, args[1..3], &.{ source("sj1_ops.zx"), source("folded.zx") });

    try emit(init, args[3..5], &.{
        source("parse_number.zx"),
        source("eisel_lemire.zx"),
        source("power_of_ten.zx"),
        source("tables.zx"),
        source("power_words_0.zx"),
        source("power_words_1.zx"),
        source("power_words_2.zx"),
        source("power_words_3.zx"),
        source("power_words_4.zx"),
    });
}

fn source(comptime path: []const u8) compiler.project.Source {
    return .{ .path = path, .source = @embedFile(path) };
}

fn emit(init: std.process.Init, paths: []const []const u8, sources: []const compiler.project.Source) !void {
    const allocator = init.arena.allocator();

    var analysis = try compiler.project.analyze(allocator, sources, .{
        .entry = sources[0].path,
        .root_dir = "/project",
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print("{s} src_idx={?} span={d}..{d} {t}: {s}\n", .{ sources[0].path, d.source_index, d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    const program = analysis.value.ir;

    if (try compiler.validateIr(allocator, program) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[0], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = paths[1], .data = bundle.types });
}
