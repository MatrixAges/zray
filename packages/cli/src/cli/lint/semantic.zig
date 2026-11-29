const std = @import("std");
const rx = @import("rx");
const collection = @import("../rx/collection.zig");
const gateway = @import("../rx/gateway/analyze.zig");
const Compile = @import("../compilation/state.zig");
const project_loader = @import("../project.zig");
const manifest = @import("../../package/manifest/model.zig");
const configuration = @import("../configuration/root.zig");
const library = @import("../library/analyze.zig");
const lint_source = @import("source.zig");
const rule = @import("cli_source").lint_semantics;
const abi = @import("cli_abi").layouts.@"zig:lint_workflow_host";
const Input = std.meta.Child(rule.Input);
const Special = std.meta.Child(std.meta.Child(@FieldType(Input, "special")));
const Reachable = std.meta.Child(std.meta.Child(@FieldType(Input, "continuation")));
const SourceInput = std.meta.Child(std.meta.Child(@FieldType(Reachable, "pending")));
const Store0 = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
const Store1 = std.meta.Child(@FieldType(rule.zx_pending, "store_1"));

const StoreHost = struct {
    store_0: *Store0,
    store_1: *Store1,
    pub fn commit(self: *StoreHost, pending: rule.zx_pending) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
        if (pending.store_1) |next| self.store_1.* = next;
    }
};

fn initialStore(comptime Pointer: type) Pointer {
    if (@hasField(std.meta.Child(Pointer), "paths")) return &.{ .paths = &.{} };

    return &.{ .result = null };
}

