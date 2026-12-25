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
        pub const simd = struct {
            const base = shared.simd;
            const Vec16 = base.Vec(16, u8);
            pub const Vec = base.Vec;
            pub const loadVec16 = base.loadVec16;
            pub const loadVec16Padded = base.loadVec16Padded;
            pub const loadVec32 = base.loadVec32;
            pub const loadVec32Padded = base.loadVec32Padded;
            pub const loadVec64 = base.loadVec64;
            pub const loadVec64Padded = base.loadVec64Padded;
            pub const tableLookup16 = base.tableLookup16;
            pub const tableLookup16Or = base.tableLookup16Or;
            pub const pairAdd16 = base.pairAdd16;
            pub const shufflePrev16 = base.shufflePrev16;
            pub const movemask16 = base.movemask16;
            pub const boolMask16 = base.boolMask16;
            pub const boolMaskBulk64 = base.boolMaskBulk64;
            pub const movemaskBulk64 = base.movemaskBulk64;
            pub const prefixXor64 = base.prefixXor64;
            pub const bytePopCount64 = base.bytePopCount64;
            pub const low8 = base.low8;
            pub const Lanes3 = base.Lanes3;
            pub const Lanes3Low8 = base.Lanes3Low8;
            pub const Lanes4 = base.Lanes4;
            pub const Bytes24 = base.Bytes24;
            pub const loadVec8U16 = base.loadVec8U16;
            pub const loadVec4U32 = base.loadVec4U32;
            pub const loadVec2U64 = base.loadVec2U64;
            pub const loadVec4U64 = base.loadVec4U64;
            pub const popCountU64x4 = base.popCountU64x4;
            pub const signedLteq16 = base.signedLteq16;
            pub const widenU8ToU16Vec16 = base.widenU8ToU16Vec16;
            pub const widenU8ToU16Vec8 = base.widenU8ToU16Vec8;
            pub const widenU8ToU32Vec16 = base.widenU8ToU32Vec16;
            pub const truncateU16ToU8Vec8 = base.truncateU16ToU8Vec8;
            pub const truncateU32ToU8Vec4 = base.truncateU32ToU8Vec4;
            pub const zipLo16 = base.zipLo16;
            pub const zipHi16 = base.zipHi16;
            pub const unzipEven16 = base.unzipEven16;
            pub const unzipOdd16 = base.unzipOdd16;
            pub const tableLookup64Raw = base.tableLookup64Raw;
            pub const tableLookup128Raw = base.tableLookup128Raw;
            pub const tableLookup64 = base.tableLookup64;
            pub const tableLookup128 = base.tableLookup128;
            pub const loadDeinterleave3Raw = base.loadDeinterleave3Raw;
            pub const loadDeinterleave3Low8Raw = base.loadDeinterleave3Low8Raw;
            pub const loadDeinterleave4Raw = base.loadDeinterleave4Raw;
            pub const interleave3Raw = base.interleave3Raw;
            pub const interleave4Raw = base.interleave4Raw;
            pub const interleave3Low8Raw = base.interleave3Low8Raw;
            pub const u64x4ToBytesLe = base.u64x4ToBytesLe;
            pub const widenU16ToU32Vec16 = base.widenU16ToU32Vec16;
            pub const u32ToBytesLe = base.u32ToBytesLe;
            pub const u64ToBytesLe = base.u64ToBytesLe;
            pub const loadVec8 = base.loadVec8;
            pub const loadVec2U64FromBytes = base.loadVec2U64FromBytes;
            pub const hasHardwareClmul = base.hasHardwareClmul;
            pub const hasHardwareCrc32 = base.hasHardwareCrc32;
            pub const clmulLoLo = base.clmulLoLo;
            pub const clmulHiHi = base.clmulHiHi;
            pub const crc32Hw = base.crc32Hw;

            pub inline fn loadDeinterleave3(source: []const u8, offset: u64) Abi.native.@"std:simd".Vec16x3 {
                if (offset > source.len or source.len - offset < 48) {
                    return .{ .a = @splat(0), .b = @splat(0), .c = @splat(0) };
                }

                const v = base.loadDeinterleave3Raw(source[@intCast(offset)..].ptr);

                return .{ .a = v.a, .b = v.b, .c = v.c };
            }
            pub inline fn loadDeinterleave3Low8(source: []const u8, offset: u64) Abi.native.@"std:simd".Vec8x3 {
                if (offset > source.len or source.len - offset < 24) {
                    return .{ .a = @splat(0), .b = @splat(0), .c = @splat(0) };
                }

                const v = base.loadDeinterleave3Low8Raw(source[@intCast(offset)..].ptr);

                return .{ .a = v.a, .b = v.b, .c = v.c };
            }
            pub inline fn loadDeinterleave4(source: []const u8, offset: u64) Abi.native.@"std:simd".Vec16x4 {
                if (offset > source.len or source.len - offset < 64) {
                    return .{ .a = @splat(0), .b = @splat(0), .c = @splat(0), .d = @splat(0) };
                }

                const v = base.loadDeinterleave4Raw(source[@intCast(offset)..].ptr);

                return .{ .a = v.a, .b = v.b, .c = v.c, .d = v.d };
            }
            pub inline fn interleave3(a: Vec16, b: Vec16, c: Vec16) Abi.native.@"std:simd".Vec16x3 {
                const v = base.interleave3Raw(a, b, c);

                return .{ .a = v.a, .b = v.b, .c = v.c };
            }
            pub inline fn interleave4(a: Vec16, b: Vec16, c: Vec16, d: Vec16) Abi.native.@"std:simd".Vec16x4 {
                const v = base.interleave4Raw(a, b, c, d);

                return .{ .a = v.a, .b = v.b, .c = v.c, .d = v.d };
            }
            pub inline fn interleave3Low8(a: Vec(8, u8), b: Vec(8, u8), c: Vec(8, u8)) Abi.native.@"std:simd".Vec24 {
                const v = base.interleave3Low8Raw(a, b, c);

                return .{ .lo = v.lo, .hi = v.hi };
            }
        };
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
