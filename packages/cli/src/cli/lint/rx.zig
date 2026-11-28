const std = @import("std");
const semantic = @import("semantic.zig");
const collection = @import("../rx/collection.zig");
const gateway = @import("../rx/gateway/analyze.zig");
const effects = @import("../sources/effects.zig");
const Error = effects.Error;
const State = semantic.State;
const LintGateway = @import("cli_abi").layouts.@"zig:lint_workflow_host".LintGateway;

pub fn collectLintStore(handle: *const anyopaque, path: []const u8) Error!bool {
    const self = State.get(handle);
    const context = self.context;
    var project = self.loaded.project;
    project.entry = path;
    const root = std.fs.path.resolve(context.allocator, &.{project.root_dir}) catch |err| return self.failure.save(err);
    const entry = std.fs.path.relative(context.allocator, root, null, root, path) catch |err| return self.failure.save(err);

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

pub fn analyzeLintGateway(handle: *const anyopaque, path: []const u8) Error!*const LintGateway {
    const self = State.get(handle);
    const context = self.context;
    var loaded = self.loaded;
    loaded.project.entry = path;

    self.gateway = gateway.run(context.allocator, .{
        .io = context.io,
        .loaded = loaded,
        .writer = context.stderr,
    }) catch |err| return self.failure.save(err);

    self.gateway_view = .{ .valid = self.gateway != null, .services = null };

    if (self.gateway) |*analyzed| {
        if (analyzed.services) |*services| {
            self.gateway_view.services = semantic.collectItems(context.allocator, services.modules, self.loaded.project.root_dir) catch |err| return self.failure.save(err);
        }
    }

    return &self.gateway_view;
}
