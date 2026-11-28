const std = @import("std");
const zx = @import("zx");
const parser = @import("../frontend/parse.zig");
const retention = @import("cache_retention.zig");
const Index = @import("source_index/growing.zig").Map(*Entry);
const Self = @This();
pub const ModuleResult = parser.ModuleResult;
pub const indexed_enabled = @import("../frontend/module_result.zig").indexed_enabled;
const generated = @import("parser_options").generated_parser;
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

const Transient = struct { result: ModuleResult, retention: retention.Retention };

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

    if (comptime generated) {
        const rule = @import("generated_parse_cache_retire");
        const memory = zx.memory;

        const marks = if (published)
            memory.borrowNestedColumn(bool, &.{ "retention", "keep_on_publish" }, versions)
        else
            memory.borrowNestedColumn(bool, &.{ "retention", "keep_on_abort" }, versions);

        var scratch = std.heap.FixedBufferAllocator.init(&.{});
        var first: usize = 0;

        while (first < versions.len) {
            const count = @min(@bitSizeOf(u64), versions.len - first);

            const input: std.meta.Child(rule.Input) = .{
                .marks = @ptrCast(&marks),
                .first = first,
                .count = count,
            };

            var retained = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;

            for (versions[first .. first + count]) |*version| {
                self.retireVersion(&version.result, retained & 1 != 0);

                retained >>= 1;
            }

            first += count;
        }
    } else {
        for (versions) |*version| self.retireVersion(&version.result, version.retention.keep(published));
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

/// The digest of the source last parsed for `path`.
pub fn sourceDigest(self: *const Self, path: []const u8) ?[32]u8 {
    const entry = self.entries.get(path) orelse return null;

    return entry.digest;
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

const Requests = struct {
    items: []const Request,
    fn at(self: Requests, row: usize) Request {
        return self.items[row];
    }
};

const Registered = struct {
    sources: []const Source,
    paths: []const []const u8,
    fn at(self: Registered, row: usize) Request {
        return .{ .source = self.sources[row].source, .path = self.paths[row] };
    }
};

/// Parses on all cores the modules `getModule` has no current result for, so a later walk over them only reads. Each
/// result keeps its own arena over the thread-safe page-level allocator, whichever thread parsed it.
pub fn prefetch(self: *Self, requests: []const Request) std.mem.Allocator.Error!void {
    return self.prefetchInto(Requests{ .items = requests }, requests.len, ModuleResult, null);
}

/// Fills the result for each request in the same order. Paths must be distinct. The views remain valid under
/// the same conditions as `getModule` results.
pub fn prefetchModules(self: *Self, requests: []const Request, modules: []*const ModuleResult) std.mem.Allocator.Error!void {
    std.debug.assert(requests.len == modules.len);

    return self.prefetchInto(Requests{ .items = requests }, requests.len, ModuleResult, modules);
}

/// The source and canonical path columns are borrowed until all workers finish.
pub fn prefetchRegistered(self: *Self, allocator: std.mem.Allocator, sources: []const Source, paths: []const []const u8) std.mem.Allocator.Error!Prefetched {
    std.debug.assert(sources.len == paths.len);

    const entries = try allocator.alloc(*const Entry, sources.len);

    errdefer allocator.free(entries);

    try self.prefetchInto(Registered{ .sources = sources, .paths = paths }, sources.len, Entry, entries);

    return .{ .cache = self, .sources = sources, .paths = paths, .entries = entries };
}

fn prefetchInto(self: *Self, requests: anytype, count: usize, comptime Output: type, outputs: ?[]*const Output) std.mem.Allocator.Error!void {
    if (count == 0) return;

    const parallel = zx.parallel;
    const results = try self.allocator.alloc(?*Entry, count);

    defer self.allocator.free(results);

    const workers = @min(count, parallel.width());
    const staging = try self.allocator.alloc(std.heap.ArenaAllocator, workers);

    defer self.allocator.free(staging);
    defer for (staging) |*arena| arena.deinit();
    @memset(results, null);
    @memset(staging, .init(std.heap.smp_allocator));

    const output: BatchOutput = binding: {
        const views = outputs orelse break :binding .none;

        break :binding if (Output == Entry) .{ .entries = views } else .{ .modules = views };
    };

    if (comptime generated) {
        const ready = try self.allocator.alloc(bool, count);

        defer self.allocator.free(ready);
        @memset(ready, false);

        const memory = zx.memory;
        const registered = comptime @hasField(@TypeOf(requests), "paths");
        const paths = if (registered) memory.borrowTextSlice(requests.paths) else memory.borrowTextColumn("path", requests.items);
        const texts = memory.borrowTextColumn("source", if (registered) requests.sources else requests.items);

        var work: ParseWork = .{
            .cache = self,
            .paths = &paths,
            .texts = &texts,
            .results = results,
            .ready = ready,
            .output = output,
            .staging = staging,
        };

        parallel.spread(ParseWork, &work, ParseWork.run, workers);

        return self.publishPrefetched(requests, &work);
    }

    const Seed = struct {
        cache: *const Self,
        requests: @TypeOf(requests),
        results: []?*Entry,
        output: BatchOutput,
        staging: []std.heap.ArenaAllocator,
        batch_size: usize,
        next: std.atomic.Value(usize) = .init(0),
        failed: std.atomic.Value(bool) = .init(false),
        fn run(work: *@This(), participant: usize) void {
            var scratch = zx.Arena.init(std.heap.page_allocator);

            defer scratch.deinit();

            const staged = work.staging[participant].allocator();

            while (!work.failed.load(.monotonic)) {
                const first = work.next.fetchAdd(work.batch_size, .monotonic);

                if (first >= work.results.len) return;

                const end = first + @min(work.batch_size, work.results.len - first);

                for (first..end) |index| {
                    const request = work.requests.at(index);
                    const existing = work.cache.entries.get(request.path);
                    var digest: Digest = undefined;

                    if (lookup(existing, request.source, false, &digest) == .Reuse) {
                        if (work.output != .none) work.output.bind(index, existing.?);
                    } else work.results[index] = stageResult(staged, &scratch, request, digest) catch {
                        work.failed.store(true, .monotonic);

                        return;
                    };
                }
            }
        }
    };

    const batch_size = @min(max_parse_batch, @max(1, count / workers));

    var work: Seed = .{
        .cache = self,
        .requests = requests,
        .results = results,
        .output = output,
        .staging = staging,
        .batch_size = batch_size,
    };

    parallel.spread(Seed, &work, Seed.run, workers);

    var kept: usize = 0;

    errdefer for (results[kept..]) |result| if (result) |value| value.result.deinit();

    for (results, 0..) |result, index| {
        if (result) |value| {
            const path = requests.at(index).path;
            const entry = try self.adopt(path, self.entries.probe(path), value);

            if (output != .none) output.bind(index, entry);
        }

        kept += 1;
    }

    if (work.failed.load(.monotonic)) return error.OutOfMemory;
}

const BatchOutput = union(enum) {
    none,
    entries: []*const Entry,
    modules: []*const ModuleResult,
    fn bind(self: BatchOutput, index: usize, entry: *const Entry) void {
        switch (self) {
            .none => unreachable,
            .entries => |views| views[index] = entry,
            .modules => |views| views[index] = &entry.result,
        }
    }
};

const ParseWork = struct {
    cache: *const Self,
    paths: *const zx.memory.TextColumn,
    texts: *const zx.memory.TextColumn,
    results: []?*Entry,
    ready: []bool,
    output: BatchOutput,
    staging: []std.heap.ArenaAllocator,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),
    const rule = @import("generated_parse_cache_worker");
    const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    const Publisher = struct {
        work: *ParseWork,
        staged: std.mem.Allocator,
        scratch: *zx.Arena,
        store_0: *StoreState,
        pub fn commit(self: *Publisher, pending: anytype) std.mem.Allocator.Error!void {
            const next = pending.store_0 orelse return;
            const work = self.work;
            const entries = work.cache.entries.values.items;

            for (next.work) |item| {
                const row: usize = @intCast(item.row);

                if (item.miss) |miss| {
                    work.results[row] = try stageResult(self.staged, self.scratch, .{ .path = miss.path, .source = miss.source }, miss.digest[0..@sizeOf(Digest)].*);
                    work.ready[row] = true;
                } else {
                    work.output.bind(row, entries[@intCast(item.hit.?)]);
                }
            }

            self.store_0.* = next;
        }
    };
    fn run(work: *ParseWork, participant: usize) void {
        const memory = zx.memory;
        var scratch = zx.Arena.init(std.heap.page_allocator);

        defer scratch.deinit();

        const staged = work.staging[participant].allocator();
        const entries = &work.cache.entries;
        const input_type = std.meta.Child(rule.Input);
        const Cache = std.meta.Child(@FieldType(input_type, "cache"));
        const Column = std.meta.Child(@FieldType(Cache, "texts"));
        const cached_text = memory.borrowReferenceColumnAs(Column, "text", entries.values.items);
        const cached_digest = memory.borrowReferenceColumnAs(Column, "digest", entries.values.items);
        var batch_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer batch_arena.deinit();

        const width = @min(max_parse_batch, @max(1, work.results.len / work.staging.len));

        const cache_view: Cache = .{
            .keys = entries.keys.items,
            .buckets = @ptrCast(&entries.buckets),
            .capacity = entries.buckets.len,
            .texts = &cached_text,
            .digests = &cached_digest,
        };

        const sources_view: std.meta.Child(@FieldType(input_type, "sources")) = .{
            .paths = @ptrCast(work.paths),
            .texts = @ptrCast(work.texts),
        };

        while (!work.failed.load(.monotonic)) {
            const first = work.next.fetchAdd(width, .monotonic);

            if (first >= work.results.len) return;

            const range_view: std.meta.Child(@FieldType(input_type, "range")) = .{ .first = first, .count = @min(width, work.results.len - first) };

            const input: input_type = .{
                .cache = &cache_view,
                .sources = &sources_view,
                .range = &range_view,
                .has_output = work.output != .none,
            };

            const ok = ok: {
                defer _ = batch_arena.reset(.retain_capacity);
                var batch_buf: [4096]u8 = undefined;
                var batch_fallback = std.heap.BufferFirstAllocator.init(&batch_buf, batch_arena.allocator());
                var state: std.meta.Child(StoreState) = .{ .work = &.{} };
                var state_ptr: StoreState = &state;
                var publisher: Publisher = .{ .work = work, .staged = staged, .scratch = &scratch, .store_0 = &state_ptr };

                break :ok rule.executeIn(batch_fallback.allocator(), &input, &publisher) catch |err| switch (@as(anyerror, err)) {
                    error.OutOfMemory => false,
                    else => unreachable,
                };
            };

            if (!ok) {
                work.failed.store(true, .monotonic);

                return;
            }
        }
    }
};

fn stageResult(staged: std.mem.Allocator, scratch: *zx.Arena, request: Request, digest: Digest) std.mem.Allocator.Error!*Entry {
    const entry = try staged.create(Entry);
    const result = try parser.parseAnalysisModuleIn(std.heap.smp_allocator, scratch, request.source, request.path);
    entry.* = .init(digest, result);

    return entry;
}

fn publishPrefetched(self: *Self, requests: anytype, work: *const ParseWork) std.mem.Allocator.Error!void {
    const rule = @import("generated_parse_cache_publish");
    const results = work.results;

    const input: std.meta.Child(rule.Input) = .{
        .ready = work.ready,
        .worker_failed = work.failed.load(.monotonic),
    };

    var committed: usize = 0;

    errdefer for (results[committed..]) |candidate| {
        if (candidate) |entry| entry.result.deinit();
    };

    var arena = std.heap.ArenaAllocator.init(self.allocator);

    defer arena.deinit();

    var buffer: [4096]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const plan = rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    for (plan.rows) |selected| {
        const row: usize = @intCast(selected);
        const path = requests.at(row).path;
        const entry = try self.adopt(path, self.entries.probe(path), results[row].?);

        if (work.output != .none) work.output.bind(row, entry);

        committed = row + 1;
    }

    if (plan.worker_failed) return error.OutOfMemory;
}

const Adoption = struct {
    cache: *Self,
    path: []const u8,
    found: Index.Slot,
    fn replace(self: *const Adoption, entry: *Entry, value: *const Entry) std.mem.Allocator.Error!void {
        try self.cache.replace(entry);

        entry.* = value.*;
        entry.mark = self.cache.clock.current;
        self.cache.parsed += 1;
    }
    fn insert(self: *const Adoption, value: *const Entry) std.mem.Allocator.Error!*Entry {
        const cache = self.cache;
        const slot = try cache.entries.prepare(cache.allocator, self.path, self.found.position);
        const key = try cache.allocator.dupe(u8, self.path);

        errdefer cache.allocator.free(key);

        const entry = try cache.allocator.create(Entry);
        entry.* = value.*;
        entry.mark = cache.clock.current;

        cache.entries.append(slot, key, entry);

        cache.parsed += 1;

        return entry;
    }
};

fn adopt(self: *Self, path: []const u8, found: Index.Slot, value: *Entry) std.mem.Allocator.Error!*Entry {
    const adoption: Adoption = .{ .cache = self, .path = path, .found = found };
    const has_existing = found.existing != null;

    const replace_existing = if (comptime generated) decision: {
        const rule = @import("generated_parse_cache_adopt");
        var scratch = std.heap.FixedBufferAllocator.init(&.{});

        break :decision (rule.executeValue(scratch.allocator(), has_existing) catch unreachable) == .Replace;
    } else has_existing;

    if (replace_existing) {
        const entry = found.existing.?;

        try adoption.replace(entry, value);

        return entry;
    }

    return adoption.insert(value);
}

const Replacement = struct {
    cache: *Self,
    entry: *const Entry,
    fn discard(self: *const Replacement) void {
        var owned = self.entry.result;

        owned.deinit();
    }
    fn keep(self: *const Replacement) std.mem.Allocator.Error!void {
        try self.cache.replaced.append(self.cache.allocator, self.entry.result);

        self.cache.retained_capacity += self.entry.result.queryCapacity();
    }
    fn queue(self: *const Replacement, plan: retention.Retention) std.mem.Allocator.Error!void {
        const cache = self.cache;

        if (plan.keep_on_abort) try cache.replaced.ensureUnusedCapacity(cache.allocator, cache.transient.items.len + 1);
        try cache.transient.append(cache.allocator, .{ .result = self.entry.result, .retention = plan });
    }
};

fn replace(self: *Self, entry: *const Entry) std.mem.Allocator.Error!void {
    const replacement: Replacement = .{ .cache = self, .entry = entry };

    if (comptime generated) {
        const rule = @import("generated_parse_cache_replacement");

        const input: std.meta.Child(rule.Input) = .{
            .keeps_replaced = self.keeps_replaced,
            .transactional = self.transactional,
            .mark = entry.mark,
            .published = self.clock.published,
        };

        var buffer: [128]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const decision = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;

        return switch (decision.action) {
            .Discard => replacement.discard(),
            .Keep => replacement.keep(),
            .Queue => replacement.queue(.{
                .keep_on_publish = decision.keep_on_publish,
                .keep_on_abort = decision.keep_on_abort,
            }),
        };
    }

    if (!self.keeps_replaced) return replacement.discard();
    if (!self.transactional) return replacement.keep();

    return replacement.queue(self.clock.classify(entry.mark));
}

fn getEntry(self: *Self, comptime native: bool, source: []const u8, path: []const u8) std.mem.Allocator.Error!*Entry {
    var digest: [32]u8 = undefined;
    const found = self.entries.probe(path);

    switch (lookup(found.existing, source, native, &digest)) {
        .Reuse => {
            self.reused += 1;

            return found.existing.?;
        },
        .Upgrade => digest = found.existing.?.digest,
        .Parse => {},
    }

    var prepared = Entry.init(digest, if (native)
        .{ .native = try parser.parse(self.allocator, source, path) }
    else
        try parser.parseAnalysisModule(self.allocator, source, path));

    errdefer prepared.result.deinit();

    return self.adopt(path, found, &prepared);
}

const Probe = if (generated) @import("generated_parse_cache_probe") else void;
const Action = if (generated) @FieldType(@typeInfo(@TypeOf(Probe.executeValue(undefined, undefined))).error_union.payload, "action") else enum { Reuse, Upgrade, Parse };

fn lookup(entry: ?*const Entry, source: []const u8, native: bool, digest: *Digest) Action {
    if (comptime generated) {
        const Input = std.meta.Child(Probe.Input);
        const Cached = std.meta.Child(@typeInfo(@FieldType(Input, "cached")).optional.child);

        const cached: Cached = if (entry) |value| .{
            .text = value.text,
            .digest = &value.digest,
            .indexed = value.result == .indexed,
        } else undefined;

        const input: Input = .{ .source = source, .native = native, .cached = if (entry != null) &cached else null };
        var buffer: [256]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&buffer);
        const result = zx.columns.invoke(Probe.executeValue, fixed.allocator(), &input) catch unreachable;

        if (result.digest) |value| digest.* = value[0..digest.len].*;

        return result.action;
    }

    if (entry) |cached| {
        if (cached.text) |text| {
            if (zx.bytes.equal(text, source)) return if (native and cached.result == .indexed) .Upgrade else .Reuse;
        }
    }

    zx.Sha256.hash(source, digest, .{});

    const previous = entry orelse return .Parse;

    if (!std.mem.eql(u8, &previous.digest, digest)) return .Parse;

    return if (native and previous.result == .indexed) .Upgrade else .Reuse;
}
