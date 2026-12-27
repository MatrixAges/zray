const std = @import("std");
const Allocator = std.mem.Allocator;

fn hasIdenticalLayout(comptime Src: type, comptime Dst: type) bool {
    if (Src == Dst) return true;
    if (@sizeOf(Src) != @sizeOf(Dst) or @alignOf(Src) != @alignOf(Dst)) return false;

    const dst = @typeInfo(Dst);

    switch (@typeInfo(Src)) {
        .optional => |src| return dst == .optional and hasIdenticalLayout(src.child, dst.optional.child),
        .pointer => |src| {
            if (dst != .pointer or Src != []const src.child or Dst != []const dst.pointer.child) return false;

            return hasIdenticalLayout(src.child, dst.pointer.child);
        },
        .@"struct" => |src| {
            if (dst != .@"struct" or src.layout != dst.@"struct".layout or
                src.field_names.len != dst.@"struct".field_names.len) return false;

            inline for (src.field_names) |name| {
                if (!@hasField(Dst, name) or @offsetOf(Src, name) != @offsetOf(Dst, name)) return false;
                if (src.layout == .@"packed" and @bitOffsetOf(Src, name) != @bitOffsetOf(Dst, name)) return false;
                if (!hasIdenticalLayout(@FieldType(Src, name), @FieldType(Dst, name))) return false;
            }

            return true;
        },
        .@"enum" => |src| {
            if (dst != .@"enum" or src.tag_type != dst.@"enum".tag_type or
                src.mode != dst.@"enum".mode or src.field_names.len != dst.@"enum".field_names.len) return false;

            inline for (src.field_names) |name| {
                if (!@hasField(Dst, name) or @backingInt(@field(Src, name)) != @backingInt(@field(Dst, name))) return false;
            }

            return true;
        },
        else => return false,
    }
}

fn convertSlice(comptime DstElem: type, src: anytype) []const DstElem {
    const Src = @TypeOf(src);
    const SrcElem = @typeInfo(Src).pointer.child;

    if (Src != []const SrcElem) @compileError("Expected a read-only ABI slice");
    if (DstElem == SrcElem) return src;

    if (comptime !hasIdenticalLayout(SrcElem, DstElem)) {
        @compileError("Incompatible ABI slice elements: " ++ @typeName(SrcElem) ++ " and " ++ @typeName(DstElem));
    }

    return @as([*]const DstElem, @ptrCast(@alignCast(src.ptr)))[0..src.len];
}

fn convertValue(comptime Dst: type, src: anytype) Dst {
    const Src = @TypeOf(src);

    if (Dst == Src) return src;

    switch (@typeInfo(Dst)) {
        .optional => |opt| return if (src) |value| convertValue(opt.child, value) else null,
        .@"enum" => return switch (src) {
            inline else => |tag| @field(Dst, @tagName(tag)),
        },
        .@"struct" => |record| {
            if (record.field_names.len != @typeInfo(Src).@"struct".field_names.len) {
                @compileError("Incompatible ABI record fields");
            }

            var result: Dst = undefined;

            inline for (record.field_names) |name| {
                @field(result, name) = convertValue(@FieldType(Dst, name), @field(src, name));
            }

            return result;
        },
        .pointer => |ptr| {
            if (Dst != []const ptr.child) @compileError("Expected a read-only ABI slice");

            return convertSlice(ptr.child, src);
        },
        else => @compileError("Incompatible ABI types: " ++ @typeName(Src) ++ " and " ++ @typeName(Dst)),
    }
}

fn inputType(comptime function: anytype) type {
    const params = @typeInfo(@TypeOf(function)).@"fn".param_types;

    return params[params.len - 1].?;
}

