const std = @import("std");
const generated_parser = @import("parser_options").generated_parser;
const lookup = if (generated_parser) @import("generated_generation_cache_lookup") else void;
const Route = if (generated_parser) lookup.Output else enum { Held, Stored, Missing };
const writer_rule = if (generated_parser) @import("generated_run_generation_cache_writer") else void;
const WriterMode = if (generated_parser) @FieldType(std.meta.Child(writer_rule.Input), "mode") else enum { Wait, Synchronous, Background };

const WriterAction = if (generated_parser)
    @FieldType(std.meta.Child(WriterEffects.Store), "action")

else
    enum { Idle, Join, Drain, Spawn };

const WriterPlan = struct {
    finish: WriterAction,
    start: WriterAction,
};

const resident = if (generated_parser) @import("generated_generation_cache_resident") else void;

const Resident = struct {
    action: if (generated_parser) @FieldType(Result(resident), "action") else enum { Reuse, Open, Replace },
    record_trace: bool,
};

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
    const entry = self.entries.getPtr(name);
    const cached = if (entry) |value| &value.key else null;

    switch (fetchRoute(cached, &key, self.storage != null)) {
        .Held => return .{ .source = entry.?.source, .kind = .held },
        .Missing => return .{},
        .Stored => {},
    }

    const source = self.storage.?.read(self.sourceAllocator(owner), key) catch |err| switch (err) {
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
    try self.putOwned(name, key, source, .shared);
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

    if (comptime generated_parser) {
        const input: std.meta.Child(writer_rule.Input) = .{
            .mode = mode,
            .active = active,
            .threaded = self.writer != null,
            .waiting = waiting,
        };

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        var operation: WriterEffects.Store = &.{ .action = .Idle, .finishing = false };
        var effects: WriterEffects = .{ .cache = self, .store_0 = &operation };

        return writer_rule.executeIn(scratch.allocator(), &input, &effects) catch unreachable;
    }

    const plan = seedSchedule(mode, active, self.writer != null, waiting);

    self.completeWrites(plan.finish);
    self.startWriter(plan.start);
}

const WriterEffects = struct {
    const Store = std.meta.Child(@FieldType(writer_rule.zx_pending, "store_0"));
    cache: *Self,
    store_0: *Store,
    pub fn commit(self: *WriterEffects, pending: writer_rule.zx_pending) error{}!void {
        const operation = pending.store_0 orelse return;

        if (operation.finishing) {
            self.cache.completeWrites(operation.action);
        } else {
            self.cache.startWriter(operation.action);
        }

        self.store_0.* = operation;
    }
};

fn startWriter(self: *Self, action: WriterAction) void {
    switch (action) {
        .Idle => {},
        .Drain => self.startWrites(false),
        .Spawn => self.startWrites(true),
        .Join => unreachable,
    }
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
        if (comptime generated_parser) {
            self.publishWrites();
        } else {
            for (self.writing.queue.records.items) |item| {
                if (item.retired) self.sourceAllocator(item.owner).free(item.source);
            }
        }
    }

    self.writing.queue.records.deinit(self.allocator);

    self.writing = .{};
}

