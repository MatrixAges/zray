const std = @import("std");
const lint_io_ops = @import("cli_source").lint_io_ops;
const lint_exports = @import("cli_source").lint_exports;
const compiler = @import("compiler");
const collection = @import("../rx/collection.zig");
const Compile = @import("../compilation/state.zig");
const project_loader = @import("../project.zig");
const std_bundle = @import("../std_bundle/root.zig");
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

pub const UnreferencedTarget = struct {
    collector: *compiler.unreferenced.Collector,
    base_root: []const u8,
};

fn markEntryReachable(target: UnreferencedTarget, allocator: std.mem.Allocator, path: []const u8, member_root: []const u8) !void {
    const norm = try compiler.unreferenced.normalizeWorkspacePath(allocator, path, member_root, target.base_root);

    try target.collector.markEntry(norm);
    try target.collector.markReachable(norm);
}

fn finishUnreferenced(collector: *compiler.unreferenced.Collector, allocator: std.mem.Allocator, stderr: *std.Io.Writer, fail_on_findings: bool) !Compile.Status {
    var unref_report = try collector.buildReport(allocator, &.{});

    defer unref_report.deinit();

    for (unref_report.findings) |finding| try compiler.unreferenced.formatFinding(stderr, finding);
    try stderr.flush();

    return if (fail_on_findings and unref_report.findings.len != 0) .failed else .success;
}

pub fn run(context: Compile.Context) !Compile.Status {
    return runWithUnreferenced(context, null);
}

pub fn runWithUnreferenced(context: Compile.Context, unref_target: ?UnreferencedTarget) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    var scoped = context;

    scoped.allocator = arena.allocator();

    return execute(scoped, &arena, unref_target) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

        try scoped.writeOperationFailure(context.options.input, "semantic lint", err);

        return .failed;
    };
}

const CheckedFile = struct {
    path: []const u8,
    source: []const u8,
};

