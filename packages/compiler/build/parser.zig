const std = @import("std");
const manifest = @import("generation_manifest.zig");
const entries = @import("entries.zig");
const source_graph = @import("source_graph/root.zig");
const memory_columns = "memory/columns";
const lowering_declarations = "analysis/expressions/evaluate/";
pub const Sources = struct { partition_tool: std.Build.LazyPath, standard_abi: std.Build.LazyPath, main: std.Build.LazyPath, execution: std.Build.LazyPath, io: std.Build.LazyPath, host: std.Build.LazyPath };

fn formatPackageYaml(allocator: std.mem.Allocator, set: entries.Set, directories: []const []const u8, interfaces: []const manifest.Interface) ![]const u8 {
    var yaml: std.ArrayList(u8) = .empty;

    try yaml.print(allocator, "name: zxc-compiler-{s}\nversion: 0.1.0\nprivate: true\n\nexports:\n", .{@tagName(set)});

    for (entries.of(set)) |entry| {
        try yaml.print(allocator, "  ./{s}: {s}\n", .{ entry.name, entry.path });
    }

    try yaml.appendSlice(allocator, "\ndependencies:\n");

    for ([_][]const u8{ "lint", "core", "genz" }, directories[1..], 1..) |name, dir, index| {
        if (set == .host and index == 1) continue;

        const requirement = try std.mem.concat(allocator, u8, &.{ "workspace:", dir });

        try yaml.print(allocator, "  {s}: {s}\n", .{ name, try std.json.Stringify.valueAlloc(allocator, requirement, .{}) });
    }

    try yaml.appendSlice(allocator, "\nnative_interfaces:\n");

    for (interfaces) |iface| {
        const file = try std.json.Stringify.valueAlloc(allocator, iface.path, .{});

        try yaml.print(allocator, "  - specifier: {s}\n    path: {s}\n    module: {s}\n", .{ iface.module, file, iface.module });
        if (iface.resolve_members) try yaml.appendSlice(allocator, "    namespace: [\"$zray\"]\n");
    }

    return yaml.items;
}

