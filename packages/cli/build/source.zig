const std = @import("std");

pub fn create(b: *std.Build, compiler: *std.Build.Dependency, pkgs: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const core = b.dependency("core", .{ .target = target, .optimize = optimize });
    const files = b.addWriteFiles();
    _ = files.addCopyDirectory(b.path("src/arguments"), "arguments", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/package/archive"), "archive", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/package/workspace"), "workspace", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/package/project"), "package_project", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/package/manifest"), "package_manifest", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/package/install"), "package_install", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/package/command"), "package_command", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/package/graph"), "package_graph", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/package/store"), "store", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/native_sources"), "native_sources", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/library"), "library", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/sources"), "sources", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/toolchain"), "toolchain", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/watch/driver"), "driver", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/watch/observation"), "observation", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/backend/source"), "backend_source", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/rx/collection"), "rx_collection", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/rx/preparation"), "rx_preparation", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/rx/checking"), "rx_checking", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/rx/execution"), "rx_execution", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/compilation"), "compilation", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/lint"), "lint_workflow", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/configuration"), "configuration_workflow", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/build/cache"), "semantic_disk", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(b.path("src/cli/build/lru"), "build_lru", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/build/workspace"), "workspace_files", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/loop_copy"), "loop_copy", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/build/observed"), "observed_build", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/publication"), "publication", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/build/dependencies"), "backend_dependencies", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/build/command"), "command", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/watch/diagnostics"), "watch_diagnostics", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyDirectory(b.path("src/cli/standard"), "standard", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/project/scopes"), "scopes", .{ .include_extensions = &.{ ".rx", ".zx" } });
    _ = files.addCopyDirectory(b.path("src/cli/abi"), "abi", .{ .include_extensions = &.{ ".rx", ".zx" } });
    const genz = b.dependency("genz", .{ .target = target, .optimize = optimize });
    const genz_source = genz.path("src");

    for ([_][]const u8{ "analysis/abi/view", "analysis/host/library", "printer" }) |directory| {
        _ = files.addCopyDirectory(genz.path(b.fmt("src/{s}", .{directory})), b.fmt("genz/{s}", .{directory}), .{ .include_extensions = &.{ ".rx", ".zx" } });
    }

    for ([_][]const u8{
        "const.zx",
        "analysis/host/bindings/c_adapter.zx",
        "analysis/host/bindings/const.zx",
        "analysis/host/bindings/declare.zx",
        "analysis/host/bindings/model.zx",
        "analysis/native_namespaces/const.zx",
        "ast/context/boolean.zx",
        "ast/context/builtin.zx",
        "ast/context/call.zx",
        "ast/context/field.zx",
        "ast/context/identifier.zx",
        "ast/context/initialize.zx",
        "ast/context/method.zx",
        "ast/context/model.zx",
        "ast/context/object.zx",
        "ast/context/path.zx",
        "ast/context/pointer.zx",
        "ast/context/primitive.zx",
        "ast/context/text.zx",
        "ast/declarations/constants.zx",
        "ast/declarations/empty.zx",
        "ast/declarations/function.zx",
        "ast/declarations/model.zx",
        "ast/declarations/table/constant.zx",
        "ast/declarations/table/create.zx",
        "ast/declarations/table/function.zx",
        "ast/declarations/table/model.zx",
        "ast/expressions/builtin.zx",
        "ast/expressions/call.zx",
        "ast/expressions/catch.zx",
        "ast/expressions/empty.zx",
        "ast/expressions/fallible.zx",
        "ast/expressions/field.zx",
        "ast/expressions/forms/empty.zx",
        "ast/expressions/forms/model.zx",
        "ast/expressions/header.zx",
        "ast/expressions/identifier.zx",
        "ast/expressions/model.zx",
        "ast/expressions/named.zx",
        "ast/expressions/namespace.zx",
        "ast/expressions/object.zx",
        "ast/expressions/wrapper.zx",
        "ast/fields/append.zx",
        "ast/fields/empty.zx",
        "ast/fields/model.zx",
        "ast/snapshot/empty_declarations.zx",
        "ast/snapshot/empty_expressions.zx",
        "ast/snapshot/empty_statements.zx",
        "ast/snapshot/expressions.zx",
        "ast/statements/builder/binding.zx",
        "ast/statements/builder/close.zx",
        "ast/statements/builder/evaluate.zx",
        "ast/statements/builder/header.zx",
        "ast/statements/builder/initialize.zx",
        "ast/statements/builder/model.zx",
        "ast/statements/builder/publish.zx",
        "ast/statements/empty.zx",
        "ast/statements/model.zx",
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

    for ([_][]const u8{ "snapshot/resident.zx", "snapshot/age.zx", "snapshot/const.zx", "snapshot/timestamp_order.zx", "file_versions/mark.zx" }) |file|
        _ = files.addCopyFile(compiler.path(b.fmt("src/inputs/{s}", .{file})), b.fmt("compiler_rules/inputs/{s}", .{file}));

    _ = files.addCopyDirectory(compiler.path("src/zx/modules/path"), "compiler_path", .{ .include_extensions = &.{".zx"} });
    _ = files.addCopyFile(compiler.namedLazyPath("memory_interface"), "memory/index.d.zx");
    _ = files.addCopyFile(compiler.namedLazyPath("memory_columns_interface"), "memory/columns.d.zx");

    for ([_][]const u8{ "graph", "install/archive", "lock", "metadata", "registry", "version", "workspace" }) |directory| {
        _ = files.addCopyDirectory(pkgs.path(b.fmt("src/{s}", .{directory})), b.fmt("package_rules/{s}", .{directory}), .{ .include_extensions = &.{ ".rx", ".zx" } });
    }

    for ([_][]const u8{ "const.zx", "ascii/const.zx", "bytes/borrow_text.zx", "bytes/read_u64.zx", "bytes/map/capacity.zx", "column_view/byte.zx", "column_view/bool.zx", "column_view/u32.zx", "column_view/u64.zx", "column_view/referenced_bytes.zx", "column_view/list.zx", "column_view/list/byte.zx", "column_view/list/bool.zx" }) |file| {
        _ = files.addCopyFile(core.path(b.fmt("src/{s}", .{file})), b.fmt("core/{s}", .{file}));
    }

    for ([_][]const u8{
        "compiled/const.zx",
        "compiled/identity/declaration.zx",
        "compiled/identity/native_name.zx",
        "compiled/identity/own_declaration.zx",
        "compiled/identity/scope.zx",
        "compiled/identity/standard.zx",
        "compiled/loading/selection/locate.zx",
        "path/const.zx",
        "path/directory.zx",
        "path/directory_entry.zx",
        "path/trim_directory.zx",
        "project/target/model.zx",
        "project/target/select.zx",
        "project/target/scope/check.zx",
        "project/target/scope/contains.zx",
        "project/target/scope/owner.zx",
        "specifier/check.zx",
        "specifier/model.zx",
    }) |file| {
        _ = files.addCopyFile(compiler.path(b.fmt("src/zx/modules/{s}", .{file})), b.fmt("compiler_rules/{s}", .{file}));
    }

    for ([_][]const u8{ "contains.zx", "model.zx", "scoped.zx" }) |file| {
        _ = files.addCopyFile(compiler.path(b.fmt("src/backends/zig/source_abi/{s}", .{file})), b.fmt("compiler_rules/source_abi/{s}", .{file}));
    }

    const lint = compiler.module("lint").root_source_file.?.dirname();

    for ([_][]const u8{ "configuration/yaml", "spacing/boundary", "source" }) |directory| {
        _ = files.addCopyDirectory(lint.path(b, directory), b.fmt("lint_rules/{s}", .{directory}), .{ .include_extensions = &.{".zx"} });
    }

    const generated = generate(b, compiler, files, "build/source.json", "cli");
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
    run.addFileArg2(files.addCopyFile(b.path(manifest), "manifest.json"), .{ .make_absolute = true });

    const generated = run.addOutputDirectoryArg(output);

    run.addDirectoryArg2(std.Build.LazyPath.cache_root.path(b, "cli-functions"), .{ .make_absolute = true });

    return generated;
}
