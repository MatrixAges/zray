const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    try @import("compile.zig").main(init);

    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "extended.zx", .source = @embedFile("fixtures/extended.zx") },
    }, .{ .entry = "extended.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print("extended.zx {d}..{d} {t}: {s}\n", .{ d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    const program = analysis.value.ir;

    if (try compiler.validateIr(allocator, program) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, program);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[5], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[6], .data = bundle.types });
}
