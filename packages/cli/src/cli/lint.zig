const std = @import("std");
const Compile = @import("compilation/state.zig");
const configuration = @import("configuration/root.zig");
const workspace = @import("../package/workspace.zig");
const graph = @import("../package/graph.zig");
const rules = @import("cli_source");
const Plan = @import("cli_abi").layouts.@"zig:lint_workflow_host".WorkspacePlan;

pub fn run(context: Compile.Context) !Compile.Status {
    const action = try @import("cli_source").lint_command.executeIn(context.allocator, &.{
        .input_path = context.options.input,
        .explicit_kind = @import("configuration/root.zig").toLayout(context.options.config_kind),
        .workspace = context.options.workspace_lint,
        .semantic = context.options.semantic_lint,
    });

    return switch (action) {
        .Workspace => lintWorkspace(context),
        .Semantic => @import("lint/semantic.zig").run(context),
        .Configuration => configuration.run(context),
        .InvalidInput => invalid: {
            try context.stderr.writeAll("lint requires ZX, RX, pkg.yaml, pkg.lock.json or an explicit --kind selection\n");

            break :invalid .failed;
        },
        .Source => lintSourceFile(context),
    };
}

pub const checkSource = @import("lint/source.zig").check;

fn lintSourceFile(context: Compile.Context) !Compile.Status {
    const path = context.options.input;

    const source = std.Io.Dir.cwd().readFileAlloc(context.io, path, context.allocator, .limited(16 * 1024 * 1024)) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try context.stderr.print("{s}: {s}\n", .{ path, @errorName(err) });

        return .failed;
    };

    defer context.allocator.free(source);

    return checkSource(context, source);
}

fn lintWorkspace(context: Compile.Context) !Compile.Status {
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
    var discovered: ?workspace.Result = null;

    defer if (discovered) |*result| result.deinit();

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
                discovered = try workspace.load(context.io, context.allocator, context.options.input);
                input.diagnostic = discovered.?.diagnostic;
            },
            .Resolve => {
                const result = try resolve(allocator, context, &discovered.?);

                input.plan = result.plan;
                input.diagnostic = result.diagnostic;
            },
            .CheckMember => {
                var member = context;

                member.options.input = step.path.?;
                member.options.project = input.plan.?.root_manifest;
                member.options.workspace_lint = false;
                member.options.semantic_lint = true;

                const status = try @import("lint/semantic.zig").run(member);

                input.index = step.index.?;
                input.valid = step.valid.?;
                input.member_valid = status == .success;
            },
            .ReportMember => {
                const valid = try reportMember(context, step.path.?, step.configuration.?);

                input.index = step.index.?;
                input.valid = step.valid.?;
                input.member_valid = valid;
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

const Resolution = struct {
    plan: ?*const Plan,
    diagnostic: ?[]const u8,
};

fn resolve(allocator: std.mem.Allocator, context: Compile.Context, discovered: *workspace.Result) !Resolution {
    const path = context.options.input;
    const io = context.io;
    var resolved = try graph.loadPrepared(io, context.allocator, .{ .path = path }, discovered);

    defer resolved.deinit();

    if (resolved.diagnostic) |message| return .{
        .plan = null,
        .diagnostic = try allocator.dupe(u8, message),
    };

    const root_manifest = try std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator);
    const packages = discovered.packages;
    const memory = @import("zx").memory;
    const paths = memory.borrowTextColumn("path", packages);
    const entries = memory.borrowNestedColumn(?[]const u8, &.{ "manifest", "entry" }, packages);
    const exports = memory.borrowSliceColumn(&.{ "manifest", "exports" }, packages);

    const plan = try rules.lint_workspace_plan.executeIn(allocator, &.{
        .root = try allocator.dupe(u8, resolved.root),
        .root_manifest = root_manifest,
        .members = packages.len,
        .paths = @ptrCast(&paths),
        .entries = @ptrCast(&entries),
        .exports = @ptrCast(&exports),
    });

    return .{ .plan = plan, .diagnostic = null };
}

fn reportMember(original: Compile.Context, path: []const u8, result: anytype) !bool {
    var context = original;
    context.options.input = path;

    const status = configuration.report(context, result) catch |err| {
        try context.stderr.print("{s}: configuration: {s}\n", .{ path, @errorName(err) });

        return false;
    };

    return status == .success;
}
