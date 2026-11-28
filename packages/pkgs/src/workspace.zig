const std = @import("std");
const rules = @import("pkgs_source");
const memory = @import("memory");
const Lock = @import("root.zig").Lock;
const selection = rules.workspace_select;
const SelectionInput = std.meta.Child(selection.Input);
const Key = @FieldType(SelectionInput, "kind");

pub const Specifier = union(enum) {
    external,
    invalid,
    path: []const u8,
    named: struct { name: []const u8, range: ?[]const u8 },
};

pub fn parse(name: []const u8, text: []const u8) Specifier {
    var empty = std.heap.FixedBufferAllocator.init(&.{});
    const spec = rules.specifier.executeValue(empty.allocator(), &.{ .name = name, .requirement = text }) catch unreachable;

    return switch (spec.kind) {
        .External => .external,
        .Invalid => .invalid,
        .Path => .{ .path = spec.path.? },
        .Alias, .Name => .{ .named = .{
            .name = spec.name.?,
            .range = spec.range,
        } },
    };
}

pub fn validPath(owner: []const u8, path: []const u8, kind: @FieldType(@typeInfo(rules.workspace_path.Input).pointer.child, "kind")) bool {
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return rules.workspace_path.executeIn(empty.allocator(), &.{ .owner = owner, .path = path, .kind = kind }) catch unreachable;
}

pub fn checkOwner(spec: Specifier, owner: []const u8) !void {
    switch (spec) {
        .external, .invalid => return error.InvalidLockWorkspaceTarget,
        .path => |path| if (!validPath(owner, path, .Dependency)) return error.InvalidLockWorkspacePath,
        .named => {},
    }
}

