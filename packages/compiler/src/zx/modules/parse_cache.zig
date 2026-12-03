const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const zx = @import("zx");
const parser = @import("../frontend/parse.zig");
const retention = @import("cache_retention.zig");
const Index = @import("source_index.zig").Growing(*Entry);
const Self = @This();
pub const ModuleResult = parser.ModuleResult;
pub const indexed_enabled = true;
const Digest = [zx.Sha256.digest_length]u8;

const Entry = struct {
    digest: Digest,
    result: ModuleResult,
    text: ?[]const u8,
    mark: u64 = 0,
    fn init(digest: Digest, result: ModuleResult) Entry {
        return .{ .digest = digest, .result = result, .text = result.text() };
    }
};

const Transient = struct {
    result: ModuleResult,
    retention: retention.Retention,
    capacity: usize,
};

allocator: std.mem.Allocator,
entries: Index = .empty,
parsed: usize = 0,
reused: usize = 0,
/// Keeps replaced results until `release` instead of freeing them, for analyses that still point into them.
keeps_replaced: bool = false,
/// A resident analysis pins the parses it publishes and drops replacements used only by a failed request.
transactional: bool = false,
replaced: std.ArrayList(ModuleResult) = .empty,
transient: std.ArrayList(Transient) = .empty,
clock: retention.Clock = .{},

retained_capacity: usize = 0,
pub fn deinit(self: *Self) void {
    self.endRequest();
    self.release();
    self.replaced.deinit(self.allocator);
    self.transient.deinit(self.allocator);

    for (self.entries.keys.items, self.entries.values.items) |key, entry| {
        entry.result.deinit();
        self.allocator.destroy(entry);
        self.allocator.free(key);
    }

    self.entries.deinit(self.allocator);

    self.* = undefined;
}

/// Frees the results replaced since the last call.
pub fn release(self: *Self) void {
    for (self.replaced.items) |*result| result.deinit();

    self.replaced.clearRetainingCapacity();

    self.retained_capacity = 0;
    self.clock.published = 0;
}

/// Drops retained AST syntax arenas once semantic IR has finished consuming them (one-shot builds).
pub fn releaseSyntax(self: *Self) void {
    for (self.entries.values.items) |entry| entry.result.releaseSyntax();

    self.release();
}

/// Drops parses outside the latest input set. The caller must have released all outstanding views.
pub fn retainPaths(self: *Self, paths: anytype) void {
    var kept: usize = 0;

    for (self.entries.keys.items, self.entries.values.items) |path, entry| {
        if (paths.contains(path)) {
            self.entries.keys.items[kept] = path;
            self.entries.values.items[kept] = entry;
            kept += 1;
        } else {
            entry.result.deinit();
            self.allocator.destroy(entry);
            self.allocator.free(path);
        }
    }

    if (kept == self.entries.keys.items.len) return;

    if (kept == 0) {
        self.entries.deinit(self.allocator);

        self.entries = .empty;
    } else self.entries.truncate(kept);
}

pub fn reserveAnalysis(self: *Self) std.mem.Allocator.Error!void {
    try self.replaced.ensureUnusedCapacity(self.allocator, self.transient.items.len);
}

pub fn keepAnalysis(self: *Self) void {
    self.clock.publish();
    self.retire(true);
}

pub fn endRequest(self: *Self) void {
    self.retire(false);
}

fn retire(self: *Self, published: bool) void {
    const versions = self.transient.items;

    if (versions.len == 0) return;

    {
        const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ParseCacheRetire", "parse_cache_retire");
        const memory = zx.memory;

        const marks = if (published)
            memory.borrowNestedColumn(bool, &.{ "retention", "keep_on_publish" }, versions)
        else
            memory.borrowNestedColumn(bool, &.{ "retention", "keep_on_abort" }, versions);

        const capacities = memory.borrowReadColumn(usize, "capacity", versions);
        var first: usize = 0;

        while (first < versions.len) {
            const input: std.meta.Child(rule.Input) = .{
                .marks = @ptrCast(&marks),
                .capacities = zx.columns.pointer(@FieldType(std.meta.Child(rule.Input), "capacities"), &capacities),
                .first = first,
            };

            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);
            const batch = rule.executeIn(scratch.allocator(), &input) catch unreachable;
            const end: usize = @intCast(batch.end);
            var retained = batch.retained;

            for (versions[first..end]) |*version| {
                if (retained & 1 != 0) self.replaced.appendAssumeCapacity(version.result) else version.result.deinit();

                retained >>= 1;
            }

            self.retained_capacity += @intCast(batch.capacity);
            first = end;
        }
    }

    self.transient.clearRetainingCapacity();
}

