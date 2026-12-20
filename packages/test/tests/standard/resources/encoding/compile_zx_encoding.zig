const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "std/src/encoding_std/__test_bridge.zx", .source = @embedFile("zx_encoding_bridge.zx") },
    }, .{
        .entry = "std/src/encoding_std/__test_bridge.zx",
        .root_dir = "/project",
        .package_scopes = &.{.{ .root = "/project/std/src/encoding_std", .packages = &.{} }},
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        const d = analysis.value.diagnostic;

        std.debug.print("src_idx={?} span={d}..{d} {t}: {s}\n", .{ d.source_index, d.span.start, d.span.end, d.code, d.message });

        return error.InvalidAnalysis;
    }

    if (try compiler.validateIr(allocator, analysis.value.ir) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, analysis.value.ir);

    defer bundle.deinit(allocator);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[1], .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = bundle.types });
}
