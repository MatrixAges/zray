const std = @import("std");
const generating = @import("genz").zx.modules;
const Batch = @import("modules.zig").Batch;
const Cache = @import("cache.zig");
const generated = @import("parser_options").generated_parser;
const zx = @import("zx");
/// One unit to generate and the batch whose program and facts it comes from.
const Job = struct { batch: *const Batch, unit: generating.Unit };

/// Public entries, the shared types file, then reachable functions. Regeneration borrows
/// positions in the same function table, so workers can resolve a job without copying it.
pub const Jobs = struct {
    batch: *const Batch,
    entries: []const Batch = &.{},
    types: bool = false,
    functions: []const generating.FunctionUnit,
    positions: ?[]const u64 = null,
    fn count(self: Jobs) usize {
        const functions = if (self.positions) |positions| positions.len else self.functions.len;

        return self.entries.len + @intFromBool(self.types) + functions;
    }
    fn seedAt(self: Jobs, position: usize) Job {
        if (position < self.entries.len) return .{ .batch = &self.entries[position], .unit = .entry };

        const offset = position - self.entries.len;

        if (self.types and offset == 0) return .{ .batch = self.batch, .unit = .types };

        const row = offset - @intFromBool(self.types);
        const index = if (self.positions) |positions| positions[row] else row;

        return .{ .batch = self.batch, .unit = self.functions[index].unit() };
    }
};

fn locate(jobs: *const Jobs, route: anytype) Job {
    const index: usize = @intCast(route.index);

    return switch (route.kind) {
        .Entry => .{ .batch = &jobs.entries[index], .unit = .entry },
        .Types => .{ .batch = jobs.batch, .unit = .types },
        .Function => .{ .batch = jobs.batch, .unit = .{ .function = @fromBackingInt(@intCast(index)) } },
        .Regular => .{ .batch = jobs.batch, .unit = .{ .regular = @fromBackingInt(@intCast(index)) } },
    };
}

fn runWorker(task: anytype, context: anytype, count: usize, pending: ?[]const u64) void {
    if (comptime !generated) {
        while (task.failure.load(.monotonic) == 0) {
            const row = task.next.fetchAdd(1, .monotonic);

            if (row >= count) return;

            const position = if (pending) |positions| positions[row] else row;

            context.step(row, task.jobs.seedAt(position)) catch |err| {
                _ = task.failure.cmpxchgStrong(0, @intFromError(err), .monotonic, .monotonic);

                return;
            };
        }

        return;
    }

    const worker = @import("generated_function_source_worker");
    const Input = std.meta.Child(worker.Input);
    const View = std.meta.Child(@FieldType(Input, "jobs"));
    const jobs = task.jobs;
    const ids = zx.memory.borrowReadColumn(zx.ir.FunctionId, "id", jobs.functions);
    const regular = zx.memory.borrowReadColumn(bool, "regular", jobs.functions);

    const functions: std.meta.Child(@FieldType(View, "functions")) = .{
        .ids = @ptrCast(&ids),
        .regular = @ptrCast(&regular),
        .count = jobs.functions.len,
    };

    const view: View = .{
        .entries = jobs.entries.len,
        .types = jobs.types,
        .functions = &functions,
        .selected = jobs.positions,
    };

    var route_buffer: [128]u8 = undefined;
    var route_scratch = std.heap.FixedBufferAllocator.init(&route_buffer);

    while (task.failure.load(.monotonic) == 0) {
        const row = task.next.fetchAdd(1, .monotonic);

        if (row >= count) return;

        const input: Input = .{
            .jobs = &view,
            .position = if (pending) |positions| positions[row] else row,
        };

        route_scratch.reset();

        const route = zx.columns.invoke(worker.executeValue, route_scratch.allocator(), &input) catch unreachable;

        context.step(row, locate(jobs, route)) catch |err| {
            _ = task.failure.cmpxchgStrong(0, @intFromError(err), .monotonic, .monotonic);

            return;
        };
    }
}

/// Identifies every unit and fetches its cached source.
const Search = struct {
    jobs: *const Jobs,
    lookups: []Batch.Lookup,
    fetched: []Cache.Fetched,
    next: std.atomic.Value(usize) = .init(0),
    failure: std.atomic.Value(u32) = .init(0),
    fn run(self: *Search, arena: *std.heap.ArenaAllocator) void {
        var context = SearchWorker{ .task = self, .allocator = arena.allocator() };

        runWorker(self, &context, self.lookups.len, null);
    }
};

