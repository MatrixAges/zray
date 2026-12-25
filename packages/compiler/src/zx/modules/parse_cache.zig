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
    arena: zx.Arena,
    refs: std.atomic.Value(usize) = .init(1),
    count: usize = 0,
    fn ensure(slot: *?*SyntaxChunk, limit: usize) std.mem.Allocator.Error!*SyntaxChunk {
        if (slot.*) |chunk| {
            if (chunk.count < limit) return chunk;

            drop(slot);
        }

        const chunk = try default_backing.create(SyntaxChunk);

        chunk.* = .{ .arena = zx.Arena.init(std.heap.page_allocator) };
        slot.* = chunk;

        return chunk;
    }
    fn drop(slot: *?*SyntaxChunk) void {
        if (slot.*) |chunk| chunk.release();

        slot.* = null;
    }

    fn acquire(self: *SyntaxChunk) void {
        _ = self.refs.fetchAdd(1, .monotonic);
        self.count += 1;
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
    header_only: bool = false,
    fn init(digest: Digest, result: ModuleResult, chunk: ?*SyntaxChunk) Entry {
        const retained = if (result == .indexed) chunk else null;

        if (retained) |owner| owner.acquire();

        return .{ .digest = digest, .result = result, .text = result.text(), .chunk = retained };
    }
    fn parseAnalysis(allocator: std.mem.Allocator, bulk: bool, active: *?*SyntaxChunk, scratch: *zx.Arena, source: []const u8, path: []const u8, digest: Digest) zx.HostError!Entry {
        if (!bulk) return init(digest, try parser.parseAnalysisModuleIn(allocator, scratch, source, path), null);

        const chunk = try SyntaxChunk.ensure(active, Work.full_chunk_limit);
        const result = try parser.parseAnalysisModuleSplit(default_backing, chunk.arena.allocator(), scratch, source, path);
        const entry = init(digest, result, chunk);

        if (result == .indexed and result.indexed.output.generator) SyntaxChunk.drop(active);

        return entry;
    }
    fn releaseSyntax(self: *Entry) void {
        if (self.syntax_released) return;

        self.syntax_released = true;
        self.header_only = false;

        if (self.chunk == null) self.text = null;

        self.result.releaseSyntax();
        SyntaxChunk.drop(&self.chunk);
    }

    fn deinitResult(self: *Entry) void {
        self.result.deinit();
        SyntaxChunk.drop(&self.chunk);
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
        SyntaxChunk.drop(&self.chunk);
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
worker_scratches: []zx.Arena = &.{},
single_scratch: ?zx.Arena = null,
single_chunk: ?*SyntaxChunk = null,

fn releaseTransient(self: *Self) void {
    SyntaxChunk.drop(&self.single_chunk);

    if (self.single_scratch) |*scratch| scratch.deinit();

    self.single_scratch = null;

    if (self.worker_scratches.len == 0) return;
    for (self.worker_scratches) |*scratch| scratch.deinit();

    self.allocator.free(self.worker_scratches);

    self.worker_scratches = &.{};
}

pub fn deinit(self: *Self) void {
    self.releaseTransient();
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

/// Drop all syntax after indexing, keeping parser scratch pages for the body pass.
pub fn releaseHeaderSyntax(self: *Self) void {
    for (self.entries.values.items) |entry| entry.releaseSyntax();

    SyntaxChunk.drop(&self.single_chunk);
    self.release();
}

/// Drops retained AST syntax arenas once semantic IR has finished consuming them (one-shot builds).
pub fn releaseSyntax(self: *Self) void {
    self.releaseTransient();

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
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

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

pub fn get(self: *Self, source: []const u8, path: []const u8) zx.HostError!*const parser.Result {
    const entry = try self.getEntry(true, source, path);

    return &entry.result.native;
}

pub fn getModule(self: *Self, source: []const u8, path: []const u8) zx.HostError!*const ModuleResult {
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

pub fn getModuleVersion(self: *Self, source: []const u8, path: []const u8) zx.HostError!Version {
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

pub fn prefetchSubset(self: *Self, batch: *Prefetched, rows: []const usize) zx.HostError!void {
    try self.prefetchRows(batch, rows, false);
}

pub fn prefetchSubsetHeaders(self: *Self, batch: *Prefetched, rows: []const usize) zx.HostError!void {
    try self.prefetchRows(batch, rows, self.bulk_syntax);
}

fn prefetchRows(self: *Self, batch: *Prefetched, rows: []const usize, header_only: bool) zx.HostError!void {
    if (rows.len == 0) return;

    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const temp = scratch.allocator();
    const sub_sources = try temp.alloc(Source, rows.len);
    const sub_paths = try temp.alloc([]const u8, rows.len);
    const sub_output = try temp.alloc(?*const Entry, rows.len);

    for (rows, 0..) |row, i| {
        sub_sources[i] = batch.sources[row];
        sub_paths[i] = batch.paths[row];
    }

    try self.prefetchInto(sub_sources, sub_paths, sub_output, header_only);
    for (rows, sub_output) |row, entry| batch.entries[row] = entry;
}

pub fn prefetchSlice(self: *Self, sources: []const Source, paths: []const []const u8) zx.HostError!void {
    if (sources.len != 0) try self.prefetchInto(sources, paths, null, false);
}

/// Parses missing modules in parallel. The source and canonical path columns are borrowed until all workers finish.
pub fn prefetchRegistered(self: *Self, allocator: std.mem.Allocator, sources: []const Source, paths: []const []const u8) zx.HostError!Prefetched {
    var batch = try self.initPrefetched(allocator, sources, paths);

    errdefer batch.deinit(allocator);

    if (sources.len != 0) try self.prefetchInto(sources, paths, batch.entries, false);

    return batch;
}

fn prefetchInto(self: *Self, sources: []const Source, paths: []const []const u8, output: ?[]?*const Entry, header_only: bool) zx.HostError!void {
    var local: [32]Work.Job = undefined;
    const jobs = if (sources.len <= local.len) local[0..sources.len] else try std.heap.page_allocator.alloc(Work.Job, sources.len);

    defer if (sources.len > local.len) std.heap.page_allocator.free(jobs);
    @memset(jobs, .{});

    const direct = if (output == null and !header_only and self.bulk_syntax) blk: {
        var pending = false;

        for (jobs, paths, sources) |*job, path, source| {
            const found = self.entries.probe(path);
            const entry = found.existing orelse break :blk false;
            const text = entry.text orelse break :blk false;

            if (!(text.ptr == source.source.ptr and text.len == source.source.len) and !std.mem.eql(u8, text, source.source)) break :blk false;

            job.found = found;
            pending = pending or entry.syntax_released or entry.header_only;
        }

        if (!pending) return;

        break :blk true;
    } else false;

    const workers = @min(jobs.len, zx.parallel.width());
    const initialized = self.worker_scratches.len;

    if (initialized < workers) {
        self.worker_scratches = try self.allocator.realloc(self.worker_scratches, workers);

        for (self.worker_scratches[initialized..]) |*scratch| scratch.* = zx.Arena.init(std.heap.page_allocator);
    }

    const paths_column = zx.memory.borrowTextSlice(paths);
    const texts = zx.memory.borrowTextColumn("source", sources);
    const entries = self.entries.values.items;
    const Column = @FieldType(@FieldType(Work.Input, "cache"), "texts");

    var work: Work = .{
        .output = output,
        .worker_scratches = self.worker_scratches[0..workers],
        .entries = entries,
        .jobs = jobs,
        .sources = sources,
        .paths = paths,
        .bulk_syntax = self.bulk_syntax,
        .header_only = header_only,
        .input = if (direct) null else .{
            .cache = .{
                .keys = self.entries.keys.items,
                .buckets = .{ .values = self.entries.buckets },
                .capacity = self.entries.buckets.len,
                .texts = zx.memory.borrowReferenceColumnAs(Column, "text", entries),
                .digests = zx.memory.borrowReferenceColumnAs(Column, "digest", entries),
            },
            .sources = zx.columns.view(@FieldType(Work.Input, "sources"), .{ .paths = &paths_column, .texts = &texts }),
            .range = .{ .batch = 0, .participants = workers, .limit = jobs.len },
        },
    };

    zx.parallel.spread(Work, &work, Work.run, workers);

    errdefer for (jobs) |job| {
        if (job.parsed) |entry| {
            entry.deinitResult();
            default_backing.destroy(entry);
        }
    };

    for (jobs, paths, 0..) |*job, path, row| {
        const entry = job.parsed orelse continue;
        const adopted = try self.adopt(path, job.found orelse self.entries.probe(path), entry);

        if (output) |slots| slots[row] = adopted;

        default_backing.destroy(entry);

        job.parsed = null;
    }

    if (work.failed.load(.monotonic)) return error.OutOfMemory;
}

const Work = struct {
    const rule = zx.facade.Operation(facade, "ParseCacheWorker", "parse_cache_worker");
    const Input = rule.ValueInput;
    const header_chunk_limit = 64;
    const full_chunk_limit = 12;
    const Job = struct { found: ?Index.Slot = null, parsed: ?*Entry = null };

    input: ?Input,
    output: ?[]?*const Entry,
    worker_scratches: []zx.Arena,
    entries: []const *Entry,
    jobs: []Job,
    sources: []const Source,
    paths: []const []const u8,
    bulk_syntax: bool = false,
    header_only: bool = false,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),
    fn run(self: *Work, participant: usize) void {
        self.fill(&self.worker_scratches[participant]) catch self.failed.store(true, .monotonic);
    }
    fn parseMiss(self: *Work, active_chunk: *?*SyntaxChunk, scratch: *zx.Arena, row: usize, digest: Digest) zx.HostError!*Entry {
        const source = self.sources[row].source;
        const path = self.paths[row];
        const entry = try default_backing.create(Entry);

        errdefer default_backing.destroy(entry);

        if (self.bulk_syntax and self.header_only) {
            const header = try SyntaxChunk.ensure(active_chunk, header_chunk_limit);
            const result = try parser.parseHeaderModuleSplit(default_backing, header.arena.allocator(), scratch, source, path);
            entry.* = Entry.init(digest, result, header);
            entry.header_only = true;
        } else {
            entry.* = try Entry.parseAnalysis(default_backing, self.bulk_syntax, active_chunk, scratch, source, path, digest);
        }

        return entry;
    }
    fn fill(self: *Work, scratch: *zx.Arena) zx.HostError!void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        var active_chunk: ?*SyntaxChunk = null;

        defer SyntaxChunk.drop(&active_chunk);
        defer arena.deinit();

        while (!self.failed.load(.monotonic)) {
            const batch = self.next.fetchAdd(1, .monotonic);

            var input = self.input orelse {
                if (batch >= self.jobs.len) return;

                const entry = self.jobs[batch].found.?.existing.?;

                if (entry.syntax_released or entry.header_only)
                    self.jobs[batch].parsed = try self.parseMiss(&active_chunk, scratch, batch, entry.digest);

                continue;
            };

            input.range.batch = batch;
            var buffer: [4096]u8 = undefined;
            var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
            defer _ = arena.reset(.retain_capacity);

            const plan = rule.executeCanonical(temporary.allocator(), input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
                else => unreachable,
            };

            if (plan.finished) return;

            for (plan.hits) |hit| {
                const row: usize = @intCast(hit.row);
                const existing = self.entries[@intCast(hit.entry)];

                if (existing.syntax_released or (!self.header_only and existing.header_only)) {
                    self.jobs[row].parsed = try self.parseMiss(&active_chunk, scratch, row, existing.digest);
                } else if (self.output) |slots| slots[row] = existing;
            }

            for (plan.misses) |miss| {
                const row: usize = @intCast(miss.row);

                self.jobs[row].parsed = try self.parseMiss(&active_chunk, scratch, row, miss.digest[0..@sizeOf(Digest)].*);
            }
        }
    }
};

fn adopt(self: *Self, path: []const u8, found: Index.Slot, value: *const Entry) zx.HostError!*Entry {
    const entry = if (found.existing) |previous| entry: {
        if (self.bulk_syntax and previous.syntax_released and previous.result == .indexed) break :entry previous;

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

fn getEntry(self: *Self, comptime native: bool, source: []const u8, path: []const u8) zx.HostError!*Entry {
    const Probe = zx.facade.Operation(facade, "ParseCacheProbe", "parse_cache_probe");
    const Input = Probe.ValueInput;
    const Cached = @typeInfo(@FieldType(Input, "cached")).optional.child;
    const found = self.entries.probe(path);
    var cached: ?Cached = null;

    if (found.existing) |value| {
        if (!value.syntax_released and !value.header_only) {
            cached = .{ .text = value.text, .digest = &value.digest, .indexed = value.result == .indexed };
        } else if (!native and value.text != null) {
            const text = value.text.?;

            if ((text.ptr == source.ptr and text.len == source.len) or std.mem.eql(u8, text, source))
                return self.parseAndAdopt(false, found, source, path, value.digest);
        }
    }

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

    return self.parseAndAdopt(probe.action != .ParseModule, found, source, path, probe.digest.?[0..@sizeOf(Digest)].*);
}

fn parseAndAdopt(self: *Self, native: bool, found: Index.Slot, source: []const u8, path: []const u8, digest: Digest) zx.HostError!*Entry {
    var prepared = if (native)
        Entry.init(digest, .{ .native = try parser.parse(self.allocator, source, path) }, null)

    else blk: {
        if (self.single_scratch == null) self.single_scratch = zx.Arena.init(std.heap.page_allocator);

        break :blk try Entry.parseAnalysis(self.allocator, self.bulk_syntax, &self.single_chunk, &self.single_scratch.?, source, path, digest);
    };

    errdefer prepared.deinitResult();

    return self.adopt(path, found, &prepared);
}
