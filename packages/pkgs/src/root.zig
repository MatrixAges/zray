const std = @import("std");
const rules = @import("pkgs_source");
const memory = @import("memory");

fn colVal(comptime Target: type, source: anytype) Target {
    if (comptime @typeInfo(Target) == .pointer) return @ptrCast(source);

    const src = if (comptime @typeInfo(@TypeOf(source)) == .pointer) source.* else source;
    var result: Target = undefined;

    inline for (@typeInfo(Target).@"struct".field_names) |name| {
        @field(result, name) = @field(src, name);
    }

    return result;
}

pub const Index = struct {
    pub const Release = struct { version: []const u8, archive: []const u8, sha256: []const u8 };
    pub const Package = struct { name: []const u8, versions: []const Release };
    format_version: u32,
    packages: []const Package,
    pub fn parse(allocator: std.mem.Allocator, source: []const u8) !std.json.Parsed(Index) {
        const parsed = try std.json.parseFromSlice(Index, allocator, source, .{ .allocate = .alloc_always });

        errdefer parsed.deinit();

        try parsed.value.validate();

        return parsed;
    }

    const rule = rules.index_native;
    const Input = rule.Input;
    const Columns = @FieldType(Input, "columns");

    pub fn validate(self: Index) !void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const result = try self.run(scratch.allocator(), null);

        switch (result.status) {
            .Valid => {},
            .InvalidRange => unreachable,
            inline else => |failure| return @field(anyerror, @tagName(failure)),
        }
    }
    pub fn select(self: Index, package_name: []const u8, requirement: []const u8) !?Release {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const chosen = try self.run(scratch.allocator(), .{ .name = package_name, .range = requirement });

        switch (chosen.status) {
            .Valid => return if (chosen.value) |value| .{ .version = value.version, .archive = value.archive, .sha256 = value.sha256 } else null,
            .InvalidRange => return error.InvalidRange,
            .InvalidVersion => return error.InvalidVersion,
            .Overflow => return error.Overflow,
            else => unreachable,
        }
    }

    fn run(self: Index, allocator: std.mem.Allocator, query: @FieldType(Input, "query")) @typeInfo(@TypeOf(rule.executeValue)).@"fn".return_type.? {
        const names = memory.borrowTextColumn("name", self.packages);
        const releases = memory.borrowListFields(&.{"versions"}, .{ .versions = "version", .archives = "archive", .digests = "sha256" }, self.packages);

        return rule.executeValue(allocator, .{
            .format = self.format_version,
            .limit = std.math.maxInt(usize),
            .query = query,
            .columns = Columns{
                .count = self.packages.len,
                .names = colVal(@FieldType(Columns, "names"), &names),
                .versions = colVal(@FieldType(Columns, "versions"), releases.column("versions")),
                .archives = colVal(@FieldType(Columns, "archives"), releases.column("archives")),
                .digests = colVal(@FieldType(Columns, "digests"), releases.column("digests")),
            },
        });
    }
};

pub const Lock = struct {
    pub const Archive = struct { archive: []const u8, sha256: []const u8 };
    pub const Source = union(enum) { workspace: []const u8, archive: Archive };
    pub const Dependency = struct { name: []const u8, requirement: []const u8, development: bool, target: usize };
    pub const Package = struct { name: []const u8, version: []const u8, source: Source, dependencies: []const Dependency };
    pub const maximum_packages = rules.lock_constants.@"zx.constants".maximum_packages;
    pub const maximum_dependencies = rules.lock_constants.@"zx.constants".maximum_dependencies;
    format_version: u32,
    packages: []const Package,
    const rule = rules.lock_validate;
    const Input = rule.Input;
    const Edges = @typeInfo(@FieldType(Input, "edges")).optional.child;

    pub fn parse(allocator: std.mem.Allocator, source: []const u8) !std.json.Parsed(Lock) {
        const parsed = try std.json.parseFromSlice(Lock, allocator, source, .{ .allocate = .alloc_always });

        errdefer parsed.deinit();

        try parsed.value.validate(allocator);

        return parsed;
    }
    pub fn validate(self: Lock, allocator: std.mem.Allocator) !void {
        _ = try self.run(allocator, null);
    }
    pub fn workspaceTarget(self: Lock, allocator: std.mem.Allocator, owner: usize, name: []const u8, requirement: []const u8) !usize {
        return self.run(allocator, .{ .owner = owner, .name = name, .requirement = requirement });
    }
    fn run(self: Lock, allocator: std.mem.Allocator, workspace: @FieldType(Input, "workspace")) !usize {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const scratch_allocator = scratch.allocator();
        const packages = self.packages;
        const marks = try scratch_allocator.alloc(u8, packages.len);

        for (packages, marks) |package, *mark| mark.* = @intFromBool(package.source == .workspace);

        var sample: Lock.Package = undefined;
        sample.source = .{ .workspace = undefined };
        const paths = memory.borrowProjectedText(packages, &sample, &sample.source.workspace);
        sample.source = .{ .archive = undefined };

        const archives = memory.borrowProjectedText(packages, &sample, &sample.source.archive.archive);
        const digests = memory.borrowProjectedText(packages, &sample, &sample.source.archive.sha256);
        const names = memory.borrowTextColumn("name", packages);
        const versions = memory.borrowTextColumn("version", packages);
        const edge_columns = memory.borrowListFields(&.{"dependencies"}, .{ .targets = "target", .edge_names = "name", .requirements = "requirement", .development = "development" }, packages);
        const edges = edge_columns.bind(Edges);
        const root = if (packages.len != 0 and packages[0].source == .workspace) packages[0].source.workspace else null;

        const result = rule.executeIn(scratch_allocator, .{
            .format = self.format_version,
            .root = root,
            .maximum_packages = Lock.maximum_packages,
            .maximum_edges = Lock.maximum_dependencies,
            .packages = .{
                .names = colVal(@FieldType(@FieldType(Input, "packages"), "names"), &names),
                .versions = colVal(@FieldType(@FieldType(Input, "packages"), "versions"), &versions),
                .paths = colVal(@FieldType(@FieldType(Input, "packages"), "paths"), &paths),
                .archives = colVal(@FieldType(@FieldType(Input, "packages"), "archives"), &archives),
                .digests = colVal(@FieldType(@FieldType(Input, "packages"), "digests"), &digests),
                .flags = marks,
                .count = packages.len,
                .limit = std.math.maxInt(usize),
            },
            .edges = if (workspace == null) edges else null,
            .workspace = workspace,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return switch (result.status) {
            .Valid => @intCast(result.row),
            inline else => |failure| @field(anyerror, @tagName(failure)),
        };
    }
};