const SearchWorker = struct {
    task: *Search,
    allocator: std.mem.Allocator,
    fn step(self: *SearchWorker, row: usize, job: Job) generating.Error!void {
        const cache = job.batch.cache orelse return;
        const found = try job.batch.identify(self.allocator, job.unit);

        self.task.lookups[row] = found;
        self.task.fetched[row] = try cache.fetch(found.name, found.key, .shared);
    }
};

/// Generates every unit no cached source covers.
const Work = struct {
    jobs: *const Jobs,
    pending: ?[]const u64,
    results: []Publication.Result,
    next: std.atomic.Value(usize) = .init(0),
    failure: std.atomic.Value(u32) = .init(0),
    fn run(self: *Work, arena: *std.heap.ArenaAllocator) void {
        var context = RenderWorker{
            .task = self,
            .output = arena.allocator(),
            .scratch = .init(std.heap.page_allocator),
            .types = .init(std.heap.page_allocator),
        };

        defer context.scratch.deinit();
        defer context.types.deinit();
        runWorker(self, &context, self.results.len, self.pending);
    }
};

const RenderWorker = struct {
    task: *Work,
    output: std.mem.Allocator,
    scratch: std.heap.ArenaAllocator,
    types: generating.TypeScratch,
    fn step(self: *RenderWorker, row: usize, job: Job) generating.Error!void {
        const scratch = self.scratch.allocator();
        const backing = if (generated and job.unit == .types) job.batch.backing else scratch;
        const cache_owned = generated and job.batch.cache != null;
        const source = try job.batch.generate(if (cache_owned) scratch else self.output, backing, job.unit, &self.types);

        self.task.results[row] = if (cache_owned) blk: {
            const copy = try std.heap.smp_allocator.dupe(u8, source);

            break :blk .{ .source = copy, .owned = copy };
        } else .{ .source = source };

        _ = self.scratch.reset(.{ .retain_with_limit = 32 << 20 });
    }
};

/// Sources of `jobs` in order: cached units are copied into one buffer, the rest are generated; the search, the copies
/// and the generation run on all cores.
pub fn createJobs(owned: std.mem.Allocator, jobs: Jobs) generating.Error![][]const u8 {
    var scratch = std.heap.ArenaAllocator.init(jobs.batch.backing);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const count = jobs.count();
    const sources = try owned.alloc([]const u8, count);
    const arenas = try temporary.alloc(std.heap.ArenaAllocator, zx.parallel.width());

    for (arenas) |*arena| arena.* = .init(std.heap.smp_allocator);

    defer for (arenas) |*arena| arena.deinit();

    if (comptime generated) {
        var frame: Frame = .{
            .owned = owned,
            .temporary = temporary,
            .jobs = &jobs,
            .arenas = arenas,
            .sources = sources,
        };

        errdefer frame.release();

        const entry = @import("generated_run_function_sources");
        const Input = std.meta.Child(entry.Input);
        const Reuse = std.meta.Child(@typeInfo(@FieldType(Input, "reuse")).optional.child);
        var reuse: Reuse = undefined;
        var input: Input = .{ .count = count, .cached = jobs.batch.cache != null, .reuse = null };
        var buffer: [1024]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, temporary);

        while (true) {
            const scheduled = entry.executeIn(buffered.allocator(), &input) catch |err| return generationError(err);
            var fetched = false;

            for (scheduled.steps) |step| switch (step) {
                .Fetch => {
                    try frame.fetch();

                    const plan = frame.cached.?.plan;
                    reuse = .{ .stored = plan.stored, .ordered = plan.ordered, .hits = plan.reused.len, .pending = plan.pending.len };
                    input.reuse = &reuse;
                    fetched = true;
                },
                .Restore => try frame.restore(),
                .Record => try frame.record(scheduled.record.?),
                .Account => frame.account(),
                .Generate => try frame.generate(),
                .Publish => try frame.publish(),
                .Commit => try frame.commit(),
            };

            if (!fetched) break;
        }

        return sources;
    }

    const cache = jobs.batch.cache orelse {
        try produceSeed(owned, temporary, &jobs, null, null, arenas, sources);

        return sources;
    };

    var search = Search{ .jobs = &jobs, .lookups = try temporary.alloc(Batch.Lookup, count), .fetched = try temporary.alloc(Cache.Fetched, count) };

    @memset(search.fetched, .{});
    errdefer for (search.fetched) |fetched| cache.releaseFetched(fetched);

    try spread(Search, &search, arenas[0..@min(arenas.len, count)]);

    const seed = @import("function_sources_seed.zig");
    const plan = try seed.create(temporary, search.fetched);

    try seed.restore(owned, search.fetched, plan, sources, arenas);
    for (search.lookups, search.fetched) |found, *fetched| _ = try cache.record(found.name, found.key, fetched);
    try produceSeed(owned, temporary, &jobs, plan.pending, search.lookups, arenas, sources);

    return sources;
}

