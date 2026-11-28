const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const host = @import("publication_host");

pub fn publish(io: std.Io, backing: std.mem.Allocator, staging: []const u8, output: []const u8, managed_paths: []const []const u8, inputs: *Inputs) !bool {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const allocator = arena.allocator();
    const destination = try std.fs.path.resolve(allocator, &.{ inputs.cwd, output });
    var failure: host.Failure = .{};
    var directory: host.directory = .{ .io = io, .allocator = allocator, .failure = &failure, .source = staging };

    defer directory.deinit();

    const cursor = &directory;
    const observation = @import("watch_inputs").observation;
    var retained = false;
    var snapshot = try inputs.observed(backing);

    defer if (!retained) snapshot.deinit();

    const publish_entry = @import("cli_source").publish_library;
    const Request = std.meta.Child(publish_entry.Input);
    const paths = try host.output.collectPaths(allocator, inputs);
    const rows = try observation.scan.projectRows(allocator, snapshot, false);

    var request: Request = .{
        .retired = null,
        .destination = destination,
        .directory = @ptrCast(&cursor),
        .snapshot = &.{ .rows = rows, .consistent = snapshot.consistent },
        .inputs = &.{ .cwd = inputs.cwd, .logical_inputs = paths.logical, .physical_inputs = paths.physical },
        .versioned = inputs.retain_versions,
        .separator = std.fs.path.sep,
    };

    var result = publish_entry.executeIn(allocator, &request, io) catch |err| return failure.unwrap(err);

    if (result.scan) |scan| {
        if (scan.failure) |err| return observation.read.failure(err);

        observation.scan.applyUpdates(snapshot, scan.updates);
    }

    if (result.status == .Retirement) {
        request.retired = try host.retirement.retired(io, allocator, backing, destination, managed_paths, inputs);
        result = publish_entry.executeIn(allocator, &request, io) catch |err| return failure.unwrap(err);
    }

    if (result.status == .Published and inputs.retain_versions) {
        std.debug.assert(inputs.published == null);

        inputs.published = snapshot;
        retained = true;
    }

    return switch (result.status) {
        .Changed => false,
        .Overlap => error.OutputOverlapsInput,
        .MissingInventory => error.MissingLibraryInventory,
        .MissingParent => error.FileNotFound,
        .Published => true,
        .Retirement => unreachable,
    };
}
