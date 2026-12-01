const std = @import("std");
const zx = @import("zx");
const parser = @import("../frontend/parse.zig");
const retention = @import("cache_retention.zig");
const Index = @import("source_index.zig").Growing(*Entry);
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
            const input: std.meta.Child(rule.Input) = .{
                .marks = @ptrCast(&marks),
                .first = first,
            };

            const batch = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;
            const end: usize = @intCast(batch.end);
            var retained = batch.retained;

            for (versions[first..end]) |*version| {
                self.retireVersion(&version.result, retained & 1 != 0);

                retained >>= 1;
            }

            first = end;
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
    @memset(staging, .init(std.heap.smp_allocator));

    if (comptime generated) {
        const memory = zx.memory;
        const paths = memory.borrowTextSlice(requests.paths);
        const texts = memory.borrowTextColumn("source", requests.sources);

        var work: ParseWork = .{
            .cache = self,
            .paths = &paths,
            .texts = &texts,
            .results = results,
            .output = output,
            .staging = staging,
        };

        parallel.spread(ParseWork, &work, ParseWork.run, workers);

        return self.publishPrefetched(requests, &work);
    }

    const Seed = struct {
        cache: *const Self,
        requests: Registered,
        results: []?*Entry,
        output: []*const Entry,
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
                        work.output[index] = existing.?;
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

            output[index] = try self.adopt(path, self.entries.probe(path), value);
        }

        kept += 1;
    }

    if (work.failed.load(.monotonic)) return error.OutOfMemory;
}

const ParseWork = struct {
    cache: *const Self,
    paths: *const zx.memory.TextColumn,
    texts: *const zx.memory.TextColumn,
    results: []?*Entry,
    output: []*const Entry,
    staging: []std.heap.ArenaAllocator,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),
    const rule = @import("generated_parse_cache_worker");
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
            };

            defer _ = batch_arena.reset(.retain_capacity);
            var batch_buf: [4096]u8 = undefined;
            var batch_fallback = std.heap.BufferFirstAllocator.init(&batch_buf, batch_arena.allocator());

            work.parseBatch(staged, &scratch, batch_fallback.allocator(), &input) catch {
                work.failed.store(true, .monotonic);

                return;
            };
        }
    }
    fn parseBatch(work: *ParseWork, staged: std.mem.Allocator, scratch: *zx.Arena, temporary: std.mem.Allocator, input: rule.Input) std.mem.Allocator.Error!void {
        const items = rule.executeIn(temporary, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        const entries = work.cache.entries.values.items;

        for (items) |item| {
            const row: usize = @intCast(item.row);

            if (item.miss) |miss| {
                work.results[row] = try stageResult(staged, scratch, .{ .path = miss.path, .source = miss.source }, miss.digest[0..@sizeOf(Digest)].*);
            } else {
                work.output[row] = entries[@intCast(item.hit.?)];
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

fn publishPrefetched(self: *Self, requests: Registered, work: *const ParseWork) std.mem.Allocator.Error!void {
    const rule = @import("generated_parse_cache_publish");
    const results = work.results;

    var input: std.meta.Child(rule.Input) = .{
        .entries = &.{ .items = std.mem.sliceAsBytes(results), .stride = @sizeOf(?*Entry) },
        .first = 0,
        .worker_failed = work.failed.load(.monotonic),
    };

    var committed: usize = 0;

    errdefer for (results[committed..]) |candidate| {
        if (candidate) |entry| entry.result.deinit();
    };

    var buffer: [256]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    while (true) {
        scratch.reset();

        const plan = zx.columns.invoke(rule.executeValue, scratch.allocator(), @as(*const std.meta.Child(rule.Input), &input)) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        var selected = plan.selected;

        while (selected != 0) {
            const row: usize = @intCast(input.first + @ctz(selected));
            const path = requests.paths[row];

            work.output[row] = try self.adopt(path, self.entries.probe(path), results[row].?);
            committed = row + 1;
            selected &= selected - 1;
        }

        switch (plan.status) {
            .Complete => return,
            .WorkerFailed => return error.OutOfMemory,
            .Continue => input.first = plan.end,
        }
    }
}

const Adoption = struct {
    cache: *Self,
    path: []const u8,
    found: Index.Slot,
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
    fn queue(self: *const Replacement, plan: retention.Retention, reserve: ?usize) std.mem.Allocator.Error!void {
        const cache = self.cache;

        if (reserve) |count| try cache.replaced.ensureUnusedCapacity(cache.allocator, count);
        try cache.transient.append(cache.allocator, .{ .result = self.entry.result, .retention = plan });
    }
};

fn adopt(self: *Self, path: []const u8, found: Index.Slot, value: *Entry) std.mem.Allocator.Error!*Entry {
    const adoption: Adoption = .{ .cache = self, .path = path, .found = found };
    const entry = found.existing;

    if (comptime generated) {
        const rule = @import("generated_parse_cache_replacement");

        const input: std.meta.Child(rule.Input) = .{
            .keeps_replaced = self.keeps_replaced,
            .transactional = self.transactional,
            .mark = if (entry) |previous| previous.mark else null,
            .published = self.clock.published,
            .pending = self.transient.items.len,
        };

        var buffer: [128]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const decision = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch unreachable;

        if (decision.action == .Insert) return adoption.insert(value);

        const replacement: Replacement = .{ .cache = self, .entry = entry.? };

        switch (decision.action) {
            .Insert => unreachable,
            .Discard => replacement.discard(),
            .Keep => try replacement.keep(),
            .Queue => try replacement.queue(.{
                .keep_on_publish = decision.keep_on_publish,
                .keep_on_abort = decision.keep_on_abort,
            }, if (decision.reserve) |count| @intCast(count) else null),
        }
    } else {
        const previous = entry orelse return adoption.insert(value);
        const replacement: Replacement = .{ .cache = self, .entry = previous };

        if (!self.keeps_replaced) {
            replacement.discard();
        } else if (!self.transactional) {
            try replacement.keep();
        } else {
            const plan = self.clock.classify(previous.mark);

            try replacement.queue(plan, if (plan.keep_on_abort) self.transient.items.len + 1 else null);
        }
    }

    const current = entry.?;

    current.* = value.*;
    current.mark = self.clock.current;
    self.parsed += 1;

    return current;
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

const Probe = if (generated) @import("generated_parse_cache_probe") else void;
const Action = if (generated) @FieldType(@typeInfo(@TypeOf(Probe.executeValue(undefined, undefined))).error_union.payload, "action") else enum { Reuse, Upgrade, ParseNative, ParseModule };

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
            if (zx.bytes.equal(text, source)) return .Reuse;
        }
    }

    zx.Sha256.hash(source, digest, .{});

    const parse: Action = if (native) .ParseNative else .ParseModule;
    const previous = entry orelse return parse;

    if (!std.mem.eql(u8, &previous.digest, digest)) return parse;

    return .Reuse;
}
