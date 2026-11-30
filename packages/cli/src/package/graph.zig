const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const manifest_input = @import("manifest.zig");
const command = @import("cli_source").graph_load;

pub fn display(io: std.Io, allocator: std.mem.Allocator, path: []const u8, graph: bool, output: *std.Io.Writer, diagnostics: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    var host = try Inputs.StoreHost(command, @import("project.zig").initialWorkspaceStore).init(scratch, null);

    const result = command.executeIn(scratch, &.{
        .path = path,
        .graph = graph,
        .limit = std.math.maxInt(usize),
    }, &host, io) catch |err| {
        if (err == error.OutOfMemory) return err;

        try diagnostics.print("{s}: {s}\n", .{ path, @errorName(err) });

        return false;
    };

    if (result.diagnostic) |message| {
        try diagnostics.print("{s}\n", .{message});

        return false;
    }

    const members = result.members.?;
    var writer: std.json.Stringify = .{ .writer = output, .options = .{ .whitespace = .indent_2 } };

    try writer.beginArray();

    var row_arena = std.heap.ArenaAllocator.init(allocator);

    defer row_arena.deinit();

    for (0..@as(usize, @intCast(result.row_count))) |index| {
        const row_allocator = row_arena.allocator();
        const row = try @import("cli_source").graph_presentation_row.executeIn(row_allocator, &.{ .members = members, .graph = result.loaded, .index = index });
        const manifest = try manifest_input.materialize(row_allocator, row.manifest.?, false);

        try writer.beginObject();
        try writer.objectField("path");
        try writer.write(row.path);
        try writer.objectField("manifest");
        try writer.write(manifest);

        if (row.dependencies) |dependencies| {
            try writer.objectField("dependencies");
            try writer.print("{s}", .{dependencies});
        }

        try writer.endObject();

        _ = row_arena.reset(.retain_capacity);
    }

    try writer.endArray();
    try output.writeByte('\n');

    return true;
}
