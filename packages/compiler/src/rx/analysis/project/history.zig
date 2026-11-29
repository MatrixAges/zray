//! What one mixed analysis leaves for the next. Modules are linked in dependency order into append-only shared tables,
//! so a later analysis that reaches a module with the tables exactly as the earlier one had them, and whose source and
//! dependencies are unchanged, appends the same rows: it copies them instead of analyzing the module again. The rows
//! keep pointing into the earlier analysis, so its memory, its inputs and every parse result it used must outlive the
//! later one.
//!
//! When every changed ZX source differs only inside its function body, the source graph, signatures and RX
//! constraints cannot differ either, so the later analysis also takes the `Frame` the earlier one derived.
const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const frontend = @import("frontend");
const columns = @import("history/columns.zig");
const Graph = @import("source_graph/model.zig").Graph;
const Types = frontend.project.artifact.type_link.Table;
const generated = @import("rx_options").generated_graph;
pub const OriginStorage = @FieldType(@FieldType(Types, "origins"), "items");
pub const OriginTable = @typeInfo(@TypeOf(OriginStorage.view)).@"fn".return_type.?;

/// What an analysis derives from everything but the ZX function bodies.
pub const Frame = struct {
    stores: []const @import("rx").ModuleSource = &.{},
    modules: []const @import("rx").ModuleSource,
    dependencies: Graph,
    export_roots: []const usize,
    definitions: []@import("../store.zig").Definition,
    loaded: @import("prepare.zig").Loaded,
    signatures: frontend.project.signature_project.Data,
    signature_indices: []const i64,
    resolved: @import("signatures.zig").Table,
    types: ir.TypeTable,
};

/// The shared tables' extent at one point of an analysis.
pub const Checkpoint = extern struct {
    types: columns.Lengths(ir.TypeStorage),
    origins: columns.Lengths(OriginStorage),
    functions: usize,
    native_modules: usize,
    initializers: usize,
    libraries: usize,
    pub const function_slot = @typeInfo(@FieldType(Checkpoint, "types")).array.len + @typeInfo(@FieldType(Checkpoint, "origins")).array.len;

    comptime {
        const word = @sizeOf(usize);
        const offset = function_slot * word;

        if (@offsetOf(Checkpoint, "types") != 0 or
            @offsetOf(Checkpoint, "origins") != @sizeOf(@FieldType(Checkpoint, "types")) or
            @offsetOf(Checkpoint, "functions") != offset or
            @offsetOf(Checkpoint, "native_modules") != offset + word or
            @offsetOf(Checkpoint, "initializers") != offset + 2 * word or
            @offsetOf(Checkpoint, "libraries") != offset + 3 * word or
            @sizeOf(Checkpoint) != offset + 4 * word) @compileError("mixed history checkpoints must contain adjacent native words");
    }

    pub const zero: Checkpoint = .{
        .types = @splat(0),
        .origins = @splat(0),
        .functions = 0,
        .native_modules = 0,
        .initializers = 0,
        .libraries = 0,
    };
    pub fn eql(self: Checkpoint, other: Checkpoint) bool {
        return std.meta.eql(self, other);
    }
};