pub const Members = struct {
    count: usize,
    names: memory.TextColumn,
    paths: memory.TextColumn,
    versions: memory.TextColumn,
    pub fn manifests(items: anytype) Members {
        return .{
            .count = items.len,
            .paths = memory.borrowTextColumn("path", items),
            .names = memory.borrowNestedColumn([]const u8, &.{ "manifest", "name" }, items),
            .versions = memory.borrowNestedColumn([]const u8, &.{ "manifest", "version" }, items),
        };
    }
    fn locked(items: []const Lock.Package) Members {
        return .{
            .count = items.len,
            .names = memory.borrowTextColumn("name", items),
            .paths = LockRows.paths(items),
            .versions = memory.borrowTextColumn("version", items),
        };
    }
    pub fn select(self: *const Members, spec: Specifier, owner: []const u8) !usize {
        return (try self.lookup(spec, owner, &.{}, true, 0)) orelse error.InvalidLockWorkspaceTarget;
    }
    pub fn absolute(self: *const Members, root: []const u8, path: []const u8) ?usize {
        return self.search(.HostPath, path, root, null, &.{}, 0) catch unreachable;
    }
    fn lookup(self: *const Members, spec: Specifier, owner: []const u8, local: []const u8, check_owner: bool, base: usize) !?usize {
        return switch (spec) {
            .path => |path| self.search(if (check_owner) .CheckedRelativePath else .RelativePath, path, owner, null, local, base),
            .named => |named| self.search(.Name, named.name, owner, named.range, local, base),
            .invalid, .external => self.search(.Invalid, "", owner, null, local, base),
        };
    }
    fn search(self: *const Members, kind: Key, value: []const u8, owner: []const u8, range: ?[]const u8, local: []const u8, base: usize) !?usize {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const selected = selection.executeIn(scratch.allocator(), &.{
            .count = self.count,
            .names = @ptrCast(&self.names),
            .paths = @ptrCast(&self.paths),
            .versions = @ptrCast(&self.versions),
            .local = local,
            .base = base,
            .kind = kind,
            .value = value,
            .owner = owner,
            .range = range,
            .limit = std.math.maxInt(usize),
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return switch (selected.status) {
            .Found => @intCast(selected.row),
            .Missing => null,
            .InvalidRange => error.InvalidRange,
            .InvalidVersion => error.InvalidVersion,
            .Overflow => error.Overflow,
            .LockVersionMismatch => error.LockVersionMismatch,
            .InvalidLockWorkspacePath => error.InvalidLockWorkspacePath,
            .InvalidLockWorkspaceTarget => error.InvalidLockWorkspaceTarget,
        };
    }
};

pub fn find(spec: Specifier, packages: []const Lock.Package, owner: usize) !usize {
    if (owner >= packages.len or packages[owner].source != .workspace) return error.InvalidLockWorkspaceTarget;
    if (spec == .invalid or spec == .external) return error.InvalidLockWorkspaceTarget;

    const path = packages[owner].source.workspace;
    var window: LockRows = .{};
    var first: usize = 0;
    var check_owner = true;

    while (first < packages.len) {
        const rows = window.take(packages[first..]);

        if (window.count != 0) {
            const view = Members.locked(rows);

            if (try view.lookup(spec, path, window.local, check_owner, first)) |row| return row;

            check_owner = false;
        }

        first += rows.len;
    }

    return error.InvalidLockWorkspaceTarget;
}

pub fn matches(spec: Specifier, owner: []const u8, target: Lock.Package) !bool {
    if (spec == .path) _ = target.source.workspace;

    const member = Members.locked(&.{target});

    return (try member.lookup(spec, owner, &.{}, false, 0)) != null;
}

const LockRows = struct {
    const Self = @This();

    tags: [64]u8 = undefined,
    local: []const u8 = &.{},
    count: usize = 0,
    // Lock packages may interleave the two variants. Lend their tags in bounded
    // windows so a read-only lookup never needs a heap allocation or table copy.
    pub fn take(self: *Self, remaining: []const Lock.Package) []const Lock.Package {
        const rows = remaining[0..@min(self.tags.len, remaining.len)];

        self.count = 0;

        for (rows, self.tags[0..rows.len]) |row, *tag| {
            tag.* = @intFromBool(row.source == .workspace);
            self.count += tag.*;
        }

        self.local = if (self.count == rows.len) &.{} else self.tags[0..rows.len];

        return rows;
    }

    pub fn paths(rows: []const Lock.Package) memory.TextColumn {
        var sample: Lock.Package = undefined;
        sample.source = .{ .workspace = undefined };

        return memory.borrowProjectedText(rows, &sample, &sample.source.workspace);
    }
};

pub const manifest = struct {
    const Pair = std.meta.Child(rules.manifest_matches.Input);
    pub const Location = std.meta.Child(rules.first_external.Output);

    pub fn inspect(members: anytype) Location {
        const production = memory.borrowListPath([]const u8, &.{ "manifest", "dependencies" }, &.{"requirement"}, members);
        const development = memory.borrowListPath([]const u8, &.{ "manifest", "dev_dependencies" }, &.{"requirement"}, members);
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return (rules.first_external.executeIn(scratch.allocator(), &.{
            .count = members.len,
            .production = @ptrCast(&production),
            .development = @ptrCast(&development),
        }) catch unreachable).*;
    }
    pub fn firstExternal(members: anytype) ?Location {
        const location = inspect(members);

        return if (location.found) location else null;
    }
    fn handles(comptime T: type, columns: anytype) T {
        var result: T = undefined;

        inline for (@typeInfo(T).@"struct".field_names) |name| {
            @field(result, name) = @ptrCast(&@field(columns.*, name));
        }

        return result;
    }
    pub const Manifests = struct {
        names: memory.TextColumn,
        versions: memory.TextColumn,
        production_names: memory.ListColumn,
        production_requirements: memory.ListColumn,
        development_names: memory.ListColumn,
        development_requirements: memory.ListColumn,
        pub fn borrow(comptime prefix: []const []const u8, rows: anytype) Manifests {
            const production = prefix ++ &[_][]const u8{"dependencies"};
            const development = prefix ++ &[_][]const u8{"dev_dependencies"};

            return .{
                .names = memory.borrowNestedColumn([]const u8, prefix ++ &[_][]const u8{"name"}, rows),
                .versions = memory.borrowNestedColumn([]const u8, prefix ++ &[_][]const u8{"version"}, rows),
                .production_names = memory.borrowListPath([]const u8, production, &.{"name"}, rows),
                .production_requirements = memory.borrowListPath([]const u8, production, &.{"requirement"}, rows),
                .development_names = memory.borrowListPath([]const u8, development, &.{"name"}, rows),
                .development_requirements = memory.borrowListPath([]const u8, development, &.{"requirement"}, rows),
            };
        }

        pub fn input(self: *const Manifests) std.meta.Child(@FieldType(Pair, "manifests")) {
            return handles(std.meta.Child(@FieldType(Pair, "manifests")), self);
        }
    };
    const Locked = struct {
        names: memory.TextColumn,
        versions: memory.TextColumn,
        edge_names: memory.ListColumn,
        requirements: memory.ListColumn,
        kinds: memory.ListColumn,
        fn borrow(rows: []const Lock.Package) Locked {
            return .{
                .names = memory.borrowTextColumn("name", rows),
                .versions = memory.borrowTextColumn("version", rows),
                .edge_names = memory.borrowListColumn([]const u8, "dependencies", "name", rows),
                .requirements = memory.borrowListColumn([]const u8, "dependencies", "requirement", rows),
                .kinds = memory.borrowListColumn(bool, "dependencies", "development", rows),
            };
        }

        pub fn input(self: *const Locked) std.meta.Child(@FieldType(Pair, "locked")) {
            return handles(std.meta.Child(@FieldType(Pair, "locked")), self);
        }
    };
    pub fn matches(data: anytype, package: Lock.Package) bool {
        const rows: []const @TypeOf(data) = @as(*const [1]@TypeOf(data), @ptrCast(&data));
        const manifests = Manifests.borrow(&.{}, rows);
        const locked = Locked.borrow(@as(*const [1]Lock.Package, @ptrCast(&package)));
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return rules.manifest_matches.executeIn(empty.allocator(), &.{
            .manifests = &manifests.input(),
            .locked = &locked.input(),
            .member = 0,
            .package = 0,
            .archive = package.source == .archive,
            .has_workspace = data.workspace != null,
        }) catch unreachable;
    }
    pub fn memberAt(members: anytype, ordinal: usize, path: []const u8) ?usize {
        const paths = memory.borrowTextColumn("path", members);
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const selected = rules.workspace_member.executeIn(empty.allocator(), &.{
            .paths = @ptrCast(&paths),
            .count = members.len,
            .ordinal = ordinal,
            .path = path,
        }) catch unreachable;

        return if (selected) |row| @intCast(row) else null;
    }
    pub fn matchesWorkspace(lock: Lock, members: anytype) bool {
        const manifests = Manifests.borrow(&.{"manifest"}, members);
        const paths = memory.borrowTextColumn("path", members);
        var ordinal: u64 = 0;
        var first: usize = 0;
        var window: LockRows = .{};
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        while (first < lock.packages.len) {
            const rows = window.take(lock.packages[first..]);

            first += rows.len;

            if (window.count == 0) continue;

            const locked = Locked.borrow(rows);
            const locked_paths = LockRows.paths(rows);

            const next = rules.workspace_compare.executeIn(empty.allocator(), &.{
                .manifests = &manifests.input(),
                .locked = &locked.input(),
                .paths = @ptrCast(&paths),
                .count = members.len,
                .ordinal = ordinal,
                .local = window.local,
                .length = rows.len,
                .locked_paths = @ptrCast(&locked_paths),
            }) catch unreachable;

            ordinal = next orelse return false;
        }

        return ordinal == members.len;
    }
};

pub const graph = struct {
    const traversal = rules.dependency_graph;
    pub const depth_limit = 256;
    pub const Input = @typeInfo(traversal.Input).pointer.child;
    const Result = std.meta.Child(traversal.Output);
    const Mode = enum { workspace, lock };

    pub fn prepare(storage: []u8, packages: anytype, comptime mode: Mode) void {
        if (mode == .lock) {
            for (packages, storage) |package, *mark| mark.* = @intFromBool(package.source == .workspace);
        } else {
            @memset(storage, @intFromBool(true));
        }
    }

    pub fn check(allocator: std.mem.Allocator, packages: anytype, comptime mode: Mode) !Result {
        const marks = if (mode == .lock) try allocator.alloc(u8, packages.len) else null;

        defer if (marks) |storage| allocator.free(storage);

        if (marks) |storage| prepare(storage, packages, .lock);

        const targets = memory.borrowListColumn(usize, "dependencies", "target", packages);
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const query: Input = .{
            .targets = @ptrCast(&targets),
            .count = packages.len,
            .limit = null,
            .ranked = mode == .lock,
            .initial_marks = marks,
        };

        const result = try traversal.executeIn(arena.allocator(), &query);

        return result.*;
    }

    const assembly = @import("pkgs_source").workspace_graph;
    const AssemblyResult = std.meta.Child(assembly.Output);
    pub const AssemblyOutcome = struct { owner: u64, edge: u64, status: @FieldType(AssemblyResult, "status") };

    pub fn assemble(allocator: std.mem.Allocator, root: []const u8, packages: anytype, edges: anytype, capacity: u64) error{OutOfMemory}!AssemblyOutcome {
        _ = capacity;

        const manifests = manifest.Manifests.borrow(&.{"manifest"}, packages);
        const paths = memory.borrowTextColumn("path", packages);
        var temporary: std.heap.ArenaAllocator = .init(allocator);

        defer temporary.deinit();

        const scratch = temporary.allocator();

        const portable_root = if (comptime std.fs.path.sep == '/') root else path: {
            const native = try std.fs.path.resolve(scratch, &.{root});

            std.mem.replaceScalar(u8, native, std.fs.path.sep, '/');

            break :path native;
        };

        const result = assembly.executeIn(scratch, &.{
            .manifests = &manifests.input(),
            .paths = @ptrCast(&paths),
            .root = portable_root,
            .count = packages.len,
            .limit = std.math.maxInt(usize),
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        if (result.status == .Valid) {
            for (result.edges, edges) |src, *dst| {
                dst.* = .{
                    .name = src.name,
                    .target = @intCast(src.target),
                    .development = src.development,
                };
            }
        }

        return .{
            .owner = result.owner,
            .edge = result.edge,
            .status = result.status,
        };
    }
};
