const std = @import("std");
const rx = @import("rx");
const collection = @import("../rx/collection.zig");
const gateway = @import("../rx/gateway/analyze.zig");
const Compile = @import("../compilation/state.zig");
const project_loader = @import("../project.zig");
const model = @import("../../package/manifest/model.zig");
const configuration = @import("../configuration/root.zig");
const library = @import("../library/analyze.zig");
const effects = @import("../sources/effects.zig");
const Error = effects.Error;
const rule = @import("cli_source").lint_semantics;
const abi = @import("cli_abi").layouts.@"zig:lint_workflow_host";
const SemanticProject = abi.SemanticProject;
const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub const State = struct {
    context: *const Compile.Context,
    workspace: ?@import("../../package/workspace.zig").Result = null,
    loaded: project_loader.Loaded = undefined,
    collection: ?collection.Result = null,
    functions: []const rx.TextSource = &.{},
    gateway: ?gateway.Result = null,
    analyzed: ?library.Result = null,
    failure: effects.Failure = .{},
    pub fn get(handle: *const anyopaque) *State {
        return effects.state(State, handle);
    }
};

pub fn run(context: Compile.Context) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    var scoped = context;

    scoped.allocator = arena.allocator();

    return execute(scoped, &arena) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try context.stderr.print("{s}: semantic lint: {s}\n", .{ context.options.input, @errorName(err) });

        return .failed;
    };
}

fn execute(context: Compile.Context, arena: *std.heap.ArenaAllocator) !Compile.Status {
    var state: State = .{ .context = &context };
    const reference = &state;

    defer {
        if (state.analyzed) |*analyzed| analyzed.deinit();
        if (state.gateway) |*analyzed| analyzed.deinit();
        if (state.collection) |*loaded| loaded.deinit();
    }

    var visited: StoreState = &.{ .paths = &.{} };
    var host: StoreHost = .{ .store_0 = &visited };

    const outcome = rule.execute(arena, &.{
        .host = @ptrCast(&reference),
        .maximum_lines = context.options.max_lines,
        .configuration = &.{
            .path = context.options.input,
            .input_path = context.options.input,
            .explicit_kind = configuration.toLayout(context.options.config_kind),
            .linting = context.options.linting,
            .check = context.options.check,
            .write = context.options.write,
        },
    }, &host, context.io) catch |err| return state.failure.unwrap(err);

    if (outcome.outcome == .MissingPublicModules) return error.MissingPublicModules;

    if (outcome.failure) |failure| {
        if (failure.error_name) |name| {
            try context.stderr.print("{s}: semantic lint: {s}\n", .{ context.options.input, name });
        } else {
            _ = try @import("source.zig").report(context.stderr, failure.path, failure.result.?);
        }
    }

    if (outcome.configuration) |result| _ = try configuration.report(context, result);

    return switch (outcome.outcome) {
        .Valid => .success,
        .Invalid => .failed,
        .InvalidInput => error.InvalidSemanticInput,
        .MissingPublicModules => unreachable,
    };
}

pub fn loadSemanticProject(allocator: std.mem.Allocator, handle: *const anyopaque, manifest: bool) (Error || std.mem.Allocator.Error)!?*const SemanticProject {
    const self = State.get(handle);
    const context = self.context;

    self.loaded = project_loader.load(context.io, context.allocator, context.options.input, context.options.project) catch |err| return self.failure.save(err);

    if (self.loaded.diagnostic) |message| {
        context.stderr.print("{s}\n", .{message}) catch |err| return self.failure.save(err);

        return null;
    }

    if (!manifest) self.loaded.config.library = null;

    const view = try allocator.create(SemanticProject);

    view.* = .{
        .root = self.loaded.project.root_dir,
        .entry = if (manifest) self.loaded.config.entry else self.loaded.project.entry,
        .has_exports = self.loaded.config.exports.len != 0,
    };

    return view;
}

