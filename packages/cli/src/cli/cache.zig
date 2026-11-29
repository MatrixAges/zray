const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const SemanticCache = compiler.project.SemanticCache;
const identity = @import("cache_identity").digest;
const Self = @This();
const Compilation = @import("compilation/state.zig").State;
const Kind = enum { source, native };
const Allocator = std.mem.Allocator;
const layouts = @import("cli_abi").layouts.@"zig:compilation_host";

io: std.Io,
allocator: std.mem.Allocator,
directory: []const u8,
buffer: std.Io.Writer.Allocating,
loaded: usize = 0,
discarded: usize = 0,
written: usize = 0,
native_loaded: usize = 0,
native_written: usize = 0,
pub fn init(io: std.Io, allocator: std.mem.Allocator, backing: std.mem.Allocator, root: []const u8) !Self {
    const directory = try std.fs.path.join(allocator, &.{ root, ".zxc", "cache", "semantic", &std.fmt.bytesToHex(identity(), .lower) });

    return .{ .io = io, .allocator = allocator, .directory = directory, .buffer = .init(backing) };
}

pub fn deinit(self: *Self) void {
    self.buffer.deinit();
    self.allocator.free(self.directory);

    self.* = undefined;
}

pub fn loadDiskSemanticSource(allocator: Allocator, handle: *const anyopaque, index: u64) Allocator.Error!*const layouts.SemanticCacheRead {
    const self = Compilation.get(handle);
    const disk = &self.storage.?;
    const cache = &self.semantic.?;
    const project = self.loaded.project;
    const source = &self.sources[@intCast(index)];
    const path = try std.fs.path.resolve(disk.allocator, &.{ project.root_dir, source.path });

    defer disk.allocator.free(path);

    const result = try allocator.create(layouts.SemanticCacheRead);
    result.* = .{ .native_keys = &.{}, .error_name = null };

    const loaded = disk.loadEntry(cache.allocator, &cache.entries, path, .source) catch |err| {
        result.error_name = try ioError(err);

        return result;
    };

    if (loaded) disk.loaded += 1;

    const parsed = cache.parse_cache.getModule(source.source, path) catch |err| {
        result.error_name = try ioError(err);

        return result;
    };

    if (parsed.diagnostic() != null) return result;

    var keys: std.ArrayList([]const u8) = .empty;
    const imports: ImportKeys = .{ .allocator = allocator, .keys = &keys };

    const collected = switch (parsed.*) {
        .native => |value| SemanticCache.prefetch(zx.syntax.header.Native{ .program = value.value.parsed.ast }, path, &project, imports),
        .indexed => |*value| if (compiler.project.ParseCache.indexed_enabled) SemanticCache.prefetch(value.header(), path, &project, imports) else unreachable,
    };

    collected catch |err| {
        result.error_name = try ioError(err);

        return result;
    };

    result.native_keys = keys.items;

    return result;
}

const ImportKeys = struct {
    allocator: Allocator,
    keys: *std.ArrayList([]const u8),
    pub fn loadNative(self: @This(), key: []const u8) Allocator.Error!void {
        try self.keys.append(self.allocator, try self.allocator.dupe(u8, key));
    }
};

pub fn loadDiskSemanticNative(handle: *const anyopaque, key: []const u8) Allocator.Error!?[]const u8 {
    const self = Compilation.get(handle);
    const disk = &self.storage.?;
    const cache = &self.semantic.?;
    const loaded = disk.loadEntry(cache.allocator, &cache.native.items, key, .native) catch |err| return try ioError(err);

    if (loaded) disk.native_loaded += 1;

    return null;
}

fn ioError(err: anyerror) Allocator.Error![]const u8 {
    if (err == error.OutOfMemory) return error.OutOfMemory;

    return @errorName(err);
}