pub fn generate(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, stage0: []const u8, partitions: u32, executable: ?std.Build.LazyPath) Sources {
    const host_target = b.graph.host;
    // Debug iteration reruns the generator on every source edit, so it runs unchecked there: ReleaseFast cuts a
    // cached run by about a third and compiles as quickly as ReleaseSafe. Other modes keep the requested checks.
    const generator_optimize: std.builtin.OptimizeMode = if (optimize == .debug) .fast else optimize;
    const core_dependency = b.dependency("core", .{ .target = host_target, .optimize = generator_optimize });
    const standard = generatorRun(b, executable, stage0);

    standard.addArg("--standard-abi");

    const standard_abi = standard.addOutputFileArg("standard_abi.zig");
    const genz_dependency = b.dependency("genz", .{ .target = host_target, .optimize = generator_optimize });

    b.addNamedLazyPath("abi_alias_type", genz_dependency.path("src/analysis/abi/view/alias.zx"));

    const roots = [_]std.Build.LazyPath{ b.path("src"), b.path("../lint/src"), core_dependency.path("src"), genz_dependency.path("src") };
    const lint_root = b.root.resolvePosix(b.allocator, "../lint/src") catch @panic("out of memory");
    const cwd = std.process.currentPathAlloc(b.graph.io, b.allocator) catch @panic("out of memory");

    const directories = [_][]const u8{
        std.fs.path.resolve(b.allocator, &.{ cwd, b.root.joinString(b.allocator, "src") catch @panic("out of memory") }) catch @panic("out of memory"),
        std.fs.path.resolve(b.allocator, &.{ cwd, lint_root.joinString(b.allocator, "") catch @panic("out of memory") }) catch @panic("out of memory"),
        std.fs.path.resolve(b.allocator, &.{ cwd, core_dependency.builder.root.joinString(b.allocator, "src") catch @panic("out of memory") }) catch @panic("out of memory"),
        std.fs.path.resolve(b.allocator, &.{ cwd, genz_dependency.builder.root.joinString(b.allocator, "src") catch @panic("out of memory") }) catch @panic("out of memory"),
    };

    var sources: Sources = undefined;
    sources.standard_abi = standard_abi;

    const manifests = b.addWriteFiles();
    const internal = @import("memory_interfaces.zig");
    const ast_directory = b.addWriteFiles();
    const ast_rows = ast_directory.add("rows.d.zx", internal.join(b, genz_dependency.builder, "src/ast/rows", &.{ "expressions.d.zx", "statements.d.zx", "declarations.d.zx", "operands.d.zx", "value_expressions.d.zx", "write.d.zx", "write_values.d.zx" }));
    const ast_prefix = b.fmt("{s}/ast/rows/", .{directories[3]});
    const execution_interfaces_dir = b.addWriteFiles();
    const lowering = execution_interfaces_dir.add("lowering.d.zx", internal.join(b, genz_dependency.builder, "src/" ++ lowering_declarations, &.{ "frames.d.zx", "native.d.zx", "read.d.zx", "scope.d.zx", "aggregate.d.zx", "match.d.zx", "call.d.zx", "consumer.d.zx", "iteration.d.zx", "transform.d.zx", "optimization.d.zx", "function.d.zx", "module.d.zx", "resources.d.zx", "collections.d.zx" }));
    const lowering_prefix = b.fmt("{s}/{s}", .{ directories[3], lowering_declarations });
    const project_directory = "zx/modules/project/execution";
    const project_prefix = b.fmt("{s}/{s}/", .{ directories[0], project_directory });
    const project_interfaces_dir = b.addWriteFiles();
    const project_interface = project_interfaces_dir.add("host.d.zx", internal.join(b, b, "src/" ++ project_directory, &.{ "types.d.zx", "project.d.zx", "delivery/host.d.zx", "cache/host.d.zx" }));

    const declarations = internal.create(b, core_dependency, manifests.getDirectory(), directories[2], &.{
        .{ .directory = ast_directory.getDirectory(), .prefix = ast_prefix },
        .{ .directory = execution_interfaces_dir.getDirectory(), .prefix = lowering_prefix },
        .{ .directory = project_interfaces_dir.getDirectory(), .prefix = project_prefix },
    });

    b.addNamedLazyPath("memory_interface", declarations.index);
    b.addNamedLazyPath("memory_columns_interface", declarations.columns);
    b.addNamedLazyPath("ast_rows_interface", ast_rows);

    const manifest_roots = [_]manifest.Root{
        .{ .path = directories[0] },
        .{ .path = directories[1], .prefix = "lint/" },
        .{ .path = directories[2], .prefix = "core/" },
        .{ .path = directories[3], .prefix = "genz/" },
    };

    var tracked: [roots.len][]const SourceInput = undefined;

    for (roots, directories, &tracked) |root, directory, *inputs| {
        inputs.* = sourceInputs(b, root, directory) catch @panic("unable to track RX and ZX bootstrap sources");
    }

    var dependencies = source_graph.Graph.index(b, &manifest_roots, &tracked) catch @panic("unable to index bootstrap sources");

    const interfaces = [_]manifest.Interface{
        .{ .path = declarations.index_path, .module = "memory" },
        .{ .path = declarations.columns_path, .module = memory_columns },
        .{ .path = b.fmt("{s}rows.d.zx", .{ast_prefix}), .module = "ast_rows", .resolve_members = true },
    };

    const hardware_graph_interface: manifest.Interface = .{
        .path = "backends/hardware/graph/view.d.zx",
        .module = "hardware_graph_host",
        .resolve_members = true,
    };

    const main_interfaces = interfaces ++ [_]manifest.Interface{hardware_graph_interface};

    const execution_interfaces = interfaces ++ [_]manifest.Interface{
        .{ .path = b.fmt("{s}lowering.d.zx", .{lowering_prefix}), .module = "lowering_host", .resolve_members = true },
        .{ .path = b.fmt("{s}host.d.zx", .{project_prefix}), .module = "project_host", .resolve_members = true },
        .{ .path = "backends/zig/output_host.d.zx", .module = "output_host", .resolve_members = true },
        hardware_graph_interface,
    };

    // Each entry set runs as its own step, so builds only generate the entries they need.
    for ([_]entries.Set{ .main, .execution, .io, .host }) |set| {
        const run = generatorRun(b, executable, stage0);

        const set_interfaces: []const manifest.Interface = switch (set) {
            .main => &main_interfaces,
            .execution => &execution_interfaces,
            else => &interfaces,
        };

        const name = b.fmt("{s}.pkg.yaml", .{@tagName(set)});
        const content = formatPackageYaml(b.allocator, set, &directories, set_interfaces) catch @panic("out of memory");

        _ = manifests.add(name, content);

        // Keep the existing packages/test consumers working until they read package YAML.
        if (set == .main) {
            const project = manifest.Project{
                .roots = &manifest_roots,
                .entries = entries.of(.main),
                .packages = &.{},
                .interfaces = &main_interfaces,
            };

            const json = std.json.Stringify.valueAlloc(b.allocator, project, .{ .emit_null_optional_fields = false }) catch @panic("out of memory");

            _ = manifests.add("compat_main.json", json);

            b.addNamedLazyPath("generation_manifest", declarations.manifests.path(b, "compat_main.json"));
        }

        run.setCwd(b.path("src"));
        run.addArg("--manifest");
        run.addFileArg(declarations.manifests.path(b, name));
        run.addFileInput(b.dependency("zxc_std", .{}).path("interfaces/string.d.zx"));
        run.addFileInput(declarations.index);
        run.addFileInput(declarations.columns);
        run.addFileInput(ast_rows);

        if (set == .main or set == .execution) run.addFileInput(b.path("src/backends/hardware/graph/view.d.zx"));

        if (set == .execution) {
            run.addFileInput(lowering);
            run.addFileInput(project_interface);
            run.addFileInput(b.path("src/backends/zig/output_host.d.zx"));
        }

        dependencies.add(b, run, entries.of(set)) catch |err| std.debug.panic("unable to track bootstrap dependencies: {t}", .{err});

        const directory = run.addOutputDirectoryArg(@tagName(set));

        run.addDirectoryArg2(std.Build.LazyPath.cache_root.path(b, "bootstrap-functions"), .{ .make_absolute = true });

        // Partitioned output lives in one directory reused by every run, so unchanged partitions keep their
        // paths and contents and Zig reuses their objects; the generator itself skips work when inputs match.
        const partition_execution = partitions != 0 and !(optimize == .debug and target.result.cpu.arch == .x86_64 and target.query.isNative());

        if ((set == .main and partitions != 0) or (set == .execution and partition_execution)) {
            run.addArgs(&.{ "--partitions", b.fmt("{d}", .{partitions}) });

            run.has_side_effects = true;
        }

        switch (set) {
            .main => sources.main = directory,
            .execution => sources.execution = directory,
            .io => sources.io = directory,
            .host => sources.host = directory,
        }
    }

    const host_core = b.dependency("core", .{ .target = host_target, .optimize = .small, .standalone = true }).module("core");

    sources.partition_tool = partitionTool(b, sources.host, host_core);

    b.addNamedLazyPath("partition_object_tool", sources.partition_tool);

    return sources;
}

