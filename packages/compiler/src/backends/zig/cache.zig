const std = @import("std");
const generated_parser = @import("parser_options").generated_parser;
const lookup = if (generated_parser) @import("generated_generation_cache_lookup") else void;
const Route = if (generated_parser) lookup.Output else enum { Held, Stored, Missing };
const writer_rule = if (generated_parser) @import("generated_run_generation_cache_writer") else void;
const WriterMode = if (generated_parser) @FieldType(std.meta.Child(writer_rule.Input), "mode") else enum { Wait, Synchronous, Background };

const WriterAction = if (generated_parser)
    @FieldType(std.meta.Child(writer_rule.Output), "finish")

else
    enum { Idle, Join, Drain, Spawn };

const WriterPlan = if (generated_parser) std.meta.Child(writer_rule.Output) else struct {
    finish: WriterAction,
    start: WriterAction,
};

const resident = if (generated_parser) @import("generated_generation_cache_resident") else void;

const Resident = if (generated_parser) Result(resident) else struct {
    action: enum { Reuse, Open, Replace },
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

    const plan = if (comptime generated_parser) schedule: {
        const input: std.meta.Child(writer_rule.Input) = .{
            .mode = mode,
            .active = active,
            .threaded = self.writer != null,
            .waiting = waiting,
        };

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        break :schedule (writer_rule.executeIn(scratch.allocator(), &input) catch unreachable).*;
    } else seedSchedule(mode, active, self.writer != null, waiting);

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
    var input: Input = .{ .flags = @ptrCast(&flags), .first = 0, .count = records.len, .capacity = 32 };
    var buffer: [4096]u8 = undefined;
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

    const last_error: ?u32 = if (comptime generated_parser) totals: {
        const summary = @import("generated_generation_cache_write_results");
        const input: std.meta.Child(summary.Input) = .{ .written = written, .failures = failures, .last_error = code };
        var fixed = std.heap.FixedBufferAllocator.init(&.{});
        const result = zx.columns.invoke(summary.executeValue, fixed.allocator(), &input) catch unreachable;
        writing.written += @intCast(result.written);
        writing.io_errors += @intCast(result.failures);

        break :totals result.last_error;
    } else totals: {
        for (written, failures) |count, errors| {
            writing.written += @intCast(count);
            writing.io_errors += @intCast(errors);
        }

        break :totals if (code != 0) code else null;
    };

    if (last_error) |failure| writing.last_io_error = @errorFromInt(@as(u16, @intCast(failure)));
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
    const previous = if (found.row) |row| self.entries.values.items[row] else null;
    const binding: Record = .{ .cache = self, .name = name, .found = found, .value = value };
    const queued: Unwritten = .{ .key = value.key, .source = value.source, .owner = value.owner };

    const plan = if (comptime generated_parser) generated: {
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

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        break :generated (rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        }).*;
    } else seed: {
        const prior: ?Previous = if (previous) |entry| if (entry.pending) |row| .{ .pending = row, .source = entry.source } else null else null;

        break :seed replaceSeed(prior, self.unwritten.records.items, self.storage != null, enqueue);
    };

    if (plan.append != null) try self.unwritten.records.ensureUnusedCapacity(self.allocator, 1);
    if (comptime generated_parser) self.completeWrites(plan.finish) else self.finishWriting();
    try binding.write(if (plan.append) |row| @intCast(row) else null);

    if (plan.retire) |row| {
        self.unwritten.records.items[@intCast(row)].retired = true;

        self.unwritten.has_retired = true;
    } else if (previous) |entry| self.sourceAllocator(entry.owner).free(entry.source);

    if (plan.append != null) self.unwritten.records.appendAssumeCapacity(queued);
}

pub fn residentPlan(existing: ?[]const u8, path: []const u8, keep_trace: bool) Resident {
    if (comptime !generated_parser) {
        const action: @FieldType(Resident, "action") = if (existing) |old| if (std.mem.eql(u8, old, path)) .Reuse else .Replace else .Open;

        return .{ .action = action, .record_trace = keep_trace };
    }

    const input: std.meta.Child(resident.Input) = .{ .existing = existing, .path = path, .resident = keep_trace };
    var buffer: [128]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return zx.columns.invoke(resident.executeValue, scratch.allocator(), &input) catch unreachable;
}

fn fetchRoute(cached: ?*const [32]u8, key: *const [32]u8, storage: bool) Route {
    if (comptime !generated_parser) {
        if (cached) |old| if (std.mem.eql(u8, old, key)) return .Held;

        return if (storage) .Stored else .Missing;
    }

    const input: std.meta.Child(lookup.Input) = .{ .resident = if (cached) |old| old else null, .key = key, .storage = storage };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(lookup.executeValue, fixed.allocator(), &input) catch unreachable;
}