fn publishWrites(self: *Self) void {
    const rule = @import("generated_generation_cache_write_publication");
    const Input = std.meta.Child(rule.Input);
    const records = self.writing.queue.records.items;
    const flags = memory.borrowReadColumn(bool, "retired", records);
    var input: Input = .{ .flags = @ptrCast(&flags), .first = 0, .count = records.len };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    while (rule.executeIn(fixed.allocator(), &input) catch unreachable) |row| {
        const item = records[@intCast(row)];

        self.sourceAllocator(item.owner).free(item.source);

        input.first = row + 1;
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
    collectWrites(writing, batch.written[0..participants], batch.failures[0..participants]);

    const code = batch.last_io_error[0];

    if (code != 0) writing.last_io_error = @errorFromInt(@as(u16, @intCast(code)));
}

fn collectWrites(writing: *Writing, written: []const u64, failures: []const u64) void {
    if (comptime !@import("parser_options").generated_parser) {
        for (written, failures) |count, errors| {
            writing.written += @intCast(count);
            writing.io_errors += @intCast(errors);
        }

        return;
    }

    const summary = @import("generated_generation_cache_write_results");
    const input: std.meta.Child(summary.Input) = .{ .written = written, .failures = failures };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    const totals = zx.columns.invoke(summary.executeValue, fixed.allocator(), &input) catch unreachable;
    writing.written += @intCast(totals.written);
    writing.io_errors += @intCast(totals.failures);
}

const writers = 8;

/// Holds disk-backed analyses until flushMemo. A resident caller also keeps the visit trace for its next request.
pub fn keepMemo(self: *Self) std.mem.Allocator.Error!?*Memo {
    if (self.memo == null) {
        self.memo = try loadMemo(self, self.allocator);

        if (self.memo) |*memo| memo.record_trace = true;
    }

    self.keeps_memo = true;

    return if (self.memo) |*memo| memo else null;
}

/// Writes the memo this cache keeps to storage, so later generations in other processes reuse it.
pub fn flushMemo(self: *Self) std.mem.Allocator.Error!void {
    if (self.memo) |*memo| try saveMemo(self, self.allocator, memo);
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

const RecordPublication = struct {
    const rule = @import("generated_store_generation_cache_record");
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    record: Record,
    previous: ?*const Entry,
    queued: Unwritten,
    store_0: *Store,
    pub fn commit(self: *RecordPublication, pending: rule.zx_pending) std.mem.Allocator.Error!void {
        const operation = pending.store_0 orelse return;
        const cache = self.record.cache;

        switch (operation.step) {
            .Finish => cache.completeWrites(operation.finish),
            .Release => {
                const entry = self.previous.?;

                cache.sourceAllocator(entry.owner).free(entry.source);
            },
            .Publish => {
                const appended: ?usize = if (operation.append) |row| @intCast(row) else null;

                try self.record.write(appended);

                if (operation.retire) |row| {
                    cache.unwritten.records.items[@intCast(row)].retired = true;
                    cache.unwritten.has_retired = true;
                }

                if (appended != null) cache.unwritten.records.appendAssumeCapacity(self.queued);
            },
        }

        self.store_0.* = operation;
    }
};

fn store(self: *Self, name: []const u8, value: Entry, enqueue: bool) std.mem.Allocator.Error!void {
    const found = self.entries.position(name);
    const previous = if (found.row) |row| &self.entries.values.items[row] else null;
    const binding: Record = .{ .cache = self, .name = name, .found = found, .value = value };
    const queued: Unwritten = .{ .key = value.key, .source = value.source, .owner = value.owner };

    if (comptime generated_parser) {
        if (self.storage != null and enqueue) try self.unwritten.records.ensureUnusedCapacity(self.allocator, 1);

        const rule = RecordPublication.rule;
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

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, self.allocator);
        var arena = std.heap.ArenaAllocator.init(scratch.allocator());

        defer arena.deinit();

        var operation: RecordPublication.Store = &.{ .step = .Publish, .finish = .Idle, .append = null, .retire = null };
        var effects: RecordPublication = .{ .record = binding, .previous = previous, .queued = queued, .store_0 = &operation };

        return rule.executeIn(arena.allocator(), &input, &effects) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }

    const prior: ?Previous = if (previous) |entry| if (entry.pending) |row| .{ .pending = row, .source = entry.source } else null else null;
    const plan = replaceSeed(prior, self.unwritten.records.items, self.storage != null, enqueue);

    if (plan.append != null) try self.unwritten.records.ensureUnusedCapacity(self.allocator, 1);

    self.finishWriting();

    if (previous) |entry| {
        if (plan.retire) |row| {
            self.unwritten.records.items[row].retired = true;
            self.unwritten.has_retired = true;
        } else {
            self.sourceAllocator(entry.owner).free(entry.source);
        }
    }

    try binding.write(plan.append);
    if (plan.append != null) self.unwritten.records.appendAssumeCapacity(queued);
}

pub fn residentPlan(existing: ?[]const u8, path: []const u8, keep_trace: bool) Resident {
    if (comptime !generated_parser) {
        const action: @FieldType(Resident, "action") = if (existing) |old| if (std.mem.eql(u8, old, path)) .Reuse else .Replace else .Open;

        return .{ .action = action, .record_trace = keep_trace };
    }

    const input: valueType(resident.Input) = .{ .existing = existing, .path = path, .resident = keep_trace };
    var buffer: [128]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const plan = zx.columns.invoke(resident.executeValue, scratch.allocator(), &input) catch unreachable;

    return .{ .action = plan.action, .record_trace = plan.record_trace };
}

fn fetchRoute(cached: ?*const [32]u8, key: *const [32]u8, storage: bool) Route {
    if (comptime !generated_parser) {
        if (cached) |old| if (std.mem.eql(u8, old, key)) return .Held;

        return if (storage) .Stored else .Missing;
    }

    const input: valueType(lookup.Input) = .{ .resident = if (cached) |old| old else null, .key = key, .storage = storage };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(lookup.executeValue, fixed.allocator(), &input) catch unreachable;
}

fn Result(comptime entry: type) type {
    return @typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload;
}

fn valueType(comptime Input: type) type {
    return if (@typeInfo(Input) == .pointer) std.meta.Child(Input) else Input;
}

const Previous = struct { pending: usize, source: []const u8 };
const Replacement = struct { append: ?usize, retire: ?usize };

fn replaceSeed(previous: ?Previous, queue: anytype, persistent: bool, needs_write: bool) Replacement {
    return .{
        .append = if (persistent and needs_write) queue.len else null,
        .retire = if (previous) |old| blk: {
            if (old.pending >= queue.len) break :blk null;

            const item = queue[old.pending].source;

            break :blk if (item.ptr == old.source.ptr and item.len == old.source.len) old.pending else null;
        } else null,
    };
}

fn seedSchedule(mode: WriterMode, active: bool, threaded: bool, waiting: bool) WriterPlan {
    return .{
        .finish = if (threaded) .Join else if (active) .Drain else .Idle,
        .start = if (waiting) switch (mode) {
            .Wait => .Idle,
            .Synchronous => .Drain,
            .Background => .Spawn,
        } else .Idle,
    };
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
    const storage = (cache orelse return null).storage orelse return null;
    var memo = Memo.init(allocator, true);

    memo.record_trace = false;

    errdefer memo.deinit();

    const bytes = storage.read(allocator, memo_key) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    } orelse return memo;

    defer allocator.free(bytes);

    try memo.load(bytes);

    return memo;
}

