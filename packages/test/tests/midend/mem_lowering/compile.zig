const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const paths = args[1..5];

    try emitZxFixture(init, "program.zx", @embedFile("fixtures/program.zx"), paths[0..2]);
    try emitZxFixture(init, "bench_entry.zx", @embedFile("fixtures/bench_entry.zx"), paths[2..4]);
}

fn emitZxFixture(
    init: std.process.Init,
    comptime name: []const u8,
    source: []const u8,
    paths: []const []const u8,
) !void {
    const allocator = init.arena.allocator();

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = name, .source = source },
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
