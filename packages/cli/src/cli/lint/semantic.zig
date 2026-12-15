const std = @import("std");
const collection = @import("../rx/collection.zig");
const Compile = @import("../compilation/state.zig");
const project_loader = @import("../project.zig");
const library = @import("../library/analyze.zig");
const lint_source = @import("source.zig");
const rule = @import("cli_source").lint_semantics;
const Input = rule.Input;
const SemanticProject = std.meta.Child(@FieldType(Input, "project"));
const LintItem = std.meta.Elem(std.meta.Child(@FieldType(Input, "items")));
const SourceInput = std.meta.Child(@FieldType(Input, "source_result"));

const Resources = struct {
    syntax: lint_source.Syntax = .{},
    loaded: project_loader.Loaded = undefined,
    collection: ?collection.Result = null,
    analyzed: ?library.Result = null,
    fn deinit(self: *Resources) void {
        self.syntax.deinit();

        if (self.analyzed) |*analyzed| analyzed.deinit();
        if (self.collection) |*loaded| loaded.deinit();
    }
};

pub fn run(context: Compile.Context) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    var scoped = context;

    scoped.allocator = arena.allocator();

    return execute(scoped, &arena) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

        try scoped.writeOperationFailure(context.options.input, "semantic lint", err);

        return .failed;
    };
}

const CheckedFile = struct {
    path: []const u8,
    source: []const u8,
};

fn execute(context: Compile.Context, arena: *std.heap.ArenaAllocator) !Compile.Status {
    var resources: Resources = .{};

    defer resources.deinit();

    var stores: @import("cli_source").@"lint_semantics.State" = .{ .arena = arena };

    defer stores.deinit();

    try stores.initialize();

    var pending: SourceInput = undefined;
    var checked_files: std.ArrayList(CheckedFile) = .empty;
    var seen_paths: std.StringHashMapUnmanaged(void) = .empty;

    var input = try @import("cli_source").initial_lint_semantics.executeIn(arena.allocator(), .{
        .options = context.options,
        .formatting_notice = @import("lint").source.formatting_required,
    });

    while (true) {
        const step = try rule.execute(arena, input, &stores, context.io);

        input = step.next;

        switch (step.stage) {
            .Start => unreachable,
            .Load => {
                input.project = try loadProject(&resources, context, input.manifest);

                if (input.project) |project| input.no_comments = project.no_comments;
            },
            .AnalyzeLibrary, .AnalyzeGateway => {
                input.items = try analyzeLibrary(&resources, context, step.exports);
                input.valid = input.items != null;
            },
            .CollectStore => input.valid = try collectStore(&resources, context, step.root.?, step.path.?, step.entry.?),
            .CheckTypes => input.valid = try @import("../rx/store_types.zig").validate(context.io, context.allocator, resources.collection.?.data, resources.loaded.project, context.stderr),
            .GatewayStart => {},
            .GatewayCollect => {
                const planned = step.gateway_analysis.?;

                if (planned.failure) |failure| return switch (failure) {
                    inline else => |tag| @field(anyerror, @tagName(tag)),
                };

                const paths = planned.paths.?;
                resources.loaded.project.entry = input.gateway_entry.?;

                resources.collection = try collection.load(context.allocator, .{
                    .io = context.io, .root = paths.root, .entry = paths.owner, .project = resources.loaded.project,
                    .writer = context.stderr, .gateway_execution = true,
                });

                input.gateway_routes = if (resources.collection) |*documents| documents.gateway_routes orelse return error.ExpectedGateway else null;
            },
            .CheckSource, .CheckSpecial => {
                const syntax = step.syntax.?;

                pending = syntax.source;

                try resources.syntax.apply(context.allocator, &pending, syntax.effect);

                if (pending.issue == null and (syntax.effect == .FormatZx or syntax.effect == .FormatRx)) {
                    const gop = try seen_paths.getOrPut(context.allocator, pending.input_path);

                    if (!gop.found_existing) {
                        const path_copy = try context.allocator.dupe(u8, pending.input_path);
                        const source_copy = try context.allocator.dupe(u8, pending.source);
                        gop.key_ptr.* = path_copy;

                        try checked_files.append(context.allocator, .{ .path = path_copy, .source = source_copy });
                    }
                }

                input.source_result = pending;
            },
            .Link => {
                if (resources.analyzed) |*analyzed| {
                    var linked = try analyzed.link(context.allocator);

                    linked.deinit();
                }
            },
            .Done => {
                const status = try report(context, step);

                if (status != .success) return status;

                var has_policy_errors = false;

                for (checked_files.items) |item| {
                    if (try @import("policy.zig").reportFileChecks(context.allocator, context.io, item.path, item.source, context.stderr)) {
                        has_policy_errors = true;
                    }
                }

                return if (has_policy_errors) .failed else .success;
            },
        }
    }
}

