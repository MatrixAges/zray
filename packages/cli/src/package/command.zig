const std = @import("std");
const manifest = @import("manifest.zig");
const pkgs = @import("pkgs");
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
        .PackageGraph => display(@import("graph.zig"), io, allocator, path, output, errors),
        .PackageWorkspace => display(@import("workspace.zig"), io, allocator, path, output, errors),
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

fn display(comptime Loader: type, io: std.Io, allocator: std.mem.Allocator, path: []const u8, output: *std.Io.Writer, errors: *std.Io.Writer) !bool {
    var result = try Loader.load(io, allocator, path);

    defer result.deinit();

    if (result.diagnostic) |message| {
        try errors.print("{s}\n", .{message});

        return false;
    }

    if (Loader == @import("graph.zig")) {
        try result.write(output);
    } else try std.json.Stringify.value(result.packages, .{ .whitespace = .indent_2 }, output);

    try output.writeByte('\n');

    return true;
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
    const path = request.path;

    const source = if (path) |file| std.Io.Dir.cwd().readFileAlloc(io, file, allocator, .limited(16 * 1024 * 1024)) catch |err| {
        if (err == error.OutOfMemory) return err;

        try errors.print("{s}: index: {s}\n", .{ file, @errorName(err) });

        return false;
    } else @import("bundle").index;

    defer if (path != null) allocator.free(source);

    const parsed = pkgs.Index.parse(allocator, source) catch |err| {
        if (err == error.OutOfMemory) return err;

        try errors.print("{s}: index: {s}\n", .{ path orelse "embedded index", @errorName(err) });

        return false;
    };

    defer parsed.deinit();

    if (request.name) |name| {
        const range = request.range.?;
        var temporary = std.heap.ArenaAllocator.init(allocator);

        defer temporary.deinit();

        const scratch = temporary.allocator();
        const rows = try @import("install.zig").registryColumns(scratch, parsed.value, std.math.maxInt(usize));

        const selection = try rules.package_index_resolve.executeIn(scratch, &.{
            .name = name,
            .range = range,
            .names = @ptrCast(rows.names),
            .versions = @ptrCast(rows.versions),
            .archives = @ptrCast(rows.archives),
            .digests = @ptrCast(rows.digests),
            .count = rows.count,
            .limit = rows.limit,
        });

        if (selection.failure) |message| {
            try errors.print("{s}: {s}: {s}\n", .{ name, range, message });

            return false;
        }

        const rendered = selection.body orelse {
            try errors.print("{s}: no indexed version satisfies {s}\n", .{ name, range });

            return false;
        };

        try output.writeAll(rendered);
    } else try std.json.Stringify.value(parsed.value, .{ .whitespace = .indent_2 }, output);

    try output.writeByte('\n');

    return true;
}