fn produceSeed(owned: std.mem.Allocator, temporary: std.mem.Allocator, jobs: *const Jobs, pending: ?[]const u64, lookups: ?[]const Batch.Lookup, arenas: []std.heap.ArenaAllocator, sources: [][]const u8) generating.Error!void {
    const count = if (pending) |positions| positions.len else sources.len;
    const results = try temporary.alloc(Publication.Result, count);
    var work = Work{ .jobs = jobs, .pending = pending, .results = results };

    try spread(Work, &work, arenas[0..@min(arenas.len, count)]);

    for (results, 0..) |result, index| {
        const position = if (pending) |positions| positions[index] else index;

        sources[position] = try owned.dupe(u8, result.source.?);
    }

    if (pending) |positions| {
        for (positions) |position| try jobs.batch.remember(lookups.?[position], sources[position]);
    }
}

const source_plan = @import("generated_function_sources_plan");
const SourcePlanInput = std.meta.Child(source_plan.Input);
pub const SourcePlan = @typeInfo(@typeInfo(@TypeOf(source_plan.executeValue)).@"fn".return_type.?).error_union.payload;
const Disk = std.meta.Child(@typeInfo(@FieldType(SourcePlanInput, "disk")).optional.child);

fn planSources(allocator: std.mem.Allocator, fetched: []const Cache.Fetched, cached: *const Cache) std.mem.Allocator.Error!SourcePlan {
    const sources = zx.memory.borrowReadColumn(?[]u8, "source", fetched);
    const kinds = zx.memory.borrowReadColumn(Cache.Fetched.Kind, "kind", fetched);

    const disk: Disk = .{
        .kinds = @ptrCast(&kinds),
        .stored = @backingInt(Cache.Fetched.Kind.stored),
        .invalid = @backingInt(Cache.Fetched.Kind.invalid),
        .failed = @backingInt(Cache.Fetched.Kind.failed),
        .writer_active = cached.writer != null,
    };

    return runSourcePlan(allocator, .{
        .count = fetched.len,
        .limit = std.math.maxInt(usize),
        .sources = @ptrCast(&sources),
        .collect_lookup = true,
        .disk = if (cached.storage != null) &disk else null,
    });
}

