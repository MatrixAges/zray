const std = @import("std");
const shared = @import("shared_standard");
const columns = @import("zx").columns;
const SysIo = @import("cli_abi").native.@"std:sys/io";
const SysProcess = @import("cli_abi").native.@"std:sys/process";
pub const os = shared.os;
pub const simd = shared.simd;

pub const sys = struct {
    pub const http = shared.sys.http;
    pub const crypto = shared.sys.crypto;
    pub const context = shared.sys.context;
    pub const os = shared.sys.os;
    pub const process = struct {
        pub const BatchError = shared.sys.process.BatchError;
        pub const ArgvError = shared.sys.process.ArgvError;
        pub const GetEnvError = shared.sys.process.GetEnvError;
        pub const CwdError = shared.sys.process.CwdError;
        pub const ExecStatusError = shared.sys.process.ExecStatusError;
        pub const ExecStdoutError = shared.sys.process.ExecStdoutError;
        pub const argv = shared.sys.process.argv;
        pub const argvBytes = shared.sys.process.argvBytes;
        pub const getEnv = shared.sys.process.getEnv;
        pub const cwd = shared.sys.process.cwd;
        pub const cpuCount = shared.sys.process.cpuCount;
        pub const execStatus = shared.sys.process.execStatus;
        pub const execStdout = shared.sys.process.execStdout;

        pub fn spawnSync(allocator: std.mem.Allocator, io_ctx: std.Io, input: SysProcess.Options) !SysProcess.Result {
            const Shared = @typeInfo(@TypeOf(shared.sys.process.spawnSync)).@"fn".param_types[2].?;

            return columns.view(SysProcess.Result, try shared.sys.process.spawnSync(allocator, io_ctx, columns.view(Shared, input)));
        }
        pub fn spawnSyncWithInput(allocator: std.mem.Allocator, io_ctx: std.Io, input: SysProcess.InputOptions) !SysProcess.Result {
            const Shared = @typeInfo(@TypeOf(shared.sys.process.spawnSyncWithInput)).@"fn".param_types[2].?;

            return columns.view(SysProcess.Result, try shared.sys.process.spawnSyncWithInput(allocator, io_ctx, columns.view(Shared, input)));
        }
        pub fn spawnSyncBytes(allocator: std.mem.Allocator, io_ctx: std.Io, input: SysProcess.ByteArguments) !SysProcess.Result {
            const Shared = @typeInfo(@TypeOf(shared.sys.process.spawnSyncBytes)).@"fn".param_types[2].?;

            return columns.view(SysProcess.Result, try shared.sys.process.spawnSyncBytes(allocator, io_ctx, columns.view(Shared, input)));
        }
        pub fn spawnBatchSync(allocator: std.mem.Allocator, io_ctx: std.Io, commands: []const []const []const u8) ![]const ?SysProcess.BatchFailure {
            return columns.view([]const ?SysProcess.BatchFailure, try shared.sys.process.spawnBatchSync(allocator, io_ctx, commands));
        }
    };
    pub const io = struct {
        pub const readFile = shared.sys.io.readFile;
        pub const mapFile = shared.sys.io.mapFile;
        pub const mapFileBytes = shared.sys.io.mapFileBytes;
        pub const mapFileWith = shared.sys.io.mapFileWith;
        pub const mapFileBytesWith = shared.sys.io.mapFileBytesWith;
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