fn retireVersion(self: *Self, result: *ModuleResult, keep: bool) void {
    if (keep) {
        self.replaced.appendAssumeCapacity(result.*);

        self.retained_capacity += result.queryCapacity();
    } else result.deinit();
}

pub fn currentCapacity(self: *const Self) usize {
    var capacity: usize = 0;

    for (self.entries.values.items) |entry| capacity += entry.result.queryCapacity();

    return capacity;
}

pub fn get(self: *Self, source: []const u8, path: []const u8) std.mem.Allocator.Error!*const parser.Result {
    const entry = try self.getEntry(true, source, path);

    return &entry.result.native;
}

pub fn getModule(self: *Self, source: []const u8, path: []const u8) std.mem.Allocator.Error!*const ModuleResult {
    const entry = try self.getEntry(false, source, path);

    return &entry.result;
}

pub const Version = struct { result: *const ModuleResult, digest: [32]u8 };

/// A freshly verified batch, in input order. Borrow until the next cache mutation.
pub const Prefetched = struct {
    cache: ?*Self = null,
    sources: []const Source = &.{},
    paths: []const []const u8 = &.{},
    entries: []const *const Entry = &.{},
    pub fn module(self: Prefetched, row: usize) *const ModuleResult {
        return &self.entries[row].result;
    }

    pub fn at(self: Prefetched, row: usize) Version {
        const entry = self.entries[row];

        return .{ .result = &entry.result, .digest = entry.digest };
    }
    pub fn deinit(self: *Prefetched, allocator: std.mem.Allocator) void {
        allocator.free(self.entries);

        self.* = .{};
    }
};

pub fn getModuleVersion(self: *Self, source: []const u8, path: []const u8) std.mem.Allocator.Error!Version {
    const entry = try self.getEntry(false, source, path);

    return .{ .result = &entry.result, .digest = entry.digest };
}

pub const Request = struct { source: []const u8, path: []const u8 };
const Source = @import("project.zig").Source;
const max_parse_batch = 16;

const Registered = struct {
    sources: []const Source,
    paths: []const []const u8,
    fn at(self: Registered, row: usize) Request {
        return .{ .source = self.sources[row].source, .path = self.paths[row] };
    }
};

/// Parses missing modules in parallel. The source and canonical path columns are borrowed until all workers finish.
pub fn prefetchRegistered(self: *Self, allocator: std.mem.Allocator, sources: []const Source, paths: []const []const u8) std.mem.Allocator.Error!Prefetched {
    std.debug.assert(sources.len == paths.len);

    const entries = try allocator.alloc(*const Entry, sources.len);

    errdefer allocator.free(entries);

    try self.prefetchInto(.{ .sources = sources, .paths = paths }, entries);

    return .{ .cache = self, .sources = sources, .paths = paths, .entries = entries };
}

fn prefetchInto(self: *Self, requests: Registered, output: []*const Entry) std.mem.Allocator.Error!void {
    const count = output.len;

    if (count == 0) return;

    const parallel = zx.parallel;
    const results = try self.allocator.alloc(?*Entry, count);

    defer self.allocator.free(results);

    const workers = @min(count, parallel.width());
    const staging = try self.allocator.alloc(std.heap.ArenaAllocator, workers);

    defer self.allocator.free(staging);
    defer for (staging) |*arena| arena.deinit();
    @memset(results, null);
    @memset(staging, .init(default_backing));

    var work: ParseWork = .{
        .cache = self,
        .requests = requests,
        .results = results,
        .output = output,
        .staging = staging,
    };

    parallel.spread(ParseWork, &work, ParseWork.run, workers);

    var publisher: PrefetchPublisher = .{ .cache = self, .work = &work };

    errdefer for (results[publisher.committed..]) |result| if (result) |value| value.result.deinit();

    return publisher.drain();
}

