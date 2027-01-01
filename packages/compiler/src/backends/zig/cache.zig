const std = @import("std");
const facade_scratch = @import("../facade/scratch.zig");
const lookup = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCacheLookup", "generation_cache_lookup");
const Route = lookup.ValueOutput;
const writer_rule = zx.facade.Operation(@import("generated_compiler_facade"), "RunGenerationCacheWriter", "run_generation_cache_writer");
const WriterMode = @FieldType(writer_rule.ValueInput, "mode");
const WriterAction = @FieldType(writer_rule.ValueOutput, "finish");
const resident = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCacheResident", "generation_cache_resident");
const Resident = resident.ValueOutput;
const zx = @import("zx");
const memory = zx.memory;
const Self = @This();
const Owner = enum(u8) { cache, shared, slab };

const Entry = struct {
    key: [32]u8,
    data: []u8,
    source: []const u8,
    pending: ?usize = null,
    owner: Owner = .cache,
};

const Memo = @import("genz").zx.function_analysis.Uniqueness.Memo;
const Index = @import("frontend").SourceIndex(Entry);

allocator: std.mem.Allocator,
entries: Index = .empty,
storage: ?Storage = null,
generated: usize = 0,
reused: usize = 0,
loaded: usize = 0,
written: usize = 0,
discarded: usize = 0,
io_errors: usize = 0,
last_io_error: ?anyerror = null,
/// Keeps the uniqueness memo in `memo` across generations instead of reading and writing it for each one; `flushMemo`
/// writes it to storage.
keeps_memo: bool = false,
record_memo_trace: bool = true,
pack_sources: bool = false,
slab_arena: ?std.heap.ArenaAllocator = null,
adopted_arenas: std.ArrayList(zx.Arena) = .empty,
manifest_key: [32]u8 = memo_key,
memo: ?Memo = null,
/// Sources put since storage was last written. `put` only collects them, and `startWriting` stores them on another
/// thread while the build goes on; every later change to the cache waits for that thread first.
unwritten: Queue = .{},
writer: ?std.Thread = null,
writing: Writing = .{},
const Unwritten = struct { key: [32]u8, source: []u8, owner: Owner, retired: bool = false };
const Queue = struct { records: std.ArrayList(Unwritten) = .empty, has_retired: bool = false };

/// What the writer thread did, read once it was joined.
const Writing = struct {
    queue: Queue = .{},
    written: usize = 0,
    io_errors: usize = 0,
    last_io_error: ?anyerror = null,
};

pub fn init(allocator: std.mem.Allocator) Self {
    return .{ .allocator = allocator };
}

pub const identify = @import("modules.zig").Backend.identifyUnit;

pub fn initPersistent(allocator: std.mem.Allocator, io: std.Io, directory: []const u8, compiler_digest: [32]u8) std.mem.Allocator.Error!Self {
    const owned_directory = try allocator.dupe(u8, directory);

    errdefer allocator.free(owned_directory);

    const empty_disk = try allocator.create(std.atomic.Value(bool));

    errdefer allocator.destroy(empty_disk);

    empty_disk.* = .init(Storage.isDirectoryEmpty(io, owned_directory));

    return .{
        .allocator = allocator,
        .storage = .{
            .io = io,
            .directory = owned_directory,
            .compiler_hex = std.fmt.bytesToHex(compiler_digest, .lower),
            .empty_disk = empty_disk,
        },
    };
}

pub fn deinit(self: *Self) void {
    self.flush();
    self.unwritten.records.deinit(self.allocator);

    for (self.entries.keys.items, self.entries.values.items) |name, entry| {
        self.allocator.free(name);
        self.freeSource(entry.owner, entry.data);
    }

    self.entries.deinit(self.allocator);

    for (self.adopted_arenas.items) |*arena| arena.deinit();

    self.adopted_arenas.deinit(self.allocator);

    if (self.slab_arena) |*arena| arena.deinit();
    if (self.memo) |*memo| memo.deinit();

    if (self.storage) |storage| {
        self.allocator.free(storage.directory);
        self.allocator.destroy(storage.empty_disk);
    }

    self.* = undefined;
}

pub fn get(self: *Self, name: []const u8, key: [32]u8) HostError!?[]const u8 {
    var fetched = try self.fetch(name, key, .cache);

    defer self.releaseFetched(fetched);

    return self.record(name, key, &fetched);
}