pub fn runSourcePlan(allocator: std.mem.Allocator, input: SourcePlanInput) std.mem.Allocator.Error!SourcePlan {
    return zx.columns.invoke(source_plan.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}

const CacheWork = struct {
    cache: *Cache,
    lookups: []const Batch.Lookup,
    fetched: []Cache.Fetched,
    plan: SourcePlan = undefined,
    fn record(self: *const CacheWork, first: usize, end: usize) std.mem.Allocator.Error!void {
        for (self.lookups[first..end], self.fetched[first..end]) |found, *fetched| {
            _ = try self.cache.record(found.name, found.key, fetched);
        }
    }
};

const Frame = struct {
    owned: std.mem.Allocator,
    temporary: std.mem.Allocator,
    jobs: *const Jobs,
    arenas: []std.heap.ArenaAllocator,
    sources: [][]const u8,
    cached: ?CacheWork = null,
    results: []Publication.Result = &.{},
    fn release(self: *const Frame) void {
        if (self.cached) |*cached| {
            for (cached.fetched) |fetched| cached.cache.releaseFetched(fetched);

            for (self.results) |result| {
                if (result.source) |source| std.heap.smp_allocator.free(source);
            }
        }
    }
    fn fetch(self: *Frame) generating.Error!void {
        const count = self.sources.len;
        const cache = self.jobs.batch.cache.?;

        var search: Search = .{
            .jobs = self.jobs,
            .lookups = try self.temporary.alloc(Batch.Lookup, count),
            .fetched = try self.temporary.alloc(Cache.Fetched, count),
        };

        @memset(search.fetched, .{});

        self.cached = .{ .cache = cache, .lookups = search.lookups, .fetched = search.fetched };

        try spread(Search, &search, self.arenas[0..@min(self.arenas.len, count)]);

        self.cached.?.plan = try planSources(self.temporary, search.fetched, cache);
    }
    fn record(self: *const Frame, plan: anytype) std.mem.Allocator.Error!void {
        const cached = &self.cached.?;

        if (plan.order == .All) return cached.record(0, self.sources.len);

        var reverse = std.mem.reverseIterator(plan.stored);

        while (reverse.next()) |row| {
            const index: usize = @intCast(row);

            cached.record(index, index + 1) catch |err| {
                cached.record(0, index) catch {};

                return err;
            };
        }
    }
    fn account(self: *const Frame) void {
        const cached = &self.cached.?;
        const plan = cached.plan;
        const cache = cached.cache;
        cache.reused += @intCast(plan.held);
        cache.discarded += @intCast(plan.discarded);
        cache.io_errors += @intCast(plan.failures);

        if (plan.last_failure) |index| cache.last_io_error = cached.fetched[@intCast(index)].failure.?;
    }
    fn restore(self: *const Frame) std.mem.Allocator.Error!void {
        const cached = &self.cached.?;

        return Publication.restore(self.owned, cached.fetched, cached.plan, self.sources);
    }
    fn generate(self: *Frame) generating.Error!void {
        const pending = if (self.cached) |*cached| cached.plan.pending else null;
        const count = if (pending) |positions| positions.len else self.sources.len;
        const results = try self.temporary.alloc(Publication.Result, count);

        if (pending != null) @memset(results, .{ .source = null });

        self.results = results;

        var work: Work = .{ .jobs = self.jobs, .pending = pending, .results = results };

        return spread(Work, &work, self.arenas[0..@min(self.arenas.len, count)]);
    }
    fn publish(self: *const Frame) std.mem.Allocator.Error!void {
        const pending = if (self.cached) |*cached| cached.plan.pending else null;

        return Publication.publishGenerated(self.owned, self.temporary, self.results, pending, self.sources);
    }
    fn commit(self: *const Frame) std.mem.Allocator.Error!void {
        const cached = &self.cached.?;

        for (cached.plan.pending, self.results) |row, *result| {
            const found = cached.lookups[@intCast(row)];

            cached.cache.generated += 1;

            try cached.cache.putShared(found.name, found.key, result.owned.?);

            result.source = null;
            result.owned = null;
        }
    }
};

fn generationError(err: anyerror) generating.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        error.InvalidNames => error.InvalidNames,
        error.InvalidFunction => error.InvalidFunction,
        else => unreachable,
    };
}

/// Runs `task` on this thread and the shared workers, one arena per participant, and reports the first failure.
pub fn spread(comptime Task: type, task: *Task, arenas: []std.heap.ArenaAllocator) generating.Error!void {
    if (arenas.len == 0) return;

    const Shared = struct {
        task: *Task,
        arenas: []std.heap.ArenaAllocator,
        fn run(self: *@This(), participant: usize) void {
            self.task.run(&self.arenas[participant]);
        }
    };

    var shared = Shared{ .task = task, .arenas = arenas };

    zx.parallel.spread(Shared, &shared, Shared.run, arenas.len);

    const code = task.failure.load(.monotonic);

    if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
}

const indexing = @import("generated_regular_calls_index");
const scanning = @import("generated_regular_calls_scan");
const ranging = @import("generated_regular_calls_ranges");
const selection = @import("generated_regular_calls_select");
const BuildInput = std.meta.Child(indexing.Input);
const ScanInput = std.meta.Child(scanning.Input);
const ScanSources = std.meta.Child(@FieldType(ScanInput, "sources"));
const ScanRanges = std.meta.Child(@FieldType(ScanInput, "ranges"));
const ScanTable = std.meta.Child(@FieldType(ScanInput, "table"));

