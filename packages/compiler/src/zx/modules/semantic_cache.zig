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
pub const maximum_file_size: usize = @import("generated_bootstrap_constants").@"zx.constants".semantic_cache_maximum_file_size;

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
    const entry = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticFileKey", "semantic_file_key");
    const input: std.meta.Child(entry.Input) = .{ .directory = directory, .native = native, .key = key };

    const path = zx.columns.invoke(entry.executeIn, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    return @constCast(path);
}

pub fn ContextView(comptime Input: type) type {
    return struct {
        const OriginRows = std.meta.Child(@FieldType(Input, "origins"));
        const StoreRows = std.meta.Child(@FieldType(Input, "stores"));
        const fields = .{ .handle = "handle", .path = "path", .type_name = "type_name", .type_id = "type_id", .readable = "readable", .writable = "writable" };

        input: Input,
        types: std.meta.Child(@FieldType(Input, "types")),
        modules: std.meta.Child(@FieldType(Input, "native_modules")),
        bindings: std.meta.Child(@FieldType(OriginRows, "bindings")),
        origins: OriginRows,
        store_fields: zx.memory.ReadFields(fields),
        stores: StoreRows,
        pub fn bind(self: *@This(), context: Context) void {
            self.types = zx.ir.TypeTable.borrow(@TypeOf(self.types), context.types);
            self.modules = zx.columns.columns(@TypeOf(self.modules), context.native_modules);
            self.bindings = @TypeOf(context.nominal_types).borrow(@TypeOf(self.bindings), context.nominal_types);
            self.origins = .{ .bindings = &self.bindings, .names = context.nominal_types.names };
            self.store_fields = zx.memory.borrowReadFields(fields, context.stores);
            self.stores = self.store_fields.bind(StoreRows);
            self.input = .{ .types = &self.types, .origins = &self.origins, .native_modules = &self.modules, .stores = &self.stores };
        }
    };
}

pub fn contextDigest(allocator: std.mem.Allocator, context: Context) std.mem.Allocator.Error![32]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const entry = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticContextEncode", "semantic_context_encode");
    var view: ContextView(std.meta.Child(entry.Input)) = undefined;

    view.bind(context);

    const encoded = entry.executeIn(arena.allocator(), &view.input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    std.debug.assert(encoded.len == 32);

    return encoded[0..32].*;
}

pub const Publication = struct {
    pub const Digests = struct {
        root: [32]u8 = undefined,
        dependency: [32]u8 = undefined,
        dependency_ready: bool = false,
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

    var scratch = std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

    defer scratch.deinit();

    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheDiscovery", "semantic_cache_discovery");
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

    const keys = try rule.executeIn(scratch.allocator(), &request);

    for (keys) |key| try callback.loadNative(key);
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