fn Result(comptime entry: type) type {
    return @typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload;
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
    const seed_marker = "zxc.zig.source.v2\n";
    const seed_header_width = seed_marker.len + 2 * 65 + 17;

    const header_width = if (generated_parser) width: {
        const constants = @import("generated_generation_cache_constants").@"zx.constants";

        std.debug.assert(constants.marker.len == constants.marker_width);

        break :width constants.header_width;
    } else seed_header_width;
    io: std.Io,
    directory: []const u8,
    compiler_hex: [64]u8,
    pub fn read(self: Storage, allocator: std.mem.Allocator, key: [32]u8) !?[]u8 {
        var path_buffer: [path_capacity + if (generated_parser) 256 else 0]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);
        var scratch = std.heap.BufferFirstAllocator.init(&path_buffer, arena.allocator());

        defer arena.deinit();

        const seed_key = if (comptime generated_parser) {} else std.fmt.bytesToHex(key, .lower);

        const location = if (comptime generated_parser) try @import("generated_generation_cache_path").executeIn(
            scratch.allocator(),
            &.{ .directory = self.directory, .key = &key },
        ) else {};

        const path = if (comptime generated_parser) location.path else try std.fmt.allocPrint(scratch.allocator(), "{s}/{s}.cache", .{ self.directory, &seed_key });

        const file = std.Io.Dir.cwd().openFile(self.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };

        defer file.close(self.io);

        const total = try file.length(self.io);
        var seed_buffer: [if (generated_parser) 0 else seed_header_width]u8 = undefined;
        const expected = if (comptime generated_parser) {} else self.seedHeader(&seed_buffer, &seed_key, total, true) orelse return error.InvalidCache;
        var recorded: [header_width]u8 = undefined;
        const length = try file.readPositionalAll(self.io, &recorded, 0);

        const size: usize = if (comptime generated_parser) checked: {
            const inspect = @import("generated_generation_cache_inspect");
            var empty = std.heap.FixedBufferAllocator.init(&.{});

            const payload = (inspect.executeValue(empty.allocator(), &.{
                .header = recorded[0..length],
                .compiler = &self.compiler_hex,
                .key = location.key,
                .size = total,
            }) catch unreachable) orelse return error.InvalidCache;

            break :checked @intCast(payload);
        } else checked: {
            if (!std.mem.eql(u8, recorded[0..length], expected.bytes)) return error.InvalidCache;

            break :checked expected.payload_size;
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
        var seed_buffer: [if (generated_parser) 0 else stack_capacity]u8 = undefined;
        var seed_parts: [if (generated_parser) 0 else 2][]const u8 = undefined;
        var frame_buffer: [if (generated_parser) 2048 + path_capacity else path_capacity]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(allocator);
        var scratch = std.heap.BufferFirstAllocator.init(&frame_buffer, arena.allocator());

        defer arena.deinit();

        const frame: Frame = if (comptime generated_parser) generated: {
            const encode = @import("generated_generation_cache_envelope");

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
        } else seed: {
            const key_hex = std.fmt.bytesToHex(key, .lower);
            const header = self.seedHeader(&seed_buffer, &key_hex, source.len, false) orelse return false;

            seed_parts = .{ header.bytes, source };

            break :seed .{
                .path = try std.fmt.allocPrint(scratch.allocator(), "{s}/{s}.cache", .{ self.directory, &key_hex }),
                .chunks = &seed_parts,
            };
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

        var writer = file.writerStreaming(self.io, &.{});
        var parts = frame.chunks[0..2].*;

        writer.interface.writeVecAll(&parts) catch return writer.err.?;

        return true;
    }

    /// A record is written in place rather than through a temporary file and a rename, which cost more than the write
    /// itself. Every record of a key holds the same bytes, and the header holds the source length, so a record cut short
    /// or caught mid-write reads as invalid and is generated again.
    const SeedHeader = struct { bytes: []const u8, payload_size: usize };

    fn seedHeader(self: *const Storage, buffer: []u8, key: []const u8, size: u64, reading: bool) ?SeedHeader {
        const maximum_source = 64 * 1024 * 1024;

        if (reading and size < seed_header_width) return null;

        const payload_size = if (reading) size - seed_header_width else size;

        if (payload_size > maximum_source) return null;

        const bytes = std.fmt.bufPrint(buffer, seed_marker ++ "{s}\n{s}\n{x:0>16}\n", .{ &self.compiler_hex, key, payload_size }) catch unreachable;

        return .{ .bytes = bytes, .payload_size = @intCast(payload_size) };
    }
};

pub const Fingerprint = struct {
    const ir = @import("zx").ir;
    const Names = @import("genz").zx.modules.Names;
    const Hash = @import("zx").Sha256;
    const generated = @import("parser_options").generated_parser;
    const Uniqueness = @import("genz").zx.function_analysis.Uniqueness;
    const Facts = @import("genz").zx.modules.Analysis;
    const generated_plans = generated and @typeInfo(@FieldType(Uniqueness.Plan, "renewals")) == .@"struct";
    pub const Unit = @import("genz").zx.modules.Unit;
    const Identity = struct { name: ?[]const u8 = null, digest: [32]u8 };
    hash: Hash,
    program: ir.Program,
    current_function: ?ir.FunctionId = null,
    names: Names,
    facts: *const Facts,
    public_members: []const @import("genz").zx.modules.PublicMember,
    pub fn createAnalyzed(scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis, public_members: []const @import("genz").zx.modules.PublicMember) std.mem.Allocator.Error![32]u8 {
        return (try identify(scratch, program, names, unit, facts, public_members)).digest;
    }
    pub fn identify(scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis, public_members: []const @import("genz").zx.modules.PublicMember) std.mem.Allocator.Error!Identity {
        if (comptime generated) return Source.identify(scratch, null, &program, names, unit, &facts, public_members);

        var self = Fingerprint{
            .hash = Hash.init(.{}),
            .program = program,
            .names = names,
            .facts = &facts,
            .public_members = public_members,
        };

        return self.finish(unit);
    }

    pub fn identifyWithScratch(allocator: std.mem.Allocator, scratch: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: @import("genz").zx.modules.Analysis, public_members: []const @import("genz").zx.modules.PublicMember) std.mem.Allocator.Error!Identity {
        if (comptime generated) return Source.identify(allocator, scratch, &program, names, unit, &facts, public_members);

        return identify(allocator, program, names, unit, facts, public_members);
    }
    fn finish(self: *Fingerprint, unit: Unit) Identity {
        const program = &self.program;
        const value_functions = self.facts.value.values;

        self.bytes("zxc.zig.input.v93");
        self.bytes(@tagName(unit));
        self.write(program.version);

        if (unit == .entry) self.write(self.facts.entry_flags);

        switch (unit) {
            .function, .regular => |id| {
                self.current_function = id;

                self.write(value_functions[@backingInt(id)]);
                self.plan(self.facts.uniqueness.functions[@backingInt(id)]);
                self.write(program.functions.at(@backingInt(id)));
            },
            .entry => {
                self.plan(self.facts.uniqueness.entry);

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
            },
            .types => self.typesSeed(),
        }

        var result: [32]u8 = undefined;

        self.hash.final(&result);

        return .{ .digest = result };
    }
    fn typesSeed(self: *Fingerprint) void {
        const program = &self.program;
        const keys = self.facts.value.state.keys;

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
            self.update(&self.facts.value.state.keys[@backingInt(value)]);

            return;
        }

        if (T == ir.FunctionId) {
            if (self.current_function) |owner| self.write(@backingInt(value) < @backingInt(owner));

            self.bytes(self.names.functions[@backingInt(value)]);
            self.write(self.program.functions.at(@backingInt(value)).stores);
            self.write(self.facts.value.values[@backingInt(value)]);
            self.write(self.facts.value.pure[@backingInt(value)]);
            self.write(self.facts.value.local[@backingInt(value)]);
            self.write(self.facts.io[@backingInt(value)]);
            self.write(self.facts.process[@backingInt(value)]);
            self.write(self.facts.tasks[@backingInt(value)]);
            self.write(self.facts.errors[@backingInt(value)]);
            self.write(self.facts.identity_free[@backingInt(value)]);

            const function = self.program.functions.at(@backingInt(value));

            self.write(function.input_type);
            self.write(function.output_type);
            self.write(self.facts.fresh_outputs[@backingInt(value)]);
            self.write(self.facts.constructed_outputs[@backingInt(value)]);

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
        fn PlanColumns(comptime Target: type) type {
            return struct {
                const fields = .{ .owner = "owner", .path = "path", .value = "value" };

                columns: if (generated_plans) void else zx.memory.ReadFields(fields),
                rows: if (generated_plans) void else std.meta.Child(@typeInfo(@FieldType(Target, "rows")).optional.child),
                fn init(self: *@This(), value: Uniqueness.Plan) Target {
                    if (!generated_plans) {
                        self.columns = zx.memory.borrowReadFields(fields, value.renewals);
                        self.rows = self.columns.bind(@TypeOf(self.rows));
                    }

                    return .{
                        .flags = std.mem.sliceAsBytes(value.flags),
                        .transfers = std.mem.sliceAsBytes(value.transfers),
                        .slot_first = std.mem.sliceAsBytes(value.slot_first),
                        .keys = if (generated_plans) value.renewals.keys else &.{},
                        .paths = if (generated_plans) value.renewals.paths else &.{},
                        .rows = if (generated_plans) null else &self.rows,
                    };
                }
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
            var arena = if (scratch_backing == null) std.heap.ArenaAllocator.init(std.heap.page_allocator) else undefined;

            defer if (scratch_backing == null) arena.deinit();

            var buffer: [8192]u8 = undefined;
            var local = std.heap.BufferFirstAllocator.init(&buffer, scratch_backing orelse arena.allocator());
            const scratch = local.allocator();
            const rule = @import("generated_generation_fingerprint");
            const function_rule = @import("generated_generation_key_function");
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
            var borrowed: PlanColumns(Plan) = undefined;

            const selected_plan = switch (unit) {
                .entry => borrowed.init(facts.uniqueness.entry),
                .function, .regular => |id| borrowed.init(facts.uniqueness.functions[@backingInt(id)]),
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
                .entry, .types => zx.columns.invoke(rule.executeValue, scratch, &input),
                .function, .regular => zx.columns.invoke(function_rule.executeValue, scratch, &input),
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
