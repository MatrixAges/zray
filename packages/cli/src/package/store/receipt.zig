const std = @import("std");
const archive = @import("../archive.zig");
const constants = @import("cli_source").store_constants.@"zx.constants";
const abi = @import("cli_abi").layouts.@"zig:package_receipt_host";

pub const Receipt = struct {
    format_version: u32 = constants.receipt_version,
    archive_sha256: []const u8,
    files: []const archive.File,
};

pub fn verify(io: std.Io, allocator: std.mem.Allocator, root: []const u8, expected: []const u8) !void {
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const status = try @import("cli_source").receipt.executeIn(scratch.allocator(), &.{
        .root = root,
        .expected = expected,
    }, io);

    switch (status) {
        .Valid => {},
        inline else => |reason| return @field(anyerror, @tagName(reason)),
    }
}

pub fn receiptIsFile(io: std.Io, root: []const u8) !bool {
    const directory = try std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false });

    defer directory.close(io);

    const stat = try directory.statFile(io, constants.receipt_file, .{ .follow_symlinks = false });

    return stat.kind == .file;
}

pub fn loadReceipt(allocator: std.mem.Allocator, io: std.Io, root: []const u8) !*const abi.LoadedReceipt {
    const directory = try std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false });

    defer directory.close(io);

    const file = try directory.openFile(io, constants.receipt_file, .{ .follow_symlinks = false });

    defer file.close(io);

    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const bytes = try reader.interface.allocRemaining(allocator, .limited(archive.maximum_unpacked));

    const content = try std.json.parseFromSliceLeaky(struct {
        format_version: u32 = constants.receipt_version,
        archive_sha256: []const u8,
        files: []const abi.ReceiptFile,
    }, allocator, bytes, .{});

    const entries = try @import("zx").columns.pointers(@FieldType(abi.LoadedReceipt, "entries"), allocator, content.files);
    const view = try allocator.create(abi.LoadedReceipt);

    view.* = .{ .format_version = content.format_version, .archive_hash = content.archive_sha256, .entries = entries };

    return view;
}

pub fn listReceiptTree(allocator: std.mem.Allocator, io: std.Io, root: []const u8) !*const abi.Tree {
    const package = try openPackage(io, root, true);

    defer package.close(io);

    const stat = try package.stat(io);
    var walker = try package.walk(allocator);

    defer walker.deinit();
    defer while (walker.inner.stack.items.len != 0) walker.leave(io);

    var entries: std.ArrayList(*const abi.TreeEntry) = .empty;

    while (entries.items.len <= archive.maximum_entries) {
        const next = (try walker.next(io)) orelse break;
        const item = try allocator.create(abi.TreeEntry);

        item.* = .{
            .kind = switch (next.kind) {
                .directory => .Directory,
                .file => .File,
                else => .Other,
            },
            .path = try allocator.dupe(u8, next.path),
        };

        try entries.append(allocator, item);
    }

    const view = try allocator.create(abi.Tree);

    view.* = .{ .inode = @intCast(stat.inode), .entries = try entries.toOwnedSlice(allocator) };

    return view;
}

fn openPackage(io: std.Io, root: []const u8, iterate: bool) !std.Io.Dir {
    const directory = try std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false });

    defer directory.close(io);

    return directory.openDir(io, constants.package_directory, .{ .iterate = iterate, .follow_symlinks = false });
}

fn openFile(io: std.Io, root: []const u8, inode: u64, path: []const u8) !std.Io.File {
    const package = try openPackage(io, root, false);

    defer package.close(io);

    const stat = try package.stat(io);

    if (stat.inode != inode) return error.CorruptPackageStore;

    return package.openFile(io, path, .{ .follow_symlinks = false });
}

fn executable(stat: std.Io.File.Stat) ?bool {
    if (comptime !std.Io.File.Permissions.has_executable_bit) return null;

    return stat.permissions.toMode() & 0o100 != 0;
}

pub fn openTreeFile(io: std.Io, root: []const u8, inode: u64, path: []const u8) !?bool {
    const file = try openFile(io, root, inode, path);

    defer file.close(io);

    return executable(try file.stat(io));
}

pub fn hashTreeFile(allocator: std.mem.Allocator, io: std.Io, root: []const u8, inode: u64, path: []const u8, remaining: u64, expected_mode: bool) !?*const abi.HashedFile {
    const file = try openFile(io, root, inode, path);

    defer file.close(io);

    const stat = try file.stat(io);

    if (stat.kind != .file) return null;
    if (executable(stat)) |mode| if (mode != expected_mode) return null;

    var buffer: [65536]u8 = undefined;
    var reader_buffer: [65536]u8 = undefined;
    var reader = file.reader(io, &reader_buffer);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var length: u64 = 0;

    while (true) {
        const size = try reader.interface.readSliceShort(&buffer);

        if (size == 0) break;
        if (size > remaining - length) return null;

        length += size;

        hash.update(buffer[0..size]);
    }

    const digest = std.fmt.bytesToHex(hash.finalResult(), .lower);
    const view = try allocator.create(abi.HashedFile);

    view.* = .{ .length = length, .digest = try allocator.dupe(u8, &digest) };

    return view;
}
