const std = @import("std");

pub fn create(b: *std.Build, compiler: *std.Build.Dependency, pkgs: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const core = b.dependency("core", .{ .target = target, .optimize = optimize });
    const files = b.addWriteFiles();
    _ = files.addCopyDirectory(b.path("src/arguments"), "", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.add("arguments/.keep", "");

    for ([_][2][]const u8{
        .{ "src/package/archive", "package/archive" },
        .{ "src/package/workspace", "package/workspace" },
        .{ "src/package/project", "package/project" },
        .{ "src/package/manifest", "package/manifest" },
        .{ "src/package/install", "package/install" },
        .{ "src/package/command", "package/command" },
        .{ "src/package/graph", "package/graph" },
        .{ "src/package/store", "store" },
        .{ "src/cli/native_sources", "native_sources" },
        .{ "src/cli/facade", "facade" },
        .{ "src/cli/library", "library" },
        .{ "src/cli/sources", "sources" },
        .{ "src/cli/toolchain", "toolchain" },
        .{ "src/cli/watch/driver", "driver" },
        .{ "src/cli/watch/observation", "observation" },
        .{ "src/cli/backend/source", "backend" },
        .{ "src/cli/rx/collection", "rx/collection" },
        .{ "src/cli/rx/preparation", "rx/preparation" },
        .{ "src/cli/rx/checking", "rx/checking" },
        .{ "src/cli/rx/execution", "rx/execution" },
        .{ "src/cli/compilation", "compilation" },
        .{ "src/cli/lint", "lint" },
        .{ "src/cli/configuration", "configuration" },
        .{ "src/cli/build/lru", "build_lru" },
        .{ "src/cli/build/workspace", "workspace_files" },
        .{ "src/cli/loop_copy", "loop_copy" },
        .{ "src/cli/build/observed", "observed_build" },
        .{ "src/cli/publication", "publication" },
        .{ "src/cli/build/dependencies", "backend_dependencies" },
        .{ "src/cli/build/command", "command" },
        .{ "src/cli/standard", "standard" },
        .{ "src/cli/project/scopes", "scopes" },
        .{ "src/cli/abi", "abi" },
    }) |dir| {
        _ = files.addCopyDirectory(b.path(dir[0]), dir[1], .{ .include_extensions = &.{ ".rx", ".zx" } });
    }

    for ([_][2][]const u8{
        .{ "src/cli/build/cache", "semantic_disk" },
        .{ "src/cli/watch/diagnostics", "watch_diagnostics" },
    }) |dir| {
        _ = files.addCopyDirectory(b.path(dir[0]), dir[1], .{ .include_extensions = &.{".zx"} });
    }

    const genz = b.dependency("genz", .{ .target = target, .optimize = optimize });
    const genz_source = genz.path("src");

    for ([_][]const u8{ "analysis/abi/view", "analysis/host/library", "ast/context", "ast/declarations", "ast/expressions", "ast/fields", "ast/snapshot", "ast/statements", "printer" }) |directory| {
        _ = files.addCopyDirectory(genz.path(b.fmt("src/{s}", .{directory})), b.fmt("genz/{s}", .{directory}), .{ .include_extensions = &.{ ".rx", ".zx" } });
    }

    for ([_][]const u8{
        "const.zx",
        "analysis/host/bindings/c_adapter.zx",
        "analysis/host/bindings/const.zx",
        "analysis/host/bindings/declare.zx",
        "analysis/host/bindings/model.zx",
        "analysis/native_namespaces/const.zx",
    }) |file| {
        _ = files.addCopyFile(genz_source.path(b, file), b.fmt("genz/{s}", .{file}));
    }

    _ = files.addCopyFile(compiler.namedLazyPath("ast_rows_interface"), "genz_rows/printer_rows.d.zx");
    _ = files.addCopyDirectory(core.path("src/row_buffer"), "core/row_buffer", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(core.path("src/native_module_table"), "core/native_module_table", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(core.path("src/external_table"), "core/external_table", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(core.path("src/bytes/index"), "core/bytes/index", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(core.path("src/store_table"), "core/store_table", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyFile(core.path("src/type_table/const.zx"), "core/type_table/const.zx");
    _ = files.addCopyDirectory(compiler.path("src/zx/modules/compiled/identity/aliases"), "compiler_rules/compiled/identity/aliases", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(compiler.path("src/inputs/snapshot"), "compiler_rules/inputs/snapshot", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyFile(compiler.path("src/inputs/file_versions/mark/mark.zx"), "compiler_rules/inputs/file_versions/mark/mark.zx");
    _ = files.addCopyDirectory(compiler.path("src/zx/modules/path"), "compiler_path", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(compiler.path("src/zx/modules/path"), "compiler_rules/path", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(compiler.path("src/zx/modules/project/target/scope"), "compiler_rules/project/target/scope", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyFile(compiler.namedLazyPath("memory_interface"), "memory/index.d.zx");
    _ = files.addCopyFile(compiler.namedLazyPath("memory_columns_interface"), "memory/columns.d.zx");

    for ([_][]const u8{ "graph", "install/archive", "lock", "metadata", "registry", "version", "workspace" }) |directory| {
        _ = files.addCopyDirectory(pkgs.path(b.fmt("src/{s}", .{directory})), b.fmt("package_rules/{s}", .{directory}), .{ .include_extensions = &.{ ".rx", ".zx" } });
    }

    for ([_][]const u8{ "const.zx", "ascii/const.zx", "bytes/borrow_text.zx", "bytes/map/capacity.zx", "column_view/byte.zx", "column_view/bool.zx", "column_view/u32.zx", "column_view/u64.zx", "column_view/referenced_bytes.zx" }) |file| {
        _ = files.addCopyFile(core.path(b.fmt("src/{s}", .{file})), b.fmt("core/{s}", .{file}));
    }

    _ = files.addCopyDirectory(core.path("src/column_view/list"), "core/column_view/list", .{ .include_extensions = &.{".zx"} });

    for ([_][]const u8{
        "compiled/constants/const.zx",
        "compiled/identity/declaration.zx",
        "compiled/identity/index.zx",
        "compiled/identity/native_name.zx",
        "compiled/identity/own_declaration.zx",
        "compiled/identity/scope.zx",
        "compiled/identity/standard.zx",
        "compiled/loading/selection/locate.zx",
        "project/target/const.zx",
        "project/target/direction.zx",
        "project/target/index.zx",
        "project/target/model.zx",
        "project/target/select.zx",
        "specifier/check.zx",
        "specifier/index.zx",
        "specifier/model.zx",
    }) |file| {
        _ = files.addCopyFile(compiler.path(b.fmt("src/zx/modules/{s}", .{file})), b.fmt("compiler_rules/{s}", .{file}));
    }

    for ([_][]const u8{ "contains.zx", "model.zx", "scoped.zx" }) |file| {
        _ = files.addCopyFile(compiler.path(b.fmt("src/backends/zig/source_abi/{s}", .{file})), b.fmt("compiler_rules/source_abi/{s}", .{file}));
    }

    const lint = compiler.module("lint").root_source_file.?.dirname();

    for ([_][]const u8{ "comments", "configuration/yaml", "spacing/boundary", "source" }) |directory| {
        _ = files.addCopyDirectory(lint.path(b, directory), b.fmt("lint_rules/{s}", .{directory}), .{ .include_extensions = &.{".zx"} });
    }

    const generated = generate(b, compiler, files, "build/pkg.yaml", "cli");
    const abi = b.createModule(.{ .root_source_file = generated.path(b, "types.zig"), .target = target, .optimize = optimize });

    const standard = b.addModule("artifact_io", .{
        .root_source_file = b.path("build/standard.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "cli_abi", .module = abi },
            .{ .name = "shared_standard", .module = compiler.module("generated_standard") },
            .{ .name = "zx", .module = compiler.module("compiler").import_table.get("zx").? },
        },
    });

    return b.addModule("cli_source", .{
        .root_source_file = generated.path(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = standard },
            .{ .name = "zxc_string", .module = compiler.module("generated_string") },
            .{ .name = "memory", .module = core.module("memory") },
            .{ .name = "memory/columns", .module = core.module("memory") },
        },
    });
}

pub fn store(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, core: *std.Build.Module, pkgs: *std.Build.Module, cli_source: *std.Build.Module) *std.Build.Module {
    const module = b.addModule("package_store", .{
        .root_source_file = b.path("src/package/store.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pkgs", .module = pkgs },
            .{ .name = "zx", .module = core },
            .{ .name = "cli_source", .module = cli_source },
            .{ .name = "cli_abi", .module = cli_source.import_table.get("zxc_abi").? },
        },
    });

    cli_source.addImport("package_extract_host", module);
    cli_source.addImport("package_cache_host", module);
    cli_source.addImport("package_download_host", module);

    return module;
}

pub fn observations(b: *std.Build, core: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, cli_source: *std.Build.Module) *std.Build.Module {
    const module = b.addModule("watch_inputs", .{
        .root_source_file = b.path("src/cli/watch/inputs.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "cli_abi", .module = cli_source.import_table.get("zxc_abi").? },
            .{ .name = "cli_source", .module = cli_source },
            .{ .name = "zx", .module = core },
        },
    });

    cli_source.addImport("snapshot_host", module);

    return module;
}

pub fn backend(b: *std.Build, core: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, cli_source: *std.Build.Module) *std.Build.Module {
    return b.addModule("backend_protocol", .{
        .root_source_file = b.path("src/cli/backend/protocol.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "cli_source", .module = cli_source },
            .{ .name = "zx", .module = core },
        },
    });
}

fn generate(b: *std.Build, compiler: *std.Build.Dependency, files: *std.Build.Step.WriteFile, manifest: []const u8, output: []const u8) std.Build.LazyPath {
    const run = std.Build.Step.Run.create(b, "generate CLI source modules");

    run.addFileArg2(compiler.namedLazyPath("source_generator"), .{ .make_absolute = true });
    run.setCwd(files.getDirectory());
    run.setEnvironmentVariable("ZXC_RESIDENT_GENERATOR", "0");
    run.addArg("--manifest");
    run.addFileArg2(files.addCopyFile(b.path(manifest), "pkg.yaml"), .{ .make_absolute = true });

    const generated = run.addOutputDirectoryArg(output);

    run.addDirectoryArg2(std.Build.LazyPath.cache_root.path(b, "cli-functions"), .{ .make_absolute = true });

    return generated;
}