/// What `fetch` found for one unit, before `record` accounts for it.
pub const Fetched = struct {
    source: ?[]u8 = null,
    source_start: usize = 0,
    failure: ?anyerror = null,
    kind: Kind = .absent,
    owner: Owner = .cache,
    pub const Kind = enum(u8) { held, stored, absent, invalid, failed };
};

/// A parallel search uses the shared allocator for disk buffers. Cache metadata stays on the caller's allocator.
pub fn fetch(self: *const Self, name: []const u8, key: [32]u8, owner: Owner) std.mem.Allocator.Error!Fetched {
    return self.fetchWithScratch(name, key, owner, null);
}

pub fn fetchWithScratch(self: *const Self, name: []const u8, key: [32]u8, owner: Owner, scratch: ?std.mem.Allocator) std.mem.Allocator.Error!Fetched {
    if (self.entries.getPtr(name)) |entry| {
        if (fetchRoute(&entry.key, &key, self.storage != null) == .Held)
            return .{ .source = entry.data, .kind = .held };
    }

    const storage = self.storage orelse return .{};

    if (storage.empty_disk.load(.acquire)) return .{};

    const source = storage.read(self.sourceAllocator(owner), key, scratch) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidCache => return .{ .kind = .invalid },
        else => return .{ .failure = err, .kind = .failed },
    } orelse return .{};

    return .{ .source = source, .kind = .stored, .owner = owner };
}

pub fn releaseFetched(self: *const Self, fetched: Fetched) void {
    if (fetched.kind == .stored) self.sourceAllocator(fetched.owner).free(fetched.source.?);
}

fn freeSource(self: *const Self, owner: Owner, source: []u8) void {
    if (owner != .slab) self.sourceAllocator(owner).free(source);
}

fn sourceAllocator(self: *const Self, owner: Owner) std.mem.Allocator {
    return switch (owner) {
        .cache => self.allocator,
        .shared => std.heap.smp_allocator,
        .slab => unreachable,
    };
}

pub const HostError = std.mem.Allocator.Error || error{InternalOverflow};

/// Takes ownership of a validated disk buffer after successful publication. The caller releases unconsumed results.
pub fn record(self: *Self, name: []const u8, key: [32]u8, fetched: *Fetched) HostError!?[]const u8 {
    switch (fetched.kind) {
        .held => {
            self.reused += 1;

            return fetched.source.?;
        },
        .stored => {
            const source = fetched.source.?;

            try self.storeAt(self.entries.position(name), name, .{ .key = key, .data = source, .source = source[fetched.source_start..], .owner = fetched.owner }, false);

            fetched.* = .{};
            self.loaded += 1;
            self.reused += 1;

            return source;
        },
        .absent => return null,
        .invalid => {
            self.discarded += 1;

            return null;
        },
        .failed => {
            self.io_errors += 1;
            self.last_io_error = fetched.failure.?;

            return null;
        },
    }
}

pub fn put(self: *Self, name: []const u8, key: [32]u8, source: []const u8) HostError!void {
    const owned = try self.allocator.dupe(u8, source);

    errdefer self.allocator.free(owned);

    try self.storeAt(self.entries.position(name), name, .{ .key = key, .data = owned, .source = owned }, true);
}

/// Allocates contiguous storage inside the cache-owned page arena for packed source slabs.
pub fn allocSlab(self: *Self, size: usize) std.mem.Allocator.Error![]u8 {
    if (self.slab_arena == null) self.slab_arena = .init(std.heap.page_allocator);

    return self.slab_arena.?.allocator().alloc(u8, size);
}

/// Take the packed output before publishing any slices or resetting worker arenas.
pub fn adoptArenas(self: *Self, arenas: []zx.Arena) std.mem.Allocator.Error!void {
    try self.adopted_arenas.ensureUnusedCapacity(self.allocator, arenas.len);

    for (arenas) |*arena| {
        if (arena.queryCapacity() == 0) continue;

        arena.trim();
        self.adopted_arenas.appendAssumeCapacity(arena.*);

        arena.* = zx.Arena.init(std.heap.page_allocator);
    }
}

