const std = @import("std");
const zx = @import("zx");
const Context = @import("../analysis/analyze.zig").Context;
const Artifact = @import("artifact.zig");
const ParseCache = @import("parse_cache.zig");
const Self = @This();
pub const entry_store = @import("semantic_cache/entries.zig");
const NativeCache = @import("semantic_cache/native.zig");
pub const codec = @import("semantic_cache/codec.zig");
pub const prefetch = @import("semantic_cache/discovery/host.zig").prefetch;
pub const maximum_file_size: usize = @import("generated_semantic_cache_constants").@"zx.constants".maximum_file_size;

allocator: std.mem.Allocator,
parse_cache: ParseCache,
entries: entry_store.Map = .empty,
native: NativeCache,
analyzed: usize = 0,
reused: usize = 0,
uncacheable: usize = 0,
pub fn init(allocator: std.mem.Allocator) Self {
    return .{ .allocator = allocator, .parse_cache = .{ .allocator = allocator }, .native = .{ .allocator = allocator } };
}

pub fn deinit(self: *Self) void {
    entry_store.deinit(self.allocator, &self.entries);
    self.native.deinit();
    self.parse_cache.deinit();

    self.* = undefined;
}

pub fn get(self: *const Self, path: []const u8, source_digest: [32]u8, context_digest: [32]u8) ?*const Artifact.Module {
    return entry_store.get(&self.entries, path, source_digest, context_digest);
}

pub fn put(self: *Self, result: Artifact.Result, context_digest: [32]u8) std.mem.Allocator.Error!void {
    return entry_store.put(self.allocator, &self.entries, result, context_digest);
}

pub fn filePath(allocator: std.mem.Allocator, directory: []const u8, key: []const u8, native: bool) std.mem.Allocator.Error![]u8 {
    if (comptime !@import("parser_options").generated_parser) {
        var hash: [32]u8 = undefined;

        zx.Sha256.hash(key, &hash, .{});

        const digest = std.fmt.bytesToHex(hash, .lower);

        return std.fmt.allocPrint(allocator, "{s}/{s}{s}.cache", .{ directory, if (native) "native/" else "", &digest });
    }

    const entry = @import("generated_semantic_file_key");
    var scratch_memory: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&scratch_memory);

    const parts = entry.executeIn(scratch.allocator(), &.{ .directory = directory, .native = native, .key = key }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return std.mem.concat(allocator, u8, parts);
}

pub fn contextDigest(allocator: std.mem.Allocator, context: Context) std.mem.Allocator.Error![32]u8 {
    if (comptime !@import("parser_options").generated_parser) {
        const encoded = try std.json.Stringify.valueAlloc(allocator, context, .{});

        defer allocator.free(encoded);

        var result: [32]u8 = undefined;

        zx.Sha256.hash(encoded, &result, .{});

        return result;
    }

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const entry = @import("generated_semantic_context_encode");
    const Input = std.meta.Child(entry.Input);
    const Origins = std.meta.Child(@FieldType(Input, "origins"));
    const Bindings = std.meta.Child(@FieldType(Origins, "bindings"));
    const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), context.types);
    const modules = zx.columns.columns(std.meta.Child(@FieldType(Input, "native_modules")), context.native_modules);
    const bindings = @TypeOf(context.nominal_types).borrow(Bindings, context.nominal_types);
    const origins: Origins = .{ .bindings = &bindings, .names = context.nominal_types.names };
    const stores = context.stores;
    const columns = zx.memory;

    const input: Input = .{
        .types = &types,
        .origins = &origins,
        .native_modules = &modules,
        .stores = &.{
            .handle = @ptrCast(&columns.borrowTextColumn("handle", stores)),
            .path = @ptrCast(&columns.borrowTextColumn("path", stores)),
            .type_name = @ptrCast(&columns.borrowReadColumn(?[]const u8, "type_name", stores)),
            .type_id = @ptrCast(&columns.borrowOptionalU32Column("type_id", stores)),
            .readable = @ptrCast(&columns.borrowReadColumn(bool, "readable", stores)),
            .writable = @ptrCast(&columns.borrowReadColumn(bool, "writable", stores)),
            .count = stores.len,
        },
    };

    const encoded = entry.executeIn(arena.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    std.debug.assert(encoded.len == 32);

    return encoded[0..32].*;
}

pub const Publication = struct {
    const Analysis = @import("../analysis/analyze.zig");
    const extract = Artifact.extractValidated;

    pub const Digests = struct {
        root: [32]u8 = undefined,
        dependency: [32]u8 = undefined,
        dependency_ready: bool = false,
        pub fn compute(self: *Digests, allocator: std.mem.Allocator, root: ?Analysis.Context) std.mem.Allocator.Error!*const [32]u8 {
            if (root) |context| {
                self.root = try contextDigest(allocator, context);

                return &self.root;
            }

            self.dependency = try contextDigest(allocator, .{});
            self.dependency_ready = true;

            return &self.dependency;
        }
    };
    pub const Status = enum { Stored, MissingOrigin, Invalid };

    pub const invalid: zx.Diagnostic = .{
        .code = .contract,
        .span = .{ .start = 0, .end = 0 },
        .message = "module artifact extraction requires valid project IR and module metadata",
    };

    pub fn storeSeed(cache: *Self, scratch: *zx.Arena, result: *const Analysis.Result, index: usize, root: bool, context: *const Digests) std.mem.Allocator.Error!Status {
        defer scratch.reset(std.math.maxInt(usize));

        var artifact = extract(cache.allocator, scratch.allocator(), result, result.modules[index]) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.MissingNominalOrigin => .MissingOrigin,
            error.InvalidAnalysis, error.InvalidModule, error.InvalidIr => .Invalid,
        };

        errdefer artifact.deinit();

        const digest = if (root) &context.root else &context.dependency;

        try cache.put(artifact, digest.*);

        return .Stored;
    }
};
