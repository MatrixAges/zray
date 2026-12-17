const std = @import("std");
const builtin = @import("builtin");

const Module = struct {
    specifier: []const u8,
    kind: []const u8 = "interface",
    path: []const u8 = "",
    fragments: []const []const u8 = &.{},
    module: []const u8 = "",
    namespace: []const []const u8 = &.{},
    implementation_path: []const u8 = "",
    root: []const u8 = "",
    entry: []const u8 = "",
};

const Entry = struct {
    specifier: []const u8,
    path: []const u8,
    source: []const u8,
    text: ?[]const u8 = null,
    module: []const u8,
    namespace: []const []const u8,
    implementation_path: []const u8,
};

pub const Modules = struct {
    interfaces: *std.Build.Module,
    sources: *std.Build.Module,
};

pub fn create(b: *std.Build, generator: *std.Build.Step.Compile) Modules {
    return generate(b, generator) catch @panic("unable to package standard module declarations");
}

fn generate(b: *std.Build, generator: *std.Build.Step.Compile) !Modules {
    const standard = b.dependency("zxc_std", .{});

    b.dependOnFileContents(standard.path("modules.json"));

    const manifest_path = try standard.builder.root.joinString(b.allocator, "modules.json");
    const manifest = try std.Io.Dir.cwd().readFileAlloc(b.graph.io, manifest_path, b.allocator, .limited(1024 * 1024));
    const modules = try std.json.parseFromSliceLeaky([]const Module, b.allocator, manifest, .{});
    const files = b.addWriteFiles();
    const src_files = b.addWriteFiles();
    var entries: std.ArrayList(Entry) = .empty;
    var source_modules: std.ArrayList(Module) = .empty;

    for (modules, 0..) |module, index| {
        if (std.mem.eql(u8, module.kind, "source")) {
            try source_modules.append(b.allocator, module);

            continue;
        }

        const destination = b.fmt("interfaces/{d}.d.zx", .{index});
        const text = try fragments(b, module);

        if (text == null) _ = files.addCopyFile(standard.path(module.path), destination);

        try entries.append(b.allocator, .{
            .specifier = module.specifier,
            .path = if (text == null) b.fmt("std/{s}", .{module.path}) else module.specifier,
            .source = destination,
            .text = text,
            .module = module.module,
            .namespace = module.namespace,
            .implementation_path = module.implementation_path,
        });
    }

    std.mem.sort(Module, source_modules.items, {}, struct {
        fn lt(_: void, a: Module, z: Module) bool {
            return std.mem.order(u8, a.specifier, z.specifier) == .lt;
        }
    }.lt);

    var bundle: std.ArrayList(u8) = .empty;
    var catalog: std.Io.Writer.Allocating = .init(b.allocator);

    try catalog.writer.writeAll(
        \\pub const compressed_sources = @embedFile("bundle.z");
        \\pub const Entry = struct {
        \\    specifier: []const u8, path: []const u8, module: []const u8,
        \\    implementation_path: []const u8, offset: usize, len: usize,
        \\};
        \\pub const modules = [_]Entry{
        \\
    );

    for (source_modules.items) |module| {
        try collectSourceModule(b, standard, module, &bundle, &catalog.writer);
    }

    try catalog.writer.print("}};\npub const uncompressed_len: usize = {d};\n", .{bundle.items.len});

    const flate = std.compress.flate;
    const window = try b.allocator.alloc(u8, flate.max_window_len);
    var compressed = try std.Io.Writer.Allocating.initCapacity(b.allocator, 4096);
    var compressor = try flate.Compress.init(&compressed.writer, window, .raw, .level_9);

    try compressor.writer.writeAll(bundle.items);
    try compressor.finish();

    _ = src_files.add("bundle.z", compressed.written());

    return .{
        .interfaces = try renderCatalog(b, generator, files, entries.items, "interfaces"),
        .sources = b.createModule(.{ .root_source_file = src_files.add("catalog.zig", catalog.written()) }),
    };
}

fn collectSourceModule(
    b: *std.Build,
    standard: *std.Build.Dependency,
    module: Module,
    bundle: *std.ArrayList(u8),
    catalog: *std.Io.Writer,
) !void {
    const abs_root = try standard.builder.root.joinString(b.allocator, module.root);
    var dir = try std.Io.Dir.cwd().openDir(b.graph.io, abs_root, .{ .iterate = true });

    defer dir.close(b.graph.io);

    var walker = try dir.walk(b.allocator);

    defer walker.deinit();

    var rel_paths: std.ArrayList([]const u8) = .empty;

    while (try walker.next(b.graph.io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".zx") and !std.mem.endsWith(u8, entry.path, ".rx")) continue;

        const duped = try b.allocator.dupe(u8, entry.path);

        if (builtin.os.tag == .windows) {
            for (duped) |*ch| {
                if (ch.* == '\\') ch.* = '/';
            }
        }

        try rel_paths.append(b.allocator, duped);
    }

    std.mem.sort([]const u8, rel_paths.items, {}, struct {
        fn lt(_: void, lhs: []const u8, rhs: []const u8) bool {
            return std.mem.order(u8, lhs, rhs) == .lt;
        }
    }.lt);

    const module_entry = b.fmt("std/{s}", .{module.entry});
    const impl_root = b.fmt("std/{s}", .{module.root});

    for (rel_paths.items) |walked_path| {
        const rel_in_pkg = b.fmt("{s}/{s}", .{ module.root, walked_path });

        b.dependOnFileContents(standard.path(rel_in_pkg));

        const bytes = try dir.readFileAlloc(b.graph.io, walked_path, b.allocator, .unlimited);

        defer b.allocator.free(bytes);

        try catalog.print(
            "    .{{ .specifier = \"{f}\", .path = \"std/{f}\", .module = \"{f}\", " ++
                ".implementation_path = \"{f}\", .offset = {d}, .len = {d} }},\n",
            .{
                std.zig.fmtString(module.specifier), std.zig.fmtString(rel_in_pkg),
                std.zig.fmtString(module_entry),     std.zig.fmtString(impl_root),
                bundle.items.len,                    bytes.len,
            },
        );

        try bundle.appendSlice(b.allocator, bytes);
    }
}