fn execute(context: Compile.Context, arena: *std.heap.ArenaAllocator, shared_unref: ?UnreferencedTarget) !Compile.Status {
    var resources: Resources = .{};

    defer resources.deinit();

    var stores: @import("cli_source").@"lint_semantics.State" = .{ .arena = arena };

    defer stores.deinit();

    try stores.initialize();

    var local_collector: ?compiler.unreferenced.Collector = if (shared_unref == null and context.options.report_unreferenced)
        compiler.unreferenced.Collector.init(context.allocator)

    else
        null;

    defer if (local_collector) |*u| u.deinit();

    var member_root: []const u8 = "";
    var member_base_root: []const u8 = "";
    var active_target: ?UnreferencedTarget = shared_unref;
    var pending: SourceInput = undefined;
    var checked_files: std.ArrayList(CheckedFile) = .empty;
    var seen_paths: std.StringHashMapUnmanaged(void) = .empty;

    var input = try lint_exports.initial_lint_semantics(arena.allocator(), &.{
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

                if (input.project) |project| {
                    input.no_comments = project.no_comments;

                    if (shared_unref != null or local_collector != null) {
                        const raw_root = resources.loaded.project.root_dir;

                        member_root = std.Io.Dir.cwd().realPathFileAlloc(context.io, raw_root, context.allocator) catch raw_root;

                        if (local_collector) |*u| {
                            member_base_root = member_root;
                            active_target = .{ .collector = u, .base_root = member_base_root };
                        }

                        if (active_target) |target| {
                            if (context.options.project != null or input.manifest or resources.loaded.config.name.len != 0) {
                                const all_files = try @import("../loop_copy.zig").collectProjectSourceFiles(context.io, context.allocator, member_root, true);

                                for (all_files) |file_path| {
                                    const norm = try compiler.unreferenced.normalizeWorkspacePath(context.allocator, file_path, member_root, target.base_root);

                                    try target.collector.markAll(norm);
                                }
                            }
                        }
                    }
                }
            },
            .AnalyzeLibrary, .AnalyzeGateway => {
                input.items = try analyzeLibrary(&resources, context, step.exports, active_target, member_root);
                input.valid = input.items != null;
            },
            .CollectStore => {
                input.valid = try collectStore(&resources, context, step.root.?, step.path.?, step.entry.?);

                if (input.valid) if (active_target) |target|
                    try markEntryReachable(target, context.allocator, resources.loaded.project.entry, member_root);
            },
            .CheckTypes => {
                const store_files = resources.collection.?.data.stores;

                input.valid = store_files.len == 0;

                if (!input.valid) {
                    const location = store_files[0].node.location;

                    const text = try @import("cli_source").rx_exports.cli_diagnostic(context.allocator, &.{
                        .path = store_files[0].path,
                        .code = "module",
                        .message = ".store.rx has been removed; use .state.zx with createState and <State>",
                        .position = .{ .line = location.line, .column = location.column },
                        .source = null,
                    });

                    try context.stderr.writeAll(text);
                }
            },
            .GatewayStart => {},
            .GatewayCollect => {
                const planned = step.gateway_analysis.?;

                if (planned.failure) |failure| return switch (failure) {
                    inline else => |tag| @field(anyerror, @tagName(tag)),
                };

                const paths = planned.paths.?;
                resources.loaded.project.entry = input.gateway_entry.?;

                resources.collection = try collection.load(context.allocator, .{
                    .io = context.io,
                    .root = paths.root,
                    .entry = paths.owner,
                    .project = resources.loaded.project,
                    .writer = context.stderr,
                    .gateway_execution = true,
                });

                if (resources.collection != null) if (active_target) |target|
                    try markEntryReachable(target, context.allocator, paths.owner, member_root);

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
                    if (try lint_source.reportPolicyChecks(context.allocator, context.io, item.path, item.source, context.stderr)) {
                        has_policy_errors = true;
                    }
                }

                if (has_policy_errors) return .failed;

                const standalone = !input.manifest and resources.loaded.config.name.len == 0 and context.options.project == null;

                if (!standalone and checked_files.items.len > 1) {
                    var public_paths: std.ArrayList([]const u8) = .empty;

                    if (resources.loaded.config.entry) |entry| try public_paths.append(context.allocator, try std.fs.path.resolve(context.allocator, &.{ resources.loaded.project.root_dir, entry }));
                    for (resources.loaded.config.exports) |exp| try public_paths.append(context.allocator, try std.fs.path.resolve(context.allocator, &.{ resources.loaded.project.root_dir, exp.source }));

                    const hints = try @import("lint").source.collectTupleInputHints(context.allocator, resources.loaded.project.root_dir, standalone, public_paths.items, checked_files.items);

                    if (hints.len != 0) {
                        try context.stderr.writeAll(hints);
                        try context.stderr.flush();
                    }
                }

                if (local_collector) |*u| return finishUnreferenced(u, context.allocator, context.stderr, context.options.fail_on_findings);

                return .success;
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

    _ = try std_bundle.apply(context.io, context.allocator, &resources.loaded.project, context.options.std_bundle, context.environment);

    if (!is_manifest) resources.loaded.config.library = null;

    const from_config = if (resources.loaded.config.lint) |lint_cfg| lint_cfg.no_comments else null;

    const no_comments = context.options.no_comments orelse from_config orelse (try lint_io_ops.executeIn(context.allocator, .{
        .op = .ResolveConfig,
        .initial_source = null,
        .batch_collect = null,
        .workspace_run = null,
        .policy_check = null,
        .resolve_config = .{ .start_dir = resources.loaded.project.root_dir, .project_manifest = context.options.project },
    }, context.io)).resolve_config.?;

    return .{
        .root = resources.loaded.project.root_dir,
        .entry = if (is_manifest) resources.loaded.config.entry else resources.loaded.project.entry,
        .has_exports = resources.loaded.config.exports.len != 0,
        .has_library = resources.loaded.config.library != null,
        .no_comments = no_comments,
    };
}

const ExportRows = @FieldType(project_loader.Config, "exports");

fn analyzeLibrary(resources: *Resources, context: Compile.Context, exports: ?ExportRows, unref_target: ?UnreferencedTarget, member_root: []const u8) !?[]const LintItem {
    var loaded = resources.loaded;
    loaded.config.exports = exports orelse loaded.config.exports;

    var member_collector: ?compiler.unreferenced.Collector = if (unref_target != null)
        compiler.unreferenced.Collector.init(context.allocator)

    else
        null;

    defer if (member_collector) |*u| u.deinit();

    resources.analyzed = try library.run(context.allocator, .{
        .io = context.io,
        .backing = context.backing,
        .loaded = loaded,
        .writer = context.stderr,
        .unreferenced_sink = if (member_collector) |*u| u else null,
    });

    const analyzed = &(resources.analyzed orelse return null);

    if (unref_target) |target| {
        if (member_collector) |*u| try target.collector.mergeFrom(u, member_root, target.base_root);
    }

    return try collectItems(context.allocator, analyzed.modules, resources.loaded.project.root_dir);
}

fn collectItems(allocator: std.mem.Allocator, modules: []const library.Module, root: []const u8) ![]const LintItem {
    const zx = @import("zx");
    const ItemsInput = zx.facade.DerefOne(@typeInfo(@TypeOf(lint_exports.lint_reachable_items)).@"fn".param_types[1].?);
    const paths = zx.memory.borrowListColumn([]const u8, "sources", "path", modules);
    const contents = zx.memory.borrowListColumn([]const u8, "sources", "source", modules);
    const stores = zx.memory.borrowListColumn([]const u8, "store_definitions", "source_path", modules);

    return lint_exports.lint_reachable_items(allocator, &.{
        .root = root,
        .modules = modules.len,
        .paths = zx.columns.columns(@FieldType(ItemsInput, "paths"), paths),
        .contents = zx.columns.columns(@FieldType(ItemsInput, "contents"), contents),
        .stores = zx.columns.columns(@FieldType(ItemsInput, "stores"), stores),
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

    const plan = prepared.plan orelse return .failed;
    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(context.io, ".", allocator);
    const base_root = std.Io.Dir.cwd().realPathFileAlloc(context.io, plan.root, allocator) catch try std.fs.path.resolve(allocator, &.{ cwd, plan.root });

    var unref_collector: ?compiler.unreferenced.Collector = if (context.options.report_unreferenced)
        compiler.unreferenced.Collector.init(allocator)

    else
        null;

    defer if (unref_collector) |*u| u.deinit();

    const unref_target: ?UnreferencedTarget = if (unref_collector) |*u| .{ .collector = u, .base_root = base_root } else null;
    var input = try lint_exports.initial_lint_workspace(allocator, &.{ .options = context.options, .plan = plan });

    while (true) {
        const step = (try lint_io_ops.executeIn(allocator, .{
            .op = .WorkspaceRun,
            .initial_source = null,
            .resolve_config = null,
            .batch_collect = null,
            .policy_check = null,
            .workspace_run = input,
        }, context.io)).workspace_run.?;

        const status = switch (step.stage) {
            .CheckMember => member: {
                var context_member = context;
                context_member.options = step.member_options.?;

                break :member try runWithUnreferenced(context_member, unref_target);
            },
            .ReportMember => try reportWorkspaceMember(context, step.path.?, step.configuration.?),
            .Done => {
                if (step.status.? != .Valid) return .failed;
                if (unref_collector) |*u| return finishUnreferenced(u, allocator, context.stderr, context.options.fail_on_findings);

                return .success;
            },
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
