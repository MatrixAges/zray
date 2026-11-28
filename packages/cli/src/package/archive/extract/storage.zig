const std = @import("std");

pub fn makeTarDirectory(io: std.Io, handle: *const anyopaque, path: []const u8) std.Io.Dir.CreateDirPathError!void {
    const directory: *const std.Io.Dir = @ptrCast(@alignCast(handle));

    return directory.createDirPath(io, path);
}

const WriteError = std.Io.File.OpenError || std.Io.File.Writer.Error;

pub fn writeTarFile(io: std.Io, handle: *const anyopaque, path: []const u8, content: []const u8, executable: bool) WriteError!void {
    const directory: *const std.Io.Dir = @ptrCast(@alignCast(handle));

    const file = try directory.createFile(io, path, .{
        .exclusive = true,
        .permissions = if (executable) .executable_file else .default_file,
    });

    defer file.close(io);

    try file.writeStreamingAll(io, content);
}
