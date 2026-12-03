const std = @import("std");
const facade_scratch = @import("../facade/scratch.zig");
const lookup = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCacheLookup", "generation_cache_lookup");
const Route = lookup.Output;
const writer_rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "RunGenerationCacheWriter", "run_generation_cache_writer");
const WriterMode = @FieldType(std.meta.Child(writer_rule.Input), "mode");
const WriterAction = @FieldType(std.meta.Child(writer_rule.Output), "finish");
const resident = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCacheResident", "generation_cache_resident");
const Resident = std.meta.Child(resident.Output);
const zx = @import("zx");
const memory = zx.memory;
const Self = @This();
const Owner = enum(u8) { cache, shared };
const Entry = struct { key: [32]u8, source: []u8, pending: ?usize = null, owner: Owner = .cache };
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

pub fn initPersistent(allocator: std.mem.Allocator, io: std.Io, directory: []const u8, compiler_digest: [32]u8) std.mem.Allocator.Error!Self {
    return .{ .allocator = allocator, .storage = .{ .io = io, .directory = try allocator.dupe(u8, directory), .compiler_hex = std.fmt.bytesToHex(compiler_digest, .lower) } };
}

pub fn deinit(self: *Self) void {
    self.flush();
    self.unwritten.records.deinit(self.allocator);

    for (self.entries.keys.items, self.entries.values.items) |name, entry| {
        self.allocator.free(name);
        self.sourceAllocator(entry.owner).free(entry.source);
    }

    self.entries.deinit(self.allocator);

    if (self.memo) |*memo| memo.deinit();
    if (self.storage) |storage| self.allocator.free(storage.directory);

    self.* = undefined;
}

pub fn get(self: *Self, name: []const u8, key: [32]u8) std.mem.Allocator.Error!?[]const u8 {
    var fetched = try self.fetch(name, key, .cache);

    defer self.releaseFetched(fetched);

    return self.record(name, key, &fetched);
}

/// What `fetch` found for one unit, before `record` accounts for it.
pub const Fetched = struct {
    source: ?[]u8 = null,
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
            return .{ .source = entry.source, .kind = .held };
    }

    const storage = self.storage orelse return .{};

    const source = storage.read(self.sourceAllocator(owner), key, scratch) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidCache => return .{ .kind = .invalid },
        else => return .{ .failure = err, .kind = .failed },
    } orelse return .{};

    return .{ .source = source, .kind = .stored, .owner = owner };
}

pub fn releaseFetched(self: *const Self, fetched: Fetched) void {
    if (fetched.kind == .stored) self.sourceAllocator(fetched.owner).free(fetched.source.?);
}

fn sourceAllocator(self: *const Self, owner: Owner) std.mem.Allocator {
    return switch (owner) {
        .cache => self.allocator,
        .shared => std.heap.smp_allocator,
    };
}

/// Takes ownership of a validated disk buffer after successful publication. The caller releases unconsumed results.
pub fn record(self: *Self, name: []const u8, key: [32]u8, fetched: *Fetched) std.mem.Allocator.Error!?[]const u8 {
    switch (fetched.kind) {
        .held => {
            self.reused += 1;

            return fetched.source.?;
        },
        .stored => {
            const source = fetched.source.?;

            try self.store(name, .{ .key = key, .source = source, .owner = fetched.owner }, false);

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
            self.recordError(fetched.failure.?);

            return null;
        },
    }
}

pub fn put(self: *Self, name: []const u8, key: [32]u8, source: []const u8) std.mem.Allocator.Error!void {
    const owned = try self.allocator.dupe(u8, source);

    errdefer self.allocator.free(owned);

    return self.putOwned(name, key, owned, .cache);
}

/// Transfers an independently allocated buffer to the cache once publication succeeds.
pub fn putShared(self: *Self, name: []const u8, key: [32]u8, source: []u8) std.mem.Allocator.Error!void {
    try self.putSharedAt(self.entries.position(name), name, key, source);
}

/// Reuses an index position inspected before publication and valid until the next mutation.
pub fn putSharedAt(self: *Self, found: Index.Position, name: []const u8, key: [32]u8, source: []u8) std.mem.Allocator.Error!void {
    try self.storeAt(found, name, .{ .key = key, .source = source, .owner = .shared }, true);
}