const ParseWork = struct {
    cache: *const Self,
    requests: Registered,
    results: []?*Entry,
    output: []*const Entry,
    staging: []std.heap.ArenaAllocator,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),
    const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ParseCacheWorker", "parse_cache_worker");
    fn run(work: *ParseWork, participant: usize) void {
        var scratch = zx.Arena.init(default_backing);

        defer scratch.deinit();

        const staged = work.staging[participant].allocator();
        const width = @min(max_parse_batch, @max(1, work.results.len / work.staging.len));
        var batch_view: BatchView = undefined;
        var batch_arena = std.heap.ArenaAllocator.init(default_backing);

        batch_view.bind(work);
        defer batch_arena.deinit();

        while (!work.failed.load(.monotonic)) {
            const first = work.next.fetchAdd(width, .monotonic);

            if (first >= work.results.len) return;

            const parsed = plan: {
                const input: BatchView.Input = .{ .cache = &batch_view.cache, .sources = &batch_view.sources, .range = &.{ .first = first, .width = width, .limit = work.results.len } };
                var buffer: [4096]u8 = undefined;
                var temporary = std.heap.BufferFirstAllocator.init(&buffer, batch_arena.allocator());
                defer _ = batch_arena.reset(.retain_capacity);

                break :plan work.parseBatch(staged, &scratch, temporary.allocator(), &input);
            };

            parsed catch {
                work.failed.store(true, .monotonic);

                return;
            };
        }
    }
    const BatchView = struct {
        const Input = std.meta.Child(rule.Input);
        const Cache = std.meta.Child(@FieldType(Input, "cache"));
        const Sources = std.meta.Child(@FieldType(Input, "sources"));
        const Column = std.meta.Child(@FieldType(Cache, "texts"));

        sources: Sources,
        cache: Cache,
        paths: zx.memory.TextColumn,
        texts: zx.memory.TextColumn,
        cached_text: Column,
        cached_digest: Column,
        fn bind(batch: *BatchView, work: *const ParseWork) void {
            const entries = &work.cache.entries;
            const memory = zx.memory;
            batch.paths = memory.borrowTextSlice(work.requests.paths);
            batch.texts = memory.borrowTextColumn("source", work.requests.sources);
            batch.cached_text = memory.borrowReferenceColumnAs(Column, "text", entries.values.items);
            batch.cached_digest = memory.borrowReferenceColumnAs(Column, "digest", entries.values.items);
            batch.sources = .{ .paths = @ptrCast(&batch.paths), .texts = @ptrCast(&batch.texts) };

            batch.cache = .{
                .keys = entries.keys.items,
                .buckets = @ptrCast(&entries.buckets),
                .capacity = entries.buckets.len,
                .texts = &batch.cached_text,
                .digests = &batch.cached_digest,
            };
        }
    };

    fn parseBatch(work: *ParseWork, staged: std.mem.Allocator, scratch: *zx.Arena, temporary: std.mem.Allocator, input: rule.Input) std.mem.Allocator.Error!void {
        const plan = rule.executeIn(temporary, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        const entries = work.cache.entries.values.items;

        for (plan.hits) |hit| {
            work.output[@intCast(hit.row)] = entries[@intCast(hit.entry)];
        }

        for (plan.misses) |miss| {
            const request: Request = .{ .path = miss.path, .source = miss.source };

            work.results[@intCast(miss.row)] = try stageResult(staged, scratch, request, miss.digest[0..@sizeOf(Digest)].*);
        }
    }
};

fn stageResult(staged: std.mem.Allocator, scratch: *zx.Arena, request: Request, digest: Digest) std.mem.Allocator.Error!*Entry {
    const entry = try staged.create(Entry);
    const result = try parser.parseAnalysisModuleIn(std.heap.smp_allocator, scratch, request.source, request.path);
    entry.* = .init(digest, result);

    return entry;
}

const PrefetchPublisher = struct {
    cache: *Self,
    work: *const ParseWork,
    committed: usize = 0,
    fn drain(self: *PrefetchPublisher) std.mem.Allocator.Error!void {
        const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ParseCacheDrain", "parse_cache_drain");
        const results = self.work.results;
        var arena = std.heap.ArenaAllocator.init(self.cache.allocator);

        defer arena.deinit();

        const input: std.meta.Child(rule.Input) = .{
            .entries = &.{ .items = std.mem.sliceAsBytes(results), .stride = @sizeOf(?*Entry) },
            .worker_failed = self.work.failed.load(.monotonic),
        };

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const plan = rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        for (plan.batches) |batch| {
            var selected = batch.selected;

            while (selected != 0) : (selected &= selected - 1) try self.adopt(@intCast(batch.first + @ctz(selected)));
        }

        if (!plan.complete) return error.OutOfMemory;
    }
    fn adopt(self: *PrefetchPublisher, row: usize) std.mem.Allocator.Error!void {
        const path = self.work.requests.paths[row];
        const cache = self.cache;
        self.work.output[row] = try cache.adopt(path, cache.entries.probe(path), self.work.results[row].?);
        self.committed = row + 1;
    }
};