/// Digest words and presence flags occupy one allocation and are borrowed by the reuse scan.
pub const SourceDigests = struct {
    const Words = [32 / @sizeOf(u64)]u64;

    words: []Words = &.{},
    present: []bool = &.{},
    pub fn init(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!SourceDigests {
        const size = std.math.mul(usize, count, @sizeOf(Words) + @sizeOf(bool)) catch return error.OutOfMemory;
        const data = try allocator.alignedAlloc(u8, .of(Words), size);
        const end = count * @sizeOf(Words);

        return .{ .words = std.mem.bytesAsSlice(Words, data[0..end]), .present = @ptrCast(data[end..]) };
    }

    pub fn set(self: SourceDigests, index: usize, digest: ?*const [32]u8) void {
        self.present[index] = digest != null;

        if (digest) |value| self.words[index] = @bitCast(value.*);
    }

    pub fn at(self: SourceDigests, index: usize) ?*const [32]u8 {
        return if (self.present[index]) @ptrCast(&self.words[index]) else null;
    }
};

/// One finished analysis: its tables and, for each source graph module, where its rows start and end.
pub const Retained = struct {
    frame: [32]u8,
    shape: [32]u8,
    /// The inputs the analysis read: the selected RX modules and every source.
    modules: []const @import("rx").ModuleSource,
    sources: []const frontend.project.Source,
    derived: Frame,
    /// Each module's source digest.
    digests: SourceDigests,
    /// The initial extent, followed by each scheduled module's ending extent in dependency order.
    boundaries: []const Checkpoint,
    finished: @import("mixed/state.zig").Finished,
    types: ir.TypeTable,
    origins: OriginTable,
    functions: ir.FunctionTable,
};

/// An RX module's source digest, listed by path.
pub const Digest = struct { path: []const u8, digest: [32]u8 };

/// Carries one analysis to the next.
pub const History = struct {
    /// Everything the analysis reads besides ZX sources: RX sources, entries, packages and interfaces.
    frame: [32]u8,
    /// The frame without the RX sources' texts: an analysis with the same shape reuses each RX module whose own text,
    /// dependencies and resolved signature are unchanged.
    shape: [32]u8 = @splat(0),
    /// The digests of the RX sources, ordered by path.
    rx_digests: []const Digest = &.{},
    previous: ?Retained = null,
    /// Set by an analysis that succeeds, for the caller to pass on as `previous`.
    next: ?Retained = null,
    reused: usize = 0,
    analyzed: usize = 0,
    /// Set by the caller when `bodiesOnly` holds, so the analysis takes the earlier `Frame`.
    bodies_only: bool = false,
    /// Set when the analysis takes the earlier signatures, which then outlive it.
    signatures_reused: bool = false,
    pub fn exceedsBudget(capacities: []const u64) bool {
        if (comptime @import("rx_options").generated_graph) {
            var empty = std.heap.FixedBufferAllocator.init(&.{});

            return @import("generated_rx_history_budget").executeValue(empty.allocator(), capacities) catch unreachable;
        }

        const seed_retained_limit = 3 << 30;
        var available: u64 = seed_retained_limit;

        for (capacities) |capacity| {
            if (capacity > available) return true;

            available -= capacity;
        }

        return false;
    }

    pub fn borrowsPrevious(self: *const History) bool {
        if (comptime @import("rx_options").generated_graph) {
            var empty = std.heap.FixedBufferAllocator.init(&.{});

            return @import("generated_rx_history_borrows").executeValue(empty.allocator(), &.{
                .modules = self.reused,
                .frame = self.bodies_only,
                .signatures = self.signatures_reused,
            }) catch unreachable;
        }

        return self.reused != 0 or self.bodies_only or self.signatures_reused;
    }

    /// Whether `sources` differ from the earlier analysis's only inside ZX function bodies: the same files, and each
    /// changed one identical up to and including its body's opening brace. Nothing may follow a body, so the rest of
    /// such a file is that body.
    pub fn bodiesOnly(self: *const History, sources: []const frontend.project.Source, cache: *frontend.project.ParseCache) std.mem.Allocator.Error!bool {
        const earlier = if (self.previous) |*value| value else return false;

        if (comptime generated) return checkBodyEdits(self, earlier, sources, cache);
        if (!sameInputsSeed(&earlier.frame, &self.frame, earlier.sources.len, sources.len)) return false;

        const paths = earlier.derived.dependencies.modules.items(.path)[0..sources.len];

        for (earlier.sources, sources, paths) |*before, *after, path| {
            if (!zx.bytes.equal(before.path, after.path)) return false;
            if (!zx.bytes.equal(before.source, after.source) and !try sameBodyHeader(cache, path, before.source, after.source)) return false;
        }

        return true;
    }

    /// The earlier analysis's signatures when they hold again: the same shape, the same ZX sources, and `entries`, the
    /// modules signed, in the same order. An edit to RX sources alone keeps them.
    pub fn signatures(self: *const History, sources: []const frontend.project.Source, graph: *const Graph, entries: []const u64) ?frontend.project.signature_project.Data {
        const earlier = if (self.previous) |*value| value else return null;

        return if (sameSignatures(self, earlier, sources, graph, entries)) earlier.derived.signatures else null;
    }
    /// The digest of the RX source at `path`.
    pub fn rxDigest(self: *const History, path: []const u8) ?[32]u8 {
        const index = std.sort.binarySearch(Digest, self.rx_digests, path, order) orelse return null;

        return self.rx_digests[index].digest;
    }
    fn order(path: []const u8, item: Digest) std.math.Order {
        return std.mem.order(u8, path, item.path);
    }
};

fn sameBodyHeader(cache: *frontend.project.ParseCache, path: []const u8, earlier: []const u8, current: []const u8) std.mem.Allocator.Error!bool {
    const parsed = try cache.getModule(current, path);
    const body = parsed.bodyStart() orelse return false;
    const shared = std.mem.indexOfDiff(u8, earlier, current) orelse return false;

    return shared > body;
}

fn checkBodyEdits(history: *const History, earlier: *const Retained, current: []const frontend.project.Source, cache: *frontend.project.ParseCache) std.mem.Allocator.Error!bool {
    const rule = @import("generated_rx_history_body_edits");
    const Input = std.meta.Child(rule.Input);
    const Pair = std.meta.Child(@FieldType(Input, "sources"));
    const View = std.meta.Child(@FieldType(Pair, "earlier"));
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
    const Snapshot = std.meta.Child(Store);
    const before = columns.SourceColumns.init(earlier.sources);
    const after = columns.SourceColumns.init(current);
    var snapshot: Snapshot = .{ .row = 0, .opening = null };
    var store: Store = &snapshot;
    var arena = std.heap.ArenaAllocator.init(cache.allocator);

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const Host = struct {
        cache: *frontend.project.ParseCache,
        paths: []const []const u8,
        sources: []const frontend.project.Source,
        store_0: *Store,
        snapshot: *Snapshot,
        pub fn commit(self: *@This(), pending: rule.zx_pending) std.mem.Allocator.Error!void {
            const effect = pending.store_0 orelse return;
            const row: usize = @intCast(effect.row);
            const parsed = try self.cache.getModule(self.sources[row].source, self.paths[row]);

            self.snapshot.* = .{ .row = effect.row, .opening = parsed.bodyStart() };
        }
    };

    var host: Host = .{
        .cache = cache,
        .paths = earlier.derived.dependencies.modules.items(.path)[0..earlier.sources.len],
        .sources = current,
        .store_0 = &store,
        .snapshot = &snapshot,
    };

    const input: Input = .{
        .identity = &.{
            .earlier = &earlier.frame,
            .current = &history.frame,
            .earlier_count = earlier.sources.len,
            .current_count = current.len,
        },
        .sources = &.{
            .earlier = &before.view(View),
            .current = &after.view(View),
            .earlier_count = before.count,
            .current_count = after.count,
        },
    };

    return rule.executeIn(scratch.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };
}

pub fn sameInputsSeed(earlier: *const [32]u8, current: *const [32]u8, earlier_count: usize, current_count: usize) bool {
    return earlier_count == current_count and std.mem.eql(u8, earlier, current);
}

fn sameSignatures(history: *const History, earlier: *const Retained, sources: []const frontend.project.Source, after: *const Graph, rows: []const u64) bool {
    const before = &earlier.derived.dependencies;
    const earlier_paths = before.modules.items(.path)[0..before.sources.zx_count];
    const current_paths = after.modules.items(.path)[0..after.sources.zx_count];
    const wide_order = @sizeOf(usize) == @sizeOf(u64) and @alignOf(usize) >= @alignOf(u64);
    const narrow_order = @sizeOf(usize) == @sizeOf(u32) and @alignOf(usize) >= @alignOf(u32);

    if (comptime generated and (wide_order or narrow_order)) {
        const rule = @import("generated_rx_history_signatures");
        const Input = std.meta.Child(rule.Input);
        const Pair = std.meta.Child(@FieldType(Input, "sources"));
        const View = std.meta.Child(@FieldType(Pair, "earlier"));
        const old_sources = columns.SourceColumns.init(earlier.sources);
        const new_sources = columns.SourceColumns.init(sources);
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return rule.executeIn(scratch.allocator(), &.{
            .inputs = &.{
                .earlier = &earlier.shape,
                .current = &history.shape,
                .earlier_count = earlier_paths.len,
                .current_count = current_paths.len,
            },
            .entries = &.{
                .earlier_order = if (wide_order) @ptrCast(before.order) else &.{},
                .earlier_order32 = if (narrow_order) @ptrCast(before.order) else &.{},
                .earlier_paths = earlier_paths,
                .current_paths = current_paths,
                .current_rows = rows,
            },
            .sources = &.{
                .earlier = &old_sources.view(View),
                .current = &new_sources.view(View),
                .earlier_count = earlier.sources.len,
                .current_count = sources.len,
            },
        }) catch unreachable;
    }

    if (!sameInputsSeed(&earlier.shape, &history.shape, earlier_paths.len, current_paths.len)) return false;

    var selected: usize = 0;

    for (before.order) |row| {
        if (row >= earlier_paths.len) continue;
        if (selected == rows.len or !zx.bytes.equal(earlier_paths[row], current_paths[@intCast(rows[selected])])) return false;

        selected += 1;
    }

    if (selected != rows.len or earlier.sources.len != sources.len) return false;

    for (earlier.sources, sources) |*old, *new| {
        if (!zx.bytes.equal(old.path, new.path) or !zx.bytes.equal(old.source, new.source)) return false;
    }

    return true;
}

pub const DigestPublication = struct {
    const memory = @import("zx").memory;
    const project = @import("frontend").project;

    pub fn publishSource(cache: *const project.ParseCache, paths: []const []const u8, sources: []const project.Source, retained: ?*const Retained, target: SourceDigests) void {
        if (comptime @import("rx_options").generated_graph) {
            return writeSource(cache, paths, sources, retained, target);
        }

        for (paths, sources, 0..) |path, source, index| {
            if (retained) |previous| {
                if (@import("zx").bytes.equal(previous.sources[index].source, source.source)) {
                    target.set(index, previous.digests.at(index));

                    continue;
                }
            }

            setFromCache(cache, path, target, index);
        }
    }

    fn writeRows(target: SourceDigests, rows: anytype) void {
        for (rows, 0..) |row, index| {
            target.present[index] = row.present;

            if (row.present) @memcpy(std.mem.asBytes(&target.words[index]), row.bytes);
        }
    }
    fn writeSource(cache: *const project.ParseCache, paths: []const []const u8, sources: []const project.Source, retained: ?*const Retained, target: SourceDigests) void {
        const rule = @import("generated_rx_history_digest_source");
        const Input = std.meta.Child(rule.Input);
        const Borrowed = std.meta.Child(@typeInfo(@FieldType(Input, "retained")).optional.child);
        const entries = &cache.entries;
        const digests = memory.borrowReferenceColumn("digest", entries.values.items);
        const current = memory.borrowTextColumn("source", sources);
        const earlier = if (retained) |previous| memory.borrowTextColumn("source", previous.sources) else undefined;

        const borrowed: Borrowed = if (retained) |previous| .{
            .earlier = @ptrCast(&earlier),
            .current = @ptrCast(&current),
            .data = std.mem.sliceAsBytes(previous.digests.words),
            .present = std.mem.sliceAsBytes(previous.digests.present),
        } else undefined;

        const input: Input = .{
            .cache = &.{
                .keys = entries.keys.items,
                .buckets = @ptrCast(&entries.buckets),
                .capacity = entries.buckets.len,
                .digests = @ptrCast(&digests),
            },
            .paths = paths,
            .width = @sizeOf(std.meta.Elem(@TypeOf(target.words))),
            .retained = if (retained != null) &borrowed else null,
        };

        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

        defer arena.deinit();

        var scratch_buf: [4096]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());
        const rows = rule.executeIn(fallback.allocator(), &input) catch unreachable;

        writeRows(target, rows);
    }

    fn setFromCache(cache: *const project.ParseCache, path: []const u8, target: SourceDigests, index: usize) void {
        const digest = cache.sourceDigest(path);

        target.set(index, if (digest != null) &digest.? else null);
    }

    pub fn publish(digests: []const Digest, paths: []const []const u8, target: SourceDigests) void {
        if (paths.len == 0) return;

        if (digests.len == 0) {
            @memset(target.present, false);

            return;
        }

        const rule = @import("generated_rx_history_digest_publish");
        const names = memory.borrowTextColumn("path", digests);
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

        defer arena.deinit();

        var scratch_buf: [4096]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

        const rows = rule.executeIn(fallback.allocator(), &.{
            .digests = &.{
                .paths = @ptrCast(&names),
                .count = digests.len,
                .bytes = std.mem.sliceAsBytes(digests),
                .first = @offsetOf(Digest, "digest"),
                .stride = @sizeOf(Digest),
            },
            .paths = paths,
            .width = @sizeOf(@FieldType(Digest, "digest")),
        }) catch unreachable;

        writeRows(target, rows);
    }
};