fn putOwned(self: *Self, name: []const u8, key: [32]u8, source: []u8, owner: Owner) std.mem.Allocator.Error!void {
    try self.store(name, .{ .key = key, .source = source, .owner = owner }, true);
}

/// Writes the sources put so far to storage on another thread, or here when no thread starts.
pub fn startWriting(self: *Self) void {
    self.runWriter(.Background);
}

/// Writes every source put so far before returning, as counting what was written expects.
pub fn flush(self: *Self) void {
    self.runWriter(.Synchronous);
}

/// Waits for the writes `startWriting` began and accounts for them.
pub fn finishWriting(self: *Self) void {
    self.runWriter(.Wait);
}

fn runWriter(self: *Self, mode: WriterMode) void {
    const active = self.writing.queue.records.items.len != 0;
    const waiting = self.unwritten.records.items.len != 0;

    if (!active and (mode == .Wait or !waiting)) return;

    const plan = schedule: {
        const input: std.meta.Child(writer_rule.Input) = .{
            .mode = mode,
            .active = active,
            .threaded = self.writer != null,
            .waiting = waiting,
        };

        var buffer: [2048 + facade_scratch.execution]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        break :schedule (writer_rule.executeIn(scratch.allocator(), &input) catch unreachable).*;
    };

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
        self.publishWrites();
    }

    self.writing.queue.records.deinit(self.allocator);

    self.writing = .{};
}

fn publishWrites(self: *Self) void {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCacheWritePublication", "generation_cache_write_publication");
    const Input = std.meta.Child(rule.Input);
    const records = self.writing.queue.records.items;
    const flags = memory.borrowReadColumn(bool, "retired", records);
    var input: Input = .{ .flags = @ptrCast(&flags), .first = 0, .count = records.len, .capacity = 32 };
    var buffer: [4096 + facade_scratch.compiler]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);

    while (input.first < input.count) {
        fixed.reset();

        const batch = rule.executeIn(fixed.allocator(), &input) catch unreachable;

        for (batch.retired) |row| {
            const item = records[@intCast(row)];

            self.sourceAllocator(item.owner).free(item.source);
        }

        input.first = batch.next;
    }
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
        const input: std.meta.Child(summary.Input) = .{ .written = written, .failures = failures, .last_error = code };
        var buffer: [facade_scratch.compiler + facade_scratch.bytes(std.meta.Child(summary.Output))]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&buffer);
        const result = zx.columns.invoke(summary.executeIn, fixed.allocator(), &input) catch unreachable;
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
pub fn flushMemo(self: *Self) std.mem.Allocator.Error!void {
    if (self.memo) |*memo| try saveMemoFor(self, self.allocator, memo, self.manifest_key);
}

const Record = struct {
    cache: *Self,
    name: []const u8,
    found: Index.Position,
    value: Entry,
    fn write(self: *const Record, pending: ?usize) std.mem.Allocator.Error!void {
        const cache = self.cache;
        var value = self.value;

        value.pending = pending;

        if (self.found.row) |row| {
            cache.entries.values.items[row] = value;
        } else {
            const slot = try cache.entries.prepare(cache.allocator, self.name, self.found.slot);
            const owned_name = try cache.allocator.dupe(u8, self.name);

            cache.entries.append(slot, owned_name, value);
        }
    }
};

fn store(self: *Self, name: []const u8, value: Entry, enqueue: bool) std.mem.Allocator.Error!void {
    return self.storeAt(self.entries.position(name), name, value, enqueue);
}