fn report(context: Compile.Context, step: anytype) !Compile.Status {
    if (step.command_failure == .MissingPublicModules) return error.MissingPublicModules;
    if (step.diagnostic) |message| try context.stderr.writeAll(message);
    if (step.configuration) |result| _ = try context.writeConfiguration(result);

    return step.completed orelse return error.InvalidSemanticInput;
}

fn loadProject(resources: *Resources, context: Compile.Context, is_manifest: bool) !?SemanticProject {
    resources.loaded = try project_loader.load(context.io, context.allocator, context.options.input, context.options.project);

    if (resources.loaded.diagnostic) |message| {
        try context.stderr.print("{s}\n", .{message});

        return null;
    }

    if (!is_manifest) resources.loaded.config.library = null;

    const from_config = if (resources.loaded.config.lint) |lint_cfg| lint_cfg.no_comments else null;

    const no_comments = context.options.no_comments orelse from_config orelse try @import("cli_source").lint_resolve_config.executeIn(context.allocator, .{
        .start_dir = resources.loaded.project.root_dir,
        .project_manifest = context.options.project,
    }, context.io);

    return .{
        .root = resources.loaded.project.root_dir,
        .entry = if (is_manifest) resources.loaded.config.entry else resources.loaded.project.entry,
        .has_exports = resources.loaded.config.exports.len != 0,
        .has_library = resources.loaded.config.library != null,
        .no_comments = no_comments,
    };
}

const ExportRows = @FieldType(project_loader.Config, "exports");

fn analyzeLibrary(resources: *Resources, context: Compile.Context, exports: ?ExportRows) !?[]const LintItem {
    var loaded = resources.loaded;

    loaded.config.exports = exports orelse loaded.config.exports;

    resources.analyzed = try library.run(context.allocator, .{
        .io = context.io,
        .backing = context.backing,
        .loaded = loaded,
        .writer = context.stderr,
    });

    const analyzed = &(resources.analyzed orelse return null);

    return try collectItems(context.allocator, analyzed.modules, resources.loaded.project.root_dir);
}

fn collectItems(allocator: std.mem.Allocator, modules: []const library.Module, root: []const u8) ![]const LintItem {
    const zx = @import("zx");
    const items_rule = @import("cli_source").lint_reachable_items;
    const paths = zx.memory.borrowListColumn([]const u8, "sources", "path", modules);
    const contents = zx.memory.borrowListColumn([]const u8, "sources", "source", modules);
    const stores = zx.memory.borrowListColumn([]const u8, "store_definitions", "source_path", modules);

    return items_rule.executeIn(allocator, .{
        .root = root,
        .modules = modules.len,
        .paths = zx.columns.columns(@FieldType(items_rule.Input, "paths"), paths),
        .contents = zx.columns.columns(@FieldType(items_rule.Input, "contents"), contents),
        .stores = zx.columns.columns(@FieldType(items_rule.Input, "stores"), stores),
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

pub fn runWorkspace(context: Compile.Context) !Compile.Status {
    return executeWorkspace(context) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

        try context.writeOperationFailure(context.options.input, "workspace lint", err);

        return .failed;
    };
}

fn executeWorkspace(context: Compile.Context) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    const rules = @import("cli_source");
    const Inputs = @import("watch_inputs").Inputs;
    const resolve = rules.lint_workspace_plan;
    const initial = @import("../../package/project.zig").initialWorkspaceStore;
    var host = try Inputs.StoreHost(resolve, initial).init(allocator, null);

    const prepared = resolve.executeIn(allocator, .{ .path = context.options.input, .limit = std.math.maxInt(usize) }, &host, context.io) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return err;

        try context.writeOperationFailure(context.options.input, null, err);

        return .failed;
    };

    if (prepared.manifest_required) return error.WorkspaceManifestRequired;
    if (prepared.diagnostic) |message| try context.stderr.print("{s}\n", .{message});

    var input = try rules.initial_lint_workspace.executeIn(allocator, .{ .options = context.options, .plan = prepared.plan orelse return .failed });

    while (true) {
        const step = try rules.lint_workspace.executeIn(allocator, input, context.io);

        const status = switch (step.stage) {
            .CheckMember => member: {
                var context_member = context;
                context_member.options = step.member_options.?;

                break :member try run(context_member);
            },
            .ReportMember => try reportWorkspaceMember(context, step.path.?, step.configuration.?),
            .Done => return if (step.status.? == .Valid) .success else .failed,
        };

        input.index = step.index.?;
        input.valid = step.valid.?;
        input.member_valid = status == .success;
    }
}

fn reportWorkspaceMember(context: Compile.Context, path: []const u8, result: anytype) !Compile.Status {
    return context.writeConfiguration(result) catch |err| {
        try context.writeOperationFailure(path, "configuration", err);

        return .failed;
    };
}
