const std = @import("std");
const rules = @import("pkgs_source");
const memory = @import("memory");
const workspace = @import("workspace.zig");

pub fn validName(name: []const u8) bool {
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return rules.package_name.executeIn(empty.allocator(), name) catch unreachable;
}

pub const version = struct {
    pub fn matches(text: []const u8, candidate: std.SemanticVersion) error{InvalidRange}!bool {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const result = rules.version_matches.executeIn(empty.allocator(), &.{
            .text = text,
            .major = candidate.major,
            .minor = candidate.minor,
            .patch = candidate.patch,
            .pre = candidate.pre orelse "",
            .prerelease = candidate.pre != null,
            .limit = std.math.maxInt(usize),
        }) catch unreachable;

        return result orelse error.InvalidRange;
    }
    pub fn accepts(range: []const u8, version_text: []const u8) error{ InvalidRange, InvalidVersion, Overflow }!bool {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const decision = rules.version_accepts.executeIn(empty.allocator(), &.{
            .range = range,
            .version = version_text,
            .limit = std.math.maxInt(usize),
        }) catch unreachable;

        return switch (decision) {
            .Accepted => true,
            .Rejected => false,
            .InvalidRange => error.InvalidRange,
            .InvalidVersion => error.InvalidVersion,
            .Overflow => error.Overflow,
        };
    }
};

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
    const Input = std.meta.Child(rule.Input);
    const Columns = std.meta.Child(@FieldType(Input, "columns"));

    pub fn validate(self: Index) !void {
        const result = self.run(.failing, null) catch unreachable;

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
        const chosen = try self.run(scratch.allocator(), &.{ .name = package_name, .range = requirement });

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

        return rule.executeValue(allocator, &.{
            .format = self.format_version,
            .limit = std.math.maxInt(usize),
            .query = query,
            .columns = &Columns{
                .count = self.packages.len,
                .names = @ptrCast(&names),
                .versions = @ptrCast(releases.column("versions")),
                .archives = @ptrCast(releases.column("archives")),
                .digests = @ptrCast(releases.column("digests")),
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
    pub fn parse(allocator: std.mem.Allocator, source: []const u8) !std.json.Parsed(Lock) {
        const parsed = try std.json.parseFromSlice(Lock, allocator, source, .{ .allocate = .alloc_always });

        errdefer parsed.deinit();

        try parsed.value.validate(allocator);

        return parsed;
    }
    pub fn validate(self: Lock, allocator: std.mem.Allocator) !void {
        const packages = self.packages;
        const root = if (packages.len != 0 and packages[0].source == .workspace) packages[0].source.workspace else null;
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        try checkStatus(rules.lock_header.executeIn(empty.allocator(), &.{
            .format = self.format_version,
            .count = packages.len,
            .maximum = Lock.maximum_packages,
            .root = root,
        }) catch unreachable);

        const marks = try allocator.alloc(u8, packages.len);

        defer allocator.free(marks);
        workspace.markLocal(marks, packages);

        var sample: Lock.Package = undefined;
        sample.source = .{ .workspace = undefined };
        const paths = memory.borrowProjectedText(packages, &sample, &sample.source.workspace);
        sample.source = .{ .archive = undefined };

        const archives = memory.borrowProjectedText(packages, &sample, &sample.source.archive.archive);
        const digests = memory.borrowProjectedText(packages, &sample, &sample.source.archive.sha256);
        const names = memory.borrowTextColumn("name", packages);
        const versions = memory.borrowTextColumn("version", packages);
        const edge_columns = memory.borrowListFields(&.{"dependencies"}, .{ .targets = "target", .edge_names = "name", .requirements = "requirement", .development = "development" }, packages);
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const result = rules.lock_validate.executeIn(scratch.allocator(), &.{
            .packages = &.{
                .names = @ptrCast(&names),
                .versions = @ptrCast(&versions),
                .paths = @ptrCast(&paths),
                .archives = @ptrCast(&archives),
                .digests = @ptrCast(&digests),
                .flags = marks,
                .count = packages.len,
                .limit = std.math.maxInt(usize),
            },
            .edges = &edge_columns.bind(std.meta.Child(@FieldType(std.meta.Child(rules.lock_validate.Input), "edges"))),
            .maximum_edges = Lock.maximum_dependencies,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        try checkStatus(result);
    }

    fn checkStatus(status: rules.lock_header.Output) !void {
        switch (status) {
            .Valid => {},
            inline else => |failure| return @field(anyerror, @tagName(failure)),
        }
    }
    pub fn workspaceTarget(self: Lock, allocator: std.mem.Allocator, owner: usize, name: []const u8, requirement: []const u8) !usize {
        return workspace.find(allocator, self.packages, owner, name, requirement);
    }
};