fn generatorRun(b: *std.Build, seed: ?std.Build.LazyPath, stage0: []const u8) *std.Build.Step.Run {
    if (stage0.len == 0) {
        const run = std.Build.Step.Run.create(b, "seed generate");

        run.addFileArg(seed.?);

        return run;
    }

    const executable = if (std.fs.path.isAbsolute(stage0))
        stage0

    else blk: {
        const cwd = std.process.currentPathAlloc(b.graph.io, b.allocator) catch @panic("out of memory");

        break :blk std.fs.path.resolve(b.allocator, &.{ cwd, stage0 }) catch @panic("out of memory");
    };

    const run = b.addSystemCommand(&.{executable});

    run.addFileInput(.{ .cwd_relative = executable });

    return run;
}

const SourceInput = source_graph.Input;

fn sourceInputs(b: *std.Build, root: std.Build.LazyPath, absolute: []const u8) ![]const SourceInput {
    var directory = try std.Io.Dir.cwd().openDir(b.graph.io, absolute, .{ .iterate = true });

    defer directory.close(b.graph.io);

    var walker = try directory.walk(b.allocator);

    defer walker.deinit();
    b.dependOnDirectoryContents(root);

    var paths: std.ArrayList([]const u8) = .empty;

    while (try walker.next(b.graph.io)) |entry| {
        if (entry.kind == .directory) {
            b.dependOnDirectoryContents(root.path(b, entry.path));
        } else if (entry.kind == .file and (std.mem.endsWith(u8, entry.path, ".zx") or std.mem.endsWith(u8, entry.path, ".rx") or std.mem.endsWith(u8, entry.path, ".tpl"))) {
            try paths.append(b.allocator, try b.allocator.dupe(u8, entry.path));
        }
    }

    std.mem.sort([]const u8, paths.items, {}, lessThan);

    const inputs = try b.allocator.alloc(SourceInput, paths.items.len);

    for (paths.items, inputs) |path, *input| input.* = .{ .relative = path, .path = root.path(b, path), .absolute = try std.fs.path.join(b.allocator, &.{ absolute, path }) };

    return inputs;
}

