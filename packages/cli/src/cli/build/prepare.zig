const std = @import("std");
const compiler = @import("compiler");
const source = @import("cli_source");
const zx = @import("zx");
const State = @import("../build.zig").State;
const node_resources = @import("../node/resources.zig");
const Error = @import("../sources/effects.zig").Error;
const WorkspaceFiles = @import("cli_abi").layouts.@"zig:native_build_host".WorkspaceFiles;
const NodeTarget = @import("cli_abi").native.@"zig:native_build_host".NodeTarget;

pub fn validateNativePorts(handle: *const anyopaque) Error!void {
    const self = State.get(handle);
    const signature = self.bundle.signature orelse return;
    const allocator = self.context.allocator;
    const input = compiler.ir.containsNativeReference(allocator, signature.types, signature.input) catch |err| return self.failure.save(err);

    if (input) return self.failure.save(error.UnsupportedHostReference);

    const output = compiler.ir.containsNativeReference(allocator, signature.types, signature.output) catch |err| return self.failure.save(err);

    if (output) return self.failure.save(error.UnsupportedHostReference);
}

pub fn generateNodeResources(handle: *const anyopaque) Error!void {
    const self = State.get(handle);
    const signature = self.bundle.signature orelse return self.failure.save(error.MissingNodeSignature);

    self.node_sources = node_resources.create(self.context.allocator, self.bundle.state_module != null, signature.types, signature.input, signature.output) catch |err| return self.failure.save(err);
}

pub fn encodeBackendConfiguration(handle: *const anyopaque) Error!void {
    const self = State.get(handle);
    var options = self.context.options;
    options.cache = true;
    options.cache_stats = false;
    options.watch = false;
    options.run = false;
    options.run_args = &.{};
    const node_files: []const node_resources.File = if (self.node_sources) |*sources| &sources.files else &.{};
    const napi_files: []const node_resources.File = if (self.node_sources) |*sources| &sources.napi else &.{};

    self.configuration = std.json.Stringify.valueAlloc(self.context.allocator, .{
        .options = options,
        .project = self.project,
        .node_host_sources = node_files,
        .node_sources = napi_files,
    }, .{}) catch |err| return self.failure.save(err);
}

pub fn prepareBackendAbi(handle: *const anyopaque) Error!u64 {
    const self = State.get(handle);

    self.abi = @import("../abi.zig").create(self.context.allocator, self.bundle, self.project) catch |err| return self.failure.save(err);

    self.abi_views.init(self.abi.views);

    return self.abi.views.len;
}

pub fn generateNodeRunner(handle: *const anyopaque, wasm: bool) Error!void {
    const self = State.get(handle);

    if (wasm or self.bundle.runner != null) return self.failure.save(error.UnsupportedNodeRunner);

    self.runner = compiler.zig.host.node.runner(self.context.allocator, self.bundle.state_module != null) catch |err| return self.failure.save(err);
}

pub fn generateWasmRunner(handle: *const anyopaque) Error!void {
    const self = State.get(handle);

    if (self.bundle.runner != null) return self.failure.save(error.UnsupportedWasmRunner);

    const signature = self.bundle.signature orelse return self.failure.save(error.MissingApplicationSignature);

    self.runner = compiler.zig.host.wasm(self.context.allocator, self.bundle.state_module != null, .{ .types = signature.types, .id = signature.output }) catch |err| return self.failure.save(err);
}

pub fn writeBackendWorkspace(allocator: std.mem.Allocator, handle: *const anyopaque) (Error || std.mem.Allocator.Error)!*const WorkspaceFiles {
    const self = State.get(handle);

    defer self.releaseRunner();

    self.workspace = writeWorkspace(self) catch |err| return self.failure.save(err);

    const view = try allocator.create(WorkspaceFiles);
    view.* = .{ .directory = self.workspace.directory, .module_paths = self.workspace.module_paths };

    return view;
}

fn writeWorkspace(self: *State) !WorkspaceFiles {
    const context = self.context;
    const allocator = context.allocator;
    const bundle = self.bundle;
    const abi = self.abi;
    const result = try compiler.zig.host.result(allocator, context.options.result == .json);

    defer allocator.free(result);

    const choice = try source.workspace_runner_source.executeValue(allocator, &.{
        .override = self.runner,
        .bundled = bundle.runner,
        .has_signature = bundle.signature != null,
    });

    const runner = switch (choice.runner) {
        .Supplied => choice.source.?,
        .Generate => generated: {
            const signature = bundle.signature.?;

            break :generated try compiler.zig.host.cli(allocator, bundle.state_module != null, .{ .types = signature.types, .id = signature.output });
        },
        .MissingSignature => return error.MissingApplicationSignature,
    };

    defer if (choice.runner == .Generate) allocator.free(runner);

    const graph = try std.json.Stringify.valueAlloc(allocator, .{ .entry = bundle.entry.imports, .modules = bundle.modules, .abi_views = abi.views, .state_module = bundle.state_module }, .{});

    defer allocator.free(graph);

    const view_paths = zx.memory.borrowTextColumn("path", abi.views);
    const view_sources = zx.memory.borrowTextColumn("source", abi.views);
    const names = zx.memory.borrowTextColumn("name", bundle.modules);
    const sources = zx.memory.borrowTextColumn("source", bundle.modules);

    const prepared = try source.workspace_build.executeIn(allocator, &.{
        .separator = &.{std.fs.path.sep},
        .identity = &.{
            .entry = bundle.entry.source,
            .abi = abi.source,
            .runner = runner,
            .result = result,
            .configuration = self.configuration,
            .graph = graph,
        },
        .views = &.{ .count = abi.views.len, .paths = @ptrCast(&view_paths), .sources = @ptrCast(&view_sources) },
        .modules = &.{ .count = bundle.modules.len, .paths = @ptrCast(&names), .sources = @ptrCast(&sources) },
    }, context.io);

    return .{ .directory = prepared.directory, .module_paths = prepared.module_paths };
}

pub fn retainNodeResources(handle: *const anyopaque, target: NodeTarget) Error!?[]const u8 {
    const self = State.get(handle);
    const context = self.context;

    switch (target) {
        .Ready => {},
        .UnsupportedNodeTarget => return self.failure.save(error.UnsupportedNodeTarget),
        .NodeImportLibraryRequired => return self.failure.save(error.NodeImportLibraryRequired),
    }

    const node_library = if (context.options.node_library) |path|
        std.fs.path.resolve(context.allocator, &.{path}) catch |err| return self.failure.save(err)

    else
        null;

    const native = &self.node_sources.?;

    defer self.releaseNodeSources();

    const node: []const node_resources.File = &native.files;
    const napi: []const node_resources.File = &native.napi;
    const node_paths = zx.memory.borrowTextColumn("path", node);
    const node_sources = zx.memory.borrowTextColumn("source", node);
    const napi_paths = zx.memory.borrowTextColumn("path", napi);
    const napi_sources = zx.memory.borrowTextColumn("source", napi);

    source.workspace_host_resources.executeIn(context.allocator, &.{
        .directory = self.workspace.directory,
        .separator = &.{std.fs.path.sep},
        .node = &.{ .count = node.len, .paths = @ptrCast(&node_paths), .sources = @ptrCast(&node_sources) },
        .napi = &.{ .count = napi.len, .paths = @ptrCast(&napi_paths), .sources = @ptrCast(&napi_sources) },
    }, context.io) catch |err| return self.failure.save(err);

    return node_library;
}
