const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const manifest_input = @import("manifest.zig");
const pkgs = @import("pkgs");
const memory = @import("zx").memory;
const native_graph = @import("cli_abi").layouts.@"zig:package_graph_host";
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
    origins: *const native_graph.Origins,
    row: usize,
    pub fn jsonStringify(self: LockedEdges, writer: *std.json.Stringify) std.Io.Writer.Error!void {
        const locked = self.origins.locked;
        const targets = self.origins.targets;
        const count = memory.listLength(targets, self.row) catch unreachable;

        try writer.beginArray();

        for (0..@intCast(count)) |index| {
            try writer.write(Dependency{
                .name = memory.readListText(locked.edge_names, self.row, index) catch unreachable,
                .target = memory.readListIndex(targets, self.row, index) catch unreachable,
                .development = memory.readListBool(locked.kinds, self.row, index) catch unreachable,
            });
        }

        try writer.endArray();
    }
};

pub fn parseGraphLock(allocator: std.mem.Allocator, source: []const u8, own_text: bool) !*const native_graph.Origins {
    const lock = try std.json.parseFromSliceLeaky(pkgs.Lock, allocator, source, .{
        .allocate = if (own_text) .alloc_always else .alloc_if_needed,
    });

    try lock.validate(allocator);

    return projectLock(allocator, lock);
}

fn projectLock(allocator: std.mem.Allocator, lock: pkgs.Lock) !*const native_graph.Origins {
    const packages = lock.packages;
    const flags = try allocator.alloc(u8, packages.len);

    pkgs.workspace.graph.prepare(flags, packages, .lock);

    const projection = try allocator.create(struct {
        names: memory.TextColumn,
        versions: memory.TextColumn,
        paths: memory.TextColumn,
        sources: memory.TextColumn,
        digests: memory.TextColumn,
        edge_names: memory.ListColumn,
        requirements: memory.ListColumn,
        kinds: memory.ListColumn,
        targets: memory.ListColumn,
        locked: native_graph.Locked,
        view: native_graph.Origins,
    });

    var sample: pkgs.Lock.Package = undefined;
    sample.source = .{ .workspace = undefined };
    projection.names = memory.borrowTextColumn("name", packages);
    projection.versions = memory.borrowTextColumn("version", packages);
    projection.paths = memory.borrowProjectedText(packages, &sample, &sample.source.workspace);
    sample.source = .{ .archive = undefined };
    projection.sources = memory.borrowProjectedText(packages, &sample, &sample.source.archive.archive);
    projection.digests = memory.borrowProjectedText(packages, &sample, &sample.source.archive.sha256);
    projection.edge_names = memory.borrowListColumn([]const u8, "dependencies", "name", packages);
    projection.requirements = memory.borrowListColumn([]const u8, "dependencies", "requirement", packages);
    projection.kinds = memory.borrowListColumn(bool, "dependencies", "development", packages);
    projection.targets = memory.borrowListColumn(usize, "dependencies", "target", packages);

    projection.locked = .{
        .names = @ptrCast(&projection.names),
        .versions = @ptrCast(&projection.versions),
        .edge_names = @ptrCast(&projection.edge_names),
        .requirements = @ptrCast(&projection.requirements),
        .kinds = @ptrCast(&projection.kinds),
    };

    projection.view = .{
        .local = flags,
        .count = packages.len,
        .workspace_paths = @ptrCast(&projection.paths),
        .archive_sources = @ptrCast(&projection.sources),
        .archive_digests = @ptrCast(&projection.digests),
        .locked = &projection.locked,
        .targets = @ptrCast(&projection.targets),
    };

    return &projection.view;
}

pub fn parseGraphMapping(allocator: std.mem.Allocator, source: []const u8) !*const native_graph.Mapping {
    const result = try allocator.create(native_graph.Mapping);
    result.* = try std.json.parseFromSliceLeaky(native_graph.Mapping, allocator, source, .{});

    return result;
}