pub fn completeRegularCalls(owned: std.mem.Allocator, batch: *const Batch, roots: []const []const u8, initializers: []const @import("modules.zig").File, units: []generating.FunctionUnit, sources: [][]const u8) generating.Error!void {
    if (comptime !generated) return @import("regular_calls_seed.zig").complete(owned, batch, roots, initializers, units, sources);
    if (units.len == 0) return;

    var scratch = std.heap.ArenaAllocator.init(batch.backing);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const values = batch.analysis.value.value.values;
    const ids = zx.memory.borrowReadColumn(zx.ir.FunctionId, "id", units);
    const regular = zx.memory.borrowReadColumn(bool, "regular", units);
    const input: BuildInput = .{ .keys = batch.names.functions, .units = &.{ .ids = @ptrCast(&ids), .regular = @ptrCast(&regular), .count = units.len }, .values = values };
    const built = zx.columns.invoke(indexing.executeValue, temporary, &input) catch |err| return demandFailure(err);

    if (built.pending.len == 0) return;

    const wanted = try temporary.alloc(u8, values.len);

    @memset(wanted, 0);

    const read_table: ScanTable = .{ .keys = batch.names.functions, .buckets = built.buckets, .capacity = built.buckets.len };
    const initial_sources = zx.memory.borrowTextColumn("source", initializers);
    var inputs: ScanSources = .{ .roots = roots, .initializers = @ptrCast(&initial_sources), .initializer_count = initializers.len, .functions = sources };
    var pending = built.pending;
    var first = true;
    var fixed_buffer = std.heap.FixedBufferAllocator.init(&.{});
    const fixed = fixed_buffer.allocator();

    while (true) {
        const range_request: std.meta.Child(ranging.Input) = .{ .sources = &inputs, .first = first };
        const ranges = zx.columns.invoke(ranging.executeValue, fixed, &range_request) catch |err| return demandFailure(err);
        var scan = DemandScan{ .sources = &inputs, .ranges = zx.columns.view(ScanRanges, ranges), .table = &read_table, .wanted = wanted };

        try scan.run();

        const request: std.meta.Child(selection.Input) = .{ .pending = pending, .groups = built.groups, .wanted = wanted };
        const selected = zx.columns.invoke(selection.executeValue, temporary, &request) catch |err| return demandFailure(err);

        if (selected.wave == .Converged) return;
        for (selected.ready) |position| units[@intCast(position)].regular = true;

        const regenerated = try createJobs(owned, .{ .batch = batch, .functions = units, .positions = selected.ready });

        for (selected.ready, regenerated) |position, source| sources[@intCast(position)] = source;
        if (selected.wave == .Publish) return;

        pending = selected.pending;
        first = false;
        inputs.functions = regenerated;
    }
}

const DemandScan = struct {
    sources: *const ScanSources,
    ranges: ScanRanges,
    table: *const ScanTable,
    wanted: []u8,
    next: std.atomic.Value(usize) = .init(0),
    error_code: std.atomic.Value(u16) = .init(0),
    fn run(self: *DemandScan) std.mem.Allocator.Error!void {
        const count: usize = @intCast(self.ranges.end);

        if (count == 0) return;

        zx.parallel.spread(DemandScan, self, DemandScan.work, @min(zx.parallel.width(), count));

        const code = self.error_code.load(.monotonic);

        if (code != 0) return @errorCast(@errorFromInt(code));
    }
    fn work(self: *DemandScan, _: usize) void {
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

        defer arena.deinit();

        var buffer: [1024]u8 = undefined;
        const count: usize = @intCast(self.ranges.end);

        while (self.error_code.load(.monotonic) == 0) {
            const position = self.next.fetchAdd(1, .monotonic);

            if (position >= count) return;

            defer _ = arena.reset(.retain_capacity);
            var buffered = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
            const input: ScanInput = .{ .sources = self.sources, .ranges = &self.ranges, .position = position, .table = self.table };

            const hits = zx.columns.invoke(scanning.executeValue, buffered.allocator(), &input) catch |err| {
                const problem = demandFailure(err);

                _ = self.error_code.cmpxchgStrong(0, @intFromError(problem), .monotonic, .monotonic);

                return;
            };

            for (hits) |hit| @atomicStore(u8, &self.wanted[@intCast(hit)], 1, .monotonic);
        }
    }
};

