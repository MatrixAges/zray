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

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn filePath(allocator: std.mem.Allocator, directory: []const u8, key: []const u8, native: bool) std.mem.Allocator.Error![]u8 {
    const entry = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticFileKey", "semantic_file_key");
    const input: entry.ValueInput = .{ .directory = directory, .native = native, .key = key };

    const path = zx.columns.invoke(entry.executeCanonical, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    return @constCast(path);
}

pub fn ContextView(comptime Input: type) type {
    return struct {
        const OriginRows = zx.facade.DerefOne(@FieldType(Input, "origins"));
        const StoreRows = zx.facade.DerefOne(@FieldType(Input, "stores"));
        const fields = .{ .handle = "handle", .path = "path", .type_name = "type_name", .type_id = "type_id", .readable = "readable", .writable = "writable" };

        input: Input,
        types: zx.facade.DerefOne(@FieldType(Input, "types")),
        modules: zx.facade.DerefOne(@FieldType(Input, "native_modules")),
        bindings: zx.facade.DerefOne(@FieldType(OriginRows, "bindings")),
        origins: OriginRows,
        store_fields: zx.memory.ReadFields(fields),
        stores: StoreRows,
        pub fn bind(self: *@This(), context: Context) void {
            self.types = zx.ir.TypeTable.borrow(@TypeOf(self.types), context.types);
            self.modules = zx.columns.columns(@TypeOf(self.modules), context.native_modules);
            self.bindings = @TypeOf(context.nominal_types).borrow(@TypeOf(self.bindings), context.nominal_types);
            self.origins = .{ .bindings = ptrOrVal(@FieldType(OriginRows, "bindings"), &self.bindings), .names = context.nominal_types.names };
            self.store_fields = zx.memory.borrowReadFields(fields, context.stores);
            self.stores = self.store_fields.bind(StoreRows);

            self.input = .{
                .types = ptrOrVal(@FieldType(Input, "types"), &self.types),
                .origins = ptrOrVal(@FieldType(Input, "origins"), &self.origins),
                .native_modules = ptrOrVal(@FieldType(Input, "native_modules"), &self.modules),
                .stores = ptrOrVal(@FieldType(Input, "stores"), &self.stores),
            };
        }
    };
}

pub fn contextDigest(allocator: std.mem.Allocator, context: Context) std.mem.Allocator.Error![32]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const entry = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticContextEncode", "semantic_context_encode");
    var view: ContextView(entry.ValueInput) = undefined;

    view.bind(context);

    const encoded = entry.executeCanonical(arena.allocator(), view.input) catch |err| switch (err) {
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
    const Input = rule.ValueInput;
    const Paths = zx.facade.DerefOne(@FieldType(Input, "paths"));
    const Registry = zx.facade.DerefOne(@FieldType(Input, "standard"));
    const Scope = zx.facade.DerefOne(@FieldType(Input, "scope"));
    const Indexed = zx.facade.DerefOne(@typeInfo(@FieldType(Paths, "indexed")).optional.child);

    const native = if (comptime indexed_header) undefined else if (comptime native_header) zx.memory.borrowTextColumn("path", header.program.imports) else blk: {
        const spellings = try scratch.allocator().alloc([]const u8, total);

        for (spellings, 0..) |*spelling, index| spelling.* = header.importAt(index).path;

        break :blk zx.memory.borrowTextSlice(spellings);
    };

    const indexed: Indexed = if (indexed_header) .{ .source = header.source, .imports = zx.columns.slice(@FieldType(Indexed, "imports"), header.storage.imports) } else undefined;
    const standard = zx.memory.borrowReadFields(.{ .names = "specifier", .specifiers = "specifier", .identities = "identity" }, @as([]const interface.Native, if (indexed_header or native_header) &interface.standard else &.{}));
    const fallback = zx.memory.borrowReadFields(.{ .names = "specifier", .specifiers = "specifier", .identities = "identity" }, project.native_interfaces);
    const internal = zx.memory.borrowReadFields(.{ .names = "module", .specifiers = "specifier", .identities = "identity" }, project.internal_modules);
    const roots = zx.memory.borrowReadFields(.{ .items = "root" }, project.package_scopes);
    const interfaces = zx.memory.borrowListFields(&.{"native_interfaces"}, .{ .specifiers = "specifier", .identities = "identity" }, project.package_scopes);

    var package_roots: zx.facade.DerefOne(@FieldType(Scope, "roots")) = .{ .items = undefined, .length = roots.count };

    roots.fill(&package_roots);

    const paths_view: Paths = .{
        .indexed = if (indexed_header) ptrOrVal(@typeInfo(@FieldType(Paths, "indexed")).optional.child, &indexed) else null,
        .native = if (indexed_header) null else zx.columns.pointer(@typeInfo(@FieldType(Paths, "native")).optional.child, &native),
    };

    const standard_view = discoveryRegistry(Registry, &standard);
    const interfaces_view = interfaces.bind(zx.facade.DerefOne(@FieldType(Scope, "interfaces")));

    const scope_view: Scope = .{
        .roots = ptrOrVal(@FieldType(Scope, "roots"), &package_roots),
        .path = path,
        .windows = @import("builtin").os.tag == .windows,
        .interfaces = ptrOrVal(@FieldType(Scope, "interfaces"), &interfaces_view),
    };

    const fallback_view = discoveryRegistry(Registry, &fallback);
    const internal_view = discoveryRegistry(Registry, &internal);

    const keys = try rule.executeCanonical(scratch.allocator(), .{
        .paths = ptrOrVal(@FieldType(Input, "paths"), &paths_view),
        .count = total,
        .standard = ptrOrVal(@FieldType(Input, "standard"), &standard_view),
        .scope = ptrOrVal(@FieldType(Input, "scope"), &scope_view),
        .fallback = ptrOrVal(@FieldType(Input, "fallback"), &fallback_view),
        .internal = ptrOrVal(@FieldType(Input, "internal"), &internal_view),
    });

    for (keys) |key| try callback.loadNative(key);
}

inline fn discoveryRegistry(comptime Registry: type, views: anytype) Registry {
    var result: Registry = undefined;

    views.fill(&result);

    result.length = views.count;

    return result;
}
