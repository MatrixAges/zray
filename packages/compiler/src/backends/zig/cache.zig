const std = @import("std");
const Storage = @import("cache/storage.zig");
const generated_parser = @import("parser_options").generated_parser;
const lookup = if (generated_parser) @import("generated_generation_cache_lookup") else void;
const Route = if (generated_parser) lookup.Output else enum { Held, Stored, Missing };
const writer_rule = if (generated_parser) @import("generated_run_generation_cache_writer") else void;
const WriterMode = if (generated_parser) @FieldType(std.meta.Child(writer_rule.Input), "mode") else enum { Wait, Synchronous, Background };

const WriterPlan = if (generated_parser) Result(writer_rule) else struct {
    finish: SeedAction,
    start: SeedAction,
    const SeedAction = enum { Idle, Join, Drain, Spawn };
};

const WriterAction = @FieldType(WriterPlan, "finish");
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

    const plan: WriterPlan = if (comptime generated_parser) generated: {
        const input: std.meta.Child(writer_rule.Input) = .{
            .mode = mode,
            .active = active,
            .threaded = self.writer != null,
            .waiting = waiting,
        };

        var fixed = std.heap.FixedBufferAllocator.init(&.{});

        break :generated zx.columns.invoke(writer_rule.executeValue, fixed.allocator(), &input) catch unreachable;
    } else seedSchedule(mode, active, self.writer != null, waiting);

    self.completeWrites(plan.finish);

    switch (plan.start) {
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

fn store(self: *Self, name: []const u8, value: Entry, enqueue: bool) std.mem.Allocator.Error!void {
    const found = self.entries.position(name);
    const previous = if (found.row) |row| &self.entries.values.items[row] else null;
    const binding: Record = .{ .cache = self, .name = name, .found = found, .value = value };
    const queued: Unwritten = .{ .key = value.key, .source = value.source, .owner = value.owner };

    if (comptime generated_parser) {
        if (self.storage != null and enqueue) try self.unwritten.records.ensureUnusedCapacity(self.allocator, 1);

        const rule = @import("generated_store_generation_cache_record");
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

        var fixed = std.heap.FixedBufferAllocator.init(&.{});
        const outcome = zx.columns.invoke(rule.executeValue, fixed.allocator(), &input) catch unreachable;

        self.completeWrites(outcome.finish);

        if (outcome.release) {
            const entry = previous.?;

            self.sourceAllocator(entry.owner).free(entry.source);
        }

        const pending: ?usize = if (outcome.append) |row| @intCast(row) else null;

        try binding.write(pending);

        if (outcome.retire) |row| {
            self.unwritten.records.items[@intCast(row)].retired = true;

            self.unwritten.has_retired = true;
        }

        if (pending != null) self.unwritten.records.appendAssumeCapacity(queued);

        return;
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
