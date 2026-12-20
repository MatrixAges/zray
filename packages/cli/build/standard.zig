const std = @import("std");
const shared = @import("shared_standard");
const columns = @import("zx").columns;
const SysIo = @import("cli_abi").native.@"std:sys/io";
pub const os = shared.os;
pub const simd = shared.simd;

pub const sys = struct {
    pub const http = shared.sys.http;
    pub const crypto = shared.sys.crypto;
    pub const process = shared.sys.process;
    pub const context = shared.sys.context;
    pub const os = shared.sys.os;
    pub const io = struct {
        pub const readFile = shared.sys.io.readFile;
        pub const readFileOptional = shared.sys.io.readFileOptional;
        pub const writeFile = shared.sys.io.writeFile;
        pub const writeFileAtomic = shared.sys.io.writeFileAtomic;
        pub const truncate = shared.sys.io.truncate;
        pub const readRange = shared.sys.io.readRange;
        pub const readdir = shared.sys.io.readdir;
        pub const mkdtemp = shared.sys.io.mkdtemp;
        pub const rmdir = shared.sys.io.rmdir;
        pub const unlink = shared.sys.io.unlink;
        pub const remove = shared.sys.io.remove;
        pub const rename = shared.sys.io.rename;
        pub const copyFile = shared.sys.io.copyFile;
        pub const exists = shared.sys.io.exists;
        pub const realpath = shared.sys.io.realpath;
        pub const readlink = shared.sys.io.readlink;
        pub const monotonicNs = shared.sys.io.monotonicNs;
        pub const nowUnixNs = shared.sys.io.nowUnixNs;
        pub const sleepMs = shared.sys.io.sleepMs;
        pub const readStdin = shared.sys.io.readStdin;
        pub const writeStdout = shared.sys.io.writeStdout;
        pub const writeStderr = shared.sys.io.writeStderr;
        pub const readFilePrefix = shared.sys.io.readFilePrefix;
        pub const chmod = shared.sys.io.chmod;
        pub const mkdir = shared.sys.io.mkdir;

        pub fn readdirMetadata(allocator: std.mem.Allocator, io_ctx: std.Io, input: []const u8) !SysIo.__zx_cap_SysIo__readdirMetadata.Output {
            return columns.view(SysIo.__zx_cap_SysIo__readdirMetadata.Output, try shared.sys.io.readdirMetadata(allocator, io_ctx, input));
        }
        pub fn readdirMetadataBytes(allocator: std.mem.Allocator, io_ctx: std.Io, input: []const u8) !SysIo.__zx_cap_SysIo__readdirMetadataBytes.Output {
            return columns.view(SysIo.__zx_cap_SysIo__readdirMetadataBytes.Output, try shared.sys.io.readdirMetadataBytes(allocator, io_ctx, input));
        }
        pub fn statBytes(allocator: std.mem.Allocator, io_ctx: std.Io, input: []const u8) !SysIo.__zx_cap_SysIo__statBytes.Output {
            const value = try shared.sys.io.statBytes(allocator, io_ctx, input);

            return columns.pointer(SysIo.__zx_cap_SysIo__statBytes.Output, value);
        }
        pub fn lstat(allocator: std.mem.Allocator, io_ctx: std.Io, input: SysIo.__zx_cap_SysIo__lstat.Input) !SysIo.__zx_cap_SysIo__lstat.Output {
            return columns.pointer(SysIo.__zx_cap_SysIo__lstat.Output, try shared.sys.io.lstat(allocator, io_ctx, input));
        }
        pub fn stat(allocator: std.mem.Allocator, io_ctx: std.Io, input: SysIo.__zx_cap_SysIo__stat.Input) !SysIo.__zx_cap_SysIo__stat.Output {
            const value = try shared.sys.io.stat(allocator, io_ctx, input);

            return columns.pointer(SysIo.__zx_cap_SysIo__stat.Output, value);
        }
    };
};
