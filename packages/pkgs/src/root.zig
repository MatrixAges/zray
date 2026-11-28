const std = @import("std");
const rules = @import("pkgs_source");
const memory = @import("memory");
pub const workspace = @import("workspace.zig");
pub const graph = workspace.graph;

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
    pub fn validate(self: Index) !void {
        const names = memory.borrowTextColumn("name", self.packages);
        const versions = memory.borrowListColumn([]const u8, "versions", "version", self.packages);
        const archives = memory.borrowListColumn([]const u8, "versions", "archive", self.packages);
        const digests = memory.borrowListColumn([]const u8, "versions", "sha256", self.packages);
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const status = rules.index_validate.executeIn(empty.allocator(), &.{
            .format = self.format_version,
            .count = self.packages.len,
            .limit = std.math.maxInt(usize),
            .names = @ptrCast(&names),
            .versions = @ptrCast(&versions),
            .archives = @ptrCast(&archives),
            .digests = @ptrCast(&digests),
        }) catch unreachable;

        switch (status) {
            .Valid => {},
            .UnsupportedIndexVersion => return error.UnsupportedIndexVersion,
            .InvalidPackageName => return error.InvalidPackageName,
            .PackageHasNoVersions => return error.PackageHasNoVersions,
            .DuplicatePackage => return error.DuplicatePackage,
            .DuplicatePackageVersion => return error.DuplicatePackageVersion,
            .InvalidArchiveSource => return error.InvalidArchiveSource,
            .InvalidArchiveDigest => return error.InvalidArchiveDigest,
            .InvalidVersion => return error.InvalidVersion,
            .Overflow => return error.Overflow,
            .InvalidRange => unreachable,
        }
    }
    pub fn select(self: Index, package_name: []const u8, requirement: []const u8) !?Release {
        const names = memory.borrowTextColumn("name", self.packages);
        const versions = memory.borrowListColumn([]const u8, "versions", "version", self.packages);
        const archives = memory.borrowListColumn([]const u8, "versions", "archive", self.packages);
        const digests = memory.borrowListColumn([]const u8, "versions", "sha256", self.packages);
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const chosen = try rules.index_select.executeIn(scratch.allocator(), &.{
            .name = package_name,
            .range = requirement,
            .count = self.packages.len,
            .limit = std.math.maxInt(usize),
            .names = @ptrCast(&names),
            .versions = @ptrCast(&versions),
            .archives = @ptrCast(&archives),
            .digests = @ptrCast(&digests),
        });

        switch (chosen.status) {
            .Valid => return if (chosen.value) |value| .{ .version = value.version, .archive = value.archive, .sha256 = value.sha256 } else null,
            .InvalidRange => return error.InvalidRange,
            .InvalidVersion => return error.InvalidVersion,
            .Overflow => return error.Overflow,
            else => unreachable,
        }
    }
};

pub const Lock = struct {
    pub const Archive = struct { archive: []const u8, sha256: []const u8 };
    pub const Source = union(enum) { workspace: []const u8, archive: Archive };
    pub const Dependency = struct { name: []const u8, requirement: []const u8, development: bool, target: usize };
    pub const Package = struct { name: []const u8, version: []const u8, source: Source, dependencies: []const Dependency };
    pub const maximum_packages = 65536;
    pub const maximum_dependencies = 262144;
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
        workspace.graph.prepare(marks, packages, .lock);

        var sample: Lock.Package = undefined;
        sample.source = .{ .workspace = undefined };
        const paths = memory.borrowProjectedText(packages, &sample, &sample.source.workspace);
        sample.source = .{ .archive = undefined };

        const archives = memory.borrowProjectedText(packages, &sample, &sample.source.archive.archive);
        const digests = memory.borrowProjectedText(packages, &sample, &sample.source.archive.sha256);
        const names = memory.borrowTextColumn("name", packages);
        const versions = memory.borrowTextColumn("version", packages);
        const targets = memory.borrowListColumn(usize, "dependencies", "target", packages);
        const edge_names = memory.borrowListColumn([]const u8, "dependencies", "name", packages);
        const requirements = memory.borrowListColumn([]const u8, "dependencies", "requirement", packages);
        const development = memory.borrowListColumn(bool, "dependencies", "development", packages);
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
            .edges = &.{
                .targets = @ptrCast(&targets),
                .edge_names = @ptrCast(&edge_names),
                .requirements = @ptrCast(&requirements),
                .development = @ptrCast(&development),
            },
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
            .UnsupportedLockVersion => return error.UnsupportedLockVersion,
            .InvalidLockPackageCount => return error.InvalidLockPackageCount,
            .MissingLockWorkspaceRoot => return error.MissingLockWorkspaceRoot,
            .InvalidPackageName => return error.InvalidPackageName,
            .InvalidVersion => return error.InvalidVersion,
            .Overflow => return error.Overflow,
            .InvalidLockWorkspacePath => return error.InvalidLockWorkspacePath,
            .DuplicateLockWorkspacePath => return error.DuplicateLockWorkspacePath,
            .DuplicateLockWorkspaceName => return error.DuplicateLockWorkspaceName,
            .InvalidArchiveSource => return error.InvalidArchiveSource,
            .InvalidArchiveDigest => return error.InvalidArchiveDigest,
            .DuplicateLockArchive => return error.DuplicateLockArchive,
            .DuplicateLockPackage => return error.DuplicateLockPackage,
            .TooManyLockDependencies => return error.TooManyLockDependencies,
            .DuplicateLockDependency => return error.DuplicateLockDependency,
            .InvalidLockTarget => return error.InvalidLockTarget,
            .ArchiveHasDevelopmentDependency => return error.ArchiveHasDevelopmentDependency,
            .InvalidLockWorkspaceTarget => return error.InvalidLockWorkspaceTarget,
            .InvalidLockArchiveTarget => return error.InvalidLockArchiveTarget,
            .InvalidRange => return error.InvalidRange,
            .LockVersionMismatch => return error.LockVersionMismatch,
            .CyclicPackageDependencies => return error.CyclicPackageDependencies,
            .PackageDependencyDepthExceeded => return error.PackageDependencyDepthExceeded,
            .UnreachableLockPackage => return error.UnreachableLockPackage,
        }
    }
    pub fn workspaceTarget(self: Lock, _: std.mem.Allocator, owner: usize, name: []const u8, requirement: []const u8) !usize {
        return workspace.find(workspace.parse(name, requirement), self.packages, owner);
    }
};

