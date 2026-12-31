//! What a generator keeps between requests: the parsed modules, the generation cache with the sources it has read,
//! the last analysis with everything it points into, and its own identity. A one-shot run starts from an empty
//! state; a resident generator keeps one for its lifetime.
const std = @import("std");
const compiler = @import("compiler");
const project = @import("rx_analysis").project;
const History = project.History;
const Files = @import("files.zig");
const Modules = @import("modules.zig");
const revision = project.resident;
const Self = @This();

gpa: std.mem.Allocator,
/// The cache allocators must keep a stable address when this state is returned by value.
one_shot_frontend: ?*std.heap.ArenaAllocator = null,
/// The generator's executable digest, which names its outputs and cache records.
digest: [32]u8,
parse_cache: compiler.project.ParseCache,
/// The sources read so far, so unchanged ones keep their texts.
files: Files,
modules: Modules,
generation: ?compiler.zig.GenerationCache = null,
history: History = .{ .frame = @splat(0) },
/// Each result may borrow its chosen predecessor and that predecessor's ancestors.
epochs: std.ArrayList(Epoch) = .empty,
selection: revision.Selection = .{},
/// Scratch for a request, including snapshot and output file bookkeeping.
request: ?std.heap.ArenaAllocator = null,
profile_memory: bool = false,
/// Source descriptors, paths and interfaces the current analysis can retain.
inputs: ?std.heap.ArenaAllocator = null,
/// Memory the current request no longer needs, freed once it ends so that freeing it does not hold up the answer.
discarded: ?std.heap.ArenaAllocator = null,
/// What each request's output is built in, reset rather than freed between requests so that its pages stay mapped:
/// copying the reused sources into fresh pages costs more in page faults than in copying.
emission: std.heap.ArenaAllocator,
const Epoch = struct {
    fingerprint: [32]u8,
    library: compiler.library.Result,
    module_count: usize,
    inputs: ?std.heap.ArenaAllocator,
    snapshot: @typeInfo(@FieldType(History, "previous")).optional.child,
    modules: *Modules.Batch,
    rx_digests: []const project.ModuleDigest,
    /// RX paths changed relative to the borrowed predecessor. Null crosses an input or graph-shape boundary.
    edited_rx: ?[]const u64,
    retained_total: u64,
};

pub const Restored = struct {
    parent_count: usize,
    library: *const compiler.library.Result,
    module_count: usize,
};

/// `gpa` must be threadsafe: background cache writers and concurrent generation share it.
pub fn init(io: std.Io, gpa: std.mem.Allocator) !Self {
    var scratch = std.heap.ArenaAllocator.init(gpa);

    defer scratch.deinit();

    return .{ .gpa = gpa, .digest = try @import("../generator_digest.zig").create(io, scratch.allocator()), .parse_cache = .{ .allocator = gpa, .keeps_replaced = true, .transactional = true }, .files = .{ .gpa = gpa }, .modules = .{ .gpa = gpa }, .emission = .init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator) };
}

pub fn initOneShot(io: std.Io, gpa: std.mem.Allocator) !Self {
    const front = try gpa.create(std.heap.ArenaAllocator);

    errdefer gpa.destroy(front);

    var self = try init(io, gpa);

    front.* = .init(std.heap.page_allocator);
    self.one_shot_frontend = front;
    self.parse_cache.allocator = front.allocator();
    self.modules.gpa = front.allocator();
    self.files.gpa = front.allocator();
    self.files.text_arena = .init(std.heap.page_allocator);
    self.emission = .init(std.heap.page_allocator);

    return self;
}

pub fn releaseOneShotFrontend(self: *Self) void {
    std.debug.assert(self.request == null);
    self.parse_cache.deinit();
    self.modules.deinit();
    self.files.deinit();

    self.parse_cache = .{ .allocator = self.gpa };
    self.modules = .{ .gpa = self.gpa };
    self.files = .{ .gpa = self.gpa };

    self.destroyOneShotArena();
}

fn destroyOneShotArena(self: *Self) void {
    if (self.one_shot_frontend) |front| {
        front.deinit();
        self.gpa.destroy(front);

        self.one_shot_frontend = null;
    }
}

