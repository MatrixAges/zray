const std = @import("std");
const compiler = @import("compiler");
const memory = @import("zx").memory;
const Loaded = @import("../project.zig").Loaded;
const Options = @import("../options.zig").Options;
const AbiViews = @import("../project/native_paths.zig").Abi;
const node_resources = @import("../node/resources.zig");
const layouts = @import("cli_abi").layouts.@"zig:native_build_host";
const native = @import("cli_abi").native.@"zig:native_build_host";
const Invocation = std.meta.Child(@import("cli_source").build_native_application.Input);
const WorkspaceInput = std.meta.Child(std.meta.Child(@FieldType(Invocation, "workspace")));
pub const NodeSources = node_resources.Result;

pub fn nodeResources(allocator: std.mem.Allocator, bundle: *const compiler.zig.ModuleBundle) !NodeSources {
    const signature = bundle.signature.?;

    return node_resources.create(allocator, bundle.state_module != null, signature.types, signature.input, signature.output);
}

pub fn resourceView(allocator: std.mem.Allocator, node_sources: *const NodeSources) !*const layouts.NodeResources {
    const node = try resourceFiles(allocator, &node_sources.files);
    const napi = try resourceFiles(allocator, &node_sources.napi);
    const view = try allocator.create(layouts.NodeResources);
    view.* = .{ .node = node, .napi = napi };

    return view;
}

fn resourceFiles(allocator: std.mem.Allocator, files: []const node_resources.File) ![]const native.ResourceFile {
    const values = try allocator.alloc(layouts.ResourceFile, files.len);
    const rows = try allocator.alloc(native.ResourceFile, files.len);

    for (files, values, rows) |file, *value, *row| {
        value.* = .{ .path = file.path, .source = file.source };
        row.* = value;
    }

    return rows;
}

pub fn hasNativePorts(allocator: std.mem.Allocator, bundle: *const compiler.zig.ModuleBundle) !bool {
    const signature = bundle.signature orelse return false;

    return try compiler.ir.containsNativeReference(allocator, signature.types, signature.input) or
        try compiler.ir.containsNativeReference(allocator, signature.types, signature.output);
}

fn runnerSource(allocator: std.mem.Allocator, bundle: *const compiler.zig.ModuleBundle, kind: ?native.RunnerKind) ![]const u8 {
    const runner = kind orelse return bundle.runner.?;
    const stateful = bundle.state_module != null;
    const signature = bundle.signature.?;

    return switch (runner) {
        .Node => compiler.zig.host.node.runner(allocator, stateful),
        .Wasm => compiler.zig.host.wasm(allocator, stateful, .{ .types = signature.types, .id = signature.output }),
        .Cli => compiler.zig.host.cli(allocator, stateful, .{ .types = signature.types, .id = signature.output }),
    };
}

pub const Workspace = struct {
    input: WorkspaceInput,
    identity: std.meta.Child(@FieldType(WorkspaceInput, "identity")),
    views: std.meta.Child(@FieldType(WorkspaceInput, "views")),
    modules: std.meta.Child(@FieldType(WorkspaceInput, "modules")),
    view_paths: memory.TextColumn,
    view_sources: memory.TextColumn,
    names: memory.TextColumn,
    sources: memory.TextColumn,
    pub fn init(
        self: *Workspace,
        allocator: std.mem.Allocator,
        options: Options,
        bundle: *const compiler.zig.ModuleBundle,
        project: *const Loaded,
        node_sources: ?*const NodeSources,
        runner: ?native.RunnerKind,
        abi_views: *AbiViews,
    ) !void {
        var configuration = options;

        configuration.cache = true;
        configuration.cache_stats = false;
        configuration.watch = false;
        configuration.run = false;
        configuration.run_args = &.{};

        const node_files: []const node_resources.File = if (node_sources) |files| &files.files else &.{};
        const napi_files: []const node_resources.File = if (node_sources) |files| &files.napi else &.{};

        const encoded = try std.json.Stringify.valueAlloc(allocator, .{
            .options = configuration,
            .project = project,
            .node_host_sources = node_files,
            .node_sources = napi_files,
        }, .{});

        const abi = try @import("../abi.zig").create(allocator, bundle, project);
        const result = try compiler.zig.host.result(allocator, options.result == .json);
        const runner_text = try runnerSource(allocator, bundle, runner);
        const graph = try std.json.Stringify.valueAlloc(allocator, .{ .entry = bundle.entry.imports, .modules = bundle.modules, .abi_views = abi.views, .state_module = bundle.state_module }, .{});

        abi_views.init(abi.views);

        self.view_paths = memory.borrowTextColumn("path", abi.views);
        self.view_sources = memory.borrowTextColumn("source", abi.views);
        self.names = memory.borrowTextColumn("name", bundle.modules);
        self.sources = memory.borrowTextColumn("source", bundle.modules);
        self.views = .{ .count = abi.views.len, .paths = @ptrCast(&self.view_paths), .sources = @ptrCast(&self.view_sources) };
        self.modules = .{ .count = bundle.modules.len, .paths = @ptrCast(&self.names), .sources = @ptrCast(&self.sources) };

        self.identity = .{
            .entry = bundle.entry.source,
            .abi = abi.source,
            .runner = runner_text,
            .result = result,
            .configuration = encoded,
            .graph = graph,
        };

        self.input = .{
            .separator = &.{std.fs.path.sep},
            .identity = &self.identity,
            .views = &self.views,
            .modules = &self.modules,
        };
    }
};