/// Keep the full allocation for persistence and retirement, and expose only Zig to source readers.
pub fn putRendered(self: *Self, name: []const u8, key: [32]u8, data: []u8, owner: Owner) HostError!void {
    const start = sourceStart(data) orelse unreachable;

    try self.storeAt(self.entries.position(name), name, .{ .key = key, .data = data, .source = data[start..], .owner = owner }, true);
}

pub fn fetchRendered(self: *const Self, name: []const u8, key: [32]u8, scratch: std.mem.Allocator) std.mem.Allocator.Error!Fetched {
    var fetched = try self.fetchWithScratch(name, key, .shared, scratch);
    const data = fetched.source orelse return fetched;

    fetched.source_start = sourceStart(data) orelse {
        self.releaseFetched(fetched);

        return .{ .kind = .invalid };
    };

    return fetched;
}

/// Validate lengths before allocating a string list from a disk record.
pub fn listEnd(data: []const u8, start: usize, out: ?[][]const u8) ?usize {
    if (start > data.len or data.len - start < 4) return null;

    const count = std.mem.readInt(u32, data[start..][0..4], .little);
    var cursor: usize = start + 4;

    if (out) |list| if (list.len < count) return null;

    for (0..count) |i| {
        if (data.len - cursor < 4) return null;

        const len = std.mem.readInt(u32, data[cursor..][0..4], .little);

        cursor += 4;

        if (len > data.len - cursor) return null;
        if (out) |list| list[i] = data[cursor..][0..len];

        cursor += len;
    }

    return cursor;
}

pub fn sourceStart(data: []const u8) ?usize {
    return listEnd(data, listEnd(data, 0, null) orelse return null, null);
}

/// Writes the sources put so far to storage on another thread, or here when no thread starts.
pub fn startWriting(self: *Self) void {
    self.runWriter(.Background);
}

/// Writes every source put so far before returning, as counting what was written expects.
pub fn flush(self: *Self) void {
    self.runWriter(.Synchronous);
}

fn runWriter(self: *Self, mode: WriterMode) void {
    const active = self.writing.queue.records.items.len != 0;
    const waiting = self.unwritten.records.items.len != 0;

    if (!active and (mode == .Wait or !waiting)) return;

    var buffer: [2048 + facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const plan = writer_rule.executeCanonical(scratch.allocator(), .{ .mode = mode, .active = active, .threaded = self.writer != null, .waiting = waiting }) catch unreachable;

    self.completeWrites(plan.finish);

    if (plan.start == .Drain or plan.start == .Spawn) self.startWrites(plan.start == .Spawn);
}

fn startWrites(self: *Self, background: bool) void {
    self.writing = .{ .queue = self.unwritten };
    self.unwritten = .{};

    if (background) {
        self.writer = std.Thread.spawn(.{}, writeAllInto, .{ self.storage.?, &self.writing }) catch null;

        if (self.writer != null) return;
    }

    self.completeWrites(.Drain);
}

fn completeWrites(self: *Self, action: WriterAction) void {
    switch (action) {
        .Idle => return,
        .Join => {
            self.writer.?.join();

            self.writer = null;
        },
        .Drain => writeAllInto(self.storage.?, &self.writing),
        .Spawn => unreachable,
    }

    if (self.writing.last_io_error) |err| self.last_io_error = err;

    self.written += self.writing.written;
    self.io_errors += self.writing.io_errors;

    if (self.writing.queue.has_retired) {
        const rule = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCacheWritePublication", "generation_cache_write_publication");
        const records = self.writing.queue.records.items;
        const flags = memory.borrowReadColumn(bool, "retired", records);
        var arena = std.heap.ArenaAllocator.init(self.allocator);

        defer arena.deinit();

        const batch = rule.executeCanonical(arena.allocator(), .{ .flags = zx.columns.pointer(@FieldType(rule.ValueInput, "flags"), &flags), .count = records.len }) catch unreachable;

        for (batch.retired) |row| {
            const item = records[@intCast(row)];

            self.freeSource(item.owner, item.source);
        }
    }

    self.writing.queue.records.deinit(self.allocator);

    self.writing = .{};
}

const WriteBatch = struct {
    storage: Storage,
    items: []const Unwritten,
    next: std.atomic.Value(usize) = .init(0),
    written: [writers]u64 = @splat(0),
    failures: [writers]u64 = @splat(0),
    last_io_error: [1]u32 = .{0},
    fn write(self: *const WriteBatch, index: usize) ?u32 {
        const item = self.items[index];
        const written = self.storage.write(std.heap.smp_allocator, item.key, item.source) catch |err| return @intFromError(err);

        return if (written) 0 else null;
    }
    fn run(self: *WriteBatch, participant: usize) void {
        var written: u64 = 0;
        var failures: u64 = 0;

        while (true) {
            const index = self.next.fetchAdd(1, .monotonic);

            if (index >= self.items.len) break;

            const code = self.write(index) orelse continue;

            if (code == 0) {
                written += 1;
            } else {
                failures += 1;

                @atomicStore(u32, &self.last_io_error[0], code, .monotonic);
            }
        }

        self.written[participant] = written;
        self.failures[participant] = failures;
    }
};

/// Writes separate cache files concurrently using the shared worker pool.
fn writeAllInto(storage: Storage, writing: *Writing) void {
    const items = writing.queue.records.items;
    var batch = WriteBatch{ .storage = storage, .items = items };
    const participants = @min(writers, items.len);

    zx.parallel.spread(WriteBatch, &batch, WriteBatch.run, participants);

    const written = batch.written[0..participants];
    const failures = batch.failures[0..participants];
    const code = batch.last_io_error[0];

    const last_error: ?u32 = totals: {
        const summary = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCacheWriteResults", "generation_cache_write_results");
        const input: summary.ValueInput = .{ .written = written, .failures = failures, .last_error = code };
        var buffer: [facade_scratch.compiler + facade_scratch.bytes(summary.ValueOutput)]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&buffer);
        const result = zx.columns.invoke(summary.executeCanonical, fixed.allocator(), &input) catch unreachable;
        writing.written += @intCast(result.written);
        writing.io_errors += @intCast(result.failures);

        break :totals result.last_error;
    };

    if (last_error) |failure| writing.last_io_error = @errorFromInt(@as(u16, @intCast(failure)));
}