pub fn deinit(self: *Self) void {
    if (self.generation) |*cache| cache.deinit();

    self.clearRequest();
    self.release();
    self.epochs.deinit(self.gpa);
    self.emission.deinit();
    self.modules.deinit();
    self.parse_cache.deinit();
    self.files.deinit();
    self.destroyOneShotArena();
}

/// The generation cache persisted under `path`, kept across requests that name the same directory.
pub fn generationCache(self: *Self, io: std.Io, path: []const u8) !*compiler.zig.GenerationCache {
    const Cache = compiler.zig.GenerationCache;
    const previous = if (self.generation) |*cache| cache.storage.?.directory else null;
    const plan = Cache.residentPlan(previous, path, self.request != null);

    switch (plan.action) {
        .Reuse => {
            const cache = &self.generation.?;

            if (self.request != null) {
                cache.keeps_memo = true;
                cache.record_memo_trace = plan.record_trace;

                if (cache.memo) |*memo| memo.record_trace = plan.record_trace;
            }

            return cache;
        },
        .Open => {},
        .Replace => {
            self.generation.?.deinit();

            self.generation = null;
        },
    }

    const allocator = if (self.request == null and @import("builtin").link_libc) std.heap.c_allocator else self.gpa;
    var cache = try Cache.initPersistent(allocator, io, path, self.digest);

    errdefer cache.deinit();

    if (self.request != null) {
        cache.keeps_memo = true;
        cache.record_memo_trace = plan.record_trace;
    } else {
        cache.pack_sources = true;
    }

    self.generation = cache;

    return &self.generation.?;
}

/// Writes what later processes reuse from this one to the cache directory.
pub fn persist(self: *Self) void {
    if (self.generation) |*cache| {
        cache.flush();
        cache.flushMemo() catch {};
    }
}

/// Starts a resident request with fresh scratch and retires over-budget history before reading any new inputs.
pub fn requestAllocator(self: *Self) std.mem.Allocator {
    self.endRequest();

    if (History.exceedsBudget(&.{
        self.retainedCapacity(),
        self.modules.capacity,
        self.files.retained_bytes,
        self.parse_cache.retained_capacity,
    })) self.release();

    self.request = .init(self.gpa);
    self.modules.parsed = 0;
    self.modules.reused = 0;

    return self.request.?.allocator();
}

pub fn inputAllocator(self: *Self, one_shot: std.mem.Allocator) std.mem.Allocator {
    if (self.request == null) return one_shot;

    self.inputs = .init(self.gpa);

    return self.inputs.?.allocator();
}

/// Manifest strings come from request scratch and must follow their descriptors into resident history.
pub fn retainText(self: *Self, allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    return if (self.request == null) text else try allocator.dupe(u8, text);
}

/// The allocator the current request's output is built in; what the previous request built there must be discarded.
pub fn emissionAllocator(self: *Self) std.mem.Allocator {
    if (self.request == null) {
        _ = self.emission.reset(.free_all);

        return std.heap.page_allocator;
    }

    _ = self.emission.reset(.retain_capacity);

    return self.emission.allocator();
}

/// Frees `arena` once the current request ends; it must hold nothing the request still reads.
pub fn discard(self: *Self, arena: std.heap.ArenaAllocator) void {
    var owned = arena;

    if (self.discarded != null) return owned.deinit();

    self.discarded = owned;
}

/// Ends the current request; its arena allocator must no longer be used.
pub fn endRequest(self: *Self) void {
    self.clearRequest();

    // An up-to-date output skips analysis and its normal frontend release.
    if (self.one_shot_frontend != null) self.releaseOneShotFrontend();
}

fn clearRequest(self: *Self) void {
    self.modules.discard();
    self.files.endRequest();
    self.parse_cache.endRequest();

    if (self.discarded) |*arena| arena.deinit();

    self.discarded = null;

    if (self.inputs) |*inputs| inputs.deinit();
    if (self.request) |*request| request.deinit();

    self.inputs = null;
    self.request = null;
    self.history.rx_digests = &.{};
    self.history.next = null;
}

