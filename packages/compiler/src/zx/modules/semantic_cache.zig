const std = @import("std");
const zx = @import("zx");
const Context = @import("../analysis/analyze.zig").Context;
const Artifact = @import("artifact.zig");
const ParseCache = @import("parse_cache.zig");
const generated = @import("parser_options").generated_parser;
const interface = @import("interface.zig");
const scopes = @import("package_scope.zig");
const Options = @import("project.zig").Options;
const registry = @import("project/target/registry.zig");
const specifier = @import("project/target/host.zig").Specifier;
const batch_size = scopes.lookup_batch_size;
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

pub fn prefetch(header: anytype, path: []const u8, project: *const Options, callback: anytype) !void {
    comptime std.debug.assert(batch_size <= @bitSizeOf(u64));

    const Header = @TypeOf(header);
    const indexed_header = @hasField(Header, "storage");

    if (comptime !generated or (!indexed_header and Header != zx.syntax.header.Native)) {
        return discoverySeed(header, path, project, callback);
    }

    const total = header.importCount();

    if (total == 0) return;

    const rule = @import("generated_semantic_cache_discovery");
    const Input = std.meta.Child(rule.Input);
    const Paths = std.meta.Child(@FieldType(Input, "paths"));
    const Registry = std.meta.Child(@FieldType(Input, "standard"));
    const Indexed = std.meta.Child(@typeInfo(@FieldType(Paths, "indexed")).optional.child);
    const native = if (!indexed_header) zx.memory.borrowTextColumn("path", header.program.imports) else undefined;
    const indexed: Indexed = if (indexed_header) .{ .source = header.source, .imports = zx.columns.slice(@FieldType(Indexed, "imports"), header.storage.imports) } else undefined;
    const paths: Paths = .{ .indexed = if (indexed_header) &indexed else null, .native = if (indexed_header) null else @ptrCast(&native) };
    const standard = discoveryColumns("specifier", &interface.standard);
    const internal = discoveryColumns("module", project.internal_modules);

    var request: Input = .{
        .paths = &paths,
        .first = 0,
        .count = total,
        .eligible = null,
        .standard = &discoveryRegistry(Registry, &standard),
        .scoped = null,
        .internal = &discoveryRegistry(Registry, &internal),
    };

    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const Host = struct {
        loader: @TypeOf(callback),
        pub fn commit(self: *@This(), pending: anytype) !void {
            const next = pending.store_0 orelse return;

            for (next.keys) |key| try self.loader.loadNative(key);
        }
    };

    var effects: Host = .{ .loader = callback };
    const plan = try rule.executeIn(scratch.allocator(), &request, &effects);

    if (plan.needs_scope) |mask| {
        const interfaces = scopes.nativeInterfaces(project.package_scopes, path, project.native_interfaces);
        const scoped = discoveryColumns("specifier", interfaces);
        const view = discoveryRegistry(Registry, &scoped);

        request.scoped = &view;
        request.first = plan.first;
        request.eligible = mask;
        _ = scratch.reset(.retain_capacity);
        _ = try rule.executeIn(scratch.allocator(), &request, &effects);
    }
}

fn discoverySeed(header: anytype, path: []const u8, project: *const Options, callback: anytype) !void {
    var paths: [batch_size][]const u8 = undefined;
    var offset: usize = 0;
    var scoped: ?[]const interface.Native = null;
    const count = header.importCount();

    while (offset < count) {
        const size = @min(paths.len, count - offset);
        const batch = paths[0..size];

        for (batch, offset..) |*specifier_path, index| specifier_path.* = header.importAt(index).path;

        const mask = discoveryEligible(batch);

        if (mask != 0 and scoped == null) scoped = scopes.nativeInterfaces(project.package_scopes, path, project.native_interfaces);

        var remaining = mask;

        while (remaining != 0) {
            const index = @ctz(remaining);

            remaining &= remaining - 1;

            switch (registry.native(scoped.?, batch[index], false)) {
                .found => |entry| try callback.loadNative(entry.key()),
                .missing => {},
                .duplicate => unreachable,
            }
        }

        if (project.internal_modules.len != 0) {
            for (batch) |name| {
                if (project.internalModule(name)) |entry| try callback.loadNative(entry.key());
            }
        }

        offset += size;
    }
}

fn discoveryEligible(paths: []const []const u8) u64 {
    var mask: u64 = 0;

    for (paths, 0..) |path, index| {
        const kind = specifier.classify(path) catch continue;

        if (kind != .file and kind != .package) mask |= @as(u64, 1) << @intCast(index);
    }

    return mask;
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
