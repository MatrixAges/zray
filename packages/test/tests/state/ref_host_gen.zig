const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const ProjectSource = std.meta.Elem(@FieldType(rx_analysis.project.Options, "sources"));

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer arena.deinit();

    const alloc = arena.allocator();
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const out_dir = args[1];
    const db_d = try std.Io.Dir.cwd().readFileAlloc(init.io, "db.d.zx", alloc, .limited(64 * 1024));
    const ui_d = try std.Io.Dir.cwd().readFileAlloc(init.io, "ui.d.zx", alloc, .limited(64 * 1024));
    const main_rx = try std.Io.Dir.cwd().readFileAlloc(init.io, "main.rx", alloc, .limited(64 * 1024));
    const db_state = try std.Io.Dir.cwd().readFileAlloc(init.io, "db.state.zx", alloc, .limited(64 * 1024));
    const use_zx = try std.Io.Dir.cwd().readFileAlloc(init.io, "use.zx", alloc, .limited(64 * 1024));
    var parsed = try rx.parseXml(alloc, main_rx);

    defer parsed.deinit();

    const sources = [_]ProjectSource{
        .{ .path = "db.state.zx", .source = db_state },
        .{ .path = "use.zx", .source = use_zx },
    };

    var res = try rx_analysis.project.infer(alloc, .{
        .entry = "main.rx",
        .modules = &.{.{ .path = "main.rx", .node = parsed.value.node }},
        .sources = &sources,
        .project = .{ .entry = "", .native_interfaces = &.{
            .{ .specifier = "zig:db", .path = "db.d.zx", .source = db_d, .module = "db" },
            .{ .specifier = "zig:ui", .path = "ui.d.zx", .source = ui_d, .module = "ui" },
        } },
    });

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print("ref_host_gen diagnostic ({s}): {s}\n", .{ res.value.diagnostic.code, res.value.diagnostic.message });

        return error.InferFailed;
    }

    const contract = res.value.contract;
    var analyzed = compiler.AnalysisResult{ .arena = std.heap.ArenaAllocator.init(alloc), .value = .{ .ir = contract.program }, .nominal_types = contract.nominal_types };

    defer analyzed.deinit();

    var bundle = try compiler.zig.emitModules(alloc, &analyzed);

    defer bundle.deinit();

    const initializers = try rx_analysis.store.collectInitializers(alloc, contract.store_definitions, &contract.program, &.{});

    try compiler.zig.store_initializers.append(&bundle, .{ .analysis = &analyzed, .borrowed_initializers = initializers });
    try compiler.zig.state.append(&bundle, .{ .analysis = &analyzed });

    var dir = try std.Io.Dir.cwd().createDirPathOpen(init.io, out_dir, .{});

    defer dir.close(init.io);

    try dir.writeFile(init.io, .{ .sub_path = "application.zig", .data = bundle.entry.source });
    try dir.writeFile(init.io, .{ .sub_path = "types.zig", .data = bundle.types });

    var manifest: std.ArrayList(u8) = .empty;

    for (bundle.entry.imports) |imp| try manifest.print(alloc, "entry\t{s}\n", .{imp});

    for (bundle.modules) |mod| {
        const fname = try std.fmt.allocPrint(alloc, "{s}.zig", .{mod.name});

        try dir.writeFile(init.io, .{ .sub_path = fname, .data = mod.source });
        for (mod.imports) |imp| try manifest.print(alloc, "{s}\t{s}\n", .{ mod.name, imp });
        try manifest.print(alloc, "mod\t{s}\n", .{mod.name});
    }

    try dir.writeFile(init.io, .{ .sub_path = "manifest.tsv", .data = manifest.items });
}