/// Keeps the analyses this build used for the next one; a failed write only costs that build its reuse.
pub fn saveMemo(cache: ?*Self, allocator: std.mem.Allocator, memo: *const Memo) std.mem.Allocator.Error!void {
    const storage = (cache orelse return).storage orelse return;

    if (!memo.stale()) return;

    const bytes = try memo.save(allocator);

    defer allocator.free(bytes);

    _ = storage.write(allocator, memo_key, bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {},
    };
}

const Storage = struct {
    const stack_capacity = 256;
    const path_capacity = 512;
    io: std.Io,
    directory: []const u8,
    compiler_hex: [64]u8,
    pub fn read(self: Storage, allocator: std.mem.Allocator, key: [32]u8) !?[]u8 {
        const key_hex = std.fmt.bytesToHex(key, .lower);
        var path_buffer: [path_capacity]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);
        var scratch = std.heap.BufferFirstAllocator.init(&path_buffer, arena.allocator());

        defer arena.deinit();

        const path = try self.filePath(scratch.allocator(), &key_hex);

        const file = std.Io.Dir.cwd().openFile(self.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };

        defer file.close(self.io);

        const total = try file.length(self.io);

        if (comptime generated_parser) {
            const constants = @import("generated_generation_cache_constants").@"zx.constants";
            const layout = @import("generated_generation_cache_layout");
            const inspect = @import("generated_generation_cache_inspect");

            comptime std.debug.assert(constants.marker.len == constants.marker_width);

            var empty = std.heap.FixedBufferAllocator.init(&.{});
            const fixed = empty.allocator();
            const checked = layout.executeValue(fixed, .{ .size = total, .reading = true }) catch unreachable;

            if (!checked.accepted) return error.InvalidCache;

            var recorded: [constants.header_width]u8 = undefined;

            if (try file.readPositionalAll(self.io, &recorded, 0) != recorded.len) return error.InvalidCache;

            const valid = inspect.executeValue(fixed, &.{
                .header = &recorded,
                .compiler = &self.compiler_hex,
                .key = &key_hex,
                .payload_size = checked.payload_size,
            }) catch unreachable;

            if (!valid) return error.InvalidCache;

            return try self.readPayload(allocator, file, @intCast(checked.payload_size), recorded.len);
        }

        var buffer: [stack_capacity]u8 = undefined;
        const expected = self.seedHeader(&buffer, &key_hex, total, true) orelse return error.InvalidCache;
        var received: [stack_capacity]u8 = undefined;
        const recorded = received[0..expected.bytes.len];

        if (try file.readPositionalAll(self.io, recorded, 0) != recorded.len) return error.InvalidCache;
        if (!std.mem.eql(u8, recorded, expected.bytes)) return error.InvalidCache;

        return try self.readPayload(allocator, file, expected.payload_size, recorded.len);
    }
    fn readPayload(self: Storage, allocator: std.mem.Allocator, file: std.Io.File, size: usize, offset: usize) ![]u8 {
        const source = try allocator.alloc(u8, size);

        errdefer allocator.free(source);

        if (try file.readPositionalAll(self.io, source, offset) != source.len) return error.InvalidCache;

        return source;
    }
    pub fn write(self: Storage, allocator: std.mem.Allocator, key: [32]u8, source: []const u8) !bool {
        const Frame = struct { path: []const u8, header: []const u8 };
        const key_hex = std.fmt.bytesToHex(key, .lower);
        var seed_buffer: [if (generated_parser) 0 else stack_capacity]u8 = undefined;
        var frame_buffer: [if (generated_parser) 2048 + path_capacity else path_capacity]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);
        var scratch = std.heap.BufferFirstAllocator.init(&frame_buffer, arena.allocator());

        defer arena.deinit();

        const frame: Frame = if (comptime generated_parser) generated: {
            const encode = @import("generated_generation_cache_envelope");

            const encoded = (encode.executeIn(scratch.allocator(), &.{
                .directory = self.directory,
                .compiler = &self.compiler_hex,
                .key = &key_hex,
                .size = source.len,
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            }) orelse return false;

            break :generated .{ .path = encoded.path, .header = encoded.header };
        } else seed: {
            const header = self.seedHeader(&seed_buffer, &key_hex, source.len, false) orelse return false;

            break :seed .{ .path = try self.filePath(scratch.allocator(), &key_hex), .header = header.bytes };
        };

        const directory = std.Io.Dir.cwd();

        const file = directory.createFile(self.io, frame.path, .{}) catch |err| switch (err) {
            error.FileNotFound => created: {
                try directory.createDirPath(self.io, self.directory);

                break :created try directory.createFile(self.io, frame.path, .{});
            },
            else => return err,
        };

        defer file.close(self.io);

        const header = frame.header;
        const written = try file.writeStreaming(self.io, header, &.{source}, 1);

        if (written < header.len) try file.writeStreamingAll(self.io, header[written..]);

        const payload_written = written -| header.len;

        try file.writeStreamingAll(self.io, source[payload_written..]);

        return true;
    }

    /// A record is written in place rather than through a temporary file and a rename, which cost more than the write
    /// itself. Every record of a key holds the same bytes, and the header holds the source length, so a record cut short
    /// or caught mid-write reads as invalid and is generated again.
    const SeedHeader = struct { bytes: []const u8, payload_size: usize };

    fn seedHeader(self: *const Storage, buffer: []u8, key: []const u8, size: u64, reading: bool) ?SeedHeader {
        const marker = "zxc.zig.source.v2\n";
        const header_size = marker.len + 2 * 65 + 17;
        const maximum_source = 64 * 1024 * 1024;

        if (reading and size < header_size) return null;

        const payload_size = if (reading) size - header_size else size;

        if (payload_size > maximum_source) return null;

        const bytes = std.fmt.bufPrint(buffer, marker ++ "{s}\n{s}\n{x:0>16}\n", .{ &self.compiler_hex, key, payload_size }) catch unreachable;

        return .{ .bytes = bytes, .payload_size = @intCast(payload_size) };
    }
    fn filePath(self: Storage, allocator: std.mem.Allocator, key: []const u8) std.mem.Allocator.Error![]const u8 {
        if (comptime !generated_parser) return std.fmt.allocPrint(allocator, "{s}/{s}.cache", .{ self.directory, key });

        const path = @import("generated_generation_cache_path");

        return path.executeIn(allocator, &.{ .directory = self.directory, .key = key });
    }
};

