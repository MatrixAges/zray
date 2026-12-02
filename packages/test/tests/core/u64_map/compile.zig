const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const source_path = args[1];
    const types_path = args[2];
    const core_root = args[3];
    var dir = try std.Io.Dir.cwd().openDir(init.io, core_root, .{});

    defer dir.close(init.io);

    const paths = [_][]const u8{
        "const.zx",
        "u64_map/const.zx",
        "u64_map/model.zx",
        "u64_map/init.zx",
        "u64_map/probe.zx",
        "u64_map/grow.zx",
        "u64_map/find.zx",
        "u64_map/put.zx",
        "u64_map/remove.zx",
        "u64_map/index.zx",
    };

    var sources = std.ArrayList(compiler.project.Source).empty;

    try sources.append(allocator, .{ .path = "/project/main.zx", .source = @embedFile("fixtures/main.zx") });

    for (paths) |rel| {
        try sources.append(allocator, .{
            .path = try std.fmt.allocPrint(allocator, "/core/{s}", .{rel}),
            .source = try dir.readFileAlloc(init.io, rel, allocator, .limited(1024 * 1024)),
        });
    }

    var analysis = try compiler.project.analyze(std.heap.page_allocator, sources.items, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .packages = &.{
            .{ .specifier = "core/u64_map", .entry = "/core/u64_map/index.zx" },
            .{ .specifier = "core/const", .entry = "/core/const.zx" },
        },
    });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) {
        std.debug.print("{t}: {s}\n", .{ analysis.value.diagnostic.code, analysis.value.diagnostic.message });

        return error.InvalidAnalysis;
    }

    if (try compiler.validateIr(allocator, analysis.value.ir) != null) return error.InvalidIr;

    const bundle = try compiler.zig.emitBundle(allocator, analysis.value.ir);

    defer bundle.deinit(allocator);

    try checkShape(bundle.source);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = source_path, .data = bundle.source });
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = types_path, .data = bundle.types });
}

fn checkShape(source: []const u8) !void {
    if (std.mem.indexOf(u8, source, ".exclusive") == null) return error.MissingExclusiveOwnership;
}