const writers = 8;

pub fn setManifestDigest(self: *Self, digest: [32]u8) void {
    if (std.mem.eql(u8, &self.manifest_key, &digest)) return;

    if (self.memo) |*memo| {
        self.flushMemo() catch {};
        memo.deinit();

        self.memo = null;
    }

    self.manifest_key = digest;
}

/// Holds disk-backed analyses until flushMemo. A resident caller also keeps the visit trace for its next request.
pub fn keepMemo(self: *Self) std.mem.Allocator.Error!?*Memo {
    if (self.memo == null) {
        self.memo = try loadMemoFor(self, self.allocator, self.manifest_key);

        if (self.memo) |*memo| memo.record_trace = self.record_memo_trace;
    }

    self.keeps_memo = true;

    return if (self.memo) |*memo| memo else null;
}

/// Writes the memo this cache keeps to storage, so later generations in other processes reuse it.
pub fn flushMemo(self: *Self) HostError!void {
    if (self.memo) |*memo| try saveMemoFor(self, self.allocator, memo, self.manifest_key);
}

fn storeAt(self: *Self, found: Index.Position, name: []const u8, value: Entry, enqueue: bool) HostError!void {
    const previous = if (found.row) |row| self.entries.values.items[row] else null;
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "StoreGenerationCacheRecord", "store_generation_cache_record");
    const Input = rule.ValueInput;
    const sources = memory.borrowReadColumn([]u8, "source", self.unwritten.records.items);
    var buffer: [2048 + facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const plan = rule.executeCanonical(scratch.allocator(), .{
        .active = self.writing.queue.records.items.len != 0,
        .threaded = self.writer != null,
        .previous = if (previous) |entry| .{ .pending = entry.pending, .source = entry.data } else null,
        .queue = zx.columns.pointer(@FieldType(Input, "queue"), &sources),
        .count = self.unwritten.records.items.len,
        .persistent = self.storage != null,
        .needs_write = enqueue,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (plan.append != null) try self.unwritten.records.ensureUnusedCapacity(self.allocator, 1);

    self.completeWrites(plan.finish);

    var updated = value;

    updated.pending = if (plan.append) |row| @intCast(row) else null;

    if (found.row) |row| {
        self.entries.values.items[row] = updated;
    } else {
        const slot = try self.entries.prepare(self.allocator, name, found.slot);

        self.entries.append(slot, try self.allocator.dupe(u8, name), updated);
    }

    if (plan.retire) |row| {
        self.unwritten.records.items[@intCast(row)].retired = true;

        self.unwritten.has_retired = true;
    } else if (previous) |entry| self.freeSource(entry.owner, entry.data);

    if (plan.append != null) self.unwritten.records.appendAssumeCapacity(.{ .key = value.key, .source = value.data, .owner = value.owner });
}

pub fn residentPlan(existing: ?[]const u8, path: []const u8, keep_trace: bool) Resident {
    const input: resident.ValueInput = .{ .existing = existing, .path = path, .resident = keep_trace };
    var buffer: [128 + facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return resident.executeCanonical(scratch.allocator(), input) catch unreachable;
}

fn fetchRoute(cached: *const [32]u8, key: *const [32]u8, storage: bool) Route {
    const input: lookup.ValueInput = .{ .resident = cached, .key = key, .storage = storage };
    var buffer: [facade_scratch.compiler]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);

    return zx.columns.invoke(lookup.executeCanonical, fixed.allocator(), &input) catch unreachable;
}

/// The uniqueness body analyses of the last build, kept as one record in the generation cache's storage. The compiler
/// digest in the record header ties it to the generator that wrote it, so a changed generator starts from nothing.
const memo_key = digest: {
    @setEvalBranchQuota(10_000);

    var value: [32]u8 = undefined;

    @import("zx").Sha256.hash("zxc.uniqueness.memo", &value, .{});

    break :digest value;
};

pub fn loadMemoFor(cache: ?*Self, allocator: std.mem.Allocator, key: [32]u8) std.mem.Allocator.Error!?Memo {
    const storage = (cache orelse return null).storage orelse return null;
    var memo = Memo.init(allocator, true);

    memo.record_trace = false;

    errdefer memo.deinit();

    const bytes = storage.read(allocator, key, null) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    } orelse return memo;

    defer allocator.free(bytes);

    try memo.load(bytes);

    return memo;
}

pub fn saveMemoFor(cache: ?*Self, allocator: std.mem.Allocator, memo: *const Memo, key: [32]u8) std.mem.Allocator.Error!void {
    const storage = (cache orelse return).storage orelse return;

    if (!memo.stale()) return;

    _ = storage.writeMemo(allocator, key, memo) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
}

const Storage = struct {
    const path_capacity = 512;

    const header_width = width: {
        const constants = @import("generated_bootstrap_constants").@"zx.constants";

        std.debug.assert(constants.generation_cache_marker.len == constants.generation_cache_marker_width);

        break :width constants.generation_cache_header_width;
    };
    io: std.Io,
    directory: []const u8,
    compiler_hex: [64]u8,
    empty_disk: *std.atomic.Value(bool),
    /// Checks once at open time whether the cache directory has no persisted entries yet.
    fn isDirectoryEmpty(io: std.Io, directory: []const u8) bool {
        var dir = std.Io.Dir.cwd().openDir(io, directory, .{ .iterate = true }) catch |err| switch (@as(anyerror, err)) {
            error.FileNotFound => return true,
            else => return false,
        };

        defer dir.close(io);

        var it = dir.iterate();

        return (it.next(io) catch return false) == null;
    }
    pub fn read(self: Storage, allocator: std.mem.Allocator, key: [32]u8, temporary: ?std.mem.Allocator) !?[]u8 {
        if (self.empty_disk.load(.acquire)) return null;

        var path_buffer: [path_capacity + 256]u8 = undefined;
        var arena = if (temporary == null) std.heap.ArenaAllocator.init(allocator) else undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&path_buffer, temporary orelse arena.allocator());

        defer if (temporary == null) arena.deinit();

        const location = try zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCachePath", "generation_cache_path").executeCanonical(
            scratch.allocator(),
            .{ .directory = self.directory, .key = &key },
        );

        const path = location.path;

        const file = std.Io.Dir.cwd().openFile(self.io, path, .{}) catch |err| switch (@as(anyerror, err)) {
            error.FileNotFound => return null,
            else => return err,
        };

        defer file.close(self.io);

        const total = try file.length(self.io);
        var recorded: [header_width]u8 = undefined;
        const length = try file.readPositionalAll(self.io, &recorded, 0);

        const size: usize = checked: {
            const inspect = zx.facade.OperationWith(@import("generated_compiler_facade"), "GenerationCacheInspect", "generation_cache_inspect", .{ .wrap_out = true });
            var buffer: [facade_scratch.compiler + facade_scratch.bytes(inspect.ValueOutput)]u8 = undefined;
            var scratch_header = std.heap.FixedBufferAllocator.init(&buffer);

            const payload = (inspect.executeCanonical(scratch_header.allocator(), .{
                .header = recorded[0..length],
                .compiler = &self.compiler_hex,
                .key = location.key,
                .size = total,
            }) catch unreachable) orelse return error.InvalidCache;

            break :checked @intCast(payload);
        };

        const source = try allocator.alloc(u8, size);

        errdefer allocator.free(source);

        if (try file.readPositionalAll(self.io, source, recorded.len) != source.len) return error.InvalidCache;

        return source;
    }

    const Frame = struct { path: []const u8, chunks: []const []const u8 };
    const envelope = zx.facade.OperationWith(@import("generated_compiler_facade"), "GenerationCacheEnvelope", "generation_cache_envelope", .{ .wrap_out = true });

    fn encodeFrame(allocator: std.mem.Allocator, input: envelope.ValueInput) !?Frame {
        const encoded = (envelope.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        }) orelse return null;

        return zx.columns.view(Frame, encoded);
    }
    pub fn write(self: Storage, allocator: std.mem.Allocator, key: [32]u8, source: []const u8) !bool {
        var frame_buffer: [2048 + path_capacity]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);
        var scratch = std.heap.BufferFirstAllocator.init(&frame_buffer, arena.allocator());

        defer arena.deinit();

        const frame = try encodeFrame(scratch.allocator(), .{
            .directory = self.directory,
            .compiler = &self.compiler_hex,
            .key = &key,
            .source = source,
            .payload_size = null,
        }) orelse return false;

        var file = try std.Io.Dir.cwd().createFileAtomic(self.io, frame.path, .{ .make_path = true, .replace = true });

        defer file.deinit(self.io);

        var writer = file.file.writerStreaming(self.io, &.{});
        var parts = frame.chunks[0..2].*;

        writer.interface.writeVecAll(&parts) catch return writer.err.?;

        try file.replace(self.io);

        self.empty_disk.store(false, .release);

        return true;
    }
    fn writeMemo(self: Storage, allocator: std.mem.Allocator, key: [32]u8, memo: *const Memo) !bool {
        const measured = try memo.measure();
        var frame_buffer: [2048 + path_capacity]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);
        var scratch = std.heap.BufferFirstAllocator.init(&frame_buffer, arena.allocator());

        defer arena.deinit();

        const frame = try encodeFrame(scratch.allocator(), .{
            .directory = self.directory,
            .compiler = &self.compiler_hex,
            .key = &key,
            .source = &.{},
            .payload_size = measured.total_bytes,
        }) orelse return false;

        var file = try std.Io.Dir.cwd().createFileAtomic(self.io, frame.path, .{ .make_path = true, .replace = true });

        defer file.deinit(self.io);

        var write_buf: [64 << 10]u8 = undefined;
        var writer = file.file.writerStreaming(self.io, &write_buf);

        writer.interface.writeAll(frame.chunks[0]) catch return writer.err.?;

        memo.writePayload(&writer.interface, measured) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.WriteFailed => return writer.err.?,
        };

        writer.interface.flush() catch return writer.err.?;

        try file.replace(self.io);

        self.empty_disk.store(false, .release);

        return true;
    }
};

