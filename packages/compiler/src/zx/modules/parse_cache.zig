const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else if (@import("builtin").link_libc) std.heap.c_allocator else std.heap.smp_allocator;
const zx = @import("zx");
const facade = @import("generated_frontend_modules_facade");
const parser = @import("../frontend/parse.zig");
const Index = @import("source_index.zig").Growing(*Entry);
const Self = @This();
pub const ModuleResult = parser.ModuleResult;
pub const indexed_enabled = true;
const Digest = [zx.Sha256.digest_length]u8;

const SyntaxChunk = struct {
    arena: std.heap.ArenaAllocator,
    refs: std.atomic.Value(usize) = .init(1),
    count: usize = 0,
    fn create() std.mem.Allocator.Error!*SyntaxChunk {
        const chunk = try default_backing.create(SyntaxChunk);

        chunk.* = .{ .arena = .init(std.heap.page_allocator) };

        return chunk;
    }
    fn acquire(self: *SyntaxChunk) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    fn release(self: *SyntaxChunk) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) {
            self.arena.deinit();
            default_backing.destroy(self);
        }
    }
};

const Entry = struct {
    digest: Digest,
    result: ModuleResult,
    text: ?[]const u8,
    mark: u64 = 0,
    chunk: ?*SyntaxChunk = null,
    syntax_released: bool = false,
    fn init(digest: Digest, result: ModuleResult) Entry {
        return .{ .digest = digest, .result = result, .text = result.text() };
    }
    fn releaseSyntax(self: *Entry) void {
        if (self.syntax_released) return;

        self.syntax_released = true;

        if (self.chunk == null) self.text = null;

        self.result.releaseSyntax();

        if (self.chunk) |chunk| {
            self.chunk = null;

            chunk.release();
        }
    }

    fn deinitResult(self: *Entry) void {
        self.result.deinit();

        if (self.chunk) |chunk| {
            self.chunk = null;

            chunk.release();
        }
    }
};

pub const Clock = struct { current: u64 = 1, published: u64 = 0 };

pub fn publishClock(current: u64) Clock {
    const rule = zx.facade.Operation(facade, "CacheRetentionPublish", "cache_retention_publish");
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = rule.executeCanonical(scratch.allocator(), current) catch unreachable;

    return .{ .current = result.current, .published = result.published };
}

const Replaced = struct {
    result: ModuleResult,
    chunk: ?*SyntaxChunk = null,
    fn deinit(self: *Replaced) void {
        self.result.deinit();

        if (self.chunk) |chunk| {
            self.chunk = null;

            chunk.release();
        }
    }
};