fn storeAt(self: *Self, found: Index.Position, name: []const u8, value: Entry, enqueue: bool) std.mem.Allocator.Error!void {
    const previous = if (found.row) |row| self.entries.values.items[row] else null;
    const binding: Record = .{ .cache = self, .name = name, .found = found, .value = value };
    const queued: Unwritten = .{ .key = value.key, .source = value.source, .owner = value.owner };

    const plan = generated: {
        const rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "StoreGenerationCacheRecord", "store_generation_cache_record");
        const Input = std.meta.Child(rule.Input);
        const Prior = std.meta.Child(@typeInfo(@FieldType(Input, "previous")).optional.child);
        const prior: Prior = if (previous) |entry| .{ .pending = entry.pending, .source = entry.source } else undefined;
        const sources = memory.borrowReadColumn([]u8, "source", self.unwritten.records.items);

        const input: Input = .{
            .active = self.writing.queue.records.items.len != 0,
            .threaded = self.writer != null,
            .previous = if (previous != null) &prior else null,
            .queue = @ptrCast(&sources),
            .count = self.unwritten.records.items.len,
            .persistent = self.storage != null,
            .needs_write = enqueue,
        };

        var buffer: [2048 + facade_scratch.execution]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        break :generated (rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        }).*;
    };

    if (plan.append != null) try self.unwritten.records.ensureUnusedCapacity(self.allocator, 1);

    self.completeWrites(plan.finish);

    try binding.write(if (plan.append) |row| @intCast(row) else null);

    if (plan.retire) |row| {
        self.unwritten.records.items[@intCast(row)].retired = true;

        self.unwritten.has_retired = true;
    } else if (previous) |entry| self.sourceAllocator(entry.owner).free(entry.source);

    if (plan.append != null) self.unwritten.records.appendAssumeCapacity(queued);
}

pub fn residentPlan(existing: ?[]const u8, path: []const u8, keep_trace: bool) Resident {
    const input: std.meta.Child(resident.Input) = .{ .existing = existing, .path = path, .resident = keep_trace };
    var buffer: [128 + facade_scratch.compiler]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return (resident.executeIn(scratch.allocator(), &input) catch unreachable).*;
}

fn fetchRoute(cached: *const [32]u8, key: *const [32]u8, storage: bool) Route {
    const input: std.meta.Child(lookup.Input) = .{ .resident = cached, .key = key, .storage = storage };
    var buffer: [facade_scratch.compiler]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);

    return zx.columns.invoke(lookup.executeIn, fixed.allocator(), &input) catch unreachable;
}

fn recordError(self: *Self, err: anyerror) void {
    self.io_errors += 1;
    self.last_io_error = err;
}

/// The uniqueness body analyses of the last build, kept as one record in the generation cache's storage. The compiler
/// digest in the record header ties it to the generator that wrote it, so a changed generator starts from nothing.
const memo_key = digest: {
    @setEvalBranchQuota(10_000);

    var value: [32]u8 = undefined;

    @import("zx").Sha256.hash("zxc.uniqueness.memo", &value, .{});

    break :digest value;
};

