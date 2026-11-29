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

pub fn relativePathFrom(allocator: std.mem.Allocator, base: []const u8, target: []const u8) std.mem.Allocator.Error![]const u8 {
    return std.fs.path.relativeAllocWindows(allocator, base, null, base, target);
}

pub fn copyPublishedFile(io: std.Io, source: []const u8, destination: []const u8, directory: ?u64) std.Io.Dir.CopyFileError!void {
    const root = if (directory) |handle| fromHandle(handle) else std.Io.Dir.cwd();

    return root.copyFile(source, .cwd(), destination, io, .{ .make_path = true });
}

pub fn listPublicationDirectory(allocator: std.mem.Allocator, io: std.Io, source: *const DirectorySource) ![]const Resource {
    const directory = if (source.handle) |handle|
        fromHandle(handle)

    else
        try std.Io.Dir.cwd().openDir(io, source.path.?, .{
            .iterate = true,
            .follow_symlinks = source.follow_symlinks,
        });

    defer if (source.handle == null) directory.close(io);

    var walker = try directory.walk(allocator);

    defer walker.deinit();
    defer while (walker.inner.stack.items.len != 0) walker.leave(io);

    var rows: std.ArrayList(Resource) = .empty;

    while (try nextWalkEntry(&walker, io)) |item| {
        const row = try allocator.create(ResourceEntry);

        row.* = .{ .kind = resourceKind(item.kind), .path = try allocator.dupe(u8, item.path) };

        try rows.append(allocator, row);
    }

    return rows.toOwnedSlice(allocator);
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
