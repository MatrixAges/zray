const std = @import("std");
const pkgs = @import("pkgs");
const host = @import("../host.zig");
const Lock = pkgs.Lock;
const Manifest = @import("../../manifest/model.zig").Manifest;
const abi = @import("cli_abi").layouts.@"zig:installation_host";
const memory = @import("zx").memory;
const columns = @import("zx").columns;
const advance = @import("pkgs_source").install_advance;
const AdvanceInput = std.meta.Child(advance.Input);
const Entries = std.meta.Child(@FieldType(AdvanceInput, "production"));

const Declarations = struct {
    dependencies: @FieldType(Manifest, "dependencies"),
    dev_dependencies: @FieldType(Manifest, "dev_dependencies"),
    fn borrow(manifest: *const Manifest) Declarations {
        return .{ .dependencies = manifest.dependencies, .dev_dependencies = manifest.dev_dependencies };
    }
};

pub const State = struct {
    session: *host.Context,
    packages: std.ArrayList(Lock.Package) = .empty,
    archive_declarations: std.ArrayList(Declarations) = .empty,
    resolver: pkgs.install.Resolver,
    archive_manifest: Manifest = undefined,
    archive_identity: abi.ArchiveIdentity = undefined,
    handle: *State = undefined,
    pub fn get(handle: *const anyopaque) *State {
        const reference: *const *State = @ptrCast(@alignCast(handle));

        return reference.*;
    }
};

pub fn prepareIndex(handle: *const anyopaque) host.Error!*const abi.Catalog {
    const session = host.Context.get(handle);
    const allocator = session.allocator;
    const options = session.options;

    const source = if (options.index) |path|
        std.Io.Dir.cwd().readFileAlloc(session.io, path, allocator, .limited(16 * 1024 * 1024)) catch |err| return session.fail(err)

    else
        @import("bundle").index;

    const parsed = pkgs.Index.parse(allocator, source) catch |err| return session.fail(err);
    const directory = if (options.index) |path| std.fs.path.dirname(path) orelse "." else ".";
    const index_base = session.physicalPath(directory) catch |err| return session.fail(err);
    const fresh = allocator.create(State) catch |err| return session.fail(err);
    const view = allocator.create(abi.Catalog) catch |err| return session.fail(err);

    fresh.* = .{
        .session = session,
        .resolver = pkgs.install.Resolver.init(session.members, parsed.value),
        .handle = fresh,
    };

    fresh.packages.ensureTotalCapacity(allocator, session.members.len) catch |err| return session.fail(err);

    view.* = .{ .build = @ptrCast(&fresh.handle), .index_base = index_base };

    return view;
}

pub fn seedMember(handle: *const anyopaque, index: u64) host.Error![]const u8 {
    const fresh = State.get(handle);
    const session = fresh.session;
    const member = &session.members[@intCast(index)];
    const path = std.fs.path.resolve(session.allocator, &.{ session.root, member.path }) catch |err| return session.fail(err);

    fresh.packages.appendAssumeCapacity(.{
        .name = member.manifest.name,
        .version = member.manifest.version,
        .source = .{ .workspace = member.path },
        .dependencies = &.{},
    });

    return session.physicalPath(path) catch |err| session.fail(err);
}

pub fn advanceDependency(handle: *const anyopaque, index: u64, cursor: u64, remaining: u64) host.Error!*const abi.Advance {
    const fresh = State.get(handle);
    const session = fresh.session;
    const allocator = session.allocator;
    const members = session.members;
    const row: usize = @intCast(index);
    const local = row < members.len;

    const declarations = if (local)
        Declarations.borrow(&members[row].manifest)

    else
        fresh.archive_declarations.items[row - members.len];

    const production = BorrowedDeclarations.init(declarations.dependencies);
    const development = BorrowedDeclarations.init(declarations.dev_dependencies);
    const resolver = &fresh.resolver;
    const limit = std.math.maxInt(usize);

    const next = advance.executeValue(allocator, &.{
        .members = &.{
            .names = @ptrCast(&resolver.members.names),
            .paths = @ptrCast(&resolver.members.paths),
            .versions = @ptrCast(&resolver.members.versions),
            .count = resolver.members.count,
            .local = &.{},
        },
        .catalog = &.{
            .names = @ptrCast(&resolver.names),
            .versions = @ptrCast(&resolver.versions),
            .archives = @ptrCast(&resolver.archives),
            .digests = @ptrCast(&resolver.digests),
            .count = resolver.index.packages.len,
            .limit = limit,
        },
        .production = &production.input(),
        .development = &development.input(),
        .owner = if (local) members[row].path else null,
        .cursor = cursor,
        .remaining = remaining,
        .limit = limit,
    }) catch |err| return session.fail(err);

    const release = switch (next.status) {
        .Done => null,
        .Archive => releaseView(allocator, next.pending_name.?, next.release.?) catch |err| return session.fail(err),
        inline else => |status| return session.fail(@field(anyerror, @tagName(status))),
    };

    const view = allocator.create(abi.Advance) catch |err| return session.fail(err);

    view.* = .{
        .cursor = next.cursor,
        .edges = columns.slice(@FieldType(abi.Advance, "edges"), next.rows),
        .release = release,
    };

    return view;
}

const BorrowedDeclarations = struct {
    names: memory.TextColumn,
    requirements: memory.TextColumn,
    count: usize,
    fn init(rows: @FieldType(Manifest, "dependencies")) BorrowedDeclarations {
        return .{
            .names = memory.borrowTextColumn("name", rows),
            .requirements = memory.borrowTextColumn("requirement", rows),
            .count = rows.len,
        };
    }
    fn input(self: *const BorrowedDeclarations) Entries {
        return .{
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

pub fn finishDependencies(handle: *const anyopaque, index: u64, batches: []const []const *const abi.Edge, count: u64) host.Error!u64 {
    const fresh = State.get(handle);
    const session = fresh.session;
    const rows = session.allocator.alloc(Lock.Dependency, @intCast(count)) catch |err| return session.fail(err);
    var offset: usize = 0;

    for (batches) |batch| {
        for (batch, rows[offset..][0..batch.len]) |edge, *row| {
            row.* = .{
                .name = edge.name,
                .requirement = edge.requirement,
                .target = @intCast(edge.target),
                .development = edge.development,
            };
        }

        offset += batch.len;
    }

    fresh.packages.items[@intCast(index)].dependencies = rows;

    return count;
}

pub fn finishFresh(handle: *const anyopaque) host.Error!void {
    const fresh = State.get(handle);
    const session = fresh.session;
    const allocator = session.allocator;

    const lock: Lock = .{
        .format_version = 1,
        .packages = fresh.packages.toOwnedSlice(allocator) catch |err| return session.fail(err),
    };

    lock.validate(allocator) catch |err| return session.fail(err);

    session.lock = .{ .lock = lock };
}
