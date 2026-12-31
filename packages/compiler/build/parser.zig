const std = @import("std");
const manifest = @import("generation_manifest.zig");
const entries = @import("entries.zig");
const source_graph = @import("source_graph/root.zig");
const memory_columns = "memory/columns";
const lowering_declarations = "analysis/expressions/evaluate/";

const bootstrap_path_prefixes = [_]manifest.Prefix{
    .{ .name = "@frontend", .target = "zx/frontend" },
    .{ .name = "@zx_analysis", .target = "zx/analysis" },
    .{ .name = "@zx_modules", .target = "zx/modules" },
    .{ .name = "@zx_ir", .target = "zx/ir" },
    .{ .name = "@zx_ownership", .target = "zx/ownership" },
    .{ .name = "@rx_syntax", .target = "rx/syntax" },
    .{ .name = "@rx_analysis", .target = "rx/analysis" },
    .{ .name = "@zig_backend", .target = "backends/zig" },
    .{ .name = "@ast", .target = "ast" },
    .{ .name = "@printer", .target = "printer" },
    .{ .name = "@lower", .target = "analysis/expressions/evaluate" },
    .{ .name = "@lower_state", .target = "analysis/lower_state" },
    .{ .name = "@runtime_ast", .target = "analysis/runtime_ast" },
    .{ .name = "@expr_analysis", .target = "analysis/expressions" },
    .{ .name = "@state_analysis", .target = "analysis/state" },
    .{ .name = "@uniqueness", .target = "analysis/uniqueness" },
    .{ .name = "@layout", .target = "layout" },
    .{ .name = "@syntax", .target = "syntax" },
    .{ .name = "@semantic", .target = "semantic" },
    .{ .name = "@imports", .target = "imports" },
};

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

    try yaml.appendSlice(allocator, "\nprefixes:\n");

    for (bootstrap_path_prefixes) |p| {
        try yaml.print(allocator, "  '{s}': {s}\n", .{ p.name, p.target });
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
    const ast_rows = ast_directory.add("rows.d.zx", internal.join(b, genz_dependency.builder, "src/ast/rows", &.{ "expressions.d.zx", "statements.d.zx", "declarations.d.zx", "operands.d.zx", "value_expressions.d.zx" }));
    const ast_prefix = b.fmt("{s}/ast/rows/", .{directories[3]});
    const execution_interfaces_dir = b.addWriteFiles();
    const lowering = execution_interfaces_dir.add("lowering.d.zx", internal.join(b, genz_dependency.builder, "src/" ++ lowering_declarations, &.{ "frames.d.zx", "native.d.zx", "read.d.zx", "scope.d.zx", "aggregate.d.zx", "match.d.zx", "call.d.zx", "consumer.d.zx", "iteration.d.zx", "optimization.d.zx", "function.d.zx", "module.d.zx", "resources.d.zx" }));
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

    var dependencies = source_graph.Graph.indexWithPrefixes(b, &manifest_roots, &tracked, &bootstrap_path_prefixes) catch @panic("unable to index bootstrap sources");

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

        if (set == .main) b.addNamedLazyPath("generation_manifest", declarations.manifests.path(b, name));

        run.setCwd(b.path("src"));
        run.addArg("--manifest");
        run.addFileArg(declarations.manifests.path(b, name));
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
/// Each generated set uses its own ABI. Host code uses the combined standard types.
/// `objects` links the partition objects into an artifact that imports it; null when generated code is one unit.
/// `self_hosted_objects` are the same partitions compiled by Zig's own backend, which compiles an edited partition in
/// about 0.4 s instead of 1.5 s on x86_64 Debug. Code calling into them has to come from that backend too, since the
/// layout of Zig's own types only agrees within one backend, and only Apple's linker turns them into a runnable
/// executable on macOS; artifacts that cannot meet both keep `objects`. Each set compiles only when an artifact uses it.
/// They come as one directory holding `zxc_partition_<n>.o` for each partition.
pub const Shared = struct {
    generated: *std.Build.Module,
    execution: *std.Build.Module,
    io: *std.Build.Module,
    standard: *std.Build.Module,
    objects: ?*std.Build.Module,
    self_hosted_objects: ?std.Build.LazyPath,
};

fn createStandardSet(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    strip: ?bool,
    unwind_tables: ?std.builtin.UnwindTables,
    omit_fp: ?bool,
    abi_module: *std.Build.Module,
    host_standard: *std.Build.Module,
    standard_adapter: *std.Build.Module,
    set: entries.Set,
) *std.Build.Module {
    // Only the ABI bindings need distinct source paths in the same compilation.
    return b.createModule(.{
        .root_source_file = b.path(b.fmt("build/standard_set/{s}.zig", .{@tagName(set)})),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
        .imports = &.{
            .{ .name = "standard_adapter", .module = standard_adapter },
            .{ .name = "shared_standard", .module = host_standard },
            .{ .name = "zxc_abi", .module = abi_module },
        },
    });
}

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
    const standard = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });

    const host_standard = b.createModule(.{
        .root_source_file = standard.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
        .imports = &.{
            .{ .name = "zxc_abi", .module = standard_types },
            .{ .name = "sha256_backend", .module = standard.module("sha256_backend") },
            .{ .name = "bytes_backend", .module = standard.module("bytes_backend") },
        },
    });

    const standard_adapter = b.createModule(.{
        .root_source_file = standard.path("src/adapter.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
    });

    const main_standard = createStandardSet(b, target, optimize, strip, unwind_tables, omit_fp, abi, host_standard, standard_adapter, .main);
    const execution_standard = createStandardSet(b, target, optimize, strip, unwind_tables, omit_fp, execution_abi, host_standard, standard_adapter, .execution);
    const io_standard = createStandardSet(b, target, optimize, strip, unwind_tables, omit_fp, io_abi, host_standard, standard_adapter, .io);

    const generated = b.createModule(.{
        .root_source_file = source.main.path(b, "root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .unwind_tables = unwind_tables,
        .omit_frame_pointer = omit_fp,
        .imports = &.{
            .{ .name = "zxc_abi", .module = abi },
            .{ .name = "zxc_standard", .module = main_standard },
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

        objects = cachedPartitionObjects(b, target, optimize, source, partitions, strip);

        const rt_base = @import("rt_base.zig").create(b, target, optimize, strip, unwind_tables, omit_fp);

        objects.?.linkLibrary(rt_base);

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
            .{ .name = "zxc_standard", .module = execution_standard },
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
            .{ .name = "zxc_standard", .module = io_standard },
            .{ .name = "memory", .module = memory },
            .{ .name = memory_columns, .module = memory },
        },
    });

    const partition_execution = partitions != 0 and !(optimize == .debug and target.result.cpu.arch == .x86_64 and target.query.isNative());

    if (partition_execution) {
        const exec_bridge = b.createModule(.{
            .root_source_file = b.path("build/partition/execution_bridge.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .imports = &.{
                .{ .name = "zxc_bridge", .module = bridge_module.? },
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

        const exec_files = cachedExecutionObjects(b, target, optimize, source, partitions, strip);

        for (0..partitions) |index| objects.?.addObjectFile(exec_files.path(b, b.fmt("zxc_partition_{d}.o", .{index})));
    }

    return .{
        .generated = generated,
        .execution = execution,
        .io = io_module,
        .standard = host_standard,
        .objects = objects,
        .self_hosted_objects = self_hosted_objects,
    };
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
    const standard = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });
    const memory = b.dependency("core", .{ .target = target, .optimize = optimize }).path("src/memory");

    run.addArg(b.fmt("{d}", .{partitions}));
    run.addFileArg(standard.path("src/partition_standard.zig"));
    run.addFileArg(standard.path("src/simd_core.zig"));
    run.addFileArg(standard.path("src/simd_with_abi.zig"));
    run.addFileArg(standard.path("src/sys/os_common.zig"));
    run.addFileArg(memory.path(b, "root.zig"));
    run.addFileArg(memory.path(b, "column_transfer_extern.zig"));
    run.addFileArg(memory.path(b, "rows.zig"));
    run.addFileArg(memory.path(b, "reference_rows.zig"));
    run.addFileArg(memory.path(b, "atomic_rows.zig"));
    run.addFileArg(b.path("build/partition/bridge.zig"));

    if (is_execution) {
        run.addFileArg(b.path("build/partition/execution_part_bridge.zig"));
    }

    const cross = !target.query.isNative();
    const module_flags = @import("partition/target.zig").flags(b, target, level, stripped);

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
    run.addArgs(&.{ "--dep", "zxc_abi" });
    run.addPrefixedFileArg("-Mzxc_standard=", standard.path("src/partition_standard.zig"));
    run.addArgs(module_flags);
    run.addPrefixedFileArg("-Mcolumn_transfer_impl=", memory.path(b, "column_transfer_extern.zig"));
    run.addArgs(module_flags);
    run.addArgs(&.{ "--dep", "column_transfer_impl" });
    run.addPrefixedFileArg("-Mmemory=", memory.path(b, "root.zig"));
    run.addArgs(module_flags);
    run.addArgs(&.{ "--dep", "zxc_abi", "-Mzxc_signatures=%generated%/part_%index%/signatures.zig" });
    run.addArgs(module_flags);
    run.addPrefixedFileArg("-Mzxc_bridge=", b.path(if (is_execution) "build/partition/execution_part_bridge.zig" else "build/partition/bridge.zig"));
    run.addArgs(module_flags);
    run.addArgs(&.{ "--dep", "zxc_abi", "--dep", "zxc_standard", "--dep", "memory", "--dep", memory_columns ++ "=memory", "--dep", "zxc_bridge", "--dep", "zxc_signatures", "-Mzxc_functions=%generated%/part_%index%/functions.zig" });
    run.addArgs(&.{ "--name", if (is_execution) "zxc_exec_partition_%index%" else if (llvm) "zxc_partition_%index%" else "zxc_partition_%index%_self_hosted", "-femit-bin=%objects%/zxc_partition_%index%.o" });

    // The object directory persists across runs, so unchanged partitions keep their objects.
    run.has_side_effects = true;

    return objects;
}

pub fn modules(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, core: *std.Build.Module, source: Sources, natives: Shared, strip: ?bool) @import("compiler.zig").ParserModules {
    const nominal_data = @import("compiler.zig").nominalData(b, target, optimize, core);
    const bindings = b.allocator.alloc(@import("compiler.zig").ModuleBinding, entries.module_entries.len) catch @panic("out of memory");

    const host = @import("host_metadata.zig").generated(b, source.host, target, optimize, strip, .{
        .standard = natives.standard,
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
        .standard = natives.standard,
        .host_metadata = @import("host_metadata.zig").create(b, source.host),
    };
}
