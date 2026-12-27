const std = @import("std");
const sys_io = @import("standard").sys.io;
const fs_zx = @import("fs_zx");
const Fixture = @This();

pub const fs = struct {
    pub const Kind = @FieldType(@typeInfo(@typeInfo(@TypeOf(sys_io.stat)).@"fn".return_type.?).error_union.payload, "kind");
    pub const readFile = sys_io.readFile;
    pub const readFilePrefix = sys_io.readFilePrefix;
    pub const readFileOptional = sys_io.readFileOptional;
    pub const mapFile = fs_zx.mapFile;
    pub const mapFileBytes = fs_zx.mapFileBytes;
    pub const readText = fs_zx.readText;
    pub const writeFile = sys_io.writeFile;
    pub const writeFileAtomic = sys_io.writeFileAtomic;
    pub const writeText = fs_zx.writeText;
    pub const truncate = sys_io.truncate;
    pub const readRange = sys_io.readRange;
    pub const chmod = sys_io.chmod;
    pub const mkdir = sys_io.mkdir;
    pub const readdir = sys_io.readdir;
    pub const readdirMetadata = sys_io.readdirMetadata;
    pub const readdirMetadataBytes = sys_io.readdirMetadataBytes;
    pub const mkdtemp = sys_io.mkdtemp;
    pub const rmdir = sys_io.rmdir;
    pub const stat = sys_io.stat;
    pub const statBytes = sys_io.statBytes;
    pub const lstat = sys_io.lstat;
    pub const unlink = sys_io.unlink;
    pub const unlinkIfExists = fs_zx.unlinkIfExists;
    pub const rename = sys_io.rename;
    pub const copyFile = sys_io.copyFile;
    pub const realpath = sys_io.realpath;
    pub const readlink = sys_io.readlink;
};

pub const io = std.testing.io;
pub const allocator = std.testing.allocator;

temporary: std.testing.TmpDir,
arena: std.heap.ArenaAllocator,
root: []const u8,
pub fn init() !Fixture {
    var temporary = std.testing.tmpDir(.{});

    errdefer temporary.cleanup();

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const root = try temporary.dir.realPathFileAlloc(io, ".", arena.allocator());

    return .{ .temporary = temporary, .arena = arena, .root = root };
}

pub fn deinit(self: *Fixture) void {
    self.arena.deinit();
    self.temporary.cleanup();
}

pub fn path(self: *Fixture, name: []const u8) ![]const u8 {
    return std.fs.path.join(self.arena.allocator(), &.{ self.root, name });
}

pub fn write(self: *Fixture, name: []const u8, data: []const u8) !void {
    try self.temporary.dir.writeFile(io, .{ .sub_path = name, .data = data });
}

pub fn expectContent(self: *Fixture, name: []const u8, expected: []const u8) !void {
    const actual = try self.temporary.dir.readFileAlloc(io, name, self.arena.allocator(), .limited(1024 * 1024));

    try std.testing.expectEqualSlices(u8, expected, actual);
}

pub fn expectMissing(self: *Fixture, name: []const u8) !void {
    try std.testing.expectError(error.FileNotFound, self.temporary.dir.statFile(io, name, .{ .follow_symlinks = false }));
}

pub fn freeNames(gpa: std.mem.Allocator, names: []const []const u8) void {
    for (names) |name| gpa.free(name);

    gpa.free(names);
}
