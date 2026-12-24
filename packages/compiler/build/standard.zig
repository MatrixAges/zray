const std = @import("std");
const builtin = @import("builtin");

const Module = struct {
    bootstrap: bool = false,
    bundle: bool = false,
    internal: bool = false,
    internal_exports: []const []const u8 = &.{},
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
    var restricted: std.ArrayList([]const u8) = .empty;
    var owners: std.ArrayList([]const u8) = .empty;
    var names: std.ArrayList([]const u8) = .empty;

    for (modules, 0..) |module, index| {
        if (module.internal) try restricted.append(b.allocator, module.specifier);

        for (module.internal_exports) |name| {
            try owners.append(b.allocator, module.specifier);
            try names.append(b.allocator, name);
        }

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

    var collected_modules: std.ArrayList(CollectedModule) = .empty;
    var bootstrap_modules: std.ArrayList(CollectedModule) = .empty;

    for (source_modules.items) |module| {
        const collected = try collectSourceModule(b, standard, module);

        try collected_modules.append(b.allocator, collected);

        if (module.bootstrap) {
            try bootstrap_modules.append(b.allocator, collected);
        }
    }

    if (bootstrap_modules.items.len == 0) return error.MissingBootstrapStdModule;

    const visibility = b.addOptions();

    visibility.addOption([]const []const u8, "modules", restricted.items);
    visibility.addOption([]const []const u8, "owners", owners.items);
    visibility.addOption([]const []const u8, "names", names.items);

    _ = src_files.addCopyFile(visibility.getOutput(), "visibility.zig");

    var catalog: std.Io.Writer.Allocating = .init(b.allocator);

    try catalog.writer.writeAll(
        \\pub const visibility = @import("visibility.zig");
        \\pub const ModuleMeta = struct {
        \\    specifier: []const u8,
        \\    module: []const u8,
        \\    implementation_path: []const u8,
        \\    bundle: bool,
        \\    deps_mask: u64,
        \\};
        \\pub const Entry = struct {
        \\    path: []const u8,
        \\    module_idx: u16,
        \\    offset: u32,
        \\    len: u32,
        \\};
        \\
    );

    try writeCatalogNamespace(b, src_files, &catalog.writer, "full", "bundle.z", collected_modules.items);
    try writeCatalogNamespace(b, src_files, &catalog.writer, "bootstrap", "bundle_bootstrap.z", bootstrap_modules.items);

    return .{
        .interfaces = try renderCatalog(b, generator, files, entries.items, "interfaces"),
        .sources = b.createModule(.{ .root_source_file = src_files.add("catalog.zig", catalog.written()) }),
    };
}

const CollectedFile = struct {
    rel_in_pkg: []const u8,
    bytes: []const u8,
};

const CollectedModule = struct {
    specifier: []const u8,
    module_entry: []const u8,
    impl_root: []const u8,
    bundle: bool,
    files: []const CollectedFile,
};

fn collectSourceModule(
    b: *std.Build,
    standard: *std.Build.Dependency,
    module: Module,
) !CollectedModule {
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

    const files = try b.allocator.alloc(CollectedFile, rel_paths.items.len);

    for (rel_paths.items, files) |walked_path, *slot| {
        const rel_in_pkg = b.fmt("{s}/{s}", .{ module.root, walked_path });

        b.dependOnFileContents(standard.path(rel_in_pkg));

        slot.* = .{
            .rel_in_pkg = rel_in_pkg,
            .bytes = try dir.readFileAlloc(b.graph.io, walked_path, b.allocator, .unlimited),
        };
    }

    return .{
        .specifier = module.specifier,
        .module_entry = b.fmt("std/{s}", .{module.entry}),
        .impl_root = b.fmt("std/{s}", .{module.root}),
        .bundle = module.bundle,
        .files = files,
    };
}

fn computeDepsMasks(allocator: std.mem.Allocator, modules: []const CollectedModule) ![]u64 {
    if (modules.len > 64) return error.TooManyStdModules;

    const masks = try allocator.alloc(u64, modules.len);

    for (modules, 0..) |module, i| {
        var mask: u64 = @as(u64, 1) << @intCast(i);

        for (module.files) |file| {
            var lines = std.mem.splitScalar(u8, file.bytes, '\n');

            while (lines.next()) |line| {
                const trimmed = std.mem.trimStart(u8, line, " \t\r");

                if (std.mem.startsWith(u8, trimmed, "//")) continue;

                var pos: usize = 0;

                while (std.mem.indexOfPos(u8, trimmed, pos, "\"std:")) |idx| {
                    const end = std.mem.indexOfScalarPos(u8, trimmed, idx + 1, '"') orelse break;

                    for (modules, 0..) |other, j| if (std.mem.eql(u8, trimmed[idx + 1 .. end], other.specifier)) { mask |= @as(u64, 1) << @intCast(j); };

                    pos = end + 1;
                }
            }
        }

        masks[i] = mask;
    }

    for (0..modules.len) |k| for (masks) |*m| if ((m.* & (@as(u64, 1) << @intCast(k))) != 0) { m.* |= masks[k]; };

    return masks;
}

fn writeCatalogNamespace(
    b: *std.Build,
    src_files: *std.Build.Step.WriteFile,
    catalog: *std.Io.Writer,
    namespace_name: []const u8,
    bundle_name: []const u8,
    collected_modules: []const CollectedModule,
) !void {
    if (collected_modules.len > std.math.maxInt(u16)) return error.CatalogOverflow;

    const masks = try computeDepsMasks(b.allocator, collected_modules);
    var bundle: std.ArrayList(u8) = .empty;

    try catalog.print(
        \\pub const {s} = struct {{
        \\    pub const compressed_sources = @embedFile("{s}");
        \\    pub const module_metas = [_]ModuleMeta{{
        \\
    , .{ namespace_name, bundle_name });

    for (collected_modules, masks) |module, deps_mask| {
        try catalog.print(
            "        .{{ .specifier = \"{f}\", .module = \"{f}\", .implementation_path = \"{f}\", .bundle = {}, .deps_mask = 0x{x} }},\n",
            .{
                std.zig.fmtString(module.specifier),
                std.zig.fmtString(module.module_entry),
                std.zig.fmtString(module.impl_root),
                module.bundle,
                deps_mask,
            },
        );
    }

    try catalog.writeAll(
        \\    };
        \\    pub const modules = [_]Entry{
        \\
    );

    for (collected_modules, 0..) |module, meta_idx| {
        for (module.files) |file| {
            const offset = std.math.cast(u32, bundle.items.len) orelse return error.CatalogOverflow;
            const len = std.math.cast(u32, file.bytes.len) orelse return error.CatalogOverflow;

            try catalog.print(
                "        .{{ .path = \"std/{f}\", .module_idx = {d}, .offset = {d}, .len = {d} }},\n",
                .{ std.zig.fmtString(file.rel_in_pkg), meta_idx, offset, len },
            );

            try bundle.appendSlice(b.allocator, file.bytes);
        }
    }

    try catalog.print(
        \\    }};
        \\    pub const uncompressed_len: usize = {d};
        \\}};
        \\
    , .{bundle.items.len});

    _ = src_files.add(bundle_name, try compressBundle(b, bundle.items));
}

fn compressBundle(b: *std.Build, bytes: []const u8) ![]const u8 {
    const flate = std.compress.flate;
    const window = try b.allocator.alloc(u8, flate.max_window_len);
    var compressed = try std.Io.Writer.Allocating.initCapacity(b.allocator, 4096);
    var compressor = try flate.Compress.init(&compressed.writer, window, .raw, .level_9);

    try compressor.writer.writeAll(bytes);
    try compressor.finish();

    return compressed.written();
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
