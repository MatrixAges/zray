const std = @import("std");
const shared = @import("shared_standard");
const columns = @import("zx").columns;
const FileSystem = @import("cli_abi").native.@"std:fs";
pub const bytes = shared.bytes;
pub const crypto = shared.crypto;
pub const encoding = shared.encoding;
pub const integer = shared.integer;
pub const os = shared.os;
pub const path = shared.path;

pub const fs = struct {
    pub const readFile = shared.fs.readFile;
    pub const readFileOptional = shared.fs.readFileOptional;
    pub const realpath = shared.fs.realpath;
    pub const rename = shared.fs.rename;
    pub const unlinkIfExists = shared.fs.unlinkIfExists;
    pub const writeFileAtomic = shared.fs.writeFileAtomic;

    pub fn readFilePrefix(allocator: std.mem.Allocator, io: std.Io, input: FileSystem.readFilePrefix.Input) !?[]const u8 {
        const Input = @typeInfo(@TypeOf(shared.fs.readFilePrefix)).@"fn".param_types[2].?;

        return shared.fs.readFilePrefix(allocator, io, columns.pointer(Input, input));
    }
    pub fn mkdir(io: std.Io, input: FileSystem.mkdir.Input) !void {
        const Input = @typeInfo(@TypeOf(shared.fs.mkdir)).@"fn".param_types[1].?;

        return shared.fs.mkdir(io, columns.pointer(Input, input));
    }
    pub fn statBytes(allocator: std.mem.Allocator, io: std.Io, input: []const u8) !FileSystem.statBytes.Output {
        const value = try shared.fs.statBytes(allocator, io, input);

        return columns.pointer(FileSystem.statBytes.Output, value);
    }
    pub fn stat(allocator: std.mem.Allocator, io: std.Io, input: FileSystem.stat.Input) !FileSystem.stat.Output {
        const value = try shared.fs.stat(allocator, io, input);

        return columns.pointer(FileSystem.stat.Output, value);
    }
};