pub const Fingerprint = struct {
    const ir = @import("zx").ir;
    const Names = @import("genz").zx.modules.Names;
    const Uniqueness = @import("genz").zx.function_analysis.Uniqueness;
    const Facts = @import("genz").zx.modules.Analysis;
    pub const Unit = @import("genz").zx.modules.Unit;

    pub const Identity = struct {
        name: ?[]const u8 = null,
        digest: [32]u8,
        interface_digest: [32]u8 = @splat(0),
        body_digest: [32]u8 = @splat(0),
    };

    pub fn identify(scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis, public_members: []const @import("genz").zx.modules.PublicMember, thread_needed: ?bool, reachable_functions: ?[]const bool, prune_types: bool) std.mem.Allocator.Error!Identity {
        return Source.identify(scratch, null, &program, names, unit, &facts, public_members, thread_needed, reachable_functions, prune_types);
    }
    pub fn identifyWithScratch(allocator: std.mem.Allocator, scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis, public_members: []const @import("genz").zx.modules.PublicMember, thread_needed: ?bool, reachable_functions: ?[]const bool, prune_types: bool) std.mem.Allocator.Error!Identity {
        return Source.identify(allocator, scratch, &program, names, unit, &facts, public_members, thread_needed, reachable_functions, prune_types);
    }
    pub const Source = struct {
        fn plan(comptime Target: type, value: Uniqueness.Plan) Target {
            return .{
                .flags = std.mem.sliceAsBytes(value.flags),
                .transfers = std.mem.sliceAsBytes(value.transfers),
                .slot_first = std.mem.sliceAsBytes(value.slot_first),
                .keys = value.renewals.keys,
                .paths = value.renewals.paths,
                .rows = null,
            };
        }

        const Flags = @import("genz").zx.modules.Analysis.Entry.Flags;
        const flag_fields = @typeInfo(Flags).@"struct".field_names;

        fn flagView(flags: Flags) [flag_fields.len]bool {
            var result: [flag_fields.len]bool = undefined;

            inline for (flag_fields, &result) |field, *value| value.* = @field(flags, field);

            return result;
        }
        fn identify(allocator: std.mem.Allocator, scratch_backing: ?std.mem.Allocator, program: *const ir.Program, names: Names, unit: Unit, facts: *const Facts, public_members: []const @import("genz").zx.modules.PublicMember, thread_needed: ?bool, reachable_functions: ?[]const bool, prune_types: bool) std.mem.Allocator.Error!Identity {
            var arena = if (scratch_backing == null) std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator) else undefined;

            defer if (scratch_backing == null) arena.deinit();

            var buffer: [8192]u8 = undefined;
            var local = std.heap.BufferFirstAllocator.init(&buffer, scratch_backing orelse arena.allocator());
            const scratch = local.allocator();
            const rule = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationFingerprint", "generation_fingerprint");
            const function_rule = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationKeyFunction", "generation_key_function");
            const Input = rule.ValueInput;
            const EntryData = @typeInfo(@FieldType(Input, "entry")).optional.child;
            const TypesState = @typeInfo(@FieldType(Input, "types_state")).optional.child;
            const Prefix = @FieldType(Input, "prefix");
            const Members = @FieldType(EntryData, "members");
            const keys = facts.value.state.keys;
            const exports = zx.memory.borrowNamedRows("type_id", program.exports);
            const members = zx.memory.borrowNamedRows("function", public_members);
            const constants = @import("frontend").ConstantRows.borrow(program.constant_exports);
            const flags = if (unit == .entry) flagView(facts.entry_flags) else undefined;
            const Functions = @FieldType(Input, "functions");
            const ExternalFunctions = @FieldType(Functions, "external");
            var functions: Functions = undefined;
            var external_functions: ExternalFunctions = undefined;

            ir.FunctionTable.bind(Functions, &functions, &external_functions, &program.functions);

            const table = ir.TypeTable.borrow(@FieldType(Input, "table"), program.types);
            const Plan = @FieldType(Input, "plan");

            const selected_plan = switch (unit) {
                .entry => plan(Plan, facts.uniqueness.entry),
                .function, .regular => |id| plan(Plan, facts.uniqueness.functions[@backingInt(id)]),
                .types => Plan{ .flags = &.{}, .transfers = &.{}, .slot_first = &.{}, .keys = &.{}, .paths = &.{}, .rows = null },
            };

            const prefix_val: Prefix = .{ .key_count = keys.len, .keys = std.mem.sliceAsBytes(keys), .names = names.types };
            const effects_val = zx.columns.view(@FieldType(Input, "effects"), facts);
            const value_val = zx.columns.view(@FieldType(Input, "value"), facts.value);
            const constants_val = if (unit == .entry) constants.view(@FieldType(EntryData, "constants")) else undefined;

            const members_val: Members = if (unit == .entry) .{
                .count = members.count,
                .members = zx.columns.pointer(@FieldType(Members, "members"), &members),
                .word_width = @sizeOf(usize),
                .little_endian = @import("builtin").cpu.arch.endian() == .little,
            } else undefined;

            const entry_val: EntryData = if (unit == .entry) .{
                .input_type = @backingInt(program.input_type),
                .output_type = @backingInt(program.output_type),
                .symbols = zx.columns.pointer(@FieldType(EntryData, "symbols"), &program.symbols),
                .expressions = zx.columns.pointer(@FieldType(EntryData, "expressions"), &program.expressions),
                .control = zx.columns.pointer(@FieldType(EntryData, "control"), program.body.control),
                .root = if (program.body.root) |id| @backingInt(id) else null,
                .exports = zx.columns.pointer(@FieldType(EntryData, "exports"), &exports),
                .constants = constants_val,
                .contracts = zx.columns.borrow(@FieldType(EntryData, "contracts"), &program.contracts),
                .stores = zx.columns.pointer(@FieldType(EntryData, "stores"), &program.stores),
                .mode = @fromBackingInt(@backingInt(program.store_mode)),
                .type_only = program.type_only,
                .mut_mask = program.mut_mask,
                .entry_flags = &flags,
                .members = members_val,
            } else undefined;

            const types_state_val: TypesState = if (unit == .types) blk: {
                const runtime_needs = @import("genz").zx.modules.TypeBundle.runtimeNeeds(
                    scratch,
                    scratch_backing orelse arena.allocator(),
                    program.*,
                    names.types,
                    facts.value.state,
                    reachable_functions,
                    prune_types,
                ) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => std.debug.panic("type bundle runtime analysis failed: {s}", .{@errorName(err)}),
                };

                break :blk .{
                    .selected = facts.value.state.selected,
                    .element_storage = facts.value.state.element_storage,
                    .state_elements = facts.value.state.state_elements,
                    .borrowed = facts.value.state.borrowed,
                    .unboxed = facts.value.state.unboxed,
                    .reachable_functions = reachable_functions,
                    .runtime_needs = runtime_needs.bits,
                    .reachable_types = runtime_needs.reachable_types,
                };
            } else undefined;

            const input: Input = .{
                .unit = @fromBackingInt(@backingInt(std.meta.activeTag(unit))),
                .file = program.file_name,
                .version = program.version,
                .index = switch (unit) {
                    .function, .regular => |id| @backingInt(id),
                    else => 0,
                },
                .prefix = prefix_val,
                .modules = zx.columns.pointer(@FieldType(Input, "modules"), &program.native_modules),
                .functions = functions,
                .table = table,
                .names = names.functions,
                .shard_functions = names.shard_functions,
                .effects = effects_val,
                .value = value_val,
                .plan = selected_plan,
                .entry = if (unit == .entry) entry_val else null,
                .entry_expressions = if (unit == .function or unit == .regular) zx.columns.pointer(@typeInfo(@FieldType(Input, "entry_expressions")).optional.child, &program.expressions) else null,
                .entry_control = if (unit == .function or unit == .regular) zx.columns.pointer(@typeInfo(@FieldType(Input, "entry_control")).optional.child, program.body.control) else null,
                .types_state = if (unit == .types) types_state_val else null,
                .thread_needed = thread_needed,
            };

            const identity = (switch (unit) {
                .entry, .types => zx.columns.invoke(rule.executeCanonical, scratch, &input),
                .function, .regular => zx.columns.invoke(function_rule.executeCanonical, scratch, &input),
            }) catch |err| return switch (@as(anyerror, err)) {
                error.OutOfMemory => error.OutOfMemory,
                else => std.debug.panic("generation fingerprint failed: {s}", .{@errorName(err)}),
            };

            // Only unsharded function names borrow names.functions.
            const name = if (unit == .function and !names.shard_functions) identity.name else try allocator.dupe(u8, identity.name);

            return .{
                .name = name,
                .digest = identity.digest[0..32].*,
                .interface_digest = identity.interface_digest[0..32].*,
                .body_digest = identity.body_digest[0..32].*,
            };
        }
    };
};