fn lessThan(_: void, left: []const u8, right: []const u8) bool {
    return std.mem.lessThan(u8, left, right);
}

/// Generated bootstrap modules omit debug information when strip is set; hand-written host modules keep theirs.
/// Native and standard modules every generated module shares; create them once per build so no file lands in two modules.
/// `objects` links the partition objects into an artifact that imports it; null when generated code is one unit.
/// `self_hosted_objects` are the same partitions compiled by Zig's own backend, which compiles an edited partition in
/// about 0.4 s instead of 1.5 s on x86_64 Debug. Code calling into them has to come from that backend too, since the
/// layout of Zig's own types only agrees within one backend, and only Apple's linker turns them into a runnable
/// executable on macOS; artifacts that cannot meet both keep `objects`. Each set compiles only when an artifact uses it.
/// They come as one directory holding `zxc_partition_<n>.o` for each partition.
pub const Shared = struct { generated: *std.Build.Module, execution: *std.Build.Module, io: *std.Build.Module, execution_host_bridge: *std.Build.Module, objects: ?*std.Build.Module, self_hosted_objects: ?std.Build.LazyPath };

pub fn shared(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, source: Sources, strip: ?bool, partitions: u32) Shared {
    const abi = b.createModule(.{ .root_source_file = source.main.path(b, "types.zig"), .target = target, .optimize = optimize, .strip = strip });
    const execution_abi = b.createModule(.{ .root_source_file = source.execution.path(b, "types.zig"), .target = target, .optimize = optimize, .strip = strip });
    const io_abi = b.createModule(.{ .root_source_file = source.io.path(b, "types.zig"), .target = target, .optimize = optimize, .strip = strip });

    const standard_types = b.createModule(.{
        .root_source_file = b.path("build/standard_types.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "main", .module = abi },
            .{ .name = "execution", .module = execution_abi },
            .{ .name = "io", .module = io_abi },
        },
    });

    const memory = b.dependency("core", .{ .target = target, .optimize = optimize }).module("memory");
    const unwind_tables: ?std.builtin.UnwindTables = if (strip orelse false) .none else null;
    const omit_fp: ?bool = if (strip orelse false) true else null;

    const standard = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
        .imports = &.{.{ .name = "zxc_abi", .module = standard_types }},
    });

    standard.addImport("sha256_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("sha256_backend"));
    standard.addImport("bytes_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("bytes_backend"));

    const string = b.createModule(.{
        .root_source_file = b.dependency("zxc_std", .{}).path("src/string.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
    });

    const generated = b.createModule(.{
        .root_source_file = source.main.path(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = standard },
            .{ .name = "zxc_string", .module = string },
            .{ .name = "memory", .module = memory },
            .{ .name = memory_columns, .module = memory },
        },
    });

    var objects: ?*std.Build.Module = null;
    var self_hosted_objects: ?std.Build.LazyPath = null;
    const bridge_module = if (partitions != 0) b.createModule(.{ .root_source_file = b.path("build/partition/bridge.zig"), .target = target, .optimize = optimize, .strip = strip }) else null;

    if (partitions != 0) {
        const bridge = bridge_module.?;

        const signatures = b.createModule(.{
            .root_source_file = source.main.path(b, "signatures.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .imports = &.{.{ .name = "zxc_abi", .module = abi }},
        });

        generated.addImport("zxc_bridge", bridge);
        generated.addImport("zxc_signatures", signatures);

        generated.addImport("zxc_comptime", b.createModule(.{
            .root_source_file = source.main.path(b, "original/root.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .imports = &.{
                .{ .name = "zxc_abi", .module = abi },
                .{ .name = "zxc_standard", .module = standard },
                .{ .name = "zxc_string", .module = string },
                .{ .name = "memory", .module = memory },
                .{ .name = memory_columns, .module = memory },
            },
        }));

        objects = cachedPartitionObjects(b, target, optimize, source, partitions, strip);

        if (optimize == .debug and target.result.cpu.arch == .x86_64 and target.query.isNative()) self_hosted_objects = cachedObjects(b, target, optimize, source, partitions, strip, false);
    }

    const execution = b.createModule(.{
        .root_source_file = source.execution.path(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
        .imports = &.{
            .{ .name = "zxc_abi", .module = execution_abi },
            .{ .name = "zxc_standard", .module = standard },
            .{ .name = "zxc_string", .module = string },
            .{ .name = "memory", .module = memory },
            .{ .name = memory_columns, .module = memory },
        },
    });

    const io_module = b.createModule(.{
        .root_source_file = source.io.path(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
        .imports = &.{
            .{ .name = "zxc_abi", .module = io_abi },
            .{ .name = "zxc_standard", .module = standard },
            .{ .name = "zxc_string", .module = string },
            .{ .name = "memory", .module = memory },
            .{ .name = memory_columns, .module = memory },
        },
    });

    const partition_execution = partitions != 0 and !(optimize == .debug and target.result.cpu.arch == .x86_64 and target.query.isNative());

    const execution_host_bridge = if (partition_execution) bridge_mod: {
        const exec_host = b.createModule(.{
            .root_source_file = b.path("build/partition/execution_host.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .imports = &.{
                .{ .name = "zxc_abi", .module = execution_abi },
                .{ .name = "zxc_bridge", .module = bridge_module.? },
            },
        });

        const exec_bridge = b.createModule(.{
            .root_source_file = b.path("build/partition/execution_bridge.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .imports = &.{
                .{ .name = "zxc_bridge", .module = bridge_module.? },
                .{ .name = "execution_host", .module = exec_host },
            },
        });

        const exec_signatures = b.createModule(.{
            .root_source_file = source.execution.path(b, "signatures.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .imports = &.{.{ .name = "zxc_abi", .module = execution_abi }},
        });

        execution.addImport("zxc_bridge", exec_bridge);
        execution.addImport("zxc_signatures", exec_signatures);

        execution.addImport("zxc_comptime", b.createModule(.{
            .root_source_file = source.execution.path(b, "original/root.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .imports = &.{
                .{ .name = "zxc_abi", .module = execution_abi },
                .{ .name = "zxc_standard", .module = standard },
                .{ .name = "zxc_string", .module = string },
                .{ .name = "memory", .module = memory },
                .{ .name = memory_columns, .module = memory },
                .{ .name = "ast_rows", .module = exec_host },
                .{ .name = "lowering_host", .module = exec_host },
            },
        }));

        const exec_files = cachedExecutionObjects(b, target, optimize, source, partitions, strip);

        for (0..partitions) |index| objects.?.addObjectFile(exec_files.path(b, b.fmt("zxc_partition_{d}.o", .{index})));

        break :bridge_mod exec_host;
    } else b.createModule(.{
        .root_source_file = b.path("build/partition/execution_host_noop.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
    });

    return .{ .generated = generated, .execution = execution, .io = io_module, .execution_host_bridge = execution_host_bridge, .objects = objects, .self_hosted_objects = self_hosted_objects };
}

fn cachedPartitionObjects(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, source: Sources, partitions: u32, strip: ?bool) *std.Build.Module {
    const files = cachedObjects(b, target, optimize, source, partitions, strip, true);
    const objects = b.createModule(.{ .root_source_file = b.path("build/partition/objects.zig"), .target = target, .optimize = optimize });

    for (0..partitions) |index| objects.addObjectFile(files.path(b, b.fmt("zxc_partition_{d}.o", .{index})));

    return objects;
}

fn partitionTool(b: *std.Build, host: std.Build.LazyPath, core: *std.Build.Module) std.Build.LazyPath {
    const rules = @import("host_metadata.zig").generated(b, host, b.graph.host, .small, true, null);

    const driver = b.createModule(.{
        .root_source_file = b.path("build/partition/compile.zig"),
        .target = b.graph.host,
        .optimize = .small,
        .imports = &.{
            .{ .name = "partition_rules", .module = rules },
            .{ .name = "zx", .module = core },
        },
    });

    return b.addExecutable(.{ .name = "partition-objects", .root_module = driver }).getEmittedBin();
}

/// One manifest check replaces a Zig cache process per unchanged partition.
fn cachedObjects(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, source: Sources, partitions: u32, strip: ?bool, llvm: bool) std.Build.LazyPath {
    return cachedObjectsFor(b, target, optimize, source, partitions, strip, llvm, false);
}

fn cachedExecutionObjects(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, source: Sources, partitions: u32, strip: ?bool) std.Build.LazyPath {
    return cachedObjectsFor(b, target, optimize, source, partitions, strip, true, true);
}

fn cachedObjectsFor(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, source: Sources, partitions: u32, strip: ?bool, llvm: bool, is_execution: bool) std.Build.LazyPath {
    const run = std.Build.Step.Run.create(b, if (is_execution) "execution-partition-objects" else "partition-objects");

    run.addFileArg(source.partition_tool);

    const level = b.fmt("-O{s}", .{@tagName(optimize)});
    const stripped: []const []const u8 = if (strip) |value| &.{if (value) "-fstrip" else "-fno-strip"} else &.{};

    run.addArg(b.graph.zig_exe);
    run.addDirectoryArg(if (is_execution) source.execution else source.main);

    const objects = run.addOutputDirectoryArg(if (is_execution) "execution_objects" else "objects");

    run.addArg(b.fmt("{d}", .{partitions}));
    run.addDirectoryArg(b.dependency("zxc_std", .{}).path("src"));
    run.addFileArg(b.path("build/partition/bridge.zig"));

    if (is_execution) {
        run.addFileArg(b.path("build/partition/execution_part_bridge.zig"));
        run.addFileArg(b.path("build/partition/execution_host.zig"));
    }

    const memory = b.dependency("core", .{}).path("src/memory");

    run.addDirectoryArg(memory);

    const cross = !target.query.isNative();
    const module_flags = @import("partition/target.zig").flags(b, target, level, stripped);
    const standard = b.dependency("zxc_std", .{});
    const standard_types_path = b.path("build/standard_types.zig");
    const main_abi_path = source.main.path(b, "types.zig");
    const execution_abi_path = source.execution.path(b, "types.zig");
    const io_abi_path = source.io.path(b, "types.zig");

    if (cross) {
        run.addFileArg(standard_types_path);
        run.addFileArg(if (is_execution) main_abi_path else execution_abi_path);
        run.addFileArg(io_abi_path);
    }

    run.addArgs(&.{ "--", "build-obj" });

    if (!cross) {
        run.addArg(if (llvm) "-fllvm" else "-fno-llvm");

        if (strip == null) run.addArg("-fno-strip");
    } else if (target.query.dynamic_linker) |linker| {
        if (linker.get()) |path| run.addArgs(&.{ "--dynamic-linker", path }) else run.addArg("--no-dynamic-linker");
    }

    run.addArgs(module_flags);
    run.addArgs(&.{ "--dep", "zxc_bridge", "--dep", "zxc_functions", "-Mroot=%generated%/part_%index%/root.zig" });
    run.addArgs(module_flags);
    run.addArg("-Mzxc_abi=%generated%/part_%index%_abi.zig");
    run.addArgs(module_flags);
    run.addArgs(&.{ "--dep", if (cross) "zxc_abi=zxc_standard_types" else "zxc_abi", "--dep", "sha256_backend", "--dep", "bytes_backend" });
    run.addPrefixedFileArg("-Mzxc_standard=", standard.path("src/root.zig"));

    if (cross) {
        run.addArgs(module_flags);

        if (is_execution) {
            run.addArgs(&.{ "--dep", "main=zxc_main_abi", "--dep", "execution=zxc_abi", "--dep", "io=zxc_io_abi" });
            run.addPrefixedFileArg("-Mzxc_standard_types=", standard_types_path);
            run.addArgs(module_flags);
            run.addPrefixedFileArg("-Mzxc_main_abi=", main_abi_path);
        } else {
            run.addArgs(&.{ "--dep", "main=zxc_abi", "--dep", "execution=zxc_execution_abi", "--dep", "io=zxc_io_abi" });
            run.addPrefixedFileArg("-Mzxc_standard_types=", standard_types_path);
            run.addArgs(module_flags);
            run.addPrefixedFileArg("-Mzxc_execution_abi=", execution_abi_path);
        }

        run.addArgs(module_flags);
        run.addPrefixedFileArg("-Mzxc_io_abi=", io_abi_path);
    }

    run.addArgs(module_flags);
    run.addPrefixedFileArg("-Msha256_backend=", standard.path("src/crypto/sha256.zig"));
    run.addArgs(module_flags);
    run.addPrefixedFileArg("-Mbytes_backend=", standard.path("src/bytes/fast.zig"));
    run.addArgs(module_flags);
    run.addPrefixedFileArg("-Mzxc_string=", standard.path("src/string.zig"));
    run.addArgs(module_flags);
    run.addArgs(&.{ "--dep", "sha256_backend" });
    run.addPrefixedFileArg("-Mmemory=", memory.path(b, "root.zig"));
    run.addArgs(module_flags);
    run.addArgs(&.{ "--dep", "zxc_abi", "-Mzxc_signatures=%generated%/part_%index%/signatures.zig" });
    run.addArgs(module_flags);
    run.addPrefixedFileArg("-Mzxc_bridge=", b.path(if (is_execution) "build/partition/execution_part_bridge.zig" else "build/partition/bridge.zig"));

    if (is_execution) {
        run.addArgs(module_flags);
        run.addArgs(&.{ "--dep", "zxc_abi", "--dep", "zxc_bridge" });
        run.addPrefixedFileArg("-Mast_rows=", b.path("build/partition/execution_host.zig"));
    }

    run.addArgs(module_flags);

    if (is_execution) {
        run.addArgs(&.{ "--dep", "zxc_abi", "--dep", "zxc_standard", "--dep", "zxc_string", "--dep", "memory", "--dep", memory_columns ++ "=memory", "--dep", "zxc_bridge", "--dep", "zxc_signatures", "--dep", "ast_rows", "--dep", "lowering_host=ast_rows", "-Mzxc_functions=%generated%/part_%index%/functions.zig" });
    } else {
        run.addArgs(&.{ "--dep", "zxc_abi", "--dep", "zxc_standard", "--dep", "zxc_string", "--dep", "memory", "--dep", memory_columns ++ "=memory", "--dep", "zxc_bridge", "--dep", "zxc_signatures", "-Mzxc_functions=%generated%/part_%index%/functions.zig" });
    }

    run.addArgs(&.{ "--name", if (is_execution) "zxc_exec_partition_%index%" else if (llvm) "zxc_partition_%index%" else "zxc_partition_%index%_self_hosted", "-femit-bin=%objects%/zxc_partition_%index%.o" });

    // The object directory persists across runs, so unchanged partitions keep their objects.
    run.has_side_effects = true;

    return objects;
}

pub fn modules(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, core: *std.Build.Module, source: Sources, natives: Shared, strip: ?bool) @import("compiler.zig").ParserModules {
    const nominal_data = @import("compiler.zig").nominalData(b, target, optimize, core);
    const bindings = b.allocator.alloc(@import("compiler.zig").ModuleBinding, entries.module_entries.len) catch @panic("out of memory");

    const host = @import("host_metadata.zig").generated(b, source.host, target, optimize, strip, .{
        .standard = natives.generated.import_table.get("zxc_standard").?,
        .string = natives.generated.import_table.get("zxc_string").?,
    });

    for (entries.module_entries, bindings) |metadata, *binding| {
        const directory = switch (metadata.set) {
            .main => source.main,
            .execution => source.execution,
            .io => source.io,
            .host => source.host,
        };

        const generated = switch (metadata.set) {
            .main => natives.generated,
            .execution => natives.execution,
            .io => natives.io,
            .host => host,
        };

        const module = b.createModule(.{
            .root_source_file = directory.path(b, metadata.file),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .unwind_tables = if (strip orelse false) .none else null,
            .omit_frame_pointer = if (strip orelse false) true else null,
        });

        module.addImport("generated", generated);

        binding.* = .{ .metadata = metadata, .module = module };
    }

    return .{
        .nominal_data = nominal_data,
        .bindings = bindings,
        .execution = natives.execution,
        .io = natives.io,
        .execution_host_bridge = natives.execution_host_bridge,
        .standard = natives.generated.import_table.get("zxc_standard").?,
        .host_metadata = @import("host_metadata.zig").create(b, source.host),
    };
}