pub const Resident = struct {
    const memory = zx.memory;
    const Source = frontend.project.Source;
    const Error = std.mem.Allocator.Error;
    const rule = @import("generated_rx_history_parent");
    const Input = std.meta.Child(rule.Input);
    pub const Selection = struct { parent_count: usize = 0, rx_only: bool = false, same_input: bool = false };

    pub const Publication = struct {
        restore: bool,
        parent_count: usize,
        release_history: bool,
        slots: usize,
        edits: ?[]const u64,
    };
    /// Returns the latest prefix with this fingerprint.
    pub fn exact(epochs: anytype, fingerprint: *const [32]u8) usize {
        if (comptime !generated) return @import("history/resident/seed.zig").exact(epochs, fingerprint);

        const rows = memory.borrowReadColumn([32]u8, "fingerprint", epochs);
        var bytes: [512]u8 = undefined;
        var empty = std.heap.FixedBufferAllocator.init(&bytes);

        const result = rule.executeIn(empty.allocator(), &.{
            .fingerprints = &.{ .count = epochs.len, .rows = @ptrCast(&rows), .current = fingerprint },
            .select = null,
            .commit = null,
            .capacity = null,
        }) catch unreachable;

        return @intCast(result.exact.?);
    }
    pub fn select(epochs: anytype, frame: *const [32]u8, shape: *const [32]u8, digests: []const Digest, sources: []const Source) Selection {
        if (epochs.len == 0) return .{};
        if (comptime !generated) return @import("history/resident/seed.zig").select(Selection, epochs, frame, shape, digests, sources);

        const Request = std.meta.Child(std.meta.Child(@FieldType(Input, "select")));
        const Pair = std.meta.Child(@FieldType(Request, "sources"));
        const View = std.meta.Child(@FieldType(Pair, "earlier"));
        const latest = &epochs[epochs.len - 1];
        const earlier = latest.snapshot.sources;
        const before = columns.SourceColumns.init(earlier);
        const after = columns.SourceColumns.init(sources);
        const old_rx_paths = memory.borrowTextColumn("path", latest.rx_digests);
        const new_rx_paths = memory.borrowTextColumn("path", digests);
        const earlier_digests = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", latest.rx_digests);
        const current_digests = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", digests);
        const frames = memory.borrowNestedColumn([32]u8, &.{ "snapshot", "frame" }, epochs);
        const edits = memory.borrowOptionalListColumn("edited_rx", null, epochs);

        const input: Request = .{
            .shape = &.{ .earlier = &latest.snapshot.shape, .current = shape, .earlier_count = earlier.len, .current_count = sources.len },
            .paths = &.{ .earlier = @ptrCast(&old_rx_paths), .current = @ptrCast(&new_rx_paths), .earlier_count = latest.rx_digests.len, .current_count = digests.len },
            .sources = &.{
                .earlier = &before.view(View),
                .current = &after.view(View),
                .earlier_count = before.count,
                .current_count = after.count,
            },
            .epochs = &.{ .frames = @ptrCast(&frames), .edits = @ptrCast(&edits), .count = epochs.len },
            .digests = &.{ .earlier = @ptrCast(&earlier_digests), .current = @ptrCast(&current_digests), .width = @sizeOf(@FieldType(Digest, "digest")) },
            .frame = frame,
        };

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const result = rule.executeIn(scratch.allocator(), &.{
            .select = &input,
            .fingerprints = null,
            .commit = null,
            .capacity = null,
        }) catch unreachable;

        const found = result.selection.?;

        return .{ .parent_count = @intCast(found.parent_count), .rx_only = found.rx_only, .same_input = found.same_input };
    }
    pub fn publication(allocator: std.mem.Allocator, selected: Selection, borrowed: bool, previous: []const Digest, current: []const Digest) Error!Publication {
        if (comptime !generated) {
            const parents = if (selected.same_input or borrowed) selected.parent_count else 0;
            const capture = !selected.same_input and borrowed and selected.rx_only;

            return .{
                .restore = selected.same_input,
                .parent_count = parents,
                .release_history = !selected.same_input and !borrowed,
                .slots = parents + @as(usize, @intFromBool(!selected.same_input)),
                .edits = if (capture) try @import("history/resident/seed.zig").changes(allocator, previous, current) else null,
            };
        }

        const earlier = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", previous);
        const after = memory.borrowReadColumn(@FieldType(Digest, "digest"), "digest", current);

        const request: std.meta.Child(std.meta.Child(@FieldType(Input, "commit"))) = .{
            .selection = &.{ .parent_count = selected.parent_count, .rx_only = selected.rx_only, .same_input = selected.same_input, .borrows_previous = borrowed },
            .digests = &.{ .earlier = @ptrCast(&earlier), .current = @ptrCast(&after), .width = @sizeOf(@FieldType(Digest, "digest")) },
        };

        const result = rule.executeIn(allocator, &.{
            .commit = &request,
            .select = null,
            .fingerprints = null,
            .capacity = null,
        }) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        };

        const plan = result.publication.?;

        return .{
            .restore = plan.action.restore,
            .parent_count = @intCast(plan.action.parent_count),
            .release_history = plan.action.release_history,
            .slots = @intCast(plan.action.slots),
            .edits = plan.edits,
        };
    }
    pub fn capacity(parent: u64, analysis: usize, inputs: usize) u64 {
        if (comptime !generated) return parent + analysis + inputs;

        var scratch: [512]u8 = undefined;
        var local = std.heap.FixedBufferAllocator.init(&scratch);

        const result = rule.executeIn(local.allocator(), &.{
            .capacity = &.{ .parent = parent, .analysis = analysis, .inputs = inputs },
            .select = null,
            .fingerprints = null,
            .commit = null,
        }) catch unreachable;

        return result.capacity.?;
    }
};
