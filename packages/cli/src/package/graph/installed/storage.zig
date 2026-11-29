const std = @import("std");
const abi = @import("cli_abi").layouts.@"zig:package_graph_host";
const pkgs = @import("pkgs");
const memory = @import("zx").memory;

pub fn parseGraphLock(allocator: std.mem.Allocator, source: []const u8) !*const abi.Origins {
    const parsed = try pkgs.Lock.parse(allocator, source);
    const packages = parsed.value.packages;
    const flags = try allocator.alloc(u8, packages.len);
    const values = try allocator.alloc([]const u8, packages.len);

    for (packages, flags, values) |package, *flag, *value| {
        const local = package.source == .workspace;

        flag.* = @intFromBool(local);
        value.* = if (local) package.source.workspace else package.source.archive.sha256;
    }

    const projection = try allocator.create(struct {
        names: memory.TextColumn,
        versions: memory.TextColumn,
        paths: memory.TextColumn,
        edge_names: memory.ListColumn,
        requirements: memory.ListColumn,
        kinds: memory.ListColumn,
        targets: memory.ListColumn,
        locked: abi.Locked,
        view: abi.Origins,
    });

    var sample: pkgs.Lock.Package = undefined;
    sample.source = .{ .workspace = undefined };
    projection.names = memory.borrowTextColumn("name", packages);
    projection.versions = memory.borrowTextColumn("version", packages);
    projection.paths = memory.borrowProjectedText(packages, &sample, &sample.source.workspace);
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
        .values = values,
        .workspace_paths = @ptrCast(&projection.paths),
        .locked = &projection.locked,
        .targets = @ptrCast(&projection.targets),
    };

    return &projection.view;
}

pub fn parseGraphMapping(allocator: std.mem.Allocator, source: []const u8) !*const abi.Mapping {
    const result = try allocator.create(abi.Mapping);
    result.* = try std.json.parseFromSliceLeaky(abi.Mapping, allocator, source, .{});

    return result;
}
