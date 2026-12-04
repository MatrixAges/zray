const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const zx = @import("zx");
const facade = @import("generated_frontend_modules_facade");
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

    const rule = zx.facade.Operation(facade, "ParseCacheRetire", "parse_cache_retire");
    const Input = std.meta.Child(rule.Input);
    const memory = zx.memory;

    const marks = if (published)
        memory.borrowNestedColumn(bool, &.{ "retention", "keep_on_publish" }, versions)
    else
        memory.borrowNestedColumn(bool, &.{ "retention", "keep_on_abort" }, versions);

    const capacities = memory.borrowReadColumn(usize, "capacity", versions);

    var input: Input = .{
        .marks = zx.columns.pointer(@FieldType(Input, "marks"), &marks),
        .capacities = zx.columns.pointer(@FieldType(Input, "capacities"), &capacities),
        .first = 0,
    };

    while (input.first < versions.len) {
        const batch = fixed(rule, input);
        const end: usize = @intCast(batch.end);
        var retained = batch.retained;

        for (versions[@intCast(input.first)..end]) |*version| {
            if (retained & 1 != 0) self.replaced.appendAssumeCapacity(version.result) else version.result.deinit();

            retained >>= 1;
        }

        self.retained_capacity += @intCast(batch.capacity);
        input.first = end;
    }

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

/// Parses missing modules in parallel. The source and canonical path columns are borrowed until all workers finish.
pub fn prefetchRegistered(self: *Self, allocator: std.mem.Allocator, sources: []const Source, paths: []const []const u8) std.mem.Allocator.Error!Prefetched {
    std.debug.assert(sources.len == paths.len);

    const entries = try allocator.alloc(*const Entry, sources.len);

    errdefer allocator.free(entries);

    if (entries.len != 0) try self.prefetchInto(sources, paths, entries);

    return .{ .cache = self, .sources = sources, .paths = paths, .entries = entries };
}

fn prefetchInto(self: *Self, sources: []const Source, paths: []const []const u8, output: []*const Entry) std.mem.Allocator.Error!void {
    const jobs = try self.allocator.alloc(?*Entry, output.len);

    defer self.allocator.free(jobs);
    @memset(jobs, null);

    const workers = @min(jobs.len, zx.parallel.width());
    const paths_column = zx.memory.borrowTextSlice(paths);
    const texts = zx.memory.borrowTextColumn("source", sources);
    const entries = self.entries.values.items;
    const Column = std.meta.Child(@FieldType(std.meta.Child(@FieldType(Work.Input, "cache")), "texts"));
    const cached_text = zx.memory.borrowReferenceColumnAs(Column, "text", entries);
    const cached_digest = zx.memory.borrowReferenceColumnAs(Column, "digest", entries);

    var work: Work = .{
        .output = output,
        .entries = entries,
        .jobs = jobs,
        .input = .{
            .cache = &.{
                .keys = self.entries.keys.items,
                .buckets = &.{ .values = self.entries.buckets },
                .capacity = self.entries.buckets.len,
                .texts = &cached_text,
                .digests = &cached_digest,
            },
            .sources = &zx.columns.view(std.meta.Child(@FieldType(Work.Input, "sources")), .{ .paths = &paths_column, .texts = &texts }),
            .range = &.{ .batch = 0, .participants = workers, .limit = jobs.len },
        },
    };

    zx.parallel.spread(Work, &work, Work.run, workers);

    var published: usize = 0;

    defer for (jobs[published..]) |job| {
        if (job) |entry| {
            entry.result.deinit();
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
    const Input = std.meta.Child(rule.Input);

    input: Input,
    output: []*const Entry,
    entries: []const *Entry,
    jobs: []?*Entry,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),
    fn run(self: *Work, _: usize) void {
        self.fill() catch self.failed.store(true, .monotonic);
    }
    fn fill(self: *Work) std.mem.Allocator.Error!void {
        var scratch = zx.Arena.init(default_backing);
        var arena = std.heap.ArenaAllocator.init(default_backing);
        var input = self.input;
        var range = input.range.*;

        defer scratch.deinit();
        defer arena.deinit();

        input.range = &range;

        while (!self.failed.load(.monotonic)) {
            range.batch = self.next.fetchAdd(1, .monotonic);
            var buffer: [4096]u8 = undefined;
            var temporary = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
            defer _ = arena.reset(.retain_capacity);

            const plan = rule.executeIn(temporary.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                else => unreachable,
            };

            if (plan.finished) return;

            for (plan.hits) |hit| self.output[@intCast(hit.row)] = self.entries[@intCast(hit.entry)];

            for (plan.misses) |miss| {
                const entry = try default_backing.create(Entry);

                errdefer default_backing.destroy(entry);

                const parsed = try parser.parseAnalysisModuleIn(std.heap.smp_allocator, &scratch, miss.source, miss.path);
                entry.* = .init(miss.digest[0..@sizeOf(Digest)].*, parsed);

                self.jobs[@intCast(miss.row)] = entry;
            }
        }
    }
};

fn adopt(self: *Self, path: []const u8, found: Index.Slot, value: *const Entry) std.mem.Allocator.Error!*Entry {
    const entry = if (found.existing) |previous| entry: {
        const rule = zx.facade.Operation(facade, "ParseCacheReplacement", "parse_cache_replacement");

        const decision = fixed(rule, .{
            .keeps_replaced = self.keeps_replaced,
            .transactional = self.transactional,
            .mark = previous.mark,
            .published = self.clock.published,
            .pending = self.transient.items.len,
        });

        switch (decision.action) {
            .Discard => previous.result.deinit(),
            .Keep => {
                try self.replaced.ensureUnusedCapacity(self.allocator, 1);

                self.replaced.appendAssumeCapacity(previous.result);
                self.retained_capacity += previous.result.queryCapacity();
            },
            .Queue => {
                const reserve: usize = @intCast(decision.reserve);

                if (reserve != 0) try self.replaced.ensureUnusedCapacity(self.allocator, reserve);

                try self.transient.append(self.allocator, .{
                    .result = previous.result,
                    .retention = .{ .keep_on_publish = decision.keep_on_publish, .keep_on_abort = decision.keep_on_abort },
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

const Probe = zx.facade.Operation(facade, "ParseCacheProbe", "parse_cache_probe");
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
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = Probe.executeValue(scratch.allocator(), input) catch unreachable;

    if (result.digest) |value| digest.* = value[0..digest.len].*;

    return result.action;
}

fn FixedResult(comptime Rule: type) type {
    return if (@typeInfo(Rule.Output) == .pointer) std.meta.Child(Rule.Output) else Rule.Output;
}

fn fixed(comptime Rule: type, input: Rule.ValueInput) FixedResult(Rule) {
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const result = Rule.executeValue(scratch.allocator(), input) catch unreachable;

    return if (@typeInfo(Rule.Output) == .pointer) result.* else result;
}
