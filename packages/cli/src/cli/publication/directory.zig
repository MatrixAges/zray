const std = @import("std");
pub const resolveNative = @import("zx").native_lookup.Resolver(&.{@This()}).resolve;
const abi = @import("publication_abi");
const ResourceEntry = abi.layouts.@"zig:publication_host".ResourceEntry;
const Kind = abi.native.@"zig:publication_host".ResourceKind;
const Resource = abi.native.@"zig:publication_host".ResourceEntry;
const DirectorySource = abi.layouts.@"zig:publication_host".DirectorySource;

pub fn handleValue(directory: std.Io.Dir) u64 {
    return switch (@typeInfo(std.Io.Dir.Handle)) {
        .pointer => @intFromPtr(directory.handle),
        .int => @intCast(directory.handle),
        else => unreachable,
    };
}

fn fromHandle(value: u64) std.Io.Dir {
    return .{ .handle = switch (@typeInfo(std.Io.Dir.Handle)) {
        .pointer => @ptrFromInt(value),
        .int => @intCast(value),
        else => unreachable,
    } };
}

pub fn copyPublishedFile(io: std.Io, source: []const u8, destination: []const u8, directory: ?u64) std.Io.Dir.CopyFileError!void {
    const root = if (directory) |handle| fromHandle(handle) else std.Io.Dir.cwd();

    return root.copyFile(source, .cwd(), destination, io, .{ .make_path = true });
}

pub fn inspectDirectory(allocator: std.mem.Allocator, io: std.Io, source: *const DirectorySource) !*const abi.layouts.@"zig:publication_host".DirectoryListing {
    const probe = source.probe;

    const directory = if (source.handle) |handle| fromHandle(handle) else openDirectory(io, source) catch |err| {
        if (probe != null and (probe.?.file != null or err == error.FileNotFound)) {
            return &.{ .entries = &.{}, .opened = false, .inode = null, .file_size = null };
        }

        return err;
    };

    defer if (source.handle == null) directory.close(io);

    if (probe) |query| {
        const path = query.file orelse return &.{ .entries = &.{}, .opened = true, .inode = null, .file_size = null };
        const file = directory.openFile(io, path, .{}) catch return &.{ .entries = &.{}, .opened = true, .inode = null, .file_size = null };

        defer file.close(io);

        const info = try file.stat(io);
        const result = try allocator.create(abi.layouts.@"zig:publication_host".DirectoryListing);
        result.* = .{ .entries = &.{}, .opened = true, .inode = null, .file_size = if (info.kind == .file) info.size else null };

        return result;
    }

    const inode: ?u64 = if (source.identify == true) @intCast((try directory.stat(io)).inode) else null;
    const maximum = source.maximum_entries orelse std.math.maxInt(u64);
    var walker = try directory.walk(allocator);

    defer walker.deinit();
    defer while (walker.inner.stack.items.len != 0) walker.leave(io);

    var rows: std.ArrayList(Resource) = .empty;

    while (rows.items.len < maximum) {
        const item = (try nextWalkEntry(&walker, io)) orelse break;
        const row = try allocator.create(ResourceEntry);

        row.* = .{ .kind = resourceKind(item.kind), .path = try allocator.dupe(u8, item.path) };

        try rows.append(allocator, row);
    }

    const listing = try allocator.create(abi.layouts.@"zig:publication_host".DirectoryListing);
    listing.* = .{ .entries = try rows.toOwnedSlice(allocator), .inode = inode, .opened = true, .file_size = null };

    return listing;
}

fn openDirectory(io: std.Io, source: *const DirectorySource) !std.Io.Dir {
    const options: std.Io.Dir.OpenOptions = .{ .iterate = source.probe == null, .follow_symlinks = source.follow_symlinks };
    const cwd: std.Io.Dir = .cwd();
    const parent_path = source.parent orelse return cwd.openDir(io, source.path.?, options);
    const parent = try cwd.openDir(io, parent_path, .{ .follow_symlinks = source.follow_symlinks });

    defer parent.close(io);

    return parent.openDir(io, source.path.?, options);
}

fn resourceKind(kind: std.Io.File.Kind) Kind {
    return switch (kind) {
        .file => .Regular,
        .directory => .Directory,
        .sym_link => .Symlink,
        else => .Other,
    };
}

fn nextWalkEntry(walker: *std.Io.Dir.Walker, io: std.Io) !?std.Io.Dir.Walker.Entry {
    // The macOS arm64 ReleaseSmall build can hoist the path-buffer pointer
    // across its initial allocation when the walker is inlined here.
    return @call(.never_inline, std.Io.Dir.Walker.next, .{ walker, io });
}