pub fn Bind(comptime shared: type, comptime Abi: type) type {
    return struct {
        pub const Sha256 = shared.Sha256;
        pub const resolvePathParts = shared.resolvePathParts;
        pub const pathParent = shared.pathParent;
        pub const pathBasename = shared.pathBasename;
        pub const os = shared.os;
        pub const request_context = shared.request_context;
        pub const gateway = shared.gateway;
        pub const simd = shared.bindSimd(Abi);
        pub const sys = struct {
            pub const os = shared.sys.os;
            pub const crypto = struct {
                const host = shared.sys.crypto;
                pub const Blake3FileError = host.Blake3FileError;
                pub const Blake3UpdateFileError = host.Blake3UpdateFileError;
                pub const randomBytes = host.randomBytes;
                pub const blake3 = host.blake3;
                pub const blake3File = host.blake3File;

                fn abi() type {
                    return Abi.native.@"std:sys/crypto";
                }
                pub fn blake3Init(allocator: Allocator, input: []const u8) Allocator.Error!abi().Blake3State {
                    return convertValue(abi().Blake3State, try host.blake3Init(allocator, input));
                }
                pub fn blake3Update(
                    allocator: Allocator,
                    input: abi().blake3Update.Input,
                ) error{ InputTooLong, InvalidState, OutOfMemory }!abi().Blake3State {
                    const value = convertValue(inputType(host.blake3Update), input);

                    return convertValue(abi().Blake3State, try host.blake3Update(allocator, value));
                }
                pub fn blake3UpdateFile(
                    allocator: Allocator,
                    runtime: std.Io,
                    input: abi().__zx_cap_SysCrypto__blake3UpdateFile.Input,
                ) Blake3UpdateFileError!abi().Blake3State {
                    const value = convertValue(inputType(host.blake3UpdateFile), input);

                    return convertValue(abi().Blake3State, try host.blake3UpdateFile(allocator, runtime, value));
                }
                pub fn blake3FinalHex(
                    allocator: Allocator,
                    state: abi().Blake3State,
                ) error{ InvalidState, OutOfMemory }![]const u8 {
                    return host.blake3FinalHex(allocator, convertValue(inputType(host.blake3FinalHex), state));
                }
            };
            pub const context = struct {
                const host = shared.sys.context;
                pub const requestMethod = host.requestMethod;
                pub const requestPath = host.requestPath;
                pub const requestQuery = host.requestQuery;
                pub const requestHeader = host.requestHeader;
                pub const signalIsAborted = host.signalIsAborted;
                pub const signalCheck = host.signalCheck;
                pub const deadlineRemainingMs = host.deadlineRemainingMs;
                pub const deadlineIsExpired = host.deadlineIsExpired;
                pub const deadlineNs = host.deadlineNs;
                pub const deadlineCheck = host.deadlineCheck;

                fn abi() type {
                    return Abi.native.@"std:sys/context";
                }
                pub fn requestHeaders(allocator: Allocator, runtime: std.Io) Allocator.Error![]const abi().Header {
                    return convertSlice(abi().Header, try host.requestHeaders(allocator, runtime));
                }
            };
            pub const io = struct {
                const host = shared.sys.io;
                pub const readFile = host.readFile;
                pub const readFileBytes = host.readFileBytes;
                pub const mapFile = host.mapFile;
                pub const mapFileBytes = host.mapFileBytes;
                pub const mapFileWith = host.mapFileWith;
                pub const mapFileBytesWith = host.mapFileBytesWith;
                pub const readFilePrefix = host.readFilePrefix;
                pub const readFileOptional = host.readFileOptional;
                pub const writeFile = host.writeFile;
                pub const writeFileBytes = host.writeFileBytes;
                pub const writeFileAtomic = host.writeFileAtomic;
                pub const truncate = host.truncate;
                pub const readRange = host.readRange;
                pub const chmod = host.chmod;
                pub const mkdir = host.mkdir;
                pub const readdir = host.readdir;
                pub const mkdtemp = host.mkdtemp;
                pub const rmdir = host.rmdir;
                pub const unlink = host.unlink;
                pub const unlinkBytes = host.unlinkBytes;
                pub const remove = host.remove;
                pub const exists = host.exists;
                pub const rename = host.rename;
                pub const renameBytes = host.renameBytes;
                pub const copyFile = host.copyFile;
                pub const realpath = host.realpath;
                pub const readlink = host.readlink;
                pub const readStdin = host.readStdin;
                pub const writeStdout = host.writeStdout;
                pub const writeStderr = host.writeStderr;
                pub const monotonicNs = host.monotonicNs;
                pub const nowUnixNs = host.nowUnixNs;
                pub const sleepMs = host.sleepMs;

                fn abi() type {
                    return Abi.native.@"std:sys/io";
                }
                pub fn readdirMetadata(allocator: Allocator, runtime: std.Io, input: []const u8) ![]const abi().DirectoryEntry {
                    return convertSlice(abi().DirectoryEntry, try host.readdirMetadata(allocator, runtime, input));
                }
                pub fn readdirMetadataBytes(allocator: Allocator, runtime: std.Io, input: []const u8) ![]const abi().DirectoryEntry {
                    return convertSlice(abi().DirectoryEntry, try host.readdirMetadataBytes(allocator, runtime, input));
                }
                pub fn stat(allocator: Allocator, runtime: std.Io, input: []const u8) !abi().Stat {
                    return convertValue(abi().Stat, try host.stat(allocator, runtime, input));
                }
                pub fn statBytes(allocator: Allocator, runtime: std.Io, input: []const u8) !abi().Stat {
                    return convertValue(abi().Stat, try host.statBytes(allocator, runtime, input));
                }
                pub fn lstat(allocator: Allocator, runtime: std.Io, input: []const u8) !abi().Stat {
                    return convertValue(abi().Stat, try host.lstat(allocator, runtime, input));
                }
            };
            pub const process = struct {
                const host = shared.sys.process;
                pub const BatchError = host.BatchError;
                pub const ArgvError = host.ArgvError;
                pub const GetEnvError = host.GetEnvError;
                pub const CwdError = host.CwdError;
                pub const ExecStatusError = host.ExecStatusError;
                pub const ExecStdoutError = host.ExecStdoutError;
                pub const argv = host.argv;
                pub const argvBytes = host.argvBytes;
                pub const getEnv = host.getEnv;
                pub const cwd = host.cwd;
                pub const cpuCount = host.cpuCount;
                pub const execStatus = host.execStatus;
                pub const execStdout = host.execStdout;

                fn abi() type {
                    return Abi.native.@"std:sys/process";
                }
                pub fn spawnSync(allocator: Allocator, runtime: std.Io, input: abi().Options) !abi().Result {
                    const value = convertValue(inputType(host.spawnSync), input);

                    return convertValue(abi().Result, try host.spawnSync(allocator, runtime, value));
                }
                pub fn spawnSyncWithInput(allocator: Allocator, runtime: std.Io, input: abi().InputOptions) !abi().Result {
                    const value = convertValue(inputType(host.spawnSyncWithInput), input);

                    return convertValue(abi().Result, try host.spawnSyncWithInput(allocator, runtime, value));
                }
                pub fn spawnSyncBytes(allocator: Allocator, runtime: std.Io, input: abi().ByteArguments) !abi().Result {
                    const value = convertValue(inputType(host.spawnSyncBytes), input);

                    return convertValue(abi().Result, try host.spawnSyncBytes(allocator, runtime, value));
                }
                pub fn spawnBatchSync(
                    allocator: Allocator,
                    runtime: std.Io,
                    commands: []const []const []const u8,
                ) BatchError![]const ?abi().BatchFailure {
                    return convertSlice(?abi().BatchFailure, try host.spawnBatchSync(allocator, runtime, commands));
                }
            };
            pub const http = struct {
                const host = shared.sys.http;
                pub const transport = host.transport;
                pub const RequestError = host.RequestError;
                pub const FetchError = host.FetchError;
                pub const StatusError = host.StatusError;
                pub const sleepTimeout = host.sleepTimeout;
                pub const fetch = host.fetch;
                pub const fetchStatus = host.fetchStatus;

                fn abi() type {
                    return Abi.native.@"std:sys/http";
                }
                pub fn request(allocator: Allocator, runtime: std.Io, input: abi().RequestOptions) RequestError!abi().Response {
                    const value = convertValue(inputType(host.request), input);

                    return convertValue(abi().Response, try host.request(allocator, runtime, value));
                }
            };
        };
    };
}