fn renderCatalog(
    b: *std.Build,
    generator: *std.Build.Step.Compile,
    files: *std.Build.Step.WriteFile,
    entries: []const Entry,
    label: []const u8,
) !*std.Build.Module {
    const inputs = b.addWriteFiles();
    const run = b.addRunArtifact(generator);
    const json_name = b.fmt("{s}_catalog.json", .{label});
    const zig_name = b.fmt("{s}_catalog.zig", .{label});

    run.addArg("--catalog");
    run.addFileArg(inputs.add(json_name, try std.json.Stringify.valueAlloc(b.allocator, entries, .{})));

    const generated = run.addOutputFileArg(zig_name);

    return b.createModule(.{ .root_source_file = files.addCopyFile(generated, "catalog.zig") });
}

fn fragments(b: *std.Build, module: Module) !?[]const u8 {
    if (module.fragments.len == 0) return null;

    var source: std.ArrayList(u8) = .empty;
    const paths = try b.allocator.alloc([]const u8, module.fragments.len + 1);

    paths[0] = module.path;

    @memcpy(paths[1..], module.fragments);

    for (paths) |path| {
        const standard = b.dependency("zxc_std", .{});

        b.dependOnFileContents(standard.path(path));

        const absolute = try standard.builder.root.joinString(b.allocator, path);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(b.graph.io, absolute, b.allocator, .unlimited);

        try source.appendSlice(b.allocator, bytes);
        try source.append(b.allocator, '\n');
    }

    return try source.toOwnedSlice(b.allocator);
}