pub fn analyzeSemanticLibrary(handle: *const anyopaque, export_override: ?[]const u8) Error!?[]const *const abi.LintItem {
    const self = State.get(handle);
    const context = self.context;
    var loaded = self.loaded;
    const fallback: [1]model.Export = if (export_override) |entry| .{.{ .path = ".", .source = entry }} else undefined;

    if (export_override != null) loaded.config.exports = &fallback;

    self.analyzed = library.run(context.allocator, .{
        .io = context.io,
        .backing = context.backing,
        .loaded = loaded,
        .writer = context.stderr,
    }) catch |err| return self.failure.save(err);

    const analyzed = &(self.analyzed orelse return null);

    return collectItems(context.allocator, analyzed.modules, self.loaded.project.root_dir) catch |err| return self.failure.save(err);
}

pub fn collectItems(allocator: std.mem.Allocator, modules: []const library.Module, root: []const u8) ![]const *const abi.LintItem {
    const memory = @import("zx").memory;
    const paths = memory.borrowListColumn([]const u8, "sources", "path", modules);
    const contents = memory.borrowListColumn([]const u8, "sources", "source", modules);
    const stores = memory.borrowListColumn([]const u8, "store_definitions", "source_path", modules);

    return @import("cli_source").lint_reachable_items.executeIn(allocator, &.{
        .root = root,
        .modules = modules.len,
        .paths = @ptrCast(&paths),
        .contents = @ptrCast(&contents),
        .stores = @ptrCast(&stores),
    });
}

pub fn linkSemanticLibrary(handle: *const anyopaque, is_gateway: bool) Error!void {
    const self = State.get(handle);
    const allocator = self.context.allocator;

    var linked: ?@import("compiler").library.Result = if (is_gateway)
        self.gateway.?.link(allocator) catch |err| return self.failure.save(err)

    else
        self.analyzed.?.link(allocator) catch |err| return self.failure.save(err);

    if (linked) |*result| result.deinit();
}

pub fn collectLintStore(handle: *const anyopaque, root: []const u8, path: []const u8, entry: []const u8) Error!bool {
    const self = State.get(handle);
    const context = self.context;
    var project = self.loaded.project;

    project.entry = path;

    self.collection = collection.load(context.allocator, .{
        .io = context.io,
        .root = root,
        .entry = entry,
        .writer = context.stderr,
        .project = project,
    }) catch |err| return self.failure.save(err);

    return self.collection != null;
}

pub fn collectLintStoreTypes(handle: *const anyopaque, path: []const u8) Error!bool {
    const self = State.get(handle);
    const context = self.context;
    const loaded = &self.collection.?.data;
    var project = self.loaded.project;
    project.entry = path;

    self.functions = (@import("../rx/type_sources.zig").collect(context.allocator, .{
        .io = context.io,
        .project = project,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .functions = loaded.functions,
        .writer = context.stderr,
    }) catch |err| return self.failure.save(err)) orelse return false;

    return true;
}

pub fn checkLintStoreTypes(handle: *const anyopaque, path: []const u8) Error!bool {
    const self = State.get(handle);
    const context = self.context;
    var project = self.loaded.project;

    project.entry = path;

    return @import("../rx/store_types.zig").validate(context.io, context.allocator, self.collection.?.data, self.functions, project, context.stderr) catch |err| self.failure.save(err);
}

pub fn analyzeLintGateway(allocator: std.mem.Allocator, handle: *const anyopaque, path: []const u8) (Error || std.mem.Allocator.Error)!*const abi.LintGateway {
    const self = State.get(handle);
    const context = self.context;
    var loaded = self.loaded;
    loaded.project.entry = path;

    self.gateway = gateway.run(context.allocator, .{
        .io = context.io,
        .loaded = loaded,
        .writer = context.stderr,
    }) catch |err| return self.failure.save(err);

    const view = try allocator.create(abi.LintGateway);

    view.* = .{ .valid = self.gateway != null, .services = null };

    if (self.gateway) |*analyzed| {
        if (analyzed.services) |*services| {
            view.services = collectItems(context.allocator, services.modules, self.loaded.project.root_dir) catch |err| return self.failure.save(err);
        }
    }

    return view;
}
