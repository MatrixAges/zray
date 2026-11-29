const std = @import("std");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts.@"zig:installation_host";
const memory = @import("zx").memory;
const columns = @import("zx").columns;
const advance = @import("pkgs_source").install_advance;

pub fn prepareIndex(allocator: std.mem.Allocator, io: std.Io, path: ?[]const u8) !*const abi.Catalog {
    const source = if (path) |index|
        try std.Io.Dir.cwd().readFileAlloc(io, index, allocator, .limited(16 * 1024 * 1024))

    else
        @import("bundle").index;

    const parsed = try pkgs.Index.parse(allocator, source);
    const directory = if (path) |index| std.fs.path.dirname(index) orelse "." else ".";
    const index_base = try std.Io.Dir.cwd().realPathFileAlloc(io, directory, allocator);

    const storage = try allocator.create(struct {
        names: memory.TextColumn,
        versions: memory.ListColumn,
        archives: memory.ListColumn,
        digests: memory.ListColumn,
        registry: abi.Registry,
        catalog: abi.Catalog,
    });

    const packages = parsed.value.packages;

    storage.names = memory.borrowTextColumn("name", packages);
    storage.versions = memory.borrowListColumn([]const u8, "versions", "version", packages);
    storage.archives = memory.borrowListColumn([]const u8, "versions", "archive", packages);
    storage.digests = memory.borrowListColumn([]const u8, "versions", "sha256", packages);

    storage.registry = .{
        .names = @ptrCast(&storage.names),
        .versions = @ptrCast(&storage.versions),
        .archives = @ptrCast(&storage.archives),
        .digests = @ptrCast(&storage.digests),
        .count = packages.len,
        .limit = std.math.maxInt(usize),
    };

    storage.catalog = .{
        .registry = &storage.registry,
        .index_base = index_base,
    };

    return &storage.catalog;
}

pub fn advanceDependency(allocator: std.mem.Allocator, catalog: *const abi.Catalog, members: *const abi.Members, workspace: *const abi.MemberDeclarations, row: u64, archive: ?*const abi.Declarations, cursor: u64, remaining: u64) !*const abi.Advance {
    var local: BorrowedDeclarations = undefined;

    const input = archive orelse block: {
        try local.select(workspace, row);

        break :block &local.view;
    };

    const next = try advance.executeIn(allocator, &.{
        .members = @ptrCast(members),
        .catalog = @ptrCast(catalog.registry),
        .production = @ptrCast(input.production),
        .development = @ptrCast(input.development),
        .owner = if (archive == null) try memory.readTextColumn(members.paths, row) else null,
        .cursor = cursor,
        .remaining = remaining,
        .limit = std.math.maxInt(usize),
    });

    const release = switch (next.status) {
        .Done => null,
        .Archive => try releaseView(allocator, next.pending_name.?, next.release.?),
        inline else => |status| return @field(anyerror, @tagName(status)),
    };

    const view = try allocator.create(abi.Advance);

    view.* = .{
        .cursor = next.cursor,
        .edges = columns.slice(@FieldType(abi.Advance, "edges"), next.rows),
        .release = release,
    };

    return view;
}

const Manifest = @import("../../manifest/model.zig").Manifest;

pub const BorrowedDeclarations = struct {
    production: BorrowedEntries,
    development: BorrowedEntries,
    view: abi.Declarations,
    pub fn init(self: *BorrowedDeclarations, manifest: *const Manifest) void {
        self.production = .init(manifest.dependencies);
        self.development = .init(manifest.dev_dependencies);

        self.finish();
    }

    fn select(self: *BorrowedDeclarations, columns_: *const abi.MemberDeclarations, row: u64) !void {
        self.production = try .select(columns_.production_names, columns_.production_requirements, row);
        self.development = try .select(columns_.development_names, columns_.development_requirements, row);

        self.finish();
    }

    fn finish(self: *BorrowedDeclarations) void {
        self.production.finish();
        self.development.finish();

        self.view = .{
            .production = &self.production.view,
            .development = &self.development.view,
        };
    }
};

const BorrowedEntries = struct {
    names: memory.TextColumn,
    requirements: memory.TextColumn,
    count: u64,
    view: abi.Entries = undefined,
    fn init(rows: @FieldType(Manifest, "dependencies")) BorrowedEntries {
        return .{
            .names = memory.borrowTextColumn("name", rows),
            .requirements = memory.borrowTextColumn("requirement", rows),
            .count = rows.len,
        };
    }
    fn select(names: *const abi.List, requirements: *const abi.List, row: u64) !BorrowedEntries {
        const count = try memory.listLength(names, row);

        return .{
            .names = .{ .bytes = try memory.borrowListBytes(names, row), .count = count, .offset = 0, .stride = names.stride },
            .requirements = .{ .bytes = try memory.borrowListBytes(requirements, row), .count = count, .offset = 0, .stride = requirements.stride },
            .count = count,
        };
    }

    fn finish(self: *BorrowedEntries) void {
        self.view = .{
            .names = @ptrCast(&self.names),
            .requirements = @ptrCast(&self.requirements),
            .count = self.count,
        };
    }
};

fn releaseView(allocator: std.mem.Allocator, name: []const u8, release: anytype) std.mem.Allocator.Error!*const abi.Release {
    const view = try allocator.create(abi.Release);

    view.* = .{ .name = name, .version = release.version, .archive = release.archive, .sha256 = release.sha256 };

    return view;
}
