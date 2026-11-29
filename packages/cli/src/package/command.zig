const std = @import("std");
const manifest = @import("manifest.zig");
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
        .PackageInspect => inspect(io, allocator, path, output, errors),
        .PackageGraph, .PackageWorkspace => @import("graph.zig").display(io, allocator, path, request.action == .PackageGraph, output, errors),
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

fn inspect(io: std.Io, allocator: std.mem.Allocator, path: []const u8, output: *std.Io.Writer, errors: *std.Io.Writer) !bool {
    const source = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| {
        if (err == error.OutOfMemory) return err;

        try errors.print("{s}: {s}\n", .{ path, @errorName(err) });

        return false;
    };

    defer allocator.free(source);

    var result = try manifest.parse(allocator, source);

    defer result.deinit();

    switch (result.value) {
        .diagnostic => |issue| {
            try errors.print("{s}:{d}:{d}: manifest: {s}\n", .{ path, issue.line, issue.column, issue.message });

            return false;
        },
        .data => |data| {
            try std.json.Stringify.value(data, .{ .whitespace = .indent_2 }, output);
            try output.writeByte('\n');
        },
    }

    return true;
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

    var completed = false;

    defer {
        file.close(io);

        if (!completed) std.Io.Dir.cwd().deleteFile(io, "pkg.yaml") catch {};
    }

    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);

    writer.interface.writeAll(rendered.body.?) catch {
        try errors.print("pkg.yaml: {s}\n", .{@errorName(writer.err.?)});

        return false;
    };

    writer.interface.flush() catch {
        try errors.print("pkg.yaml: {s}\n", .{@errorName(writer.err.?)});

        return false;
    };

    completed = true;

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