pub const install = struct {
    const Members = workspace.Members;
    const Input = std.meta.Child(rules.install_advance.Input);

    pub const Resolver = struct {
        members: Members,
        index: Index,
        names: memory.TextColumn,
        versions: memory.ListColumn,
        archives: memory.ListColumn,
        digests: memory.ListColumn,
        pub fn init(members: anytype, index: Index) Resolver {
            return .{
                .members = Members.manifests(members),
                .index = index,
                .names = memory.borrowTextColumn("name", index.packages),
                .versions = memory.borrowListColumn([]const u8, "versions", "version", index.packages),
                .archives = memory.borrowListColumn([]const u8, "versions", "archive", index.packages),
                .digests = memory.borrowListColumn([]const u8, "versions", "sha256", index.packages),
            };
        }
    };
    const Entries = struct {
        names: memory.TextColumn,
        requirements: memory.TextColumn,
        count: usize,
        fn borrow(items: anytype) Entries {
            return .{
                .names = memory.borrowTextColumn("name", items),
                .requirements = memory.borrowTextColumn("requirement", items),
                .count = items.len,
            };
        }

        fn input(self: *const Entries) std.meta.Child(@FieldType(Input, "production")) {
            return .{ .names = @ptrCast(&self.names), .requirements = @ptrCast(&self.requirements), .count = self.count };
        }
    };
    pub const Dependencies = struct {
        production: Entries,
        development: Entries,
        rows: std.ArrayList(Lock.Dependency) = .empty,
        cursor: u64,
        pub fn init(self: *Dependencies, manifest: anytype) void {
            self.production = Entries.borrow(manifest.dependencies);
            self.development = Entries.borrow(manifest.dev_dependencies);
            self.rows = .empty;
            self.cursor = 0;
        }

        pub const Pending = struct { name: []const u8, release: Index.Release };

        pub fn accept(self: *Dependencies, target: usize) void {
            self.rows.items[@intCast(self.cursor)].target = target;

            self.cursor += 1;
        }
        pub fn advance(self: *Dependencies, allocator: std.mem.Allocator, resolver: *const Resolver, owner: ?[]const u8, remaining: usize) !?Pending {
            const members = &resolver.members;
            const limit = std.math.maxInt(usize);

            const next = rules.install_advance.executeIn(allocator, &.{
                .members = &.{ .names = @ptrCast(&members.names), .versions = @ptrCast(&members.versions), .paths = @ptrCast(&members.paths), .count = members.count, .local = &.{} },
                .catalog = &.{
                    .names = @ptrCast(&resolver.names),
                    .versions = @ptrCast(&resolver.versions),
                    .archives = @ptrCast(&resolver.archives),
                    .digests = @ptrCast(&resolver.digests),
                    .count = resolver.index.packages.len,
                    .limit = limit,
                },
                .production = &self.production.input(),
                .development = &self.development.input(),
                .owner = owner,
                .cursor = self.cursor,
                .remaining = remaining,
                .limit = limit,
            }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            try self.rows.ensureUnusedCapacity(allocator, next.rows.len);

            for (next.rows) |row| {
                self.rows.appendAssumeCapacity(.{
                    .name = row.name,
                    .requirement = row.requirement,
                    .target = @intCast(row.target),
                    .development = row.development,
                });
            }

            return switch (next.status) {
                .Done => done: {
                    self.cursor = next.cursor;

                    break :done null;
                },
                .Archive => pending: {
                    self.cursor = next.cursor;

                    const release = next.release.?;

                    break :pending .{
                        .name = next.pending_name.?,
                        .release = .{ .version = release.version, .archive = release.archive, .sha256 = release.sha256 },
                    };
                },
                .TooManyLockDependencies => error.TooManyLockDependencies,
                .InvalidLockWorkspaceTarget => error.InvalidLockWorkspaceTarget,
                .InvalidLockWorkspacePath => error.InvalidLockWorkspacePath,
                .LockVersionMismatch => error.LockVersionMismatch,
                .InvalidRange => error.InvalidRange,
                .InvalidVersion => error.InvalidVersion,
                .Overflow => error.Overflow,
                .PackageVersionNotFound => error.PackageVersionNotFound,
            };
        }
    };
    pub const Archives = struct {
        const Rule = rules.install_archive;
        const State = std.meta.Child(@FieldType(Rule.zx_pending, "store_0"));

        const StoreHost = struct {
            store_0: *State,
            archive: *Archives,
            pub fn commit(self: *StoreHost, pending: anytype) std.mem.Allocator.Error!void {
                const next = pending.store_0 orelse return;
                const archive = self.archive;
                const retained = archive.buckets;
                const updated = next.buckets;

                if (retained.ptr != updated.ptr or retained.len != updated.len) {
                    if (retained.len == updated.len) {
                        @memcpy(retained, updated);
                    } else {
                        archive.buckets = try archive.allocator.dupe(u32, updated);
                        archive.allocator.free(retained);
                    }
                }

                archive.indexed = @intCast(next.indexed);
            }
        };
        allocator: std.mem.Allocator,
        buckets: []u32 = &.{},
        indexed: usize = 0,
        const Selection = union(enum) { existing: usize, remote, local };

        pub fn deinit(self: *Archives) void {
            self.allocator.free(self.buckets);
        }
        pub fn plan(self: *Archives, packages: []const Lock.Package, first: usize, digest: []const u8, name: []const u8, release: Index.Release) !Selection {
            const archives = packages[first..];
            const names = memory.borrowTextColumn("name", archives);
            const versions = memory.borrowTextColumn("version", archives);
            var sample: Lock.Package = undefined;
            sample.source = .{ .archive = undefined };
            const digests = memory.borrowProjectedText(archives, &sample, &sample.source.archive.sha256);
            var arena = std.heap.ArenaAllocator.init(self.allocator);

            defer arena.deinit();

            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
            const state: std.meta.Child(State) = .{ .buckets = self.buckets, .indexed = self.indexed };
            var state_ptr: State = &state;
            var host: StoreHost = .{ .store_0 = &state_ptr, .archive = self };

            const selected = Rule.executeIn(scratch.allocator(), &.{
                .names = @ptrCast(&names),
                .versions = @ptrCast(&versions),
                .digests = @ptrCast(&digests),
                .first = first,
                .count = archives.len,
                .maximum = Lock.maximum_packages,
                .digest = digest,
                .name = name,
                .version = release.version,
                .archive = release.archive,
            }, &host) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            return switch (selected.action) {
                .Existing => .{ .existing = @intCast(selected.row) },
                .Local => .local,
                .Remote => .remote,
                .InvalidLockPackageCount => error.InvalidLockPackageCount,
                .PackageArchiveIdentityMismatch => error.PackageArchiveIdentityMismatch,
            };
        }
    };
    pub fn verify(name: []const u8, expected_version: []const u8, manifest: anytype) error{ PackageArchiveIdentityMismatch, ArchiveContainsWorkspace }!void {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const status = rules.install_identity.executeIn(empty.allocator(), &.{
            .name = manifest.name,
            .version = manifest.version,
            .expected_name = name,
            .expected_version = expected_version,
            .has_workspace = manifest.workspace != null,
        }) catch unreachable;

        return switch (status) {
            .Valid => {},
            .PackageArchiveIdentityMismatch => error.PackageArchiveIdentityMismatch,
            .ArchiveContainsWorkspace => error.ArchiveContainsWorkspace,
        };
    }

    pub const archiveTransport = rules.archive_transport.executeIn;
};