const Replacement = struct {
    action: enum { discard, keep, queue },
    retention: retention.Retention = .{ .keep_on_publish = false, .keep_on_abort = false },
    reserve: usize = 0,
    fn plan(cache: *const Self, mark: u64) Replacement {
        const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ParseCacheReplacement", "parse_cache_replacement");

        const input: std.meta.Child(rule.Input) = .{
            .keeps_replaced = cache.keeps_replaced,
            .transactional = cache.transactional,
            .mark = mark,
            .published = cache.clock.published,
            .pending = cache.transient.items.len,
        };

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const decision = rule.executeIn(scratch.allocator(), &input) catch unreachable;

        return .{
            .action = switch (decision.action) {
                .Discard => .discard,
                .Keep => .keep,
                .Queue => .queue,
            },
            .retention = .{ .keep_on_publish = decision.keep_on_publish, .keep_on_abort = decision.keep_on_abort },
            .reserve = @intCast(decision.reserve),
        };
    }
};

fn adopt(self: *Self, path: []const u8, found: Index.Slot, value: *const Entry) std.mem.Allocator.Error!*Entry {
    const entry = if (found.existing) |previous| entry: {
        const decision = Replacement.plan(self, previous.mark);

        switch (decision.action) {
            .discard => previous.result.deinit(),
            .keep => {
                try self.replaced.ensureUnusedCapacity(self.allocator, 1);

                self.retireVersion(&previous.result, true);
            },
            .queue => {
                if (decision.reserve != 0) try self.replaced.ensureUnusedCapacity(self.allocator, decision.reserve);

                try self.transient.append(self.allocator, .{
                    .result = previous.result,
                    .retention = decision.retention,
                    .capacity = previous.result.queryCapacity(),
                });
            },
        }

        break :entry previous;
    } else entry: {
        const slot = try self.entries.prepare(self.allocator, path, found.position);
        const key = try self.allocator.dupe(u8, path);

        errdefer self.allocator.free(key);

        const next = try self.allocator.create(Entry);

        self.entries.append(slot, key, next);

        break :entry next;
    };

    entry.* = value.*;
    entry.mark = self.clock.current;
    self.parsed += 1;

    return entry;
}

fn getEntry(self: *Self, comptime native: bool, source: []const u8, path: []const u8) std.mem.Allocator.Error!*Entry {
    var digest: [32]u8 = undefined;
    const found = self.entries.probe(path);
    const action = lookup(found.existing, source, native, &digest);

    if (action == .Reuse) {
        self.reused += 1;

        return found.existing.?;
    }

    const result: ModuleResult = switch (action) {
        .ParseNative, .Upgrade => .{ .native = try parser.parse(self.allocator, source, path) },
        .ParseModule => try parser.parseAnalysisModule(self.allocator, source, path),
        .Reuse => unreachable,
    };

    var prepared = Entry.init(digest, result);

    errdefer prepared.result.deinit();

    return self.adopt(path, found, &prepared);
}

const Probe = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ParseCacheProbe", "parse_cache_probe");
const Action = @FieldType(std.meta.Child(Probe.Output), "action");

fn lookup(entry: ?*const Entry, source: []const u8, native: bool, digest: *Digest) Action {
    const Input = std.meta.Child(Probe.Input);
    const Cached = std.meta.Child(@typeInfo(@FieldType(Input, "cached")).optional.child);

    const cached: Cached = if (entry) |value| .{
        .text = value.text,
        .digest = &value.digest,
        .indexed = value.result == .indexed,
    } else undefined;

    const input: Input = .{ .source = source, .native = native, .cached = if (entry != null) &cached else null };
    var buffer: [2048]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const result = zx.columns.invoke(Probe.executeIn, fixed.allocator(), &input) catch unreachable;

    if (result.digest) |value| digest.* = value[0..digest.len].*;

    return result.action;
}