pub fn logMemory(self: *const Self) void {
    if (!self.profile_memory) return;

    std.debug.print("resident memory: epochs={d} analysis_bytes={d} xml_versions={d} xml_bytes={d} xml_parsed={d} xml_reused={d} file_bytes={d} file_retained_bytes={d} file_replaced={d} zx_bytes={d} zx_retained_bytes={d} zx_replaced={d} emission_bytes={d}\n", .{
        self.epochs.items.len,         self.retainedCapacity(),            self.modules.versions,              self.modules.capacity,
        self.modules.parsed,           self.modules.reused,                self.files.counters.active,         self.files.retained_bytes,
        self.files.replaced.items.len, self.parse_cache.currentCapacity(), self.parse_cache.retained_capacity, self.parse_cache.replaced.items.len,
        self.emission.queryCapacity(),
    });
}

fn retainedCapacity(self: *const Self) u64 {
    const items = self.epochs.items;

    return if (items.len == 0) 0 else items[items.len - 1].retained_total;
}

pub fn analysisAt(self: *const Self, count: usize) Restored {
    const epoch = &self.epochs.items[count - 1];

    return .{ .parent_count = count, .library = &epoch.library, .module_count = epoch.module_count };
}

pub fn restoreAnalysis(self: *Self, parent_count: usize) void {
    const epoch = &self.epochs.items[parent_count - 1];

    self.modules.restore(epoch.modules);

    self.history.previous = epoch.snapshot;
    self.history.next = null;

    self.dropEpochs(parent_count);
}

/// The history for an analysis of inputs identified by `frame`, whose RX sources have `rx_digests` within `shape`.
pub fn startAnalysis(self: *Self, frame: [32]u8, shape: [32]u8, rx_digests: []const project.ModuleDigest, sources: []const compiler.project.Source) *History {
    self.selection = revision.select(self.epochs.items, &frame, &shape, rx_digests, sources);
    self.history.previous = if (self.selection.parent_count != 0) self.epochs.items[self.selection.parent_count - 1].snapshot else null;
    self.history.frame = frame;
    self.history.shape = shape;
    self.history.rx_digests = rx_digests;
    self.history.next = null;
    self.history.reused = 0;
    self.history.analyzed = 0;
    self.history.bodies_only = false;
    self.history.signatures_reused = false;

    return &self.history;
}

/// Keeps the successful analysis and the library it can emit for an identical request.
pub fn keepAnalysis(self: *Self, library: compiler.library.Result, fingerprint: [32]u8, module_count: usize) std.mem.Allocator.Error!void {
    var owned = library;

    errdefer owned.deinit();

    const earlier = if (self.selection.parent_count == 0) &.{} else self.epochs.items[self.selection.parent_count - 1].rx_digests;

    const plan = try revision.publication(
        owned.arena.allocator(),
        self.selection,
        !self.selection.same_input and self.history.borrowsPrevious(),
        earlier,
        self.history.rx_digests,
    );

    if (plan.restore) {
        self.restoreAnalysis(plan.parent_count);
        owned.deinit();

        return;
    }

    // Reserve before discarding old history so allocation failure cannot leave a half-published analysis.
    try self.epochs.ensureTotalCapacity(self.gpa, plan.slots);
    try self.files.reserveAnalysis();
    try self.parse_cache.reserveAnalysis();
    if (plan.release_history) self.release() else self.dropEpochs(plan.parent_count);

    const snapshot = self.history.next.?;

    self.history.next = null;

    const total = revision.capacity(self.retainedCapacity(), owned.arena.queryCapacity(), if (self.inputs) |inputs| inputs.queryCapacity() else 0);

    self.epochs.appendAssumeCapacity(.{
        .fingerprint = fingerprint,
        .library = owned,
        .module_count = module_count,
        .inputs = self.inputs,
        .snapshot = snapshot,
        .modules = self.modules.publish(),
        .rx_digests = self.history.rx_digests,
        .edited_rx = plan.edits,
        .retained_total = total,
    });

    self.files.keepAnalysis();
    self.parse_cache.keepAnalysis();

    self.inputs = null;
}

fn release(self: *Self) void {
    self.dropEpochs(0);

    self.history.previous = null;

    self.parse_cache.release();
    self.files.release();
}

fn dropEpochs(self: *Self, count: usize) void {
    while (self.epochs.items.len > count) {
        var epoch = self.epochs.pop().?;

        epoch.library.deinit();

        if (epoch.inputs) |*inputs| inputs.deinit();

        self.modules.release(epoch.modules);
    }
}
