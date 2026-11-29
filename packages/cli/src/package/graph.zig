const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const manifest_input = @import("manifest.zig");
const Dependency = struct { name: []const u8, target: u64, development: bool };
const command = @import("cli_source").graph_load;
const Output = std.meta.Child(command.Output);
const Members = std.meta.Child(std.meta.Child(@FieldType(Output, "members")));
const Loaded = std.meta.Child(std.meta.Child(@FieldType(Output, "loaded")));
const Result = std.meta.Child(@FieldType(Loaded, "result"));
const WorkspaceEdges = @FieldType(Result, "workspace");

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

    if (result.loaded) |loaded| {
        try writeGraph(&writer, scratch, members, loaded.result);
    } else {
        for (members.paths, members.manifests) |member_path, row| {
            const manifest = try manifest_input.materialize(scratch, row, false);

            try writer.write(.{ .path = member_path, .manifest = manifest });
        }
    }

    try writer.endArray();
    try output.writeByte('\n');

    return true;
}

fn writeGraph(writer: *std.json.Stringify, allocator: std.mem.Allocator, members: *const Members, result: *const Result) !void {
    if (result.installed) |installed| {
        const origins = result.origins.?;

        for (installed, 0..) |row, index| {
            const source = if (row.member) |member| members.manifests[@intCast(member)] else row.manifest.?;
            const manifest = try manifest_input.materialize(allocator, source, false);

            try writer.write(.{
                .path = row.path,
                .manifest = manifest,
                .dependencies = LockedEdges{ .origins = origins, .row = index },
            });
        }

        return;
    }

    for (members.paths, members.manifests, 0..) |path, row, index| {
        const manifest = try manifest_input.materialize(allocator, row, false);

        try writer.write(.{
            .path = path,
            .manifest = manifest,
            .dependencies = OpenEdges{ .graph = result.workspace, .row = index },
        });
    }
}

const OpenEdges = struct {
    graph: WorkspaceEdges,
    row: usize,
    pub fn jsonStringify(self: OpenEdges, writer: *std.json.Stringify) std.Io.Writer.Error!void {
        try writer.beginArray();

        if (self.graph) |graph| {
            const start: usize = @intCast(graph.offsets[self.row]);
            const end: usize = @intCast(graph.offsets[self.row + 1]);

            for (graph.edges[start..end]) |edge| {
                try writer.write(Dependency{ .name = edge.name, .target = edge.target, .development = edge.development });
            }
        }

        try writer.endArray();
    }
};

const LockedEdges = struct {
    origins: *const std.meta.Child(@typeInfo(@FieldType(Result, "origins")).optional.child),
    row: usize,
    pub fn jsonStringify(self: LockedEdges, writer: *std.json.Stringify) std.Io.Writer.Error!void {
        try writer.beginArray();

        for (self.origins.locked.edges.targets.values.?[self.row]) |edge| {
            try writer.write(Dependency{ .name = edge.name, .target = edge.target, .development = edge.development });
        }

        try writer.endArray();
    }
};