fn demandFailure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid regular call demand"),
    };
}

const Publication = struct {
    const copying = @import("generated_function_sources_copy_worker");
    const Copy = std.meta.Child(copying.Input);
    const chunk_size = 16;
    pub const Result = struct { source: ?[]const u8, owned: ?[]u8 = null };

    pub fn restore(owned: std.mem.Allocator, fetched: []const Cache.Fetched, plan: SourcePlan, target: [][]const u8) std.mem.Allocator.Error!void {
        const items = zx.memory.borrowReadColumn(?[]u8, "source", fetched);

        try publish(owned, .{
            .items = @ptrCast(&items),
            .contiguous = false,
            .positions = plan.reused,
            .offsets = plan.offsets,
        }, @intCast(plan.size), target);
    }

    fn publishGenerated(owned: std.mem.Allocator, scratch: std.mem.Allocator, results: []const Result, positions: ?[]const u64, target: [][]const u8) std.mem.Allocator.Error!void {
        if (results.len == 0) return;

        const items = zx.memory.borrowReadColumn(?[]const u8, "source", results);

        const laid_out = try runSourcePlan(scratch, .{
            .count = results.len,
            .sources = @ptrCast(&items),
            .limit = std.math.maxInt(usize),
            .collect_lookup = false,
            .disk = null,
        });

        std.debug.assert(laid_out.pending_count == 0);

        try publish(owned, .{
            .items = @ptrCast(&items),
            .contiguous = true,
            .positions = positions,
            .offsets = laid_out.offsets,
        }, @intCast(laid_out.size), target);
    }

    const Sources = struct {
        items: @FieldType(Copy, "items"),
        contiguous: bool,
        positions: ?[]const u64,
        offsets: []const u64,
    };
    fn publish(owned: std.mem.Allocator, sources: Sources, size: usize, target_arg: [][]const u8) std.mem.Allocator.Error!void {
        if (sources.offsets.len == 0) return;

        const data = try owned.alloc(u8, size);

        errdefer owned.free(data);

        var workers: Workers = .{
            .input = .{
                .items = sources.items,
                .contiguous = sources.contiguous,
                .positions = sources.positions,
                .offsets = sources.offsets,
                .first = 0,
                .end = 0,
            },
            .data = data,
            .target = target_arg,
            .count = sources.offsets.len,
        };

        const chunks = std.math.divCeil(usize, sources.offsets.len, chunk_size) catch unreachable;

        zx.parallel.spread(Workers, &workers, Workers.run, @min(zx.parallel.width(), chunks));

        const code = workers.error_code.load(.monotonic);

        if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
    }
    const Workers = struct {
        input: Copy,
        data: []u8,
        target: [][]const u8,
        count: usize,
        next: std.atomic.Value(usize) = .init(0),
        error_code: std.atomic.Value(u32) = .init(0),
        fn run(self: *Workers, _: usize) void {
            var scratch_bytes: [8192]u8 = undefined;
            var fba = std.heap.FixedBufferAllocator.init(&scratch_bytes);

            while (self.error_code.load(.monotonic) == 0) {
                const first = self.next.fetchAdd(chunk_size, .monotonic);

                if (first >= self.count) return;

                fba.reset();

                var input = self.input;

                input.first = first;
                input.end = first + @min(chunk_size, self.count - first);

                const result = copying.executeValue(fba.allocator(), &input) catch |err| {
                    _ = self.error_code.cmpxchgStrong(0, @intFromError(failure(err)), .monotonic, .monotonic);

                    return;
                };

                if (!result.valid) unreachable;

                for (result.entries) |entry| {
                    const slice = self.data[@intCast(entry.offset)..][0..entry.source.len];

                    @memcpy(slice, entry.source);
                    self.target[@intCast(entry.position)] = slice;
                }
            }
        }
    };

    fn failure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow => error.OutOfMemory,
            else => @panic("invalid function source publication"),
        };
    }
};