pub const Fingerprint = struct {
    const ir = @import("zx").ir;
    const Names = @import("genz").zx.modules.Names;
    const Hash = @import("zx").Sha256;
    const generated = @import("parser_options").generated_parser;
    const Uniqueness = @import("genz").zx.function_analysis.Uniqueness;
    const generated_plans = generated and @typeInfo(@FieldType(Uniqueness.Plan, "renewals")) == .@"struct";
    pub const Unit = @import("genz").zx.modules.Unit;

    hash: Hash,
    program: ir.Program,
    current_function: ?ir.FunctionId = null,
    names: Names,
    value_functions: []const bool,
    pure_functions: []const bool,
    local_functions: []const bool,
    io_functions: []const bool,
    process_functions: []const bool,
    task_functions: []const bool,
    uniqueness: @import("genz").zx.function_analysis.Uniqueness.Result,
    entry_flags: @import("genz").zx.function_analysis.Entry.Flags,
    /// A caller's signature lists the errors of the functions it calls, so a call covers the callee's set.
    errors: []const ?[]const []const u8,
    /// A loop that calls a function lowers in place only when the callee compares no aggregates by identity.
    identity_free: []const bool,
    fresh_outputs: []const bool,
    constructed_outputs: []const bool,
    state_plan: @import("genz").zx.state_value.Analysis,
    pub fn createAnalyzed(scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis) std.mem.Allocator.Error![32]u8 {
        var self = Fingerprint{
            .hash = Hash.init(.{}),
            .program = program,
            .names = names,
            .value_functions = facts.value.values,
            .pure_functions = facts.value.pure,
            .local_functions = facts.value.local,
            .io_functions = facts.io,
            .process_functions = facts.process,
            .task_functions = facts.tasks,
            .uniqueness = facts.uniqueness,
            .entry_flags = facts.entry_flags,
            .errors = facts.errors,
            .identity_free = facts.identity_free,
            .fresh_outputs = facts.fresh_outputs,
            .constructed_outputs = facts.constructed_outputs,
            .state_plan = facts.value.state,
        };

        return self.finish(scratch, unit);
    }
    fn finish(self: *Fingerprint, scratch: std.mem.Allocator, unit: Unit) std.mem.Allocator.Error![32]u8 {
        var pending: [8192]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(scratch);

        defer arena.deinit();

        var local = std.heap.BufferFirstAllocator.init(&pending, arena.allocator());
        const allocator = local.allocator();
        const program = &self.program;
        const value_functions = self.value_functions;

        if (comptime generated) {
            const value_function: ?bool = switch (unit) {
                .function, .regular => |id| value_functions[@backingInt(id)],
                else => null,
            };

            if (comptime !generated_plans) {
                if (unit != .types) self.update(try Source.header(allocator, unit, program.version, self.entry_flags, value_function));
            }
        } else {
            self.bytes("zxc.zig.input.v88");
            self.bytes(@tagName(unit));
            self.write(program.version);

            if (unit == .entry) self.write(self.entry_flags);
        }

        switch (unit) {
            .function, .regular => |id| {
                self.current_function = id;

                if (comptime !generated) self.write(value_functions[@backingInt(id)]);
                if (comptime !generated_plans) self.plan(self.uniqueness.functions[@backingInt(id)]);

                if (comptime generated) {
                    try Source.function(allocator, self, unit, @backingInt(id));
                } else {
                    self.write(program.functions.at(@backingInt(id)));
                }
            },
            .entry => {
                if (comptime !generated_plans) self.plan(self.uniqueness.entry);

                if (comptime generated) {
                    try Source.entry(allocator, self);
                } else {
                    self.write(.{
                        .file_name = program.file_name,
                        .input_type = program.input_type,
                        .output_type = program.output_type,
                        .symbols = program.symbols,
                        .expressions = program.expressions,
                        .body = program.body,
                        .exports = program.exports,
                        .contracts = program.contracts,
                        .stores = program.stores,
                        .store_mode = program.store_mode,
                        .type_only = program.type_only,
                    });

                    if (program.constant_exports.len != 0) self.write(program.constant_exports);
                }
            },
            .types => {
                if (comptime generated) {
                    try Source.types(allocator, self);
                } else {
                    self.typesSeed();
                }
            },
        }

        var result: [32]u8 = undefined;

        self.hash.final(&result);

        return result;
    }
    fn typesSeed(self: *Fingerprint) void {
        const program = &self.program;
        const keys = self.state_plan.keys;

        self.write(keys.len);

        for (keys) |key| self.update(&key);

        self.write(self.names.types);
        self.write(program.types);
        self.write(program.native_modules);

        var count: usize = 0;

        for (0..program.functions.count()) |function_row| {
            if (program.functions.at(function_row).external != null) count += 1;
        }

        self.write(count);

        for (0..program.functions.count()) |function_row| {
            const function = program.functions.at(function_row);

            if (function.external) |external| {
                self.write(.{ .input_type = function.input_type, .output_type = function.output_type, .external = external });
            }
        }
    }

    fn plan(self: *Fingerprint, value: Uniqueness.Plan) void {
        self.update(std.mem.sliceAsBytes(value.flags));
        self.bytes(std.mem.sliceAsBytes(value.transfers));
        self.bytes(std.mem.sliceAsBytes(value.slot_first));

        const renewals = value.renewalCount();

        self.write(renewals);

        for (0..renewals) |index| {
            const renewal = value.renewalAt(index);

            self.write(renewal.owner);
            self.write(renewal.path);
            self.write(renewal.value);
        }
    }
    fn write(self: *Fingerprint, value: anytype) void {
        const T = @TypeOf(value);

        if (T == @FieldType(ir.ExpressionRow, "span")) return;
        if (T == ir.ControlBody) return self.write(value.block());

        if (T == ir.Block or T == @FieldType(ir.StatementRow, "parallel") or T == @FieldType(@FieldType(ir.StatementRow, "destructure"), "symbols") or T == @FieldType(@FieldType(ir.StatementRow, "switch_stmt"), "cases")) {
            self.write(value.len);

            for (0..value.len) |index| self.write(value.at(index));

            return;
        }

        if (T == ir.ExpressionTable or T == ir.SymbolTable or T == ir.ContractTable or T == ir.NativeModuleTable or T == ir.NativeBindings) {
            self.write(value.count());

            for (0..value.count()) |index| self.write(value.at(index));

            return;
        }

        if (T == ir.TypeId) {
            self.bytes(self.names.types[@backingInt(value)]);
            self.update(&self.state_plan.keys[@backingInt(value)]);

            return;
        }

        if (T == ir.FunctionId) {
            if (self.current_function) |owner| self.write(@backingInt(value) < @backingInt(owner));

            self.bytes(self.names.functions[@backingInt(value)]);
            self.write(self.program.functions.at(@backingInt(value)).stores);
            self.write(self.value_functions[@backingInt(value)]);
            self.write(self.pure_functions[@backingInt(value)]);
            self.write(self.local_functions[@backingInt(value)]);
            self.write(self.io_functions[@backingInt(value)]);
            self.write(self.process_functions[@backingInt(value)]);
            self.write(self.task_functions[@backingInt(value)]);
            self.write(self.errors[@backingInt(value)]);
            self.write(self.identity_free[@backingInt(value)]);

            const function = self.program.functions.at(@backingInt(value));

            self.write(function.input_type);
            self.write(function.output_type);
            self.write(self.fresh_outputs[@backingInt(value)]);
            self.write(self.constructed_outputs[@backingInt(value)]);

            return;
        }

        if (T == ir.NativeModuleId) {
            const module = self.program.native_modules.at(@backingInt(value));

            return self.write(.{ .specifier = module.specifier, .identity = module.identity, .import_name = module.import_name, .type_namespace = module.type_namespace });
        }

        switch (@typeInfo(T)) {
            // The generator digest in each cache record already fixes these layouts, so fields go in by position and
            // union variants by tag.
            .@"struct" => |info| inline for (info.field_names) |field| self.write(@field(value, field)),
            .@"union" => switch (value) {
                inline else => |payload, tag| {
                    self.write(@backingInt(tag));
                    self.write(payload);
                },
            },
            .@"enum" => self.write(@backingInt(value)),
            .optional => {
                self.write(value != null);

                if (value) |child| self.write(child);
            },
            .pointer => |info| {
                if (info.size != .slice) @compileError("generation fingerprints require value data");
                if (info.child == u8) return self.bytes(value);

                self.write(value.len);

                for (value) |item| self.write(item);
            },
            .bool => self.update(&.{@intFromBool(value)}),
            .int => |info| {
                const Wide = if (info.signedness == .signed) i64 else u64;
                var encoded: [8]u8 = undefined;

                std.mem.writeInt(u64, &encoded, @bitCast(@as(Wide, value)), .little);
                self.update(&encoded);
            },
            .float => self.write(@as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(value))),
            .void => {},
            else => @compileError("unsupported generation fingerprint field"),
        }
    }
    fn bytes(self: *Fingerprint, value: []const u8) void {
        self.write(value.len);
        self.update(value);
    }

    fn update(self: *Fingerprint, value: []const u8) void {
        self.hash.update(value);
    }
    pub const Source = struct {
        const generating = @import("genz").zx.modules;

        pub fn header(allocator: std.mem.Allocator, unit: generating.Unit, version: u32, flags: Flags, value_function: ?bool) std.mem.Allocator.Error![]const u8 {
            const rule = @import("generated_generation_key_header");
            const encoded = flagBytes(flags);
            const input = headerView(std.meta.Child(rule.Input), unit, version, if (unit == .entry) &encoded else &.{}, value_function);

            return execute(rule, allocator, input);
        }
        fn planView(comptime Target: type, value: Uniqueness.Plan) Target {
            return .{
                .flags = std.mem.sliceAsBytes(value.flags),
                .transfers = std.mem.sliceAsBytes(value.transfers),
                .slot_first = std.mem.sliceAsBytes(value.slot_first),
                .keys = value.renewals.keys,
                .paths = value.renewals.paths,
            };
        }

        const Flags = generating.Analysis.Entry.Flags;
        const flag_fields = @typeInfo(Flags).@"struct".field_names;

        fn flagBytes(flags: Flags) [flag_fields.len]u8 {
            var result: [flag_fields.len]u8 = undefined;

            inline for (flag_fields, 0..) |field, index| {
                result[index] = @intFromBool(@field(flags, field));
            }

            return result;
        }
        fn headerView(comptime Target: type, unit: generating.Unit, version: u32, flags: []const u8, value: ?bool) Target {
            return .{
                .unit = @fromBackingInt(@backingInt(std.meta.activeTag(unit))),
                .version = version,
                .entry_flags = flags,
                .value_function = value,
            };
        }
        fn UnitPrefix(comptime Input: type) type {
            const Leading = std.meta.Child(@typeInfo(@FieldType(Input, "leading")).optional.child);

            return struct {
                const Borrowed = @This();

                head: std.meta.Child(@FieldType(Leading, "header")),
                plan: std.meta.Child(@FieldType(Leading, "plan")),
                fn view(self: *const Borrowed) Leading {
                    return .{ .header = &self.head, .plan = &self.plan };
                }
            };
        }
        pub fn function(allocator: std.mem.Allocator, state: *Fingerprint, unit: generating.Unit, index: usize) std.mem.Allocator.Error!void {
            const rule = @import("generated_generation_key_function");
            const Input = std.meta.Child(rule.Input);
            const Context = std.meta.Child(@FieldType(Input, "context"));
            const facts: Facts(Context) = .init(state);
            const context = facts.borrow();
            const program: *const zx.ir.Program = &state.program;
            const functions = zx.columns.columns(std.meta.Child(@FieldType(Input, "functions")), program.functions);
            const Leading = UnitPrefix(Input);

            const leading: Leading = if (generated_plans) .{
                .head = headerView(@FieldType(Leading, "head"), unit, program.version, &.{}, state.value_functions[index]),
                .plan = planView(@FieldType(Leading, "plan"), state.uniqueness.functions[index]),
            } else undefined;

            try stream(rule, allocator, &state.hash, .{
                .leading = if (generated_plans) &leading.view() else null,
                .context = &context,
                .functions = &functions,
                .modules = zx.columns.pointer(@FieldType(Input, "modules"), &program.native_modules),
                .index = index,
            });
        }
        pub fn entry(allocator: std.mem.Allocator, state: *Fingerprint) std.mem.Allocator.Error!void {
            const rule = @import("generated_generation_key_entry");
            const Input = std.meta.Child(rule.Input);
            const Context = std.meta.Child(@FieldType(Input, "context"));
            const Ports = std.meta.Child(@FieldType(Input, "ports"));
            const Exported = std.meta.Child(@FieldType(Input, "exported"));
            const facts: Facts(Context) = .init(state);
            const context = facts.borrow();
            const program: *const zx.ir.Program = &state.program;
            const view = zx.memory.borrowNamedRows("type_id", program.exports);

            const ports: Ports = .{
                .prefix = context.prefix,
                .file = program.file_name,
                .input_type = @backingInt(program.input_type),
                .output_type = @backingInt(program.output_type),
            };

            const exported: Exported = .{ .prefix = context.prefix, .rows = zx.columns.pointer(@FieldType(Exported, "rows"), &view), .count = view.count };
            const Leading = UnitPrefix(Input);
            const encoded = flagBytes(state.entry_flags);

            const leading: Leading = if (generated_plans) .{
                .head = headerView(@FieldType(Leading, "head"), .entry, program.version, &encoded, null),
                .plan = planView(@FieldType(Leading, "plan"), state.uniqueness.entry),
            } else undefined;

            try stream(rule, allocator, &state.hash, .{
                .leading = if (generated_plans) &leading.view() else null,
                .context = &context,
                .ports = &ports,
                .exported = &exported,
                .contracts = zx.columns.pointer(@FieldType(Input, "contracts"), &program.contracts),
                .stores = zx.columns.pointer(@FieldType(Input, "stores"), &program.stores),
                .symbols = zx.columns.pointer(@FieldType(Input, "symbols"), &program.symbols),
                .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
                .control = zx.columns.pointer(@FieldType(Input, "control"), program.body.control),
                .root = if (program.body.root) |id| @backingInt(id) else null,
                .mode = @fromBackingInt(@backingInt(program.store_mode)),
                .type_only = program.type_only,
            });

            try constants(allocator, &state.hash, context.prefix, program.constant_exports);
        }
        fn constants(allocator: std.mem.Allocator, hash: *zx.Sha256, prefix: anytype, source: []const zx.ir.Constant) std.mem.Allocator.Error!void {
            if (source.len == 0) return;

            const rule = @import("generated_generation_key_constants");
            const Input = std.meta.Child(rule.Input);
            const Values = std.meta.Child(@FieldType(Input, "values"));
            const Literal = std.meta.Child(std.meta.Child(@FieldType(Values, "values")));
            const chunk_size = 32;
            var names: [chunk_size][]const u8 = undefined;
            var literals: [chunk_size]Literal = undefined;
            var pointers: [chunk_size]*const Literal = undefined;
            var remaining = source;
            var total: ?u64 = source.len;

            while (remaining.len > 0) {
                const count = @min(remaining.len, chunk_size);

                for (remaining[0..count], names[0..count], literals[0..count], pointers[0..count]) |row, *name, *literal, *pointer| {
                    name.* = row.name;
                    literal.* = zx.ir.Constant.borrow(Literal, row);
                    pointer.* = literal;
                }

                const values: Values = .{ .names = names[0..count], .values = pointers[0..count] };

                hash.update(try execute(rule, allocator, .{
                    .prefix = zx.columns.pointer(@FieldType(Input, "prefix"), prefix),
                    .values = &values,
                    .total = total,
                }));

                total = null;
                remaining = remaining[count..];
            }
        }
        fn Facts(comptime Context: type) type {
            return struct {
                const View = @This();
                const Prefix = std.meta.Child(@FieldType(Context, "prefix"));
                const Calls = std.meta.Child(@FieldType(Context, "calls"));
                prefix: Prefix,
                calls: Calls,
                fn init(state: anytype) View {
                    const functions = &state.program.functions;

                    return .{
                        .prefix = .{
                            .key_count = state.state_plan.keys.len,
                            .keys = std.mem.sliceAsBytes(state.state_plan.keys),
                            .names = state.names.types,
                        },
                        .calls = .{
                            .owner = if (state.current_function) |id| @backingInt(id) else null,
                            .names = state.names.functions,
                            .stores = zx.columns.slice(@FieldType(Calls, "stores"), functions.stores),
                            .input_types = functions.input_types,
                            .output_types = functions.output_types,
                            .errors = state.errors,
                            .value = state.value_functions,
                            .pure = state.pure_functions,
                            .local = state.local_functions,
                            .io = state.io_functions,
                            .process = state.process_functions,
                            .tasks = state.task_functions,
                            .identity_free = state.identity_free,
                            .fresh = state.fresh_outputs,
                            .constructed = state.constructed_outputs,
                        },
                    };
                }
                fn borrow(self: *const View) Context {
                    return .{ .prefix = &self.prefix, .calls = &self.calls };
                }
            };
        }
        pub fn types(allocator: std.mem.Allocator, state: *Fingerprint) std.mem.Allocator.Error!void {
            const rule = @import("generated_generation_key_types");
            const Input = std.meta.Child(rule.Input);
            const Prefix = std.meta.Child(@FieldType(Input, "prefix"));
            const Table = std.meta.Child(@FieldType(Input, "table"));
            const program: *const zx.ir.Program = &state.program;
            const keys = state.state_plan.keys;
            const prefix: Prefix = .{ .key_count = keys.len, .keys = std.mem.sliceAsBytes(keys), .names = state.names.types };
            const header_input = headerView(std.meta.Child(@FieldType(Input, "header")), .types, program.version, &.{}, null);
            const table = zx.ir.TypeTable.borrow(Table, program.types);
            const functions = zx.columns.columns(std.meta.Child(@FieldType(Input, "functions")), program.functions);

            try stream(rule, allocator, &state.hash, .{
                .header = &header_input,
                .prefix = &prefix,
                .table = &table,
                .modules = zx.columns.pointer(@FieldType(Input, "modules"), &program.native_modules),
                .functions = &functions,
            });
        }
        pub fn members(allocator: std.mem.Allocator, digest: *const [32]u8, rows: []const generating.PublicMember, names: []const []const u8) std.mem.Allocator.Error![32]u8 {
            const rule = @import("generated_generation_key_members");
            const view = zx.memory.borrowNamedRows("function", rows);

            const out = try execute(rule, allocator, .{
                .digest = digest,
                .count = rows.len,
                .members = @ptrCast(&view),
                .names = names,
                .word_width = @sizeOf(usize),
                .little_endian = @import("builtin").cpu.arch.endian() == .little,
            });

            std.debug.assert(out.len == 32);

            return out[0..32].*;
        }
        fn stream(comptime rule: type, allocator: std.mem.Allocator, hash: *Hash, input: std.meta.Child(rule.Input)) std.mem.Allocator.Error!void {
            const parts = rule.executeIn(allocator, &input) catch |err| return fingerprintFailure(err);

            for (parts) |part| hash.update(part);
        }
        fn execute(comptime rule: type, allocator: std.mem.Allocator, input: std.meta.Child(rule.Input)) std.mem.Allocator.Error![]const u8 {
            return zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| return fingerprintFailure(err);
        }
        fn fingerprintFailure(err: anyerror) std.mem.Allocator.Error {
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                else => std.debug.panic("generation fingerprint failed: {s}", .{@errorName(err)}),
            };
        }
    };
};