const Transient = struct {
    result: ModuleResult,
    chunk: ?*SyntaxChunk = null,
    keep_on_publish: bool,
    keep_on_abort: bool,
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
replaced: std.ArrayList(Replaced) = .empty,
transient: std.ArrayList(Transient) = .empty,
clock: Clock = .{},
retained_capacity: usize = 0,

bulk_syntax: bool = false,
pub fn deinit(self: *Self) void {
    self.endRequest();
    self.release();
    self.replaced.deinit(self.allocator);
    self.transient.deinit(self.allocator);

    for (self.entries.keys.items, self.entries.values.items) |key, entry| {
        entry.deinitResult();
        self.allocator.destroy(entry);
        self.allocator.free(key);
    }

    self.entries.deinit(self.allocator);

    self.* = undefined;
}

/// Frees the results replaced since the last call.
pub fn release(self: *Self) void {
    for (self.replaced.items) |*item| item.deinit();

    self.replaced.clearRetainingCapacity();

    self.retained_capacity = 0;
    self.clock.published = 0;
}

/// Drops retained AST syntax arenas once semantic IR has finished consuming them (one-shot builds).
pub fn releaseSyntax(self: *Self) void {
    for (self.entries.values.items) |entry| entry.releaseSyntax();

    self.release();
}

/// Drops the retained AST syntax arena for a single entry once linking has consumed it (one-shot builds).
pub fn releaseEntrySyntax(self: *Self, path: []const u8) void {
    if (!self.bulk_syntax) return;
    if (self.entries.get(path)) |entry| entry.releaseSyntax();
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
            entry.deinitResult();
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
    self.clock = publishClock(self.clock.current);

    self.retire(true);
}

pub fn endRequest(self: *Self) void {
    self.retire(false);
}

fn retire(self: *Self, comptime published: bool) void {
    const versions = self.transient.items;

    if (versions.len == 0) return;

    const rule = zx.facade.Operation(facade, "ParseCacheRetire", "parse_cache_retire");
    const Input = rule.ValueInput;
    const marks = zx.memory.borrowReadColumn(bool, if (published) "keep_on_publish" else "keep_on_abort", versions);
    const capacities = zx.memory.borrowReadColumn(usize, "capacity", versions);
    var arena = std.heap.ArenaAllocator.init(self.allocator);

    defer arena.deinit();

    const batch = rule.executeCanonical(arena.allocator(), .{
        .marks = zx.columns.pointer(@FieldType(Input, "marks"), &marks),
        .capacities = zx.columns.pointer(@FieldType(Input, "capacities"), &capacities),
        .first = 0,
    }) catch unreachable;

    for (versions, batch.retained) |*version, keep| {
        if (keep) {
            self.replaced.appendAssumeCapacity(.{ .result = version.result, .chunk = version.chunk });
        } else {
            version.result.deinit();

            if (version.chunk) |chunk| chunk.release();
        }
    }

    self.retained_capacity += @intCast(batch.capacity);

    self.transient.clearRetainingCapacity();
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
    entries: []?*const Entry = &.{},
    pub fn module(self: Prefetched, row: usize) *const ModuleResult {
        return &self.entries[row].?.result;
    }

    pub fn at(self: Prefetched, row: usize) Version {
        const entry = self.entries[row].?;

        return .{ .result = &entry.result, .digest = entry.digest };
    }
    pub fn get(self: Prefetched, row: usize) ?Version {
        const entry = self.entries[row] orelse return null;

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

const Source = @import("project.zig").Source;

pub fn initPrefetched(self: *Self, allocator: std.mem.Allocator, sources: []const Source, paths: []const []const u8) std.mem.Allocator.Error!Prefetched {
    std.debug.assert(sources.len == paths.len);

    const entries = try allocator.alloc(?*const Entry, sources.len);

    @memset(entries, null);

    return .{ .cache = self, .sources = sources, .paths = paths, .entries = entries };
}

pub fn prefetchSubset(self: *Self, batch: *Prefetched, rows: []const usize) std.mem.Allocator.Error!void {
    if (rows.len == 0) return;

    const sub_sources = try self.allocator.alloc(Source, rows.len);

    defer self.allocator.free(sub_sources);

    const sub_paths = try self.allocator.alloc([]const u8, rows.len);

    defer self.allocator.free(sub_paths);

    const sub_output = try self.allocator.alloc(*const Entry, rows.len);

    defer self.allocator.free(sub_output);

    for (rows, 0..) |row, i| {
        sub_sources[i] = batch.sources[row];
        sub_paths[i] = batch.paths[row];
    }

    try self.prefetchInto(sub_sources, sub_paths, sub_output);

    for (rows, sub_output) |row, entry| {
        batch.entries[row] = entry;
    }
}

pub fn prefetchSlice(self: *Self, sources: []const Source, paths: []const []const u8) std.mem.Allocator.Error!void {
    if (sources.len == 0) return;

    const out = try self.allocator.alloc(*const Entry, sources.len);

    defer self.allocator.free(out);

    try self.prefetchInto(sources, paths, out);
}

/// Parses missing modules in parallel. The source and canonical path columns are borrowed until all workers finish.
pub fn prefetchRegistered(self: *Self, allocator: std.mem.Allocator, sources: []const Source, paths: []const []const u8) std.mem.Allocator.Error!Prefetched {
    var batch = try self.initPrefetched(allocator, sources, paths);

    errdefer batch.deinit(allocator);

    if (sources.len != 0) {
        const out = try self.allocator.alloc(*const Entry, sources.len);

        defer self.allocator.free(out);

        try self.prefetchInto(sources, paths, out);

        for (out, batch.entries) |entry, *slot| {
            slot.* = entry;
        }
    }

    return batch;
}

fn prefetchInto(self: *Self, sources: []const Source, paths: []const []const u8, output: []*const Entry) std.mem.Allocator.Error!void {
    const jobs = try self.allocator.alloc(?*Entry, output.len);

    defer self.allocator.free(jobs);
    @memset(jobs, null);

    const workers = @min(jobs.len, zx.parallel.width());
    const paths_column = zx.memory.borrowTextSlice(paths);
    const texts = zx.memory.borrowTextColumn("source", sources);
    const entries = self.entries.values.items;
    const Cache = @FieldType(Work.Input, "cache");
    const Buckets = @FieldType(Cache, "buckets");
    const Column = @FieldType(Cache, "texts");
    const cached_text = zx.memory.borrowReferenceColumnAs(Column, "text", entries);
    const cached_digest = zx.memory.borrowReferenceColumnAs(Column, "digest", entries);
    const buckets_view: Buckets = .{ .values = self.entries.buckets };

    const cache_view: Cache = .{
        .keys = self.entries.keys.items,
        .buckets = buckets_view,
        .capacity = self.entries.buckets.len,
        .texts = cached_text,
        .digests = cached_digest,
    };

    const sources_view = zx.columns.view(@FieldType(Work.Input, "sources"), .{ .paths = &paths_column, .texts = &texts });
    const range_view: @FieldType(Work.Input, "range") = .{ .batch = 0, .participants = workers, .limit = jobs.len };

    var work: Work = .{
        .output = output,
        .entries = entries,
        .jobs = jobs,
        .sources = sources,
        .paths = paths,
        .bulk_syntax = self.bulk_syntax,
        .input = .{
            .cache = cache_view,
            .sources = sources_view,
            .range = range_view,
        },
    };

    zx.parallel.spread(Work, &work, Work.run, workers);

    var published: usize = 0;

    defer for (jobs[published..]) |job| {
        if (job) |entry| {
            entry.deinitResult();
            default_backing.destroy(entry);
        }
    };

    for (jobs, paths, output, 0..) |job, path, *slot, row| {
        if (job) |entry| {
            slot.* = try self.adopt(path, self.entries.probe(path), entry);

            default_backing.destroy(entry);
        }

        published = row + 1;
    }

    if (work.failed.load(.monotonic)) return error.OutOfMemory;
}

const Work = struct {
    const rule = zx.facade.Operation(facade, "ParseCacheWorker", "parse_cache_worker");
    const Input = rule.ValueInput;
    const chunk_limit = 12;
    input: Input,
    output: []*const Entry,
    entries: []const *Entry,
    jobs: []?*Entry,
    sources: []const Source,
    paths: []const []const u8,
    bulk_syntax: bool = false,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),
    fn run(self: *Work, participant: usize) void {
        _ = participant;

        self.fill() catch self.failed.store(true, .monotonic);
    }
    fn parseMiss(self: *Work, active_chunk: *?*SyntaxChunk, scratch: *zx.Arena, source: []const u8, path: []const u8, digest: Digest) std.mem.Allocator.Error!*Entry {
        const entry = try default_backing.create(Entry);

        errdefer default_backing.destroy(entry);

        const parsed, const chunk: ?*SyntaxChunk = if (self.bulk_syntax) blk: {
            if (active_chunk.* == null or active_chunk.*.?.count >= chunk_limit) {
                const next = try SyntaxChunk.create();

                if (active_chunk.*) |prev| prev.release();

                active_chunk.* = next;
            }

            const current = active_chunk.*.?;
            const res = try parser.parseAnalysisModuleSplit(std.heap.smp_allocator, current.arena.allocator(), scratch, source, path);

            if (res == .indexed) {
                current.acquire();

                current.count += 1;

                break :blk .{ res, current };
            }

            break :blk .{ res, null };
        } else .{
            try parser.parseAnalysisModuleIn(std.heap.smp_allocator, scratch, source, path),
            null,
        };

        entry.* = .init(digest, parsed);
        entry.chunk = chunk;

        return entry;
    }
    fn fill(self: *Work) std.mem.Allocator.Error!void {
        var scratch = zx.Arena.init(std.heap.page_allocator);
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        var active_chunk: ?*SyntaxChunk = null;
        var input = self.input;
        var range = input.range;

        defer if (active_chunk) |chunk| chunk.release();
        defer scratch.deinit();
        defer arena.deinit();

        while (!self.failed.load(.monotonic)) {
            range.batch = self.next.fetchAdd(1, .monotonic);
            input.range = range;
            var buffer: [4096]u8 = undefined;
            var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
            defer _ = arena.reset(.retain_capacity);

            const plan = rule.executeCanonical(temporary.allocator(), input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                else => unreachable,
            };

            if (plan.finished) return;

            for (plan.hits) |hit| {
                const row: usize = @intCast(hit.row);
                const existing = self.entries[@intCast(hit.entry)];

                if (existing.syntax_released) {
                    self.jobs[row] = try self.parseMiss(&active_chunk, &scratch, self.sources[row].source, self.paths[row], existing.digest);
                } else {
                    self.output[row] = existing;
                }
            }

            for (plan.misses) |miss| {
                const row: usize = @intCast(miss.row);

                self.jobs[row] = try self.parseMiss(&active_chunk, &scratch, self.sources[row].source, self.paths[row], miss.digest[0..@sizeOf(Digest)].*);
            }
        }
    }
};

fn adopt(self: *Self, path: []const u8, found: Index.Slot, value: *const Entry) std.mem.Allocator.Error!*Entry {
    const entry = if (found.existing) |previous| entry: {
        const rule = zx.facade.Operation(facade, "ParseCacheReplacement", "parse_cache_replacement");
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const decision = rule.executeCanonical(scratch.allocator(), .{
            .keeps_replaced = self.keeps_replaced,
            .transactional = self.transactional,
            .mark = previous.mark,
            .published = self.clock.published,
            .pending = self.transient.items.len,
        }) catch unreachable;

        switch (decision.action) {
            .Discard => previous.deinitResult(),
            .Keep => {
                try self.replaced.ensureUnusedCapacity(self.allocator, 1);

                self.replaced.appendAssumeCapacity(.{ .result = previous.result, .chunk = previous.chunk });
                self.retained_capacity += previous.result.queryCapacity();
            },
            .Queue => {
                const reserve: usize = @intCast(decision.reserve);

                if (reserve != 0) try self.replaced.ensureUnusedCapacity(self.allocator, reserve);

                try self.transient.append(self.allocator, .{
                    .result = previous.result,
                    .chunk = previous.chunk,
                    .keep_on_publish = decision.keep_on_publish,
                    .keep_on_abort = decision.keep_on_abort,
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
    const Probe = zx.facade.Operation(facade, "ParseCacheProbe", "parse_cache_probe");
    const Input = Probe.ValueInput;
    const Cached = @typeInfo(@FieldType(Input, "cached")).optional.child;
    const found = self.entries.probe(path);

    const cached: ?Cached = if (found.existing) |value|
        (if (value.syntax_released) null else .{ .text = value.text, .digest = &value.digest, .indexed = value.result == .indexed })

    else
        null;

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const probe = Probe.executeCanonical(scratch.allocator(), .{
        .source = source,
        .native = native,
        .cached = cached,
    }) catch unreachable;

    if (probe.action == .Reuse) {
        self.reused += 1;

        return found.existing.?;
    }

    const result: ModuleResult = if (probe.action == .ParseModule)
        try parser.parseAnalysisModule(self.allocator, source, path)
    else
        .{ .native = try parser.parse(self.allocator, source, path) };

    var prepared = Entry.init(probe.digest.?[0..@sizeOf(Digest)].*, result);

    errdefer prepared.deinitResult();

    return self.adopt(path, found, &prepared);
}
