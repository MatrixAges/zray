const std = @import("std");
const zx = @import("zx");
const Context = @import("../analysis/analyze.zig").Context;
const Artifact = @import("artifact.zig");
const ParseCache = @import("parse_cache.zig");
const interface = @import("interface.zig");
const Options = @import("project.zig").Options;
const Self = @This();
pub const entry_store = @import("semantic_cache/entries.zig");
const NativeCache = @import("semantic_cache/native.zig");
pub const codec = @import("semantic_cache/codec.zig");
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

    pub const invalid: zx.Diagnostic = .{
        .code = .contract,
        .span = .{ .start = 0, .end = 0 },
        .message = "module artifact extraction requires valid project IR and module metadata",
    };
};

pub fn prefetch(header: anytype, path: []const u8, project: *const Options, callback: anytype) !void {
    const Header = @TypeOf(header);
    const indexed_header = @hasField(Header, "storage");
    const native_header = Header == zx.syntax.header.Native;
    const total = header.importCount();

    if (total == 0) return;

    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const rule = @import("generated_semantic_cache_discovery");
    const Input = std.meta.Child(rule.Input);
    const Paths = std.meta.Child(@FieldType(Input, "paths"));
    const Registry = std.meta.Child(@FieldType(Input, "standard"));
    const Scope = std.meta.Child(@FieldType(Input, "scope"));
    const Indexed = std.meta.Child(@typeInfo(@FieldType(Paths, "indexed")).optional.child);

    const native = if (comptime indexed_header) undefined else if (comptime native_header) zx.memory.borrowTextColumn("path", header.program.imports) else borrowedPaths: {
        const spellings = try scratch.allocator().alloc([]const u8, total);

        for (spellings, 0..) |*spelling, index| spelling.* = header.importAt(index).path;

        break :borrowedPaths zx.memory.borrowTextSlice(spellings);
    };

    const indexed: Indexed = if (indexed_header) .{ .source = header.source, .imports = zx.columns.slice(@FieldType(Indexed, "imports"), header.storage.imports) } else undefined;
    const paths: Paths = .{ .indexed = if (indexed_header) &indexed else null, .native = if (indexed_header) null else @ptrCast(&native) };
    const standard = discoveryColumns("specifier", if (indexed_header or native_header) &interface.standard else &.{});
    const fallback = discoveryColumns("specifier", project.native_interfaces);
    const internal = discoveryColumns("module", project.internal_modules);
    const roots = zx.memory.borrowReadFields(.{ .items = "root" }, project.package_scopes);
    const interfaces = zx.memory.borrowListFields(&.{"native_interfaces"}, .{ .specifiers = "specifier", .identities = "identity" }, project.package_scopes);

    var package_roots: std.meta.Child(@FieldType(Scope, "roots")) = .{ .items = undefined, .length = roots.count };

    roots.fill(&package_roots);

    const request: Input = .{
        .paths = &paths,
        .count = total,
        .standard = &discoveryRegistry(Registry, &standard),
        .scope = &.{
            .roots = &package_roots,
            .path = path,
            .windows = @import("builtin").os.tag == .windows,
            .interfaces = &interfaces.bind(std.meta.Child(@FieldType(Scope, "interfaces"))),
        },
        .fallback = &discoveryRegistry(Registry, &fallback),
        .internal = &discoveryRegistry(Registry, &internal),
    };

    const Host = struct {
        loader: @TypeOf(callback),
        pub fn commit(self: *@This(), pending: anytype) !void {
            const next = pending.store_0 orelse return;

            for (next.keys) |key| try self.loader.loadNative(key);
        }
    };

    var effects: Host = .{ .loader = callback };

    try rule.executeIn(scratch.allocator(), &request, &effects);
}

const DiscoveryFields = struct {
    names: []const u8,
    specifiers: []const u8 = "specifier",
    identities: []const u8 = "identity",
};

inline fn discoveryColumns(comptime field: []const u8, rows: []const interface.Native) zx.memory.ReadFields(DiscoveryFields{ .names = field }) {
    return zx.memory.borrowReadFields(DiscoveryFields{ .names = field }, rows);
}

inline fn discoveryRegistry(comptime Registry: type, views: anytype) Registry {
    var result: Registry = undefined;

    views.fill(&result);

    result.length = views.count;

    return result;
}
