const std = @import("std");
const Compile = @import("../compilation/state.zig");
const semantic = @import("semantic.zig");
const configuration = @import("../configuration/root.zig");
const workspace = @import("../../package/workspace.zig");
const graph = @import("../../package/graph.zig");
const Error = @import("../sources/effects.zig").Error;
const rule = @import("cli_source").lint_workspace;
const abi = @import("cli_abi").layouts.@"zig:lint_workflow_host";
const Plan = abi.WorkspacePlan;
const Member = abi.WorkspaceMember;

pub fn run(context: Compile.Context) !Compile.Status {
    return execute(context) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try context.stderr.print("{s}: workspace lint: {s}\n", .{ context.options.input, @errorName(err) });

        return .failed;
    };
}

fn execute(context: Compile.Context) !Compile.Status {
    var state: semantic.State = .{ .context = &context };
    const reference = &state;
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();
    defer if (state.workspace) |*discovered| discovered.deinit();

    const outcome = rule.executeIn(arena.allocator(), &.{
        .host = @ptrCast(&reference),
        .configuration = &.{
            .path = context.options.input,
            .input_path = context.options.input,
            .explicit_kind = configuration.toLayout(context.options.config_kind),
            .linting = context.options.linting,
            .check = context.options.check,
            .write = context.options.write,
        },
    }, context.io) catch |err| return state.failure.unwrap(err);

    if (outcome.diagnostic) |message| try context.stderr.print("{s}\n", .{message});

    return switch (outcome.status) {
        .Valid => .success,
        .Invalid => .failed,
        .ManifestRequired => error.WorkspaceManifestRequired,
    };
}

pub fn discoverLintWorkspace(allocator: std.mem.Allocator, io: std.Io, handle: *const anyopaque, path: []const u8) (Error || std.mem.Allocator.Error)!?[]const u8 {
    const self = semantic.State.get(handle);
    self.workspace = workspace.load(io, self.context.allocator, path) catch |err| return self.failure.save(err);

    const message = self.workspace.?.diagnostic orelse return null;

    return try allocator.dupe(u8, message);
}

pub fn resolveLintWorkspace(allocator: std.mem.Allocator, io: std.Io, handle: *const anyopaque, path: []const u8) (Error || std.mem.Allocator.Error)!*const abi.WorkspaceLoad {
    const self = semantic.State.get(handle);
    const backing = self.context.allocator;
    const discovered = &self.workspace.?;

    defer {
        discovered.deinit();

        self.workspace = null;
    }

    const result = try allocator.create(abi.WorkspaceLoad);
    result.* = .{ .plan = null, .diagnostic = null };

    var resolved = graph.loadPrepared(io, backing, .{ .path = path }, discovered) catch |err| return self.failure.save(err);

    defer resolved.deinit();

    if (resolved.diagnostic) |message| {
        result.diagnostic = try allocator.dupe(u8, message);

        return result;
    }

    const root_manifest = std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator) catch |err| return self.failure.save(err);
    const packages = discovered.packages;
    const values = try allocator.alloc(Member, packages.len);
    const rows = try allocator.alloc(*const Member, packages.len);

    for (packages, values, rows) |member, *value, *row| {
        value.* = .{
            .path = try allocator.dupe(u8, member.path),
            .entry = member.manifest.entry != null,
            .has_exports = member.manifest.exports.len != 0,
        };

        row.* = value;
    }

    const plan = try allocator.create(Plan);

    plan.* = .{
        .root = try allocator.dupe(u8, resolved.root),
        .root_manifest = root_manifest,
        .members = rows,
    };

    result.plan = plan;

    return result;
}

pub fn lintMemberSemantics(handle: *const anyopaque, path: []const u8, root_manifest: []const u8) Error!bool {
    const self = semantic.State.get(handle);
    const status = semantic.run(memberContext(self, path, root_manifest)) catch |err| return self.failure.save(err);

    return status == .success;
}

pub fn reportLintMemberConfiguration(handle: *const anyopaque, path: []const u8, result: *const abi.MemberConfiguration) Error!bool {
    const self = semantic.State.get(handle);
    var context = self.context.*;
    context.options.input = path;

    const status = configuration.report(context, result) catch |err| {
        context.stderr.print("{s}: configuration: {s}\n", .{ path, @errorName(err) }) catch |failure| return self.failure.save(failure);

        return false;
    };

    return status == .success;
}

fn memberContext(self: *const semantic.State, path: []const u8, root_manifest: []const u8) Compile.Context {
    var context = self.context.*;

    context.options.input = path;
    context.options.project = root_manifest;
    context.options.workspace_lint = false;
    context.options.semantic_lint = true;

    return context;
}