/// A memo seeded from the last build, or null when the cache does not persist.
pub fn loadMemo(cache: ?*Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!?Memo {
    return loadMemoFor(cache, allocator, if (cache) |c| c.manifest_key else memo_key);
}

pub fn loadMemoFor(cache: ?*Self, allocator: std.mem.Allocator, key: [32]u8) std.mem.Allocator.Error!?Memo {
    const storage = (cache orelse return null).storage orelse return null;
    var memo = Memo.init(allocator, true);

    memo.record_trace = false;

    errdefer memo.deinit();

    const bytes = storage.read(allocator, key, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    } orelse return memo;

    defer allocator.free(bytes);

    try memo.load(bytes);

    return memo;
}

/// Keeps the analyses this build used for the next one; a failed write only costs that build its reuse.
pub fn saveMemo(cache: ?*Self, allocator: std.mem.Allocator, memo: *const Memo) std.mem.Allocator.Error!void {
    return saveMemoFor(cache, allocator, memo, if (cache) |c| c.manifest_key else memo_key);
}

pub fn saveMemoFor(cache: ?*Self, allocator: std.mem.Allocator, memo: *const Memo, key: [32]u8) std.mem.Allocator.Error!void {
    const storage = (cache orelse return).storage orelse return;

    if (!memo.stale()) return;

    const bytes = try memo.save(allocator);

    defer allocator.free(bytes);

    _ = storage.write(allocator, key, bytes) catch |err| switch (err) {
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
    pub fn read(self: Storage, allocator: std.mem.Allocator, key: [32]u8, temporary: ?std.mem.Allocator) !?[]u8 {
        var path_buffer: [path_capacity + 256]u8 = undefined;
        var arena = if (temporary == null) std.heap.ArenaAllocator.init(allocator) else undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&path_buffer, temporary orelse arena.allocator());

        defer if (temporary == null) arena.deinit();

        const location = try zx.facade.Operation(@import("generated_compiler_facade"), "GenerationCachePath", "generation_cache_path").executeIn(
            scratch.allocator(),
            &.{ .directory = self.directory, .key = &key },
        );

        const path = location.path;

        const file = std.Io.Dir.cwd().openFile(self.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };

        defer file.close(self.io);

        const total = try file.length(self.io);
        var recorded: [header_width]u8 = undefined;
        const length = try file.readPositionalAll(self.io, &recorded, 0);

        const size: usize = checked: {
            const inspect = zx.facade.OperationWith(@import("generated_compiler_facade"), "GenerationCacheInspect", "generation_cache_inspect", .{ .wrap_out = true });
            var buffer: [facade_scratch.compiler + facade_scratch.bytes(inspect.Output)]u8 = undefined;
            var scratch_header = std.heap.FixedBufferAllocator.init(&buffer);

            const payload = (inspect.executeIn(scratch_header.allocator(), &.{
                .header = recorded[0..length],
                .compiler = &self.compiler_hex,
                .key = location.key,
                .size = total,
            }) catch unreachable) orelse return error.InvalidCache;

            break :checked @intCast(payload);
        };

        return try self.readPayload(allocator, file, size, recorded.len);
    }
    fn readPayload(self: Storage, allocator: std.mem.Allocator, file: std.Io.File, size: usize, offset: usize) ![]u8 {
        const source = try allocator.alloc(u8, size);

        errdefer allocator.free(source);

        if (try file.readPositionalAll(self.io, source, offset) != source.len) return error.InvalidCache;

        return source;
    }
    pub fn write(self: Storage, allocator: std.mem.Allocator, key: [32]u8, source: []const u8) !bool {
        const Frame = struct { path: []const u8, chunks: []const []const u8 };
        var frame_buffer: [2048 + path_capacity]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);
        var scratch = std.heap.BufferFirstAllocator.init(&frame_buffer, arena.allocator());

        defer arena.deinit();

        const frame: Frame = generated: {
            const encode = zx.facade.OperationWith(@import("generated_compiler_facade"), "GenerationCacheEnvelope", "generation_cache_envelope", .{ .wrap_out = true });

            const encoded = (encode.executeIn(scratch.allocator(), &.{
                .directory = self.directory,
                .compiler = &self.compiler_hex,
                .key = &key,
                .source = source,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            }) orelse return false;

            break :generated zx.columns.view(Frame, encoded);
        };

        var file = try std.Io.Dir.cwd().createFileAtomic(self.io, frame.path, .{ .make_path = true, .replace = true });

        defer file.deinit(self.io);

        var writer = file.file.writerStreaming(self.io, &.{});
        var parts = frame.chunks[0..2].*;

        writer.interface.writeVecAll(&parts) catch return writer.err.?;

        try file.replace(self.io);

        return true;
    }
};

pub const Fingerprint = struct {
    const ir = @import("zx").ir;
    const Names = @import("genz").zx.modules.Names;
    const Uniqueness = @import("genz").zx.function_analysis.Uniqueness;
    const Facts = @import("genz").zx.modules.Analysis;
    pub const Unit = @import("genz").zx.modules.Unit;
    const Identity = struct { name: ?[]const u8 = null, digest: [32]u8 };

    pub fn createAnalyzed(scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis, public_members: []const @import("genz").zx.modules.PublicMember) std.mem.Allocator.Error![32]u8 {
        return (try identify(scratch, program, names, unit, facts, public_members)).digest;
    }
    pub fn identify(scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis, public_members: []const @import("genz").zx.modules.PublicMember) std.mem.Allocator.Error!Identity {
        return Source.identify(scratch, null, &program, names, unit, &facts, public_members);
    }
    pub fn identifyWithScratch(allocator: std.mem.Allocator, scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis, public_members: []const @import("genz").zx.modules.PublicMember) std.mem.Allocator.Error!Identity {
        return Source.identify(allocator, scratch, &program, names, unit, &facts, public_members);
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
        fn identify(allocator: std.mem.Allocator, scratch_backing: ?std.mem.Allocator, program: *const ir.Program, names: Names, unit: Unit, facts: *const Facts, public_members: []const @import("genz").zx.modules.PublicMember) std.mem.Allocator.Error!Identity {
            var arena = if (scratch_backing == null) std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator) else undefined;

            defer if (scratch_backing == null) arena.deinit();

            var buffer: [8192]u8 = undefined;
            var local = std.heap.BufferFirstAllocator.init(&buffer, scratch_backing orelse arena.allocator());
            const scratch = local.allocator();
            const rule = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationFingerprint", "generation_fingerprint");
            const function_rule = zx.facade.Operation(@import("generated_compiler_facade"), "GenerationKeyFunction", "generation_key_function");
            const Input = std.meta.Child(rule.Input);
            const EntryData = std.meta.Child(@typeInfo(@FieldType(Input, "entry")).optional.child);
            const Members = std.meta.Child(@FieldType(EntryData, "members"));
            const keys = facts.value.state.keys;
            const exports = zx.memory.borrowNamedRows("type_id", program.exports);
            const members = zx.memory.borrowNamedRows("function", public_members);
            const constants = @import("frontend").ConstantRows.borrow(program.constant_exports);
            const flags = if (unit == .entry) flagView(facts.entry_flags) else undefined;
            const functions = zx.columns.columns(std.meta.Child(@FieldType(Input, "functions")), program.functions);
            const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "table")), program.types);
            const Plan = std.meta.Child(@FieldType(Input, "plan"));

            const selected_plan = switch (unit) {
                .entry => plan(Plan, facts.uniqueness.entry),
                .function, .regular => |id| plan(Plan, facts.uniqueness.functions[@backingInt(id)]),
                .types => Plan{ .flags = &.{}, .transfers = &.{}, .slot_first = &.{}, .keys = &.{}, .paths = &.{}, .rows = null },
            };

            const input: Input = .{
                .unit = @fromBackingInt(@backingInt(std.meta.activeTag(unit))),
                .file = program.file_name,
                .version = program.version,
                .index = switch (unit) {
                    .function, .regular => |id| @backingInt(id),
                    else => 0,
                },
                .prefix = &.{ .key_count = keys.len, .keys = std.mem.sliceAsBytes(keys), .names = names.types },
                .modules = zx.columns.pointer(@FieldType(Input, "modules"), &program.native_modules),
                .functions = &functions,
                .table = &table,
                .names = names.functions,
                .effects = &zx.columns.view(std.meta.Child(@FieldType(Input, "effects")), facts),
                .value = &zx.columns.view(std.meta.Child(@FieldType(Input, "value")), facts.value),
                .plan = &selected_plan,
                .entry = if (unit == .entry) &.{
                    .input_type = @backingInt(program.input_type),
                    .output_type = @backingInt(program.output_type),
                    .symbols = zx.columns.pointer(@FieldType(EntryData, "symbols"), &program.symbols),
                    .expressions = zx.columns.pointer(@FieldType(EntryData, "expressions"), &program.expressions),
                    .control = zx.columns.pointer(@FieldType(EntryData, "control"), program.body.control),
                    .root = if (program.body.root) |id| @backingInt(id) else null,
                    .exports = zx.columns.pointer(@FieldType(EntryData, "exports"), &exports),
                    .constants = &constants.view(std.meta.Child(@FieldType(EntryData, "constants"))),
                    .contracts = zx.columns.pointer(@FieldType(EntryData, "contracts"), &program.contracts),
                    .stores = zx.columns.pointer(@FieldType(EntryData, "stores"), &program.stores),
                    .mode = @fromBackingInt(@backingInt(program.store_mode)),
                    .type_only = program.type_only,
                    .entry_flags = &flags,
                    .members = &.{
                        .count = members.count,
                        .members = zx.columns.pointer(@FieldType(Members, "members"), &members),
                        .word_width = @sizeOf(usize),
                        .little_endian = @import("builtin").cpu.arch.endian() == .little,
                    },
                } else null,
            };

            const identity = (switch (unit) {
                .entry, .types => zx.columns.invoke(rule.executeIn, scratch, &input),
                .function, .regular => zx.columns.invoke(function_rule.executeIn, scratch, &input),
            }) catch |err| return switch (@as(anyerror, err)) {
                error.OutOfMemory => error.OutOfMemory,
                else => std.debug.panic("generation fingerprint failed: {s}", .{@errorName(err)}),
            };

            // Ordinary function names borrow names.functions; formatted names borrow the temporary arena.
            const name = if (unit == .function) identity.name else try allocator.dupe(u8, identity.name);

            return .{ .name = name, .digest = identity.digest[0..32].* };
        }
    };
};
