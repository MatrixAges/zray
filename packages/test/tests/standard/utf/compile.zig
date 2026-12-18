const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const name = "program.zx";
    const paths = args[1..3];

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