fn loadEntry(self: *Self, allocator: std.mem.Allocator, entries: *SemanticCache.entry_store.Map, key: []const u8, kind: Kind) !bool {
    const location = try self.filePath(key, kind);

    defer self.allocator.free(location);

    const bytes = self.read(location) catch |err| switch (err) {
        error.FileNotFound => return false,
        error.StreamTooLong => {
            self.discarded += 1;

            return false;
        },
        else => return err,
    };

    SemanticCache.entry_store.load(allocator, entries, bytes, identity(), key) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        self.discarded += 1;

        return false;
    };

    return true;
}

pub fn dirtyDiskSemanticEntries(allocator: Allocator, handle: *const anyopaque) Allocator.Error!*const layouts.SemanticCacheDirty {
    const cache = &Compilation.get(handle).semantic.?;
    const flags = try allocator.create(layouts.SemanticCacheDirty);
    const source_values = cache.entries.values.items;
    const native_values = cache.native.items.values.items;
    const source_dirty = try allocator.alloc(bool, source_values.len);
    const native_dirty = try allocator.alloc(bool, native_values.len);

    for (source_values, source_dirty) |entry, *dirty| dirty.* = entry.dirty;
    for (native_values, native_dirty) |entry, *dirty| dirty.* = entry.dirty;

    flags.* = .{ .source = source_dirty, .native = native_dirty };

    return flags;
}

pub fn semanticDiskCacheStats(allocator: Allocator, handle: *const anyopaque) Allocator.Error!*const layouts.SemanticCacheStats {
    const self = Compilation.get(handle);
    const disk = &self.storage.?;
    const cache = &self.semantic.?;
    const stats = try allocator.create(layouts.SemanticCacheStats);

    stats.* = .{
        .analyzed = cache.analyzed,
        .reused = cache.reused,
        .loaded = disk.loaded,
        .written = disk.written,
        .discarded = disk.discarded,
        .uncacheable = cache.uncacheable,
        .native_analyzed = cache.native.analyzed,
        .native_reused = cache.native.reused,
        .native_loaded = disk.native_loaded,
        .native_written = disk.native_written,
    };

    return stats;
}

pub fn saveDiskSemanticEntry(handle: *const anyopaque, is_native: bool, index: u64) Allocator.Error!?[]const u8 {
    const self = Compilation.get(handle);
    const disk = &self.storage.?;
    const cache = &self.semantic.?;
    const row: usize = @intCast(index);
    const entries = if (is_native) &cache.native.items else &cache.entries;
    const key = entries.keys.items[row];
    const entry = entries.values.items[row];
    const kind: Kind = if (is_native) .native else .source;
    const location = try disk.filePath(key, kind);

    defer disk.allocator.free(location);
    SemanticCache.codec.encodeInto(&disk.buffer, entry.result.value, entry.context_digest, identity()) catch |err| return try ioError(err);

    const bytes = disk.buffer.writer.buffered();

    if (bytes.len >= SemanticCache.maximum_file_size) return null;

    @import("artifact_io").fs.writeFileAtomic(disk.io, .{ .path = location, .data = bytes, .make_path = true }) catch |err| return try ioError(err);

    entry.dirty = false;

    if (is_native) disk.native_written += 1 else disk.written += 1;

    return null;
}

fn filePath(self: *const Self, source: []const u8, kind: Kind) std.mem.Allocator.Error![]u8 {
    return SemanticCache.filePath(self.allocator, self.directory, source, kind == .native);
}

fn read(self: *Self, path: []const u8) ![]const u8 {
    const file = try std.Io.Dir.cwd().openFile(self.io, path, .{
        .allow_directory = @import("builtin").os.tag != .windows,
    });

    defer file.close(self.io);
    self.buffer.clearRetainingCapacity();

    var bytes = self.buffer.toArrayList();

    defer self.buffer = .fromArrayList(self.buffer.allocator, &bytes);

    var reader = file.reader(self.io, &.{});

    reader.interface.appendRemaining(self.buffer.allocator, &bytes, .limited(SemanticCache.maximum_file_size)) catch |err| switch (err) {
        error.ReadFailed => return reader.err.?,
        error.OutOfMemory, error.StreamTooLong => |failure| return failure,
    };

    return bytes.items;
}
