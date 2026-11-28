const std = @import("std");
const abi = @import("cli_abi");
const archive = @import("../../archive.zig");
const constants = @import("cli_source").store_constants.@"zx.constants";
const LoadedReceipt = abi.layouts.@"zig:package_receipt_host".LoadedReceipt;
const TreeEntry = abi.layouts.@"zig:package_receipt_host".TreeEntry;
const HashedFile = abi.layouts.@"zig:package_receipt_host".HashedFile;
const ReceiptFile = abi.layouts.@"zig:package_receipt_host".ReceiptFile;
pub const Error = error{ReceiptHostFailure};

const Receipt = struct {
    format_version: u32 = constants.receipt_version,
    archive_sha256: []const u8,
    files: []const ReceiptFile,
};

pub const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    directory: std.Io.Dir,
    source: ?[]u8 = null,
    parsed: ?std.json.Parsed(Receipt) = null,
    loaded_view: LoadedReceipt = undefined,
    tree_view: TreeEntry = undefined,
    hashed_view: HashedFile = undefined,
    package: ?std.Io.Dir = null,
    walker: ?std.Io.Dir.Walker = null,
    file: ?std.Io.File = null,
    digest: [64]u8 = undefined,
    failure: ?anyerror = null,
    fn get(handle: *const anyopaque) *State {
        const reference: *const *State = @ptrCast(@alignCast(handle));

        return reference.*;
    }
    fn fail(self: *State, err: anyerror) Error {
        self.failure = err;

        return error.ReceiptHostFailure;
    }
    fn closeFile(self: *State) void {
        if (self.file) |file| file.close(self.io);

        self.file = null;
    }
    pub fn deinit(self: *State) void {
        self.closeFile();

        if (self.walker) |*walker| {
            while (walker.inner.stack.items.len != 0) walker.leave(self.io);

            walker.deinit();
        }

        if (self.package) |directory| directory.close(self.io);
        if (self.parsed) |parsed| parsed.deinit();
        if (self.source) |source| self.allocator.free(source);
    }
};

pub fn receiptIsFile(handle: *const anyopaque) Error!bool {
    const self = State.get(handle);
    const stat = self.directory.statFile(self.io, constants.receipt_file, .{ .follow_symlinks = false }) catch |err| return self.fail(err);

    return stat.kind == .file;
}

pub fn loadReceipt(allocator: std.mem.Allocator, handle: *const anyopaque) Error!*const LoadedReceipt {
    const self = State.get(handle);
    const io = self.io;
    const file = self.directory.openFile(io, constants.receipt_file, .{ .follow_symlinks = false }) catch |err| return self.fail(err);

    defer file.close(io);

    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const source = reader.interface.allocRemaining(self.allocator, .limited(archive.maximum_unpacked)) catch |err| return self.fail(err);
    self.source = source;
    const parsed = std.json.parseFromSlice(Receipt, self.allocator, source, .{}) catch |err| return self.fail(err);
    self.parsed = parsed;

    const entries = @import("zx").columns.pointers(@FieldType(LoadedReceipt, "entries"), allocator, parsed.value.files) catch |err| return self.fail(err);

    self.loaded_view = .{
        .format_version = parsed.value.format_version,
        .archive_hash = parsed.value.archive_sha256,
        .entries = entries,
    };

    return &self.loaded_view;
}

pub fn nextTreeEntry(handle: *const anyopaque) Error!?*const TreeEntry {
    const self = State.get(handle);

    if (self.walker == null) {
        const package = self.directory.openDir(self.io, constants.package_directory, .{ .iterate = true, .follow_symlinks = false }) catch |err| return self.fail(err);
        self.package = package;
        self.walker = package.walk(self.allocator) catch |err| return self.fail(err);
    }

    const entry = (self.walker.?.next(self.io) catch |err| return self.fail(err)) orelse return null;

    self.tree_view = .{
        .kind = switch (entry.kind) {
            .directory => .Directory,
            .file => .File,
            else => .Other,
        },
        .path = entry.path,
    };

    return &self.tree_view;
}

pub fn openTreeFile(handle: *const anyopaque, path: []const u8) Error!?bool {
    const self = State.get(handle);
    const file = self.package.?.openFile(self.io, path, .{}) catch |err| return self.fail(err);

    self.file = file;

    const stat = file.stat(self.io) catch |err| return self.fail(err);

    if (comptime !std.Io.File.Permissions.has_executable_bit) return null;

    return stat.permissions.toMode() & 0o100 != 0;
}

pub fn hashTreeFile(handle: *const anyopaque, remaining: u64) Error!?*const HashedFile {
    const self = State.get(handle);
    var buffer: [65536]u8 = undefined;
    var reader_buffer: [65536]u8 = undefined;
    var reader = self.file.?.reader(self.io, &reader_buffer);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var length: u64 = 0;

    defer self.closeFile();

    while (true) {
        const size = reader.interface.readSliceShort(&buffer) catch |err| return self.fail(err);

        if (size == 0) break;
        if (size > remaining - length) return null;

        length += size;

        hash.update(buffer[0..size]);
    }

    self.digest = std.fmt.bytesToHex(hash.finalResult(), .lower);

    self.hashed_view = .{
        .length = length,
        .digest = &self.digest,
    };

    return &self.hashed_view;
}
