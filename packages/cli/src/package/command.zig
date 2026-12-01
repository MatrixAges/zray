const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const rules = @import("cli_source");
const constants = @import("cli_source").workspace_constants.@"zx.constants";

pub fn run(init: std.process.Init, request: anytype, args: []const []const u8, output: *std.Io.Writer, errors: *std.Io.Writer) !bool {
    const allocator = init.arena.allocator();
    const io = init.io;
    const path = request.path orelse constants.manifest_name;

    return switch (request.action) {
        .PackageInstall => @import("install.zig").run(io, allocator, args[1..], init.environ_map, output, errors),
        .PackageInit => initialize(io, allocator, args, output, errors),
        .PackageIndex, .PackageResolve => registry(io, allocator, request, output, errors),
        .PackageInspect, .PackageGraph, .PackageWorkspace => display(io, allocator, path, request.action, output, errors),
        .PackageUsage, .PackageIndexUsage => usage(request.action, errors),
        else => unreachable,
    };
}

pub const manifest_usage = "zxc pkg inspect|workspace|graph [pkg.yaml]\n";
pub const init_usage = "zxc pkg init <name> [--version <version>] [--entry <path>] [--private]\n";
pub const index_usage = "zxc pkg index [index.json]\nzxc pkg resolve <name> <range> [index.json]\n";

fn usage(action: anytype, writer: *std.Io.Writer) std.Io.Writer.Error!bool {
    if (action == .PackageIndexUsage) {
        try writer.writeAll(index_usage);
    } else {
        try writer.writeAll(manifest_usage);
        try writer.writeAll(init_usage);
        try writer.writeAll(@import("install.zig").usage);
    }

    return false;
}

fn display(io: std.Io, allocator: std.mem.Allocator, path: []const u8, action: anytype, output: *std.Io.Writer, errors: *std.Io.Writer) !bool {
    var memory = std.heap.ArenaAllocator.init(allocator);

    defer memory.deinit();

    const scratch = memory.allocator();
    const load = rules.graph_load;
    var stores = try Inputs.StoreHost(load, @import("project.zig").initialWorkspaceStore).init(scratch, null);

    const loaded = load.executeIn(scratch, &.{
        .path = path,
        .graph = action == .PackageGraph,
        .limit = std.math.maxInt(usize),
        .inspect = action == .PackageInspect,
    }, &stores, io) catch |err| {
        if (action == .PackageInspect) return err;

        return displayFailure(errors, path, err);
    };

    if (loaded.out_of_memory orelse false) return error.OutOfMemory;

    if (loaded.diagnostic) |diagnostic| {
        try errors.print("{s}\n", .{diagnostic});

        return false;
    }

    if (loaded.body) |body| {
        try output.writeAll(body);

        return true;
    }

    var row_memory = std.heap.ArenaAllocator.init(allocator);

    defer row_memory.deinit();

    for (0..@as(usize, @intCast(loaded.row_count))) |index| {
        const rendered = try rules.graph_presentation_row.executeIn(row_memory.allocator(), &.{
            .members = loaded.members.?,
            .graph = loaded.loaded,
            .index = index,
            .count = loaded.row_count,
        });

        try output.writeAll(rendered);

        _ = row_memory.reset(.retain_capacity);
    }

    return true;
}

fn displayFailure(writer: *std.Io.Writer, path: []const u8, err: anyerror) !bool {
    if (err == error.OutOfMemory) return err;
    try writer.print("{s}: {s}\n", .{ path, @errorName(err) });

    return false;
}

fn initialize(io: std.Io, allocator: std.mem.Allocator, args: []const []const u8, output: *std.Io.Writer, errors: *std.Io.Writer) !bool {
    var temporary = std.heap.ArenaAllocator.init(allocator);

    defer temporary.deinit();

    const rendered = try rules.package_init_manifest.executeIn(temporary.allocator(), args);

    if (!rendered.valid) {
        try errors.writeAll(init_usage);

        return false;
    }

    if (rendered.diagnostic) |message| {
        try errors.print("pkg.yaml: {s}\n", .{message});

        return false;
    }

    const file = std.Io.Dir.cwd().createFile(io, "pkg.yaml", .{ .exclusive = true }) catch |err| {
        try errors.print("pkg.yaml: {s}\n", .{@errorName(err)});

        return false;
    };

    file.writeStreamingAll(io, rendered.body.?) catch |err| {
        file.close(io);
        std.Io.Dir.cwd().deleteFile(io, "pkg.yaml") catch {};

        try errors.print("pkg.yaml: {s}\n", .{@errorName(err)});

        return false;
    };

    file.close(io);

    try output.writeAll("Created pkg.yaml\n");

    return true;
}

fn registry(io: std.Io, allocator: std.mem.Allocator, request: anytype, output: *std.Io.Writer, errors: *std.Io.Writer) !bool {
    const result = try rules.package_index_resolve.executeIn(allocator, &.{
        .source = @import("bundle").index,
        .path = request.path,
        .name = request.name,
        .range = request.range,
        .limit = std.math.maxInt(usize),
    }, io);

    if (result.diagnostic) |message| try errors.writeAll(message);
    if (result.body) |body| try output.writeAll(body);

    return result.body != null;
}