const Resources = struct {
    syntax: lint_source.Syntax = .{},
    loaded: project_loader.Loaded = undefined,
    collection: ?collection.Result = null,
    functions: []const rx.TextSource = &.{},
    gateway: ?gateway.Result = null,
    analyzed: ?library.Result = null,
    fn deinit(self: *Resources) void {
        self.syntax.deinit();

        if (self.analyzed) |*analyzed| analyzed.deinit();
        if (self.gateway) |*analyzed| analyzed.deinit();
        if (self.collection) |*loaded| loaded.deinit();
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
    var resources: Resources = .{};

    defer resources.deinit();

    var store_0 = initialStore(Store0);
    var store_1 = initialStore(Store1);
    var host: StoreHost = .{ .store_0 = &store_0, .store_1 = &store_1 };
    var project: abi.SemanticProject = undefined;
    var continuation: Reachable = undefined;
    var special: Special = undefined;
    var pending: SourceInput = undefined;

    var input: Input = .{
        .stage = .Start,
        .gateway = false,
        .special = null,
        .continuation = null,
        .manifest = false,
        .valid = false,
        .project = null,
        .items = null,
        .maximum_lines = context.options.max_lines,
        .configuration = &.{
            .path = context.options.input,
            .input_path = context.options.input,
            .explicit_kind = configuration.toLayout(context.options.config_kind),
            .linting = context.options.linting,
            .check = context.options.check,
            .write = context.options.write,
        },
    };

    while (true) {
        const step = try rule.execute(arena, &input, &host, context.io);

        input.stage = step.stage;

        switch (step.stage) {
            .Start => unreachable,
            .Load => {
                input.manifest = step.manifest.?;

                input.project = if (try loadProject(&resources, context, input.manifest)) |view| loaded: {
                    project = view;

                    break :loaded &project;
                } else null;
            },
            .AnalyzeLibrary => {
                input.items = try analyzeLibrary(&resources, context, step.entry);
                input.valid = input.items != null;
            },
            .CollectStore => input.valid = try collectStore(&resources, context, step.root.?, step.path.?, step.entry.?),
            .CollectTypes => input.valid = try collectTypes(&resources, context),
            .CheckTypes => input.valid = try @import("../rx/store_types.zig").validate(context.io, context.allocator, resources.collection.?.data, resources.functions, resources.loaded.project, context.stderr),
            .AnalyzeGateway => {
                const result = try analyzeGateway(&resources, context, step.path.?);

                input.items = result.services;
                input.valid = result.valid;
            },
            .CheckSource, .CheckSpecial => {
                continuation = if (step.special) |request| request.continuation.?.* else step.continuation.?.*;
                pending = continuation.pending.?.*;

                try resources.syntax.apply(context.allocator, &pending, continuation.effect.?);

                continuation.pending = &pending;
                input.continuation = &continuation;

                if (step.special) |request| {
                    special = request.*;
                    special.continuation = &continuation;
                    input.special = &special;
                } else {
                    input.gateway = step.gateway.?;
                }
            },
            .Link => {
                var linked = if (step.gateway.?)
                    try resources.gateway.?.link(context.allocator)

                else
                    try resources.analyzed.?.link(context.allocator);

                if (linked) |*result| result.deinit();
            },
            .Done => return report(context, step),
        }
    }
}

fn report(context: Compile.Context, step: anytype) !Compile.Status {
    const outcome = step.outcome.?;

    if (outcome == .MissingPublicModules) return error.MissingPublicModules;

    if (step.failure) |failure| {
        if (failure.error_name) |name| {
            try context.stderr.print("{s}: semantic lint: {s}\n", .{ context.options.input, name });
        } else {
            _ = try @import("source.zig").report(context.stderr, failure.path, failure.result.?);
        }
    }

    if (step.configuration) |result| _ = try configuration.report(context, result);

    return switch (outcome) {
        .Valid => .success,
        .Invalid => .failed,
        .InvalidInput => error.InvalidSemanticInput,
        .MissingPublicModules => unreachable,
    };
}

fn loadProject(resources: *Resources, context: Compile.Context, is_manifest: bool) !?abi.SemanticProject {
    resources.loaded = try project_loader.load(context.io, context.allocator, context.options.input, context.options.project);

    if (resources.loaded.diagnostic) |message| {
        try context.stderr.print("{s}\n", .{message});

        return null;
    }

    if (!is_manifest) resources.loaded.config.library = null;

    return .{
        .root = resources.loaded.project.root_dir,
        .entry = if (is_manifest) resources.loaded.config.entry else resources.loaded.project.entry,
        .has_exports = resources.loaded.config.exports.len != 0,
    };
}

fn analyzeLibrary(resources: *Resources, context: Compile.Context, entry: ?[]const u8) !?[]const *const abi.LintItem {
    var loaded = resources.loaded;
    const fallback: [1]manifest.Export = if (entry) |path| .{.{ .path = ".", .source = path }} else undefined;

    if (entry != null) loaded.config.exports = &fallback;

    resources.analyzed = try library.run(context.allocator, .{
        .io = context.io,
        .backing = context.backing,
        .loaded = loaded,
        .writer = context.stderr,
    });

    const analyzed = &(resources.analyzed orelse return null);

    return try collectItems(context.allocator, analyzed.modules, resources.loaded.project.root_dir);
}

fn collectItems(allocator: std.mem.Allocator, modules: []const library.Module, root: []const u8) ![]const *const abi.LintItem {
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

fn collectStore(resources: *Resources, context: Compile.Context, root: []const u8, path: []const u8, entry: []const u8) !bool {
    resources.loaded.project.entry = path;

    resources.collection = try collection.load(context.allocator, .{
        .io = context.io,
        .root = root,
        .entry = entry,
        .writer = context.stderr,
        .project = resources.loaded.project,
    });

    return resources.collection != null;
}

fn collectTypes(resources: *Resources, context: Compile.Context) !bool {
    const loaded = &resources.collection.?.data;

    resources.functions = (try @import("../rx/type_sources.zig").collect(context.allocator, .{
        .io = context.io,
        .project = resources.loaded.project,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .functions = loaded.functions,
        .writer = context.stderr,
    })) orelse return false;

    return true;
}

const GatewayResult = struct {
    valid: bool,
    services: ?[]const *const abi.LintItem,
};

fn analyzeGateway(resources: *Resources, context: Compile.Context, path: []const u8) !GatewayResult {
    var loaded = resources.loaded;
    loaded.project.entry = path;

    resources.gateway = try gateway.run(context.allocator, .{
        .io = context.io,
        .loaded = loaded,
        .writer = context.stderr,
    });

    const analyzed = &(resources.gateway orelse return .{ .valid = false, .services = null });

    const services = if (analyzed.services) |*result|
        try collectItems(context.allocator, result.modules, resources.loaded.project.root_dir)
    else
        null;

    return .{ .valid = true, .services = services };
}

pub fn runWorkspace(context: Compile.Context) !Compile.Status {
    return executeWorkspace(context) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try context.stderr.print("{s}: workspace lint: {s}\n", .{ context.options.input, @errorName(err) });

        return .failed;
    };
}

fn executeWorkspace(context: Compile.Context) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    const rules = @import("cli_source");
    const Inputs = @import("watch_inputs").Inputs;
    const collect = rules.workspace_collect;
    const resolve = rules.lint_workspace_plan;
    const initial = @import("../../package/project.zig").initialWorkspaceStore;
    const Snapshot = @FieldType(std.meta.Child(resolve.Input), "snapshot");
    var snapshot: ?Snapshot = null;

    var input: std.meta.Child(rules.lint_workspace.Input) = .{
        .stage = .Start,
        .configuration = &.{
            .path = context.options.input,
            .input_path = context.options.input,
            .explicit_kind = configuration.toLayout(context.options.config_kind),
            .linting = context.options.linting,
            .check = context.options.check,
            .write = context.options.write,
        },
        .plan = null,
        .diagnostic = null,
        .index = 0,
        .valid = true,
        .member_valid = null,
    };

    while (true) {
        const step = try rules.lint_workspace.executeIn(allocator, &input, context.io);

        input.stage = step.stage;

        switch (step.stage) {
            .Start => unreachable,
            .Discover => {
                var host = try Inputs.StoreHost(collect, initial).init(allocator, null);

                const result = collect.executeIn(allocator, &.{
                    .path = context.options.input,
                    .registration = null,
                    .member = null,
                    .root = null,
                }, &host, context.io) catch |err| {
                    if (err == error.OutOfMemory) return err;

                    input.diagnostic = try workspaceDiagnostic(allocator, context.options.input, err);

                    continue;
                };

                input.diagnostic = result.diagnostic;
                snapshot = result.snapshot;
            },
            .Resolve => {
                var host = try Inputs.StoreHost(resolve, null).init(allocator, null);

                const result = resolve.executeIn(allocator, &.{
                    .path = context.options.input,
                    .snapshot = snapshot.?,
                    .limit = std.math.maxInt(usize),
                }, &host, context.io) catch |err| {
                    if (err == error.OutOfMemory) return err;

                    input.diagnostic = try workspaceDiagnostic(allocator, context.options.input, err);

                    continue;
                };

                input.plan = result.plan;
                input.diagnostic = result.diagnostic;
            },
            .CheckMember, .ReportMember => {
                var member = context;

                member.options.input = step.path.?;

                const status = if (step.configuration) |result| try reportWorkspaceMember(member, result) else status: {
                    member.options.project = input.plan.?.root_manifest;
                    member.options.workspace_lint = false;
                    member.options.semantic_lint = true;

                    break :status try run(member);
                };

                input.index = step.index.?;
                input.valid = step.valid.?;
                input.member_valid = status == .success;
            },
            .Done => {
                if (step.diagnostic) |message| try context.stderr.print("{s}\n", .{message});

                return switch (step.status.?) {
                    .Valid => .success,
                    .Invalid => .failed,
                    .ManifestRequired => error.WorkspaceManifestRequired,
                };
            },
        }
    }
}

fn reportWorkspaceMember(context: Compile.Context, result: anytype) !Compile.Status {
    return configuration.report(context, result) catch |err| {
        try context.stderr.print("{s}: configuration: {s}\n", .{ context.options.input, @errorName(err) });

        return .failed;
    };
}

fn workspaceDiagnostic(allocator: std.mem.Allocator, path: []const u8, err: anyerror) ![]const u8 {
    return std.fmt.allocPrint(allocator, "{s}: {s}", .{ path, @errorName(err) });
}
